class_name FlockStandings
extends RefCounted

## A slice of one board for one window — what both
## [method FlockLeaderboardProvider.get_standings] and
## [method FlockLeaderboardProvider.get_around_me] answer.
##
## [codeblock]
## var result: FlockResult = await Flock.leaderboard.get_standings("HighScores").completed
## if result.ok:
##     for entry in result.value.items:
##         print(entry.rank, " ", entry.player_id)
##     if result.value.has_more():
##         pass   # ask for result.value.page + 1
## [/codeblock]

## The rows on this slice, in the order the server ranked them.
## [Array] of [FlockStandingEntry].
var items: Array[FlockStandingEntry] = []

## The window the server actually served, which is what it resolved a
## [constant FlockLeaderboardWindow.LIVE] read to — `"all"` on a board that
## never buckets, a period key on one that does.
##
## [b]Echoed back unvalidated.[/b] A window the board has never heard of comes
## back here verbatim alongside a [member total] of 0, which is the only way to
## tell "nobody has scored" from "that key was a typo".
var window: String = ""

## How many entries the board holds for this window, across every page — not the
## size of [member items].
var total: int = 0

## Which page this is, 1-based, as the SDK asked for it. 1 on an around-me read,
## which is one slice rather than a page.
##
## [b]Recorded rather than echoed.[/b] The response carries only [member window],
## [member total] and [member items], so unlike every other paged surface on this
## SDK there is no server-sent page or limit to trust — the provider stamps what
## it requested.
var page: int = 1

## How many rows a full page holds, as the SDK asked for it. Zero on an
## around-me read.
var limit: int = 0


## Whether this slice was read a page at a time.
##
## False for [method FlockLeaderboardProvider.get_around_me], which returns a
## window centred on the player rather than a page, and for which
## [method has_more] therefore has no meaning.
func is_paged() -> bool:
	return limit > 0


## True when entries exist beyond this page.
##
## Compares what has been seen against [member total] rather than asking whether
## this page came back full: a final page that happens to be exactly
## [member limit] long would otherwise look like there is more, and a caller
## would spend one empty request finding out. Always false on an unpaged read.
func has_more() -> bool:
	return is_paged() and page * limit < total


## How many entries have been seen by the end of this page. Zero on an unpaged
## read.
func seen() -> int:
	return mini(page * limit, total) if is_paged() else 0


## Whether any entry on this slice belongs to [param player_id].
func contains_player(player_id: String) -> bool:
	for entry in items:
		if (entry as FlockStandingEntry).player_id == player_id:
			return true
	return false


## Builds a slice from the envelope's payload.
##
## [param page] and [param limit] are what the caller asked for; pass 1 and 0 on
## a read that does not page.
##
## [b]`refused_recently` and `bounds_refused_recently` are on the wire and are
## deliberately not read.[/b] Both are always 0 here: the server computes them
## only for the dashboard, because how hard a board is resisting is moderation
## information — a cheater polling standings could otherwise watch their own
## blocked attempts being counted and learn exactly how much they can get away
## with. Reading them would put a permanent 0 on this type where a game would
## fairly take it to mean "nothing was refused recently".
##
## A board's refusals do reach the game, on the write that caused them — see
## [FlockLeaderboardRefusal].
static func from_dict(data: Dictionary, page: int = 1, limit: int = 0) -> FlockStandings:
	var standings := FlockStandings.new()
	standings.window = str(data.get("window", ""))
	standings.total = int(data.get("total", 0))
	standings.page = page
	standings.limit = limit

	var rows: Variant = data.get("items")
	if typeof(rows) == TYPE_ARRAY:
		for row in rows:
			if typeof(row) == TYPE_DICTIONARY:
				standings.items.append(FlockStandingEntry.from_dict(row))
	return standings


func _to_string() -> String:
	return "FlockStandings('%s', %d of %d)" % [window, items.size(), total]
