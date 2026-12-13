class_name FlockPartyMember
extends RefCounted

## One player in a [FlockParty].

## The player's Flock player id, as [method FlockParty.kick] and
## [method FlockParty.make_leader] take it.
var player_id: String = ""


static func from_dict(data: Dictionary) -> FlockPartyMember:
	var member := FlockPartyMember.new()
	member.player_id = str(data.get("player_id", ""))
	return member
