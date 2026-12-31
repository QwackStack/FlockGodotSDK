class_name FlockHttpClient
extends Node

## The SDK's transport.
##
## Every call returns a [FlockRequest] immediately and completes it later, so the
## public surface is uniform whether a request went to the network or failed a
## guard on the spot.
##
## [b]No coroutines here, deliberately.[/b] A GDScript coroutine called without
## `await` runs to its first `await`, suspends, and is then abandoned — nothing
## holds the function state, so it never resumes and the request would hang with
## no error. The whole transport is therefore signal- and timer-driven: an
## [HTTPRequest] completion signal advances the state machine, and retries are
## scheduled with timers.
##
## [b]Configuration is passed in, not read from a resource.[/b] Wiring a settings
## resource is a separate concern; keeping it out means this can be constructed
## and tested with nothing else present.

## Fires when reachability changes. Not a platform connectivity query — see
## [method is_likely_offline].
signal offline_changed(is_offline: bool)

const _USER_AGENT_FORMAT := "FlockGodotSDK/%s (Godot %s)"

# ── Configuration ────────────────────────────────────────────────────────────

## Base URL including scheme, no trailing slash.
var api_url: String = ""
## Public API key. Identifies the game, not the player. Sent on every request.
var api_key: String = ""
## Game version, sent as `X-Game-Version-ID` on every request. The client
## refuses to initialize without one.
var game_version_id: String = ""

var timeout_seconds: float = 30.0
var max_attempts: int = 4
var max_concurrent_requests: int = 6
## Delay before the first retry; each subsequent attempt multiplies it by
## [member retry_backoff_multiplier].
var retry_base_delay_seconds: float = 0.5
## Spread each delay by +/-25%, so a fleet recovering from an outage does not
## retry in lockstep and recreate it.
var retry_use_jitter: bool = true
## Ceiling on any retry delay, applied after jitter.
var retry_max_delay_seconds: float = 30.0
## Growth factor applied per successive retry.
var retry_backoff_multiplier: float = 2.0
var verbose_logging: bool = false

## How long a connection failure keeps the client considered offline.
##
## [b]The latch must expire on its own.[/b] The cache layer serves snapshots
## without making a call while offline, so if the latch could only be cleared by
## a completed exchange, nothing would ever clear it — no call, no exchange, no
## recovery. A window that lapses lets exactly one request through to re-probe.
var offline_grace_seconds: float = 30.0

var _bearer: String = ""

## Set when whatever owns this connection has ended it: every later send fails
## with this cause and fix, while requests already sent finish normally.
var _closed_reason: String = ""
var _closed_fix: String = ""
## Every request that has a connection slot, on the wire or waiting for its retry:
## its [FlockRequest] -> its state.
var _running: Dictionary = {}
var _queue: Array[Dictionary] = []

## When the most recent connection failure happened, or -1 when none has.
var _offline_since_msec: int = -1

## What [signal offline_changed] last reported, so it fires once per transition.
var _offline_signalled: bool = false

## Bumped by every [method configure]. Each request records the configuration it
## was sent under, and an exchange from an earlier one answers for a server the
## SDK no longer talks to — see [method _handle_exchange].
var _configuration: int = 0


func _init() -> void:
	# Its HTTPRequest children inherit this: requests keep going, and time out, while the game pauses its tree.
	process_mode = Node.PROCESS_MODE_ALWAYS


func configure(p_api_url: String, p_api_key: String, p_game_version_id: String = "") -> void:
	var address := p_api_url.rstrip("/")
	var moved := address != api_url
	api_url = address
	api_key = p_api_key
	game_version_id = p_game_version_id
	_configuration += 1
	# The latch says the old address could not be reached; it says nothing about a new one.
	# Cleared last, so a listener of offline_changed already sees the new configuration.
	if moved:
		_clear_offline()


func set_bearer(token: String) -> void:
	_bearer = token


func clear_bearer() -> void:
	_bearer = ""


