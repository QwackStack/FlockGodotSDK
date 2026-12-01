extends RefCounted

## F4b — FlockCache, the read-through policy.
##
## The store is real (a throwaway directory under `user://`); the network is not.
## Every fetch here is a Callable returning a pre-resolved `FlockRequest`, and it
## records whether it was invoked — which is how the "served from cache without
## calling" rows are proven rather than assumed. Nothing touches the network.

const ROOT := "user://flock_test/cache"


func run(t) -> void:
	await _disabled(t)
	await _offline(t)
	await _online(t)
	await _fallback(t)
	await _direct_access(t)
	_client_wiring(t)


# ── Disabled ─────────────────────────────────────────────────────────────────

func _disabled(t) -> void:
	t.section("FlockCache (disabled)")

	var cache := FlockCache.new(null, func() -> bool: return false)

	t.test("a disabled cache reports itself disabled")
	t.check(not cache.is_enabled())

	t.test("every call goes straight through")
	var calls := {"n": 0}
	var result: FlockResult = await t.await_request(
		cache.read_through("s", "k", _fetch_ok(calls, {"fresh": true})))
	t.check(result.ok)
	t.equal(result.value["fresh"], true)
	t.equal(calls["n"], 1)

	t.test("nothing is written and nothing is served")
	# Providers never branch on whether caching is on, so a disabled cache has to
	# behave as a transparent pass-through rather than as an error.
	t.check(not cache.peek("s", "k").found)
	t.check(not cache.put("s", "k", {"a": 1}))


# ── Offline ──────────────────────────────────────────────────────────────────

func _offline(t) -> void:
	t.section("FlockCache (offline window open)")

	var state := {"offline": false}
	var cache := _cache(state)

	t.test("a hit is served without calling the network at all")
	# This is the whole point of the layer, and the reason the latch has to be
	# able to expire: while this branch runs, no exchange happens.
	cache.put("s", "profile", {"name": "cached"})
	state["offline"] = true
	var calls := {"n": 0}
	var served: FlockResult = await t.await_request(
		cache.read_through("s", "profile", _fetch_ok(calls, {"name": "network"})))
	t.check(served.ok)
	t.equal(served.value["name"], "cached")
	t.equal(calls["n"], 0, "the fetch must not be invoked while a snapshot can answer")

	t.test("a miss fails fast instead of hanging on a doomed request")
	var miss_calls := {"n": 0}
	var missed: FlockResult = await t.await_request(
		cache.read_through("s", "absent", _fetch_ok(miss_calls, {})))
	t.check(not missed.ok)
	t.equal(missed.error.code, FlockError.NETWORK_UNREACHABLE)
	t.equal(miss_calls["n"], 0)

	t.test("the failure explains itself rather than reporting a bare error")
	t.check(missed.error.message.to_lower().contains("cach"),
		"got: " + missed.error.message)

	t.test("once the probe reports reachable again, a request is let through")
	# The policy half of the re-probe: that the window expires on its own is the
	# transport's job and is asserted in the offline-latch suite. This asserts the
	# other half — that a lapsed window actually results in a call, since serving
	# cache is precisely what would otherwise stop the SDK ever finding out.
	state["offline"] = false
	var probe := {"n": 0}
	var fresh: FlockResult = await t.await_request(
		cache.read_through("s", "profile", _fetch_ok(probe, {"name": "network"})))
	t.check(fresh.ok)
	t.equal(fresh.value["name"], "network")
	t.equal(probe["n"], 1, "the lapsed window must allow exactly one attempt")


# ── Online ───────────────────────────────────────────────────────────────────

