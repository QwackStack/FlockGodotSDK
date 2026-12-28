extends RefCounted

## Automatic exception capture: the engine's errors, kept on any thread, reported on the main thread.
##
## Every rule is driven through [method FlockExceptionCapture.hear_error] with the time passed in, so a
## window closes without waiting for it. Each rule has its counter-case: the case a wrong
## implementation would also pass is paired with the one it would fail. The last section is the real
## engine: an actual error reaching the capture through the engine's Logger (Godot 4.5 and later), or
## the unavailable answer on an engine without it.

## One script frame, as a `ScriptBacktrace` hands it over.
class FakeBacktrace extends RefCounted:
	var frames: Array = []
	## Called when the capture reads the frames, to raise an error from inside the capture.
	var while_read := Callable()

	func _init(frame_list: Array) -> void:
		frames = frame_list

	func get_frame_count() -> int:
		if while_read.is_valid():
			while_read.call()
		return frames.size()

	func get_frame_file(index: int) -> String:
		return frames[index][0]

	func get_frame_line(index: int) -> int:
		return frames[index][1]

	func get_frame_function(index: int) -> String:
		return frames[index][2]


const ERROR := FlockExceptionCapture.ERROR_TYPE_ERROR
const WARNING := FlockExceptionCapture.ERROR_TYPE_WARNING
const SCRIPT := FlockExceptionCapture.ERROR_TYPE_SCRIPT
const SHADER := FlockExceptionCapture.ERROR_TYPE_SHADER


func run(t) -> void:
	t.section("Exception capture")
	_kept_and_ignored(t)
	_report_shape(t)
	_repeat_rule(t)
	_fault_key(t)
	_limits(t)
	_held_back_timing(t)
	_forgetting(t)
	_threads(t)
	_real_engine(t)


## Hears one error with no frames unless [param backtraces] gives some.
static func _hear(capture: FlockExceptionCapture, message: String, function := "on_hit",
		backtraces: Array = [], error_type := ERROR, rationale := "") -> void:
	capture.hear_error(function, "res://game.gd", 7, message, rationale, error_type, backtraces)


static func _messages(reports: Array[Dictionary]) -> Array:
	return reports.map(func(report: Dictionary) -> String: return report["message"])


# ── What is kept ─────────────────────────────────────────────────────────────

func _kept_and_ignored(t) -> void:
	t.test("errors, script errors and shader errors are kept; warnings are not")
	var types := FlockExceptionCapture.new(0.0)
	_hear(types, "an error", "a", [], ERROR)
	_hear(types, "a warning", "b", [], WARNING)
	_hear(types, "a script error", "c", [], SCRIPT)
	_hear(types, "a shader error", "d", [], SHADER)
	_hear(types, "a type the engine adds later", "e", [], 4)
	t.equal(_messages(types.take_reports(0.0)), ["an error", "a script error", "a shader error"],
		"a warning, or a type this capture does not know, is not an error")

	t.test("the error types are the engine's numbers")
	if ClassDB.class_exists("Logger"):
		var ours := {"ERROR_TYPE_ERROR": ERROR, "ERROR_TYPE_WARNING": WARNING,
			"ERROR_TYPE_SCRIPT": SCRIPT, "ERROR_TYPE_SHADER": SHADER}
		for name in ours:
			t.equal(ours[name], ClassDB.class_get_integer_constant("Logger", name), name)

	t.test("the SDK's own messages are not the game's")
	var own := FlockExceptionCapture.new(0.0)
	_hear(own, "[Flock] analytics: an event could not be sent")
	_hear(own, "Condition \"x\" is true.", "f", [], ERROR, "[Flock] a reason of the SDK's")
	_hear(own, "A message naming [Flock] later on")
	_hear(own, "Flock without the brackets")
	t.equal(_messages(own.take_reports(0.0)), ["A message naming [Flock] later on", "Flock without the brackets"],
		"only a message that starts with [Flock] is the SDK's")
	_hear(own, "raised inside the SDK", "f", [FakeBacktrace.new([
		["res://addons/flock/core/http_client.gd", 40, "_send"], ["res://game.gd", 3, "on_hit"]])])
	_hear(own, "raised by the game through the SDK", "f", [FakeBacktrace.new([
		["res://game.gd", 3, "on_hit"], ["res://addons/flock/core/http_client.gd", 40, "_send"]])])
	t.equal(_messages(own.take_reports(0.0)), ["raised by the game through the SDK"],
		"an error whose newest frame is the SDK's is not the game's; the counter-case: one whose newest frame is the game's is")

	t.test("an error raised while one is being kept is not heard again")
	# The engine logs any error the capture causes, and that error comes straight back in on the same
	# thread. Heard, it would loop.
	var inside := FlockExceptionCapture.new(0.0)
	var raising := FakeBacktrace.new([["res://game.gd", 3, "on_hit"]])
	raising.while_read = func() -> void: _hear(inside, "raised while keeping", "inner")
	_hear(inside, "the game's error", "outer", [raising])
	t.equal(_messages(inside.take_reports(0.0)), ["the game's error"], "the inner error is ignored")

	t.test("once an error is kept, the next one on that thread is heard")
	raising.while_read = Callable()
	_hear(inside, "the next error", "next")
	t.equal(_messages(inside.take_reports(0.0)), ["the next error"],
		"the thread must not stay ignored after the first error")