func has_bearer() -> bool:
	return not _bearer.is_empty()


## Takes every transport setting from [param config]. One place, so the main
## connection and each local player's are always set up alike.
func apply_config(config: FlockConfig) -> void:
	configure(config.api_url, config.api_key, config.game_version_id)
	timeout_seconds = config.request_timeout_seconds
	max_attempts = config.max_attempts
	max_concurrent_requests = config.max_concurrent_requests
	retry_base_delay_seconds = config.retry_base_delay_seconds
	retry_use_jitter = config.retry_use_jitter
	retry_max_delay_seconds = config.retry_max_delay_seconds
	retry_backoff_multiplier = config.retry_backoff_multiplier
	verbose_logging = config.verbose_logging
	offline_grace_seconds = config.offline_grace_seconds


## Refuses every later send with [param reason] and [param fix]. Requests
## already sent are left to finish.
func close(reason: String, fix: String) -> void:
	_closed_reason = reason
	_closed_fix = fix
	_bearer = ""
	# Waiting for a slot is not sent yet: fail it rather than send it later
	# with no sign-in on it.
	var failure := closed_failure()
	for state in _queue.duplicate():
		(state["request"] as FlockRequest)._complete(failure)
	_queue.clear()


## Whether [method close] has ended this connection.
func is_closed() -> bool:
	return not _closed_reason.is_empty()


## The failure every call gets once this connection is closed.
func closed_failure() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.NOT_SIGNED_IN, _closed_reason).with_fix(_closed_fix))



## Whether a request is likely to fail because the server cannot be reached.
##
## [b]"Likely", not "is".[/b] True only within [member offline_grace_seconds] of
## the last transport failure, so the window lapses by itself and a caller that
## serves cache without calling can still recover.
##
## [b]Every transport failure latches, timeouts included.[/b] The obvious rule is
## that a slow server is not a dead network, and where the two can be told apart
## it is the right rule. Here they mostly cannot: Godot does report
## `RESULT_CANT_CONNECT`, but only after the OS abandons the TCP connect (~30s on
## Windows loopback), while `HTTPRequest.timeout` runs its own clock in parallel.
## With [member FlockConfig.request_timeout_seconds] at its 30s default the two
## race, and the timer usually wins — so an unreachable server reaches us as a
## timeout. Excluding timeouts would leave the latch rarely able to arm, while
## still passing every test that fakes a connection error.
##
## What bounds the cost of a false offline is the window, not the exclusion: a
## server too slow to answer within its timeout is unusable anyway, and serving
## cache for one window before re-probing is the right way to degrade.
func is_likely_offline() -> bool:
	# A closed connection refuses every call: its reads are not answered from saved copies.
	if is_closed() or _offline_since_msec < 0:
		return false
	return (Time.get_ticks_msec() - _offline_since_msec) < int(offline_grace_seconds * 1000.0)


# ── Public surface ───────────────────────────────────────────────────────────

## Sends the request described by [param endpoint_key] in [FlockEndpoints].
##
## [param path_params] fills `{placeholders}`; [param query] becomes the query
## string; [param body] is encoded as JSON with null members omitted.
##
## [param caller] is the handle the game holds for this call, when it is not the one
## this returns: once the game cancels it, a request still waiting for a connection
## slot or for its retry is not sent.
func send(
	endpoint_key: String,
	body: Variant = null,
	path_params: Dictionary = {},
	query: Dictionary = {},
	attempts: int = 0,
	caller: FlockRequest = null
) -> FlockRequest:
	var endpoint := FlockEndpoints.get_endpoint(endpoint_key)
	if endpoint.is_empty():
		# A key that is not in the generated table is a programming error.
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT, "Unknown endpoint '%s'" % [endpoint_key])

	if is_closed():
		return FlockRequest._completed_with(closed_failure())

	if api_url.is_empty() or api_key.is_empty():
		return FlockRequest._failed(
			FlockError.NOT_INITIALIZED, "SDK is not configured: api_url and api_key are required")

	var request := FlockRequest.new()
	var state := {
		"request": request,
		"endpoint": endpoint,
		"url": api_url + FlockEndpoints.build_path(endpoint["path"], path_params) + _query_string(query),
		"body": _encode_body(body, bool(endpoint.get("strip_nulls", true))),
		"attempt": 0,
		"attempts": attempts if attempts > 0 else max_attempts,
		"configuration": _configuration,
		# Kept for its retries: a retry is the same request, so it acts for the same player
		# even if another has signed in since.
		"bearer": _bearer,
		"caller": caller,
	}

	if _running.size() >= max_concurrent_requests:
		# Drop it from the queue if the caller gives up before a slot frees, so a
		# cancelled request stops being counted as pending.
		request.completed.connect(
			func(_result: FlockResult) -> void: _queue.erase(state), CONNECT_ONE_SHOT)
		_queue.append(state)
	else:
		_start(state)
	return request


