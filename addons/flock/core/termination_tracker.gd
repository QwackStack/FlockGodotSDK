class_name FlockTerminationTracker
extends RefCounted

## Notices that the last run of the game died without saying goodbye.
##
## [codeblock]
## var lost := tracker.take_unreported()   # from the PREVIOUS launch
## if not lost.is_empty():
##     report_the_session_that_crashed(lost)
## tracker.arm(session)                    # this launch is now live
## …
## tracker.disarm()                        # clean exit
## [/codeblock]
##
## [b]A marker on disk, and its absence is the signal.[/b] Arming writes the live
## session; a clean quit erases it. So a marker still present at startup can only
## mean the previous process never reached its quit path — a crash, a force-quit,
## a battery dying, a platform killing a backgrounded app. That session's play
## time is real and would otherwise be lost entirely, because the end never sent.
##
## [b]Reported exactly once, and the marker is cleared as part of reporting.[/b]
## This is the rule worth stating loudest, because the test for it is the one
## that goes wrong: "reported once only" is easily checked by
## building a second fixture over a [i]fresh temporary directory[/i], so it
## passes whether or not the marker was ever cleared — it was asserting that a
## brand-new store is empty. A genuine check has to reuse the same files, which
## is why [method take_unreported] both answers and erases in one call rather
## than leaving a caller to remember the second half.
##
## [b]State, not cache.[/b] A crashed session is not refetchable by definition.
##
## [b]Kept per launch[/b], in this launch's own folder under its game's scope
## ([FlockAnalyticsLaunches]): a marker is reported only by a launch of the game it
## was written by, because another game's backend has never seen that session or
## its player; and only once its launch has ended, so a second copy of the game
## running beside this one never reports this one's live session as a crash. The
## markers ended launches left are handed to [method receive_markers] at start.

const _MARKER_KEY := FlockAnalyticsState.TERMINATION_MARKER_KEY

## Which process wrote the marker.
##
## [b]A marker written by THIS process is not a crash, even to a tracker that did
## not write it.[/b] The in-memory `_armed` flag only knows about markers this
## instance armed, and re-initializing the SDK builds a fresh tracker over the
## same files — so a live session armed before an `initialize()` looked exactly
## like a session that had crashed. Found by the live sweep, which re-initializes
## to point at a dead port and duly reported a crash that never happened.
const _RUN_KEY := "_flock_run"

## Whether the session in the marker ended properly and is merely undelivered.
##
## [b]A marker is not only a crash report.[/b] A clean quit cannot reliably send
## anything — a request started on the way out may not finish — so the end is
## left here for the next launch to deliver, exactly like a crashed one. The
## difference is real and worth carrying: one is "this session ended and the
## report is late", the other is "this session never ended at all", and telling a
## developer their game crashed when it did not is its own bug.
const _CLEAN_KEY := "_flock_clean"

## Whether the app was in the background when the marker was last written.
##
## [b]An OS reclaiming a backgrounded app is not a crash.[/b] Mobile platforms
## kill backgrounded processes as routine memory management, and reporting that
## as a crash inflates a game's crash rate with events nobody can act on. The two
## are called `background_kill` and `abnormal`; without the distinction every
## backgrounded session on iOS reads as a failure.
const _STATE_KEY := "_flock_state"

## When the session ended, as its end request says; absent while it is live, so a
## crashed session has none.
const _ENDED_AT_KEY := "_flock_ended_at"

## The SDK version that ran the session, written by the launch that ran it: read at
## report time it would name the version the player updated to, not the one that
## crashed.
const _SDK_VERSION_KEY := "_flock_sdk_version"

## The game's own version (the project's `application/config/version`) that ran the
## session, for the same reason.
const _APP_VERSION_KEY := "_flock_app_version"

## Written on every marker since the marker starts with the launch: a marker
## without it is from an earlier SDK, whose clean flag alone said how it ended.
const _LAUNCH_KEY := "_flock_launch"

## Set when the process ended through its own quit path. A marker without it, from a
## launch that wrote [constant _LAUNCH_KEY], is a launch that died — whatever its
## session did, and with no session at all.
const _QUIT_KEY := "_flock_quit"

## When the marker was last written: the last moment the launch was known alive,
## for a marker with no session to measure it from.
const _ALIVE_AT_KEY := "_flock_alive_at"

## The session was killed while backgrounded — routine, not a fault.
const CLASS_BACKGROUND_KILL := "background_kill"

## The session died while in the foreground. A real crash.
const CLASS_ABNORMAL := "abnormal"

## The session ended properly and is merely being delivered late.
const CLASS_CLEAN := "clean"

var _backgrounded: bool = false

var _cache: FlockCache

## Where this launch's marker is written — [method FlockAnalyticsLaunches.own_scope].
## Empty when the launch holds no folder, which turns tracking off.
var _scope: String

## Markers ended launches left, oldest first, waiting for [method take_unreported].
var _found_markers: Array[Dictionary] = []

## Ends of sessions already over that wait for the server, by session id: kept on disk
## beside the marker, which holds one session only.
var _unsent_session_ends: Dictionary = {}

