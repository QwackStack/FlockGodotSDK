extends RefCounted

## The accounting behind the `performance_window` and `level_loaded` events.
##
## Every rule is one assertion with its counter-case beside it, because each is
## an easy edit to get wrong and none of them shows on a dashboard as a bug: a
## median read by interpolation, a hitch compared with `>`, a load counted as a
## frame, a window closing a frame early, a 0 MB sent for a build that does not
## track memory. Frame times are chosen to add up exactly in binary, so a window
## closing at 10 seconds is a fact and not a rounding accident.

var _nodes: Array[Node] = []


func run(t) -> void:
	t.section("Performance window — frame times, hitches and level_loaded")

	t.test("the event names and category are the wire's")
	t.equal(FlockPerformanceWindow.PERFORMANCE_WINDOW_EVENT, "performance_window")
	t.equal(FlockPerformanceWindow.LEVEL_LOADED_EVENT, "level_loaded")
	t.equal(FlockPerformanceWindow.CATEGORY, "playtest")
	t.equal(FlockPerformanceWindow.DEFAULT_HITCH_THRESHOLD_MS, 60.0)
	t.equal(FlockPerformanceWindow.new().hitch_threshold_ms, 60.0, "a new window starts at the default threshold")

	_percentiles(t)
	_whole_window(t)
	_window_closing(t)
	_hitches(t)
	_scene_changes(t)
	_left_out_frames(t)
	_rounding(t)
	_memory(t)
	_frame_bound(t)

	for node in _nodes:
		node.free()
	_nodes.clear()


func _percentiles(t) -> void:
	var one_to_twenty := PackedFloat64Array()
	for i in range(1, 21):
		one_to_twenty.append(float(i))

	t.test("percentiles are nearest rank: the time at rank ceil(percent × count / 100)")
	t.equal(FlockPerformanceWindow.percentile(one_to_twenty, 50.0), 10.0, "interpolating would give 10.5")
	t.equal(FlockPerformanceWindow.percentile(one_to_twenty, 95.0), 19.0, "interpolating would give 19.05")
	t.equal(FlockPerformanceWindow.percentile(one_to_twenty, 99.0), 20.0, "rounding the rank down would give 19")

	t.test("a single frame is every percentile of its window")
	var single := PackedFloat64Array([7.5])
	t.equal(FlockPerformanceWindow.percentile(single, 50.0), 7.5)
	t.equal(FlockPerformanceWindow.percentile(single, 99.0), 7.5)

	t.test("no frames is 0, not an error")
	t.equal(FlockPerformanceWindow.percentile(PackedFloat64Array(), 50.0), 0.0)

	t.test("a one-frame window reports that frame as every percentile")
	var window := FlockPerformanceWindow.new()
	window.add_frame(10000.0, null)
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("frames"), 1)
	t.equal(properties.get("median_frame_time_ms"), 10000.0)
	t.equal(properties.get("frame_time_95th_percentile_ms"), 10000.0)
	t.equal(properties.get("frame_time_99th_percentile_ms"), 10000.0)


func _whole_window(t) -> void:
	t.test("a finished window is exactly the wire's properties")
	var window := FlockPerformanceWindow.new()
	var forest := _scene("res://levels/forest.tscn", "Forest")
	for frame_time_ms in [60.0, 59.5, 100.0, 9780.5]:
		window.add_frame(frame_time_ms, forest)
	t.check(window.has_finished_window(), "four frames adding up to 10 seconds close a window")
	t.equal(window.take_finished_window(300 * 1048576, 450 * 1048576), {
		"window_seconds": 10.0,
		"frames": 4,
		"median_frame_time_ms": 60.0,
		"frame_time_95th_percentile_ms": 9780.5,
		"frame_time_99th_percentile_ms": 9780.5,
		"hitches": 3,
		"hitch_threshold_ms": 60.0,
		"memory_used_mb": 300,
		"memory_peak_mb": 450,
		"map": "forest",
	})

	t.test("taking a window clears it")
	t.check(not window.has_finished_window())
	t.equal(window.take_finished_window(1048576, 1048576), {})

	t.test("the frame and hitch counts are whole numbers on the wire")
	for frame_time_ms in [5000.0, 5000.0]:
		window.add_frame(frame_time_ms, forest)
	var properties := window.take_finished_window(0, 0)
	t.equal(typeof(properties.get("frames")), TYPE_INT)
	t.equal(typeof(properties.get("hitches")), TYPE_INT)

	t.test("a window with no current scene has no map, rather than an empty one")
	var no_scene := FlockPerformanceWindow.new()
	no_scene.add_frame(10000.0, null)
	t.check(not no_scene.take_finished_window(0, 0).has("map"))


