extends RefCounted

## F4a — FlockSnapshotStore, the disk layer.
##
## Every test works in a throwaway directory under `user://`, wiped before use,
## so a run can never read what a previous run left behind and the suite has no
## order dependency. Nothing here touches the network — the store has no notion
## of one.

const ROOT := "user://flock_test/snapshots"


func run(t) -> void:
	_round_trip(t)
	_corruption(t)
	_layout(t)
	_eviction(t)
	_failure_reporting(t)


# ── Round trip ───────────────────────────────────────────────────────────────

func _round_trip(t) -> void:
	t.section("FlockSnapshotStore (round trip)")

	var store := _fresh()

	t.test("a written snapshot reads back")
	t.check(store.write("gv-9/player", "profile", {"id": "p1", "name": "Ada"}))
	var hit: FlockSnapshotResult = store.read("gv-9/player", "profile")
	t.check(hit.found)
	t.equal(hit.data["name"], "Ada")

	t.test("an absent key is a miss, not an error")
	var absent: FlockSnapshotResult = store.read("gv-9/player", "never-written")
	t.check(not absent.found)
	t.equal(absent.data, null)

	t.test("`found` is the hit test — a stored null is real data")
	# Two routes answer a nullable model ("no party", "no ban"). Testing the
	# payload instead would send the caller back to the network every time.
	t.check(store.write("gv-9/player", "ban", null))
	var null_hit: FlockSnapshotResult = store.read("gv-9/player", "ban")
	t.check(null_hit.found, "a cached null must still be a hit")
	t.equal(null_hit.data, null)

	t.test("arrays and scalars survive the round trip")
	store.write("gv-9/leaderboard", "top", [{"rank": 1}, {"rank": 2}])
	var arr: FlockSnapshotResult = store.read("gv-9/leaderboard", "top")
	t.check(arr.found)
	t.equal(arr.data.size(), 2)
	t.equal(arr.data[1]["rank"], 2)

	t.test("the envelope records version, SDK and write time")
	var raw: Dictionary = _raw_envelope(store, "gv-9/player", "profile")
	t.equal(raw["v"], FlockSnapshotStore.ENVELOPE_VERSION)
	t.equal(raw["sdk"], FlockVersion.SDK_VERSION)
	t.check(str(raw["stored_at_utc"]).ends_with("Z"), "write time should be UTC ISO-8601")
	t.check(raw.has("data"))

	t.test("the read reports the write time back to the caller")
	# The store never expires anything, so staleness is the caller's judgement
	# and this is what they judge from.
	var stamped: FlockSnapshotResult = store.read("gv-9/player", "profile")
	t.equal(stamped.stored_at_utc, raw["stored_at_utc"])
	t.equal(stamped.sdk_version, FlockVersion.SDK_VERSION)

	t.test("rewriting a key replaces it in one step")
	# The atomic swap: a pre-existing destination is overwritten by the rename
	# itself, so no crash window exists where the old snapshot is already gone.
	store.write("gv-9/player", "profile", {"name": "Grace"})
	t.equal(store.read("gv-9/player", "profile").data["name"], "Grace")

	t.test("no .tmp file is left behind")
	var leftovers := _files_in(store.path_for("gv-9/player", "profile").get_base_dir())
	for name in leftovers:
		t.check(not name.ends_with(".tmp"), "stray temp file: " + name)


# ── Corruption and version drift ─────────────────────────────────────────────

func _corruption(t) -> void:
	t.section("FlockSnapshotStore (every failure is a miss)")

	var store := _fresh()

	t.test("truncated JSON is a miss and the file is evicted")
	store.write("s", "torn", {"a": 1})
	var torn_path: String = store.path_for("s", "torn")
	_overwrite(torn_path, '{"v":1,"data":{"x":')
	t.check(not store.read("s", "torn").found)
	t.check(not FileAccess.file_exists(torn_path), "a file that cannot be parsed should not be kept")

	t.test("an envelope from another version is discarded rather than migrated")
	# Snapshots are reconstructible by definition, so refetching is always
	# correct and always cheaper than a migration path.
	store.write("s", "old", {"a": 1})
	var old_path: String = store.path_for("s", "old")
	_overwrite(old_path, '{"v":999,"sdk":"9.9.9","stored_at_utc":"x","data":{"a":1}}')
	t.check(not store.read("s", "old").found)
	t.check(not FileAccess.file_exists(old_path))

	t.test("a JSON root that is not an object is a miss")
	store.write("s", "bare", {"a": 1})
	var bare_path: String = store.path_for("s", "bare")
	_overwrite(bare_path, '[1,2,3]')
	t.check(not store.read("s", "bare").found)

	t.test("an envelope with no data member is a miss")
	store.write("s", "empty", {"a": 1})
	_overwrite(store.path_for("s", "empty"), '{"v":1,"sdk":"0.1.0","stored_at_utc":"x"}')
	t.check(not store.read("s", "empty").found)

	t.test("a miss on a corrupt file does not disturb its neighbours")
	store.write("s", "healthy", {"ok": true})
	_overwrite(store.path_for("s", "sick"), "not json at all")
	store.read("s", "sick")
	t.check(store.read("s", "healthy").found, "eviction must be per-file")


# ── Path layout ──────────────────────────────────────────────────────────────

