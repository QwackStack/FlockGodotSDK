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
## [b]No class_name, on purpose.[/b] An exported game cannot load a script that
## extends an editor class, and the export check loads every named addon class.


func _get_name() -> String:
	return "Flock"


func _supports_platform(platform: EditorExportPlatform) -> bool:
	return not options_for(platform.get_os_name()).is_empty()


func _get_export_options_overrides(platform: EditorExportPlatform) -> Dictionary:
	return options_for(platform.get_os_name())


## The options forced for a platform, by the name `get_os_name()` gives it. Kept
## apart from the hooks because an export platform cannot be made outside the
## editor, so this is the part the unit suite can reach.
static func options_for(os_name: String) -> Dictionary:
	if os_name == "Android":
		return {"permissions/internet": true}
	return {}
