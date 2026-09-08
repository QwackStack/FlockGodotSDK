class_name FlockAssetProvider
extends FlockProviderBase

## The game's asset library — reached as `Flock.assets`.
##
## [codeblock]
## var listing := await Flock.assets.get_all().completed
## for asset in listing.value:
##     print(asset.name, " ", asset.size_bytes)
##
## var icon := await Flock.assets.get_texture(asset_id).completed
## if icon.ok:
##     $Sprite2D.texture = icon.value
## [/codeblock]
##
## [b]Two reads and a download.[/b] The API side is one listing and one
## by-id read, both open to signed-out players — the API key identifies the
## game, so a title screen can fetch its own artwork before anyone signs in. The
## bytes come from object storage over a separate transfer, which is where
## nearly all of this provider's work is.
##
## [b]Bytes are cached; they are the one thing here that is.[/b] Asset metadata
## caches like any other authored content — in memory for the launch, and
## snapshotted so a listing survives being offline. The binary cache is its own
## store ([FlockAssetCache]): budgeted, LRU-evicted, and keyed by asset id plus
## `updated_at`, so replacing a file in the dashboard makes the old bytes
## unreachable instead of stale.
##
## [b]Downloads stream to disk and never buffer a whole file into memory[/b] —
## they land directly in the cache, so nothing is written twice.
##
## [b]An expired download link is handled for you.[/b] Links are signed for
## about eight minutes, which is easily shorter than the gap between listing
## assets and downloading one. When storage refuses an expired link the provider
## refetches the record for a freshly signed URL and retries [b]once[/b]; a
## second expiry, or any other refusal, is reported. This is why a cached or
## snapshotted [member FlockAsset.download_url] is safe to hold: the provider
## does not trust it either.
##
## [b]Downloading works offline when the bytes are already cached[/b], because
## the cache is consulted before the network is. Metadata for an asset never
## seen before is not, so a first-ever download offline fails — which is the
## honest answer.

## First segment of every scope this provider writes into the JSON snapshot
## store. Only metadata goes there; bytes have their own store entirely.
const _SCOPE_LEAF := "asset"

const _KEY_ALL := "all"
const _KEY_ASSET := "asset:"
const _KEY_BYTES := "bytes:"

## Marks a download that is not being kept, so the read that follows knows to
## delete it. Part of the file name rather than tracked separately, because the
## only thing that sees the path afterwards is that read.
const _TRANSIENT_PREFIX := "_transient-"

## Extensions [method get_texture] can decode on this engine.
##
## Read this to decide whether an asset is worth asking for as a texture —
## [member FlockAsset.normalized_extension] is what to compare against. The
## suite pins this list against the decoders themselves in both directions, so
## it cannot quietly claim a format the SDK does not actually handle.
##
## `tga`, `dds`, `ktx` and `svg` have no magic bytes this SDK recognises, so an
## asset in one of those formats can only be decoded when the server reported an
## `extension_type` — see [method FlockAsset.has_extension_type].
const IMAGE_EXTENSIONS := ["jpg", "jpeg", "png", "webp", "bmp", "tga", "svg", "ktx", "dds"]

## Extensions [method get_audio_stream] can decode on this engine.
##
## `mp3`, `ogg`/`oga` and `wav` are all identifiable from their own bytes, so
## audio decodes even when the server reports no extension at all.
const AUDIO_EXTENSIONS := ["mp3", "ogg", "oga", "wav"]

var _assets_by_id: Dictionary = {}
var _in_flight: Dictionary = {}
var _assets: FlockAssetCache
var _downloader: FlockAssetDownloader


func _init(
	http: FlockHttpClient,
	session: FlockSession,
	events: FlockEvents,
	cache: FlockCache = null,
	asset_cache: FlockAssetCache = null,
	downloader: FlockAssetDownloader = null
) -> void:
	super(http, session, events, cache)
	_assets = asset_cache
	_downloader = downloader


# ── Metadata ─────────────────────────────────────────────────────────────────

