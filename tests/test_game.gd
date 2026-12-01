extends RefCounted

## P1 — the game and its versions.
##
## Three read routes, and the first production consumer of [FlockCache]. That
## matters: F4 shipped the read-through policy with no feature behind it, so its
## "serve a snapshot instead of calling" branch had only ever fired in its own
## tests. Here it is wired to a real provider.
##
## [b]The caching assertions pin what each layer actually promises, which is not
## what "cached" suggests.[/b] The in-memory layer saves the repeat call within a
## run. The snapshot layer saves the call [i]only while offline[/i] — online it
## always refetches, so a running game does not go stale against a dashboard
## edit. Writing the first version of these tests the other way round is what
## surfaced the distinction.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/game"

const GAME := "/v1/game"
const VERSION := "/v1/game_version"
const BY_NAME := "/v1/game_version/by-name/"


static func _routes() -> Array:
	return [
		{"key": "get_game", "path": "/v1/game"},
		{"key": "get_game_version", "path": "/v1/game_version"},
		{"key": "get_game_version_by_name", "path": "/v1/game_version/by-name/{name}"},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	await _guards(t)
	await _routing(t)
	await _decoding(t)
	await _memory_cache(t)
	await _snapshot_cache(t)
	await _clear_cache(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P1 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], "GET")

		# Enveloped, unlike the /v1/player routes the auth suites cover. Picking
		# this wrong passes every fixture and fails only against a real backend,
		# which is the whole reason the shape lives in the table.
		t.test("%s is enveloped and needs no bearer" % [key])
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ENVELOPED)
		t.equal(endpoint["bearer"], false, "the API key identifies the game, not a bearer")

		t.test("%s is retryable — it is a read" % [key])
		t.equal(endpoint["retryable"], true)

	t.test("the game methods exist on FlockGameProvider")
	var kit := _kit(t)
	var provider := FlockGameProvider.new(kit["http"], kit["session"], kit["events"], kit["cache"])
	for name in ["get_game", "get_game_version", "get_game_version_by_name", "clear_cache"]:
		t.check(provider.has_method(name), "missing " + name)


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P1 — guards")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])

	t.test("an empty version name is refused before anything is sent")
	# The name is a path segment, so an empty one would address /by-name/ and
	# silently mean something else.
	var refused: FlockResult = await t.await_request(provider.get_game_version_by_name(""))
	t.check(not refused.ok)
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0)

	t.test("none of the reads needs a signed-in player")
	# These routes are keyed by the API key. A session guard here would break the
	# loading-screen case these exist for.
	t.check(not (kit["session"] as FlockSession).is_signed_in(), "precondition: signed out")
	http.routes = _route_table()
	for call in [provider.get_game(), provider.get_game_version()]:
		var result: FlockResult = await t.await_request(call)
		t.check(result.ok, "a signed-out read should still succeed")


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("P1 — routing")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("get_game reads /v1/game")
	var game: FlockResult = await t.await_request(provider.get_game())
	t.check(game.ok, _describe(game))
	t.equal(http.count(GAME), 1)

	t.test("get_game_version reads /v1/game_version")
	var version: FlockResult = await t.await_request(provider.get_game_version())
	t.check(version.ok, _describe(version))
	t.equal(http.count(VERSION), 1)

	t.test("get_game_version_by_name puts the name in the path, percent-encoded")
	var named: FlockResult = await t.await_request(provider.get_game_version_by_name("Live Build"))
	t.check(named.ok, _describe(named))
	t.check(http.last_url.contains("/by-name/Live%20Build"),
		"got: " + http.last_url)

	t.test("no read carries a body")
	for key in [GAME, VERSION]:
		t.equal(http.bodies[key], "", key + " is a GET")


# ── Decoding ─────────────────────────────────────────────────────────────────