## Requests still waiting on a concurrency slot.
func queued_count() -> int:
	return _queue.size()


func in_flight_count() -> int:
	return _running.size()


# ── Request lifecycle ────────────────────────────────────────────────────────

func _start(state: Dictionary) -> void:
	_running[state["request"]] = state
	if state.get("caller") != null and state["endpoint"]["method"] != "GET":
		(state["caller"] as FlockRequest)._write_was_sent = true
	_dispatch(state)


## The engine drops a request with no signal once its node leaves the scene tree, so
## every call still under way is ended here, or its caller would wait for ever.
func _exit_tree() -> void:
	for http in get_children():
		http.queue_free()
	var cut_short := {}
	for request in _running:
		cut_short[request] = _left_the_tree_failure(true, _running[request]["endpoint"]["method"])
	for state in _queue:
		cut_short[state["request"]] = _left_the_tree_failure()
	_running.clear()
	_queue.clear()
	if not cut_short.is_empty():
		# Bound to no node, so a client that was freed still answers. On the next frame, never
		# deferred: a game that quits has no next frame and is told nothing, while what was
		# deferred still runs then, on the Web after the scripts are gone. A lambda, as the engine
		# refuses the same function connected twice when two clients leave on one frame.
		get_tree().process_frame.connect(func() -> void: _end_cut_short(cut_short), CONNECT_ONE_SHOT)


static func _end_cut_short(cut_short: Dictionary) -> void:
	for request in cut_short:
		(request as FlockRequest)._complete(cut_short[request])


## Why a call ended when Flock's node is not in the scene tree. [param was_sent] says
## the server may have done what it asked.
static func _left_the_tree_failure(was_sent: bool = false, method: String = "GET") -> FlockResult:
	var error := FlockError.make(FlockError.CANCELLED,
		"Flock's node left the scene tree before the server answered, so the call was ended; "
		+ "the server may have done what it asked." if was_sent else
		"Flock's node is not in the scene tree, so the call was not sent."
		).with_fix("Keep Flock in the scene tree while the game runs: do not remove, reparent or free its node. "
		+ "A script that runs before Flock (an autoload listed above it) waits for `Flock.events.initialized` first.")
	error.outcome_unknown = was_sent and method != "GET"
	return FlockResult.failure(error)


## Performs one HTTP exchange, eventually calling [method _handle_exchange].
##
## Overridden in tests to feed canned responses, which is why the retry policy,
## the offline latch and decoding can all be exercised with no server running.
func _dispatch(state: Dictionary) -> void:
	if not is_inside_tree():
		_complete(state, _left_the_tree_failure(int(state["attempt"]) > 0, state["endpoint"]["method"]))
		return
	var endpoint: Dictionary = state["endpoint"]
	var http := HTTPRequest.new()
	http.timeout = timeout_seconds
	# A redirect is never followed: see _handle_exchange.
	http.max_redirects = 0
	add_child(http)

	http.request_completed.connect(
		func(result_code: int, status: int, headers: PackedStringArray, raw: PackedByteArray) -> void:
			http.queue_free()
			_handle_exchange(state, result_code, status, _answer_as_text(status, raw), headers),
		CONNECT_ONE_SHOT)

	var started := http.request(
		state["url"],
		_headers_for(state),
		_method_of(endpoint["method"]),
		state["body"])

	if started != OK:
		http.queue_free()
		# The request never left the client, so nothing reached the server.
		_handle_exchange(state, HTTPRequest.RESULT_CANT_CONNECT, 0, "")


