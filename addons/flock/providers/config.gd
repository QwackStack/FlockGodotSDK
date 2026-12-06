class_name FlockGameConfigProvider
extends FlockProviderBase

## Remote config — reached as [code]Flock.game_config[/code].
##
## [codeblock]
## var result: FlockResult = await Flock.game_config.resolve_config_data(config_id).completed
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
## carries a session guard. With a player signed in, [method resolve_config_data]
## answers a gameplay or feature config as the server resolves it for that player.
##
## [b]Two of them are resolved against [member FlockConfig.game_version_id][/b],
## and the server does not fail kindly without it: a by-name lookup answers
## [code]game_config.config_not_found[/code], which reads as "that name is
## wrong", and the version-scoped list answers an empty 200. Neither is guarded
## here — the SDK refuses to initialize without a version at all, which makes
## both answers unreachable rather than merely explained.
##
## [b]Answers are cached twice, and the layers promise different things.[/b] An
## in-memory copy makes a repeat read free within a launch. The snapshot underneath is
## [i]not[/i] a freshness cache: [method FlockCache.read_through] serves it only while
## the server cannot be reached, and an answer it served is kept in memory only until
## the server can be reached again, so the first read after that asks the server.
##
## [b]A cached answer is shared, so treat it as read-only.[/b] The models and lists
## a read hands back are the ones the cache holds, and the next read of the same
## thing answers them again.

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
const _KEY_PLAYER_CONFIG := "player_config_"

## The tags of the configs the server resolves for a signed-in player. A config of
## any other tag comes back from the player's route as stored, without its patch,
## so the game's read answers it.
const _TAGS_RESOLVED_FOR_THE_PLAYER := [FlockGameConfig.TAG_GAMEPLAY, FlockGameConfig.TAG_FEATURE]

## The refusals saying the player's read cannot answer a config: no such player, no
## game version to read it for, no config by that name.
const _NOT_FOR_THE_PLAYERS_READ := [
	FlockError.GAME_CONFIG_PLAYER_NOT_FOUND, FlockError.GAME_CONFIG_PLAYER_NO_GAME_VERSION, FlockError.GAME_CONFIG_CONFIG_NOT_FOUND]

const _NO_GAME_VERSION_WARNING := ("[Flock] Config values are the game's, not the signed-in player's: "
	+ "the X-Game-Version-ID header the SDK sends did not reach the server, and none is recorded for this "
	+ "player, so their segments' overrides and their own are left out. Fix: let every proxy or CDN between "
	+ "the game and the server pass the X-Game-Version-ID header; the player then gets their own values from "
	+ "their next signed-in read.")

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

## How long a config's player read is not sent again after it got no answer; until
## then the player's saved copy, else the game's read, answers at once.
var _player_read_pause_seconds: float = 30.0

## The configs as the signed-in player reads them, by config id, held for one
## sign-in only. A null entry means the game's read answers that config.
var _player_configs: Dictionary = {}
## The player's copies on disk, read once a sign-in (a null entry: none).
var _saved_player_configs: Dictionary = {}
## Config id -> the engine tick (msec) until which its player read is not sent.
var _player_reads_paused_until: Dictionary = {}
var _player_configs_sign_in: int = -1
var _warned_of_no_game_version_sign_in: int = -1


# ── Configs ──────────────────────────────────────────────────────────────────

## Every config this game's key can see, optionally narrowed to one tag.
##
## [param tag] takes one of [FlockGameConfig]'s [code]TAG_*[/code] constants. An
## unknown tag is refused by the server with
## [code]game_config.invalid_tag[/code] rather than answering an empty list.
##
## Completes with an [Array] of [FlockGameConfig].
func get_configs(tag: String = "") -> FlockRequest:
	var key := _KEY_CONFIGS + (tag if not tag.is_empty() else _TAG_ANY)
	if _configs_by_tag.has(key):
		return FlockRequest._succeeded(_configs_by_tag[key])

	return _read(key, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_configs", null, {}, _tag_query(tag), false),
		func(rows: Array) -> Variant:
			var configs := _to_configs(rows)
			_configs_by_tag[key] = configs
			return configs)


