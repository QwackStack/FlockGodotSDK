extends RefCounted

## An answer served offline is not kept once the server is back — for every
## provider that keeps game-wide content in memory.
##
## [b]The defect this pins.[/b] Each provider remembers what it reads for the rest of
## the launch. It used to remember an answer the offline snapshot served the same
## way, so after one offline read a game showed that copy until it restarted, even
## once the server answered again. Run as one table so a provider cannot pass by not
## having been thought about.
##
## Invariants, identical for every row:
##
## - [b]O1[/b] A live answer is kept: the next call sends nothing, and a reconnect with
##   no offline answer held drops nothing.
## - [b]O2[/b] An answer served offline — after an unreachable call, or while the
##   transport believes it is offline — answers the caller, and the first call after
##   the transport reports the server reachable again asks the server.
## - [b]O3[/b] An answer that lands after [code]clear_cache()[/code] reaches its caller
##   but is kept neither in memory nor on disk.
##
## The offline state is the transport's own latch, armed by a real unreachable call and
## lapsing on its own timer — not a probe the test flips — so the path a game takes is
## the path tested.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/offline_answers"

## How long the offline window lasts here: short, so the lapse can be waited out.
const LATCH_SECONDS := 0.2


func run(t) -> void:
	_cleanup()
	for row in _rows():
		await _row(t, row)
	await _offline_lookup_still_works(t)
	await _queued_change_survives_reconnect(t)
	await _lapse_while_paused(t)
	await _refused_answer_not_kept(t)
	_cleanup()


func _rows() -> Array:
	return [
		{
			"name": "game",
			"route": "/v1/game",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockGameProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			"read": func(p) -> FlockRequest: return p.get_game(),
			"answer": func(n: String) -> String: return _enveloped('{"id":"g-1","name":"%s"}' % n),
			"name_of": func(v) -> String: return v.name,
		},
		{
			"name": "shop catalogue",
			"route": "/v1/shop/shop-1",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockShopProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			"read": func(p) -> FlockRequest: return p.get_by_id("shop-1"),
			"answer": func(n: String) -> String: return '{"id":"shop-1","name":"%s","shop_items":[]}' % n,
			"name_of": func(v) -> String: return v.name,
		},
		{
			"name": "player templates",
			"route": "/v1/player_template",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockPlayerProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			"read": func(p) -> FlockRequest: return p.get_templates(),
			"answer": func(n: String) -> String: return _enveloped('[{"id":"tpl-1","name":"%s"}]' % n),
			"name_of": func(v) -> String: return v[0].name,
		},
		{
			"name": "leaderboard config",
			"route": "/v1/leaderboard/by-name/",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockLeaderboardProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			"read": func(p) -> FlockRequest: return p.get_by_name("Board"),
			"answer": func(n: String) -> String: return _enveloped('{"id":"lb-1","name":"%s"}' % n),
			"name_of": func(v) -> String: return v.name,
		},
		{
			"name": "remote config",
			"route": "/v1/game_config",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockGameConfigProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			"read": func(p) -> FlockRequest: return p.get_configs(),
			"answer": func(n: String) -> String: return _enveloped('[{"id":"cfg-1","name":"%s"}]' % n),
			"name_of": func(v) -> String: return v[0].name,
		},
		{
			"name": "asset library",
			"route": "/v1/asset/a-1",
			"make": func(k: Dictionary) -> FlockProviderBase:
				return FlockAssetProvider.new(k["http"], k["session"], k["events"], k["cache"]),
			# The list is never kept in memory (every call reads); a record by id is.
			"read": func(p) -> FlockRequest: return p.get_by_id("a-1"),
			"answer": func(n: String) -> String: return _enveloped('{"id":"a-1","name":"%s"}' % n),
			"name_of": func(v) -> String: return v.name,
		},
	]