## A 2xx is the server's own UTF-8 JSON, decoded by the engine directly: checking
## each byte in GDScript costs about 12 ms for a 227 KB page.
## shortcut: a 2xx that is not UTF-8 (a captive portal's page) still prints the engine's
## "Unicode parsing error"; upgrade when the engine can decode without printing.
static func _answer_as_text(status: int, raw: PackedByteArray) -> String:
	if status >= 200 and status < 300:
		return raw.get_string_from_utf8()
	return body_as_text(raw)


## [param raw] as text, with no engine error printed for bytes that are not UTF-8.
##
## [method PackedByteArray.get_string_from_utf8] prints "Unicode parsing error" for
## them, and a proxy's Latin-1 error page is not the game's mistake. Such a body
## is not the server's JSON, so it is read one byte per character (Latin-1), which
## prints nothing (measured on Godot 4.4.1 to 4.7.2).
static func body_as_text(raw: PackedByteArray) -> String:
	if is_utf8(raw):
		return raw.get_string_from_utf8()
	return raw.get_string_from_ascii()


## Whether [param raw] is well-formed UTF-8 (RFC 3629): no overlong forms, no
## surrogates, nothing above U+10FFFF, no sequence cut short.
static func is_utf8(raw: PackedByteArray) -> bool:
	var size := raw.size()
	var i := 0
	while i < size:
		var lead := raw[i]
		if lead < 0x80:
			i += 1
			continue
		var following := 0
		var second_low := 0x80
		var second_high := 0xBF
		if lead >= 0xC2 and lead <= 0xDF:
			following = 1
		elif lead >= 0xE0 and lead <= 0xEF:
			following = 2
			if lead == 0xE0:
				second_low = 0xA0
			elif lead == 0xED:
				second_high = 0x9F
		elif lead >= 0xF0 and lead <= 0xF4:
			following = 3
			if lead == 0xF0:
				second_low = 0x90
			elif lead == 0xF4:
				second_high = 0x8F
		else:
			return false
		if i + following >= size:
			return false
		if raw[i + 1] < second_low or raw[i + 1] > second_high:
			return false
		for k in range(2, following + 1):
			if raw[i + k] < 0x80 or raw[i + k] > 0xBF:
				return false
		i += following + 1
	return true


## Single point where an exchange outcome becomes a result, a retry, or a failure.
func _handle_exchange(state: Dictionary, result_code: int, status: int, text: String,
		headers: PackedStringArray = PackedStringArray()) -> void:
	# [b]Only the current configuration's exchanges speak for reachability.[/b] A
	# request sent before a re-initialize still carries the old address — a dead
	# port a game was pointed at, or the previous environment — and letting its
	# outcome arm or clear the latch would decide the new configuration's
	# reachability from a server it never called.
	var current := _is_current(state)
	# A redirect is the server's answer and fails the call: followed, it would carry the
	# API key and the player's token to whatever address it names. Godot reports the
	# five it would follow (301, 302, 303, 307, 308) as RESULT_REDIRECT_LIMIT_REACHED
	# and any other 3xx as a success, so this reads the status.
	if status >= 300 and status < 400:
		if current:
			_clear_offline()
		_finish_or_retry(state, FlockResult.failure(FlockError.redirected(status, _location_in(headers))))
		return
	if result_code != HTTPRequest.RESULT_SUCCESS:
		# Every transport failure latches, timeouts included. See
		# FlockError.reached_server(): this engine reports a refused connection
		# as a timeout, so excluding timeouts would leave nothing able to arm the
		# latch. The window self-expires, which is what bounds a false offline.
		if current:
			_arm_offline()
		var timed_out := result_code == HTTPRequest.RESULT_TIMEOUT
		var code := FlockError.TIMEOUT if timed_out else FlockError.NETWORK_UNREACHABLE
		_finish_or_retry(state, FlockResult.failure(
			FlockError.make(code, "No answer from the server: " + FlockError.describe_transport(result_code))))
		return

	# The exchange completed, so the server is reachable whatever it answered.
	if current:
		_clear_offline()

	var endpoint: Dictionary = state["endpoint"]
	var parsed: Variant = null
	if not text.is_empty():
		# The instance parser, not JSON.parse_string: the static helper prints an
		# engine error, and a proxy's or a CDN's HTML error page is not one.
		var json := JSON.new()
		if json.parse(text) == OK:
			parsed = json.data
		# A body that parses to null is refused like an unreadable one, as before.
		if parsed == null and status < 400:
			_finish_or_retry(state, FlockResult.fail(
				FlockError.INVALID_RESPONSE, "Response was not valid JSON", status))
			return

	_finish_or_retry(state, FlockEnvelope.decode(parsed, status, endpoint["shape"]))