## Every asset in the game's library.
##
## Completes with an [Array] of [FlockAsset].
##
## [b]Needs no signed-in player[/b] — the route carries no bearer.
##
## The route is not paginated: the server answers the whole library in one list.
func get_all() -> FlockRequest:
	return _read(_KEY_ALL,
		func() -> FlockRequest:
			return _send("get_assets", null, {}, {}, false),
		func(value: Variant) -> Variant:
			var assets := FlockAsset.list_from(value)
			for asset in assets:
				_assets_by_id[asset.id] = asset
			return assets)


## One asset's record, by id.
##
## [b]Needs no signed-in player.[/b] An id this game does not have answers
## `asset.asset_not_found`.
func get_by_id(asset_id: String) -> FlockRequest:
	if asset_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "An asset id is required.")

	if _assets_by_id.has(asset_id):
		return FlockRequest.succeeded(_assets_by_id[asset_id])

	return _read(_KEY_ASSET + asset_id,
		func() -> FlockRequest:
			return _send("get_asset", null, {"asset_id": asset_id}, {}, false),
		func(value: Variant) -> Variant:
			if value is not Dictionary:
				return null
			var asset := FlockAsset.from_dict(value)
			_assets_by_id[asset.id] = asset
			return asset)


# ── Bytes ────────────────────────────────────────────────────────────────────

## The asset's bytes, from the cache when they are there and the network when
## they are not.
##
## Completes with a [PackedByteArray].
##
## [b]Served from the cache while offline[/b], provided this asset has been
## downloaded before on this device. An asset never seen before needs its record
## first, so a cold first download offline fails.
func get_bytes(asset_id: String) -> FlockRequest:
	var path_request := get_file_path(asset_id)
	return _map(path_request, func(path: Variant) -> FlockResult:
		var file_path := str(path)
		var bytes := FileAccess.get_file_as_bytes(file_path)
		var failed := bytes.is_empty() and FileAccess.get_open_error() != OK

		# A transfer that was not cached wrote a throwaway file purely so the
		# download could stream rather than buffer. Now that the bytes are in
		# memory it has no reason to exist, and leaving it would accumulate one
		# file per download for a game that turned caching off.
		if file_path.contains(_TRANSIENT_PREFIX):
			DirAccess.remove_absolute(file_path)

		if failed:
			return FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The asset was downloaded but could not be read back.")
		return FlockResult.success(bytes))


## Path of the asset's bytes on disk, downloading them first if needed.
##
## Completes with a [String] — the `user://`-rooted path. For handing a file to
## something that reads paths itself rather than pulling the bytes through
## memory.
##
## [b]The path is only stable while the asset stays cached.[/b] Eviction can
## remove it, so read it soon after asking rather than storing it across a
## session; ask again to be sure.
func get_file_path(asset_id: String) -> FlockRequest:
	if asset_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "An asset id is required.")

	var key := _KEY_BYTES + asset_id
	if _in_flight.has(key):
		return _in_flight[key]

	var out := FlockRequest.new()
	var record := get_by_id(asset_id)
	_when(record, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		var asset: FlockAsset = result.value
		if asset == null:
			out.complete(FlockResult.fail(
				FlockError.NOT_FOUND, "No asset with id '%s'." % [asset_id]))
			return

		# Before anything touches the network: bytes already here are the answer,
		# and this is the branch that makes a cached asset work offline.
		if _assets != null and _assets.has(asset.id, asset.updated_at):
			out.complete(FlockResult.success(_assets.path_of(asset.id, asset.updated_at)))
			return

		_download(out, asset, true))

	return _share(key, out)


## The asset decoded as a texture.
##
## Completes with an [ImageTexture]. Fails with
## [constant FlockError.ASSET_DECODE_FAILED] when the bytes are not an image
## this engine can read — check [member FlockAsset.extension_type] first.
func get_texture(asset_id: String) -> FlockRequest:
	return _map(get_bytes(asset_id), func(value: Variant) -> FlockResult:
		var bytes: PackedByteArray = value
		var image := _decode_image(bytes, _extension_hint(asset_id, bytes))
		if image == null:
			return FlockResult.fail(
				FlockError.ASSET_DECODE_FAILED,
				"Asset '%s' is not an image this engine can decode." % [asset_id])
		return FlockResult.success(ImageTexture.create_from_image(image)))


