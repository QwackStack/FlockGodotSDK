class_name FlockAssetDownloader
extends Node

## Streams asset bytes to disk, one presigned URL at a time.
##
## Separate from [FlockHttpClient] on purpose, because almost nothing about an
## asset transfer matches an API call: it goes to object storage rather than to
## the API, carries none of the Flock headers, has no envelope to decode, no
## bearer to refresh, its own concurrency cap so a big download cannot starve
## the API, and [b]no limit on how long a transfer takes[/b] — only on how long it
## may go without receiving anything.
##
## [b]Downloads stream to disk rather than buffering into memory.[/b]
## [member HTTPRequest.download_file] writes as bytes arrive, so a 200 MB asset
## costs a file handle instead of 200 MB of RAM. Not on the Web, where `download_file` writes no
## file: there the bytes arrive in memory and are written once the transfer ends.
##
## [b]The trap this class exists to absorb, measured on 4.7.1.[/b] When
## `download_file` is set and the server answers a non-2xx, [HTTPRequest] reports
## [constant HTTPRequest.RESULT_SUCCESS] — because the HTTP exchange did succeed
## — and [b]writes the error body into the destination file[/b]. The body does
## not arrive through `request_completed` at all (it comes back as zero bytes),
## so the file on disk is the only place the failure can be read. A naive
## implementation therefore caches a 490-byte XML error where a texture should
## be, and reports success. Every download here lands on a `.part` file that is
## only renamed into place on a real 2xx, and the error body is read back off
## that temp file to classify the failure before it is deleted.
##
## [b]Concurrency is a pending queue, not a semaphore.[/b] Requests beyond the
## cap wait in FIFO order and start as earlier ones finish.

## Marker MinIO/S3 puts in the body of an expired presigned GET. Measured: an
## expired link answers 403 with `<Code>AccessDenied</Code>` and this message,
## while a bad signature answers 403 with `<Code>SignatureDoesNotMatch</Code>`.
## The two are indistinguishable by status, and only one is worth retrying.
const _EXPIRED_MARKER := "Request has expired"

const _EXPIRED_CODE := "AccessDenied"

## Ending of the file a download occupies while it is still arriving,
## `<destination>.<32 hex>.part`. Never renamed into place unless the transfer
## really succeeded.
const PART_SUFFIX := ".part"

## Seconds a transfer may go without receiving anything before it is abandoned as
## a timeout. `0` means no limit.
##
## [b]Not a limit on the whole transfer.[/b] A large asset on a slow connection
## keeps receiving bytes and is never cut off, however long it takes; a transfer
## that has stopped receiving — a host that accepted the connection and went
## quiet — is.
var timeout_seconds: int = 0

## Total attempts per download, including the first. `1` disables retrying.
var max_attempts: int = 3

## Transfers allowed to run at once. Beyond this, downloads queue.
var max_concurrent_downloads: int = 3

var verbose_logging: bool = false

## Whether this is a Web build; a test sets it to drive the Web's path on a desktop.
var _on_the_web: bool = OS.has_feature("web")

var _queue: Array[Dictionary] = []

## Transfers running, each with how long it has gone without receiving anything:
## see [method _process].
var _running: Array[Dictionary] = []

## The most one frame adds to a transfer's silence. A longer gap between frames is
## the game not running — a long load, the app in the background — and the bytes
## that arrived meanwhile are not read yet: this node runs before its transfers.
const _LONGEST_COUNTED_FRAME_MSEC := 250

## When [method _process] last ran.
var _last_frame_msec: int = 0


func _init() -> void:
	# Its HTTPRequest children inherit this: downloads keep going while the game pauses its tree.
	process_mode = Node.PROCESS_MODE_ALWAYS


## Downloads [param url] to [param dest_path], answering the path on success.
##
## The handle completes with the destination path as its value. On failure the
## destination is left untouched — there is never a partial or error-body file
## under the final name.
func download(url: String, dest_path: String) -> FlockRequest:
	var out := FlockRequest.new()
	if url.is_empty():
		out._complete(FlockResult.fail(
			FlockError.INVALID_ARGUMENT, "An asset download URL is required."))
		return out
	if dest_path.is_empty():
		out._complete(FlockResult.fail(
			FlockError.INVALID_ARGUMENT, "A destination path is required."))
		return out

	var state := {
		"url": url,
		"dest": dest_path,
		"part": "",
		"attempt": 1,
		"out": out,
	}

	if _running.size() >= max_concurrent_downloads:
		_queue.append(state)
		_log("queued (%d in flight, %d waiting)" % [_running.size(), _queue.size()])
		return out

	_start(state)
	return out


