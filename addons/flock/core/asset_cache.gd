class_name FlockAssetCache
extends RefCounted

## On-disk cache for asset [b]bytes[/b], with a size budget and LRU eviction.
##
## [b]This is the SDK's third store, and it is deliberately not the other
## two.[/b] [FlockSnapshotStore] holds JSON API responses: it is unbudgeted,
## never expires anything, and is version-first so a build shipping a new
## `game_version_id` drops the previous one's answers. Neither property is right
## for binaries. A texture pack is large enough that "keep everything forever"
## fills a player's disk, and assets are [b]not[/b] version-scoped on the server
## — measured: the asset routes answer 200 with no `X-Game-Version-ID` at all —
## so scoping them by version would re-download the whole library on every
## release for nothing.
##
## [b]The key is the asset id plus its `updated_at`.[/b] Re-uploading a file
## moves that timestamp, so the new bytes land under a new key and the old ones
## simply stop being reachable, ageing out through the budget rather than
## needing an invalidation pass. This is what makes a stale texture impossible
## to serve after the dashboard replaces it.
##
## [b]Every read failure is a miss.[/b] Absent, unreadable, truncated, or
## indexed but gone from disk — all answer null, because the caller always has a
## network path. A cache that cannot answer is never an error to handle.

## Name of the index file inside the cache directory.
##
## Reserved: it cannot collide with an entry, because every entry is written as
## `<id>-<hash>.bin` and this is the only `.json` the directory holds. Asserted
## by the suite rather than assumed, since a collision would either serve an
## index as an asset or lose the whole index.
const INDEX_FILE := "_index.json"

## Bumped when the index layout changes. An index written by a newer SDK is
## discarded wholesale rather than half-read.
const INDEX_VERSION := 1

const _BYTES_PER_MB := 1024 * 1024
const _MAX_SEGMENT := 64

var _directory: String = ""
var _enabled: bool = false
var _budget_bytes: int = 0
var _verbose: bool = false

## key -> {"file": String, "bytes": int, "used_at": int}
var _index: Dictionary = {}
var _loaded: bool = false

## Last stamp handed out, so uses inside one second still order strictly.
var _last_tick: int = 0


func _init(
	directory: String,
	enabled: bool = true,
	max_size_mb: int = 100,
	verbose_logging: bool = false
) -> void:
	_directory = directory.rstrip("/")
	_enabled = enabled
	_budget_bytes = maxi(0, max_size_mb) * _BYTES_PER_MB
	_verbose = verbose_logging


## Whether the game left the asset cache on. A disabled cache misses every read
## and writes nothing, so callers never branch on it.
func is_enabled() -> bool:
	return _enabled


## Where the cache writes. Useful for diagnostics and for the editor panel.
func directory() -> String:
	return _directory


## The budget in bytes. `0` means unlimited.
func budget_bytes() -> int:
	return _budget_bytes


## Cached bytes for this asset, or `null` when nothing usable is stored.
##
## Returns [code]null[/code] rather than an empty [PackedByteArray] on a miss,
## because a zero-byte asset is legitimate data and the two must stay
## distinguishable — the same rule [member FlockSnapshotResult.found] exists for.
func read(asset_id: String, updated_at: String) -> Variant:
	if not _enabled:
		return null
	_ensure_loaded()

	var key := _key_for(asset_id, updated_at)
	if not _index.has(key):
		return null

	var entry: Dictionary = _index[key]
	var path := _path_of_file(str(entry.get("file", "")))
	if not FileAccess.file_exists(path):
		# Indexed but gone — a user emptied the directory, or a write was
		# interrupted. Drop the entry so the index stops lying about the budget.
		_index.erase(key)
		_save_index()
		return null

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_log("could not read %s (error %d)" % [path, FileAccess.get_open_error()])
		return null
	var bytes := file.get_buffer(file.get_length())
	file.close()

	entry["used_at"] = _now()
	_index[key] = entry
	_save_index()
	return bytes


## Whether usable bytes are stored for this asset.
##
## Cheaper than [method read] when only the answer matters — it does not load
## the file — and it deliberately does not count as a use, so probing the cache
## cannot reorder eviction.
func has(asset_id: String, updated_at: String) -> bool:
	if not _enabled:
		return false
	_ensure_loaded()
	var key := _key_for(asset_id, updated_at)
	if not _index.has(key):
		return false
	var entry: Dictionary = _index[key]
	return FileAccess.file_exists(_path_of_file(str(entry.get("file", ""))))


