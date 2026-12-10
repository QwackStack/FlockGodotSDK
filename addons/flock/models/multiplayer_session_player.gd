class_name FlockMultiplayerSessionPlayer
extends RefCounted

## One player seated in a [FlockMultiplayerSession].

var player_id: String = ""
## The IPv4 address of the relay address this player published on its seat, or
## empty; only the host reads other players' seats.
var _relay_address: String = ""


static func from_dict(data: Dictionary) -> FlockMultiplayerSessionPlayer:
	var player := FlockMultiplayerSessionPlayer.new()
	player.player_id = str(data.get("player_id", ""))
	var published: Variant = data.get("connection_info")
	if published is Dictionary:
		player._relay_address = FlockRelayPlay.host_relay_address(published).get("address", "")
	return player
