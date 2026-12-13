class_name FlockMultiplayerSessionPlayer
extends RefCounted

## One player seated in a [FlockMultiplayerSession].

## The player's Flock player id, as [method FlockMultiplayerSession.peer_id_of_player] and
## [method FlockMultiplayerSession.kick] take it.
var player_id: String = ""
## The team a matchmaking queue with teams put the player on, from 1 (team 1 holds
## the player who waited longest); 0 when the session has no teams, or the player
## took the seat by its join code, its id or a quick join.
var team: int = 0
## The IPv4 address of the relay address this player published on its seat, or
## empty; only the host reads other players' seats.
var _relay_address: String = ""


static func from_dict(data: Dictionary) -> FlockMultiplayerSessionPlayer:
	var player := FlockMultiplayerSessionPlayer.new()
	player.player_id = str(data.get("player_id", ""))
	var team: Variant = data.get("team")
	player.team = int(team) if team is int or team is float else 0
	var published: Variant = data.get("connection_info")
	if published is Dictionary:
		player._relay_address = FlockRelayPlay.host_relay_address(published).get("address", "")
	return player
