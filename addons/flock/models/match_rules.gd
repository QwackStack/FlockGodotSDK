class_name FlockMatchRules
extends RefCounted

## What a search is matched on, for a queue whose rules match players by region or
## skill (set on the queue in the Flock dashboard), and the game's own data on the
## search ([member attributes]). Passed to
## [method FlockMultiplayerProvider.find_match] and [method FlockParty.find_match].
##
## [b]Only what is set is sent.[/b] A queue that matches by region needs a
## [member region] for every player, and one that matches by skill a [member skill]:
## a search without it is refused with [code]matchmaking.search_input_required[/code]. A queue
## without such rules keeps what is sent; one with teams still balances them by
## [member skill] (a player without one counts as the average). A value out of
## range is refused before sending.
## [codeblock]
## var rules := FlockMatchRules.new()
## rules.region = "eu-west"
## rules.skill = 1450
## rules.pings = {"eu-west": 32, "us-east": 95}
## var result: FlockResult = await Flock.multiplayer_service.find_match("ranked", rules).completed
## [/codeblock]
##
## [b]A party.[/b] The leader's values count for every member;
## [method set_for_member] gives a member values of their own.

## The player's region, as the game names it: up to 32 characters, letter case
## included (spaces around it are dropped). Empty sends none. A queue that matches by
## region matches players of the same region; when the queue's rule says so, also
## players whose [member pings] to that region are low enough, or of any region once
## the search has waited the time the rule sets.
var region: String = ""
## The player's skill on the game's own scale: an [int] or a [float] within
## -1,000,000,000 to 1,000,000,000, or null to send none. A queue that matches by
## skill matches players whose skill is close, the window widening as the search
## waits when the queue's rule says so; a party counts as its members' average.
var skill: Variant = null
## Region name -> the round trip the game measured to that region, in whole
## milliseconds (0 to 60,000), for up to 32 regions. Empty sends none. A queue that
## matches by region may count a player whose ping to the match's region is low
## enough as being in it.
var pings: Dictionary = {}
## The game's own data on the search, which the server keeps with it and never
## reads (comfortably under 4 KB as JSON). Empty sends none. A party's search
## carries the leader's: a member's own rules ([method set_for_member]) carry none.
var attributes: Dictionary = {}

## Player id -> that member's own rules, for a party's search.
var _members: Dictionary = {}


## For a party's search: matches the member [param player_id] on [param rules]
## instead of these, value by value, so what [param rules] leaves unset stays this
## object's (the leader's). Null takes the member back to these values.
func set_for_member(player_id: String, rules: FlockMatchRules) -> void:
	if rules == null:
		_members.erase(player_id)
	else:
		_members[player_id] = rules