func _row(t, row: Dictionary) -> void:
	t.section("Offline answers — %s" % [row["name"]])
	var kit := _kit(t, ROOT.path_join(str(row["name"]).replace(" ", "_")))
	var http = kit["http"]
	var route: String = row["route"]
	var make: Callable = row["make"]
	var read: Callable = row["read"]
	var answer: Callable = row["answer"]
	var name_of: Callable = row["name_of"]

	t.test("O1: a live answer is kept, and a reconnect with nothing offline held drops nothing")
	http.routes = {route: [{"text": answer.call("first")}]}
	var live = make.call(kit)
	var first: FlockResult = await t.await_request(read.call(live))
	t.check(first.ok, _why(first))
	if not first.ok:
		return
	t.equal(name_of.call(first.value), "first")
	await t.await_request(read.call(live))
	http.offline_changed.emit(false)
	await t.await_request(read.call(live))
	t.equal(http.count(route), 1, "a live answer must be kept for the launch")

	t.test("O2: an answer served after an unreachable call answers the caller")
	http.routes = {route: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var relaunch = make.call(kit)
	var offline: FlockResult = await t.await_request(read.call(relaunch))
	t.check(offline.ok, "the snapshot was not served: " + _why(offline))
	t.equal(name_of.call(offline.value), "first")
	t.check(http.is_likely_offline(), "the unreachable call should have armed the latch")

	t.test("O2: once the latch lapses, the first call asks the server")
	http.routes = {route: [{"text": answer.call("second")}]}
	var sent: int = http.count(route)
	await _until_reported_back(t, http)
	t.check(not http.is_likely_offline(), "the latch should have lapsed")
	var reconnected: FlockResult = await t.await_request(read.call(relaunch))
	_expect_name(t, reconnected, name_of, "second", "the offline copy was kept for the launch")
	t.equal(http.count(route), sent + 1, "the first call after reconnecting must reach the server")

	t.test("O2: an answer served while the latch is open, then a completed exchange")
	var opened = make.call(kit)
	http._arm_offline()
	var while_open: FlockResult = await t.await_request(read.call(opened))
	_expect_name(t, while_open, name_of, "second", "")
	t.equal(http.count(route), sent + 1, "an open latch must not send")
	http.routes = {route: [{"text": answer.call("third")}]}
	http._clear_offline()
	var after_open: FlockResult = await t.await_request(read.call(opened))
	_expect_name(t, after_open, name_of, "third", "the copy served while offline was kept")
	t.equal(http.count(route), sent + 2)

	t.test("O2: an answer the snapshot served after the server was already reported back is dropped at once")
	var late_store := FlockCache.new(FlockSnapshotStore.new(kit["root"]), func() -> bool: return true)
	var behind = make.call({"http": http, "session": kit["session"], "events": kit["events"], "cache": late_store})
	var stale: FlockResult = await t.await_request(read.call(behind))
	_expect_name(t, stale, name_of, "third", "the snapshot did not answer")
	t.check(not http.is_likely_offline(), "the transport must be reporting the server reachable")
	behind._cache = kit["cache"]
	http.routes = {route: [{"text": answer.call("fourth")}]}
	var asked: FlockResult = await t.await_request(read.call(behind))
	_expect_name(t, asked, name_of, "fourth", "the offline copy was kept with no reconnect left to drop it")

	t.test("O3: an answer landing after clear_cache reaches its caller and is not kept")
	var cleared = make.call(kit)
	http.routes = {route: [{"text": answer.call("before clear"), "held": true}]}
	var out: FlockRequest = read.call(cleared)
	cleared.clear_cache()
	http.release()
	var late: FlockResult = await t.await_request(out)
	t.check(late.ok, _why(late))
	var disk = make.call(kit)
	http._arm_offline()
	var from_disk: FlockResult = await t.await_request(read.call(disk))
	t.equal(from_disk.error_code(), FlockError.NETWORK_UNREACHABLE, "the late answer was kept on disk")
	http._clear_offline()
	http.routes = {route: [{"text": answer.call("after clear")}]}
	var next: FlockResult = await t.await_request(read.call(cleared))
	_expect_name(t, next, name_of, "after clear", "the late answer was kept in memory")


## The reason an offline answer stays in memory while offline at all: a lookup that
## leans on a list read earlier — here an asset's record, which its offline download
## needs — must still answer before the server is back.
func _offline_lookup_still_works(t) -> void:
	t.section("Offline answers — a lookup leaning on an offline list")
	var kit := _kit(t, ROOT.path_join("lookup"))
	var http = kit["http"]
	http.routes = {"/v1/asset": [{"text": _enveloped('[{"id":"a-1","name":"first"}]')}]}
	await t.await_request(FlockAssetProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"]).get_all())

	t.test("offline, an asset read by id after the list answers from memory")
	http.routes = {"/v1/asset": [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var provider := FlockAssetProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	t.check((await t.await_request(provider.get_all())).ok, "the list snapshot was not served")
	var one: FlockResult = await t.await_request(provider.get_by_id("a-1"))
	t.check(one.ok, "the record the offline list brought was not kept while offline: " + _why(one))

	t.test("counter-case: after the latch lapses the same lookup asks the server")
	http.routes = {"/v1/asset/a-1": [{"text": _enveloped('{"id":"a-1","name":"renamed"}')}]}
	await _until_reported_back(t, http)
	var fresh: FlockResult = await t.await_request(provider.get_by_id("a-1"))
	_expect_name(t, fresh, func(v) -> String: return v.name, "renamed", "")
	t.equal(http.count("/v1/asset/a-1"), 1)


## The read answered, and with [param expected] — a failed read fails the check rather
## than skipping it.
func _expect_name(t, result: FlockResult, name_of: Callable, expected: String, why: String) -> void:
	t.check(result.ok, _why(result))
	if result.ok:
		t.equal(name_of.call(result.value), expected, why)


## A write queued offline shows its change through the row in memory until it is sent.
## Reconnecting drops what the snapshot served, but not that change: a read in the gap
## before the queue replays would otherwise show the old value.
func _queued_change_survives_reconnect(t) -> void:
	t.section("Offline answers — a change a queued write shows survives reconnecting")
	var kit := _kit(t, ROOT.path_join("queued"))
	var http = kit["http"]
	http.routes = {"/v1/player_data/": [{"text": _enveloped(_row_json("pd-1", 4))}]}
	var seed := FlockPlayerProvider.new(http, kit["session"], kit["events"], kit["cache"])
	await t.await_request(seed.get_data_by_id("pd-1"))
	http.routes = {"/v1/player_data/": [{"text": _enveloped(_row_json("pd-2", 1))}]}
	await t.await_request(seed.get_data_by_id("pd-2"))

	http.routes = {"/v1/player_data/": [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var player := FlockPlayerProvider.new(http, kit["session"], kit["events"], kit["cache"])
	var offline_one: FlockResult = await t.await_request(player.get_data_by_id("pd-1"))
	var offline_two: FlockResult = await t.await_request(player.get_data_by_id("pd-2"))
	t.check(offline_one.ok and offline_two.ok, "the snapshot did not serve both rows")
	if not offline_one.ok:
		return
	var preview := FlockPlayerData.from_dict(JSON.parse_string(_row_json("pd-1", 5)))
	player._apply_server_player_data(preview)

	t.test("after reconnecting, the queued change is still what the row shows")
	http.routes = {"/v1/player_data/": [{"text": _enveloped(_row_json("pd-1", 4))}]}
	http._clear_offline()
	var sent: int = http.count("/v1/player_data/")
	var shown: FlockResult = await t.await_request(player.get_data_by_id("pd-1"))
	t.check(shown.ok, _why(shown))
	if shown.ok:
		t.equal((shown.value as FlockPlayerData).data.get_int("Level", 0), 5, "the queued change was dropped")
	t.equal(http.count("/v1/player_data/"), sent, "the row a write put in memory must not be asked again")

	t.test("the change a write put in memory reaches the snapshot as a whole row")
	http._arm_offline()
	var relaunch := FlockPlayerProvider.new(http, kit["session"], kit["events"], kit["cache"])
	var from_disk: FlockResult = await t.await_request(relaunch.get_data_by_id("pd-1"))
	t.check(from_disk.ok, _why(from_disk))
	if from_disk.ok:
		t.equal((from_disk.value as FlockPlayerData).id, "pd-1", "the snapshot lost the row around the values")
		t.equal((from_disk.value as FlockPlayerData).data.get_int("Level", 0), 5)
	http._clear_offline()

	t.test("counter-case: a row the snapshot served is asked again")
	http.routes = {"/v1/player_data/": [{"text": _enveloped(_row_json("pd-2", 2))}]}
	var other: FlockResult = await t.await_request(player.get_data_by_id("pd-2"))
	t.check(other.ok, _why(other))
	if other.ok:
		t.equal((other.value as FlockPlayerData).data.get_int("Level", 0), 2, "the offline copy was kept")


## The offline window lapses in real time, so a game paused with Engine.time_scale = 0
## still hears that the server is back.
func _lapse_while_paused(t) -> void:
	t.section("Offline answers — the window lapses while the game is paused")
	var kit := _kit(t, ROOT.path_join("paused"))
	var http = kit["http"]
	var heard := {"back": false}
	http.offline_changed.connect(func(is_offline: bool) -> void:
		if not is_offline:
			heard["back"] = true)
	var scale := Engine.time_scale
	Engine.time_scale = 0.0
	http._arm_offline()
	await _until_reported_back(t, http)
	Engine.time_scale = scale

	t.test("the lapse is announced with time_scale 0")
	t.check(heard["back"], "no reachable signal while paused")


## A live answer the read refuses (the wrong shape) is not left on disk, where every
## offline read would serve it and fail the same way until the cache was cleared.
func _refused_answer_not_kept(t) -> void:
	t.section("Offline answers — a refused answer is not kept on disk")
	var kit := _kit(t, ROOT.path_join("refused"))
	var http = kit["http"]
	http.routes = {"/v1/game": [{"text": _enveloped("[1, 2]")}]}
	var game := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])

	t.test("the wrong shape fails the read")
	var wrong: FlockResult = await t.await_request(game.get_game())
	t.equal(wrong.error_code(), FlockError.INVALID_RESPONSE)

	t.test("and an offline read finds nothing cached rather than the refused answer")
	http._arm_offline()
	var offline: FlockResult = await t.await_request(
		FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"]).get_game())
	t.equal(offline.error_code(), FlockError.NETWORK_UNREACHABLE, "the refused answer was kept on disk")
	http._clear_offline()


## Waits, in real time and up to a deadline, for the transport to report the server
## reachable — on the signal itself, not a fixed sleep a slow machine can outrun.
func _until_reported_back(t, http) -> void:
	var deadline := Time.get_ticks_msec() + 3000
	while http._offline_signalled and Time.get_ticks_msec() < deadline:
		await t.root.get_tree().process_frame
	t.check(not http._offline_signalled, "the transport never reported the server reachable")


func _row_json(row_id: String, level: int) -> String:
	return ('{"id":"%s","player_template_id":"tpl-1","game_id":"game-1","player_id":"01M0OFFLINEPLAYER000000000",'
		+ '"data":[{"type":"integer","type_name":"player","field_name":"Level","value":%d}],"created_at":"","updated_at":""}') % [row_id, level]


func _kit(t, root: String) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	http.offline_grace_seconds = LATCH_SECONDS
	t.root.add_child(http)
	var events := FlockEvents.new()
	return {
		"http": http,
		"events": events,
		"root": root,
		"cache": FlockCache.new(FlockSnapshotStore.new(root), http.is_likely_offline),
		"session": FlockSession.new(http, events, FlockTokenStore.new()),
	}


func _enveloped(result: String) -> String:
	return '{"error":null,"response":null,"result":%s}' % [result]


func _why(result: FlockResult) -> String:
	return "" if result.ok else "%s: %s" % [result.error_code(), result.error.message if result.error != null else ""]


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	for directory in DirAccess.get_directories_at(path):
		_delete_tree(path.path_join(directory))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)
