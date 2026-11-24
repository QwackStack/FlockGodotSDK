class_name FlockGame
extends RefCounted

## The game this build belongs to, as the dashboard describes it.
##
## Identified by the API key rather than by anything the game passes — there is
## no game id on the wire, so this is "the game whose key initialized the SDK".
##
## [codeblock]
## var result: FlockResult = await Flock.game.get_game().completed
## if result.ok:
##     print(result.value.name, " (", result.value.stage, ")")
## [/codeblock]

## Stable id. This is the value the dashboard shows, and what
## [member FlockConfig.game_id] records for bookkeeping — it is edit-time
## metadata, never sent on a request.
var id: String = ""

var name: String = ""

## Free-text description from the dashboard. Often empty; not a display name.
var read_me: String = ""

## Where the game is in its lifecycle, as the dashboard spells it. A plain
## String rather than an enum: the vocabulary is the dashboard's and can widen.
var stage: String = ""

## The studio that owns the game.
var studio_id: String = ""

var created_at: String = ""
var updated_at: String = ""

## When the game was soft-deleted, or empty when it has not been.
##
## Use [method is_deleted] rather than comparing to "" at a call site — absence
## is the normal case here, so a bare emptiness check reads as defending against
## a malformed response rather than as handling the expected one.
var deleted_at: String = ""


## True when the dashboard has soft-deleted this game.
##
## The API still answers for a deleted game, so a build in the wild keeps
## working; this is how it can tell.
func is_deleted() -> bool:
	return not deleted_at.is_empty()


static func from_dict(data: Dictionary) -> FlockGame:
	var game := FlockGame.new()
	game.id = str(data.get("id", ""))
	game.name = str(data.get("name", ""))
	game.read_me = str(data.get("read_me", ""))
	game.stage = str(data.get("stage", ""))
	game.studio_id = str(data.get("studio_id", ""))
	game.created_at = str(data.get("created_at", ""))
	game.updated_at = str(data.get("updated_at", ""))
	# Declared nullable, and JSON null decodes to a null Variant — str() on which
	# would produce the literal "<null>".
	var deleted: Variant = data.get("deleted_at")
	game.deleted_at = str(deleted) if deleted != null else ""
	return game


func _to_string() -> String:
	return "FlockGame(%s '%s'%s)" % [id, name, " deleted" if is_deleted() else ""]
