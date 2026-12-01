class_name FlockPlayerTemplate
extends RefCounted

## The shape one kind of player record takes — authored in the dashboard.
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_template_by_name("progress").completed
## if result.ok:
##     print(result.value.data.field_names())
## [/codeblock]
##
## A template describes what a player's saved row looks like and what it starts
## out holding; [FlockPlayerData] is one player's actual row against it.
##
## Read-only from a game. Templates are authored in the dashboard, and the only
## client route that changes anything is the update command that writes a
## [i]row[/i], never the template behind it.

var id: String = ""

## Unique within a game version rather than within the game — which is why
## looking one up by name needs [member FlockConfig.game_version_id] set.
var name: String = ""

## The version this template belongs to. Empty when the dashboard left it unset.
var game_version_id: String = ""

## What kind of template this is, as the dashboard spells it. A plain String
## rather than an enum: the vocabulary is the dashboard's and can widen, and
## [method FlockPlayerProvider.get_template_by_tag] matches on it.
var tag: String = ""

## The template's own default values, already flattened. Never null.
##
## These are the defaults, not a player's data — a player's row is a
## [FlockPlayerData], reached through
## [method FlockPlayerProvider.get_my_data_by_template].
var data: FlockStructuredData = null

## The field declarations behind [member data], exactly as the server sent them.
##
## [b]Deliberately unparsed.[/b] Nothing reads it at runtime: the editor's
## content code generator ([b]Project > Tools > Flock > Generate content code[/b])
## turns it into a typed class per template. It is kept verbatim because any
## normalizing pass would rename author-chosen fields and destroy the only
## description of them there is.
##
## An [Array] of field declarations on current templates, a [Dictionary] on
## older ones, and null when the template declares no schema at all.
var schema: Variant = null


## True when this template carries field declarations.
##
## Named rather than left as a null check at the call site: a template without a
## schema is a documented, ordinary case, and the content code generator skips
## one, saying so, rather than failing on it.
func has_schema() -> bool:
	return schema != null


static func from_dict(dict: Dictionary) -> FlockPlayerTemplate:
	var template := FlockPlayerTemplate.new()
	template.id = str(dict.get("id", ""))
	template.name = str(dict.get("name", ""))
	template.tag = str(dict.get("tag", ""))

	# Declared nullable. `str()` on a null Variant produces the literal
	# "<null>", so the null has to be caught before converting.
	var version: Variant = dict.get("game_version_id")
	template.game_version_id = str(version) if version != null else ""

	template.data = FlockStructuredData.from_wire(dict.get("data"))
	template.schema = dict.get("schema")
	return template


func _to_string() -> String:
	return "FlockPlayerTemplate(%s '%s' %s)" % [id, name, tag]
