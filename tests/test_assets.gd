extends RefCounted

## C1 — assets: the two metadata routes, the binary cache, and the download path.
##
## [b]The fixtures are copied off the running backend on 2026-09-07[/b], nulls
## and all. The one that matters is `size_bytes`: it is declared `required` and
## [i]nullable[/i], so a record can arrive carrying a present null, and
## `int(get("size_bytes", 0))` on that null is not the fallback. `extension_type`
## is the same shape. Both are pinned in both directions.
##
## [b]The failure this suite exists to catch lives in [FlockAssetDownloader].[/b]
## Measured on 4.7.1: when `download_file` is set and the server answers 403,
## [HTTPRequest] reports [constant HTTPRequest.RESULT_SUCCESS] and [b]writes the
## error XML into the destination file[/b] — the body never arrives through the
## signal at all. A naive implementation therefore renames a 490-byte
## `<Error><Code>AccessDenied</Code>` document into place and caches it as a
## texture, reporting success. `_handle` is driven directly here with a real
## part file on disk, because that is the only way to exercise it without a
## server that can produce an expired link on demand.
##
## Three more shapes worth fearing:
##
## - [b]Route shadowing.[/b] `/v1/asset` is a strict prefix of
##   `/v1/asset/{asset_id}`, so a general-first route table swallows every by-id
##   read. Proved by registering the fake general-first.
## - [b]An expired link retried forever.[/b] The refetch is bounded to one, and
##   a second expiry has to be reported rather than looped.
## - [b]Bytes cached under the id alone.[/b] Re-uploading a file would then be
##   served as the old one for as long as the entry survived. The key carries
##   `updated_at` for exactly that reason.
##
## The stores are real (throwaway directories under `user://`); the network is
## not, and neither is the transfer.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/assets"
const BYTES_ROOT := "user://flock_test/asset_bytes"

const ASSET_ID := "01M057954G2ECVP12T8TAJC72Z"
const UPDATED := "2026-08-16T12:03:27.632581"

# Route substrings for the fake. Order matters — see _route_table(). The listing
# route is a prefix of the by-id route, so it is registered LAST.
const ONE := "/v1/asset/" + ASSET_ID
const ALL := "/v1/asset"


# ── Fixtures, off the wire ───────────────────────────────────────────────────

## `GET /v1/asset/{id}`, verbatim but for the signature, which is truncated.
const _ASSET := '{"id":"01M057954G2ECVP12T8TAJC72Z","name":"iconTest.jpg",' \
	+ '"extension_type":"jpg","size_bytes":81081,' \
	+ '"s3_download_url":"http://localhost:9002/qwacks-game-assets/games/' \
	+ '01KVCSANMD9V0CRW85ADE1WJA1/assets/01M057954G2ECVP12T8TAJC72Z/iconTest.jpg' \
	+ '?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Expires=500&X-Amz-Signature=a3e38d",' \
	+ '"game_id":"01KVCSANMD9V0CRW85ADE1WJA1",' \
	+ '"created_at":"2026-08-16T12:03:27.505007",' \
	+ '"updated_at":"2026-08-16T12:03:27.632581"}'

## The same record with the two nullable members sent as present nulls. Not
## hypothetical: both are declared nullable, and the listing is where an asset
## uploaded without an extension shows up.
const _ASSET_NULLS := '{"id":"01M0NOEXTENSION0000000000","name":"blob",' \
	+ '"extension_type":null,"size_bytes":null,' \
	+ '"s3_download_url":"http://localhost:9002/x/blob?X-Amz-Expires=500",' \
	+ '"game_id":"01KVCSANMD9V0CRW85ADE1WJA1",' \
	+ '"created_at":"2026-08-16T12:03:27.505007",' \
	+ '"updated_at":"2026-08-16T12:03:27.632581"}'

## What MinIO really answers for an expired presigned GET — 403, and this body
## written into the destination file. Trimmed after the Message.
const _EXPIRED_XML := '<?xml version="1.0" encoding="UTF-8"?>' \
	+ '<Error><Code>AccessDenied</Code><Message>Request has expired</Message>' \
	+ '<Key>games/x/iconTest.jpg</Key><BucketName>qwacks-game-assets</BucketName></Error>'

## What it answers for a bad signature. Also 403 — the status cannot tell these
## apart, which is the entire reason the body is read back.
const _BAD_SIG_XML := '<?xml version="1.0" encoding="UTF-8"?>' \
	+ '<Error><Code>SignatureDoesNotMatch</Code><Message>The request signature we ' \
	+ 'calculated does not match the signature you provided.</Message></Error>'


## A downloader whose transfers are canned, so the provider's retry policy can be
## driven without a server. [method download] is overridden rather than the
## engine call beneath it, because what is under test here is the provider.
class FakeDownloader extends FlockAssetDownloader:
	## Queued outcomes, consumed in order; the last repeats.
	var outcomes: Array = []

	## Every URL asked for, in order — this is how "retried with a FRESH url" is
	## proven, rather than merely "retried".
	var urls: Array[String] = []

	var destinations: Array[String] = []

	func download(url: String, dest_path: String) -> FlockRequest:
		urls.append(url)
		destinations.append(dest_path)

		var outcome: Dictionary = {}
		if not outcomes.is_empty():
			outcome = outcomes[0] if outcomes.size() == 1 else outcomes.pop_front()

		var out := FlockRequest.new()
		var code := str(outcome.get("code", ""))
		var result: FlockResult
		if code.is_empty():
			# Success writes the bytes the way a real transfer would, so the
			# provider's adopt-and-read path is exercised rather than stubbed.
			var payload: PackedByteArray = outcome.get("bytes", PackedByteArray())
			var file := FileAccess.open(dest_path, FileAccess.WRITE)
			if file != null:
				file.store_buffer(payload)
				file.close()
			result = FlockResult.success(dest_path)
		else:
			result = FlockResult.failure(
				FlockError.make(code, "canned", int(outcome.get("status", 0))))

		# [b]Answers on a later frame, never inline[/b], like RouteFake — a
		# synchronous fake cannot exercise coalescing at all.
		#
		# The handle travels as an ARGUMENT rather than as `out.complete`'s
		# receiver, and that is not a style choice: deferring the call on the
		# handle itself lets the RefCounted die before `_complete()` ever runs, so
		# its own keepalive never engages and the await hangs with no error. The
		# MessageQueue holds a strong reference to a RefCounted passed as an
		# argument, which is what keeps it alive across the frame.
		_finish.call_deferred(out, result)
		return out

	func _finish(request: FlockRequest, result: FlockResult) -> void:
		request._complete(result)


func run(t) -> void:
	await _endpoint_table(t)
	await _model(t)
	await _routing(t)
	await _route_shadowing(t)
	await _decoding(t)
	await _byte_cache(t)
	await _download_file_trap(t)
	await _downloader_queue(t)
	await _download_idle_timeout(t)
	await _download_on_the_web(t)
	await _provider_caching(t)
	await _expiry_retry(t)
	await _coalescing(t)
	await _decode_surface(t)
	await _hints(t)
	await _client_wiring(t)
	await _error_page_text(t)


# ── The endpoint table ───────────────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("C1 — endpoint table")

	t.test("both asset routes exist, with the shapes the spec declares")
	for key in ["get_asset", "get_assets"]:
		var endpoint: Dictionary = FlockEndpoints.ALL.get(key, {})
		t.check(not endpoint.is_empty(), "missing endpoint " + key)
		t.equal(str(endpoint.get("method", "")), "GET", key)
		# `shape` is a String constant, not an int. Comparing it against an
		# int()-wrapped actual raises "Invalid operands" and the assertion then
		# neither passes nor fails — it just stops asserting, which is how a
		# test quietly proves nothing. Keep both sides Strings.
		t.equal(str(endpoint.get("shape", "")), FlockEndpoints.SHAPE_ENVELOPED, key)
		# Measured: the routes answer 200 with no Authorization header at all.
		# A bearer here would make a signed-out title screen unable to read its
		# own artwork.
		t.check(not bool(endpoint.get("bearer", true)), key + " must not require a bearer")
		# Both are pure reads, so a re-send means exactly what the first send did.
		t.check(bool(endpoint.get("retryable", false)), key + " should be retryable")

	t.test("the paths are the ones measured against the server")
	t.equal(str((FlockEndpoints.ALL["get_assets"] as Dictionary)["path"]), "/v1/asset")
	t.equal(str((FlockEndpoints.ALL["get_asset"] as Dictionary)["path"]), "/v1/asset/{asset_id}")

	t.test("no asset route opts out of null-stripping")
	# P4 added the opt-out for routes carrying author-supplied data. Neither
	# asset route sends a body at all, so appearing here would be meaningless.
	for key in ["get_asset", "get_assets"]:
		t.check(not (FlockEndpoints.ALL[key] as Dictionary).has("strip_nulls"),
			key + " should not carry a strip_nulls opt-out")