## Which process this tracker belongs to.
##
## [b]Injectable so a test can be a second launch rather than pretend to be
## one.[/b] Defaults to the real process id, which is what production always
## uses. The headless suite cannot fork, so without this the only way to cover a
## relaunch would be to write the marker file by hand and bypass [method arm] —
## and a test that constructs the artifact it is checking proves the checker, not
## the code. Two trackers with different run ids ARE two launches, as far as
## every rule here is concerned.
var _run_id: int

## Whether a marker is currently armed, so a repeated arm does not rewrite it.
var _armed: bool = false

## The marker as last written, or empty once disarmed — so a launch that moves
## into a new folder can write it there at once.
var _last_written: Dictionary = {}

## Whether [method begin_launch] ran: from then on the launch always has a marker,
## with or without a session, until it quits.
var _launch_began: bool = false

## Whether the process is ending through its quit path ([method note_quit]).
var _quitting: bool = false


func _init(cache: FlockCache, scope: String, run_id: int = OS.get_process_id()) -> void:
	_cache = cache
	_scope = scope
	_run_id = run_id


func is_enabled() -> bool:
	return _cache != null and _cache.is_enabled() and not _scope.is_empty()


## Takes the markers ended launches left ([method FlockAnalyticsLaunches.hand_over]),
## for [method take_unreported] to answer one at a time.
func receive_markers(markers: Array[Dictionary]) -> void:
	_found_markers.append_array(markers)


## The ends last saved.
func unsent_session_ends() -> Dictionary:
	return _unsent_session_ends.duplicate()


## Keeps [param ends] on disk in this launch's folder until told otherwise, for the
## next launch to send; none left deletes the file. False when they are not on disk.
func save_unsent_session_ends(ends: Dictionary) -> bool:
	_unsent_session_ends = ends.duplicate()
	if not is_enabled():
		return false
	if ends.is_empty():
		_cache.store().delete(_scope, FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY)
		return true
	return _cache.store().write(_scope, FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY, _unsent_session_ends)


## Moves this launch's marker and unsent session ends to [param scope], writing them
## there at once. For a launch that had to move into a new folder — waiting for the next refresh would
## leave a crash in between unreported, and with the heartbeat off there is none —
## and with an empty scope for one that let go of its folder.
func move_to(scope: String) -> void:
	_scope = scope
	if not _last_written.is_empty() and is_enabled():
		_cache.store().write(_scope, _MARKER_KEY, _last_written)
	save_unsent_session_ends(_unsent_session_ends)


## Starts this launch's marker, with no session, so a crash before any session
## (or between two) is reported too. Again does nothing.
func begin_launch() -> bool:
	if not is_enabled() or _launch_began:
		return false
	_launch_began = true
	return _write(_stamped(_last_written))


## Rewrites the marker when no session is live, so its last-alive time stays
## current. Does nothing while a session is armed: [method refresh] carries that.
func refresh_launch() -> bool:
	if not _launch_began or _armed or _quitting or not is_enabled():
		return false
	return _write(_stamped(_last_written))


## The process is ending through its quit path: the marker says so, and one holding
## no session is removed, as a launch that quit has nothing to report.
func note_quit() -> void:
	_quitting = true
	if not is_enabled() or _last_written.is_empty():
		return
	if str(_last_written.get("session_id", "")).is_empty():
		_last_written = {}
		_cache.store().delete(_scope, _MARKER_KEY)
		return
	_write(_stamped(_last_written))


## Records that a session is live, so a launch that does not disarm leaves
## evidence.
##
## [param session_summary] is written whole, so whatever the next launch reports
## is what the session had actually accumulated at its last update rather than an
## empty shell.
func arm(session_summary: Dictionary) -> bool:
	if not is_enabled():
		return false
	_armed = true
	return _write(_stamped(session_summary))


## Refreshes the armed marker with the session's current state.
##
## Called on the heartbeat, on going to the background and once when the session
## stops being a bounce, so a crash loses at most one interval of play rather than
## the whole session. Does nothing when nothing is armed — refreshing a
## marker that was never armed would manufacture a crash report for a session
## that is ending cleanly.
func refresh(session_summary: Dictionary) -> bool:
	if not _armed or not is_enabled():
		return false
	return _write(_stamped(session_summary))


## Records a session that ended properly but could not be sent before the process
## went away. Left on disk for the next launch, rather than cleared, with
## [param ended_at], so the next launch reports when it ended rather than when it
## got to report it.
func mark_ended(session_summary: Dictionary, ended_at: String = "") -> bool:
	if not is_enabled():
		return false
	_armed = false
	var stamped := _stamped(session_summary)
	stamped[_CLEAN_KEY] = true
	if not ended_at.is_empty():
		stamped[_ENDED_AT_KEY] = ended_at
	return _write(stamped)


## [param session_summary] with what every marker carries: this run, whether it is
## backgrounded, and the versions that ran it.
func _stamped(session_summary: Dictionary) -> Dictionary:
	var stamped := session_summary.duplicate()
	stamped[_RUN_KEY] = _run_id
	stamped[_STATE_KEY] = _backgrounded
	stamped[_SDK_VERSION_KEY] = FlockVersion.SDK_VERSION
	stamped[_APP_VERSION_KEY] = str(ProjectSettings.get_setting("application/config/version", ""))
	stamped[_LAUNCH_KEY] = true
	stamped[_ALIVE_AT_KEY] = Time.get_datetime_string_from_system(true) + "Z"
	if _quitting:
		stamped[_QUIT_KEY] = true
	return stamped


