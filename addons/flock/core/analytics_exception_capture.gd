class_name FlockExceptionCapture
extends RefCounted

## Hears the engine's errors on every thread and turns them into exception reports on the main thread.
##
## [codeblock]
## var capture := FlockExceptionCapture.new(60.0)
## capture.start()                                   # false on an engine without Logger (before 4.5)
## # every frame, on the main thread:
## for report in capture.take_reports(now_seconds):
##     send(report)
## var held_back := capture.take_held_back_count(now_seconds)
## # at shutdown: capture.stop(), then both takes again with quitting = true
## [/codeblock]
##
## [b]Two halves, like the session accounting.[/b] [method hear_error] runs on whichever thread raised
## the error and only keeps it, cut to size, on a list behind a mutex. Everything else, the repeat rule
## and the limits, runs in [method take_reports] on the main thread, with the time passed in, so every
## rule here is a function the headless suite can call directly.
##
## [b]Godot 4.5 added the Logger class this listens through; 4.4 has none.[/b] A script that extends
## Logger fails to parse on 4.4, and an engine scanning its project parses every `.gd` file, so a
## listener in its own file would print a parse error into every 4.4 project that installs the addon
## (measured on 4.4.1, 2026-12-02). The listener is therefore compiled from [constant LISTENER_SOURCE]
## when [method start] runs, and only once the engine has the class.

## Beyond this many errors waiting for the main thread, new ones are counted as lost, not kept.
const MOST_WAITING := 256

## A kept message is cut to this many characters, so what waits is bounded in memory as well as in number.
const MOST_MESSAGE_CHARACTERS := 4096

## A kept stack trace is cut to this many characters.
const MOST_STACK_TRACE_CHARACTERS := 8192

## How many different faults one launch reports; past it, new faults are only counted as held back.
const MOST_DIFFERENT_FAULTS_PER_LAUNCH := 100

## The held-back count is reported at most this often, and whatever is left when quitting.
const HELD_BACK_REPORT_INTERVAL_SECONDS := 60.0

## What `exception_source` says in a report: an error the engine or a `push_error` raised, or a
## script's own runtime error.
const SOURCE_ENGINE_ERROR := "engine_error"
const SOURCE_SCRIPT_ERROR := "script_error"

## Logger's error types, by number: this file must also load on an engine without Logger, so it
## cannot name `Logger.ERROR_TYPE_ERROR`. The suite checks the numbers against the engine's.
const ERROR_TYPE_ERROR := 0
const ERROR_TYPE_WARNING := 1
const ERROR_TYPE_SCRIPT := 2
const ERROR_TYPE_SHADER := 3

## The SDK's own messages start with this, and reporting them would report the SDK to itself.
const OWN_MESSAGE_PREFIX := "[Flock]"

## An error whose newest script frame is in this folder was raised by the SDK, not the game.
const OWN_FOLDER := "res://addons/flock/"

## Frames in a fault's key: enough to tell two call sites with one message apart, few enough not to
## split one bug in two.
const FRAMES_IN_KEY := 2

## The listener, compiled by [method start] on an engine that has Logger. It holds the capture weakly,
## so dropping the capture frees it, and freeing it stops the listening.
const LISTENER_SOURCE := """extends Logger

var capture: WeakRef


func _log_error(function: String, file: String, line: int, code: String, rationale: String,
		_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	var to_capture: Object = capture.get_ref() if capture != null else null
	if to_capture != null:
		to_capture.hear_error(function, file, line, code, rationale, error_type, script_backtraces)
"""

## A run of digits, or a `0x` value with its hex digits, so "Enemy 12 at 0x7f" and "Enemy 13 at 0x3a"
## are one fault.
static var _numbers := RegEx.create_from_string("0[xX][0-9a-fA-F]*|[0-9]+")

var _repeat_window_seconds: float
var _listener: Object = null

# Shared with the threads that raise errors, behind the mutex.
var _mutex := Mutex.new()
var _waiting: Array[Dictionary] = []
var _lost: int = 0
## The threads inside [method hear_error] right now: anything it calls that logs an error comes back
## in on the same thread, and is ignored rather than heard again.
var _threads_inside := {}

# Main thread only, from here down.
## Fault key to {"first", "opened_at", "repeats"}: the windows in which repeats are counted, not sent.
var _open_windows := {}
var _faults_reported := {}
var _held_back: int = 0
## Counts [method forget_what_was_heard], so an error another thread was still keeping meanwhile is dropped.
var _times_forgotten: int = 0
var _held_back_reported_at: float = -INF


