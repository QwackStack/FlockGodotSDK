class_name FlockLeaderboardWindow
extends RefCounted

## Builds the `window` key a leaderboard read is scoped to.
##
## [codeblock]
## # the board's live window — all-time, this week, or this season
## Flock.leaderboard.get_standings("HighScores")
##
## # one finished season, or one past week
## Flock.leaderboard.get_standings("HighScores", 1, 50, FlockLeaderboardWindow.season("winter24"))
## Flock.leaderboard.get_standings("HighScores", 1, 50, FlockLeaderboardWindow.period("2026-W31"))
## [/codeblock]
##
## [b]A window key is not a [constant FlockLeaderboard.WINDOW_TYPE_WEEKLY].[/b]
## Those describe how a board buckets its scores and are never sent. This is
## which bucket to read, and the two vocabularies share no values.
##
## [b]Why this exists at all: a wrong key is not an error.[/b] Measured against
## the live server — a window the board has never heard of answers [b]200 with
## an empty board[/b] (`total` 0, no entries), not a 404. So a typo in a
## hand-written `season:` prefix reads as "nobody has scored yet", which is a
## plausible enough answer that nothing looks wrong. Building the key here keeps
## the one piece of syntax off call sites.
##
## [b]Static helpers over a value object, deliberately.[/b] Godot has no readonly
## struct, so wrapping one string would cost an allocation per read and a type
## the C# facade would have to learn, to hold a [String] that every method
## already takes. The prefix is the only real logic, and it lives here.

## The board's live window: all-time, the current week, or the current season,
## depending on how the board buckets. Sent as nothing at all — the server
## resolves it and echoes what it chose back on [member FlockStandings.window].
const LIVE := ""


## One finished season on a seasonal board.
##
## An empty [param season_id] answers [constant LIVE] rather than the malformed
## `"season:"`, which would read as an empty board rather than as a mistake.
##
## [b]The id has to come from outside this SDK.[/b] No client route exposes a
## season or lists them — measured against the API, nothing under `/v1` mentions
## one — so a game can only use a season id it was given another way. Reading
## the live season needs no id at all: that is [constant LIVE].
static func season(season_id: String) -> String:
	return "" if season_id.is_empty() else "season:" + season_id


## A raw period key, sent verbatim — e.g. `"2026-W31"` on a weekly board.
##
## For a key the SDK has no constructor for. The server's key space is open, so
## this is the escape hatch rather than a gap.
static func period(period_key: String) -> String:
	return period_key