func _online(t) -> void:
	t.section("FlockCache (online)")

	var state := {"offline": false}
	var cache := _cache(state)

	t.test("a successful call is written through")
	var calls := {"n": 0}
	var result: FlockResult = await t.await_request(
		cache.read_through("s", "k", _fetch_ok(calls, {"v": 1})))
	t.check(result.ok)
	t.equal(calls["n"], 1)
	var stored: FlockSnapshotResult = cache.peek("s", "k")
	t.check(stored.found, "a fresh response should have been cached")
	t.equal(stored.data["v"], 1)

	t.test("a later success overwrites the cached copy")
	await t.await_request(cache.read_through("s", "k", _fetch_ok(calls, {"v": 2})))
	t.equal(cache.peek("s", "k").data["v"], 2)

	t.test("a fetch that completes before it returns still works")
	# The SDK takes this path constantly — guard failures and validation errors
	# resolve their handle before the caller ever sees it.
	var immediate: FlockResult = await t.await_request(
		cache.read_through("s", "immediate",
			func() -> FlockRequest: return FlockRequest._succeeded({"v": 9})))
	t.check(immediate.ok)
	t.equal(immediate.value["v"], 9)

	t.test("an asynchronous fetch completes and is written through")
	# Every test above hands read_through a pre-resolved handle, which takes the
	# synchronous branch. A real provider call is not resolved when read_through
	# inspects it, and that path was broken: the fetch handle was referenced only
	# by the connection read_through made, so it was collected before its own
	# deferred emit and the await hung forever. Covered here so the async branch
	# is exercised, not just the fast one.
	var slow: FlockResult = await t.await_request(
		cache.read_through("s", "async", _async_fetch(t, {"v": 42})))
	t.check(slow.ok, "an async fetch must complete")
	t.equal(slow.value["v"], 42)
	t.equal(cache.peek("s", "async").data["v"], 42, "and still be written through")

	t.test("a fetch that returns no handle is reported, not crashed on")
	var broken: FlockResult = await t.await_request(
		cache.read_through("s", "broken", func() -> FlockRequest: return null))
	t.check(not broken.ok)
	t.equal(broken.error.code, FlockError.INVALID_ARGUMENT)


# ── Failure fallback ─────────────────────────────────────────────────────────

func _fallback(t) -> void:
	t.section("FlockCache (fallback on failure)")

	var state := {"offline": false}
	var cache := _cache(state)

	t.test("an unreachable call falls back to a cached answer")
	cache.put("s", "profile", {"name": "cached"})
	var fell: FlockResult = await t.await_request(
		cache.read_through("s", "profile",
			_fetch_fail(FlockError.NETWORK_UNREACHABLE, 0)))
	t.check(fell.ok, "a stale answer beats no answer")
	t.equal(fell.value["name"], "cached")

	t.test("a timed-out call also falls back to cache")
	# This engine reports a refused connection as a timeout, so a cache that only
	# fell back on NETWORK_UNREACHABLE would never serve stale data for the most
	# common real failure. See FlockError.reached_server().
	cache.put("s", "slow", {"name": "cached"})
	var timed_out: FlockResult = await t.await_request(
		cache.read_through("s", "slow", _fetch_fail(FlockError.TIMEOUT, 0)))
	t.check(timed_out.ok, "a timeout means the server never answered")
	t.equal(timed_out.value["name"], "cached")

	t.test("an unreachable call with nothing cached returns the failure")
	var bare: FlockResult = await t.await_request(
		cache.read_through("s", "uncached",
			_fetch_fail(FlockError.NETWORK_UNREACHABLE, 0)))
	t.check(not bare.ok)
	t.equal(bare.error.code, FlockError.NETWORK_UNREACHABLE)

	t.test("a 500 does NOT fall back to cache")
	# The server answered. Serving a snapshot here would hide a live backend
	# fault behind stale data and the game would never learn anything was wrong.
	cache.put("s", "server_error", {"name": "cached"})
	var five: FlockResult = await t.await_request(
		cache.read_through("s", "server_error",
			_fetch_fail(FlockError.SERVER_ERROR, 500)))
	t.check(not five.ok, "an error status is news, not an offline condition")
	t.equal(five.error.status, 500)

	t.test("a 404 does NOT fall back to cache")
	cache.put("s", "gone", {"name": "cached"})
	var four: FlockResult = await t.await_request(
		cache.read_through("s", "gone", _fetch_fail(FlockError.NOT_FOUND, 404)))
	t.check(not four.ok)
	t.equal(four.error.status, 404)

	t.test("a failed call does not overwrite what was cached")
	t.check(cache.peek("s", "server_error").found)
	t.equal(cache.peek("s", "server_error").data["name"], "cached")


# ── put / peek ───────────────────────────────────────────────────────────────

