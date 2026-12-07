class_name FlockPartyMember
extends RefCounted

## One player in a [FlockParty].

var player_id: String = ""


static func from_dict(data: Dictionary) -> FlockPartyMember:
	var member := FlockPartyMember.new()
	member.player_id = str(data.get("player_id", ""))
	return member