## The address a redirect points at, off its Location header, or "" when it gave none.
static func _location_in(headers: PackedStringArray) -> String:
	for header in headers:
		if header.to_lower().begins_with("location:"):
			return header.substr(9).strip_edges()
	return ""


func _finish_or_retry(state: Dictionary, result: FlockResult) -> void:
	if result.ok or not _should_retry(state, result):
		_complete(state, result)
		return

	state["attempt"] = int(state["attempt"]) + 1
	var delay := compute_retry_delay(int(state["attempt"]))
	_log("retrying %s in %.2fs (attempt %d)" % [state["url"], delay, int(state["attempt"]) + 1])

	var tree := get_tree()
	if tree == null:
		_complete(state, result)
		return
	# Real time: a game paused with Engine.time_scale = 0 still gets its retry.
	tree.create_timer(delay, true, false, true).timeout.connect(func() -> void:
		# Already ended, by Flock leaving the scene tree: its slot may be another's now.
		if not _running.has(state["request"]):
			return
		# Checked when the retry is due, not when it was scheduled: a re-initialize
		# in between means this would go to an address the SDK no longer uses, a
		# connection closed in between must send nothing more, and a request the
		# caller cancelled in between has nobody to answer.
		if is_closed():
			_complete(state, closed_failure())
		elif _cancelled_by_game(state):
			_complete(state, _cancelled_by_game_failure())
		elif _is_current(state) and not (state["request"] as FlockRequest).is_done():
			_dispatch(state)
		else:
			_complete(state, result), CONNECT_ONE_SHOT)


## How long to wait before retry number [param retry_index] (1 = the first retry).
##
## Pure and public so the policy can be asserted directly rather than inferred
## from timing: exponential growth from the base delay, optionally jittered, and
## always clamped to the ceiling. The clamp is applied last, so jitter can never
## push a delay above the configured maximum.
func compute_retry_delay(retry_index: int) -> float:
	var delay: float = retry_base_delay_seconds * pow(retry_backoff_multiplier, retry_index - 1)
	if retry_use_jitter:
		delay *= randf_range(0.75, 1.25)
	return minf(delay, retry_max_delay_seconds)


## Retry is allowed only when the failure could plausibly resolve itself AND the
## route is safe to re-send.
##
## [b]The idempotency check is not redundant with transience.[/b] A grant of funds that
## timed out may already have been applied server-side, so re-sending it can
## credit a player twice — the failure being transient is exactly when that is
## most tempting and most dangerous. A route marked `retry_after_429` is sent again after
## that answer alone: nothing was done.
func _should_retry(state: Dictionary, result: FlockResult) -> bool:
	if int(state["attempt"]) + 1 >= int(state.get("attempts", max_attempts)):
		return false
	if result.error == null or not result.error.is_transient():
		return false
	var endpoint: Dictionary = state["endpoint"]
	return bool(endpoint["retryable"]) \
		or (result.error.status == 429 and bool(endpoint.get("retry_after_429", false)))


