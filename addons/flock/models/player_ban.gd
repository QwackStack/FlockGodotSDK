class_name FlockPlayerBan
extends RefCounted

## Whether a player is banned, and from what.
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_my_ban().completed
## if result.ok and result.value.is_banned():
##     for feature in result.value.features():
##         print(feature, ": ", result.value.ban_for(feature).reason)
## [/codeblock]
##
## [b]Not being banned is a success, not an error.[/b] The server answers a
## clean 200 carrying a null result for a player with no ban, and that null
## becomes an empty record here. [method is_banned] is the only test — checking
## the result for null, or treating the absent record as a failure, would report
## every well-behaved player as a problem.
##
## [b]Never cached, in memory or on disk.[/b] A ban is security state the server
## can change at any moment, and a stale "not banned" is the one answer this
## surface must never give. Every call goes to the server.

var id: String = ""
var player_id: String = ""
var game_id: String = ""

## Feature name -> [FlockFeatureBan]. Empty when the player is not banned.
##
## [b]The keys are kept verbatim.[/b] They are feature names chosen server-side
## with no published vocabulary, so they are read as an open set — the same rule
## the typed-field handle applies to an author's dictionary keys.
var data: Dictionary = {}

var created_at: String = ""
var updated_at: String = ""


## True when this record describes an actual ban.
##
## An empty [member id] means the server answered "no ban" rather than handing
## back a record, which is the ordinary case for almost every player.
func is_banned() -> bool:
	return not id.is_empty()


## The feature names this player is banned from. Empty when not banned.
func features() -> PackedStringArray:
	return PackedStringArray(data.keys())


## The ban on one feature, or null when the player is not banned from it.
func ban_for(feature: String) -> FlockFeatureBan:
	return data.get(feature) if data.has(feature) else null


## True when this player is banned from [param feature] specifically.
##
## A player can be banned from one feature and not others, so
## [method is_banned] alone is not enough to gate a particular action.
func is_banned_from(feature: String) -> bool:
	return data.has(feature)


## The record the server sends for a player with no ban.
##
## Built where the response carried a null result — a documented success, which
## is why this is a named constructor rather than a null return.
static func none() -> FlockPlayerBan:
	return FlockPlayerBan.new()


static func from_dict(dict: Dictionary) -> FlockPlayerBan:
	var ban := FlockPlayerBan.new()
	ban.id = str(dict.get("id", ""))
	ban.player_id = str(dict.get("player_id", ""))
	ban.game_id = str(dict.get("game_id", ""))
	ban.created_at = str(dict.get("created_at", ""))
	ban.updated_at = str(dict.get("updated_at", ""))

	var features: Variant = dict.get("data")
	if typeof(features) == TYPE_DICTIONARY:
		for feature in (features as Dictionary):
			var entry: Variant = (features as Dictionary)[feature]
			if typeof(entry) == TYPE_DICTIONARY:
				ban.data[feature] = FlockFeatureBan.from_dict(entry)
	return ban


func _to_string() -> String:
	if not is_banned():
		return "FlockPlayerBan(not banned)"
	return "FlockPlayerBan(%s, %d feature%s)" % [
		player_id, data.size(), "" if data.size() == 1 else "s"]