func _layout(t) -> void:
	t.section("FlockSnapshotStore (path layout)")

	var store := _fresh()

	t.test("scope segments become nested directories")
	var path: String = store.path_for("gv-9/notification/player-42", "inbox")
	t.check(path.contains("gv-9/notification/player-42"), "got " + path)

	t.test("unsafe characters are stripped from the file name")
	var risky: String = store.path_for("s", "a/b:c*d").get_file()
	for c in ["/", ":", "*"]:
		t.check(not risky.contains(c), "unsafe char survived: " + risky)

	t.test("keys differing only in stripped characters do not collide")
	# Sanitizing alone would map both to the same name; the hash is what keeps
	# them apart, and the readable prefix is what keeps the directory greppable.
	var a: String = store.path_for("s", "a/b")
	var b: String = store.path_for("s", "a_b")
	t.check(a != b, "both resolved to " + a)
	store.write("s", "a/b", {"which": "slash"})
	store.write("s", "a_b", {"which": "underscore"})
	t.equal(store.read("s", "a/b").data["which"], "slash")
	t.equal(store.read("s", "a_b").data["which"], "underscore")

	t.test("an empty scope segment still produces a valid path")
	t.check(store.write("", "rootlevel", {"ok": true}))
	t.check(store.read("", "rootlevel").found)

	t.test("a very long key does not produce an unusable path")
	var long_key := "k".repeat(400)
	t.check(store.write("s", long_key, {"ok": true}))
	t.check(store.read("s", long_key).found)
	t.check(store.path_for("s", long_key).get_file().length() < 128)


# ── Eviction ─────────────────────────────────────────────────────────────────

func _eviction(t) -> void:
	t.section("FlockSnapshotStore (eviction)")

	var store := _fresh()

	t.test("delete removes one key and leaves the rest")
	store.write("s", "a", {"n": 1})
	store.write("s", "b", {"n": 2})
	store.delete("s", "a")
	t.check(not store.read("s", "a").found)
	t.check(store.read("s", "b").found)

	t.test("deleting a key that was never written is silent")
	store.delete("s", "ghost")
	t.check(true, "reaching this line is the assertion")

	t.test("delete_scope clears the whole scope")
	store.write("wipe", "a", {})
	store.write("wipe", "b", {})
	store.delete_scope("wipe")
	t.check(not store.read("wipe", "a").found)
	t.check(not store.read("wipe", "b").found)

	t.test("delete_scope_except preserves state while dropping cache")
	# The distinction that matters: a seen-watermark or a pending-write list is
	# not refetchable, and dropping it either replays history or swallows it.
	store.write("mixed", "state_watermark", {"seen": 7})
	store.write("mixed", "state_pending", {"queued": 2})
	store.write("mixed", "inbox", {"rows": []})
	store.delete_scope_except("mixed", ["state_"])
	t.check(store.read("mixed", "state_watermark").found, "state must survive a cache wipe")
	t.check(store.read("mixed", "state_pending").found)
	t.check(not store.read("mixed", "inbox").found, "cached responses must not")

	t.test("delete_scope_except with no prefixes clears everything")
	store.write("all", "x", {})
	store.delete_scope_except("all", [])
	t.check(not store.read("all", "x").found)

	t.test("prune_other_versions keeps only the named version")
	store.write("gv-1/player", "profile", {"v": 1})
	store.write("gv-2/player", "profile", {"v": 2})
	store.write("gv-3/player", "profile", {"v": 3})
	store.prune_other_versions("gv-2")
	t.check(not store.read("gv-1/player", "profile").found)
	t.check(store.read("gv-2/player", "profile").found, "the kept version must survive")
	t.check(not store.read("gv-3/player", "profile").found)

	t.test("pruning to a version that has nothing cached clears the store")
	store.write("gv-4/player", "profile", {})
	store.prune_other_versions("gv-nothing")
	t.check(not store.read("gv-4/player", "profile").found)


# ── Honest failure reporting ─────────────────────────────────────────────────

func _failure_reporting(t) -> void:
	t.section("FlockSnapshotStore (write failure is reported)")

	var store := _fresh()

	t.test("write returns false when the snapshot cannot reach disk")
	# A caller holding data that exists nowhere else has to be able to tell.
	# Blocking the directory with a file of the same name is the cheapest way to
	# make mkdir fail without special filesystem permissions.
	var blocker := ROOT.path_join("blocked")
	DirAccess.make_dir_recursive_absolute(ROOT)
	_overwrite(blocker, "not a directory")
	t.check(not store.write("blocked/deeper", "x", {"a": 1}),
		"a failed write must report false rather than claiming success")

	t.test("a failed write leaves no partial file behind")
	t.check(not FileAccess.file_exists(store.path_for("blocked/deeper", "x") + ".tmp"))


# ── Helpers ──────────────────────────────────────────────────────────────────

func _fresh() -> FlockSnapshotStore:
	_delete_tree(ROOT)
	DirAccess.make_dir_recursive_absolute(ROOT)
	return FlockSnapshotStore.new(ROOT)


func _raw_envelope(store: FlockSnapshotStore, scope: String, key: String) -> Dictionary:
	var parser := JSON.new()
	parser.parse(FileAccess.open(store.path_for(scope, key), FileAccess.READ).get_as_text())
	return parser.data


func _overwrite(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.flush()
	f.close()


func _files_in(directory: String) -> PackedStringArray:
	var dir := DirAccess.open(directory)
	return dir.get_files() if dir != null else PackedStringArray()


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)