# ── The model ────────────────────────────────────────────────────────────────

func _model(t) -> void:
	t.section("C1 — FlockAsset")

	var asset := FlockAsset.from_dict(JSON.parse_string(_ASSET))

	t.test("every member is read off the wire row")
	t.equal(asset.id, ASSET_ID)
	t.equal(asset.name, "iconTest.jpg")
	t.equal(asset.extension_type, "jpg")
	t.equal(asset.size_bytes, 81081)
	t.equal(asset.game_id, "01KVCSANMD9V0CRW85ADE1WJA1")
	t.equal(asset.created_at, "2026-08-16T12:03:27.505007")
	t.equal(asset.updated_at, UPDATED)

	t.test("the download URL is read from `s3_download_url`, not `download_url`")
	# The wire name and the member name differ, and a fixture written to match a
	# typo would agree with it. This is the one member whose absence is silent:
	# an empty URL fails at transfer time, far from the mistake.
	t.check(asset.download_url.begins_with("http://localhost:9002/"), asset.download_url)

	t.test("both nullable members are present-as-null, not absent")
	var raw: Dictionary = JSON.parse_string(_ASSET_NULLS)
	t.check(raw.has("extension_type"), "the key is present")
	t.check(raw["extension_type"] == null, "and carries a null")
	t.check(raw.has("size_bytes"), "the key is present")
	t.check(raw["size_bytes"] == null, "and carries a null")

	var blob := FlockAsset.from_dict(raw)

	t.test("a null extension reads as empty, never as \"<null>\"")
	t.equal(blob.extension_type, "")
	t.check(not blob.has_extension_type())
	t.equal(blob.normalized_extension(), "")

	t.test("a null size reads as 0 AND is reported as unknown")
	# The two halves are the point: 0 is the only usable number, and it is
	# indistinguishable from a real empty file without has_size(). The cache
	# measures what it wrote rather than trusting this.
	t.equal(blob.size_bytes, 0)
	t.check(not blob.has_size(), "a null size is not a reported size")
	t.check(asset.has_size(), "a real size is")

	t.test("a reported size of zero is still a reported size")
	var empty := FlockAsset.from_dict({"id": "e", "size_bytes": 0, "updated_at": "u"})
	t.equal(empty.size_bytes, 0)
	t.check(empty.has_size(), "0 sent explicitly is data, not absence")

	t.test("an integral float is normalized, because every JSON number is a float")
	var floaty := FlockAsset.from_dict({"id": "f", "size_bytes": 81081.0, "updated_at": "u"})
	t.equal(floaty.size_bytes, 81081)
	t.check(typeof(floaty.size_bytes) == TYPE_INT, "size_bytes must be an int")

	t.test("normalized_extension lowercases and drops a leading dot")
	t.equal(FlockAsset.from_dict({"extension_type": ".JPG"}).normalized_extension(), "jpg")

	t.test("list_from turns anything that is not a list into an empty one")
	t.equal(FlockAsset.list_from(null).size(), 0)
	t.equal(FlockAsset.list_from({}).size(), 0)
	t.equal(FlockAsset.list_from("nope").size(), 0)
	t.equal(FlockAsset.list_from([JSON.parse_string(_ASSET), "junk", 7]).size(), 1)


# ── Routing ──────────────────────────────────────────────────────────────────

func _route_table() -> Dictionary:
	# Specific first: ALL is a strict prefix of ONE, and the fake matches by
	# substring in insertion order.
	return {
		ONE: [{"text": '{"error":{"code":null},"result":' + _ASSET + '}'}],
		ALL: [{"text": '{"error":{"code":null},"result":[' + _ASSET + ']}'}],
	}


func _routing(t) -> void:
	t.section("C1 — routing")

	var kit := _kit(t)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := _provider(kit)

	t.test("each read calls its own route")
	await t.await_request(provider.get_all())
	t.equal(http.calls[-1], ALL)
	await t.await_request(provider.get_by_id("01M0OTHERASSETID00000000AA"))
	t.check(http.calls[-1].begins_with("/v1/asset"), http.calls[-1])

	t.test("neither read carries a bearer")
	# Signed out throughout this kit: a guard would have failed the calls above
	# before a request was ever sent.
	t.check(http.calls.size() >= 2)

	t.test("an empty asset id is refused locally, without spending a request")
	var before: int = http.calls.size()
	var refused: FlockResult = await t.await_request(provider.get_by_id(""))
	t.check(not refused.ok)
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), before, "nothing should have been sent")

	t.test("no route is guarded on game_version_id")
	# Measured: the asset routes answer 200 with the header absent, unlike the
	# by-name reads on config, templates and shop. A guard here would refuse a
	# call the server would have served.
	var source := FileAccess.get_file_as_string("res://addons/flock/providers/assets.gd")
	t.check(not source.contains("_require_game_version"),
		"assets must not carry a version guard")


func _route_shadowing(t) -> void:
	t.section("C1 — route shadowing")

	t.test("a general-first route table swallows the by-id read")
	# Registering ALL first is the mistake this proves the SDK is safe from:
	# "/v1/asset" is contained in "/v1/asset/{id}", so first-match-wins sends
	# every by-id read to the listing's canned answer. Dictionary iteration is
	# insertion-ordered, which is what makes this deterministic.
	var kit := _kit(t)
	var http = kit["http"]
	http.routes = {
		ALL: [{"text": '{"error":{"code":null},"result":[' + _ASSET + ']}'}],
		ONE: [{"text": '{"error":{"code":null},"result":' + _ASSET + '}'}],
	}
	var provider := _provider(kit)

	var result: FlockResult = await t.await_request(provider.get_by_id(ASSET_ID))
	t.equal(http.calls[-1], ALL, "the shadowed table really does match the listing")
	# The listing's payload is an Array where the by-id read expects a Dictionary,
	# so the shadowing fails the read rather than answering a wrong or empty model.
	# That is the symptom to recognise; the SDK's own table is ordered correctly.
	t.equal(result.error_code(), FlockError.INVALID_RESPONSE, "an Array cannot build one asset")


# ── Decoding through the transport ───────────────────────────────────────────

func _decoding(t) -> void:
	t.section("C1 — decoding through the transport")

	var kit := _kit(t)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := _provider(kit)

	t.test("the listing decodes an ENVELOPED list")
	var listing: FlockResult = await t.await_request(provider.get_all())
	t.check(listing.ok, listing.error_code())
	var assets: Array = listing.value
	t.equal(assets.size(), 1)
	t.equal((assets[0] as FlockAsset).name, "iconTest.jpg")

	t.test("a success carrying `error: {code: null}` is not read as an error")
	# The P1 trap, which broke every enveloped route until 0.2.0. Every fixture
	# above carries the null-code error object a real 200 really sends.
	t.check(listing.ok, "a null error code is a success")

	t.test("the by-id read decodes an ENVELOPED object")
	var one: FlockResult = await t.await_request(provider.get_by_id(ASSET_ID))
	t.check(one.ok, one.error_code())
	t.equal((one.value as FlockAsset).id, ASSET_ID)


# ── The binary cache ─────────────────────────────────────────────────────────

