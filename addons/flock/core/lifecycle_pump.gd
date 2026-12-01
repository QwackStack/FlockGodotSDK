class_name FlockLifecyclePump
extends Node

## Watches the engine for foreground, background and quit, and ticks the clocks.
##
## [b]The impure half of the analytics surface, kept as thin as it can be.[/b]
## Everything this emits is a plain signal carrying a number someone else will
## interpret; the rules about what those numbers mean live in
## [FlockAnalyticsSession], which is pure and therefore testable in a headless
## suite that has no window, no focus and no quit. That split is the same one the
## editor tooling uses, and for the same reason: only the pure half can be
## covered by an assertion.
##
## [b]What actually fires, measured on 4.7.1 rather than read off the docs.[/b]
## A headless run delivers `ENTER_TREE`, `_process` and `_exit_tree` and nothing
## else — `WM_CLOSE_REQUEST` comes from a window manager, and the application
## focus and pause notifications come from a real window or a device, so none of
## them can occur in the test suite at all. That is why the transitions have
## `simulate_*` entry points: the suite drives the same three internal paths the
## notifications drive, because it has no way to raise the notifications
## themselves. `_exit_tree` is the one shutdown path that is guaranteed, which is
## why it is wired as well as the close request rather than instead of it.
##
## [b]A [Node], unavoidably.[/b] It needs [method Node._process] and
## [method Node._notification], neither of which a [RefCounted] gets. It is
## created and parented by [FlockClient], never by the provider — parenting
## during `_init` hangs this engine outright, which is a measured finding rather
## than a caution.

## A frame of foreground play. Never emitted while backgrounded.
signal ticked(delta: float)

## The heartbeat interval elapsed. [b]Carries no network obligation[/b] — see
## the note on [member heartbeat_interval_seconds].
signal heartbeat

## The buffer flush interval elapsed, so anything spooled may be drained.
signal flush_due

## The game was backgrounded.
signal paused

## The game returned to the foreground, after [param away_seconds] away.
signal resumed(away_seconds: float)

## The process is going away cleanly. Emitted at most once.
signal quitting

## The engine is crashing.
##
## [b]Deliberately NOT routed to [signal quitting][/b], and that distinction is
## the whole point of handling it. A clean quit disarms the crash marker, because
## the session ended properly and there is nothing to recover. Treating a crash
## as a quit would disarm the marker at exactly the moment it is about to become
## the only record that the session existed — turning the one notification that
## proves a crash into the thing that hides it.
signal crashed

## Seconds between heartbeats. Zero disables them.
##
## [b]A heartbeat makes no network call.[/b] It samples the frame rate, refreshes
## the crash marker and records a local event — all of which are disk or memory.
## Draining what has been recorded is [signal flush_due]'s job, on its own
## interval. Keeping the two apart is what makes "an idle game with an empty
## spool issues no requests" a claim a test can actually falsify; folded
## together, the heartbeat would quietly become a poll and nothing would notice.
var heartbeat_interval_seconds: float = 60.0

## Seconds between spool drains. Zero disables the timer, leaving drains to the
## other triggers (reconnect, sign-in, backgrounding).
var flush_interval_seconds: float = 10.0

var _heartbeat_elapsed: float = 0.0
var _flush_elapsed: float = 0.0

## Whether the game is currently backgrounded.
##
## [b]The repeat-state guard.[/b] This engine delivers more than one
## background-ish notification for a single backgrounding — a focus-out and an
## application-paused can both arrive — and a pump that believed each of them
## would double every pause count and restart the away-clock mid-absence.
var _backgrounded: bool = false

## When the current backgrounding began, in engine milliseconds.
var _away_since_ms: int = 0

## Quit is once-only: a close request, an explicit quit and tree teardown can all
## arrive for a single shutdown.
var _quit_reported: bool = false


func _ready() -> void:
	# Notifications only; nothing here draws or blocks.
	process_mode = Node.PROCESS_MODE_ALWAYS


func _process(delta: float) -> void:
	# Nothing accrues while backgrounded. A backgrounded game is not being
	# played, and this is the gate that makes that true for every clock at once
	# rather than leaving each consumer to remember it.
	if _backgrounded:
		return
	if delta <= 0.0 or not is_finite(delta):
		return

	ticked.emit(delta)

	if heartbeat_interval_seconds > 0.0:
		_heartbeat_elapsed += delta
		if _heartbeat_elapsed >= heartbeat_interval_seconds:
			_heartbeat_elapsed = 0.0
			heartbeat.emit()

	if flush_interval_seconds > 0.0:
		_flush_elapsed += delta
		if _flush_elapsed >= flush_interval_seconds:
			_flush_elapsed = 0.0
			flush_due.emit()


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_APPLICATION_FOCUS_OUT:
			_background()
		NOTIFICATION_APPLICATION_RESUMED, NOTIFICATION_APPLICATION_FOCUS_IN:
			_foreground()
		# Only when the engine quits on it: a game that turned these off may decline
		# the request and keep running, and its session with it.
		NOTIFICATION_WM_CLOSE_REQUEST:
			if get_tree().auto_accept_quit:
				_quit()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			if get_tree().quit_on_go_back:
				_quit()
		NOTIFICATION_PREDELETE:
			_quit()
		NOTIFICATION_CRASH:
			# Never _quit(): see the note on `crashed`.
			crashed.emit()


func _exit_tree() -> void:
	_quit()


## Whether the game is backgrounded right now.
func is_backgrounded() -> bool:
	return _backgrounded


## Drives the pump from a test, without a window to focus or a frame to render.
##
## The suite has no engine lifecycle at all, so the transitions this class exists
## to translate would otherwise be uncoverable. These are the same three entry
## points [method _notification] uses, named so a test reads as what it is
## simulating.
func simulate_background() -> void:
	_background()


func simulate_foreground() -> void:
	_foreground()


func simulate_quit() -> void:
	_quit()


func simulate_crash() -> void:
	crashed.emit()


# ── Internals ────────────────────────────────────────────────────────────────

func _background() -> void:
	if _backgrounded:
		return
	_backgrounded = true
	_away_since_ms = Time.get_ticks_msec()
	paused.emit()


func _foreground() -> void:
	if not _backgrounded:
		return
	_backgrounded = false
	var away := float(Time.get_ticks_msec() - _away_since_ms) / 1000.0
	_away_since_ms = 0
	resumed.emit(maxf(0.0, away))


func _quit() -> void:
	if _quit_reported:
		return
	_quit_reported = true
	quitting.emit()
