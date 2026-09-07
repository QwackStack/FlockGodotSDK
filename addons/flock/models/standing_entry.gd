class_name FlockStandingEntry
extends RefCounted

## One row of a board's standings — a player, their rank and their score.
##
## [b]The server ranks; the SDK never does.[/b] [member rank] arrives with each
## row and the rows arrive in order, so nothing here has to be sorted, and a
## board whose [member FlockLeaderboard.direction] this build does not recognise
## still comes back in the right order.

## Position on the board for the window that was read. 1-based.
var rank: int = 0

## Who holds this entry. Compare against [method FlockSession.player_id] to find
## the signed-in player in a page of standings.
var player_id: String = ""

## The player's display name, or empty when they have none.
##
## [b]Declared nullable and sent as null[/b], so this is empty rather than
## absent. Use [method has_player_name] rather than testing for `""`, which
## reads as defending against a malformed response instead of handling a
## documented case.
var player_name: String = ""

## The score, as the board measures it. Pass it through
## [method FlockLeaderboard.format_score] to render — every JSON number arrives
## here as a [float], including on an `integer` board.
var score: float = 0.0

## The player's country, or empty when the server has none for them.
## Nullable on the wire; see [method has_country].
var country: String = ""

## When this score was set, as the server sent it — an ISO-8601 timestamp with a
## microsecond fraction and [b]no timezone[/b]
## (`"2026-09-06T12:54:30.169642"`). Kept verbatim rather than parsed: the API
## declares no format, and the same convention already applies to every other
## timestamp on this SDK's surface.
var achieved_at: String = ""


## Whether the server sent a display name for this player.
func has_player_name() -> bool:
	return not player_name.is_empty()


## Whether the server sent a country for this player.
func has_country() -> bool:
	return not country.is_empty()


## Builds one entry from a wire row.
##
## [b]`block_mode` is on the wire and is deliberately not read.[/b] It is sent as
## null on every client read — the server only populates it for the dashboard,
## because whether a player is shadowed is moderation state that players, most
## of all the shadowed one, must never learn. A member here would be a constant
## null dressed up as information.
static func from_dict(data: Dictionary) -> FlockStandingEntry:
	var entry := FlockStandingEntry.new()
	entry.rank = int(data.get("rank", 0))
	entry.player_id = str(data.get("player_id", ""))
	entry.score = float(data.get("score", 0.0))
	entry.achieved_at = str(data.get("achieved_at", ""))

	# Both are present-as-null rather than absent, so `get(key, "")` would hand
	# back the stored null and `str(null)` is the non-empty "<null>".
	var name_value: Variant = data.get("player_name")
	entry.player_name = str(name_value) if name_value != null else ""
	var country_value: Variant = data.get("country")
	entry.country = str(country_value) if country_value != null else ""
	return entry


func _to_string() -> String:
	return "FlockStandingEntry(#%d %s %s)" % [rank, player_id, score]