func _write(stamped: Dictionary) -> bool:
	if not is_enabled():
		return false
	_last_written = stamped
	return _cache.store().write(_scope, _MARKER_KEY, stamped)


## Whether [param marker] describes a session that ended cleanly.
static func ended_cleanly(marker: Dictionary) -> bool:
	return bool(marker.get(_CLEAN_KEY, false))


## When the session in [param marker] ended, or "" for one that never did.
static func ended_at_of(marker: Dictionary) -> String:
	var value: Variant = marker.get(_ENDED_AT_KEY)
	return "" if value == null else str(value)


## Whether the launch that wrote [param marker] died rather than quit: a crash or
## an OS kill. A marker from before the launch kept one answers by its session.
static func launch_died(marker: Dictionary) -> bool:
	if marker.has(_LAUNCH_KEY):
		return not bool(marker.get(_QUIT_KEY, false))
	return not ended_cleanly(marker)


## When the launch in [param marker] was last known alive, or "" for a marker
## written before it was recorded.
static func alive_at_of(marker: Dictionary) -> String:
	var value: Variant = marker.get(_ALIVE_AT_KEY)
	return "" if value == null else str(value)


## The SDK version that ran the session in [param marker], or "" for a marker
## written before it was recorded.
static func sdk_version_of(marker: Dictionary) -> String:
	var value: Variant = marker.get(_SDK_VERSION_KEY)
	return "" if value == null else str(value)


## The game's version that ran the session in [param marker], or "" when the
## project names none or the marker was written before it was recorded.
static func app_version_of(marker: Dictionary) -> String:
	var value: Variant = marker.get(_APP_VERSION_KEY)
	return "" if value == null else str(value)


## How the launch in [param marker] ended.
##
## [constant CLASS_CLEAN], [constant CLASS_BACKGROUND_KILL] or
## [constant CLASS_ABNORMAL] — see [constant _STATE_KEY] for why the last two are
## not the same event.
static func classify(marker: Dictionary) -> String:
	if not launch_died(marker):
		return CLASS_CLEAN
	return CLASS_BACKGROUND_KILL if bool(marker.get(_STATE_KEY, false)) else CLASS_ABNORMAL


## Records whether the app is backgrounded, so a marker left behind can say which
## kind of death it was. Rewrites the live marker, since the state at the moment
## of death is the one that matters.
func note_backgrounded(is_backgrounded: bool) -> void:
	_backgrounded = is_backgrounded
	if (_armed or _launch_began) and not _quitting and is_enabled():
		var hit := _cache.store().read(_scope, _MARKER_KEY)
		if hit.found and typeof(hit.data) == TYPE_DICTIONARY:
			var marker: Dictionary = hit.data
			marker[_STATE_KEY] = is_backgrounded
			_last_written = marker
			_cache.store().write(_scope, _MARKER_KEY, marker)


## Clears the session from the marker: a session delivered, a consent withdrawal,
## or a game clearing its local data. A launch that began its marker keeps one with
## no session, until it quits.
func disarm() -> void:
	_armed = false
	_last_written = {}
	if not is_enabled():
		return
	if _launch_began and not _quitting:
		_write(_stamped({}))
	else:
		_cache.store().delete(_scope, _MARKER_KEY)


## Whether the marker is [param session_id]'s.
func holds(session_id: String) -> bool:
	return not session_id.is_empty() and str(_last_written.get("session_id", "")) == session_id


## Disarms only while the marker is still [param session_id]'s: the answer to
## one session's end can land after the next session has armed its own.
func disarm_for_session(session_id: String) -> void:
	if holds(session_id):
		disarm()


## The next session an ended launch left behind, or an empty dictionary when there
## are no more.
##
## [b]Answered once.[/b] Each marker was deleted from its ended launch's folder the
## moment it was read ([FlockAnalyticsLaunches]) and lives only here; this hands it
## out and forgets it, so reporting a crashed session twice — which would
## double-count it in the dashboard forever — cannot happen.
##
## [b]A marker written by this same process is answered as a clean end[/b], never
## a crash: it can only come from a launch this process let go of by
## re-initializing the SDK. That session did end — the re-initialize ended it —
## but nothing was sent for it on the way: the shutdown leaves the end in the
## marker for a later launch to deliver, and this launch is that later launch.
## Skipping it would leave the session open on the server for good.
func take_unreported() -> Dictionary:
	if _found_markers.is_empty():
		return {}
	var marker: Dictionary = _found_markers.pop_front()
	if int(marker.get(_RUN_KEY, -1)) == _run_id:
		marker[_CLEAN_KEY] = true
		marker[_QUIT_KEY] = true
	marker.erase(_RUN_KEY)
	return marker


## Whether a marker is armed for a live session right now.
func is_armed() -> bool:
	return _armed


