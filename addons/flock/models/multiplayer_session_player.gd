class_name FlockMultiplayerSessionPlayer
extends RefCounted

## One player seated in a [FlockMultiplayerSession].

var player_id: String = ""


static func from_dict(data: Dictionary) -> FlockMultiplayerSessionPlayer:
	var player := FlockMultiplayerSessionPlayer.new()
	player.player_id = str(data.get("player_id", ""))
	return player
