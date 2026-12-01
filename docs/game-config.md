# The game, its versions, and remote config

Reading the game's own metadata, and the configuration authored in the dashboard.

← [Back to the README](../README.md)

## The game and its versions


No sign-in needed; the API key identifies the game.

```gdscript
var game: FlockResult = await Flock.game.get_game().completed
var version: FlockResult = await Flock.game.get_game_version().completed   # the configured game_version_id
var by_name: FlockResult = await Flock.game.get_game_version_by_name("1.4.0").completed

if version.value.is_production():
    disable_debug_menu()
```

`is_production()` is exactly "prod" — `preprod` is neither production nor development, so testing for
"not dev" would point a debug build at live data.

## Remote config


Dashboard-authored configuration, with per-version patches on top:

```gdscript
var configs: FlockResult = await Flock.game_config.get_configs().completed
var one: FlockResult = await Flock.game_config.get_config_by_name("Gameplay").completed

# patch-else-config, resolved for you — this is the call to reach for
var data: FlockResult = await Flock.game_config.resolve_config_data(config_id).completed
print(data.value.get_int("MaxLives", 3))
```

**With a player signed in**, a `gameplay` or `feature` config answers with that player's values: the
newest patch, then the overrides of the segments they are in (set in the dashboard), then their own
override. Read it again after sign-in to get them. The answer is kept for the sign-in and saved for
that player, so offline, or for 30 seconds after the server gave no answer, their saved copy answers.
Nobody signed in, or a config of another tag: the game's values, as above. If the server has no game
version for the player, the SDK warns once a sign-in and answers the game's values.

Config values are read through typed getters, each taking the fallback you want when a field is
missing or the wrong type. **The fallback is yours, always** — a schema saying a field is nullable
means it may be absent, not that the SDK may invent a value for it.

Getters: `get_string`, `get_int`, `get_float`, `get_bool`, `get_dictionary`,
`get_array` and `get_value`. `get_int()` exists for a real reason — every JSON number
arrives as a float, so an `integer` field would otherwise never be one.

### Patches

A patch overrides one config's values without a new build. `resolve_config_data()` already applies it,
so read patches directly only to show which one is in force, or to see why a value differs from the
config's own:

```gdscript
var all: FlockResult = await Flock.game_config.get_patches().completed            # Array of FlockGamePatch
var one: FlockResult = await Flock.game_config.get_patch(patch_id).completed      # FlockGamePatch
var on_config: FlockResult = await Flock.game_config.get_patches_for_config(config_id).completed
var for_version: FlockResult = await Flock.game_config.get_configs_for_version().completed   # this game version's configs
```

`get_patches_for_config()` answers an empty array when the config's own values are in force. A patch
carries `id`, `name`, `game_config_id` (the config it overrides) and `data`, read with the same getters.
`get_configs_for_version(tag)` answers an Array of `FlockGameConfig` for `game_version_id`, narrowed to
one tag when you pass it.

Per-player feature flags:

```gdscript
var features: FlockResult = await Flock.game_config.get_player_features(Flock.auth.player_id()).completed
```
