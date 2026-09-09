@tool
class_name FlockSetupFacts
extends RefCounted

## What the setup panel knows about a project, as plain data.
##
## [b]Deliberately free of every editor call.[/b] Gathering these facts needs the
## editor — reading `ProjectSettings`, loading a `.tres`, probing the server —
## but deciding what they [i]mean[/i] does not. Keeping the two apart is what
## lets [FlockSetupChecklist] and [FlockSetupClassifier] be tested by the
## headless suite, which has no editor at all and could not otherwise cover a
## single line of the setup policy.
##
## Every field defaults to the worst case, so a fact nobody gathered reads as
## "not done" rather than silently passing.

## A `flock_config.tres` exists where the autoload looks for it.
var config_exists: bool = false

## The config passed [method FlockConfig.validation_error].
var config_valid: bool = false

## Why it did not, when it did not. Shown verbatim — it is already written for a
## developer.
var config_error: String = ""

## `game_version_id` is filled in. Tracked separately from [member config_valid]
## because it is the one field a developer cannot invent: it has to be resolved
## from the dashboard, and resolving it is what this panel is for.
var version_resolved: bool = false

## The human-readable version name, when the project set one. Not required, but
## it is what the resolver looks the id up by.
var version_name: String = ""

## Someone pressed Test connection and the server answered.
##
## [b]Never assumed.[/b] A reachable server cannot be inferred from a config that
## merely looks well-formed, so this stays false until an actual exchange proves
## it — which is why its checklist row is [constant FlockSetupChecklist.MANUAL]
## rather than a failure.
var connection_verified: bool = false

## What the connection attempt reported, successful or not.
var connection_detail: String = ""

## The `Flock` autoload is registered in project settings.
##
## Worth checking rather than assuming from "the plugin is enabled": the editor
## applies an autoload change a frame late, so a plugin enabled in a session that
## ended badly can leave the setting absent while the plugin still reads as on.
var autoload_registered: bool = false

## The config asks the SDK to initialize itself on startup.
var auto_initialize: bool = false


## Builds a facts object from keyword-ish arguments, so a caller sets only what
## it actually knows and the rest stay at their pessimistic defaults.
static func make(values: Dictionary) -> FlockSetupFacts:
	var facts := FlockSetupFacts.new()
	for key: String in values:
		if key in facts:
			facts.set(key, values[key])
	return facts


func _to_string() -> String:
	return "FlockSetupFacts(config=%s valid=%s version=%s connection=%s autoload=%s)" % [
		config_exists, config_valid, version_resolved, connection_verified, autoload_registered]