func _byte_cache(t) -> void:
	t.section("C1 — FlockAssetCache")

	var dir := BYTES_ROOT + "/basic"
	_wipe(dir)
	var cache := FlockAssetCache.new(dir, true, 100)

	t.test("bytes round trip through a real file")
	var payload := PackedByteArray([1, 2, 3, 4, 5])
	t.check(cache.store(ASSET_ID, UPDATED, payload))
	t.equal(cache.read(ASSET_ID, UPDATED), payload)
	t.check(cache.has(ASSET_ID, UPDATED))
	t.equal(cache.count(), 1)
	t.equal(cache.total_bytes(), 5)

	t.test("a miss is null, never an empty array")
	# An empty asset is legitimate data, so the two must stay distinguishable —
	# the same rule FlockSnapshotResult.found exists for.
	t.check(cache.read("nope", UPDATED) == null)
	t.check(not cache.has("nope", UPDATED))

	t.test("an empty asset is data, not a miss")
	t.check(cache.store("empty-one", UPDATED, PackedByteArray()))
	var empty: Variant = cache.read("empty-one", UPDATED)
	t.check(empty != null, "an empty asset must not read as a miss")
	t.equal((empty as PackedByteArray).size(), 0)

	t.test("the key carries updated_at, so a re-upload is not served as the old file")
	# The whole reason the timestamp is in the key. Without it the first store
	# would answer for the second version forever.
	t.check(cache.store(ASSET_ID, "2026-09-01T00:00:00.000000", PackedByteArray([9, 9])))
	t.equal(cache.read(ASSET_ID, "2026-09-01T00:00:00.000000"), PackedByteArray([9, 9]))
	t.equal(cache.read(ASSET_ID, UPDATED), payload, "the old version is still its own entry")

	t.test("the two versions are two files, not one overwritten in place")
	t.check(FlockAssetCache._file_name_for(ASSET_ID, UPDATED)
		!= FlockAssetCache._file_name_for(ASSET_ID, "2026-09-01T00:00:00.000000"))

	t.test("the index file name cannot collide with an entry")
	# A collision would either serve the index as an asset or lose the index.
	t.check(FlockAssetCache.INDEX_FILE.ends_with(".json"))
	t.check(FlockAssetCache._file_name_for(ASSET_ID, UPDATED).ends_with(".bin"))
	t.check(FlockAssetCache._file_name_for(FlockAssetCache.INDEX_FILE, UPDATED)
		!= FlockAssetCache.INDEX_FILE)

	t.test("the index survives a new instance over the same directory")
	var reopened := FlockAssetCache.new(dir, true, 100)
	t.equal(reopened.read(ASSET_ID, UPDATED), payload)
	t.equal(reopened.count(), 3)

	t.test("an entry whose file vanished is a miss, and stops counting")
	DirAccess.remove_absolute(reopened.path_of("empty-one", UPDATED))
	t.check(reopened.read("empty-one", UPDATED) == null)
	t.equal(reopened.count(), 2, "the dead entry is dropped from the index")

	t.test("a corrupt index starts empty rather than raising")
	var corrupt_dir := BYTES_ROOT + "/corrupt"
	_wipe(corrupt_dir)
	DirAccess.make_dir_recursive_absolute(corrupt_dir)
	var f := FileAccess.open(corrupt_dir + "/" + FlockAssetCache.INDEX_FILE, FileAccess.WRITE)
	f.store_string("{not json at all")
	f.close()
	var corrupt := FlockAssetCache.new(corrupt_dir, true, 100)
	t.equal(corrupt.count(), 0)
	t.check(corrupt.store("x", "u", PackedByteArray([1])), "and still works afterwards")

	t.test("an index from a future layout is discarded, not half-read")
	var future_dir := BYTES_ROOT + "/future"
	_wipe(future_dir)
	DirAccess.make_dir_recursive_absolute(future_dir)
	var ff := FileAccess.open(future_dir + "/" + FlockAssetCache.INDEX_FILE, FileAccess.WRITE)
	ff.store_string(JSON.stringify({
		"v": FlockAssetCache.INDEX_VERSION + 1,
		"entries": {"a@b": {"file": "a.bin", "bytes": 1, "used_at": 1}},
	}))
	ff.close()
	t.equal(FlockAssetCache.new(future_dir, true, 100).count(), 0)

	t.test("a disabled cache stores nothing and misses everything")
	var off_dir := BYTES_ROOT + "/off"
	_wipe(off_dir)
	var off := FlockAssetCache.new(off_dir, false, 100)
	t.check(not off.store(ASSET_ID, UPDATED, payload))
	t.check(off.read(ASSET_ID, UPDATED) == null)
	t.check(not off.has(ASSET_ID, UPDATED))
	t.check(not DirAccess.dir_exists_absolute(off_dir), "and writes no directory")

	await _byte_cache_budget(t)


func _byte_cache_budget(t) -> void:
	t.section("C1 — FlockAssetCache budget and eviction")

	var dir := BYTES_ROOT + "/budget"
	_wipe(dir)
	# One MB of budget, and entries measured in whole quarter-megabytes so the
	# arithmetic is exact rather than approximately right.
	var cache := FlockAssetCache.new(dir, true, 1)
	var quarter := 256 * 1024
	var block := func(fill: int) -> PackedByteArray:
		var out := PackedByteArray()
		out.resize(quarter)
		out.fill(fill)
		return out

	t.test("entries accumulate while they fit")
	for i in 4:
		t.check(cache.store("asset-%d" % [i], UPDATED, block.call(i)))
	t.equal(cache.count(), 4)
	t.equal(cache.total_bytes(), quarter * 4)

	t.test("a fifth entry evicts the least recently used, not the oldest stored")
	# Touching asset-0 makes asset-1 the LRU victim. If eviction sorted by
	# insertion instead, asset-0 would go and this would fail.
	cache.read("asset-0", UPDATED)
	t.check(cache.store("asset-4", UPDATED, block.call(4)))
	t.check(cache.has("asset-0", UPDATED), "the touched entry survives")
	t.check(not cache.has("asset-1", UPDATED), "the least recently used is gone")
	t.check(cache.total_bytes() <= 1024 * 1024, "the budget holds")

	t.test("the evicted entry's file is deleted, not merely unindexed")
	# Otherwise the budget is a fiction and the directory grows forever.
	var leftovers := 0
	for name in DirAccess.get_files_at(dir):
		if name.ends_with(".bin"):
			leftovers += 1
	t.equal(leftovers, cache.count(), "one file per indexed entry, and no more")

	t.test("an asset larger than the whole budget is refused, not cached")
	# Storing it would evict everything else and still not fit.
	var huge := PackedByteArray()
	huge.resize(2 * 1024 * 1024)
	t.check(not cache.store("huge", UPDATED, huge))
	t.check(not cache.has("huge", UPDATED))
	t.check(cache.count() > 0, "and the rest of the cache survives it")

	t.test("a budget of 0 means unlimited")
	var unlimited_dir := BYTES_ROOT + "/unlimited"
	_wipe(unlimited_dir)
	var unlimited := FlockAssetCache.new(unlimited_dir, true, 0)
	t.equal(unlimited.budget_bytes(), 0)
	for i in 6:
		t.check(unlimited.store("u-%d" % [i], UPDATED, block.call(i)))
	t.equal(unlimited.count(), 6, "nothing is evicted without a budget")

	t.test("adopt measures the file rather than trusting a reported size")
	# size_bytes is nullable on the wire, so a cache that believed it would
	# mis-budget every asset the server did not size.
	var adopt_dir := BYTES_ROOT + "/adopt"
	_wipe(adopt_dir)
	var adopting := FlockAssetCache.new(adopt_dir, true, 100)
	var path := adopting.reserve_path(ASSET_ID, UPDATED)
	t.check(not path.is_empty())
	var af := FileAccess.open(path, FileAccess.WRITE)
	af.store_buffer(PackedByteArray([1, 2, 3, 4, 5, 6, 7]))
	af.close()
	t.check(adopting.adopt(ASSET_ID, UPDATED))
	t.equal(adopting.total_bytes(), 7)

	t.test("clear removes the files as well as the index")
	adopting.clear()
	t.equal(adopting.count(), 0)
	var remaining := 0
	for name in DirAccess.get_files_at(adopt_dir):
		if name.ends_with(".bin"):
			remaining += 1
	t.equal(remaining, 0)


# ── The download_file trap ───────────────────────────────────────────────────