## The asset decoded as an audio stream.
##
## Completes with an [AudioStream] — [AudioStreamMP3], [AudioStreamOggVorbis] or
## [AudioStreamWAV], chosen from the extension and confirmed against the bytes.
## Fails with [constant FlockError.ASSET_DECODE_FAILED] otherwise.
func get_audio_stream(asset_id: String) -> FlockRequest:
	return _map(get_bytes(asset_id), func(value: Variant) -> FlockResult:
		var bytes: PackedByteArray = value
		var stream := _decode_audio(bytes, _extension_hint(asset_id, bytes))
		if stream == null:
			return FlockResult.fail(
				FlockError.ASSET_DECODE_FAILED,
				"Asset '%s' is not audio this engine can decode." % [asset_id])
		return FlockResult.success(stream))


## Drops cached asset metadata and, unless [param keep_bytes], the cached bytes.
##
## [b]The two halves are separable on purpose.[/b] Metadata is cheap to refetch
## and goes stale when the dashboard changes; the bytes may be hundreds of
## megabytes that would have to come down the wire again. A game refreshing its
## library usually wants the first without paying for the second.
func clear_cache(keep_bytes: bool = false) -> void:
	_assets_by_id.clear()
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())
	if not keep_bytes and _assets != null:
		_assets.clear()


## How many bytes of assets are cached on disk right now.
##
## For a settings screen offering "clear downloaded content", and for deciding
## whether a prefetch is worth starting.
func cached_bytes() -> int:
	return _assets.total_bytes() if _assets != null else 0


## How many assets are cached on disk right now.
func cached_count() -> int:
	return _assets.count() if _assets != null else 0


## The on-disk budget in bytes, as configured. `0` means unlimited.
func cache_budget_bytes() -> int:
	return _assets.budget_bytes() if _assets != null else 0


## Where cached bytes are written.
func cache_directory() -> String:
	return _assets.directory() if _assets != null else ""


## Whether asset bytes are being kept at all — [member FlockConfig.enable_asset_cache].
func is_caching() -> bool:
	return _assets != null and _assets.is_enabled()


## The binary cache itself. [b]Internal[/b] — a game reads the accessors above
## rather than being handed the store, which would expose `store()` and
## `clear()` on a surface meant only for diagnostics.
func _byte_cache() -> FlockAssetCache:
	return _assets


# ── internals ────────────────────────────────────────────────────────────────

## Runs one download, retrying once with a freshly signed URL if the link had
## expired.
##
## [param may_refetch] is what bounds it to a single retry: the second attempt
## passes false, so an expiry there is reported rather than looping. A link
## expiring twice in a row is a clock or a connection problem, not something
## another refetch would fix.
func _download(out: FlockRequest, asset: FlockAsset, may_refetch: bool) -> void:
	if _downloader == null:
		out.complete(FlockResult.fail(
			FlockError.NOT_INITIALIZED, "The asset downloader is not available."))
		return
	if asset.download_url.is_empty():
		out.complete(FlockResult.fail(
			FlockError.INVALID_RESPONSE,
			"Asset '%s' carries no download URL." % [asset.id]))
		return

	var caching := _assets != null and _assets.is_enabled()
	var dest := ""
	if caching:
		dest = _assets.reserve_path(asset.id, asset.updated_at)
	if dest.is_empty():
		# Either caching is off or the cache directory could not be made. Either
		# way the bytes still have to land somewhere, because the transfer
		# streams to disk rather than into memory.
		dest = _transient_path(asset)
		caching = false

	var transfer := _downloader.download(asset.download_url, dest)
	_when(transfer, func(result: FlockResult) -> void:
		if result.ok:
			if caching and not _assets.adopt(asset.id, asset.updated_at):
				# The bytes are on disk but could not be indexed — over budget,
				# or the index is unwritable. The file is still the answer.
				pass
			out.complete(FlockResult.success(str(result.value)))
			return

		if result.error_code() == FlockError.ASSET_URL_EXPIRED and may_refetch:
			_refetch_and_retry(out, asset)
			return

		out.complete(result))


