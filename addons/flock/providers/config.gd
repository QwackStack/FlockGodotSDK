class_name FlockConfigProvider
extends FlockProviderBase

## Remote config — reached as [code]Flock.game_config[/code].
##
## [codeblock]
## var result := await Flock.game_config.resolve_config_data(config_id).completed
## if result.ok:
##     var damage := result.value.get_int("Enemy.damage", 10)
## [/codeblock]
##
## Configs are named bundles of typed values authored in the dashboard; a patch
## overrides one of them without a new build. Both are read-only here — no
## client route creates or changes either.
##
## [b][method resolve_config_data] is the one most games want.[/b] It answers
## with a config's values as they stand right now, patch applied where one
## exists, in a single call. The reads below are for listing what exists, and for
## showing which patch is in force.
##
## [b]None of it needs a signed-in player.[/b] These routes are identified by the
## API key, so they work on a loading screen before sign-in — which is why none
## carries a session guard.
##
## [b]Two of them do need [member FlockConfig.game_version_id][/b], and the
## server does not say so kindly: a by-name lookup without it answers
## [code]game_config.config_not_found[/code], which reads as "that name is
## wrong". Both are guarded here so the SDK names the real cause instead of
## spending a request on a misleading answer.
##
## [b]Answers are cached twice, and the layers promise different things.[/b] An
## in-memory copy makes a repeat read free within a launch. The snapshot
## underneath is [i]not[/i] a freshness cache: [method FlockCache.read_through]
## serves it only while the transport believes it is offline, so a running game
## still picks up a dashboard edit.

## First segment of every scope this provider writes. The game version leads, as
## the snapshot store requires, so a build shipping a new version can drop the
## previous one's answers. Falls back to `"_"` when no version is configured —
## what the store produces for an empty segment, and what
## [method FlockSnapshotStore.prune_other_versions] keeps in that case.
const _SCOPE_LEAF := "config"

const _KEY_CONFIGS := "game_config_tag_"
const _KEY_CONFIGS_VERSION := "game_config_version_tag_"
const _KEY_CONFIG := "game_config_"
const _KEY_CONFIG_BY_NAME := "game_config_name_"
const _KEY_PATCHES := "game_patch_all"
const _KEY_PATCH := "game_patch_"
const _KEY_PATCHES_BY_CONFIG := "game_patch_config_"

## Stands in for "no tag filter" inside a cache key, so an unfiltered list and a
## list tagged with the empty string cannot collide.
const _TAG_ANY := "_any"

var _configs_by_tag: Dictionary = {}
var _configs_by_version_tag: Dictionary = {}
var _configs_by_id: Dictionary = {}
var _configs_by_name: Dictionary = {}
var _patches_by_config: Dictionary = {}
var _patches_by_id: Dictionary = {}
var _all_patches: Array = []
var _all_patches_fetched: bool = false

## Per-player resolved features, memoized for the launch and deliberately never
## written to disk. See [method get_player_features].
var _features_by_player: Dictionary = {}

## Read key -> the handle already fetching it, so concurrent callers share one
## exchange instead of racing each other to the same answer.
##
## The in-memory maps above cannot do this on their own: they are written when a
## read [i]completes[/i], so two callers starting on the same frame both miss and
## both send. A loading screen resolving several configs at once is exactly that
## shape. Same single-flight reasoning as [member FlockSession._refresh_in_flight].
var _in_flight: Dictionary = {}


# ── Configs ──────────────────────────────────────────────────────────────────

## Every config this game's key can see, optionally narrowed to one tag.
##
## [param tag] takes one of [FlockGameConfig]'s [code]TAG_*[/code] constants. An
## unknown tag is refused by the server with
## [code]game_config.invalid_tag[/code] rather than answering an empty list.
func get_configs(tag: String = "") -> FlockRequest:
	var key := _KEY_CONFIGS + (tag if not tag.is_empty() else _TAG_ANY)
	if _configs_by_tag.has(key):
		return FlockRequest.succeeded(_configs_by_tag[key])

	return _read(key, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_configs", null, {}, _tag_query(tag), false),
		func(rows: Array) -> Variant:
			var configs := _to_configs(rows)
			_configs_by_tag[key] = configs
			return configs)