func _window_closing(t) -> void:
	t.test("a window closes when its frame time reaches 10 seconds, not before")
	var window := FlockPerformanceWindow.new()
	window.add_frame(4999.5, null)
	window.add_frame(4999.5, null)
	t.check(not window.has_finished_window(), "9999 ms is not a window yet")
	t.equal(window.take_finished_window(0, 0), {}, "nothing to take a millisecond short")
	window.add_frame(1.0, null)
	t.check(window.has_finished_window(), "exactly 10000 ms closes it")
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("window_seconds"), 10.0)
	t.equal(properties.get("frames"), 3, "the frame that reaches 10 seconds belongs to the window it closes")

	t.test("the next window starts empty")
	window.add_frame(9999.0, null)
	t.check(not window.has_finished_window(), "the closed window's time does not carry over")

	t.test("a window with no frames is never reported")
	var fresh := FlockPerformanceWindow.new()
	t.check(not fresh.has_finished_window())
	t.equal(fresh.take_finished_window(1048576, 1048576), {}, "memory alone is not a window")

	t.test("a frame with no time, or a time that is not a number, is not a frame")
	var bad := FlockPerformanceWindow.new()
	for frame_time_ms in [0.0, -20000.0, NAN, INF]:
		bad.add_frame(frame_time_ms, null)
	t.check(not bad.has_finished_window(), "an infinite frame would otherwise close a window")
	bad.add_frame(10000.0, null)
	t.equal(bad.take_finished_window(0, 0).get("frames"), 1, "only the real frame was counted")


func _hitches(t) -> void:
	t.test("a frame at exactly the hitch threshold is a hitch; just under is not")
	var window := FlockPerformanceWindow.new()
	window.hitch_threshold_ms = 2000.0
	for frame_time_ms in [1000.0, 1999.5, 2000.0, 5000.5]:
		window.add_frame(frame_time_ms, null)
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("hitches"), 2, "comparing with > would count 1")
	t.equal(properties.get("hitch_threshold_ms"), 2000.0)

	t.test("a hitch threshold under 1 ms reads as 1 ms")
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(0.5), 1.0)
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(0.0), 1.0)
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(-60.0), 1.0)
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(NAN), 1.0, "not a number reads as the lowest")
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(1.0), 1.0)
	t.equal(FlockPerformanceWindow.effective_hitch_threshold(16.5), 16.5, "a threshold at or over 1 ms is kept")

	t.test("a window under a threshold of 0 counts and reports 1 ms")
	var zero := FlockPerformanceWindow.new()
	zero.hitch_threshold_ms = 0.0
	zero.add_frame(0.5, null)
	zero.add_frame(9999.5, null)
	properties = zero.take_finished_window(0, 0)
	t.equal(properties.get("hitches"), 1, "a threshold of 0 would make the 0.5 ms frame a hitch")
	t.equal(properties.get("hitch_threshold_ms"), 1.0)


func _scene_changes(t) -> void:
	var forest := _scene("res://levels/forest.tscn", "Level")
	var cave := _scene("res://levels/cave.tscn", "Level")

	t.test("the first frame adopts the scene it finds, without a level_loaded")
	var window := FlockPerformanceWindow.new()
	t.equal(window.add_frame(16.0, forest), {}, "the starting scene was loaded before measuring began")
	t.equal(window.add_frame(16.0, forest), {}, "the same scene again is no change")

	t.test("the frame that shows a new scene reports the load, with its time in seconds")
	t.equal(window.add_frame(2500.0, cave), {
		"map": "cave",
		"previous_map": "forest",
		"load_seconds": 2.5,
	})

	t.test("the load's frame is left out of the window: a load is not a hitch")
	window.add_frame(9968.0, cave)
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("frames"), 3, "counted, the load would make it 4")
	t.equal(properties.get("window_seconds"), 10.0, "counted, the load would make it 12.5")
	t.equal(properties.get("frame_time_99th_percentile_ms"), 9968.0)
	t.equal(properties.get("map"), "cave", "the window names the scene it closed in")

	t.test("a frame with no current scene, mid-change, keeps the scene before for previous_map")
	window.add_frame(16.0, null)
	t.equal(window.add_frame(800.0, forest), {
		"map": "forest",
		"previous_map": "cave",
		"load_seconds": 0.8,
	})

	t.test("reloading the same scene file is a load: a new scene, the same map")
	var forest_again := _scene("res://levels/forest.tscn", "Level")
	t.equal(window.add_frame(400.0, forest_again), {
		"map": "forest",
		"previous_map": "forest",
		"load_seconds": 0.4,
	})

	t.test("previous_map is left out when there was no scene before")
	var from_nothing := FlockPerformanceWindow.new()
	from_nothing.add_frame(16.0, null)
	t.equal(from_nothing.add_frame(1200.0, forest), {
		"map": "forest",
		"load_seconds": 1.2,
	})
	t.equal(FlockPerformanceWindow.level_loaded_properties("a", "", 1000.0), {"map": "a", "load_seconds": 1.0})
	t.equal(FlockPerformanceWindow.level_loaded_properties("a", "b", 1000.0),
		{"map": "a", "previous_map": "b", "load_seconds": 1.0}, "and kept when there was one")

	t.test("a scene change while paused is still a load")
	var paused := FlockPerformanceWindow.new()
	paused.add_frame(16.0, forest, true)
	t.equal(paused.add_frame(700.0, cave, true).get("load_seconds"), 0.7)

	t.test("a map is the scene's file name, else its node name")
	t.equal(FlockPerformanceWindow.map_of(forest), "forest", "two levels both named Level stay apart")
	t.equal(FlockPerformanceWindow.map_of(cave), "cave", "the counter-case: the other level keeps its own name")
	t.equal(FlockPerformanceWindow.map_of(_scene("", "BuiltInCode")), "BuiltInCode", "a scene built in code has only its name")
	t.equal(FlockPerformanceWindow.map_of(null), "")


