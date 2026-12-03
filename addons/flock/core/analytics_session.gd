class_name FlockAnalyticsSession
extends RefCounted

## What one play session accumulated: how long, how many screens, how it ran.
##
## [b]Pure accounting, and that is the design.[/b] Nothing here reads a clock,
## touches the tree, or knows what a notification is — time arrives as a delta
## someone else measured, and every rule this class owns is therefore a function
## the headless suite can call directly. The half that has to watch the engine is
## [FlockLifecyclePump], which is as thin as it can be for exactly this reason.
## The same split earned its keep in the editor panel: only the pure half can be
## tested, so the pure half is where the rules live.
##
## [b]Every rule below is an assertion because breaking it is an easy mistake.[/b] Duration accruing while paused, the bounce comparison
## inverted, the rotation threshold inverted, a minimum seeded to zero, the
## screen count capped along with the list — each of those shipped somewhere and
## each is pinned by its own test. They read as obvious written down and none of
## them was obvious in code.

## Most screen names kept, newest last.
##
## [b]The list is capped; the count is not.[/b] A long session legitimately
## visits thousands of screens and the server wants the number, so capping
## [member screens_viewed] alongside the list would silently under-report every
## session that ran long — which is precisely the injected bug this constant's
## test exists to catch. The names are a bounded sample for debugging; the count
## is the measurement.
const MAX_SCREEN_NAMES := 100

## Why a session ended.
##
## [b]String constants over an open set, not an enum[/b] — the same rule every
## other vocabulary in this SDK follows. A game branches on these to tell an
## ordinary sign-out from a timeout, which are very different things to see in a
## funnel: one is the player leaving, the other is the player coming back.
##
## These are the words every Flock client sends as `session_end`'s `reason`, so
## one dashboard query reads every game's sessions.
const REASON_QUIT := "quit"
const REASON_TIMEOUT := "timeout"
const REASON_SIGN_OUT := "sign_out"
const REASON_PLAYER_CHANGED := "player_changed"
const REASON_RESTARTED := "restarted"
const REASON_ENDED_BY_THE_GAME := "ended_by_the_game"
## A session the process never got to end (a crash, or the OS ending it in the
## background), reported by the next launch.
const REASON_UNEXPECTED_EXIT := "unexpected_exit"
## Kept so code written for 1.0 still compiles; they hold the words above.
const REASON_MANUAL := "ended_by_the_game"
const REASON_LOGOUT := "sign_out"

## Why this session ended, or empty while it is still running.
var end_reason: String = ""

## Server-issued id, empty until the session has been registered.
var session_id: String = ""

## The player the session was started for: its end is theirs, even once they
## have signed out.
var player_id: String = ""

## Which session this is for the player on this device, counting from 1.
##
## Persisted across launches, so it survives a relaunch and a crash. A counter
## that reset every launch would report every session as the first.
var session_number: int = 1

## When the session began, ISO-8601 UTC.
var started_at: String = ""

## Seconds of foreground play. See [method advance].
var duration_seconds: float = 0.0

## How many screens were visited. Never capped — see [constant MAX_SCREEN_NAMES].
var screens_viewed: int = 0

## A bounded sample of the screen names visited, newest last.
var screen_names: Array[String] = []

## How many times the game was backgrounded during this session.
var pause_count: int = 0
## Errors the game raised and did not handle during the session, repeats included:
## sent on `app_termination` as context for a crash, never as proof of one.
var unhandled_exception_count: int = 0

## Whether the session is currently paused.
var is_paused: bool = false

var min_fps: float = 0.0
var max_fps: float = 0.0
var _fps_total: float = 0.0
var _fps_samples: int = 0

## Whether the end of this session has already been reported.
##
## [b]Quit is once-only.[/b] A quit can arrive as a notification, as an
## explicit call, and again from the pump on teardown; reporting three times
## triples every session in the dashboard.
var _ended: bool = false