func _decoding(t) -> void:
	t.section("P1 — decoding")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	var game: FlockGame = (await t.await_request(provider.get_game())).value
	t.test("every member of FlockGame is read")
	t.equal(game.id, "g-1")
	t.equal(game.name, "Duck Game")
	t.equal(game.read_me, "a game about ducks")
	t.equal(game.stage, "live")
	t.equal(game.studio_id, "s-1")
	t.equal(game.created_at, "2026-01-01T00:00:00Z")

	t.test("a null deleted_at reads as absent, not as the string \"<null>\"")
	t.equal(game.deleted_at, "")
	t.check(not game.is_deleted())

	t.test("a soft-deleted game reports itself deleted")
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var provider2 := FlockGameProvider.new(http2, kit2["session"], kit2["events"], kit2["cache"])
	http2.routes = {GAME: [{"text": _enveloped(_game_payload({"deleted_at": "2026-02-02T00:00:00Z"}))}]}
	var deleted: FlockGame = (await t.await_request(provider2.get_game())).value
	t.check(deleted.is_deleted())
	t.equal(deleted.deleted_at, "2026-02-02T00:00:00Z")

	var version: FlockGameVersion = (await t.await_request(provider.get_game_version())).value
	t.test("every member of FlockGameVersion is read")
	t.equal(version.id, "gv-1")
	t.equal(version.name, "1.0.0")
	t.equal(version.release_type, FlockGameVersion.RELEASE_CORE)
	t.equal(version.env, FlockGameVersion.ENV_PROD)

	t.test("is_production is true only for prod")
	t.check(version.is_production())

	# preprod is neither dev nor prod, and an inverted "not dev" check would call
	# it production — which is how a debug build ends up pointed at live data.
	for env in [FlockGameVersion.ENV_DEV, FlockGameVersion.ENV_PREPROD]:
		var kit3 := _kit(t)
		var http3 = kit3["http"]
		var provider3 := FlockGameProvider.new(http3, kit3["session"], kit3["events"], kit3["cache"])
		http3.routes = {VERSION: [{"text": _enveloped(_version_payload({"env": env}))}]}

		t.test("is_production is false for %s" % [env])
		var other: FlockGameVersion = (await t.await_request(provider3.get_game_version())).value
		t.check(not other.is_production(), env + " must not read as production")

	t.test("an unknown release type or env passes through rather than being rejected")
	# Both are open sets the server can widen; collapsing an unfamiliar value
	# onto a known one would be worse than reporting it verbatim.
	var kit4 := _kit(t)
	var http4 = kit4["http"]
	var provider4 := FlockGameProvider.new(http4, kit4["session"], kit4["events"], kit4["cache"])
	http4.routes = {VERSION: [{"text": _enveloped(_version_payload(
		{"release_type": "canary", "env": "staging"}))}]}
	var future: FlockResult = await t.await_request(provider4.get_game_version())
	t.check(future.ok, "an unfamiliar value must not fail the read")
	t.equal(future.value.release_type, "canary")
	t.equal(future.value.env, "staging")
	t.check(not future.value.is_production())

	t.test("a success carrying no object fails rather than yielding a blank model")
	var kit5 := _kit(t)
	var http5 = kit5["http"]
	var provider5 := FlockGameProvider.new(http5, kit5["session"], kit5["events"], kit5["cache"])
	http5.routes = {GAME: [{"text": '{"error":null,"response":null,"result":"not an object"}'}]}
	var malformed: FlockResult = await t.await_request(provider5.get_game())
	t.check(not malformed.ok)
	t.equal(malformed.error_code(), FlockError.INVALID_RESPONSE)


# ── The in-memory layer ──────────────────────────────────────────────────────