# ── The report ───────────────────────────────────────────────────────────────

func _report_shape(t) -> void:
	t.test("a report carries what log_exception needs")
	var capture := FlockExceptionCapture.new(60.0)
	var gdscript := FakeBacktrace.new([["res://enemy.gd", 12, "take_damage"], ["res://level.gd", 40, "_process"]])
	var csharp := FakeBacktrace.new([["res://Boss.cs", 5, "Roar"]])
	capture.hear_error("get_pixel", "core/io/image.cpp", 3689, "Condition \"p_x < 0\" is true.",
		"Index out of bounds.", ERROR, [gdscript, FakeBacktrace.new([]), csharp])
	var reports := capture.take_reports(0.0)
	t.equal(reports.size(), 1, "one report")
	if reports.size() != 1:
		return
	t.equal(reports[0], {
		"message": "Index out of bounds.",
		"error_message": "Condition \"p_x < 0\" is true.",
		"stack_trace": "res://enemy.gd:12 in take_damage()\nres://level.gd:40 in _process()\nres://Boss.cs:5 in Roar()",
		"extra_data": {
			"exception_source": "engine_error",
			"file": "core/io/image.cpp",
			"line": 3689,
			"function": "get_pixel",
		},
	}, "the reason is the message, the failed condition the error message, every language's frames the trace")

	t.test("with no reason, the code is the message; with no frames, the trace is empty")
	_hear(capture, "Invalid access to property 'hp'.", "on_hit", [], SCRIPT)
	var script_error := capture.take_reports(0.0)
	t.equal(script_error.size(), 1, "one report")
	if script_error.size() == 1:
		t.equal(script_error[0]["message"], "Invalid access to property 'hp'.", "the code is the message")
		t.equal(script_error[0]["error_message"], "Invalid access to property 'hp'.", "and the error message")
		t.equal(script_error[0]["stack_trace"], "", "no frames, no trace")
		t.equal(script_error[0]["extra_data"]["exception_source"], "script_error", "a script's runtime error")

	t.test("a shader error is an engine error")
	_hear(capture, "Shader compilation failed.", "compile", [], SHADER)
	var shader := capture.take_reports(0.0)
	t.equal(shader[0]["extra_data"]["exception_source"] if shader.size() == 1 else "", "engine_error")

	t.test("a message and a trace over their limits are cut, with their length noted")
	var long_message := "m".repeat(FlockExceptionCapture.MOST_MESSAGE_CHARACTERS + 1)
	var long_frame := "f".repeat(FlockExceptionCapture.MOST_STACK_TRACE_CHARACTERS)
	var cut := FlockExceptionCapture.new(0.0)
	_hear(cut, long_message, "cut", [FakeBacktrace.new([[long_frame, 1, "g"]])])
	var cut_reports := cut.take_reports(0.0)
	var long_trace := long_frame + ":1 in g()"
	if cut_reports.size() == 1:
		t.equal(cut_reports[0]["message"], "m".repeat(FlockExceptionCapture.MOST_MESSAGE_CHARACTERS)
			+ " [cut from %d characters]" % [long_message.length()], "the message")
		t.equal(cut_reports[0]["error_message"], cut_reports[0]["message"], "the error message")
		t.equal(cut_reports[0]["stack_trace"], long_trace.left(FlockExceptionCapture.MOST_STACK_TRACE_CHARACTERS)
			+ " [cut from %d characters]" % [long_trace.length()], "the trace")
	else:
		t.check(false, "expected one report, got %d" % [cut_reports.size()])

	t.test("a message and a trace at their limits are kept whole")
	var full_message := "m".repeat(FlockExceptionCapture.MOST_MESSAGE_CHARACTERS)
	var full_frame := "f".repeat(FlockExceptionCapture.MOST_STACK_TRACE_CHARACTERS - ":1 in g()".length())
	_hear(cut, full_message, "whole", [FakeBacktrace.new([[full_frame, 1, "g"]])])
	var whole := cut.take_reports(0.0)
	if whole.size() == 1:
		t.equal(whole[0]["message"], full_message, "the message")
		t.equal(whole[0]["stack_trace"], full_frame + ":1 in g()", "the trace")
	else:
		t.check(false, "expected one report, got %d" % [whole.size()])


