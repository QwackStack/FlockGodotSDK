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
##
## [b]It also owns the Flock setup window and the play guard.[/b] Every edit-time
## action lives under one `Project > Tools > Flock` submenu, and the window is a
## popup. A main screen was tried and works, but it claims a permanent slot in
## the editor's top row for something a project opens a handful of times.
##
## The guard runs at [method _build], which the editor calls before launching the
## project and which can refuse the launch by returning false.

const AUTOLOAD_NAME := "Flock"
const AUTOLOAD_PATH := "res://addons/flock/core/flock_client.gd"

const _SETTING := "autoload/" + AUTOLOAD_NAME

const _MENU_ITEM := "Flock"

## Items in the Flock submenu, in the order they appear.
##
## Ids rather than indices, so inserting an item cannot silently re-point the
## ones after it at the wrong action.
const _MENU_OPEN := 0
const _MENU_RESOLVE := 1
const _MENU_TEST := 2
const _MENU_DOCS := 3
const _MENU_GENERATE := 4

## Where the guide lives. Two paths because the layout differs by install: a
## release archive stages the docs INSIDE the addon, while a checkout or a
## submodule keeps them at the repository root.
const _DOCS_PATHS := [
	"res://addons/flock/docs/setup.md",
	"res://docs/setup.md",
]

var _menu: PopupMenu = null
const _PANEL_SCRIPT := preload("res://addons/flock/editor/setup_panel.gd")
const _EXPORT_PLUGIN_SCRIPT := preload("res://addons/flock/editor/export_plugin.gd")

var _export_plugin: EditorExportPlugin = null

var _panel: Window = null


func _enter_tree() -> void:
	# Registered FIRST, before anything that can fail. The SDK's own error text
	# names this menu path, and a path that does nothing is worse than no message
	# — so it must survive the panel failing to build for any reason.
	#
	# One named submenu holding every edit-time action, rather than a single item:
	# there is then one place to look for anything Flock does in the editor.
	#
	# [b]`Project > Tools > Flock` is as far up as an addon can officially get.[/b]
	# Godot exposes no API for a top-level menu-bar entry — `add_main_menu_item`
	# does not exist, and every `add_control_to_container` slot is a viewport
	# toolbar rather than that bar. So this submenu IS the entry point, and it is
	# the path the SDK's own error messages name.
	_menu = PopupMenu.new()
	_menu.add_item("Open Flock setup", _MENU_OPEN)
	_menu.add_separator()
	_menu.add_item("Resolve game version", _MENU_RESOLVE)
	_menu.add_item("Test connection", _MENU_TEST)
	_menu.add_separator()
	_menu.add_item("Generate content code", _MENU_GENERATE)
	_menu.add_separator()
	_menu.add_item("Setup guide", _MENU_DOCS)
	_menu.id_pressed.connect(_on_menu_pressed)
	add_tool_submenu_item(_MENU_ITEM, _menu)

	# Export options the SDK cannot work without (Android's INTERNET permission).
	_export_plugin = _EXPORT_PLUGIN_SCRIPT.new()
	add_export_plugin(_export_plugin)


	if ProjectSettings.has_setting(_SETTING):
		return
	add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)
	_persist_autoload.call_deferred()


func _exit_tree() -> void:
	remove_tool_menu_item(_MENU_ITEM)
	if _export_plugin != null:
		remove_export_plugin(_export_plugin)
		_export_plugin = null
	if _menu != null:
		_menu.queue_free()
		_menu = null
	if _panel != null:
		_panel.queue_free()
		_panel = null

	if not ProjectSettings.has_setting(_SETTING):
		return
	remove_autoload_singleton(AUTOLOAD_NAME)
	_persist_removal.call_deferred()


# ── The setup window ─────────────────────────────────────────────────────────