func _direct_access(t) -> void:
	t.section("FlockCache (put / peek)")

	var state := {"offline": false}
	var cache := _cache(state)

	t.test("put stores and peek reads without any network path")
	t.check(cache.put("s", "direct", {"a": 1}))
	var seen: FlockSnapshotResult = cache.peek("s", "direct")
	t.check(seen.found)
	t.equal(seen.data["a"], 1)

	t.test("peek on an absent key misses rather than calling anything")
	t.check(not cache.peek("s", "nothing").found)


# ── The autoload's wiring ────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("FlockClient -> FlockCache")

	var client: Node = load("res://addons/flock/core/flock_client.gd").new()

	t.test("there is no cache before initialize()")
	t.check(client._cache == null)

	t.test("initialize() builds an enabled cache when config asks for one")
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.offline_cache_directory = ROOT.path_join("wired")
	config.offline_cache_enabled = true
	client.initialize(config)
	var cache: FlockCache = client._cache
	t.check(cache != null)
	t.check(cache.is_enabled())

	t.test("the configured directory is the one actually used")
	t.equal(cache.store().root(), ROOT.path_join("wired"))

	t.test("the latch window reaches the transport")
	config.offline_grace_seconds = 7.0
	client.initialize(config)
	t.equal(client._http.offline_grace_seconds, 7.0)

	t.test("disabling the cache yields a pass-through, not a null")
	# Providers never branch on whether caching is on, so this must still be a
	# usable object rather than something every call site has to null-check.
	config.offline_cache_enabled = false
	client.initialize(config)
	var off: FlockCache = client._cache
	t.check(off != null, "a disabled cache must still be an object")
	t.check(not off.is_enabled())
	t.check(not off.put("s", "k", {"a": 1}))

	t.test("re-initializing rebuilds the cache rather than reusing it")
	# The directory and the enabled flag both come from config, so an
	# environment switch must not keep serving the previous one's snapshots.
	config.offline_cache_enabled = true
	config.offline_cache_directory = ROOT.path_join("second")
	client.initialize(config)
	t.equal(client._cache.store().root(), ROOT.path_join("second"))

	t.test("initializing with a game version prunes the other versions")
	var pruning: Node = load("res://addons/flock/core/flock_client.gd").new()
	var seeded := FlockSnapshotStore.new(ROOT.path_join("pruned"))
	seeded.write("gv-old/player", "profile", {"stale": true})
	seeded.write("gv-new/player", "profile", {"stale": false})
	var versioned := FlockConfig.new()
	versioned.api_url = "https://api.example.test"
	versioned.api_key = "key-123"
	versioned.offline_cache_directory = ROOT.path_join("pruned")
	versioned.game_version_id = "gv-new"
	pruning.initialize(versioned)
	t.check(not seeded.read("gv-old/player", "profile").found,
		"a build should not carry the previous version's cached answers forward")
	t.check(seeded.read("gv-new/player", "profile").found)

	client.free()
	pruning.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

func _cache(state: Dictionary) -> FlockCache:
	_delete_tree(ROOT)
	DirAccess.make_dir_recursive_absolute(ROOT)
	return FlockCache.new(
		FlockSnapshotStore.new(ROOT),
		func() -> bool: return state["offline"])


## A fetch that succeeds, counting how many times it was actually invoked.
func _fetch_ok(counter: Dictionary, value: Variant) -> Callable:
	return func() -> FlockRequest:
		counter["n"] += 1
		return FlockRequest._succeeded(value)


## A fetch whose handle is still pending when read_through inspects it — the
## shape a real provider call has.
##
## The timer's lambda captures the handle, which is what keeps it alive on the
## test's side; the SDK is responsible for keeping it alive on its own.
func _async_fetch(t, value: Variant) -> Callable:
	return func() -> FlockRequest:
		var request := FlockRequest.new()
		t.create_timer(0.02).timeout.connect(
			func() -> void: request._complete(FlockResult.success(value)), CONNECT_ONE_SHOT)
		return request


func _fetch_fail(code: String, status: int) -> Callable:
	return func() -> FlockRequest:
		return FlockRequest._failed(code, "fetch failed", status)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)