# ── The repeat rule ──────────────────────────────────────────────────────────

func _repeat_rule(t) -> void:
	t.test("the first occurrence of a fault is reported at once")
	var capture := FlockExceptionCapture.new(60.0)
	for i in 4:
		_hear(capture, "Enemy has no target")
	var first := capture.take_reports(100.0)
	t.equal(_messages(first), ["Enemy has no target"], "one report, not four")
	t.check(first.size() == 1 and not first[0]["extra_data"].has("repeat_count"),
		"the first report is not a summary")

	t.test("repeats inside the window are counted, not sent")
	_hear(capture, "Enemy has no target")
	t.equal(capture.take_reports(130.0).size(), 0, "a repeat 30 s in is counted")
	t.equal(capture.take_reports(159.9).size(), 0, "nothing goes before the window closes")

	t.test("when the window closes, the repeats go as one summary")
	var summary := capture.take_reports(160.0)
	t.equal(summary.size(), 1, "one summary")
	if summary.size() == 1:
		t.equal(summary[0]["message"], "Enemy has no target", "the first occurrence's message")
		t.equal(summary[0]["extra_data"]["repeat_count"], 4, "the occurrences after the first: three, then one")
		t.equal(summary[0]["extra_data"]["repeat_window_seconds"], 60.0, "the window")
	t.equal(capture.take_reports(500.0).size(), 0, "a closed window is summarised once")

	t.test("after the window, the fault is reported at once again")
	_hear(capture, "Enemy has no target")
	t.equal(_messages(capture.take_reports(600.0)), ["Enemy has no target"], "a new window opens")
	t.equal(capture.take_reports(700.0).size(), 0, "a window with no repeats closes with no summary")

	t.test("a window that closed before a take reached it still sends its repeats")
	var late := FlockExceptionCapture.new(60.0)
	_hear(late, "Late fault")
	late.take_reports(0.0)
	_hear(late, "Late fault")
	late.take_reports(10.0)
	_hear(late, "Late fault")
	var after_gap := late.take_reports(90.0)
	t.equal(after_gap.size(), 2, "the old window's summary and the new first report")
	if after_gap.size() == 2:
		t.equal(after_gap[0]["extra_data"].get("repeat_count"), 1, "the summary of the repeat at 10 s")
		t.check(not after_gap[1]["extra_data"].has("repeat_count"), "then the new occurrence, at once")

	t.test("quitting closes every window")
	var quitting := FlockExceptionCapture.new(60.0)
	_hear(quitting, "Fault at quit")
	_hear(quitting, "Fault at quit")
	quitting.take_reports(0.0)
	t.equal(quitting.take_reports(1.0).size(), 0, "not yet without quitting")
	var at_quit := quitting.take_reports(1.0, true)
	t.equal(at_quit.size(), 1, "the open window's summary goes at quit")
	t.equal(at_quit[0]["extra_data"].get("repeat_count") if at_quit.size() == 1 else -1, 1)

	t.test("a window of 0 reports every occurrence")
	for window in [0.0, -5.0]:
		var each := FlockExceptionCapture.new(window)
		for i in 3:
			_hear(each, "Every time")
		var all := each.take_reports(0.0)
		t.equal(all.size(), 3, "window %s: each occurrence" % [window])
		t.check(all.all(func(report: Dictionary) -> bool: return not report["extra_data"].has("repeat_count")),
			"window %s: none is a summary" % [window])
		t.equal(each.repeat_window_seconds(), 0.0, "window %s is read as 0" % [window])


# ── One fault ────────────────────────────────────────────────────────────────

