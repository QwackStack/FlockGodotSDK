class_name FlockSnapshotStore
extends RefCounted

## On-disk snapshots of read-only API responses, so a game that has been online
## once still has something to show when the server cannot be reached.
##
## [codeblock]
## store.write("gv-9/player", "profile", {"id": "p1", "name": "Ada"})
## var hit := store.read("gv-9/player", "profile")
## if hit.found:
##     use(hit.data)
## [/codeblock]
##
## [b]Purely a disk layer.[/b] It knows nothing about the network, about whether
## the SDK is offline, or about which provider owns a key. Deciding when a
## snapshot may stand in for a call is [FlockCache]'s job, and keeping the two
## apart is what makes each testable without the other.
##
## [b]Every failure is the same failure.[/b] A missing file, an unreadable one,
## malformed JSON, an envelope from a future version, or a null payload all
## produce one outcome: the file is evicted and the read reports a miss. A cache
## that cannot answer is a cache miss, never an error a caller has to handle —
## the whole point of a snapshot is that the caller already has a network path.
##
## [b]Never budgeted, never expired.[/b] Snapshots have no size cap and no TTL,
## matching the other Flock SDKs. Staleness is the caller's question, answered
## from [member FlockSnapshotResult.stored_at_utc]; eviction happens on write, on
## an explicit delete, or when a game version is pruned.

## Shape of the envelope written around every payload. Bumped only when the
## envelope itself changes — a payload whose own schema changed is the provider's
## problem, handled by choosing a different key.
##
## A file carrying any other value is discarded on read rather than migrated:
## snapshots are reconstructible by definition, so the cheap, always-correct
## answer is to refetch.
const ENVELOPE_VERSION := 1

## Reserved first scope segment for STATE, as opposed to cache.
##
## [b]The store's layout puts the game version first and prunes every other
## version at startup, which is right for a cached response and catastrophic for
## anything that is not refetchable.[/b] A queued write, a seen-watermark or a
## pending-schedule list exists nowhere else — deleting it does not cost a
## request, it loses the player's data or replays history at them. Nothing under
## this segment is ever touched by [method prune_other_versions].
##
## Compose a state scope with this as the first segment and the owning player
## after the feature: `"_state/command/{player_id}"`. Cache keeps the version
## first, unchanged: `"{version}/leaderboard"`.
##
## Safe as a reserved name because a game version id is a ULID — `[0-9A-Z]` only,
## so it can never sanitize to this — and an unset version sanitizes to `"_"`
## rather than to this. Both are asserted by the suite.
const STATE_SCOPE := "_state"

const _EXTENSION := ".json"

## Longest a single sanitized path segment may be, so a long key cannot push the
## full path past what the filesystem accepts.
const _MAX_SEGMENT := 64

var _root: String
var _verbose: bool


func _init(root_directory: String, verbose_logging: bool = false) -> void:
	_root = root_directory.rstrip("/")
	_verbose = verbose_logging


## Where this store writes. Useful in diagnostics; not something a game needs.
func root() -> String:
	return _root


# ── Reading and writing ──────────────────────────────────────────────────────

## Reads the snapshot at [param scope]/[param key].
##
## Always returns a [FlockSnapshotResult]; check [member FlockSnapshotResult.found]
## rather than testing the payload, because `null` is a legitimate stored value
## for the routes that answer a nullable model.
func read(scope: String, key: String) -> FlockSnapshotResult:
	var path := path_for(scope, key)
	if not FileAccess.file_exists(path):
		return FlockSnapshotResult.miss()

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_log("read failed to open %s (error %d)" % [path, FileAccess.get_open_error()])
		_evict(path)
		return FlockSnapshotResult.miss()

	var text := file.get_as_text()
	file.close()

	# JSON.new().parse() rather than JSON.parse_string(): the static helper pushes
	# an engine error on malformed input, which would put a red line in the console
	# for what is, here, an ordinary cache miss.
	var parser := JSON.new()
	if parser.parse(text) != OK:
		_log("discarding malformed snapshot %s: %s" % [path, parser.get_error_message()])
		_evict(path)
		return FlockSnapshotResult.miss()

	var envelope: Variant = parser.data
	if typeof(envelope) != TYPE_DICTIONARY:
		_evict(path)
		return FlockSnapshotResult.miss()

	if envelope.get("v") != ENVELOPE_VERSION:
		_log("discarding snapshot %s written by envelope v%s" % [path, envelope.get("v")])
		_evict(path)
		return FlockSnapshotResult.miss()

	if not envelope.has("data"):
		_evict(path)
		return FlockSnapshotResult.miss()

	return FlockSnapshotResult.hit(
		envelope["data"],
		str(envelope.get("stored_at_utc", "")),
		str(envelope.get("sdk", "")))