## Re-reads the record straight from the server, bypassing every cache, and
## downloads again with the URL that comes back.
##
## [b]The direct `_send` is what makes this work, and it is not interchangeable
## with [method get_by_id].[/b] That method answers from the in-memory memo when
## it has the record, and from the snapshot when the cache does — either of
## which would hand back the very URL that just expired and fail identically.
## Going straight to the transport is the only way to be sure the URL is newly
## signed.
##
## (An earlier version also erased the memo here. It was redundant — the
## assignment below overwrites the entry anyway — and redundant defence is what
## makes a deliberate break come back green.)
func _refetch_and_retry(out: FlockRequest, stale: FlockAsset) -> void:
	var fresh := _send("get_asset", null, {"asset_id": stale.id}, {}, false)
	_when(fresh, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if result.value is not Dictionary:
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE, "Could not re-read asset '%s'." % [stale.id]))
			return
		var asset := FlockAsset.from_dict(result.value)
		_assets_by_id[asset.id] = asset
		_download(out, asset, false))


## Where bytes go when they are not being cached. Cleaned up by the read that
## follows, so this never accumulates.
func _transient_path(asset: FlockAsset) -> String:
	var directory := _assets.directory() if _assets != null else "user://flock/assets"
	DirAccess.make_dir_recursive_absolute(directory)
	return "%s/%s%s.bin" % [
		directory, _TRANSIENT_PREFIX,
		("%s@%s" % [asset.id, asset.updated_at]).sha256_text().substr(0, 12)]


## The best available guess at what these bytes are.
##
## Prefers the file's own magic bytes over the server's `extension_type`,
## because that member is nullable on the wire — an asset can arrive with no
## extension at all — and because the bytes cannot be wrong about themselves.
func _extension_hint(asset_id: String, bytes: PackedByteArray) -> String:
	var sniffed := _sniff(bytes)
	if not sniffed.is_empty():
		return sniffed
	if _assets_by_id.has(asset_id):
		return (_assets_by_id[asset_id] as FlockAsset).normalized_extension()
	return ""


## Identifies a format from its leading bytes. Empty when nothing matches.
static func _sniff(bytes: PackedByteArray) -> String:
	if bytes.size() < 4:
		return ""
	var b := bytes
	if b[0] == 0xFF and b[1] == 0xD8 and b[2] == 0xFF:
		return "jpg"
	if b[0] == 0x89 and b[1] == 0x50 and b[2] == 0x4E and b[3] == 0x47:
		return "png"
	if b[0] == 0x42 and b[1] == 0x4D:
		return "bmp"
	if b[0] == 0x49 and b[1] == 0x44 and b[2] == 0x33:
		return "mp3"                                  # ID3
	if b[0] == 0xFF and (b[1] & 0xE0) == 0xE0:
		return "mp3"                                  # bare MPEG frame sync
	if b[0] == 0x4F and b[1] == 0x67 and b[2] == 0x67 and b[3] == 0x53:
		return "ogg"                                  # OggS
	if b.size() >= 12 and b[0] == 0x52 and b[1] == 0x49 and b[2] == 0x46 and b[3] == 0x46:
		# RIFF — the four bytes at 8 say which kind.
		var kind := b.slice(8, 12).get_string_from_ascii()
		if kind == "WEBP":
			return "webp"
		if kind == "WAVE":
			return "wav"
	return ""


## Whether these bytes could plausibly be [param extension], from their magic.
##
## [b]Checked before decoding, and the reason is engine noise rather than
## speed.[/b] Godot's `Image.load_*_from_buffer` pushes a red `ERR_PARSE_ERROR`
## through the engine on any input it cannot read — the same behaviour already
## recorded for `JSON.parse_string` and `Marshalls` — and a game asking a `.mp3`
## for a texture is an ordinary mistake that must not print like a crash. Bytes
## whose format cannot be identified at all (`tga`, `dds`, `ktx`, `svg` have no
## sniffable magic here) are passed through rather than refused.
static func _plausible(bytes: PackedByteArray, extension: String) -> bool:
	var sniffed := _sniff(bytes)
	if sniffed.is_empty():
		return true
	if sniffed == "jpg" and extension == "jpeg":
		return true
	if sniffed == "ogg" and extension == "oga":
		return true
	return sniffed == extension