## Absolute-ish (`user://`-rooted) path of the cached file, or empty on a miss.
##
## For callers that want to hand a path to something that reads files itself
## rather than take the bytes through memory.
func path_of(asset_id: String, updated_at: String) -> String:
	if not has(asset_id, updated_at):
		return ""
	var entry: Dictionary = _index[_key_for(asset_id, updated_at)]
	return _path_of_file(str(entry.get("file", "")))


## Stores bytes for this asset, evicting least-recently-used entries to stay
## inside the budget. Returns whether the bytes are now cached.
##
## [b]A single asset larger than the whole budget is not cached[/b] and is
## reported as such, rather than being stored and immediately evicting
## everything else to make room for something that still will not fit.
func store(asset_id: String, updated_at: String, bytes: PackedByteArray) -> bool:
	if not _enabled:
		return false
	_ensure_loaded()

	if _budget_bytes > 0 and bytes.size() > _budget_bytes:
		_log("asset %s (%d bytes) exceeds the whole cache budget (%d) — not cached"
			% [asset_id, bytes.size(), _budget_bytes])
		return false

	if DirAccess.make_dir_recursive_absolute(_directory) != OK:
		_log("could not create %s" % [_directory])
		return false

	var key := _key_for(asset_id, updated_at)
	var file_name := _file_name_for(asset_id, updated_at)
	var path := _path_of_file(file_name)

	# tmp + rename, like the snapshot store: a half-written asset must never be
	# readable under its final name. DirAccess.rename replaces an existing
	# destination in one call, so there is no first-write-vs-overwrite branch.
	var temp_path := FlockTemporaryFiles.path_for(path)
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		_log("could not open %s (error %d)" % [temp_path, FileAccess.get_open_error()])
		return false
	file.store_buffer(bytes)
	file.close()

	if DirAccess.rename_absolute(temp_path, path) != OK:
		_log("could not rename %s into place" % [temp_path])
		DirAccess.remove_absolute(temp_path)
		return false

	_index[key] = {"file": file_name, "bytes": bytes.size(), "used_at": _now()}
	_evict_to_budget(key)
	_save_index()
	return true


## The path this asset's bytes belong at, creating the directory if needed.
##
## Exists so a download can stream [b]straight into the cache[/b] rather than
## buffering into memory and being written a second time. Returns an empty
## String when the directory cannot be made.
##
## The path is not indexed by this call — nothing is cached until
## [method adopt] confirms the bytes actually arrived.
func reserve_path(asset_id: String, updated_at: String) -> String:
	if DirAccess.make_dir_recursive_absolute(_directory) != OK:
		_log("could not create %s" % [_directory])
		return ""
	return _path_of_file(_file_name_for(asset_id, updated_at))


## Indexes bytes already written at [method reserve_path], and evicts to budget.
##
## The other half of streaming into the cache: the file is on disk, so this
## measures what was actually written rather than trusting a reported size —
## which matters here, because `size_bytes` is nullable on the wire and cannot
## be relied on.
func adopt(asset_id: String, updated_at: String) -> bool:
	if not _enabled:
		return false
	_ensure_loaded()

	var file_name := _file_name_for(asset_id, updated_at)
	var path := _path_of_file(file_name)
	if not FileAccess.file_exists(path):
		return false

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var size := file.get_length()
	file.close()

	# A file bigger than the whole budget would evict everything else and still
	# not fit, so it is not indexed. The file stays: it is the download's answer,
	# and the caller moves it out of the cache's way.
	if _budget_bytes > 0 and size > _budget_bytes:
		_log("asset %s (%d bytes) exceeds the whole cache budget (%d) — not cached"
			% [asset_id, size, _budget_bytes])
		return false

	var key := _key_for(asset_id, updated_at)
	_index[key] = {"file": file_name, "bytes": size, "used_at": _now()}
	_evict_to_budget(key)
	_save_index()
	return true


## Total bytes currently accounted for by the index.
func total_bytes() -> int:
	_ensure_loaded()
	var total := 0
	for key: String in _index:
		total += int((_index[key] as Dictionary).get("bytes", 0))
	return total


## How many entries are cached.
func count() -> int:
	_ensure_loaded()
	return _index.size()


## Deletes every cached asset and the index.
func clear() -> void:
	_ensure_loaded()
	for key: String in _index.keys():
		var entry: Dictionary = _index[key]
		DirAccess.remove_absolute(_path_of_file(str(entry.get("file", ""))))
	_index.clear()
	_save_index()


# ── internals ────────────────────────────────────────────────────────────────

