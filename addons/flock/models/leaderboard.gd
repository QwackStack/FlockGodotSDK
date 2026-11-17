class_name FlockLeaderboard
extends RefCounted

## One board's public configuration, looked up by name.
##
## [codeblock]
## var result: FlockResult = await Flock.leaderboard.get_by_name("HighScores").completed
## if result.ok:
##     var board: FlockLeaderboard = result.value
##     print(board.format_score(42.0))   # "42" on an integer board
## [/codeblock]
##
## [b]Configuration only — no scores.[/b] This says how a board measures and
## ranks; [method FlockLeaderboardProvider.get_standings] is what reads it.
##
## [b]The player-data field a board projects over is deliberately absent.[/b] The
## client schema omits `source_template` and `source_field`, and which field
## feeds a board is authored in the dashboard rather than chosen by the game.

## What the board's scores measure, as the API's `LeaderboardValueType` spells
## it.
##
## [b]String constants rather than an enum[/b], for the reason every other open
## set in this SDK uses them: the server can add a value type, and an enum would
## either throw or silently collapse an unknown one onto a wrong neighbour.
##
## [constant VALUE_TYPE_DURATION] is [b]in seconds[/b] — the wire value does not
## say so, and a bare number has no other way to carry its unit. That is what
## [method format_score] is for.
const VALUE_TYPE_INTEGER := "integer"
const VALUE_TYPE_FLOAT := "float"
const VALUE_TYPE_DURATION := "duration"

## Which end of the scale wins. Open set, same reasoning.
const DIRECTION_HIGHER := "higher"
const DIRECTION_LOWER := "lower"

## How repeated writes to the source field fold into one score. Open set.
const AGGREGATION_BEST := "best"
const AGGREGATION_LATEST := "latest"
const AGGREGATION_SUM := "sum"

## How the board buckets over time. [b]Board configuration, not a window key[/b]
## — see [FlockLeaderboardWindow]. Open set.
const WINDOW_TYPE_NEVER := "never"
const WINDOW_TYPE_WEEKLY := "weekly"
const WINDOW_TYPE_SEASONAL := "seasonal"

## Whether the board ranks everyone together or per country. Open set.
const SCOPE_GLOBAL := "global"
const SCOPE_COUNTRY := "country"

## Stable id. Nothing on the client surface addresses a board by it — every read
## here takes [member name] — so it is carried for logging and for matching a
## [FlockLeaderboardRefusal] back to the board that raised it.
var id: String = ""

## The name the dashboard shows, and the only way the client addresses a board.
var name: String = ""

## One of the `VALUE_TYPE_*` constants, or a value added since this build.
var value_type: String = ""

## One of the `DIRECTION_*` constants, or a value added since this build.
var direction: String = ""

## One of the `AGGREGATION_*` constants, or a value added since this build.
var aggregation: String = ""

## One of the `WINDOW_TYPE_*` constants, or a value added since this build.
var window_type: String = ""

## One of the `SCOPE_*` constants, or a value added since this build.
var scope: String = ""


## True when a bigger number ranks better.
##
## [b]Deliberately not "not lower".[/b] Same reasoning as
## [method FlockGameVersion.is_production]: a direction this build predates would
## be read as lower-is-better by an inverted check, and a board labelled the
## wrong way round is a bug nobody sees.
##
## The SDK never sorts by this — the server ranks entries and sends
## [member FlockStandingEntry.rank] with each one — so an unfamiliar direction
## costs a label, never the order of a board.
func is_higher_better() -> bool:
	return direction == DIRECTION_HIGHER


## True when [member direction] is one this build knows how to describe.
##
## Worth checking before labelling a board "highest first" or "best time": both
## [method is_higher_better] and its negation are wrong for a direction added
## after this build shipped.
func has_known_direction() -> bool:
	return direction == DIRECTION_HIGHER or direction == DIRECTION_LOWER


## Formats [param score] the way this board measures.
##
## [b]This is the only place the SDK knows what a score means.[/b] Every JSON
## number reaches GDScript as a [float], so an `integer` board's 42 arrives as
## `42.0` and renders as "42.0" unless something knows better; and a `duration`
## board's 91.5 is ninety-one and a half [i]seconds[/i], which the wire never
## says.
##
## Returns an empty string for a score that is not there — pass
## [member FlockPlayerRank.score] straight in and an unranked player formats as
## nothing rather than as "0".
func format_score(score: Variant) -> String:
	if score == null:
		return ""
	if typeof(score) != TYPE_FLOAT and typeof(score) != TYPE_INT:
		return ""
	var value := float(score)
	if is_nan(value) or is_inf(value):
		return ""

	match value_type:
		VALUE_TYPE_DURATION:
			return _format_duration(value)
		VALUE_TYPE_FLOAT:
			# Up to two decimals, trailing zeros dropped: 1.50 -> "1.5", 2.00 -> "2".
			return String.num(value, 2).trim_suffix("0").trim_suffix("0").trim_suffix(".")
		_:
			# Integer boards, and anything this build does not recognise. A whole
			# number is the safest rendering of an unfamiliar type: it never
			# invents precision the board does not have.
			return "%d" % [int(round(value))]


## Seconds in, clock out — `h:mm:ss.fff` past an hour, `m:ss.fff` below it.
static func _format_duration(seconds: float) -> String:
	var negative := seconds < 0.0
	var total := absf(seconds)
	var hours := int(total / 3600.0)
	var minutes := int(fmod(total / 60.0, 60.0))
	var secs := int(fmod(total, 60.0))
	var millis := int(round(fmod(total, 1.0) * 1000.0))
	# Rounding milliseconds can carry into the next second; fold it rather than
	# printing ".1000".
	if millis >= 1000:
		millis = 0
		secs += 1
		if secs >= 60:
			secs = 0
			minutes += 1
			if minutes >= 60:
				minutes = 0
				hours += 1

	var text := ("%d:%02d:%02d.%03d" % [hours, minutes, secs, millis]) if hours >= 1 \
		else ("%d:%02d.%03d" % [minutes, secs, millis])
	return "-" + text if negative else text


static func from_dict(data: Dictionary) -> FlockLeaderboard:
	var board := FlockLeaderboard.new()
	board.id = str(data.get("id", ""))
	board.name = str(data.get("name", ""))
	board.value_type = str(data.get("value_type", ""))
	board.direction = str(data.get("direction", ""))
	board.aggregation = str(data.get("aggregation", ""))
	board.window_type = str(data.get("window_type", ""))
	board.scope = str(data.get("scope", ""))
	return board


func _to_string() -> String:
	return "FlockLeaderboard(%s '%s' %s/%s)" % [id, name, value_type, direction]
