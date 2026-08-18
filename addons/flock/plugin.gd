@tool
extends EditorPlugin

## Editor entry point for the Flock SDK.
##
## Registers the `Flock` autoload so game code can reach the SDK from anywhere
## without wiring a node into every scene. Enabling or disabling the plugin in
## Project Settings > Plugins is the whole install — there is no "now add the
## autoload yourself" step.
##
## [b]Why the deferred save.[/b] [method add_autoload_singleton] does not take
## effect immediately: the editor applies autoload changes on a later frame, so
## calling [method ProjectSettings.save] straight after it saves a file that does
## not contain the autoload yet. The setting then survives only as long as the
## editor session, and never exists at all in a headless run. Deferring the save
## until after the editor has applied the change is what makes it stick.

const AUTOLOAD_NAME := "Flock"
const AUTOLOAD_PATH := "res://addons/flock/core/flock_client.gd"

const _SETTING := "autoload/" + AUTOLOAD_NAME


func _enter_tree() -> void:
	if ProjectSettings.has_setting(_SETTING):
		return
	add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)
	_persist_autoload.call_deferred()


func _exit_tree() -> void:
	if not ProjectSettings.has_setting(_SETTING):
		return
	remove_autoload_singleton(AUTOLOAD_NAME)
	_persist_removal.call_deferred()


func _persist_autoload() -> void:
	# Belt and braces: if the editor's own change has not landed, write the
	# setting directly. The `*` prefix is what marks an autoload as enabled.
	if not ProjectSettings.has_setting(_SETTING):
		ProjectSettings.set_setting(_SETTING, "*" + AUTOLOAD_PATH)
	ProjectSettings.save()


func _persist_removal() -> void:
	if ProjectSettings.has_setting(_SETTING):
		ProjectSettings.set_setting(_SETTING, null)
	ProjectSettings.save()