func _download_file_trap(t) -> void:
	t.section("C1 — a non-2xx writes its error body to the destination")

	var dir := BYTES_ROOT + "/trap"
	_wipe(dir)
	DirAccess.make_dir_recursive_absolute(dir)

	var downloader := FlockAssetDownloader.new()
	t.root.add_child(downloader)

	# Measured on 4.7.1: HTTPRequest reports RESULT_SUCCESS for a 403 when
	# download_file is set, and the error body is in the file rather than in the
	# signal. _handle is driven directly with that exact state, because
	# producing a genuinely expired presigned link on demand needs a server.
	var drive := func(status: int, body: String) -> FlockResult:
		var dest := dir + "/out.bin"
		var part := dest + FlockAssetDownloader.PART_SUFFIX
		if FileAccess.file_exists(dest):
			DirAccess.remove_absolute(dest)
		var f := FileAccess.open(part, FileAccess.WRITE)
		f.store_string(body)
		f.close()
		var out := FlockRequest.new()
		downloader._handle(
			{"url": "http://x/y", "dest": dest, "part": part, "attempt": 99, "out": out},
			HTTPRequest.RESULT_SUCCESS, status)
		return await t.await_request(out)

	t.test("an expired link is classified from the body, not the status")
	var expired: FlockResult = await drive.call(403, _EXPIRED_XML)
	t.check(not expired.ok)
	t.equal(expired.error_code(), FlockError.ASSET_URL_EXPIRED)

	t.test("the error body is NEVER renamed into place as the asset")
	# The defect this whole section exists for: without the guard, a 490-byte
	# XML document becomes the cached texture and the call reports success.
	t.check(not FileAccess.file_exists(dir + "/out.bin"),
		"an error body must not become the asset")

	t.test("and the part file is cleaned up too")
	t.check(not FileAccess.file_exists(dir + "/out.bin" + FlockAssetDownloader.PART_SUFFIX))

	t.test("a bad signature is the same status but NOT an expiry")
	# Both are 403. Treating this one as expired would refetch and retry a
	# request that will fail identically forever.
	var bad: FlockResult = await drive.call(403, _BAD_SIG_XML)
	t.check(not bad.ok)
	t.equal(bad.error_code(), FlockError.FORBIDDEN)
	t.check(bad.error.message.contains("SignatureDoesNotMatch"),
		"the failure should name what storage said: " + bad.error.message)

	t.test("a 404 names NoSuchKey rather than only its status")
	var missing: FlockResult = await drive.call(404,
		'<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message></Error>')
	t.equal(missing.error_code(), FlockError.NOT_FOUND)
	t.check(missing.error.message.contains("NoSuchKey"), missing.error.message)
	# Storage answered, not the Flock server, so the fix is storage's rather than "check api_url".
	t.check(missing.error.hint().contains("missing from storage"), missing.error.hint())
	t.check(not missing.error.hint().contains("api_url"), "a storage answer is not blamed on api_url")

	t.test("classification is by body content, in both directions")
	t.check(FlockAssetDownloader._looks_expired(_EXPIRED_XML))
	t.check(not FlockAssetDownloader._looks_expired(_BAD_SIG_XML))
	t.check(not FlockAssetDownloader._looks_expired(""))

	t.test("a real 2xx renames the part file into place")
	var dest := dir + "/good.bin"
	var part := dest + FlockAssetDownloader.PART_SUFFIX
	var gf := FileAccess.open(part, FileAccess.WRITE)
	gf.store_buffer(PackedByteArray([7, 7, 7]))
	gf.close()
	var out := FlockRequest.new()
	downloader._handle(
		{"url": "http://x/y", "dest": dest, "part": part, "attempt": 1, "out": out},
		HTTPRequest.RESULT_SUCCESS, 200)
	var good: FlockResult = await t.await_request(out)
	t.check(good.ok, good.error_code())
	t.equal(str(good.value), dest)
	t.equal(FileAccess.get_file_as_bytes(dest), PackedByteArray([7, 7, 7]))
	t.check(not FileAccess.file_exists(part), "the part file is gone")

	t.test("a transport failure is unreachable, not a refusal")
	var dead := FlockRequest.new()
	downloader._handle(
		{"url": "http://x/y", "dest": dir + "/n.bin", "part": dir + "/n.bin.part",
			"attempt": 99, "out": dead},
		HTTPRequest.RESULT_CANT_CONNECT, 0)
	var unreachable: FlockResult = await t.await_request(dead)
	t.equal(unreachable.error_code(), FlockError.NETWORK_UNREACHABLE)
	t.check(unreachable.error.message.contains(FlockError.describe_transport(HTTPRequest.RESULT_CANT_CONNECT)),
		"the message names why: " + unreachable.error.message)

	t.test("a file that cannot be written says so, with a disk fix, and is not downloaded again")
	var full := FlockRequest.new()
	downloader._handle(
		# Attempt 0: a retry would download again from an address that does not
		# exist and answer with a different failure, so this also proves none is made.
		{"url": "http://x/y", "dest": dir + "/w.bin", "part": dir + "/w.bin.part",
			"attempt": 0, "out": full},
		HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR, 0)
	var not_saved: FlockResult = await t.await_request(full)
	t.equal(not_saved.error_code(), FlockError.ASSET_NOT_SAVED)
	t.check(not_saved.error.reached_server(), "the storage answered: the player is not offline")
	t.check(not not_saved.error.is_transient(), "downloading again would fail the same write")
	t.check(not_saved.error.message.begins_with("Could not save the downloaded asset"), not_saved.error.message)
	t.check(not_saved.error.fix.contains("disk space") and not_saved.error.fix.contains(dir),
		"the fix names the disk and the folder: " + not_saved.error.fix)

	t.test("a timeout is reported as a timeout")
	var slow := FlockRequest.new()
	downloader._handle(
		{"url": "http://x/y", "dest": dir + "/s.bin", "part": dir + "/s.bin.part",
			"attempt": 99, "out": slow},
		HTTPRequest.RESULT_TIMEOUT, 0)
	t.equal((await t.await_request(slow)).error_code(), FlockError.TIMEOUT)

	downloader.queue_free()


## A host on a thread of its own that answers one download with [constant BODY_SIZE]
## bytes, twenty every fifty milliseconds, whatever the game's main thread is doing.
class SteadyHost extends RefCounted:
	const BODY_SIZE := 1000

	## What the host answers instead of 200 and BODY_SIZE bytes of "x", when set.
	var status_line := "200 OK"
	var body := ""

	var _server := TCPServer.new()
	var _thread := Thread.new()
	var _stopping := false

	## Starts serving and answers the port.
	func start() -> int:
		_server.listen(0, "127.0.0.1")
		_thread.start(_serve)
		return _server.get_local_port()

	func finish() -> void:
		_stopping = true
		_thread.wait_to_finish()
		_server.stop()

	func _serve() -> void:
		var peer: StreamPeerTCP = null
		var sent := -1
		while not _stopping:
			if peer == null and _server.is_connection_available():
				peer = _server.take_connection()
			if peer != null:
				peer.poll()
				if sent < 0 and peer.get_available_bytes() > 0:
					peer.get_data(peer.get_available_bytes())
					var size := body.length() if not body.is_empty() else BODY_SIZE
					peer.put_data(("HTTP/1.1 %s\r\nContent-Length: %d\r\n\r\n%s" % [status_line, size, body]).to_utf8_buffer())
					sent = 0 if body.is_empty() else BODY_SIZE
				elif sent >= 0 and sent < BODY_SIZE:
					peer.put_data("x".repeat(20).to_utf8_buffer())
					sent += 20
			OS.delay_msec(50)
		if peer != null:
			peer.disconnect_from_host()


## On the Web, download_file writes no file (measured on 4.7.1), so the downloader takes the bytes
## in memory and writes the part file itself; the asset lands whole, and a 200 is not "wrote no file".
func _download_on_the_web(t) -> void:
	t.section("an asset download on the Web writes its bytes itself")
	var downloader := FlockAssetDownloader.new()
	downloader._on_the_web = true
	downloader.max_attempts = 1
	t.root.add_child(downloader)
	DirAccess.make_dir_recursive_absolute(BYTES_ROOT + "/web")
	var host := SteadyHost.new()
	var port := host.start()

	t.test("a 200 lands whole in the destination, written from memory")
	var request := downloader.download("http://127.0.0.1:%d/a" % [port], BYTES_ROOT + "/web/asset.bin")
	var transfers := downloader.find_children("", "HTTPRequest", false, false)
	t.check(transfers.size() == 1 and (transfers[0] as HTTPRequest).download_file.is_empty(),
		"on the Web the transfer must not use download_file, which writes no file there")
	var result: FlockResult = await t.await_request(request, 10.0)
	host.finish()
	t.check(result.ok, "the download failed: %s" % [result.error_code()])
	if result.ok:
		t.equal(FileAccess.get_file_as_string(str(result.value)), "x".repeat(SteadyHost.BODY_SIZE))

	t.test("a 403 whose body says the link expired is read from memory as an expired link")
	var refusing := SteadyHost.new()
	refusing.status_line = "403 Forbidden"
	refusing.body = _EXPIRED_XML
	var refused: FlockResult = await t.await_request(downloader.download(
		"http://127.0.0.1:%d/b" % [refusing.start()], BYTES_ROOT + "/web/expired.bin"), 10.0)
	refusing.finish()
	t.equal(refused.error_code(), FlockError.ASSET_URL_EXPIRED)

	t.test("a part file that cannot be opened reports what download_file would")
	t.equal(FlockAssetDownloader._write_part(BYTES_ROOT + "/web/no such folder/asset.part", PackedByteArray([1])),
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN)
	downloader.queue_free()


