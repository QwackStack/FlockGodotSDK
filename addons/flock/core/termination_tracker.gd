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
## that goes wrong: on another engine "reported once only" was checked by
## building a second fixture over a [i]fresh temporary directory[/i], so it
## passed whether or not the marker was ever cleared — it was asserting that a
## brand-new store is empty. A genuine check has to reuse the same files, which
## is why [method take_unreported] both answers and erases in one call rather
## than leaving a caller to remember the second half.
##
## [b]State, not cache.[/b] A crashed session is not refetchable by definition.
##
## [b]Kept per game[/b] ([method FlockAnalyticsState.game_scope]): a marker is
## reported only by a launch of the game it was written by, because another
## game's backend has never seen that session or its player.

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
## as a crash inflates a game's crash rate with events nobody can act on. The
## canonical SDK draws the same line and calls the two `background_kill` and
## `abnormal`; without the distinction every backgrounded session on iOS reads as
## a failure.
const _STATE_KEY := "_flock_state"

## The session was killed while backgrounded — routine, not a fault.
const CLASS_BACKGROUND_KILL := "background_kill"

## The session died while in the foreground. A real crash.
const CLASS_ABNORMAL := "abnormal"

## The session ended properly and is merely being delivered late.
const CLASS_CLEAN := "clean"

var _backgrounded: bool = false

var _cache: FlockCache

## The game whose marker this is — [method FlockConfig.game_key]'s answer.
var _game_key: String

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


func _init(cache: FlockCache, game_key: String, run_id: int = OS.get_process_id()) -> void:
	_cache = cache
	_game_key = game_key
	_run_id = run_id


func is_enabled() -> bool:
	return _cache != null and _cache.is_enabled()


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
	var stamped := session_summary.duplicate()
	stamped[_RUN_KEY] = _run_id
	stamped[_STATE_KEY] = _backgrounded
	return _cache.store().write(_scope(), _MARKER_KEY, stamped)


## Refreshes the armed marker with the session's current state.
##
## Called on the heartbeat, so a crash loses at most one interval of play rather
## than the whole session. Does nothing when nothing is armed — refreshing a
## marker that was never armed would manufacture a crash report for a session
## that is ending cleanly.
func refresh(session_summary: Dictionary) -> bool:
	if not _armed or not is_enabled():
		return false
	var stamped := session_summary.duplicate()
	stamped[_RUN_KEY] = _run_id
	return _cache.store().write(_scope(), _MARKER_KEY, stamped)


## Records a session that ended properly but could not be sent before the process
## went away. Left on disk for the next launch, rather than cleared.
func mark_ended(session_summary: Dictionary) -> bool:
	if not is_enabled():
		return false
	_armed = false
	var stamped := session_summary.duplicate()
	stamped[_RUN_KEY] = _run_id
	stamped[_CLEAN_KEY] = true
	stamped[_STATE_KEY] = _backgrounded
	return _cache.store().write(_scope(), _MARKER_KEY, stamped)


## Whether [param marker] describes a session that ended cleanly.
static func ended_cleanly(marker: Dictionary) -> bool:
	return bool(marker.get(_CLEAN_KEY, false))


## How the session in [param marker] ended.
##
## [constant CLASS_CLEAN], [constant CLASS_BACKGROUND_KILL] or
## [constant CLASS_ABNORMAL] — see [constant _STATE_KEY] for why the last two are
## not the same event.
static func classify(marker: Dictionary) -> String:
	if ended_cleanly(marker):
		return CLASS_CLEAN
	return CLASS_BACKGROUND_KILL if bool(marker.get(_STATE_KEY, false)) else CLASS_ABNORMAL


## Records whether the app is backgrounded, so a marker left behind can say which
## kind of death it was. Rewrites the live marker, since the state at the moment
## of death is the one that matters.
func note_backgrounded(is_backgrounded: bool) -> void:
	_backgrounded = is_backgrounded
	if _armed and is_enabled():
		var hit := _cache.store().read(_scope(), _MARKER_KEY)
		if hit.found and typeof(hit.data) == TYPE_DICTIONARY:
			var marker: Dictionary = hit.data
			marker[_STATE_KEY] = is_backgrounded
			_cache.store().write(_scope(), _MARKER_KEY, marker)


## Clears the marker outright. Used where there is genuinely nothing to report —
## a consent withdrawal, or a game clearing its local data.
func disarm() -> void:
	_armed = false
	if is_enabled():
		_cache.store().delete(_scope(), _MARKER_KEY)


## The session left behind by a previous launch, or an empty dictionary.
##
## [b]Erases the marker as it answers.[/b] Reporting a crashed session twice
## would double-count it in the dashboard forever, and a caller that has to
## remember a separate clear is a caller that will not. Never answers this
## process's own armed marker: only a marker found before arming can belong to a
## previous run, which is why the provider calls this first.
func take_unreported() -> Dictionary:
	if not is_enabled() or _armed:
		return {}
	var hit := _cache.store().read(_scope(), _MARKER_KEY)
	if not hit.found or typeof(hit.data) != TYPE_DICTIONARY:
		_cache.store().delete(_scope(), _MARKER_KEY)
		return {}
	var marker: Dictionary = hit.data
	# Left alone rather than erased: it belongs to a session still running in
	# this process, and deleting it would lose the crash report it exists to be.
	if int(marker.get(_RUN_KEY, -1)) == _run_id:
		return {}
	_cache.store().delete(_scope(), _MARKER_KEY)
	marker.erase(_RUN_KEY)
	return marker


## The bookkeeping keys, so a caller can strip them without knowing their names.
static func bookkeeping_keys() -> Array[String]:
	return [_RUN_KEY, _CLEAN_KEY, _STATE_KEY]


## Whether a marker is armed for a live session right now.
func is_armed() -> bool:
	return _armed


func _scope() -> String:
	return FlockAnalyticsState.game_scope(_game_key)
