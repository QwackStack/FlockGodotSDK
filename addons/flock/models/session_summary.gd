class_name FlockSessionSummary
extends RefCounted

## What an analytics session has accumulated: what
## [method FlockAnalyticsProvider.session_summary] answers while one is live, and
## what [signal FlockEvents.session_ended] carries when it ends.
##
## [codeblock]
## var summary := Flock.analytics.session_summary()
## if summary != null:
##     print("played for %d seconds" % [int(summary.duration_seconds)])
## [/codeblock]

## The server-issued id of the session, or empty while its start is on its way.
var session_id: String = ""

## The player the session belongs to.
var player_id: String = ""

## Which session this is for this game on this device, counting from 1.
var session_number: int = 0

## When the session started, as an ISO 8601 UTC time.
var started_at: String = ""

## How long the session has been played, in seconds. Time in the background is
## not counted.
var duration_seconds: float = 0.0

## How many screens were recorded with [method FlockAnalyticsProvider.record_screen].
var screens_viewed: int = 0

## The names of those screens, in the order they were recorded.
var screen_names: PackedStringArray = PackedStringArray()

## How many times the game went to the background during the session.
var pause_count: int = 0

## Why the session ended, one of the [code]REASON_*[/code] values such as
## [code]"quit"[/code] or [code]"sign_out"[/code]; empty while it is live.
var end_reason: String = ""

## A [float], or null when the frame rate was not sampled: the lowest sampled frame rate.
var min_fps: Variant = null

## A [float], or null when the frame rate was not sampled: the highest sampled frame rate.
var max_fps: Variant = null

## A [float], or null when the frame rate was not sampled: the average sampled frame rate.
var average_fps: Variant = null


## Builds a summary from the dictionary a live session keeps.
static func from_dict(summary: Dictionary) -> FlockSessionSummary:
	var out := FlockSessionSummary.new()
	out.session_id = str(summary.get("session_id", ""))
	out.player_id = str(summary.get("player_id", ""))
	out.session_number = int(summary.get("session_number", 0))
	out.started_at = str(summary.get("started_at", ""))
	out.duration_seconds = float(summary.get("duration_seconds", 0.0))
	out.screens_viewed = int(summary.get("screens_viewed", 0))
	out.screen_names = PackedStringArray(summary.get("screen_names", []))
	out.pause_count = int(summary.get("pause_count", 0))
	out.end_reason = str(summary.get("end_reason", ""))
	for member in ["min_fps", "max_fps", "average_fps"]:
		var value: Variant = summary.get(member)
		if value != null:
			out.set(member, float(value))
	return out


func _to_string() -> String:
	return "FlockSessionSummary(#%d %s %.1fs %d screen%s)" % [
		session_number, session_id if not session_id.is_empty() else "not started yet",
		duration_seconds, screens_viewed, "" if screens_viewed == 1 else "s"]