func _memory_cache(t) -> void:
	t.section("P1 — in-memory cache")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()

	t.test("a repeat read makes no second request")
	var first: FlockResult = await t.await_request(provider.get_game())
	var second: FlockResult = await t.await_request(provider.get_game())
	t.check(first.ok and second.ok)
	t.equal(http.count(GAME), 1, "the second call should have been served from memory")

	t.test("the same object is handed back, not a re-parsed copy")
	t.check(first.value == second.value)

	t.test("a memory hit still emits on a later frame, never inline")
	# The fast path must behave like every other call, or a caller that connects
	# after the method returns would miss a cached answer specifically.
	#
	# Asserted on the SIGNAL, not on is_done(): a resolved handle reports
	# is_done() true straight away, because that means "completion is scheduled"
	# rather than "the signal has fired". Checking is_done() here would be
	# testing the wrong half of the guarantee.
	var fired := {"count": 0}
	var handle: FlockRequest = provider.get_game()
	handle.completed.connect(func(_r: FlockResult) -> void: fired["count"] += 1)
	t.equal(fired["count"], 0, "emitting inline would land before any subscriber connects")
	await t.settle()
	t.equal(fired["count"], 1)

	t.test("each version name is cached separately")
	await t.await_request(provider.get_game_version_by_name("alpha"))
	await t.await_request(provider.get_game_version_by_name("beta"))
	await t.await_request(provider.get_game_version_by_name("alpha"))
	t.equal(http.count(BY_NAME + "alpha"), 1, "alpha should have been fetched once")
	t.equal(http.count(BY_NAME + "beta"), 1)


# ── The snapshot layer ───────────────────────────────────────────────────────

func _snapshot_cache(t) -> void:
	t.section("P1 — snapshot cache")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()
	await t.await_request(provider.get_game())

	t.test("a successful read is written through to disk")
	var stored := (kit["cache"] as FlockCache).peek(_scope_for(http), "game")
	t.check(stored.found, "nothing was written to the snapshot store")

	t.test("the snapshot is version-scoped, as the store requires")
	# The store prunes by first scope segment, so a build shipping a new version
	# drops the previous one's answers rather than serving them.
	var path := (kit["cache"] as FlockCache).store().path_for(_scope_for(http), "game")
	t.check(path.contains("gv-1"), "expected the game version in the path — got " + path)

	t.test("a fresh provider still calls while online — the snapshot is not a freshness cache")
	# Worth pinning because it is the opposite of what "cached on disk" suggests.
	# read_through serves a snapshot only while the transport believes it is
	# offline; online it always calls and writes through, so a running game does
	# not go stale against a dashboard edit. Saving the repeat call within a run
	# is the in-memory layer's job, not this one's.
	var http_b = AuthSuite.RouteFake.new()
	http_b.configure("https://api.example.test", "key-123", "gv-1")
	t.root.add_child(http_b)
	http_b.routes = _route_table()
	var provider_b := FlockGameProvider.new(http_b, kit["session"], kit["events"], kit["cache"])
	var refetched: FlockResult = await t.await_request(provider_b.get_game())
	t.check(refetched.ok)
	t.equal(refetched.value.id, "g-1")
	t.equal(http_b.count(GAME), 1, "online reads stay fresh rather than trusting the disk")

	t.test("an unreachable server is served from the snapshot")
	var offline := FlockCache.new(FlockSnapshotStore.new(ROOT), func() -> bool: return true)
	var http_c = AuthSuite.RouteFake.new()
	http_c.configure("https://api.example.test", "key-123", "gv-1")
	t.root.add_child(http_c)
	var provider_c := FlockGameProvider.new(http_c, kit["session"], kit["events"], offline)
	var served: FlockResult = await t.await_request(provider_c.get_game())
	t.check(served.ok, "the snapshot should have answered while offline")
	t.equal(served.value.id, "g-1")
	t.equal(http_c.calls.size(), 0, "offline must not attempt the call")

	t.test("offline with nothing cached fails rather than hanging on a doomed call")
	var empty := FlockCache.new(
		FlockSnapshotStore.new(ROOT.path_join("empty")), func() -> bool: return true)
	var provider_d := FlockGameProvider.new(http_c, kit["session"], kit["events"], empty)
	var nothing: FlockResult = await t.await_request(provider_d.get_game_version())
	t.check(not nothing.ok)
	t.equal(nothing.error_code(), FlockError.NETWORK_UNREACHABLE)


# ── clear_cache ──────────────────────────────────────────────────────────────