## Whether [param state] was sent under the configuration now in force.
func _is_current(state: Dictionary) -> bool:
	return int(state.get("configuration", _configuration)) == _configuration


## Whether the game cancelled the handle it holds for [param state], given to
## [method send] as its caller. The game was told nothing was done, so nothing more
## is sent: a purchase sent after it was cancelled would charge the player all the same.
static func _cancelled_by_game(state: Dictionary) -> bool:
	var caller: FlockRequest = state.get("caller")
	return caller != null and caller.was_cancelled()


static func _cancelled_by_game_failure() -> FlockResult:
	return FlockResult.fail(FlockError.CANCELLED,
		"The game cancelled this call while it waited to be sent, so nothing more was sent.")


func _complete(state: Dictionary, result: FlockResult) -> void:
	_running.erase(state["request"])
	(state["request"] as FlockRequest)._complete(result)
	_admit_next()


## Starts the next queued request, discarding any that were cancelled while they
## waited, and failing any made before a re-initialize.
##
## [b]Checking here is what makes cancellation actually save the call.[/b] The
## `completed` signal is deferred, so a request cancelled this frame is still in
## the queue when a slot frees on the same frame — but it is already `is_done()`,
## and sending it would spend a round trip on a result nothing can receive.
func _admit_next() -> void:
	while not _queue.is_empty():
		var next: Dictionary = _queue.pop_front()
		if (next["request"] as FlockRequest).is_done():
			continue
		if _cancelled_by_game(next):
			(next["request"] as FlockRequest)._complete(_cancelled_by_game_failure())
			continue
		if not _is_current(next):
			# Its address is the previous settings', and it would go out with the new API key.
			(next["request"] as FlockRequest)._complete(FlockResult.failure(FlockError.make(FlockError.CANCELLED,
				"Flock was initialized again before this request was sent, so it was not sent: it was made for the previous settings."
			).with_fix("Make the call again: it now goes to the server and API key Flock was initialized with.")))
			continue
		_start(next)
		return


# ── Headers, bodies, reachability ────────────────────────────────────────────

func _build_headers(has_body: bool) -> PackedStringArray:
	var headers := PackedStringArray()
	headers.append("Accept: application/json")
	if has_body:
		headers.append("Content-Type: application/json")
	headers.append("User-Agent: " + _USER_AGENT_FORMAT % [
		FlockVersion.SDK_VERSION, Engine.get_version_info().get("string", "unknown")])

	# Both are required on every operation in the API. The version header is sent
	# unconditionally rather than when set: the SDK refuses to initialize without
	# one, so an empty value here would mean the transport was built by hand, and
	# omitting the header would turn that into a misleading "not found" from the
	# server instead of the obvious empty value.
	headers.append("X-Flock-API-Key: " + api_key)
	headers.append("X-Game-Version-ID: " + game_version_id)
	return headers


## The headers [param state] goes out with, its sign-in the one it was first sent under.
func _headers_for(state: Dictionary) -> PackedStringArray:
	var headers := _build_headers(state["body"] != "")
	# The bearer rides along whenever there is one; the server decides if it
	# matters. Gating client-side would only invent rules the API does not have.
	var bearer := str(state.get("bearer", ""))
	if not bearer.is_empty():
		headers.append("Authorization: Bearer " + bearer)
	return headers