static func begin(number: int, started_at_iso: String) -> FlockAnalyticsSession:
	var out := FlockAnalyticsSession.new()
	out.session_number = max(1, number)
	out.started_at = started_at_iso
	return out


## Accrues [param delta_seconds] of play.
##
## [b]Nothing accrues while paused.[/b] A backgrounded game is not being played,
## and counting that time inflates every session by however long the player left
## it sitting — the single most valuable number on this surface, silently wrong.
##
## [b]A non-positive delta is ignored.[/b] A clock that steps backwards (an NTP
## correction, a device sleeping) would otherwise subtract from the duration, and
## a zero delta costs a write for nothing.
func advance(delta_seconds: float) -> void:
	if is_paused or delta_seconds <= 0.0 or not is_finite(delta_seconds):
		return
	duration_seconds += delta_seconds


## Marks the game as backgrounded, counting the pause.
##
## Repeated pauses without an intervening resume count once — the engine can
## deliver more than one background notification for a single backgrounding, and
## a counter that believed each of them would over-report.
func pause() -> void:
	if is_paused:
		return
	is_paused = true
	pause_count += 1


func resume() -> void:
	is_paused = false


## Records a screen visit.
func record_screen(screen_name: String) -> void:
	if screen_name.is_empty():
		return
	screens_viewed += 1
	screen_names.append(screen_name)
	while screen_names.size() > MAX_SCREEN_NAMES:
		screen_names.remove_at(0)


## Adds one frame-rate sample.
##
## [b][member min_fps] is seeded from the first sample, not left at zero.[/b]
## Starting it at 0.0 and taking `min()` makes every session report a minimum of
## zero, because nothing is ever below it — a metric that is always the same
## number reads as real data and is not.
func sample_fps(fps: float) -> void:
	if fps <= 0.0 or not is_finite(fps):
		return
	if _fps_samples == 0:
		min_fps = fps
		max_fps = fps
	else:
		min_fps = min(min_fps, fps)
		max_fps = max(max_fps, fps)
	_fps_total += fps
	_fps_samples += 1


func average_fps() -> float:
	return 0.0 if _fps_samples == 0 else _fps_total / float(_fps_samples)


func has_fps_samples() -> bool:
	return _fps_samples > 0


## Whether this session is short enough to count as a bounce.
##
## [b]Shorter than the threshold, not longer.[/b] The comparison direction is the
## whole meaning of the field: inverted, every substantial session is reported as
## a bounce and every genuine bounce is not, which looks like a catastrophic
## retention problem rather than a bug. A threshold of zero disables the flag
## rather than marking every session.
func is_bounce(threshold_seconds: float) -> bool:
	if threshold_seconds <= 0.0:
		return false
	return duration_seconds < threshold_seconds


## Whether a game backgrounded for [param backgrounded_seconds] should start a
## new session rather than resume this one.
##
## [b]At or past the timeout rotates.[/b] Inverted, an alt-tab of two seconds
## starts a new session while an hour in the background resumes the old one —
## the same data, split or merged exactly wrongly. A timeout of zero rotates on
## any backgrounding at all, which is a legitimate configuration.
static func should_rotate(backgrounded_seconds: float, timeout_seconds: float) -> bool:
	if timeout_seconds <= 0.0:
		return true
	return backgrounded_seconds >= timeout_seconds


## Whether the end of this session has been reported already.
func is_ended() -> bool:
	return _ended


## Marks the session ended, answering false when it already was.
##
## The caller uses the answer to decide whether to send anything, which is what
## makes quit once-only rather than merely idempotent-looking.
func mark_ended(reason: String = REASON_ENDED_BY_THE_GAME) -> bool:
	if _ended:
		return false
	_ended = true
	end_reason = reason
	return true