## The configs belonging to [member FlockConfig.game_version_id].
##
## [b]Answers nothing useful without a configured version.[/b] The server
## replies 200 with an empty list — a silent, entirely plausible "this game has
## no configs" that is really a missing setting. Initialization refuses without
## one, so that answer cannot be reached.
##
## Completes with an [Array] of [FlockGameConfig].
func get_configs_for_version(tag: String = "") -> FlockRequest:
	var key := _KEY_CONFIGS_VERSION + (tag if not tag.is_empty() else _TAG_ANY)
	if _configs_by_version_tag.has(key):
		return FlockRequest._succeeded(_configs_by_version_tag[key])

	return _read(key, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_configs_by_version", null, {}, _tag_query(tag), false),
		func(rows: Array) -> Variant:
			var configs := _to_configs(rows)
			_configs_by_version_tag[key] = configs
			return configs)


## One config by its dashboard id.
func get_config(config_id: String) -> FlockRequest:
	if config_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A config id is required.")
	if _configs_by_id.has(config_id):
		return FlockRequest._succeeded(_configs_by_id[config_id])

	return _read(_KEY_CONFIG + config_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_game_config", null, {"game_config_id": config_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var config := FlockGameConfig.from_dict(dict)
			_configs_by_id[config_id] = config
			return config)


## One config by the name the dashboard shows.
##
## [b]Resolved against [member FlockConfig.game_version_id].[/b] Names are unique per
## version rather than per game, so the server resolves this against the version
## header — and without one it answers
## [code]game_config.config_not_found[/code], which is indistinguishable from a
## genuinely wrong name. The SDK refuses to initialize without a version, so
## that ambiguity is unreachable rather than guarded here.
func get_config_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A config name is required.")
	if _configs_by_name.has(name):
		return FlockRequest._succeeded(_configs_by_name[name])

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
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A player id is required.")
	if _features_by_player.has(player_id):
		return FlockRequest._succeeded(_features_by_player[player_id])

	return _uncached("game_config_features_" + player_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_feature_config_by_player", null, {"player_id": player_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var config := FlockGameConfig.from_dict(dict)
			_features_by_player[player_id] = config
			return config)


# ── Patches ──────────────────────────────────────────────────────────────────

## Every patch this game's key can see.
##
## Completes with an [Array] of [FlockGamePatch].
func get_patches() -> FlockRequest:
	if _all_patches_fetched:
		return FlockRequest._succeeded(_all_patches)

	return _read(_KEY_PATCHES, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_game_patches", null, {}, {}, false),
		func(rows: Array) -> Variant:
			_all_patches = _to_patches(rows)
			_all_patches_fetched = true
			return _all_patches)


## One patch by id.
func get_patch(patch_id: String) -> FlockRequest:
	if patch_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A patch id is required.")
	if _patches_by_id.has(patch_id):
		return FlockRequest._succeeded(_patches_by_id[patch_id])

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
##
## Completes with an [Array] of [FlockGamePatch].
func get_patches_for_config(config_id: String) -> FlockRequest:
	if config_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A config id is required.")
	if _patches_by_config.has(config_id):
		return FlockRequest._succeeded(_patches_by_config[config_id])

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
## [b]With a player signed in[/b], a gameplay or feature config answers as the
## server resolves it for that player: the newest patch, then the overrides of the
## segments they are in, then their own. The answer is held for the sign-in and
## saved for that player, so offline, or for 30 seconds after the server gave no
## answer, their saved copy answers. Where the player's read cannot answer (no
## game version for the player, no config by that name), the game's read below
## answers for the rest of the sign-in.
##
## Completes with [FlockStructuredData], not with the config, because the answer to
## "what is this value" should not depend on the caller knowing whether a patch
## exists.
##
## [codeblock]
## var result: FlockResult = await Flock.game_config.resolve_config_data(id).completed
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
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A config id is required.")

	var out := FlockRequest.new()
	_when_done(_read_for_the_signed_in_player(config_id), func(result: FlockResult) -> void:
		if result.ok and result.value != null:
			out._complete(FlockResult.success((result.value as FlockGameConfig).data))
		else:
			_resolve_for_the_game(config_id, out))
	return out


