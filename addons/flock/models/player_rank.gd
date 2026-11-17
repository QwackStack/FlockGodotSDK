class_name FlockPlayerRank
extends RefCounted

## Where the signed-in player stands on one board.
##
## [codeblock]
## var result: FlockResult = await Flock.leaderboard.get_my_rank("HighScores").completed
## if result.ok:
##     var mine: FlockPlayerRank = result.value
##     if mine.is_ranked():
##         print("#", mine.rank, " with ", board.format_score(mine.score))
##     else:
##         print("not on the board yet")
## [/codeblock]

## Who this is about — the signed-in player, echoed back.
var player_id: String = ""

## The window the server resolved and answered for. See
## [member FlockStandings.window].
var window: String = ""

## Position on the board, 1-based. [b]Meaningless unless [method is_ranked][/b].
var rank: int = 0

## The player's score for this window. [b]Meaningless unless
## [method is_ranked][/b]. Render it with
## [method FlockLeaderboard.format_score], which answers empty for a player who
## has none.
var score: float = 0.0

## Whether the player has an entry on this board for this window.
##
## [b]False is the ordinary state, not an error.[/b] Both [member rank] and
## [member score] are declared nullable and arrive as null for a player who has
## never scored, or for any window they were not playing in — a new player is
## unranked on every board in the game.
var _ranked: bool = false


## Whether the player has an entry on this board for this window.
##
## [b]The only test.[/b] There is no safe sentinel to check instead: a score of
## exactly 0 is legitimate on any board, and negative scores are legitimate on a
## lower-is-better one, so neither [member rank] nor [member score] can carry its
## own absence. Same reasoning as [method FlockPlayerBan.is_banned] and
## [method FlockPurchaseResult.has_wallet].
func is_ranked() -> bool:
	return _ranked


## Builds a placement from the envelope's payload.
##
## [member rank] and [member score] are present-as-null for an unranked player,
## so `get(key, 0)` would hand back the stored null rather than the default.
static func from_dict(data: Dictionary) -> FlockPlayerRank:
	var placement := FlockPlayerRank.new()
	placement.player_id = str(data.get("player_id", ""))
	placement.window = str(data.get("window", ""))

	var rank_value: Variant = data.get("rank")
	var score_value: Variant = data.get("score")
	# Rank is what decides it: the server sends both or neither, and rank is the
	# member that cannot legitimately be absent for a player who is on the board.
	placement._ranked = rank_value != null
	placement.rank = int(rank_value) if rank_value != null else 0
	placement.score = float(score_value) if score_value != null else 0.0
	return placement


func _to_string() -> String:
	return "FlockPlayerRank(%s '%s' %s)" % [
		player_id, window, ("#%d %s" % [rank, score]) if _ranked else "unranked"]