func _fault_key(t) -> void:
	t.test("numbers and 0x values in the message do not make a new fault")
	var capture := FlockExceptionCapture.new(60.0)
	_hear(capture, "Enemy 12 at 0x7f00a1 hit 3 times")
	_hear(capture, "Enemy 4051 at 0X3AbC hit 77 times")
	t.equal(_messages(capture.take_reports(0.0)), ["Enemy 12 at 0x7f00a1 hit 3 times"],
		"one fault; the second is a repeat")

	t.test("a different word in the message is a different fault")
	_hear(capture, "Enemy A hit")
	_hear(capture, "Enemy B hit")
	t.equal(_messages(capture.take_reports(0.0)), ["Enemy A hit", "Enemy B hit"])

	t.test("with no frames, the function and file tell one message apart")
	_hear(capture, "No target", "on_hit")
	_hear(capture, "No target", "on_spawn")
	capture.hear_error("on_hit", "res://other.gd", 7, "No target", "", ERROR, [])
	t.equal(capture.take_reports(0.0).size(), 3, "three places, three faults")

	t.test("with frames, the first two frames tell one message apart")
	var a := FakeBacktrace.new([["res://enemy.gd", 3, "aim"], ["res://enemy.gd", 9, "think"], ["res://x.gd", 1, "a"]])
	var a_called_elsewhere := FakeBacktrace.new([["res://enemy.gd", 3, "aim"], ["res://boss.gd", 2, "think"]])
	var a_deeper_differs := FakeBacktrace.new([["res://enemy.gd", 3, "aim"], ["res://enemy.gd", 9, "think"], ["res://y.gd", 5, "b"]])
	_hear(capture, "Aim failed", "f", [a])
	_hear(capture, "Aim failed", "f", [a_called_elsewhere])
	_hear(capture, "Aim failed", "another function", [a_deeper_differs])
	var framed := capture.take_reports(0.0)
	t.equal(framed.size(), 2, "the second frame differs: a new fault; only the third differs: the same one")
	if framed.size() == 2:
		t.check(framed[1]["stack_trace"].contains("boss.gd"), "the one called from elsewhere is the new fault")


# ── Limits ───────────────────────────────────────────────────────────────────

func _limits(t) -> void:
	t.test("past 256 waiting, errors are counted as lost and reported as held back")
	var full := FlockExceptionCapture.new(0.0)
	for i in FlockExceptionCapture.MOST_WAITING + 44:
		_hear(full, "Storm")
	t.equal(full.take_reports(0.0).size(), FlockExceptionCapture.MOST_WAITING, "256 kept")
	t.equal(full.take_held_back_count(0.0), 44, "the rest counted")
	for i in FlockExceptionCapture.MOST_WAITING:
		_hear(full, "Storm")
	t.equal(full.take_reports(0.0).size(), FlockExceptionCapture.MOST_WAITING,
		"a take empties the list, so the next 256 are kept")
	t.equal(full.take_held_back_count(999.0), 0, "exactly 256: none lost")

	t.test("past 100 different faults a launch, new ones are counted as held back")
	var many := FlockExceptionCapture.new(0.0)
	for i in FlockExceptionCapture.MOST_DIFFERENT_FAULTS_PER_LAUNCH:
		_hear(many, "Fault", "function_%d" % [i])
	t.equal(many.take_reports(0.0).size(), 100, "100 different faults are reported")
	t.equal(many.take_held_back_count(0.0), 0, "exactly 100: none held back")
	for i in 5:
		_hear(many, "Fault", "one_too_many_%d" % [i])
	_hear(many, "Fault", "function_0")
	t.equal(_messages(many.take_reports(10.0)).size(), 1, "a fault already reported still is; a new one is not")
	t.equal(many.take_held_back_count(10.0), 5, "the five new faults are held back")


func _forgetting(t) -> void:
	t.test("what was heard is forgotten: waiting, counted as repeats, or held back")
	for forget in [true, false]:
		var capture := FlockExceptionCapture.new(60.0)
		_hear(capture, "Repeated")
		capture.take_reports(0.0)
		_hear(capture, "Repeated")
		capture.take_reports(1.0)
		_hear(capture, "Waiting")
		if forget:
			capture.forget_what_was_heard()
		t.equal(_messages(capture.take_reports(2.0, true)), [] if forget else ["Waiting", "Repeated"], str(forget))

		var full := FlockExceptionCapture.new(0.0)
		for i in FlockExceptionCapture.MOST_DIFFERENT_FAULTS_PER_LAUNCH + 1:
			_hear(full, "Fault", "function_%d" % [i])
		full.take_reports(0.0)
		for i in FlockExceptionCapture.MOST_WAITING + 2:
			_hear(full, "Storm")
		if forget:
			full.forget_what_was_heard()
		t.equal(full.take_held_back_count(0.0, true), 0 if forget else 3)
		_hear(full, "Fault", "one more")
		t.equal(full.take_reports(1.0).size(), 1 if forget else 0, "only a forgotten list has room for a new fault")

	t.test("an error still being kept on another thread when everything is forgotten is dropped")
	var racing := FlockExceptionCapture.new(60.0)
	var being_kept := FakeBacktrace.new([["res://game.gd", 3, "on_hit"]])
	being_kept.while_read = racing.forget_what_was_heard
	_hear(racing, "Raised before", "f", [being_kept])
	t.equal(racing.take_reports(0.0).size(), 0)
	_hear(racing, "Raised after")
	t.equal(_messages(racing.take_reports(0.0)), ["Raised after"], "the counter-case")


