class_name FlockGameConfig
extends RefCounted

## One config authored in the dashboard — a named bundle of typed values.
##
## [codeblock]
## var result: FlockResult = await Flock.game_config.get_config_by_name("gameplay").completed
## if result.ok:
##     var lives := result.value.data.get_int("starting_lives", 3)
## [/codeblock]
##
## Read-only. There is no client route that creates or changes a config, so a
## game reads what the dashboard published and nothing more.

## The tags the dashboard uses today. String constants rather than an enum,
## because the response declares this member as a plain string and the server
## can widen the set — an unfamiliar tag must reach a call site as itself.
const TAG_GAMEPLAY := "gameplay"
const TAG_CURRENCY := "currency"
const TAG_ASSET := "asset"
const TAG_FEATURE := "feature"
const TAG_ACHIEVEMENT := "achievement"

var id: String = ""

## Unique within a game version, not within the game — which is why looking one
## up by name needs [member FlockConfig.game_version_id] to be set.
var name: String = ""

var game_id: String = ""

## The version this config belongs to. Empty when the dashboard left it unset.
var game_version_id: String = ""

## What kind of config this is — one of the [code]TAG_*[/code] constants, or
## something newer the server has since added.
var tag: String = ""

## The values, already flattened. Never null; empty when none were authored.
var data: FlockStructuredData = null

## The field declarations behind [member data], exactly as the server sent them.
##
## [b]Deliberately unparsed.[/b] Nothing reads it at runtime: the editor's
## content code generator ([b]Project > Tools > Flock > Generate content code[/b])
## turns it into a typed class per config. It is kept verbatim because any
## normalizing pass over it would rename author-chosen fields and destroy the only
## description of them there is.
##
## An [Array] of field declarations on current configs, a [Dictionary] on older
## ones, and null when the config declares no schema at all.
var schema: Variant = null

var created_at: String = ""
var updated_at: String = ""


## True when this config carries field declarations.
##
## Named rather than left as a null check at the call site: a config without a
## schema is a documented, ordinary case, and [code]schema == null[/code] reads
## as defending against a malformed response instead of handling it.
func has_schema() -> bool:
	return schema != null


## True when [member tag] marks this as an asset config.
##
## Worth knowing at a call site, because an asset config's [code]download_url[/code]
## values are signed and short-lived — minutes, not hours. One served from the
## offline snapshot may already have expired, so treat a download failure on a
## cached asset config as "refetch the config", not as "the asset is gone".
func is_asset_config() -> bool:
	return tag == TAG_ASSET


static func from_dict(dict: Dictionary) -> FlockGameConfig:
	var config := FlockGameConfig.new()
	config.id = str(dict.get("id", ""))
	config.name = str(dict.get("name", ""))
	config.game_id = str(dict.get("game_id", ""))
	config.tag = str(dict.get("tag", ""))
	config.created_at = str(dict.get("created_at", ""))
	config.updated_at = str(dict.get("updated_at", ""))

	# Declared nullable. `str()` on a null Variant produces the literal
	# "<null>", so the null has to be caught before converting.
	var version: Variant = dict.get("game_version_id")
	config.game_version_id = str(version) if version != null else ""

	config.data = FlockStructuredData.from_wire(dict.get("data"))
	config.schema = dict.get("schema")
	return config


func _to_string() -> String:
	return "FlockGameConfig(%s '%s' %s)" % [id, name, tag]