## Persists [param value] at [param scope]/[param key].
##
## Returns false when the snapshot did not reach disk, so a caller holding data
## that exists nowhere else can say so instead of reporting a success it did not
## get. Never raises — a full disk is a degraded cache, not a broken SDK.
func write(scope: String, key: String, value: Variant) -> bool:
	var path := path_for(scope, key)
	var directory := path.get_base_dir()

	# Before the rename, not merely before the write: renaming into a directory
	# that does not exist fails outright.
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		_log("could not create %s" % [directory])
		return false

	var envelope := {
		"v": ENVELOPE_VERSION,
		"sdk": FlockVersion.SDK_VERSION,
		"stored_at_utc": Time.get_datetime_string_from_system(true, true) + "Z",
		"data": value,
	}

	# A temporary file of this write's own: two copies of the game writing one
	# key at once must not share one (FlockTemporaryFiles).
	var temp_path := FlockTemporaryFiles.path_for(path)
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		_log("could not open %s (error %d)" % [temp_path, FileAccess.get_open_error()])
		return false

	file.store_string(JSON.stringify(envelope))
	file.flush()
	file.close()

	# The swap. Godot's rename replaces an existing destination in one call, so
	# unlike a delete-then-move there is no window where a crash leaves the old
	# snapshot gone and the new one not yet in place. It is also the same call
	# for a first write, so there is no second code path to get wrong.
	if DirAccess.rename_absolute(temp_path, path) != OK:
		_log("could not swap %s into place" % [path])
		_evict(temp_path)
		return false

	return true


## Removes a single snapshot. Silent when there was nothing there.
func delete(scope: String, key: String) -> void:
	_evict(path_for(scope, key))


## Whether a snapshot is on disk at [param scope]/[param key], without reading it.
##
## A file that would read as a miss — malformed, or from a future envelope — still
## counts: this asks whether something is there, not whether it is usable.
func has(scope: String, key: String) -> bool:
	return FileAccess.file_exists(path_for(scope, key))


## Moves the snapshot at [param from_scope]/[param key] to [param to_scope], its
## bytes untouched.
##
## [b]Replaces a snapshot already at the destination[/b] — a caller that must not
## replace one asks [method has] first. Answers false, leaving the snapshot where
## it was, when there was nothing to move or the move failed.
func move(from_scope: String, to_scope: String, key: String) -> bool:
	var from := path_for(from_scope, key)
	if not FileAccess.file_exists(from):
		return false
	var to := path_for(to_scope, key)
	if DirAccess.make_dir_recursive_absolute(to.get_base_dir()) != OK:
		_log("could not create %s" % [to.get_base_dir()])
		return false
	if DirAccess.rename_absolute(from, to) != OK:
		_log("could not move %s to %s" % [from, to])
		return false
	return true


## The scopes directly under [param scope], each in the form a read or a write
## takes. Empty when [param scope] holds none or does not exist.
func child_scopes(scope: String) -> Array[String]:
	var found: Array[String] = []
	var dir := DirAccess.open(_scope_directory(scope))
	if dir == null:
		return found
	for directory_name in dir.get_directories():
		found.append("%s/%s" % [scope, directory_name])
	return found


# ── Bulk eviction ────────────────────────────────────────────────────────────

## Deletes every snapshot under [param scope].
func delete_scope(scope: String) -> void:
	delete_scope_except(scope, [])


## Deletes everything under [param scope] except files whose key begins with one
## of [param keep_key_prefixes].
##
## [b]This is the difference between cache and state.[/b] Some things a provider
## keeps on disk are not refetchable — a seen-watermark, a list of pending
## work — and dropping them either replays history or silently swallows it.
## Those keys survive a scope wipe; genuinely cached responses do not.
func delete_scope_except(scope: String, keep_key_prefixes: Array) -> void:
	var directory := _scope_directory(scope)
	var dir := DirAccess.open(directory)
	if dir == null:
		return

	var sanitized_prefixes: Array[String] = []
	for prefix in keep_key_prefixes:
		sanitized_prefixes.append(_sanitize(str(prefix)))

	for file_name in dir.get_files():
		if not file_name.ends_with(_EXTENSION):
			continue
		var keep := false
		for prefix in sanitized_prefixes:
			if not prefix.is_empty() and file_name.begins_with(prefix):
				keep = true
				break
		if not keep:
			_evict(directory.path_join(file_name))


## Deletes snapshots belonging to every game version except [param keep_version].
##
## Relies on the game version being the [b]first[/b] scope segment — the one
## documented constraint on how providers compose a scope. A build that ships a
## new version should not carry the previous one's cached answers forward.
##
## [b][constant STATE_SCOPE] is never pruned[/b], whatever the version. That is
## the whole reason it exists: everything else here is a copy of something the
## server can re-answer, and state is not.
func prune_other_versions(keep_version: String) -> void:
	var dir := DirAccess.open(_root)
	if dir == null:
		return

	var keep := _sanitize(keep_version)
	for directory_name in dir.get_directories():
		if directory_name == keep or directory_name == STATE_SCOPE:
			continue
		_delete_tree(_root.path_join(directory_name))