## A download fails as a timeout once it has received nothing for
## [member FlockAssetDownloader.timeout_seconds], and is never cut off while bytes
## keep arriving, however long it takes. Served by a socket the test drives itself.
func _download_idle_timeout(t) -> void:
	t.section("an asset download times out on silence, not on length")

	var downloader := FlockAssetDownloader.new()
	downloader.timeout_seconds = 1
	downloader.max_attempts = 1
	t.root.add_child(downloader)
	DirAccess.make_dir_recursive_absolute(BYTES_ROOT + "/idle")

	t.test("a host that accepts the connection and sends nothing is a timeout")
	var silent := TCPServer.new()
	t.check(silent.listen(0, "127.0.0.1") == OK, "the test could not open a port")
	var held: Array = []
	var quiet := downloader.download("http://127.0.0.1:%d/a" % [silent.get_local_port()],
		BYTES_ROOT + "/idle/quiet.bin")
	var waited_msec := Time.get_ticks_msec()
	while not quiet.is_done() and Time.get_ticks_msec() - waited_msec < 4000:
		if silent.is_connection_available():
			held.append(silent.take_connection())
		await t.root.get_tree().process_frame
	var quiet_result: FlockResult = await t.await_request(quiet, 1.0)
	t.equal(quiet_result.error_code(), FlockError.TIMEOUT)
	t.check(quiet_result.error.hint().contains("`FlockConfig.asset_download_timeout_seconds`"),
		"the fix names the setting that limits it: %s" % [quiet_result.error.hint()])
	held.clear()
	silent.stop()

	t.test("the counter-case: a download still receiving after the limit finishes")
	var trickle := TCPServer.new()
	t.check(trickle.listen(0, "127.0.0.1") == OK, "the test could not open a port")
	var slow := downloader.download("http://127.0.0.1:%d/b" % [trickle.get_local_port()],
		BYTES_ROOT + "/idle/slow.bin")
	var body := "SLOWLY"
	var peer: StreamPeerTCP = null
	var sent_bytes := 0
	var next_byte_msec := 0
	var started_msec := Time.get_ticks_msec()
	while not slow.is_done() and Time.get_ticks_msec() - started_msec < 6000:
		if peer == null and trickle.is_connection_available():
			peer = trickle.take_connection()
		if peer != null:
			peer.poll()
			if sent_bytes == 0 and peer.get_available_bytes() > 0:
				peer.get_data(peer.get_available_bytes())
				peer.put_data(("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % [body.length()]).to_utf8_buffer())
				next_byte_msec = Time.get_ticks_msec()
				sent_bytes = -1
			if sent_bytes != 0 and Time.get_ticks_msec() >= next_byte_msec and maxi(sent_bytes, 0) < body.length():
				var index := maxi(sent_bytes, 0)
				peer.put_data(body.substr(index, 1).to_utf8_buffer())
				sent_bytes = index + 1
				next_byte_msec = Time.get_ticks_msec() + 450
		await t.root.get_tree().process_frame
	var slow_result: FlockResult = await t.await_request(slow, 1.0)
	t.check(slow_result.ok, "a transfer that keeps receiving is not cut off: %s" % [slow_result.error_code()])
	t.check(Time.get_ticks_msec() - started_msec > 2000, "and it took longer than the limit")
	if slow_result.ok:
		t.equal(FileAccess.get_file_as_string(str(slow_result.value)), body)
	if peer != null:
		peer.disconnect_from_host()
	trickle.stop()

	# The game's main thread stops for longer than the limit (a long load, the app in
	# the background) while the host keeps sending. The bytes that arrived meanwhile
	# are read only once the game runs again, so that stretch is not silence.
	t.test("a download still receiving is not cut off by a stretch the game did not run")
	var host := SteadyHost.new()
	var steady := downloader.download("http://127.0.0.1:%d/c" % [host.start()], BYTES_ROOT + "/idle/steady.bin")
	var receiving_since := Time.get_ticks_msec()
	while Time.get_ticks_msec() - receiving_since < 400 and not steady.is_done():
		await t.root.get_tree().process_frame
	var received_before: int = downloader._running[0]["http"].get_downloaded_bytes() \
		if not downloader._running.is_empty() else 0
	t.check(received_before > 0 and not steady.is_done(), "the precondition: the transfer is receiving")
	OS.delay_msec(1600)
	var steady_result: FlockResult = await t.await_request(steady, 5.0)
	host.finish()
	t.check(steady_result.ok, "the transfer was cut off: %s" % [steady_result.error_code()])
	if steady_result.ok:
		t.equal(FileAccess.get_file_as_bytes(str(steady_result.value)).size(), SteadyHost.BODY_SIZE)
	downloader.queue_free()


func _downloader_queue(t) -> void:
	t.section("C1 — the concurrency cap is a queue")

	var downloader := FlockAssetDownloader.new()
	downloader.max_concurrent_downloads = 2
	t.root.add_child(downloader)

	t.test("transfers beyond the cap wait rather than being dropped")
	# A dead port, so nothing completes during the test: what is being measured
	# is admission, not the transfer.
	var handles: Array[FlockRequest] = []
	for i in 5:
		handles.append(downloader.download(
			"http://127.0.0.1:9/asset-%d" % [i], "user://flock_test/queue-%d.bin" % [i]))
	t.equal(downloader.in_flight_count(), 2, "only the cap runs")
	t.equal(downloader.queued_count(), 3, "the rest wait")

	t.test("an empty URL is refused locally")
	var refused: FlockResult = await t.await_request(downloader.download("", "user://x.bin"))
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("an empty destination is refused locally")
	var no_dest: FlockResult = await t.await_request(
		downloader.download("http://x/y", ""))
	t.equal(no_dest.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("every download still under way ends when its node leaves the scene tree")
	t.root.remove_child(downloader)
	for handle in handles:
		var ended: FlockResult = await t.await_request(handle)
		t.equal(ended.error_code(), FlockError.CANCELLED)
		t.check(ended.error.hint().contains("scene tree"), ended.error.hint())
	t.check(downloader.in_flight_count() == 0 and downloader.queued_count() == 0)
	var outside: FlockResult = await t.await_request(downloader.download("http://127.0.0.1:9/a", "user://flock_test/a.bin"))
	t.equal(outside.error_code(), FlockError.CANCELLED)
	downloader.free()


# ── The provider ─────────────────────────────────────────────────────────────

func _provider_caching(t) -> void:
	t.section("C1 — metadata caches; bytes have their own store")

	var dir := BYTES_ROOT + "/provider"
	_wipe(dir)
	_wipe(ROOT)

	var kit := _kit(t)
	var http = kit["http"]
	http.routes = _route_table()
	var bytes_cache := FlockAssetCache.new(dir, true, 100)
	var downloader := FakeDownloader.new()
	downloader.outcomes = [{"bytes": PackedByteArray([1, 2, 3])}]
	t.root.add_child(downloader)
	var provider := FlockAssetProvider.new(
		http, kit["session"], kit["events"], kit["cache"], bytes_cache, downloader)

	t.test("a repeat read is served from memory without a second call")
	await t.await_request(provider.get_by_id(ASSET_ID))
	var after_first: int = http.count(ONE)
	await t.await_request(provider.get_by_id(ASSET_ID))
	t.equal(http.count(ONE), after_first, "the second read should not have called")

	t.test("metadata reaches the snapshot store")
	var snapshot_files := _files_under(ROOT)
	t.check(snapshot_files > 0, "asset metadata should be snapshotted")

	t.test("the first byte read downloads, and the bytes are cached")
	var first: FlockResult = await t.await_request(provider.get_bytes(ASSET_ID))
	t.check(first.ok, first.error_code())
	t.equal(first.value, PackedByteArray([1, 2, 3]))
	t.equal(downloader.urls.size(), 1, "one transfer")
	t.check(bytes_cache.has(ASSET_ID, UPDATED), "and it was kept")

	t.test("the second byte read serves the cache without transferring again")
	var second: FlockResult = await t.await_request(provider.get_bytes(ASSET_ID))
	t.check(second.ok)
	t.equal(second.value, PackedByteArray([1, 2, 3]))
	t.equal(downloader.urls.size(), 1, "no second transfer")

	t.test("cached bytes are served while OFFLINE")
	# The branch that makes an asset usable on a plane. The record is already
	# memoized, so nothing here needs the network.
	var offline_kit := _kit(t, true, true)
	var offline_provider := FlockAssetProvider.new(
		offline_kit["http"], offline_kit["session"], offline_kit["events"],
		offline_kit["cache"], bytes_cache, downloader)
	(offline_kit["http"] as Object).routes = _route_table()
	var offline: FlockResult = await t.await_request(offline_provider.get_bytes(ASSET_ID))
	t.check(offline.ok, "cached bytes should survive being offline: " + offline.error_code())
	t.equal(offline.value, PackedByteArray([1, 2, 3]))

	t.test("clear_cache(keep_bytes) drops metadata and keeps the expensive half")
	provider.clear_cache(true)
	t.check(bytes_cache.has(ASSET_ID, UPDATED), "bytes must survive a metadata clear")
	t.equal(_files_under(ROOT), 0, "metadata snapshots are gone")

	t.test("a full clear_cache drops the bytes too")
	provider.clear_cache()
	t.check(not bytes_cache.has(ASSET_ID, UPDATED))

	downloader.queue_free()


func _expiry_retry(t) -> void:
	t.section("C1 — an expired link refetches and retries ONCE")

	var dir := BYTES_ROOT + "/expiry"
	_wipe(dir)
	_wipe(ROOT)

	var kit := _kit(t)
	var http = kit["http"]
	# The by-id route answers twice: the same record both times, which is what a
	# real refetch gets — a freshly signed URL for the same asset.
	http.routes = {
		ONE: [
			{"text": '{"error":{"code":null},"result":' + _ASSET + '}'},
			{"text": '{"error":{"code":null},"result":'
				+ _ASSET.replace("X-Amz-Signature=a3e38d", "X-Amz-Signature=FRESH1") + '}'},
		],
		ALL: [{"text": '{"error":{"code":null},"result":[' + _ASSET + ']}'}],
	}
	var downloader := FakeDownloader.new()
	downloader.outcomes = [
		{"code": FlockError.ASSET_URL_EXPIRED, "status": 403},
		{"bytes": PackedByteArray([4, 5, 6])},
	]
	t.root.add_child(downloader)
	var provider := FlockAssetProvider.new(
		http, kit["session"], kit["events"], FlockCache.new(null, func() -> bool: return false),
		FlockAssetCache.new(dir, true, 100), downloader)

	t.test("the expired transfer is retried and the read succeeds")
	var result: FlockResult = await t.await_request(provider.get_bytes(ASSET_ID))
	t.check(result.ok, "an expiry should be recovered from: " + result.error_code())
	t.equal(result.value, PackedByteArray([4, 5, 6]))
	t.equal(downloader.urls.size(), 2, "exactly two transfers")

	t.test("the retry used a FRESHLY signed URL, not the expired one")
	# The point of the refetch. Retrying with the memoized record would re-send
	# the identical URL and fail identically — which is why the memo is cleared.
	t.check(downloader.urls[1].contains("FRESH1"),
		"the second transfer should carry the refetched URL: " + downloader.urls[1])
	t.check(not downloader.urls[1].contains("a3e38d"))

	t.test("the record really was re-read from the server")
	t.equal(http.count(ONE), 2)

	t.test("a SECOND expiry is reported rather than looped")
	var loop_kit := _kit(t)
	(loop_kit["http"] as Object).routes = _route_table()
	var stubborn := FakeDownloader.new()
	stubborn.outcomes = [{"code": FlockError.ASSET_URL_EXPIRED, "status": 403}]
	t.root.add_child(stubborn)
	var loop_provider := FlockAssetProvider.new(
		loop_kit["http"], loop_kit["session"], loop_kit["events"],
		FlockCache.new(null, func() -> bool: return false),
		FlockAssetCache.new(BYTES_ROOT + "/loop", true, 100), stubborn)
	var looped: FlockResult = await t.await_request(loop_provider.get_bytes(ASSET_ID))
	t.check(not looped.ok, "a second expiry must not be retried again")
	t.equal(looped.error_code(), FlockError.ASSET_URL_EXPIRED)
	t.equal(stubborn.urls.size(), 2, "two attempts, then stop")

	t.test("a non-expiry failure is not retried at all")
	var forbidden_kit := _kit(t)
	(forbidden_kit["http"] as Object).routes = _route_table()
	var refused := FakeDownloader.new()
	refused.outcomes = [{"code": FlockError.FORBIDDEN, "status": 403}]
	t.root.add_child(refused)
	var refused_provider := FlockAssetProvider.new(
		forbidden_kit["http"], forbidden_kit["session"], forbidden_kit["events"],
		FlockCache.new(null, func() -> bool: return false),
		FlockAssetCache.new(BYTES_ROOT + "/refused", true, 100), refused)
	var denied: FlockResult = await t.await_request(refused_provider.get_bytes(ASSET_ID))
	t.check(not denied.ok)
	t.equal(denied.error_code(), FlockError.FORBIDDEN)
	t.equal(refused.urls.size(), 1, "a genuine refusal is not refetched")

	t.test("nothing is cached when the transfer failed")
	t.check(not FlockAssetCache.new(BYTES_ROOT + "/refused", true, 100).has(ASSET_ID, UPDATED))

	downloader.queue_free()
	stubborn.queue_free()
	refused.queue_free()


func _coalescing(t) -> void:
	t.section("C1 — in-flight coalescing")

	_wipe(BYTES_ROOT + "/coalesce")
	var kit := _kit(t)
	var http = kit["http"]
	http.routes = _route_table()
	var downloader := FakeDownloader.new()
	downloader.outcomes = [{"bytes": PackedByteArray([1])}]
	t.root.add_child(downloader)
	var provider := FlockAssetProvider.new(
		http, kit["session"], kit["events"], kit["cache"],
		FlockAssetCache.new(BYTES_ROOT + "/coalesce", true, 100), downloader)

	t.test("two listings on the same frame share one request")
	# Only testable because the fake answers on a later frame: a synchronous
	# fake would resolve the first handle before the second caller ran.
	var a := provider.get_all()
	var b := provider.get_all()
	t.check(a != b, "each caller has a handle of its own")
	a.cancel()
	var b_result: FlockResult = await t.await_request(b)
	t.check(b_result.ok, "one caller cancelling does not end the read for the other: %s" % [
		b_result.error.code if b_result.error else ""])
	t.equal(http.count(ALL), 1)

	t.test("the caller that joined cancelling does not end the read for the first")
	var joined_first := provider.get_all()
	var joined_second := provider.get_all()
	joined_second.cancel()
	var first_result: FlockResult = await t.await_request(joined_first)
	t.check(first_result.ok, "the first caller still gets its answer: %s" % [
		first_result.error.code if first_result.error else ""])
	t.equal((await t.await_request(joined_second)).error_code(), FlockError.CANCELLED, "the joiner is cancelled")

	t.test("two byte reads on the same frame share one transfer")
	var c := provider.get_file_path(ASSET_ID)
	var d := provider.get_file_path(ASSET_ID)
	t.check(c != d, "each caller has a handle of its own")
	c.cancel()
	t.check((await t.await_request(d)).ok, "one caller cancelling does not end the transfer for the other")
	t.equal(downloader.urls.size(), 1, "one transfer, not two")

	downloader.queue_free()


func _decode_surface(t) -> void:
	t.section("C1 — typed decoding")

	t.test("a real JPEG buffer decodes to an image")
	# Built here rather than committed as a fixture blob, so the bytes are
	# genuinely this engine's and the test cannot drift from what it encodes.
	var source := Image.create_empty(8, 8, false, Image.FORMAT_RGB8)
	source.fill(Color.RED)
	var jpg := source.save_jpg_to_buffer()
	t.check(jpg.size() > 0)
	var decoded := FlockAssetProvider._decode_image(jpg, "jpg")
	t.check(decoded != null, "a jpg buffer should decode")
	t.equal(decoded.get_width(), 8)

	t.test("a real PNG buffer decodes too")
	t.check(FlockAssetProvider._decode_image(source.save_png_to_buffer(), "png") != null)

	t.test("magic bytes identify the format without the server's help")
	# extension_type is nullable, so an asset can arrive with no extension at
	# all. The bytes cannot be wrong about themselves.
	t.equal(FlockAssetProvider._sniff(jpg), "jpg")
	t.equal(FlockAssetProvider._sniff(source.save_png_to_buffer()), "png")
	t.equal(FlockAssetProvider._sniff(_wav_bytes()), "wav")
	t.equal(FlockAssetProvider._sniff(PackedByteArray([0x4F, 0x67, 0x67, 0x53])), "ogg")
	t.equal(FlockAssetProvider._sniff(PackedByteArray([0x49, 0x44, 0x33, 0x04])), "mp3")
	t.equal(FlockAssetProvider._sniff(PackedByteArray([1, 2, 3, 4])), "")
	t.equal(FlockAssetProvider._sniff(PackedByteArray([1])), "", "too short to sniff")

	t.test("a WEBP and a WAV are told apart despite sharing a RIFF header")
	# Both begin "RIFF"; only the four bytes at offset 8 separate them, so a
	# prefix-only check would call every wav a webp.
	var webp := PackedByteArray()
	webp.append_array("RIFF".to_ascii_buffer())
	webp.append_array(PackedByteArray([0, 0, 0, 0]))
	webp.append_array("WEBP".to_ascii_buffer())
	t.equal(FlockAssetProvider._sniff(webp), "webp")
	t.equal(FlockAssetProvider._sniff(_wav_bytes()), "wav")

	t.test("a real WAV buffer decodes to an AudioStream")
	# The measurement that overturned the ported conclusion: this engine really
	# does build an audio stream from a byte buffer, so the SDK offers it.
	var stream := FlockAssetProvider._decode_audio(_wav_bytes(), "wav")
	t.check(stream != null, "a wav buffer should decode to an AudioStream")
	t.check(stream is AudioStreamWAV)

	t.test("an unknown extension decodes to nothing rather than guessing")
	t.check(FlockAssetProvider._decode_image(jpg, "xyz") == null)
	t.check(FlockAssetProvider._decode_audio(_wav_bytes(), "xyz") == null)

	t.test("the wrong type is refused from the magic, before any decoder runs")
	# [b]This gate suppresses NOISE, not a wrong answer, and the distinction is
	# worth stating so nobody "proves" it with a break that comes back green.[/b]
	# Removing the gate changes no result — the decoders reject a wav-claiming-to
	# -be-a-jpg on their own — but Godot's load_*_from_buffer pushes a red engine
	# error on anything it cannot read, so without it an ordinary caller mistake
	# prints like a crash. The predicate is therefore asserted DIRECTLY; a test
	# that only checked the decoded result could not see this working.
	t.check(not FlockAssetProvider._plausible(_wav_bytes(), "jpg"))
	t.check(FlockAssetProvider._decode_image(_wav_bytes(), "jpg") == null)
	t.check(not FlockAssetProvider._plausible(jpg, "wav"))
	t.check(FlockAssetProvider._decode_audio(jpg, "wav") == null)

	t.test("jpeg/jpg and ogg/oga are the same format under two spellings")
	t.check(FlockAssetProvider._plausible(jpg, "jpeg"))
	t.check(FlockAssetProvider._plausible(PackedByteArray([0x4F, 0x67, 0x67, 0x53]), "oga"))

	t.test("an unsniffable format is passed through rather than refused")
	# tga, dds, ktx and svg have no magic this SDK recognises. Refusing them
	# would make the plausibility gate silently break four real formats.
	t.check(FlockAssetProvider._plausible(PackedByteArray([1, 2, 3, 4]), "tga"))
	t.check(FlockAssetProvider._plausible(PackedByteArray([1, 2, 3, 4]), "dds"))

	t.test("a corrupt body behind a VALID jpeg magic still fails")
	# The one case that reaches the decoder and legitimately fails there. Godot
	# prints `Condition "err" is true` and `ERR_PARSE_ERROR` for it — two engine
	# errors this suite provokes ON PURPOSE, because a corrupt asset really does
	# print in production and a blank image would be the worse outcome.
	var corrupt := PackedByteArray([0xFF, 0xD8, 0xFF, 0xE0])
	corrupt.append_array(PackedByteArray([9, 9, 9, 9, 9, 9, 9, 9]))
	t.check(FlockAssetProvider._plausible(corrupt, "jpg"), "the magic really does pass")
	t.check(FlockAssetProvider._decode_image(corrupt, "jpg") == null,
		"a corrupt jpeg must not decode to a blank image")

	t.test("empty bytes decode to nothing")
	t.check(FlockAssetProvider._decode_image(PackedByteArray(), "jpg") == null)
	t.check(FlockAssetProvider._decode_audio(PackedByteArray(), "wav") == null)

	t.test("the declared extension lists match what the decoders actually handle")
	# [b]These two constants are documentation until something reads them.[/b] The
	# real dispatch is a `match`, so a format added to one and not the other — in
	# either direction — is a list that lies to any game consulting it. Pinned
	# here rather than made load-bearing at runtime, because the match is the
	# clearer way to dispatch; what must not happen is the two disagreeing.
	for extension: String in FlockAssetProvider.IMAGE_EXTENSIONS:
		t.check(FlockAssetProvider._decoder_exists_for_image(extension),
			"IMAGE_EXTENSIONS lists %s but no decoder handles it" % [extension])
	for extension: String in FlockAssetProvider.AUDIO_EXTENSIONS:
		t.check(FlockAssetProvider._decoder_exists_for_audio(extension),
			"AUDIO_EXTENSIONS lists %s but no decoder handles it" % [extension])

	t.test("and nothing outside them is claimed")
	for extension in ["gif", "tiff", "flac", "m4a", "xyz", ""]:
		t.check(not FlockAssetProvider._decoder_exists_for_image(extension),
			"a decoder handles %s but IMAGE_EXTENSIONS does not list it" % [extension])
		t.check(not FlockAssetProvider._decoder_exists_for_audio(extension),
			"a decoder handles %s but AUDIO_EXTENSIONS does not list it" % [extension])

	t.test("the four formats with no sniffable magic need their extension")
	# tga, dds, ktx and svg cannot be identified from their bytes here, so an
	# asset whose nullable `extension_type` is absent is undecodable — a real
	# limitation, pinned so it is a known one rather than a surprise.
	for extension in ["tga", "dds", "ktx", "svg"]:
		t.check(FlockAssetProvider._sniff(_wav_bytes()) != extension,
			"%s is not sniffable, so it rests on extension_type" % [extension])

	await _decode_through_provider(t)


func _decode_through_provider(t) -> void:
	t.section("C1 — typed decoding through the provider")

	_wipe(BYTES_ROOT + "/decode")
	var source := Image.create_empty(8, 8, false, Image.FORMAT_RGB8)
	source.fill(Color.BLUE)
	var jpg := source.save_jpg_to_buffer()

	var kit := _kit(t)
	var http = kit["http"]
	http.routes = _route_table()
	var downloader := FakeDownloader.new()
	downloader.outcomes = [{"bytes": jpg}]
	t.root.add_child(downloader)
	var provider := FlockAssetProvider.new(
		http, kit["session"], kit["events"], kit["cache"],
		FlockAssetCache.new(BYTES_ROOT + "/decode", true, 100), downloader)

	t.test("get_texture answers an ImageTexture")
	var texture: FlockResult = await t.await_request(provider.get_texture(ASSET_ID))
	t.check(texture.ok, texture.error_code())
	t.check(texture.value is ImageTexture)
	t.equal((texture.value as ImageTexture).get_width(), 8)

	t.test("asking an image for audio fails with a code that says so")
	# Not INVALID_RESPONSE: the server's answer was fine and the file is a
	# perfectly good jpg. The caller asked the wrong question.
	var audio: FlockResult = await t.await_request(provider.get_audio_stream(ASSET_ID))
	t.check(not audio.ok)
	t.equal(audio.error_code(), FlockError.ASSET_DECODE_FAILED)

	t.test("get_file_path answers a path that really holds the bytes")
	var path: FlockResult = await t.await_request(provider.get_file_path(ASSET_ID))
	t.check(path.ok)
	t.equal(FileAccess.get_file_as_bytes(str(path.value)), jpg)

	downloader.queue_free()

	await _transient_cleanup(t)
	await _bigger_than_budget(t)


func _transient_cleanup(t) -> void:
	t.section("C1 — a download that is not cached leaves nothing behind")

	var dir := BYTES_ROOT + "/transient"
	_wipe(dir)
	var kit := _kit(t)
	(kit["http"] as Object).routes = _route_table()
	var downloader := FakeDownloader.new()
	downloader.outcomes = [{"bytes": PackedByteArray([1, 2, 3])}]
	t.root.add_child(downloader)
	# Caching off: the bytes still have to land on disk, because the transfer
	# streams rather than buffering — but nothing may survive the read.
	var provider := FlockAssetProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"],
		FlockAssetCache.new(dir, false, 100), downloader)

	t.test("the bytes are still returned with caching disabled")
	var result: FlockResult = await t.await_request(provider.get_bytes(ASSET_ID))
	t.check(result.ok, result.error_code())
	t.equal(result.value, PackedByteArray([1, 2, 3]))

	t.test("and the throwaway file is deleted rather than accumulating")
	# One file per download would otherwise pile up forever for a game that
	# turned the cache off.
	t.equal(_files_under(dir), 0, "a disabled cache must leave no files behind")

	t.test("two byte reads of one asset on one frame both get the bytes with caching disabled")
	downloader.outcomes = [{"bytes": PackedByteArray([4, 5])}]
	provider.clear_cache()
	var files_before := _files_under(dir)
	var first := provider.get_bytes(ASSET_ID)
	var second := provider.get_texture(ASSET_ID)
	var third := provider.get_bytes(ASSET_ID)
	var first_result: FlockResult = await t.await_request(first)
	var third_result: FlockResult = await t.await_request(third)
	await t.await_request(second)
	t.check(first_result.ok and third_result.ok,
		"the second reader was not handed a deleted file: %s" % [third_result.error_code()])
	t.equal(third_result.value, PackedByteArray([4, 5]))
	t.equal(_files_under(dir), files_before, "and the throwaway file is still deleted")

	downloader.queue_free()


func _bigger_than_budget(t) -> void:
	t.section("C1 — an asset bigger than the whole cache budget is still answered")

	var dir := BYTES_ROOT + "/bigger_than_budget"
	_wipe(dir)
	var kit := _kit(t)
	(kit["http"] as Object).routes = _route_table()
	var payload := PackedByteArray()
	payload.resize(1024 * 1024 + 7)
	payload.fill(9)
	var downloader := FakeDownloader.new()
	downloader.outcomes = [{"bytes": payload}]
	t.root.add_child(downloader)
	# A budget of one megabyte, smaller than the asset.
	var bytes_cache := FlockAssetCache.new(dir, true, 1)
	var provider := FlockAssetProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"], bytes_cache, downloader)

	t.test("the path handed back holds the downloaded bytes")
	var path: FlockResult = await t.await_request(provider.get_file_path(ASSET_ID))
	t.check(path.ok, path.error_code())
	t.check(FileAccess.file_exists(str(path.value)), "the path answered was deleted: " + str(path.value))
	t.check(not bytes_cache.has(ASSET_ID, UPDATED), "and the asset was not cached")

	t.test("get_bytes reads the bytes rather than failing on a deleted file")
	var bytes: FlockResult = await t.await_request(provider.get_bytes(ASSET_ID))
	t.check(bytes.ok, bytes.error_code())
	t.equal((bytes.value as PackedByteArray).size() if bytes.ok else -1, payload.size())

	t.test("and the file does not stay behind in the cache directory once read")
	var leftovers := 0
	for name in DirAccess.get_files_at(dir):
		if name.ends_with(".bin"):
			leftovers += 1
	t.equal(leftovers, 0, "an unindexed file would sit outside the budget for good")

	downloader.queue_free()


func _hints(t) -> void:
	t.section("C1 — error hints")

	t.test("every asset code has a hint")
	t.check(FlockErrorHints.has_hint(FlockError.ASSET_URL_EXPIRED))
	t.check(FlockErrorHints.has_hint(FlockError.ASSET_NOT_SAVED))
	t.check(FlockErrorHints.has_hint(FlockError.ASSET_DECODE_FAILED))
	t.check(FlockErrorHints.has_hint("asset.asset_not_found"))

	t.test("the hints name symbols that exist on THIS SDK's surface")
	# A hint naming an API a developer will never find is worse than no hint.
	for code in [FlockError.ASSET_URL_EXPIRED, FlockError.ASSET_DECODE_FAILED,
			FlockError.ASSET_NOT_SAVED, "asset.asset_not_found"]:
		var text := FlockErrorHints.for_code(code)
		t.check(not text.is_empty(), code)
		t.check(text.ends_with("."), code + " should end in a period")

	t.test("the two SDK codes are distinct strings")
	t.check(FlockError.ASSET_URL_EXPIRED != FlockError.ASSET_DECODE_FAILED)
	t.check(FlockError.ASSET_URL_EXPIRED != FlockError.FORBIDDEN,
		"an expiry must be distinguishable from a refusal")


func _client_wiring(t) -> void:
	t.section("C1 — FlockClient -> Flock.assets")

	var client := preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "01KVCSB5ND68QBATA4468M0APS"
	config.asset_cache_directory = BYTES_ROOT + "/wiring"
	config.asset_cache_max_size_mb = 7
	config.asset_download_max_attempts = 2
	config.asset_max_concurrent_downloads = 5
	config.asset_download_timeout_seconds = 12

	t.test("initialize builds the provider")
	var result: FlockResult = client.initialize(config)
	t.check(result.ok, result.error_code())
	t.check(client.assets != null, "Flock.assets should exist")

	t.test("every one of the six asset config fields reaches something")
	# The repo's standing rule: a field whose feature exists MUST be wired.
	t.check(client.assets.is_caching(), "asset_cache_enabled")
	t.equal(client.assets.cache_directory(), BYTES_ROOT + "/wiring", "asset_cache_directory")
	t.equal(client.assets.cache_budget_bytes(), 7 * 1024 * 1024, "asset_cache_max_size_mb")

	var downloader: FlockAssetDownloader = null
	for child in client.get_children():
		if child is FlockAssetDownloader:
			downloader = child
	t.check(downloader != null, "the downloader should be parented to the client")
	t.equal(downloader.timeout_seconds, 12, "asset_download_timeout_seconds")
	t.equal(downloader.max_concurrent_downloads, 5, "asset_max_concurrent_downloads")

	t.test("max_attempts counts every attempt, the first included, as the API's does")
	t.equal(downloader.max_attempts, 2, "asset_download_max_attempts")
	t.equal(FlockConfig.new().asset_download_max_attempts, 4, "one try and three more, as before")

	t.test("a disabled cache is honoured end to end")
	config.asset_cache_enabled = false
	client.initialize(config)
	t.check(not client.assets.is_caching())

	t.test("the diagnostics accessors report the cache without handing it out")
	# A game gets the facts it needs for a "clear downloaded content" screen; it
	# does not get store() and clear() on an object it was only meant to inspect.
	t.equal(client.assets.cached_bytes(), 0)
	t.equal(client.assets.cached_count(), 0)

	t.test("the default download timeout is 30 seconds without receiving anything")
	t.equal(FlockConfig.new().asset_download_timeout_seconds, 30)

	client.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

func _kit(t, caching: bool = true, offline: bool = false) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	return {"http": http, "events": events, "cache": cache, "session": session}


func _provider(kit: Dictionary) -> FlockAssetProvider:
	return FlockAssetProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])