## A window of 0 or less reports every occurrence; the limit on different faults still holds.
func _init(repeat_window_seconds: float = 60.0) -> void:
	_repeat_window_seconds = maxf(0.0, repeat_window_seconds)


func _notification(what: int) -> void:
	# Not stop(): this engine cannot call a method on an object being freed (measured on 4.7.1).
	if what == NOTIFICATION_PREDELETE and _listener != null:
		OS.call("remove_logger", _listener)


## Whether this engine can tell the SDK about its errors: Logger arrived in Godot 4.5.
static func is_available() -> bool:
	return ClassDB.class_exists("Logger")


## Starts listening, answering whether it is. False on an engine without Logger. A second call does
## nothing. Main thread.
func start() -> bool:
	if _listener != null:
		return true
	if not is_available():
		return false
	var script := GDScript.new()
	script.source_code = LISTENER_SOURCE
	if script.reload() != OK:
		return false
	_listener = script.new()
	_listener.capture = weakref(self)
	# Called by name: 4.4's OS has no add_logger, and the file must still load there.
	OS.call("add_logger", _listener)
	return true


## Stops listening; what is waiting stays to be taken. Main thread.
func stop() -> void:
	if _listener == null:
		return
	OS.call("remove_logger", _listener)
	_listener = null


func is_listening() -> bool:
	return _listener != null


func repeat_window_seconds() -> float:
	return _repeat_window_seconds


## Keeps one error, on the thread that raised it. The listener's call; the suite calls it directly.
##
## [param script_backtraces] holds the engine's `ScriptBacktrace` objects (untyped, as 4.4 has no such
## class). Warnings, the SDK's own messages and an error raised while this one is being kept are not
## kept.
func hear_error(function: String, file: String, line: int, code: String, rationale: String,
		error_type: int, script_backtraces: Array) -> void:
	if error_type != ERROR_TYPE_ERROR and error_type != ERROR_TYPE_SCRIPT and error_type != ERROR_TYPE_SHADER:
		return
	if code.begins_with(OWN_MESSAGE_PREFIX) or rationale.begins_with(OWN_MESSAGE_PREFIX):
		return
	var thread := OS.get_thread_caller_id()
	_mutex.lock()
	var already_inside := _threads_inside.has(thread)
	_threads_inside[thread] = true
	var times_forgotten := _times_forgotten
	_mutex.unlock()
	if already_inside:
		return
	if _raised_by_this_sdk(script_backtraces):
		_mutex.lock()
		_threads_inside.erase(thread)
		_mutex.unlock()
		return

	# The engine's own failures carry the failed condition as the code and the reason as the rationale.
	var entry := {
		"message": _cut(code if rationale.is_empty() else rationale, MOST_MESSAGE_CHARACTERS),
		"error_message": _cut(code, MOST_MESSAGE_CHARACTERS),
		"stack_trace": _cut(_stack_trace_of(script_backtraces), MOST_STACK_TRACE_CHARACTERS),
		"source": SOURCE_SCRIPT_ERROR if error_type == ERROR_TYPE_SCRIPT else SOURCE_ENGINE_ERROR,
		"file": file,
		"line": line,
		"function": function,
	}

	_mutex.lock()
	if times_forgotten != _times_forgotten:
		pass
	elif _waiting.size() < MOST_WAITING:
		_waiting.append(entry)
	else:
		_lost += 1
	_threads_inside.erase(thread)
	_mutex.unlock()


