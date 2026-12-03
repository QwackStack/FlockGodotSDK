class_name FlockPerformanceWindow
extends RefCounted

## Turns frame times into windows of ten seconds of play, and notices the scene
## changing: the accounting behind the `performance_window` and `level_loaded`
## events.
##
## [b]Pure accounting, like [FlockAnalyticsSession].[/b] Nothing here reads a
## clock, the tree or the memory monitors: each frame's time arrives as a delta
## the caller measured, the current scene arrives as the node the caller read,
## and the memory arrives when the caller takes a finished window. Every rule
## below is therefore a function the headless suite calls directly, and each is
## pinned by its own test.
##
## The caller, once per frame:
## [codeblock]
## var level_loaded := window.add_frame(frame_time_ms, get_tree().current_scene, get_tree().paused)
## if not level_loaded.is_empty():
##     track(FlockPerformanceWindow.LEVEL_LOADED_EVENT, level_loaded)
## if window.has_finished_window():
##     track(FlockPerformanceWindow.PERFORMANCE_WINDOW_EVENT, window.take_finished_window(
##         int(Performance.get_monitor(Performance.MEMORY_STATIC)), OS.get_static_memory_peak_usage()))
## [/codeblock]

## The category both events are filed under, so a dashboard can show or hide them as a group.
const CATEGORY := "playtest"

## One per ten seconds of play: frame times, hitches and memory.
const PERFORMANCE_WINDOW_EVENT := "performance_window"

## One per scene the game changes to.
const LEVEL_LOADED_EVENT := "level_loaded"

## The play a window covers, added up from frame times rather than read off a
## clock, so a clock that jumps cannot stretch or shrink a window.
const WINDOW_SECONDS := 10.0

## A frame that took this long or longer is a hitch, unless the game sets another.
const DEFAULT_HITCH_THRESHOLD_MS := 60.0

## The lowest hitch threshold read: under it every frame would count as a hitch.
const LOWEST_HITCH_THRESHOLD_MS := 1.0

## Most frame times one window keeps; a window that reaches it closes early.
##
## [b]Why the bound is safe.[/b] It is ten seconds at 10,000 frames a second, a
## tenth of a millisecond a frame — beyond any display, so only a game running
## with no frame limit and nothing to draw ever reaches it. At the bound the
## list is 800 KB, sorted once when the window closes. Closing early rather than
## dropping frames keeps every number in the window true: `window_seconds` then
## says the window was shorter, and no frame is left out of a percentile.
const MAX_FRAMES_PER_WINDOW := 100_000

const _BYTES_PER_MEGABYTE := 1024 * 1024

## A frame that took this many milliseconds or more is a hitch. Read when a
## window closes; under [constant LOWEST_HITCH_THRESHOLD_MS] reads as it.
var hitch_threshold_ms: float = DEFAULT_HITCH_THRESHOLD_MS

var _frame_times_ms := PackedFloat64Array()
var _total_ms: float = 0.0

var _finished_frame_times_ms := PackedFloat64Array()
var _finished_total_ms: float = 0.0
var _finished_map: String = ""

var _leave_out_next_frame: bool = false

## The scene the last frame showed: its instance id, or 0 for none, and -1
## until the first frame.
var _scene_id: int = -1

## The map of the last scene shown, kept through frames with no current scene,
## so the scene after a change can name the one before it.
var _map: String = ""


## Adds one frame of [param frame_time_ms], the real time since the caller's last
## call, while [param scene] is the current scene. Returns the `level_loaded`
## properties when this frame shows a new scene, and an empty dictionary otherwise.
##
## [b]A scene change is not a hitch.[/b] The frame that first shows a new scene is
## the one whose time carries the load, so its time is the load's and it is left
## out of the window: counted, one long load would read as the worst frame of the
## window every time a level starts.
##
## [b]The first frame adopts the scene it finds, silently.[/b] That scene was
## loaded before measuring began, and no frame measured here carries its load.
##
## [b]A frame with no current scene changes nothing.[/b] The scene is briefly
## none in the middle of a change, so the scene after it still names the one
## before as `previous_map`; and a game that never sets a current scene still has
## its frames counted.
##
## [b]Paused frames are not play[/b] ([param game_paused]): left out of the window,
## though a scene change while paused is still a load and still reported.
##
## A frame with no time, or a time that is not a number, is not a frame.
func add_frame(frame_time_ms: float, scene: Node, game_paused: bool = false) -> Dictionary:
	if not (frame_time_ms > 0.0) or not is_finite(frame_time_ms):
		return {}
	var leave_out := _leave_out_next_frame or game_paused
	_leave_out_next_frame = false

	var scene_id := scene.get_instance_id() if scene != null else 0
	if _scene_id == -1:
		_scene_id = scene_id
		_map = map_of(scene)
	elif scene_id != 0 and scene_id != _scene_id:
		var previous_map := _map
		_scene_id = scene_id
		_map = map_of(scene)
		return level_loaded_properties(_map, previous_map, frame_time_ms)

	if leave_out:
		return {}
	_frame_times_ms.append(frame_time_ms)
	_total_ms += frame_time_ms
	if _total_ms >= WINDOW_SECONDS * 1000.0 or _frame_times_ms.size() >= MAX_FRAMES_PER_WINDOW:
		_finished_frame_times_ms = _frame_times_ms
		_finished_total_ms = _total_ms
		_finished_map = _map
		_frame_times_ms = PackedFloat64Array()
		_total_ms = 0.0
	return {}