func _held_back_timing(t) -> void:
	t.test("the held-back count goes at once, then at most once a minute")
	var capture := FlockExceptionCapture.new(0.0)
	for i in FlockExceptionCapture.MOST_DIFFERENT_FAULTS_PER_LAUNCH + 1:
		_hear(capture, "Fault", "function_%d" % [i])
	capture.take_reports(5.0)
	t.equal(capture.take_held_back_count(5.0), 1, "the first held-back fault is said at once")
	for i in 5:
		_hear(capture, "Fault", "later_%d" % [i])
	capture.take_reports(30.0)
	t.equal(capture.take_held_back_count(30.0), 0, "not again within the minute")
	t.equal(capture.take_held_back_count(64.9), 0, "still within it")
	t.equal(capture.take_held_back_count(65.0), 5, "a minute later, the five since")

	t.test("quitting says the held-back count at once")
	_hear(capture, "Fault", "at_quit")
	capture.take_reports(70.0)
	t.equal(capture.take_held_back_count(70.0), 0, "within the minute")
	t.equal(capture.take_held_back_count(70.0, true), 1, "but quitting does not wait")
	t.equal(capture.take_held_back_count(70.0, true), 0, "and nothing held back is nothing to say")


# ── Threads ──────────────────────────────────────────────────────────────────

func _threads(t) -> void:
	t.test("errors heard on other threads are taken on the main thread")
	var capture := FlockExceptionCapture.new(0.0)
	var workers: Array[Thread] = []
	for w in 4:
		var worker := Thread.new()
		worker.start(func() -> void:
			for i in 100:
				_hear(capture, "From a worker", "work_%d" % [w]))
		workers.append(worker)
	for worker in workers:
		worker.wait_to_finish()
	var reports := capture.take_reports(0.0)
	t.equal(reports.size() + capture.take_held_back_count(0.0), 400, "every error kept or counted")
	t.equal(reports.size(), FlockExceptionCapture.MOST_WAITING, "and the limit held across threads")


# ── The real engine ──────────────────────────────────────────────────────────

func _real_engine(t) -> void:
	var capture := FlockExceptionCapture.new(0.0)
	if not FlockExceptionCapture.is_available():
		t.test("without Logger (before Godot 4.5), capture says it is unavailable")
		t.check(not capture.start(), "start answers false")
		t.check(not capture.is_listening(), "and nothing listens")
		return

	t.test("an error the engine raises reaches the capture, with its script frames")
	t.check(capture.start(), "listening")
	t.check(capture.start(), "a second start is still listening")
	t.check(capture.is_listening(), "is_listening agrees")
	push_error("Exception capture test: a real error")
	push_error("[Flock] exception capture test: the SDK's own")
	var worker := Thread.new()
	worker.start(func() -> void: Image.new().get_pixel(4, 4))
	worker.wait_to_finish()
	capture.stop()
	t.check(not capture.is_listening(), "stopped")
	push_error("Exception capture test: raised after stop")

	var reports := capture.take_reports(0.0)
	var by_message := {}
	for report in reports:
		by_message[report["message"]] = report
	var real: Dictionary = by_message.get("Exception capture test: a real error", {})
	t.check(not real.is_empty(), "the push_error was heard: %s" % [by_message.keys()])
	if not real.is_empty():
		t.equal(real["extra_data"]["exception_source"], "engine_error", "push_error is an engine error")
		t.check(real["stack_trace"].contains("test_exception_capture.gd"),
			"its trace names this script: %s" % [real["stack_trace"]])
	t.equal(reports.filter(func(report: Dictionary) -> bool:
		return report["message"] == "Exception capture test: a real error").size(), 1,
		"heard once, though start ran twice")
	t.check(by_message.keys().any(func(message: String) -> bool: return message.contains("out of bounds")),
		"an engine error on a worker thread was heard: %s" % [by_message.keys()])
	t.check(not by_message.has("[Flock] exception capture test: the SDK's own"), "the SDK's own is not")
	t.check(not by_message.has("Exception capture test: raised after stop"), "nothing is heard after stop")

	t.test("a capture dropped without stop stops listening")
	var dropped := FlockExceptionCapture.new(0.0)
	dropped.start()
	var listener: WeakRef = weakref(dropped._listener)
	dropped = null
	t.check(listener.get_ref() == null, "the engine let go of its listener")
