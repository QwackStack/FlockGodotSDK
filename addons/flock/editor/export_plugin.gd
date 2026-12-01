@tool
extends EditorExportPlugin

## Sets the export options every game using the SDK needs, so an export cannot
## ship an SDK that is unable to reach its server.
##
## [b]Android: the INTERNET permission.[/b] Godot's Android export leaves it off,
## and without it every call fails as if the player were offline. The override
## turns it on for every Android export while the addon is enabled (owner,
## 2026-11-30), and the export dialog shows it as set by a plugin.
##
## [b]Every platform: the game version.[/b] With
## [member FlockConfig.fail_export_if_version_unresolved] on, an export whose
## config has no game version, or another version than its content code, ends
## with an error naming the fix. Godot gives an export plugin no way to stop an
## export (measured on 4.7.1: an error message leaves the files written and a
## command-line export exiting 0), so the error is the whole of it.
##
## [b]No class_name, on purpose.[/b] An exported game cannot load a script that
## extends an editor class, and the export check loads every named addon class.

const CONFIG_PATH := "res://flock_config.tres"


func _get_name() -> String:
	return "Flock"


func _supports_platform(_platform: EditorExportPlatform) -> bool:
	return true


func _get_export_options_overrides(platform: EditorExportPlatform) -> Dictionary:
	return options_for(platform.get_os_name())


func _export_begin(_features: PackedStringArray, _is_debug: bool, _path: String, _flags: int) -> void:
	var config: FlockConfig = load(CONFIG_PATH) as FlockConfig if ResourceLoader.exists(CONFIG_PATH) else null
	if config == null:
		return  # No config: the SDK is not in use here, so nothing to report.
	var problem := version_problem(config.game_version_id,
		FlockContentCodeGenerator.generated_version(config.generated_code_path),
		config.fail_export_if_version_unresolved)
	if not problem.is_empty():
		get_export_platform().add_message(EditorExportPlatform.EXPORT_MESSAGE_ERROR, "Flock", problem)


## The options forced for a platform, by the name `get_os_name()` gives it. Kept
## apart from the hooks because an export platform cannot be made outside the
## editor, so this is the part the unit suite can reach.
static func options_for(os_name: String) -> Dictionary:
	if os_name == "Android":
		return {"permissions/internet": true}
	return {}


## What is wrong with exporting this game version, or an empty String.
## [param generated_version] is empty when no content code was generated.
static func version_problem(version_id: String, generated_version: String, enabled: bool) -> String:
	if not enabled:
		return ""
	var turn_off := (" Or turn off Fail export if version unresolved on the Advanced tab of "
		+ "Project > Tools > Flock > Open Flock setup.")
	if version_id.is_empty():
		return ("This export cannot initialize Flock: the game version is not resolved in %s. "
			+ "Fix: open Project > Tools > Flock > Resolve game version while online, then export again.%s") \
			% [CONFIG_PATH, turn_off]
	if not generated_version.is_empty() and generated_version != version_id:
		return ("This export reads another game version's content: %s is set for game version %s, but "
			+ "the content code was generated for %s. Fix: run Project > Tools > Flock > Generate content code, "
			+ "then export again.%s") % [CONFIG_PATH, version_id, generated_version, turn_off]
	return ""