## The game-wide answer: the config's first patch, else the config itself.
func _resolve_for_the_game(config_id: String, out: FlockRequest) -> void:
	var on_config := func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		out._complete(FlockResult.success((result.value as FlockGameConfig).data))

	var on_patches := func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		var patches: Array = result.value
		if not patches.is_empty():
			out._complete(FlockResult.success((patches[0] as FlockGamePatch).data))
			return
		_when_done(get_config(config_id), on_config)

	_when_done(get_patches_for_config(config_id), on_patches)


# ── The signed-in player's configs ───────────────────────────────────────────

## Completes with the config as the signed-in player reads it, or with null when
## nobody is signed in or the player's read cannot answer, so the game's read
## answers as it does for a player signed out. Never fails.
func _read_for_the_signed_in_player(config_id: String) -> FlockRequest:
	if _session == null or not _session.is_signed_in():
		return FlockRequest._succeeded(null)
	var joined := _joining(_KEY_PLAYER_CONFIG + config_id)
	if joined != null:
		return joined
	var out := FlockRequest.new()
	_read_for_the_player_into(config_id, out)
	return _share(_KEY_PLAYER_CONFIG + config_id, out)


func _read_for_the_player_into(config_id: String, out: FlockRequest) -> void:
	var player := _session.player_id() if _session.is_signed_in() else ""
	if player.is_empty():
		out._complete(FlockResult.success(null))
		return
	var sign_in := _session._sign_in_number()
	var held := _player_configs_of(sign_in)
	if held.has(config_id):
		out._complete(FlockResult.success(held[config_id]))
		return

	var key := _KEY_PLAYER_CONFIG + config_id + "_" + player
	var saved := _saved_player_config(config_id, key)
	# No connection, or no answer a moment ago: the player's saved copy, else the game's read, at once.
	if (_http != null and _http.is_likely_offline()) \
			or Time.get_ticks_msec() < int(_player_reads_paused_until.get(config_id, 0)):
		out._complete(FlockResult.success(saved))
		return

	var clears := _clears
	# shortcut: a retry the transport scheduled goes out with whatever bearer is current, and its answer is then
	# dropped below; bind retries to the sign-in if this read ever writes or its retries cost the player.
	_when_done(_fetch_for_the_player(config_id, saved != null), func(result: FlockResult) -> void:
		# Answered after its sign-in ended: kept nowhere, and read again for whoever is signed in now.
		if _session._sign_in_number() != sign_in:
			_read_for_the_player_into(config_id, out)
			return
		if not result.ok and result.error != null and result.error.is_transient():
			if clears == _clears:
				_player_reads_paused_until[config_id] = Time.get_ticks_msec() + int(_player_read_pause_seconds * 1000.0)
			out._complete(FlockResult.success(saved))
			return
		if not result.ok:
			# A refusal, or a failure that will not change during this sign-in: the game's read answers for the rest of it.
			var code := result.error.code if result.error != null else ""
			if clears == _clears:
				_leave_to_the_games_read(config_id, key, code in _NOT_FOR_THE_PLAYERS_READ)
			if code == FlockError.GAME_CONFIG_PLAYER_NO_GAME_VERSION and _warned_of_no_game_version_sign_in != sign_in:
				_warned_of_no_game_version_sign_in = sign_in
				_warn(_NO_GAME_VERSION_WARNING)
			out._complete(FlockResult.success(null))
			return
		# Another config's values (renamed during the launch, another version's config of that name) are not this one's.
		var answer: FlockGameConfig = FlockGameConfig.from_dict(result.value) if result.value != null else null
		var for_this_config := answer != null and answer.id == config_id
		if clears == _clears:
			if for_this_config:
				_player_configs[config_id] = answer
				_saved_player_configs[config_id] = answer
				if _cache != null:
					_cache.put(_scope(), key, result.value)
			else:
				_leave_to_the_games_read(config_id, key, answer != null)
		out._complete(FlockResult.success(answer if for_this_config else null)))