## Runs one submenu item.
##
## Every action that touches the project opens the window first. A menu item that
## silently did work somewhere the developer cannot see is worse than one that
## shows them where it happened — and the window is where the result is reported.
func _on_menu_pressed(id: int) -> void:
	if id == _MENU_DOCS:
		_open_docs()
		return

	open_setup_panel()
	if _panel == null or not is_instance_valid(_panel):
		return

	match id:
		_MENU_RESOLVE:
			_panel.resolve_version()
		_MENU_TEST:
			_panel.test_connection()
		_MENU_GENERATE:
			_panel.generate_content_code()


## Reveals the setup guide in the FileSystem dock.
##
## Two paths because the layout differs by install: a release archive stages the
## docs INSIDE the addon, while a checkout or a submodule keeps them at the
## repository root. Looking in only one is how this warned that a guide which was
## present could not be found.
func _open_docs() -> void:
	for path: String in _DOCS_PATHS:
		if FileAccess.file_exists(path):
			EditorInterface.get_file_system_dock().navigate_to_path(path)
			return
	push_warning("[Flock] The setup guide is not installed. Looked in: %s"
		% [", ".join(_DOCS_PATHS)])


## Opens the setup window, building it on first use.
##
## Built lazily and then kept: a project opens this a handful of times, so there
## is no reason to construct it at startup — but once built it is hidden rather
## than freed, because a connection test that already passed is the one thing on
## it a developer cannot re-derive by looking.
func open_setup_panel() -> void:
	if _panel == null or not is_instance_valid(_panel):
		_panel = _PANEL_SCRIPT.new()
		EditorInterface.get_base_control().add_child(_panel)
	_panel.refresh()
	_panel.popup_centered()


## Called by the editor before the project runs. Returning false stops the run.
##
## [b]This is the only place the SDK can say something at the moment it is worth
## hearing.[/b] Without a resolved `game_version_id` the SDK refuses to
## initialize, and several routes answer a misleading "not found" rather than
## saying what is missing — so a run that goes ahead spends its debugging time on
## the wrong question entirely.
##
## It blocks only where the SDK provably cannot start, warns where it can, and
## does neither when the project has turned the guard off. The policy itself is
## in [FlockSetupClassifier], which is pure and therefore tested; this method is
## the part that cannot be.
func _build() -> bool:
	if not _PANEL_SCRIPT.guard_enabled():
		return true

	var facts := _gather_facts()
	var verdict := FlockSetupClassifier.classify(facts)
	if verdict == FlockSetupClassifier.OK:
		return true

	var reason := FlockSetupClassifier.reason(facts)
	if verdict == FlockSetupClassifier.WARN:
		push_warning("[Flock] " + reason)
		return true

	push_error("[Flock] " + reason)
	_show_block_dialog(reason)
	return false


## The same facts the panel gathers, without needing the panel to be open.
func _gather_facts() -> FlockSetupFacts:
	var facts := FlockSetupFacts.new()
	facts.autoload_registered = ProjectSettings.has_setting(_SETTING)
	facts.config_exists = ResourceLoader.exists(_PANEL_SCRIPT.CONFIG_PATH)
	if not facts.config_exists:
		return facts

	var config := load(_PANEL_SCRIPT.CONFIG_PATH) as FlockConfig
	if config == null:
		facts.config_exists = false
		return facts

	facts.config_error = config.validation_error()
	facts.config_valid = facts.config_error.is_empty()
	facts.version_resolved = not config.game_version_id.is_empty()
	facts.version_name = config.game_version
	facts.auto_initialize = config.auto_initialize
	return facts


## Says why the run was refused, with the panel one click away.
##
## A blocked run that only printed to the Output panel would look like the editor
## ignoring the Play button.
func _show_block_dialog(reason: String) -> void:
	var dialog := ConfirmationDialog.new()
	dialog.title = "Flock is not set up"
	dialog.dialog_text = reason
	dialog.ok_button_text = "Open Flock Setup"
	dialog.cancel_button_text = "Close"
	dialog.confirmed.connect(open_setup_panel)
	dialog.close_requested.connect(dialog.queue_free)
	dialog.canceled.connect(dialog.queue_free)
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered()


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