## Moves pre-0.10.0 state out of the version-scoped tree and under
## [constant STATE_SCOPE]. Answers how many files were rescued.
##
## [b]One-time, legacy-only, and deliberately not a general mechanism.[/b] Up to
## 0.9.0 the offline write queue was stored at `{version}/command/{player}`, so
## shipping a build with a new `game_version_id` had [method prune_other_versions]
## delete the player's unsent writes — silently, with no error and no log. State
## now lives outside that tree by construction, so nothing written by this version
## or later needs rescuing.
##
## [b]It has to run before the prune, not after[/b], which is why it is a separate
## call the client makes rather than something a provider does when it loads its
## own queue: by then the directory is already gone.
##
## Delete this method once no install predating 0.10.0 can still be upgraded.
func migrate_legacy_state(leaves: Array) -> int:
	var dir := DirAccess.open(_root)
	if dir == null:
		return 0

	var moved := 0
	for directory_name in dir.get_directories():
		if directory_name == STATE_SCOPE:
			continue
		for leaf in leaves:
			var sanitized := _sanitize(str(leaf))
			var legacy := _root.path_join(directory_name).path_join(sanitized)
			if DirAccess.dir_exists_absolute(legacy):
				moved += _move_tree(legacy, _root.path_join(STATE_SCOPE).path_join(sanitized))
	if moved > 0:
		_log("rescued %d legacy state file(s) into %s" % [moved, STATE_SCOPE])
	return moved


## Moves every file under [param from] into [param to], merging rather than
## replacing, and removes what it empties. Answers the number of files moved.
##
## Merges because two game versions can each hold a queue for the same player —
## one from before the upgrade and one from a build that was rolled back — and
## losing either is the bug this whole change exists to fix. A file already at the
## destination wins: it belongs to the newer layout.
func _move_tree(from: String, to: String) -> int:
	var dir := DirAccess.open(from)
	if dir == null:
		return 0
	if DirAccess.make_dir_recursive_absolute(to) != OK:
		_log("could not create %s" % [to])
		return 0

	var moved := 0
	for file_name in dir.get_files():
		var destination := to.path_join(file_name)
		if FileAccess.file_exists(destination):
			DirAccess.remove_absolute(from.path_join(file_name))
			continue
		if DirAccess.rename_absolute(from.path_join(file_name), destination) == OK:
			moved += 1
	for directory_name in dir.get_directories():
		moved += _move_tree(from.path_join(directory_name), to.path_join(directory_name))

	# Only ever removes what it has just emptied, so a file it could not move
	# keeps its directory alive rather than being orphaned.
	DirAccess.remove_absolute(from)
	return moved


# ── Paths ────────────────────────────────────────────────────────────────────

## The absolute folder [param scope] is written to, for a caller keeping files of
## its own beside the snapshots (a launch's lock).
func directory_of(scope: String) -> String:
	return _scope_directory(scope)


## Deletes temporary files a crash left anywhere under this store — only those
## older than [constant FlockTemporaryFiles.LEFT_OVER_AFTER_SECONDS], since a
## younger one may be another copy of the game writing right now.
func delete_left_over_files() -> int:
	return FlockTemporaryFiles.delete_left_over(_root, true)


## Absolute path a snapshot occupies. Public so tests can assert layout directly
## rather than inferring it from behaviour.
##
## The file name is the sanitized key plus a hash of the original: sanitizing
## alone would collide two keys differing only in stripped characters, and
## hashing alone would make the cache directory unreadable by hand.
func path_for(scope: String, key: String) -> String:
	return _scope_directory(scope).path_join(
		"%s_%s%s" % [_sanitize(key), _hash8(key), _EXTENSION])


func _scope_directory(scope: String) -> String:
	var path := _root
	for segment in scope.split("/", false):
		path = path.path_join(_sanitize(segment))
	return path


## Reduces an arbitrary id to something every filesystem accepts.
static func _sanitize(id: String) -> String:
	if id.is_empty():
		return "_"
	var out := ""
	for i in id.length():
		var c := id[i]
		out += c if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") \
			or (c >= "0" and c <= "9") or c == "-" or c == "_" else "_"
	return out.substr(0, _MAX_SEGMENT)


static func _hash8(key: String) -> String:
	return key.sha256_text().substr(0, 8)


# ── Internals ────────────────────────────────────────────────────────────────

func _evict(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)


func _log(message: String) -> void:
	if _verbose:
		print("[Flock] snapshot: %s" % [message])
