class_name FlockPlayerData
extends RefCounted

## One player's saved row against one template.
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_my_data_by_template(template_id).completed
## if result.ok:
##     var level := result.value.data.get_int("Level", 1)
## [/codeblock]
##
## The values live in [member data], read the same way a game config's are. What
## a row is allowed to contain is described by the [FlockPlayerTemplate] it
## points at.

var id: String = ""

## The template this row was created against. Empty when the server reports none.
var player_template_id: String = ""

var game_id: String = ""

## Whose row this is. Worth checking when a read could span players — the
## all-data listing does, and it is the difference between a player's own save
## and somebody else's.
var player_id: String = ""

## The saved values, already flattened. Never null; empty when the row holds
## nothing yet.
var data: FlockStructuredData = null

var created_at: String = ""
var updated_at: String = ""


static func from_dict(dict: Dictionary) -> FlockPlayerData:
	var row := FlockPlayerData.new()
	row.id = str(dict.get("id", ""))
	row.game_id = str(dict.get("game_id", ""))
	row.player_id = str(dict.get("player_id", ""))
	row.created_at = str(dict.get("created_at", ""))
	row.updated_at = str(dict.get("updated_at", ""))

	# Declared nullable, and `str()` on a null Variant yields "<null>".
	var template: Variant = dict.get("player_template_id")
	row.player_template_id = str(template) if template != null else ""

	row.data = FlockStructuredData.from_wire(dict.get("data"))
	return row


func _to_string() -> String:
	return "FlockPlayerData(%s player=%s template=%s)" % [id, player_id, player_template_id]