## Evicts least-recently-used entries until the budget is met.
##
## [param keep] is the entry just written: it is never the eviction victim, so a
## store that fits cannot be undone by its own eviction pass.
func _evict_to_budget(keep: String = "") -> void:
	if _budget_bytes <= 0:
		return

	var total := total_bytes()
	if total <= _budget_bytes:
		return

	var keys: Array = _index.keys()
	keys.sort_custom(func(a: String, b: String) -> bool:
		return int((_index[a] as Dictionary).get("used_at", 0)) \
			< int((_index[b] as Dictionary).get("used_at", 0)))

	for key: String in keys:
		if total <= _budget_bytes:
			break
		if key == keep:
			continue
		var entry: Dictionary = _index[key]
		DirAccess.remove_absolute(_path_of_file(str(entry.get("file", ""))))
		total -= int(entry.get("bytes", 0))
		_index.erase(key)
		_log("evicted %s to stay inside the budget" % [key])


func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	_index = {}
	# Once per launch, before anything is written: temporary files and partial
	# downloads a crash left. Only old ones — a young one may be another copy of
	# the game writing or downloading right now.
	FlockTemporaryFiles.delete_left_over(_directory, false)

	var path := _path_of_file(INDEX_FILE)
	if not FileAccess.file_exists(path):
		return

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return
	var text := file.get_as_text()
	file.close()

	# Instance API rather than JSON.parse_string: the static helper pushes an
	# engine error on malformed input, and a corrupt index is an ordinary miss.
	var json := JSON.new()
	if json.parse(text) != OK:
		_log("index was not valid JSON — starting empty")
		return
	var parsed: Variant = json.data
	if parsed is not Dictionary:
		return

	var envelope: Dictionary = parsed
	if int(envelope.get("v", 0)) != INDEX_VERSION:
		_log("index version %s is not %d — starting empty"
			% [envelope.get("v", "?"), INDEX_VERSION])
		return

	var entries: Variant = envelope.get("entries")
	if entries is not Dictionary:
		return
	for key: Variant in (entries as Dictionary):
		var entry: Variant = (entries as Dictionary)[key]
		if entry is Dictionary and (entry as Dictionary).has("file"):
			_index[str(key)] = {
				"file": str((entry as Dictionary).get("file", "")),
				"bytes": int((entry as Dictionary).get("bytes", 0)),
				"used_at": int((entry as Dictionary).get("used_at", 0)),
			}


func _save_index() -> void:
	if DirAccess.make_dir_recursive_absolute(_directory) != OK:
		return
	var path := _path_of_file(INDEX_FILE)
	var temp_path := FlockTemporaryFiles.path_for(path)
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify({
		"v": INDEX_VERSION,
		"sdk": FlockVersion.SDK_VERSION,
		"entries": _index,
	}))
	file.close()
	if DirAccess.rename_absolute(temp_path, path) != OK:
		DirAccess.remove_absolute(temp_path)


func _path_of_file(file_name: String) -> String:
	return "%s/%s" % [_directory, file_name]


static func _key_for(asset_id: String, updated_at: String) -> String:
	return "%s@%s" % [asset_id, updated_at]


## File name for an entry: the sanitized id, plus a short hash of the whole key.
##
## The hash is what carries `updated_at` into the name without putting a
## timestamp's punctuation into a filename, and it is why two versions of one
## asset are two files rather than one being overwritten in place.
static func _file_name_for(asset_id: String, updated_at: String) -> String:
	var digest := _key_for(asset_id, updated_at).sha256_text().substr(0, 12)
	return "%s-%s.bin" % [_sanitize(asset_id), digest]


static func _sanitize(id: String) -> String:
	if id.is_empty():
		return "_"
	var out := ""
	for i in id.length():
		var c := id[i]
		out += c if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") \
			or (c >= "0" and c <= "9") or c == "-" or c == "_" else "_"
	return out.substr(0, _MAX_SEGMENT)


## A strictly increasing use-stamp, in milliseconds since the epoch.
##
## [b]Milliseconds are still not enough on their own, which is the point.[/b]
## Several uses inside one tick would tie, and a tie makes eviction order
## arbitrary — the cache would drop an entry that was just read while keeping one
## nothing had touched in an hour. So the stamp is forced past the previous one
## whenever the clock has not moved, which keeps it both ordered and meaningful
## as a wall-clock time.
func _now() -> int:
	var tick := int(Time.get_unix_time_from_system() * 1000.0)
	if tick <= _last_tick:
		tick = _last_tick + 1
	_last_tick = tick
	return tick


func _log(message: String) -> void:
	if _verbose:
		print("[Flock] asset cache: ", message)