func _clear_cache(t) -> void:
	t.section("P1 — clear_cache")

	var kit := _kit(t)
	var http = kit["http"]
	var provider := FlockGameProvider.new(http, kit["session"], kit["events"], kit["cache"])
	http.routes = _route_table()
	await t.await_request(provider.get_game())
	await t.await_request(provider.get_game_version_by_name("alpha"))
	t.equal(http.count(GAME), 1)

	provider.clear_cache()

	t.test("clear_cache drops the in-memory copy — the next read calls again")
	await t.await_request(provider.get_game())
	t.equal(http.count(GAME), 2)

	t.test("clear_cache drops the by-name entries too")
	await t.await_request(provider.get_game_version_by_name("alpha"))
	t.equal(http.count(BY_NAME + "alpha"), 2)

	t.test("clear_cache removes the snapshots as well as the memory")
	# Memory alone would leave the next launch serving the stale copy from disk,
	# which is the state this method exists to escape.
	provider.clear_cache()
	t.check(not (kit["cache"] as FlockCache).peek(_scope_for(http), "game").found)

	t.test("clear_cache is safe with caching disabled")
	var kit2 := _kit(t, false)
	var provider2 := FlockGameProvider.new(
		kit2["http"], kit2["session"], kit2["events"], kit2["cache"])
	provider2.clear_cache()
	t.check(true, "no store to clear, and no crash getting there")


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("P1 — FlockClient -> Flock.game")

	var client = preload("res://addons/flock/core/flock_client.gd").new()

	t.test("game is null before initialize")
	t.check(client.game == null, "a provider without a transport has nothing to do")

	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.auto_initialize = false

	t.test("initialize builds the game provider")
	t.check(client.initialize(config).ok)
	t.check(client.game != null)
	t.check(client.game is FlockGameProvider)

	t.test("re-initializing against another environment rebuilds it")
	# Otherwise a provider would keep serving the previous environment's cached
	# answers after a switch, which is the same reason the token store is rebuilt.
	var previous = client.game
	config.api_url = "https://other.example.test"
	t.check(client.initialize(config).ok)
	t.check(client.game != previous, "the provider should not survive a re-initialize")

	client.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

func _route_table() -> Dictionary:
	return {
		BY_NAME + "alpha": [{"text": _enveloped(_version_payload({"name": "alpha"}))}],
		BY_NAME + "beta": [{"text": _enveloped(_version_payload({"name": "beta"}))}],
		BY_NAME: [{"text": _enveloped(_version_payload({}))}],
		VERSION: [{"text": _enveloped(_version_payload({}))}],
		GAME: [{"text": _enveloped(_game_payload({}))}],
	}


## The scope the provider composes, rebuilt here so the assertions do not simply
## ask the provider what it did.
func _scope_for(http) -> String:
	var version: String = http.game_version_id
	return "%s/game" % [version if not version.is_empty() else "_"]


func _kit(t, caching: bool = true) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return false)
	return {
		"http": http,
		"events": events,
		"cache": cache,
		"session": FlockSession.new(http, events, FlockTokenStore.new()),
	}


func _enveloped(result: Dictionary) -> String:
	return JSON.stringify({"error": null, "response": null, "result": result})


func _game_payload(overrides: Dictionary) -> Dictionary:
	var payload := {
		"id": "g-1",
		"name": "Duck Game",
		"read_me": "a game about ducks",
		"stage": "live",
		"studio_id": "s-1",
		"created_at": "2026-01-01T00:00:00Z",
		"updated_at": "2026-01-02T00:00:00Z",
		"deleted_at": null,
	}
	payload.merge(overrides, true)
	return payload


func _version_payload(overrides: Dictionary) -> Dictionary:
	var payload := {
		"id": "gv-1",
		"name": "1.0.0",
		"release_type": FlockGameVersion.RELEASE_CORE,
		"env": FlockGameVersion.ENV_PROD,
		"created_at": "2026-01-01T00:00:00Z",
		"updated_at": "2026-01-02T00:00:00Z",
	}
	payload.merge(overrides, true)
	return payload


func _describe(result: FlockResult) -> String:
	return "ok" if result.ok else str(result.error)


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)