## The reports to send now, oldest first. Main thread, every frame, with the time in seconds.
##
## The first occurrence of a fault is reported at once. Its repeats inside the window are counted and
## reported once, as a summary, when the window closes; [param quitting] closes every window, since no
## later take will. Each report is:
## [codeblock]
## {
##     "message": String, "error_message": String, "stack_trace": String,  # "" when it has no frames
##     "extra_data": {
##         "exception_source": "engine_error" or "script_error",
##         "file": String, "line": int, "function": String,
##         "repeat_count": int, "repeat_window_seconds": float,         # a summary only
##     },
## }
## [/codeblock]
func take_reports(now_seconds: float, quitting: bool = false) -> Array[Dictionary]:
	var reports: Array[Dictionary] = []
	_mutex.lock()
	var taken := _waiting
	if not taken.is_empty():
		_waiting = []
	_mutex.unlock()
	# Called every frame: nothing heard and nothing counting allocates nothing more.
	if taken.is_empty() and _open_windows.is_empty():
		return reports

	for entry in taken:
		var key := _fault_key(entry)
		var window: Dictionary = _open_windows.get(key, {})
		if not window.is_empty():
			if now_seconds - float(window["opened_at"]) < _repeat_window_seconds:
				window["repeats"] += 1
				continue
			# Closed before a take reached it: its repeats still happened.
			if window["repeats"] > 0:
				reports.append(_report(window["first"], window["repeats"]))
			_open_windows.erase(key)
		if not _faults_reported.has(key):
			if _faults_reported.size() >= MOST_DIFFERENT_FAULTS_PER_LAUNCH:
				_held_back += 1
				continue
			_faults_reported[key] = true
		if _repeat_window_seconds > 0.0:
			_open_windows[key] = {"first": entry, "opened_at": now_seconds, "repeats": 0}
		reports.append(_report(entry, 0))

	for key in _open_windows.keys():
		var window: Dictionary = _open_windows[key]
		if quitting or now_seconds - float(window["opened_at"]) >= _repeat_window_seconds:
			if window["repeats"] > 0:
				reports.append(_report(window["first"], window["repeats"]))
			_open_windows.erase(key)
	return reports


## How many faults went unreported since the last answer: past the launch's limit of different faults,
## or lost to a full waiting list. 0 until a report is due, at most once per
## [constant HELD_BACK_REPORT_INTERVAL_SECONDS], and at once when [param quitting]. Main thread.
func take_held_back_count(now_seconds: float, quitting: bool = false) -> int:
	_mutex.lock()
	_held_back += _lost
	_lost = 0
	_mutex.unlock()
	if _held_back == 0:
		return 0
	if not quitting and now_seconds - _held_back_reported_at < HELD_BACK_REPORT_INTERVAL_SECONDS:
		return 0
	_held_back_reported_at = now_seconds
	var count := _held_back
	_held_back = 0
	return count


## Forgets every error heard so far: the waiting ones, the repeats being counted and which faults were
## reported. An error raised again after this is a new one. Main thread.
func forget_what_was_heard() -> void:
	_mutex.lock()
	_waiting = []
	_lost = 0
	_times_forgotten += 1
	_mutex.unlock()
	_open_windows.clear()
	_faults_reported.clear()
	_held_back = 0


# ── Internals ────────────────────────────────────────────────────────────────

func _report(entry: Dictionary, repeats: int) -> Dictionary:
	var extra := {
		"exception_source": entry["source"],
		"file": entry["file"],
		"line": entry["line"],
		"function": entry["function"],
	}
	if repeats > 0:
		extra["repeat_count"] = repeats
		extra["repeat_window_seconds"] = _repeat_window_seconds
	return {
		"message": entry["message"],
		"error_message": entry["error_message"],
		"stack_trace": entry["stack_trace"],
		"extra_data": extra,
	}


## The message with its numbers collapsed, then the first frames, or the file and function when the
## error came with no frames.
static func _fault_key(entry: Dictionary) -> String:
	var key := _numbers.sub(str(entry["message"]), "#", true) + "\n"
	var stack_trace := str(entry["stack_trace"])
	if stack_trace.is_empty():
		return key + "%s in %s" % [entry["file"], entry["function"]]
	return key + "\n".join(stack_trace.split("\n", false).slice(0, FRAMES_IN_KEY))


## Every frame of every language's backtrace, newest first, as `file:line in function()`.
## Whether the newest script frame, in the first backtrace that has one, is the SDK's.
static func _raised_by_this_sdk(script_backtraces: Array) -> bool:
	for backtrace in script_backtraces:
		if backtrace != null and backtrace.get_frame_count() > 0:
			return str(backtrace.get_frame_file(0)).begins_with(OWN_FOLDER)
	return false


static func _stack_trace_of(script_backtraces: Array) -> String:
	var lines := PackedStringArray()
	for backtrace in script_backtraces:
		if backtrace == null:
			continue
		for index in backtrace.get_frame_count():
			lines.append("%s:%d in %s()" % [
				backtrace.get_frame_file(index),
				backtrace.get_frame_line(index),
				backtrace.get_frame_function(index)])
	return "\n".join(lines)


## Cut with its full length noted, so a reader knows the text is not whole.
static func _cut(text: String, most_characters: int) -> String:
	if text.length() <= most_characters:
		return text
	return text.left(most_characters) + " [cut from %d characters]" % [text.length()]