## Whether an image decoder exists for this extension.
##
## Exists so the suite can pin [constant IMAGE_EXTENSIONS] against the `match`
## that actually dispatches. Without it the constant is documentation that
## nothing checks, and the two drift silently.
static func _decoder_exists_for_image(extension: String) -> bool:
	match extension:
		"jpg", "jpeg", "png", "webp", "bmp", "tga", "svg", "ktx", "dds":
			return true
	return false


## Whether an audio decoder exists for this extension. See the note above.
static func _decoder_exists_for_audio(extension: String) -> bool:
	match extension:
		"mp3", "ogg", "oga", "wav":
			return true
	return false


static func _decode_image(bytes: PackedByteArray, extension: String) -> Image:
	if bytes.is_empty() or not _plausible(bytes, extension):
		return null
	var image := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	match extension:
		"jpg", "jpeg":
			err = image.load_jpg_from_buffer(bytes)
		"png":
			err = image.load_png_from_buffer(bytes)
		"webp":
			err = image.load_webp_from_buffer(bytes)
		"bmp":
			err = image.load_bmp_from_buffer(bytes)
		"tga":
			err = image.load_tga_from_buffer(bytes)
		"svg":
			err = image.load_svg_from_buffer(bytes)
		"ktx":
			err = image.load_ktx_from_buffer(bytes)
		"dds":
			err = image.load_dds_from_buffer(bytes)
		_:
			return null

	# [b]The error code alone is not enough, measured on 4.7.1.[/b] A corrupt
	# stream behind a valid JPEG magic returns OK while producing an image of
	# size -1 — the engine only warns ("JPEG datastream contains no image").
	# Handing that on means `ImageTexture.create_from_image` raises instead, one
	# call further from the cause, so an unusable image is rejected here.
	if err != OK or image.is_empty() or image.get_width() <= 0 or image.get_height() <= 0:
		return null
	return image


static func _decode_audio(bytes: PackedByteArray, extension: String) -> AudioStream:
	if bytes.is_empty() or not _plausible(bytes, extension):
		return null
	match extension:
		"mp3":
			return AudioStreamMP3.load_from_buffer(bytes)
		"ogg", "oga":
			return AudioStreamOggVorbis.load_from_buffer(bytes)
		"wav":
			return AudioStreamWAV.load_from_buffer(bytes)
	return null


## Version-first, like every other provider's snapshot scope.
##
## [b]Metadata is scoped by version even though assets are not.[/b] Measured: the
## asset routes answer 200 with no `X-Game-Version-ID` at all, so the library is
## game-scoped on the server. Scoping the snapshot anyway costs one refetch after
## a version bump and keeps this provider inside the store's pruning contract,
## which deletes whole version trees. The [b]bytes[/b] are the expensive half and
## they live in [FlockAssetCache], which the pruner never touches — so a release
## does not re-download the library.
func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## Reads through both cache layers, memoizing on the way back.
func _read(key: String, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()
	return _share(key, _finish(reading, build))


func _finish(request: FlockRequest, build: Callable) -> FlockRequest:
	return _map(request, func(value: Variant) -> FlockResult:
		var built: Variant = build.call(value)
		return FlockResult.success(built))


## Chains a handle onto a transform, keeping the deferred-completion contract.
##
## The inner handle is captured by the closure, which is what holds it alive
## across the deferral — a RefCounted nothing references is freed before its own
## call_deferred runs, and the symptom is a silent hang rather than an error.
func _map(request: FlockRequest, transform: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when(request, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		out.complete(transform.call(result.value)))
	return out


## Runs [param handler] when [param request] settles, now or later.
static func _when(request: FlockRequest, handler: Callable) -> void:
	if request.is_done() and request.result != null:
		handler.call(request.result)
		return
	request.completed.connect(handler, CONNECT_ONE_SHOT)


func _share(key: String, request: FlockRequest) -> FlockRequest:
	if request.is_done():
		return request
	_in_flight[key] = request
	request.completed.connect(
		func(_result: FlockResult) -> void: _in_flight.erase(key), CONNECT_ONE_SHOT)
	return request