func _left_out_frames(t) -> void:
	t.test("the first frame after coming back from the background is left out, and only that one")
	var window := FlockPerformanceWindow.new()
	window.add_frame(5000.0, null)
	window.note_resumed()
	window.add_frame(30000.0, null)
	t.check(not window.has_finished_window(), "30 seconds in the background would close the window")
	window.add_frame(5000.0, null)
	t.check(window.has_finished_window(), "the frame after it counts again")
	t.equal(window.take_finished_window(0, 0).get("frames"), 2)

	t.test("frames while the game is paused are not counted")
	var paused := FlockPerformanceWindow.new()
	paused.add_frame(5000.0, null)
	paused.add_frame(5000.0, null, true)
	t.check(not paused.has_finished_window(), "a paused frame would close the window")
	paused.add_frame(5000.0, null)
	t.equal(paused.take_finished_window(0, 0).get("frames"), 2, "unpaused, frames count again")

	t.test("frames that are all left out never make a window")
	var none_counted := FlockPerformanceWindow.new()
	var forest := _scene("res://levels/forest.tscn", "Forest")
	var cave := _scene("res://levels/cave.tscn", "Cave")
	none_counted.add_frame(16.0, forest, true)
	none_counted.add_frame(20000.0, cave)
	none_counted.note_resumed()
	none_counted.add_frame(20000.0, cave)
	none_counted.add_frame(20000.0, cave, true)
	t.check(not none_counted.has_finished_window(), "60 seconds of left-out time is no play")
	t.equal(none_counted.take_finished_window(1048576, 1048576), {})


func _rounding(t) -> void:
	t.test("every float is rounded to hundredths, a half away from zero")
	t.equal(FlockPerformanceWindow.round_to_hundredths(0.125), 0.13, "rounding a half to even would give 0.12")
	t.equal(FlockPerformanceWindow.round_to_hundredths(-0.125), -0.13, "rounding a half up would give -0.12")
	t.equal(FlockPerformanceWindow.round_to_hundredths(16.124), 16.12)
	t.equal(FlockPerformanceWindow.level_loaded_properties("a", "", 1125.0).get("load_seconds"), 1.13)

	t.test("a window's frame times are rounded on the way out")
	var window := FlockPerformanceWindow.new()
	window.hitch_threshold_ms = 33.125
	for frame_time_ms in [16.125, 16.125, 9967.75]:
		window.add_frame(frame_time_ms, null)
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("median_frame_time_ms"), 16.13)
	t.equal(properties.get("frame_time_99th_percentile_ms"), 9967.75)
	t.equal(properties.get("hitch_threshold_ms"), 33.13)


func _memory(t) -> void:
	t.test("memory is sent in whole megabytes")
	var window := FlockPerformanceWindow.new()
	window.add_frame(10000.0, null)
	var properties := window.take_finished_window(5 * 1048576 + 1048575, 6 * 1048576)
	t.equal(properties.get("memory_used_mb"), 5, "a part megabyte is dropped, not rounded up")
	t.equal(properties.get("memory_peak_mb"), 6)

	t.test("memory the engine reports as 0 is left out, not sent as 0")
	window.add_frame(10000.0, null)
	properties = window.take_finished_window(0, 0)
	t.check(not properties.has("memory_used_mb"), "a release export tracks no memory")
	t.check(not properties.has("memory_peak_mb"))

	t.test("each memory number is left out on its own")
	window.add_frame(10000.0, null)
	properties = window.take_finished_window(0, 2 * 1048576)
	t.check(not properties.has("memory_used_mb"))
	t.equal(properties.get("memory_peak_mb"), 2)


func _frame_bound(t) -> void:
	t.test("a window holds at most MAX_FRAMES_PER_WINDOW frames, and closes early when it reaches them")
	var window := FlockPerformanceWindow.new()
	for i in FlockPerformanceWindow.MAX_FRAMES_PER_WINDOW - 1:
		window.add_frame(0.0625, null)
	t.check(not window.has_finished_window(), "one frame under the bound stays open")
	window.add_frame(0.0625, null)
	var properties := window.take_finished_window(0, 0)
	t.equal(properties.get("frames"), FlockPerformanceWindow.MAX_FRAMES_PER_WINDOW)
	t.equal(properties.get("window_seconds"), 6.25, "the early window says how long it really was")


## A scene root as a game's would look: [param path] empty for one built in code.
func _scene(path: String, node_name: String) -> Node:
	var node := Node.new()
	node.name = node_name
	node.scene_file_path = path
	_nodes.append(node)
	return node