## Encodes a request body, [b]omitting null members rather than sending them
## empty[/b]. An explicit null and an absent key mean different things to the API.
##
## [b]Unless the route says otherwise.[/b] That convention holds for members the
## SDK itself composes, where a null means "the caller did not supply this". It
## is wrong for a body that carries author-supplied data, where a null is a
## value the player's row is meant to hold — and dropping it there does not
## produce a smaller request, it produces a rejected one. A route opts out with
## `strip_nulls: false` in [constant FlockEndpoints.ALL]; see the note on that
## table for the two that do and what the server answers otherwise.
func _encode_body(body: Variant, strip_nulls: bool = true) -> String:
	if body == null:
		return ""
	if typeof(body) == TYPE_DICTIONARY and strip_nulls:
		return JSON.stringify(_strip_nulls(body))
	return JSON.stringify(body)


func _strip_nulls(value: Variant) -> Variant:
	if typeof(value) == TYPE_DICTIONARY:
		var cleaned := {}
		for key in (value as Dictionary):
			var member: Variant = (value as Dictionary)[key]
			if member == null:
				continue
			cleaned[key] = _strip_nulls(member)
		return cleaned
	if typeof(value) == TYPE_ARRAY:
		var list := []
		for item in (value as Array):
			list.append(_strip_nulls(item))
		return list
	return value


func _query_string(query: Dictionary) -> String:
	if query.is_empty():
		return ""
	var parts := PackedStringArray()
	for key in query:
		var member: Variant = query[key]
		if member == null:
			continue
		parts.append("%s=%s" % [str(key).uri_encode(), str(member).uri_encode()])
	return "" if parts.is_empty() else "?" + "&".join(parts)


## Marks the server unreachable, starting or extending the offline window.
##
## [b]Re-armed on every connection failure, not only the first[/b], so a long
## outage keeps pushing the window out instead of lapsing halfway through it.
func _arm_offline() -> void:
	_offline_since_msec = Time.get_ticks_msec()
	_set_offline_signalled(true)
	_arm_lapse_check()


## Clears the latch outright. Called for any completed exchange — [b]error
## statuses included[/b], because a 500 proves the server answered. This is
## deliberately not a platform connectivity query: those lie about captive
## portals and say nothing about whether this API in particular is reachable.
func _clear_offline() -> void:
	_offline_since_msec = -1
	_set_offline_signalled(false)


func _set_offline_signalled(offline: bool) -> void:
	if _offline_signalled == offline:
		return
	_offline_signalled = offline
	offline_changed.emit(offline)


## Schedules the signal that reports the window lapsing.
##
## [method is_likely_offline] expires on its own by comparing timestamps, but a
## signal needs something to fire it, and an idle client makes no requests to
## notice with. Without this the getter and the last-emitted signal would
## disagree for as long as the game stayed quiet. Best-effort: a client outside
## the tree has no timer to use, and reports the lapse on its next exchange.
func _arm_lapse_check(delay_seconds: float = -1.0) -> void:
	if not is_inside_tree():
		return
	var wait := delay_seconds if delay_seconds >= 0.0 else offline_grace_seconds
	# Real time, like is_likely_offline(): a game paused with Engine.time_scale = 0 still
	# hears the server is back.
	get_tree().create_timer(wait, true, false, true).timeout.connect(_on_lapse_check, CONNECT_ONE_SHOT)


func _on_lapse_check() -> void:
	if _offline_since_msec < 0:
		return  # A completed exchange already cleared it.
	var remaining := offline_grace_seconds - (Time.get_ticks_msec() - _offline_since_msec) / 1000.0
	if remaining > 0.0:
		# Re-armed by a newer failure since this timer started; wait out the rest.
		_arm_lapse_check(remaining)
		return
	_offline_since_msec = -1
	_set_offline_signalled(false)


func _method_of(verb: String) -> int:
	match verb:
		"GET": return HTTPClient.METHOD_GET
		"POST": return HTTPClient.METHOD_POST
		"PUT": return HTTPClient.METHOD_PUT
		"PATCH": return HTTPClient.METHOD_PATCH
		"DELETE": return HTTPClient.METHOD_DELETE
	return HTTPClient.METHOD_GET


func _log(message: String) -> void:
	# Bodies are never logged: sign-in carries a password and everything else
	# carries a bearer token.
	if verbose_logging:
		print("[Flock] ", message)