## The configs belonging to [member FlockConfig.game_version_id].
##
## [b]Needs that version to be set.[/b] Without it the server answers 200 with an
## empty list — a silent, entirely plausible "this game has no configs" that is
## really a missing setting, so the SDK refuses the call instead.
func get_configs_for_version(tag: String = "") -> FlockRequest:
	var missing := _require_game_version("list this version's configs")
	if missing != null:
		return missing

	var key := _KEY_CONFIGS_VERSION + (tag if not tag.is_empty() else _TAG_ANY)
	if _configs_by_version_tag.has(key):
		return FlockRequest.succeeded(_configs_by_version_tag[key])

	return _read(key, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_configs_by_version", null, {}, _tag_query(tag), false),
		func(rows: Array) -> Variant:
			var configs := _to_configs(rows)
			_configs_by_version_tag[key] = configs
			return configs)


## One config by its dashboard id.
func get_config(config_id: String) -> FlockRequest:
	if config_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A config id is required.")
	if _configs_by_id.has(config_id):
		return FlockRequest.succeeded(_configs_by_id[config_id])

	return _read(_KEY_CONFIG + config_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_game_config", null, {"game_config_id": config_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var config := FlockGameConfig.from_dict(dict)
			_configs_by_id[config_id] = config
			return config)


## One config by the name the dashboard shows.
##
## [b]Needs [member FlockConfig.game_version_id].[/b] Names are unique per
## version rather than per game, so the server resolves this against the version
## header — and without one it answers
## [code]game_config.config_not_found[/code], which is indistinguishable from a
## genuinely wrong name. The guard below is what keeps those two apart.
func get_config_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A config name is required.")
	var missing := _require_game_version("look a config up by name")
	if missing != null:
		return missing
	if _configs_by_name.has(name):
		return FlockRequest.succeeded(_configs_by_name[name])

	return _read(_KEY_CONFIG_BY_NAME + name, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_game_config_by_name", null, {"name": name}, {}, false),
		func(dict: Dictionary) -> Variant:
			var config := FlockGameConfig.from_dict(dict)
			_configs_by_name[name] = config
			return config)


## The feature config resolved for one player.
##
## [b]Memoized for the launch and never written to disk.[/b] These gate what a
## player is allowed to see, and serving a stale answer from a snapshot would
## grant or withhold access on the strength of an old decision. A refetch is the
## cheaper mistake.
func get_player_features(player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A player id is required.")
	if _features_by_player.has(player_id):
		return FlockRequest.succeeded(_features_by_player[player_id])

	return _uncached("game_config_features_" + player_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_feature_config_by_player", null, {"player_id": player_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var config := FlockGameConfig.from_dict(dict)
			_features_by_player[player_id] = config
			return config)


# ── Patches ──────────────────────────────────────────────────────────────────

## Every patch this game's key can see.
func get_patches() -> FlockRequest:
	if _all_patches_fetched:
		return FlockRequest.succeeded(_all_patches)

	return _read(_KEY_PATCHES, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_patches", null, {}, {}, false),
		func(rows: Array) -> Variant:
			_all_patches = _to_patches(rows)
			_all_patches_fetched = true
			return _all_patches)


## One patch by id.
func get_patch(patch_id: String) -> FlockRequest:
	if patch_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A patch id is required.")
	if _patches_by_id.has(patch_id):
		return FlockRequest.succeeded(_patches_by_id[patch_id])

	return _read(_KEY_PATCH + patch_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_game_patch", null, {"patch_id": patch_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var patch := FlockGamePatch.from_dict(dict)
			_patches_by_id[patch_id] = patch
			return patch)


## The patches overriding one config. An empty array means the config's own
## values are in force.
##
## [b]The SDK calls [code]game_patch/config/{id}[/code], never
## [code]game_config/{id}/patches[/code].[/b] The two are the same route behind
## two names — measured, byte-identical bodies — so only one is wired.
func get_patches_for_config(config_id: String) -> FlockRequest:
	if config_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A config id is required.")
	if _patches_by_config.has(config_id):
		return FlockRequest.succeeded(_patches_by_config[config_id])

	return _read(_KEY_PATCHES_BY_CONFIG + config_id, TYPE_ARRAY,
		func() -> FlockRequest:
			return _send("get_game_patches_by_config", null, {"game_config_id": config_id}, {}, false),
		func(rows: Array) -> Variant:
			var patches := _to_patches(rows)
			_patches_by_config[config_id] = patches
			return patches)


# ── Resolution ───────────────────────────────────────────────────────────────

## A config's values as they stand right now — patched where a patch applies.
##
## Completes with [FlockStructuredData], not with the config, because the answer to
## "what is this value" should not depend on the caller knowing whether a patch
## exists.
##
## [codeblock]
## var result := await Flock.game_config.resolve_config_data(id).completed
## if result.ok:
##     var damage := result.value.get_int("Enemy.damage", 10)
## [/codeblock]
##
## [b]A failed patch read is reported, not swallowed.[/b] Falling back to the
## base config there would quietly hand a game unpatched values — the exact
## outcome patches exist to prevent — and it would look like success.
##
## [b]The first patch wins when several apply.[/b] The API publishes no ordering
## contract and no config in any test data carries more than one, so this follows
## the order the server sends. Revisit if a second patch ever appears.
func resolve_config_data(config_id: String) -> FlockRequest:
	if config_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A config id is required.")

	var out := FlockRequest.new()

	var on_config := func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		out.complete(FlockResult.success((result.value as FlockGameConfig).data))

	var on_patches := func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		var patches: Array = result.value
		if not patches.is_empty():
			out.complete(FlockResult.success((patches[0] as FlockGamePatch).data))
			return
		_when_done(get_config(config_id), on_config)

	_when_done(get_patches_for_config(config_id), on_patches)
	return out


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets everything this provider has cached, in memory and on disk.
##
## Safe in a way a global wipe would not be: every one of these is a copy of
## something the server can re-answer, so dropping it costs a request. Call it
## after editing a config in the dashboard, to pick the change up without a
## restart.
func clear_cache() -> void:
	_configs_by_tag.clear()
	_configs_by_version_tag.clear()
	_configs_by_id.clear()
	_configs_by_name.clear()
	_patches_by_config.clear()
	_patches_by_id.clear()
	_features_by_player.clear()
	_all_patches = []
	_all_patches_fetched = false
	# A read started before the clear is no longer the answer anyone asked for,
	# so the next caller starts a fresh one rather than joining it.
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())


