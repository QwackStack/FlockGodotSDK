class_name FlockGamePatch
extends RefCounted

## An override layered on one config — a balance change or an experiment that
## ships without a build.
##
## [codeblock]
## var result: FlockResult = await Flock.game_config.get_patches_for_config(config_id).completed
## if result.ok and not result.value.is_empty():
##     print("patched by ", result.value[0].name)
## [/codeblock]
##
## [b]Usually read through the config rather than directly.[/b]
## [method FlockGameConfigProvider.resolve_config_data] already answers with the
## patched values where a patch applies, which is what a game actually wants;
## these reads are for showing which patch is in force, or debugging why a value
## is not what the base config says.

var id: String = ""

var name: String = ""

## The config this patch overrides.
var game_config_id: String = ""

## The overriding values, already flattened. Never null.
##
## A patch carries no schema of its own — it borrows the shape of the config it
## patches, so [member FlockGameConfig.schema] is the only declaration there is.
var data: FlockStructuredData = null

var created_at: String = ""
var updated_at: String = ""


static func from_dict(dict: Dictionary) -> FlockGamePatch:
	var patch := FlockGamePatch.new()
	patch.id = str(dict.get("id", ""))
	patch.name = str(dict.get("name", ""))
	patch.game_config_id = str(dict.get("game_config_id", ""))
	patch.created_at = str(dict.get("created_at", ""))
	patch.updated_at = str(dict.get("updated_at", ""))
	patch.data = FlockStructuredData.from_wire(dict.get("data"))
	return patch


func _to_string() -> String:
	return "FlockGamePatch(%s '%s' -> %s)" % [id, name, game_config_id]