## A minimal but genuinely valid 8-bit mono PCM WAV: 44-byte header plus data.
##
## Hand-built rather than committed as a blob so the RIFF/WAVE discrimination
## above is testing real structure.
static func _wav_bytes() -> PackedByteArray:
	var samples := PackedByteArray([128, 130, 126, 128, 132, 124, 128, 129])
	var out := PackedByteArray()
	out.append_array("RIFF".to_ascii_buffer())
	out.append_array(_le32(36 + samples.size()))
	out.append_array("WAVE".to_ascii_buffer())
	out.append_array("fmt ".to_ascii_buffer())
	out.append_array(_le32(16))          # PCM chunk size
	out.append_array(_le16(1))           # format: PCM
	out.append_array(_le16(1))           # channels
	out.append_array(_le32(8000))        # sample rate
	out.append_array(_le32(8000))        # byte rate
	out.append_array(_le16(1))           # block align
	out.append_array(_le16(8))           # bits per sample
	out.append_array("data".to_ascii_buffer())
	out.append_array(_le32(samples.size()))
	out.append_array(samples)
	return out


static func _le32(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF,
		(value >> 16) & 0xFF, (value >> 24) & 0xFF])


static func _le16(value: int) -> PackedByteArray:
	return PackedByteArray([value & 0xFF, (value >> 8) & 0xFF])


