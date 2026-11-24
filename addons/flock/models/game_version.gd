class_name FlockGameVersion
extends RefCounted

## One version of the game — the unit most Flock content is scoped to.
##
## Config, shop contents, leaderboards and player features are all resolved
## against a version, which is why [member FlockConfig.game_version_id] travels
## as `X-Game-Version-ID` on every request that has one.
##
## [codeblock]
## var result: FlockResult = await Flock.game.get_game_version().completed
## if result.ok and result.value.is_production():
##     disable_debug_menu()
## [/codeblock]

## How the version is meant to be used, as the API's `ReleaseTypes` spells it.
##
## [b]String constants rather than an enum[/b], for the reason every other open
## set in this SDK uses them: the server can add a release type, and an enum
## would either throw or silently collapse an unknown value onto a wrong one.
## Compare against these, and treat anything else as "a type this build predates"
## rather than as invalid.
const RELEASE_AB_TEST := "ab_test"
const RELEASE_PREVIEW := "preview"
const RELEASE_CORE := "core"

## Which environment the version belongs to, as the API's `GameEnvironmentEnum`
## spells it. Open set, same reasoning as the release types.
const ENV_DEV := "dev"
const ENV_PREPROD := "preprod"
const ENV_PROD := "prod"

## Stable id. This is what [member FlockConfig.game_version_id] holds and what
## travels as the `X-Game-Version-ID` header.
var id: String = ""

## The version's name in the dashboard, and what
## [method FlockGameProvider.get_game_version_by_name] looks up.
var name: String = ""

## One of the `RELEASE_*` constants, or a value added since this build shipped.
var release_type: String = ""

## One of the `ENV_*` constants, or a value added since this build shipped.
var env: String = ""

var created_at: String = ""
var updated_at: String = ""


## True when this version belongs to the production environment.
##
## [b]Deliberately not "not dev".[/b] `preprod` is neither, and an inverted check
## would treat it as production — which is exactly the mistake that ships a debug
## menu to players or points telemetry at the wrong environment.
func is_production() -> bool:
	return env == ENV_PROD


static func from_dict(data: Dictionary) -> FlockGameVersion:
	var version := FlockGameVersion.new()
	version.id = str(data.get("id", ""))
	version.name = str(data.get("name", ""))
	version.release_type = str(data.get("release_type", ""))
	version.env = str(data.get("env", ""))
	version.created_at = str(data.get("created_at", ""))
	version.updated_at = str(data.get("updated_at", ""))
	return version


func _to_string() -> String:
	return "FlockGameVersion(%s '%s' %s/%s)" % [id, name, env, release_type]