## The body for `PATCH /v1/analytics/sessions/{session_id}`.
##
## `duration_seconds` is declared an integer on the wire, so it is rounded here
## rather than at the call site — and rounded rather than truncated, so a 9.6
## second session is not reported as 9.
func end_body(bounce_threshold_seconds: float, ended_at_iso: String) -> Dictionary:
	return {
		"duration_seconds": int(round(duration_seconds)),
		"screens_viewed": screens_viewed,
		"is_bounce": is_bounce(bounce_threshold_seconds),
		"ended_at": ended_at_iso,
	}


## The properties of this session's `session_end` event.
##
## [b]This exists because the session ROUTE cannot carry any of it.[/b]
## `SessionEndRequest` declares exactly four fields — duration, screens, bounce
## and the end time — so the end REASON, the pause count, the frame-rate range
## and which session this was for the player have no field to travel in. An
## analytics event is the only channel they have, and without it every one of
## them is accounted for on the device and thrown away.
##
## [b][member screen_names] is deliberately NOT here.[/b] Each screen is already
## reported as its own `screen_view` event as it happens, so repeating the whole
## list on every session end would send the same data twice — the second time as
## a hundred-element array on an event a game receives once per session.
##
## Pure, like everything else on this class: the bounce threshold is passed in
## rather than read from a config this object cannot see.
func end_event_properties(bounce_threshold_seconds: float) -> Dictionary:
	return end_event_properties_of(to_summary(), end_reason, bounce_threshold_seconds)


## The `session_end` properties of a session as [method to_summary] wrote it, ended
## for [param reason] — the live session's, or one a crash marker kept. One builder,
## so a recovered session's end reads exactly like one ended in play.
static func end_event_properties_of(summary: Dictionary, reason: String,
		bounce_threshold_seconds: float) -> Dictionary:
	var duration := _number_in(summary, "duration_seconds", 0.0)
	var number := int(_number_in(summary, "session_number", 1.0))
	var out := {
		"reason": reason,
		"duration_seconds": int(round(maxf(0.0, duration))),
		"screens_viewed": int(_number_in(summary, "screens_viewed", 0.0)),
		"is_bounce": bounce_threshold_seconds > 0.0 and duration < bounce_threshold_seconds,
		"session_number": number,
		"is_first_session": number <= 1,
		"pause_count": int(_number_in(summary, "pause_count", 0.0)),
	}
	# Absent rather than zero when nothing was sampled. A reported 0 fps and a
	# session that never sampled are different facts, and a dashboard averaging
	# the first would be reading a number no frame ever produced.
	var average := _number_in(summary, "average_fps", 0.0)
	if average > 0.0:
		out["average_fps"] = snappedf(average, 0.1)
		out["min_fps"] = snappedf(_number_in(summary, "min_fps", average), 0.1)
	return out


## A number a summary holds, or [param fallback] when it holds none: a marker
## written by an older build may lack a key or hold null.
static func _number_in(summary: Dictionary, key: String, fallback: float) -> float:
	var value: Variant = summary.get(key)
	return float(value) if value is float or value is int else fallback


## What the session looks like to a game, and the payload of
## [signal FlockEvents.session_ended].
func to_summary() -> Dictionary:
	var summary := {
		"session_id": session_id,
		"player_id": player_id,
		"session_number": session_number,
		"started_at": started_at,
		"duration_seconds": duration_seconds,
		"screens_viewed": screens_viewed,
		"screen_names": screen_names.duplicate(),
		"pause_count": pause_count,
		"unhandled_exception_count": unhandled_exception_count,
		"end_reason": end_reason,
	}
	if has_fps_samples():
		summary["min_fps"] = min_fps
		summary["max_fps"] = max_fps
		summary["average_fps"] = average_fps()
	return summary


func _to_string() -> String:
	return "FlockAnalyticsSession(#%d %s %.1fs %d screen%s)" % [
		session_number,
		session_id if not session_id.is_empty() else "unregistered",
		duration_seconds,
		screens_viewed,
		"" if screens_viewed == 1 else "s"]