## Leaves out the next frame added: the first frame after the game comes back
## from the background carries the time it spent there, which was not play.
func note_resumed() -> void:
	_leave_out_next_frame = true


## Whether a window has closed and waits for [method take_finished_window].
func has_finished_window() -> bool:
	return not _finished_frame_times_ms.is_empty()


## The `performance_window` properties of the window that closed, or an empty
## dictionary when none has. Taking it clears it. Call it every frame a window
## has finished: a second window closing first would replace this one.
##
## [param memory_used_bytes] and [param memory_peak_bytes] are what the engine
## reports now, in bytes, sent as whole megabytes. [b]Each is left out at 0[/b]:
## an exported release build does not track memory and reports 0, and a 0 sent
## would read as a game that used none.
func take_finished_window(memory_used_bytes: int, memory_peak_bytes: int) -> Dictionary:
	if _finished_frame_times_ms.is_empty():
		return {}
	var frames := _finished_frame_times_ms
	frames.sort()
	var threshold := effective_hitch_threshold(hitch_threshold_ms)
	var out := {
		"window_seconds": round_to_hundredths(_finished_total_ms / 1000.0),
		"frames": frames.size(),
		"median_frame_time_ms": round_to_hundredths(percentile(frames, 50.0)),
		"frame_time_95th_percentile_ms": round_to_hundredths(percentile(frames, 95.0)),
		"frame_time_99th_percentile_ms": round_to_hundredths(percentile(frames, 99.0)),
		# A frame that took exactly the threshold is a hitch: the first index at or
		# over it, in times sorted shortest first.
		"hitches": frames.size() - frames.bsearch(threshold, true),
		"hitch_threshold_ms": round_to_hundredths(threshold),
	}
	if memory_used_bytes > 0:
		out["memory_used_mb"] = floori(memory_used_bytes / float(_BYTES_PER_MEGABYTE))
	if memory_peak_bytes > 0:
		out["memory_peak_mb"] = floori(memory_peak_bytes / float(_BYTES_PER_MEGABYTE))
	if not _finished_map.is_empty():
		out["map"] = _finished_map
	_finished_frame_times_ms = PackedFloat64Array()
	_finished_total_ms = 0.0
	_finished_map = ""
	return out


## The `level_loaded` properties: [param load_ms] in seconds, and
## [param previous_map] left out when there was none.
static func level_loaded_properties(map: String, previous_map: String, load_ms: float) -> Dictionary:
	var out := {"map": map, "load_seconds": round_to_hundredths(load_ms / 1000.0)}
	if not previous_map.is_empty():
		out["previous_map"] = previous_map
	return out


## The map a scene is reported as: its file's name without folder or extension
## (`forest` for `res://levels/forest.tscn`), otherwise its node name.
##
## [b]The file's name first[/b], because it is the scene's name as every Flock
## client reports it, so one dashboard groups every game's maps alike; and scene
## roots are commonly all called "Main" or "Level", so the node name would merge
## levels. A scene built in code has no file, so its node name is the only name it
## has. Empty for no scene.
static func map_of(scene: Node) -> String:
	if scene == null:
		return ""
	if not scene.scene_file_path.is_empty():
		return scene.scene_file_path.get_file().get_basename()
	return String(scene.name)


## The hitch threshold used: [param threshold_ms], or
## [constant LOWEST_HITCH_THRESHOLD_MS] when it is lower or not a number.
static func effective_hitch_threshold(threshold_ms: float) -> float:
	return threshold_ms if threshold_ms >= LOWEST_HITCH_THRESHOLD_MS else LOWEST_HITCH_THRESHOLD_MS


## The frame time [param percent] of the frames took or less, by nearest rank, from
## times sorted shortest first: the time at rank ceil(percent × count / 100),
## counting from 1. 0 with no frames.
static func percentile(sorted_frame_times_ms: PackedFloat64Array, percent: float) -> float:
	var count := sorted_frame_times_ms.size()
	if count == 0:
		return 0.0
	var rank := ceili(percent * count / 100.0)
	return sorted_frame_times_ms[clampi(rank - 1, 0, count - 1)]


## [param value] to two decimal places, a half rounding away from zero: 0.125 is
## 0.13 and -0.125 is -0.13.
static func round_to_hundredths(value: float) -> float:
	return round(value * 100.0) / 100.0
