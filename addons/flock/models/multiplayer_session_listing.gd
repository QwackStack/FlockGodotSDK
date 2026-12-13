class_name FlockMultiplayerSessionListing
extends RefCounted

## One public session [method FlockMultiplayerProvider.browse_sessions] listed:
## enough to choose one, then join it with
## [method FlockMultiplayerProvider.join_session_by_id]. It holds no join code and
## no players. It is the session as it was when listed: by the time the player
## joins it may be full, closed or private, and the join is refused saying which.

## The session's id, for [method FlockMultiplayerProvider.join_session_by_id].
var id: String = ""
## The player who hosts it.
var host_player_id: String = ""
## How many players it seats, 2 to 16.
var max_players: int = 0
## How many players are seated in it.
var players_seated: int = 0
## How many seats are free.
var free_seats: int = 0
## Its first label (the game's mode, say), or empty.
var mode: String = ""
## Its second label (the map, say), or empty.
var map: String = ""
## The game's own data on it, as the host set it.
var data: Dictionary = {}
## The game version it was hosted on, or empty when the host's game set none.
var game_version_id: String = ""
## Whether only players on [member game_version_id] may join it. The list leaves
## out such a session when this player runs another version.
var same_version_only: bool = true


static func from_dict(listed: Dictionary) -> FlockMultiplayerSessionListing:
	var listing := FlockMultiplayerSessionListing.new()
	listing.id = str(listed.get("id", ""))
	listing.host_player_id = str(listed.get("host_player_id", ""))
	listing.max_players = int(listed.get("max_players", 0))
	listing.players_seated = int(listed.get("seated_count", 0))
	listing.free_seats = int(listed.get("free_seats", 0))
	listing.mode = str(listed["mode"]) if listed.get("mode") is String else ""
	listing.map = str(listed["map"]) if listed.get("map") is String else ""
	listing.data = (listed["data"] as Dictionary).duplicate(true) if listed.get("data") is Dictionary else {}
	listing.game_version_id = str(listed["game_version_id"]) if listed.get("game_version_id") is String else ""
	listing.same_version_only = bool(listed.get("same_version_only", true))
	return listing
