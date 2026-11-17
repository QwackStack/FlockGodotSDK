class_name FlockGameProvider
extends FlockProviderBase

## The game and its versions — reached as `Flock.game`.
##
## [codeblock]
## var result: FlockResult = await Flock.game.get_game_version().completed
## if result.ok:
##     print("running ", result.value.name, " on ", result.value.env)
## [/codeblock]
##
## [b]Three reads and nothing else.[/b] Games and versions are authored in the
## dashboard; there is no client route that creates or changes one, so this
## surface is deliberately read-only.
##
## [b]None of it needs a signed-in player.[/b] These routes are identified by the
## API key rather than by a bearer, so they work before sign-in — which is what
## makes them usable on a loading screen, and why they carry no session guard.
##
## [b]Answers are cached twice, and the two layers do different jobs.[/b] An
## in-memory field serves repeat calls within the run without touching disk or
## network. The snapshot store underneath it is [i]not[/i] a freshness cache —
## [method FlockCache.read_through] serves a snapshot only while the transport
## believes it is offline, and otherwise calls and writes through. So a running
## game stays current with a dashboard edit, and a game that cannot reach the
## server still knows which version it is.
##
## The practical shape: the first read of a launch costs a request, every later
## one in that launch is free, and an unreachable server costs neither.

## First segment of every scope this provider writes, and the one documented
## constraint the snapshot store places on scopes: the game version comes first,
## so a build that ships a new version can drop the previous one's answers.
##
## Falls back to `"_"` when no version is configured, which is both what the
## store already produces for an empty segment and what
## [method FlockSnapshotStore.prune_other_versions] keeps in that case — so an
## unversioned project's cache survives its own pruning rather than being wiped
## on every launch.
const _SCOPE_LEAF := "game"

const _KEY_GAME := "game"
const _KEY_VERSION := "version"
const _KEY_VERSION_BY_NAME := "version-by-name:"

var _game: FlockGame = null
var _version: FlockGameVersion = null
var _versions_by_name: Dictionary = {}


## The game this build's API key belongs to.
##
## There is no game id on the wire — the key identifies the game — so this takes
## no argument and answers for whatever [member FlockConfig.api_key] was
## initialized with.
func get_game() -> FlockRequest:
	if _game != null:
		return FlockRequest.succeeded(_game)

	return _read(_KEY_GAME,
		func() -> FlockRequest: return _send("get_game", null, {}, {}, false),
		func(data: Dictionary) -> Variant:
			_game = FlockGame.from_dict(data)
			return _game)


## The version named by [member FlockConfig.game_version_id].
##
## [b]Answers the server's view, not the config's.[/b] The config carries an id;
## this is how a build learns the name, environment and release type behind it —
## which is what a game actually branches on.
func get_game_version() -> FlockRequest:
	if _version != null:
		return FlockRequest.succeeded(_version)

	return _read(_KEY_VERSION,
		func() -> FlockRequest: return _send("get_game_version", null, {}, {}, false),
		func(data: Dictionary) -> Variant:
			_version = FlockGameVersion.from_dict(data)
			return _version)


## Looks a version up by its dashboard name.
##
## For a build that knows which version it wants but not its id — resolving one
## to put in [member FlockConfig.game_version_id], or reading a sibling version's
## settings. Each name is cached separately.
func get_game_version_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A game version name is required.")

	if _versions_by_name.has(name):
		return FlockRequest.succeeded(_versions_by_name[name])

	return _read(_KEY_VERSION_BY_NAME + name,
		func() -> FlockRequest:
			return _send("get_game_version_by_name", null, {"name": name}, {}, false),
		func(data: Dictionary) -> Variant:
			var version := FlockGameVersion.from_dict(data)
			_versions_by_name[name] = version
			return version)


## Forgets everything this provider has cached, in memory and on disk.
##
## [b]Safe here in a way a global cache wipe would not be.[/b] Everything this
## provider stores is a copy of something the server can re-answer, so dropping
## it costs one request. Call it after editing a version in the dashboard, when
## a running build should pick the change up without a restart.
func clear_cache() -> void:
	_game = null
	_version = null
	_versions_by_name.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())


# ── Internals ────────────────────────────────────────────────────────────────

## The snapshot scope, version-first as the store requires.
func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## One read: cache policy, envelope check, then [param build] turns the payload
## into a model and records it in memory.
##
## [param build] runs for a cached answer as well as a fresh one, so the
## in-memory copy is populated whichever layer served the call.
func _read(key: String, fetch: Callable, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != TYPE_DICTIONARY:
			# The routes are enveloped and the decoder has already unwrapped
			# `result`; anything else means the SDK misread the response rather
			# than the server answering oddly.
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected object."))
			return
		out.complete(FlockResult.success(build.call(result.value)))

	if reading.is_done() and reading.result != null:
		on_done.call(reading.result)
		return out
	reading.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out
