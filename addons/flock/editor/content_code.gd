extends SceneTree

## Generates the game's content code without the editor, or checks it is current.
##
## [codeblock]
## godot --headless --path . --script res://addons/flock/editor/content_code.gd -- --write
## godot --headless --path . --script res://addons/flock/editor/content_code.gd -- --check
## [/codeblock]
##
## Reads [code]res://flock_config.tres[/code]: its API URL, API key, game version
## and generated code folder. [code]--check[/code] writes nothing and exits
## [constant EXIT_CURRENT] when the folder matches the dashboard,
## [constant EXIT_CHANGED] when it does not (generate again), and
## [constant EXIT_FAILED] when it could not tell. An unreachable server is never
## reported as a change.

## The config the SDK and its editor tools read.
const CONFIG_PATH := "res://flock_config.tres"

const EXIT_CURRENT := 0
const EXIT_FAILED := 1
const EXIT_CHANGED := 2

const _USAGE := "Usage: godot --headless --path . --script res://addons/flock/editor/content_code.gd -- --write | --check"

var _started := false


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		Callable(self, "_run").call_deferred()
	return false


func _run() -> void:
	var arguments := OS.get_cmdline_user_args()
	var checking := arguments.has("--check")
	if checking == arguments.has("--write"):
		printerr(_USAGE)
		quit(EXIT_FAILED)
		return

	var config := load(CONFIG_PATH) as FlockConfig if ResourceLoader.exists(CONFIG_PATH) else null
	if config == null:
		_fail("No FlockConfig at %s. Create it from Project > Tools > Flock > Open Flock setup." % [CONFIG_PATH])
		return
	var folder := config.generated_code_path
	var made := await FlockContentCodeGenerator.generate(root, config)
	if not str(made.error).is_empty():
		_fail(made.error)
		return
	for warning in made.warnings:
		push_warning(warning)
	var files: Dictionary = made.files

	if checking:
		var status := FlockContentCodeGenerator.compare(folder, config.game_version_id, files)
		if status == FlockContentCodeGenerator.STATUS_CURRENT:
			print("Flock content code in %s matches the dashboard." % [folder])
			quit(EXIT_CURRENT)
			return
		printerr(_changed_message(status, folder))
		quit(EXIT_CHANGED)
		return

	var written := FlockContentCodeGenerator.write(folder, files)
	if not str(written.error).is_empty():
		_fail(written.error)
		return
	print("Flock content code in %s: %d file(s) written, %d removed, %d unchanged." % [
		folder, written.written, written.removed, files.size() - written.written])
	quit(EXIT_CURRENT)


static func _changed_message(status: String, folder: String) -> String:
	var why: String = {
		FlockContentCodeGenerator.STATUS_NEVER_GENERATED: "has never been generated",
		FlockContentCodeGenerator.STATUS_VERSION_CHANGED: "was generated for another game version",
		FlockContentCodeGenerator.STATUS_CONTENT_CHANGED: "no longer matches the dashboard",
		FlockContentCodeGenerator.STATUS_FILES_CHANGED: "has files that were edited or deleted by hand",
		FlockContentCodeGenerator.STATUS_FILES_LEFT_OVER: "has generated files the dashboard no longer has",
	}[status]
	return "Flock content code in %s %s. Generate it again: Project > Tools > Flock > Generate content code." \
		% [folder, why]


func _fail(message: String) -> void:
	printerr(message)
	quit(EXIT_FAILED)
