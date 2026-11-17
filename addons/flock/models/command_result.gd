class_name FlockCommandResult
extends RefCounted

## What a game command answers: the row as it now stands, plus anything the
## server wants to say about applying it.
##
## [codeblock]
## var result: FlockResult = await Flock.commands.add_game_funds("Gold", 100).completed
## if result.ok:
##     var gold := result.value.row.data.get_int("game_currencies.Gold")
## [/codeblock]
##
## All four commands complete with one of these, so a call site never has to
## remember which of them carries what. The asymmetries are named rather than
## implied:
##
## [b]Only the two player-data writes can report refusals.[/b] The API declares
## `leaderboard_refusals` on `update_player_data` and `update_player_data_key`
## and on neither of the other two, so an empty [member refusals] after granting
## funds means "this route does not report them", not "no board refused". Same
## distinction the inventory listing draws about rewards.
##
## [b]A queued command answers before the server has seen it.[/b] When the write
## was queued for later, [member row] is the locally overlaid copy and
## [method has_refusals] is false because nothing has been applied yet. Check
## [member was_queued] rather than assuming a successful result means the server
## agreed.

## The row after the command, as the server returned it.
##
## When [member was_queued] is true this is instead the cached row with the
## change overlaid onto it — or an empty row, if the SDK had nothing cached to
## overlay. The authoritative values arrive when the queue replays.
var row: FlockPlayerData = null

## Boards that turned away an update derived from this write.
##
## [b]Empty is the ordinary case, and the write succeeded either way.[/b] See
## [FlockLeaderboardRefusal] — a refusal is a partial outcome, not a failure.
var refusals: Array[FlockLeaderboardRefusal] = []

## True when the SDK could not reach the server and queued this command instead
## of sending it.
##
## [b]The one thing a caller cannot infer.[/b] A queued write completes
## successfully, carrying the value the game just wrote, and is otherwise
## indistinguishable from one the server accepted. Games that show "saved" want
## to show something else here.
var was_queued: bool = false


## Builds a result from a command route's bare response body.
static func from_dict(dict: Dictionary) -> FlockCommandResult:
	var out := FlockCommandResult.new()
	out.row = FlockPlayerData.from_dict(dict)

	# Absent on two of the four routes and present-as-null on the others, so
	# `get()` is called with no default at all: the rule for "this is not a list
	# of refusals" lives in one place, in list_from, rather than being half here
	# as a default that a stored null would step straight past.
	out.refusals = FlockLeaderboardRefusal.list_from(dict.get("leaderboard_refusals"))
	return out


## Builds the result a queued command answers with, wrapping whatever the SDK
## could show the caller in the meantime.
static func queued(local_row: FlockPlayerData) -> FlockCommandResult:
	var out := FlockCommandResult.new()
	# Built from an empty body rather than `new()`, so the stand-in row honours
	# the promise the model makes about `data` never being null. A bare `new()`
	# leaves it so, and every call site reading a field off a queued write would
	# then have to guard for a case the type says cannot happen.
	out.row = local_row if local_row != null else FlockPlayerData.from_dict({})
	out.was_queued = true
	return out


## Whether any board turned this write away.
##
## Named on the type rather than left as an `is_empty()` at the call site, for
## the reason recorded across this SDK's other documented-absent cases: an
## emptiness a caller has to interpret reads like defending against a malformed
## response instead of handling a case the API describes.
func has_refusals() -> bool:
	return not refusals.is_empty()


func _to_string() -> String:
	return "FlockCommandResult(%s refusals=%d%s)" % \
		[row.id if row != null else "", refusals.size(), ", queued" if was_queued else ""]