## Transfers currently running.
func in_flight_count() -> int:
	return _running.size()


## Transfers waiting on the concurrency cap.
func queued_count() -> int:
	return _queue.size()


# ── internals ────────────────────────────────────────────────────────────────

## The engine drops a transfer with no signal once its node leaves the scene tree, so
## every download still under way is ended here: see [method FlockHttpClient._exit_tree].
func _exit_tree() -> void:
	var cut_short := {}
	for running in _running:
		(running["http"] as HTTPRequest).queue_free()
		_cleanup(running["state"]["part"])
		cut_short[running["state"]["out"]] = _left_the_tree_failure()
	for state in _queue:
		cut_short[state["out"]] = _left_the_tree_failure()
	_running.clear()
	_queue.clear()
	if not cut_short.is_empty():
		get_tree().process_frame.connect(func() -> void: FlockHttpClient._end_cut_short(cut_short), CONNECT_ONE_SHOT)


static func _left_the_tree_failure() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.CANCELLED,
		"Flock's node is not in the scene tree, so the asset was not downloaded."
		).with_fix("Keep Flock in the scene tree while the game runs: do not remove, reparent or free its node."))


func _start(state: Dictionary) -> void:
	if not is_inside_tree():
		_complete(state, _left_the_tree_failure())
		return

	# A file of this attempt's own, `<destination>.<32 hex>.part`: two copies of
	# the game downloading one asset must not write into, or delete, each other's
	# transfer. A previous attempt's file was deleted when it failed.
	var part := FlockTemporaryFiles.path_for(state["dest"], PART_SUFFIX)
	state["part"] = part
	# Partial files a killed download left in this folder, once over a minute old.
	# The asset cache sweeps its own folder too, but a download made with caching
	# off has nothing else to clean up after it.
	FlockTemporaryFiles.delete_left_over(str(state["dest"]).get_base_dir(), false)

	var http := HTTPRequest.new()
	# On the Web, download_file receives every byte and writes no file (measured on 4.7.1), so
	# the bytes arrive in memory and are written to the part file here, error bodies included.
	if not _on_the_web:
		http.download_file = part
	add_child(http)
	var running := {"http": http, "state": state, "bytes": 0, "silent_msec": 0}
	_running.append(running)

	http.request_completed.connect(
		func(result_code: int, status: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
			# Ended already, by Flock leaving the scene tree in the frame it finished.
			if not _running.has(running):
				return
			_running.erase(running)
			http.queue_free()
			if _on_the_web and result_code == HTTPRequest.RESULT_SUCCESS:
				result_code = _write_part(part, body)
			_handle(state, result_code, status),
		CONNECT_ONE_SHOT)

	var started := http.request(state["url"])
	if started != OK:
		_running.erase(running)
		http.queue_free()
		# The request never left the client, so nothing reached the server. An
		# HTTPRequest that returns non-OK never emits request_completed, so
		# awaiting it here would hang forever rather than fail.
		_handle(state, HTTPRequest.RESULT_CANT_CONNECT, 0)


## Writes a transfer's bytes to its part file, as download_file does off the Web; answers the
## HTTPRequest result download_file would have reported.
static func _write_part(part: String, body: PackedByteArray) -> int:
	var file := FileAccess.open(part, FileAccess.WRITE)
	if file == null:
		return HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN
	var failed := not file.store_buffer(body)
	file.close()
	return HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR if failed else HTTPRequest.RESULT_SUCCESS


## Abandons, as a timeout, every transfer that has received nothing for
## [member timeout_seconds]. Real time, so a paused or slowed game changes nothing,
## but only while the game runs: see [constant _LONGEST_COUNTED_FRAME_MSEC].
func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	var counted := mini(now - _last_frame_msec, _LONGEST_COUNTED_FRAME_MSEC)
	_last_frame_msec = now
	if timeout_seconds <= 0:
		return
	for running in _running.duplicate():
		var http: HTTPRequest = running["http"]
		var received := http.get_downloaded_bytes()
		if received != int(running["bytes"]):
			running["bytes"] = received
			running["silent_msec"] = 0
			continue
		running["silent_msec"] = int(running["silent_msec"]) + counted
		if int(running["silent_msec"]) >= timeout_seconds * 1000:
			_running.erase(running)
			# Cancelling raises no request_completed, so the transfer is settled here.
			http.cancel_request()
			http.queue_free()
			_handle(running["state"], HTTPRequest.RESULT_TIMEOUT, 0)


func _handle(state: Dictionary, result_code: int, status: int) -> void:
	_admit_next()

	var part: String = state["part"]

	if result_code != HTTPRequest.RESULT_SUCCESS:
		_cleanup(part)
		var timed_out := result_code == HTTPRequest.RESULT_TIMEOUT
		var not_saved := result_code in [HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN,
			HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR]
		if timed_out:
			_fail_or_retry(state, FlockError.make(
				FlockError.TIMEOUT, "The asset download received nothing for %d seconds" % [timeout_seconds]
			).with_fix("Raise `FlockConfig.asset_download_timeout_seconds` for slow connections, or set it " \
				+ "to 0 for no limit, and check the device can reach the asset's download address; asset " \
				+ "files come from storage, not from the Flock server."))
		elif not_saved:
			# The storage answered; this device could not keep the file. Not retried:
			# each attempt would download the asset again only to fail the same write.
			_complete(state, FlockResult.failure(FlockError.make(
				FlockError.ASSET_NOT_SAVED,
				"Could not save the downloaded asset: " + FlockError.describe_transport(result_code)
			).with_fix("Free some disk space, and check the folder the asset is saved to (%s) can be written."
				% [str(state["dest"]).get_base_dir()])))
		else:
			# Asset files come from storage, not the Flock server, so the fix names storage.
			_fail_or_retry(state, FlockError.make(
				FlockError.NETWORK_UNREACHABLE,
				"No answer from the storage that serves the asset: " + FlockError.describe_transport(result_code)
			).with_fix(FlockErrorHints.for_storage_download(0)))
		return

	if status >= 200 and status < 300:
		if not FileAccess.file_exists(part):
			_fail_or_retry(state, FlockError.make(
				FlockError.INVALID_RESPONSE,
				"The download reported success but wrote no file.", status))
			return
		if DirAccess.rename_absolute(part, state["dest"]) != OK:
			_cleanup(part)
			_fail_or_retry(state, FlockError.make(
				FlockError.INVALID_RESPONSE,
				"Downloaded bytes could not be moved into place.", status))
			return
		_complete(state, FlockResult.success(state["dest"]))
		return

	# Non-2xx: the error body is in the part file and nowhere else, so it is
	# read back before being deleted.
	var body := _read_head(part)
	_cleanup(part)

	if status == 403 and _looks_expired(body):
		# Not retried here: a fresh URL has to come from the API, which is the
		# provider's job. Retrying this same URL could only fail again.
		_complete(state, FlockResult.failure(FlockError.make(
			FlockError.ASSET_URL_EXPIRED,
			"The asset download link had expired.", status)))
		return

	_fail_or_retry(state, FlockError.from_status(
		status, "The storage that serves the asset refused the download (%d)%s" % [status, _detail_of(body)]
	).with_fix(FlockErrorHints.for_storage_download(status)))


## Whether a 403 body is an expiry rather than a genuine refusal.
##
## Both answers are 403. Only the body separates them, and only an expiry is
## worth refetching a record for — a signature mismatch would fail identically
## the second time.
static func _looks_expired(body: String) -> bool:
	return body.contains(_EXPIRED_MARKER) and body.contains(_EXPIRED_CODE)


## First bytes of a failed download, as text, for classification and messages.
##
## Capped: an error body is small, and a non-2xx that somehow streamed megabytes
## must not be pulled into memory to look at.
static func _read_head(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var head := FlockHttpClient.body_as_text(file.get_buffer(mini(file.get_length(), 2048)))
	file.close()
	return head


## The storage service's own error code, when the body carries one, so a failure
## message names what happened rather than only its status.
static func _detail_of(body: String) -> String:
	var open_tag := body.find("<Code>")
	if open_tag < 0:
		return ""
	var close_tag := body.find("</Code>", open_tag)
	if close_tag < 0:
		return ""
	return ": " + body.substr(open_tag + 6, close_tag - open_tag - 6)


func _fail_or_retry(state: Dictionary, error: FlockError) -> void:
	var attempt := int(state["attempt"])
	if attempt >= max_attempts or not error.is_transient():
		_complete(state, FlockResult.failure(error))
		return

	state["attempt"] = attempt + 1
	_log("retrying (attempt %d of %d)" % [state["attempt"], max_attempts])

	if _running.size() >= max_concurrent_downloads:
		_queue.append(state)
		return
	_start(state)


func _complete(state: Dictionary, result: FlockResult) -> void:
	(state["out"] as FlockRequest)._complete(result)


func _admit_next() -> void:
	while _running.size() < max_concurrent_downloads and not _queue.is_empty():
		_start(_queue.pop_front())


static func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _log(message: String) -> void:
	if verbose_logging:
		print("[Flock] asset download: ", message)