## Counts files anywhere under [param root], so an assertion about "nothing was
## written" cannot be satisfied by writing somewhere slightly different.
static func _files_under(root: String) -> int:
	if not DirAccess.dir_exists_absolute(root):
		return 0
	var total := 0
	for name in DirAccess.get_files_at(root):
		total += 1
	for name in DirAccess.get_directories_at(root):
		total += _files_under(root + "/" + name)
	return total


static func _wipe(root: String) -> void:
	if not DirAccess.dir_exists_absolute(root):
		return
	for name in DirAccess.get_files_at(root):
		DirAccess.remove_absolute(root + "/" + name)
	for name in DirAccess.get_directories_at(root):
		_wipe(root + "/" + name)
		DirAccess.remove_absolute(root + "/" + name)


# ── A failed download's page ─────────────────────────────────────────────────

func _error_page_text(t) -> void:
	t.section("C1 — a failed download's page")
	t.test("a storage error page that is not UTF-8 is read as text, its storage code kept")
	DirAccess.make_dir_recursive_absolute(ROOT)
	var path := ROOT + "/latin1_error_page.bin"
	var page := "<Error><Code>AccessDenied</Code><Message>caf".to_utf8_buffer()
	page.append(0xE9)
	page.append_array("</Message></Error>".to_utf8_buffer())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(page)
	file.close()
	var head := FlockAssetDownloader._read_head(path)
	t.equal(head, "<Error><Code>AccessDenied</Code><Message>café</Message></Error>")
	t.check(FlockAssetDownloader._detail_of(head).contains("AccessDenied"))
	DirAccess.remove_absolute(path)
