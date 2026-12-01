class_name FlockLeaderboardRefusal
extends RefCounted

## One leaderboard that turned away an update a player-data write would have fed.
##
## [codeblock]
## var result: FlockResult = await Flock.player.update_player_data_field(row_id, "Score", 900).completed
## if result.ok and result.value.has_refusals():
##     for refusal in result.value.refusals:
##         push_warning("%s did not take it: %s" % [refusal.leaderboard_name, refusal.reason])
## [/codeblock]
##
## [b]The write still succeeded.[/b] A refusal is a partial outcome, not a
## failure: the row was saved and the call completes ok — what was refused is the
## board update the server derives from that row. Only the two player-data writes
## can report one; granting funds and unlocking an achievement never do.
##
## Without this a game whose score never moves has nothing to look at, because
## the write it made reported success.

## The board turned the value away and always will: it falls outside the bounds
## the board accepts, so writing the same value again changes nothing.
const REASON_SCORE_BOUNDS := "score_bounds"

## The player has gained too much too fast. Temporary — it clears once enough of
## their recent gains age out of the window.
const REASON_GAIN_LIMIT := "gain_limit"

var leaderboard_id: String = ""

## The name the dashboard shows, which is also how the leaderboard surface
## addresses a board — so this is the half of the pair worth logging.
var leaderboard_name: String = ""

## Why it was refused. One of the [code]REASON_*[/code] constants, or a value
## added since — [b]a string rather than an enum[/b], for the reason already
## recorded across this SDK's other open sets: the server can widen this list,
## and an unfamiliar value must pass through rather than be rejected or
## collapsed onto a known one.
var reason: String = ""

## Whether the server expects this to succeed later. Prefer this over comparing
## [member reason] yourself: the server is the one that knows, and it says so
## per refusal rather than per reason.
var retryable: bool = false

## An [int], or null when the server did not say: how many seconds to wait before
## trying again. The server may leave it out even on a refusal that is retryable.
var retry_after_seconds: Variant = null


static func from_dict(dict: Dictionary) -> FlockLeaderboardRefusal:
	var out := FlockLeaderboardRefusal.new()
	out.leaderboard_id = str(dict.get("leaderboard_id", ""))
	out.leaderboard_name = str(dict.get("leaderboard_name", ""))
	out.reason = str(dict.get("reason", ""))
	out.retryable = bool(dict.get("retryable", false))

	# Nullable and present-as-null on every refusal measured so far, so `has()`
	# is not enough on its own — the stored null has to be checked for.
	var wait: Variant = dict.get("retry_after_seconds")
	out.retry_after_seconds = int(wait) if wait != null else null
	return out


## Every refusal in a wire array, in the order the server listed them.
static func list_from(raw: Variant) -> Array[FlockLeaderboardRefusal]:
	var out: Array[FlockLeaderboardRefusal] = []
	if typeof(raw) != TYPE_ARRAY:
		return out
	for item in (raw as Array):
		if typeof(item) == TYPE_DICTIONARY:
			out.append(FlockLeaderboardRefusal.from_dict(item))
	return out


## Whether the server said how long to wait.
func has_retry_delay() -> bool:
	return retry_after_seconds != null


func _to_string() -> String:
	return "FlockLeaderboardRefusal(%s reason=%s retryable=%s)" % \
		[leaderboard_name, reason, retryable]