## Reads by the config's name, which the game's read by id gives (kept, so asked
## once a launch). Completes with the raw config, or null for a config the server
## does not resolve for a player, which the game's read answers with its patch.
## With a saved copy to fall back on, the player's read is sent once, not retried.
func _fetch_for_the_player(config_id: String, has_saved: bool) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(get_config(config_id), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		var config: FlockGameConfig = result.value
		if config.name.is_empty() or not config.tag.to_lower() in _TAGS_RESOLVED_FOR_THE_PLAYER:
			out._complete(FlockResult.success(null))
			return
		_when_done(_send("get_player_game_config_by_name", null, {"name": config.name}, {}, true,
				1 if has_saved else 0),
			func(answer: FlockResult) -> void:
				if answer.ok and typeof(answer.value) != TYPE_DICTIONARY:
					out._complete(FlockResult.fail(FlockError.INVALID_RESPONSE,
						"The server's answer did not carry the expected object."))
				else:
					out._complete(answer)))
	return out


## The game's read answers [param config_id] for the rest of the sign-in; a saved
## copy the server no longer stands behind is deleted.
func _leave_to_the_games_read(config_id: String, key: String, delete_the_saved_copy: bool) -> void:
	_player_configs[config_id] = null
	if not delete_the_saved_copy:
		return
	_saved_player_configs[config_id] = null
	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_scope(), key)


## Separate so a test can count the warnings.
func _warn(text: String) -> void:
	push_warning(text)


## The player's saved copy of a config, read from disk once a sign-in.
func _saved_player_config(config_id: String, key: String) -> FlockGameConfig:
	if _saved_player_configs.has(config_id):
		return _saved_player_configs[config_id]
	var saved: FlockGameConfig = null
	if _cache != null:
		var read := _cache.peek(_scope(), key)
		if read.found and typeof(read.data) == TYPE_DICTIONARY:
			saved = FlockGameConfig.from_dict(read.data)
	_saved_player_configs[config_id] = saved
	return saved


## The player's configs, emptied when the sign-in they were read for is no longer
## the one asked about.
func _player_configs_of(sign_in: int) -> Dictionary:
	if _player_configs_sign_in != sign_in:
		_player_configs.clear()
		_saved_player_configs.clear()
		_player_reads_paused_until.clear()
		_player_configs_sign_in = sign_in
	return _player_configs


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets everything this provider has cached, in memory and on disk.
##
## Safe in a way a global wipe would not be: every one of these is a copy of
## something the server can re-answer, so dropping it costs a request. Call it
## after editing a config in the dashboard, to pick the change up without a
## restart.
func clear_cache() -> void:
	_clear_cached_content(_scope())
	_features_by_player.clear()
	_player_configs.clear()
	_saved_player_configs.clear()
	_player_reads_paused_until.clear()


# ── Internals ────────────────────────────────────────────────────────────────

func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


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


func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _cached_read(_scope(), key, expected, fetch, build)


## What [method _read] remembers. Player features are not among them: they never
## touch the snapshot, so an offline answer cannot reach them.
func _forget_in_memory() -> void:
	_configs_by_tag.clear()
	_configs_by_version_tag.clear()
	_configs_by_id.clear()
	_configs_by_name.clear()
	_patches_by_config.clear()
	_patches_by_id.clear()
	_all_patches = []
	_all_patches_fetched = false


## The same, with no snapshot layer — for answers that must not outlive a launch.
##
## Still coalesced: not writing an answer to disk is no reason to fetch it twice.
func _uncached(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	var joined := _joining(key)
	if joined != null:
		return joined
	return _share(key, _finish_read(fetch.call(), expected, build))