# ── Internals ────────────────────────────────────────────────────────────────

func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## Refuses a call that needs a configured game version, naming the field.
##
## Returns null when the version is set, so a caller reads it as a guard rather
## than as a result to unpack.
func _require_game_version(action: String) -> FlockRequest:
	var version := _http.game_version_id if _http != null else ""
	if not version.is_empty():
		return null
	return FlockRequest.failed(
		FlockError.INVALID_ARGUMENT,
		("Set `FlockConfig.game_version_id` before trying to %s. " % [action])
			+ "The server resolves this route against that version, and without it "
			+ "answers as though nothing matched.")


func _tag_query(tag: String) -> Dictionary:
	return {} if tag.is_empty() else {"tag": tag}


func _to_configs(rows: Array) -> Array:
	var configs: Array = []
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			configs.append(FlockGameConfig.from_dict(row))
	return configs


func _to_patches(rows: Array) -> Array:
	var patches: Array = []
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			patches.append(FlockGamePatch.from_dict(row))
	return patches


## One cached read: cache policy, payload check, then [param build] turns the
## payload into models and records it in memory.
##
## [param expected] is the Variant type the decoded payload must have —
## [constant TYPE_DICTIONARY] for a single row, [constant TYPE_ARRAY] for a list.
## These routes are enveloped, so the decoder has already unwrapped `result`;
## anything of another type means the SDK misread the response rather than the
## server answering oddly.
##
## [param build] runs for a cached answer as well as a fresh one, so the
## in-memory copy is populated whichever layer served the call.
func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()
	return _share(key, _finish(reading, expected, build))


## The same, with no snapshot layer — for answers that must not outlive a launch.
##
## Still coalesced: not writing an answer to disk is no reason to fetch it twice.
func _uncached(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	return _share(key, _finish(fetch.call(), expected, build))


## Registers [param request] as the one in flight for [param key], releasing it
## when it settles.
##
## A handle that is already done is never registered — there is nothing left for
## a second caller to join, and storing it would hand out a stale answer for as
## long as it sat there.
func _share(key: String, request: FlockRequest) -> FlockRequest:
	if request.is_done():
		return request
	_in_flight[key] = request
	request.completed.connect(
		func(_result: FlockResult) -> void: _in_flight.erase(key), CONNECT_ONE_SHOT)
	return request


func _finish(reading: FlockRequest, expected: int, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != expected:
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected %s."
					% ["list" if expected == TYPE_ARRAY else "object"]))
			return
		out.complete(FlockResult.success(build.call(result.value))))
	return out


## Runs [param callback] with [param request]'s result, whether it has already
## finished or not.
##
## The synchronous branch matters: a guard failure or an in-memory hit completes
## before anything can connect, and connecting to a signal that has already fired
## would wait forever.
func _when_done(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)
