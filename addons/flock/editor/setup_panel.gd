@tool
extends Window

## The Flock setup window — `Project > Tools > Flock`.
##
## [b]What it is for.[/b] Getting from "installed the addon" to "made a call" is
## the interval that decides whether an SDK is adopted, and this audience is
## jam- and indie-weighted where that interval is measured in minutes. The tab
## does the things that interval is actually spent on: creating the config
## resource, resolving the game version, proving the server answers, and editing
## every setting without hunting for a `.tres` in the filesystem dock.
##
## [b]A popup rather than a main-screen tab.[/b] A main screen was tried and
## works, but it claims a permanent slot in the editor's top row for something
## a project opens a handful of times — during setup, and then rarely again. A
## window opened from the menu costs nothing when it is not wanted, and it can
## sit beside the scene being wired up rather than replacing it.
##
## [b]Three tabs, and the split is by when you need them.[/b] Setup is the
## first-run checklist and the actions that satisfy it. Configuration is what a
## project must get right for anything to work. Advanced is everything else.
##
## [b]This file is allowed to touch the editor; the policy is not.[/b] Everything
## here gathers facts and draws them. What those facts mean lives in
## [FlockSetupChecklist] and [FlockSetupClassifier], which are pure and therefore
## covered by the headless suite — a panel cannot be.
##
## [b]The version resolve is edit time, and that is the whole point.[/b]
## Initialization contacts no server on any surface of this SDK, so the id has to
## be looked up here and baked into the resource. The running game reads a value,
## not a network.

const CONFIG_PATH := "res://flock_config.tres"
const AUTOLOAD_SETTING := "autoload/Flock"

const _STATE_COLOURS := {
	FlockSetupChecklist.DONE: Color(0.42, 0.78, 0.47),
	FlockSetupChecklist.REQUIRED: Color(0.90, 0.35, 0.33),
	FlockSetupChecklist.ADVISORY: Color(0.95, 0.72, 0.30),
	FlockSetupChecklist.MANUAL: Color(0.55, 0.68, 0.90),
}

const _STATE_MARKS := {
	FlockSetupChecklist.DONE: "✔",
	FlockSetupChecklist.REQUIRED: "✘",
	FlockSetupChecklist.ADVISORY: "!",
	FlockSetupChecklist.MANUAL: "?",
}

var _config: FlockConfig = null

var _rows: VBoxContainer
var _api_url: LineEdit
var _api_key: LineEdit
var _game_version: LineEdit
var _version_id: LineEdit
var _game_name: LineEdit
var _game_id: LineEdit
var _status: RichTextLabel
var _create_button: Button
var _resolve_button: Button
var _test_button: Button
var _tabs: TabContainer
var _status_row: MarginContainer

## Tab name -> the column its generated fields are drawn into, so a config
## created after the tabs were built can fill them in without a rebuild.
var _tab_columns: Dictionary = {}

## The two places one setting can be shown, so an edit on either tab reaches the
## other. Setup's rows are SHORTCUTS to Connection settings, not settings of their
## own — and two views of one value that can disagree are worse than one view.
##
## [b]Kept as a registry rather than answered by rebuilding the tab.[/b] Repopulating
## Configuration from inside a write would free the very LineEdit whose
## `focus_exited` is running, and take the developer's cursor with it.
var _setup_fields: Dictionary = {}
var _generated_fields: Dictionary = {}

## Set while a request is in flight, so two clicks cannot start two lookups.
var _busy: bool = false

## Latched by a successful connection test. Never inferred — a config that merely
## looks well-formed proves nothing about a server being there.
var _connection_verified: bool = false
var _connection_detail: String = ""

## The game the API key belongs to, once the server has said so.
##
## Never derived from the config — the config holds a key, and which game
## that key opens is the server's answer. Showing it is the one confirmation
## a developer cannot get any other way without leaving the editor.
var _game: Dictionary = {}

## The API key and version name the running resolve looked up, to tell whether
## either changed before its answer came back.
var _looked_up: Array = []


func _init() -> void:
	title = "Flock"
	size = Vector2i(720, 700)
	min_size = Vector2i(560, 480)
	# Hidden rather than freed, so a connection test that already passed is not
	# forgotten the moment the window is closed — that result is the one thing
	# here a developer cannot re-derive by looking.
	close_requested.connect(hide)


func _ready() -> void:
	_build_ui()
	refresh()


# ── Gathering ────────────────────────────────────────────────────────────────

## Everything the checklist needs, read fresh from the project.
##
## The one place in T1 that touches the editor and the filesystem, which is what
## keeps the policy pure.
func gather_facts() -> FlockSetupFacts:
	var facts := FlockSetupFacts.new()
	facts.autoload_registered = ProjectSettings.has_setting(AUTOLOAD_SETTING)
	facts.config_exists = ResourceLoader.exists(CONFIG_PATH)
	facts.connection_verified = _connection_verified
	facts.connection_detail = _connection_detail

	if not facts.config_exists:
		return facts

	if _config == null:
		_config = load(CONFIG_PATH) as FlockConfig
	if _config == null:
		# The path exists but does not hold a FlockConfig — a real state, and one
		# a bare "config found" would have reported as healthy.
		facts.config_exists = false
		return facts

	# [b]A resource whose script is not tool-mode reaches the editor as a
	# PLACEHOLDER: readable properties, uncallable methods.[/b] Calling one aborts
	# this function, which then returns null and takes the panel down with three
	# unrelated-looking errors, none of them naming the cause.
	#
	# [b]`has_method()` cannot detect it[/b] — it answers true, because the method
	# really is declared; only the call fails. `Script.is_tool()` is the actual
	# test. FlockConfig IS `@tool`, so the only way to get here is an editor
	# still holding a copy cached from before that line existed, which a restart
	# clears.
	var script: Script = _config.get_script()
	if script == null or not script.is_tool():
		facts.config_error = ("The editor is holding a non-tool copy of "
			+ "FlockConfig, so its settings cannot be read. Restart the editor.")
		return facts

	facts.config_error = _config.validation_error()
	facts.config_valid = facts.config_error.is_empty()
	facts.version_resolved = not _config.game_version_id.is_empty()
	facts.version_name = _config.game_version
	facts.auto_initialize = _config.auto_initialize
	return facts


## Re-reads the project and redraws. Cheap enough to call after every action.
func refresh() -> void:
	var facts := gather_facts()
	if facts == null:
		# Nothing below can do anything useful with null, and each would raise its
		# own error — three messages for one cause, none of them naming it.
		push_error("[Flock] Could not read the project's setup. "
			+ "Re-enable Flock in Project Settings > Plugins.")
		return
	_sync_fields(facts)
	_draw_checklist(FlockSetupChecklist.build(facts))
	_update_buttons(facts)
	for tab_name: String in _tab_columns:
		_populate_config_tab(tab_name)


# ── Actions ──────────────────────────────────────────────────────────────────

## Creates `flock_config.tres` with whatever the form already holds.
func create_config() -> void:
	if ResourceLoader.exists(CONFIG_PATH):
		_say("A config already exists at %s." % [CONFIG_PATH], FlockSetupChecklist.ADVISORY)
		return

	# [b]Only fields the developer actually typed are written.[/b] The resource
	# declares real defaults — `api_url` is the production endpoint — and writing
	# an empty LineEdit over one replaces a working value with a blank. The
	# config then fails validation on every launch, because `auto_initialize` is
	# on by default, and the developer is left with startup errors caused by the
	# button that was supposed to help.
	var config := FlockConfig.new()
	for field in [["api_url", _api_url], ["api_key", _api_key],
			["game_name", _game_name], ["game_version", _game_version]]:
		var typed: String = (field[1] as LineEdit).text.strip_edges()
		if not typed.is_empty():
			config.set(str(field[0]), typed)

	var error := ResourceSaver.save(config, CONFIG_PATH)
	if error != OK:
		_say("Could not write %s (error %d)." % [CONFIG_PATH, error],
			FlockSetupChecklist.REQUIRED)
		return

	_config = config
	EditorInterface.get_resource_filesystem().scan()

	# Say what is still missing rather than only that a file appeared. The
	# checklist below shows it too, but the line that answers the button press is
	# where a developer looks first.
	var remaining := config.validation_error()
	if remaining.is_empty():
		_say("Created %s." % [CONFIG_PATH], FlockSetupChecklist.DONE)
	else:
		_say("Created %s — %s" % [CONFIG_PATH, remaining], FlockSetupChecklist.ADVISORY)
	refresh()


## Writes the form back to the config resource on disk.
func save_config() -> bool:
	if _config == null:
		return false
	# Same rule as create_config: an empty box is "not typed", never "set this to
	# nothing". Clearing a value on purpose is what the Configuration tab is for,
	# where the field is the config's own rather than a Setup shortcut.
	for field in [["api_url", _api_url], ["api_key", _api_key],
			["game_name", _game_name], ["game_version", _game_version]]:
		var typed: String = (field[1] as LineEdit).text.strip_edges()
		if not typed.is_empty():
			FlockConfigForm.set_setting(_config, str(field[0]), typed)

	var error := ResourceSaver.save(_config, CONFIG_PATH)
	if error != OK:
		_say("Could not save %s (error %d)." % [CONFIG_PATH, error],
			FlockSetupChecklist.REQUIRED)
		return false
	return true


## The one resolve: checks the game this key opens, then bakes the version id.
##
## [b]Both names are settled by one action, and the order is deliberate.[/b] The
## game is read first because it is the more fundamental of the two: a key from
## the wrong game makes the version id wrong as well, and baking one resolved out
## of a project the developer did not name is the failure this whole row exists
## to prevent. So a name that disagrees stops here, before anything is written.
##
## [b]There is no by-name game lookup, and none is needed.[/b] The key identifies
## exactly one game, so the typed name is a claim rather than a query — see
## [method FlockVersionResolver.name_mismatch]. A name nobody typed yet is filled
## in from the answer instead of treated as a disagreement.
func resolve_version() -> void:
	if _busy or _config == null:
		return
	await _resolve()
	# A new key or version name typed while the lookup ran was refused by the
	# busy check above, and the answer was for the old one: look the new one up.
	if not _looked_up.is_empty() \
			and _looked_up != [_config.api_key.strip_edges(), _config.game_version.strip_edges()]:
		await resolve_version()


func _resolve() -> void:
	_looked_up = []
	# Persist before anything that ends in refresh(), or a value typed here and
	# not yet saved is wiped off the screen by the redraw that follows.
	if not save_config():
		return
	_looked_up = [_config.api_key.strip_edges(), _config.game_version.strip_edges()]

	var api_url := _api_url.text.strip_edges()
	var api_key := _api_key.text.strip_edges()
	var name := _game_version.text.strip_edges()
	var typed_game := _game_name.text.strip_edges()

	var problem := FlockVersionResolver.precondition_error(api_url, api_key, name)
	if not problem.is_empty():
		_say(problem, FlockSetupChecklist.REQUIRED)
		return

	# ── The game ───────────────────────────────────────────────────────────────
	_set_busy(true, "Asking which game this key opens…")
	var game_answer := await _request(
		FlockVersionResolver.game_url_for(api_url),
		FlockVersionResolver.headers_for(api_key))

	var game := FlockVersionResolver.read_game(str(game_answer["body"]))
	if game.is_empty():
		_set_busy(false)
		_game = {}
		_connection_verified = false
		_connection_detail = FlockVersionResolver.failure_for(
			int(game_answer["result"]), int(game_answer["status"]),
			str(game_answer["body"]))
		_say(_connection_detail, FlockSetupChecklist.REQUIRED)
		refresh()
		return

	# The server named a game, so the URL and key are proved whatever that name
	# turns out to be. A mismatch below is a wrong KEY, not a broken connection,
	# and reporting it as one would send a developer to check the URL.
	_game = game
	_connection_verified = true
	_connection_detail = "Verified by the game lookup."

	var mismatch := FlockVersionResolver.name_mismatch(typed_game, game)
	if not mismatch.is_empty():
		# Nothing is written. The id is right for the key and wrong for the name,
		# and baking a contradiction is worse than leaving it visible.
		_set_busy(false)
		_say(mismatch, FlockSetupChecklist.REQUIRED)
		refresh()
		return

	if not _adopt_game(game):
		_set_busy(false)
		return

	# ── The version ────────────────────────────────────────────────────────────
	_set_busy(true, "Resolving “%s”…" % [name])
	var answer := await _request(
		FlockVersionResolver.url_for(api_url, name),
		FlockVersionResolver.headers_for(api_key))
	_set_busy(false)

	var id := FlockVersionResolver.read_id(str(answer["body"]))
	if id.is_empty():
		_say(FlockVersionResolver.failure_for(
			int(answer["result"]), int(answer["status"]), str(answer["body"])),
			FlockSetupChecklist.REQUIRED)
		refresh()
		return

	if _looked_up != [_config.api_key.strip_edges(), _config.game_version.strip_edges()]:
		# The key or the version name changed while this lookup ran, so its answer
		# is for the old one and is not written.
		_config.game_id = ""
		return

	_config.game_version_id = id
	if ResourceSaver.save(_config, CONFIG_PATH) != OK:
		_say("Resolved %s but could not save the config." % [id], FlockSetupChecklist.REQUIRED)
		return

	_connection_detail = "Verified by the version lookup."
	_say("%s — resolved and saved: %s" % [
		FlockVersionResolver.describe_game(game), id], FlockSetupChecklist.DONE)
	refresh()


## Writes the game's content code: typed classes for its configs and player
## templates, and constants for its shop items, currencies and achievements.
## [FlockContentCodeGenerator] does the work; this reports it.
func generate_content_code() -> void:
	if _busy:
		return
	if not save_config():
		return

	_set_busy(true, "Reading the game's content…")
	var made := await FlockContentCodeGenerator.generate(self, _config)
	_set_busy(false)
	if not str(made.error).is_empty():
		_say(made.error, FlockSetupChecklist.REQUIRED)
		return
	for warning in made.warnings:
		push_warning(warning)

	var folder := _config.generated_code_path
	var written := FlockContentCodeGenerator.write(folder, made.files)
	if not str(written.error).is_empty():
		_say(written.error, FlockSetupChecklist.REQUIRED)
		return

	EditorInterface.get_resource_filesystem().scan()
	var notes := "" if made.warnings.is_empty() \
		else " %d note(s) in the Output panel." % [made.warnings.size()]
	var with_csharp: bool = made.files.keys().any(func(path): return path.begins_with("csharp/"))
	var build := " Build the C# project to use the C# classes." if with_csharp and written.written > 0 else ""
	_say("Content code in %s: %d file(s) written, %d removed.%s%s" % [
		folder, written.written, written.removed, build, notes], FlockSetupChecklist.DONE)


## Proves the server answers, without changing anything.
func test_connection() -> void:
	if _busy:
		return
	var api_url := _api_url.text.strip_edges()
	var api_key := _api_key.text.strip_edges()

	# [b]Reads the GAME, not a version.[/b] That route needs only the URL and the
	# key — no bearer, no version header — so it tests exactly what this button
	# claims to, and it works before a version name is known. Testing through the
	# by-name lookup instead would fail on a wrong version NAME and report it as a
	# connection problem, sending a developer to check the wrong thing.
	if api_url.is_empty():
		_say("Set the API URL first.", FlockSetupChecklist.REQUIRED)
		return
	if api_key.is_empty():
		_say("Set the API key first.", FlockSetupChecklist.REQUIRED)
		return

	# [b]Persist the form BEFORE doing anything that ends in refresh().[/b] This
	# action finishes by redrawing, and the redraw fills the fields from the
	# config — so a key typed here and not yet saved was read for the request and
	# then wiped off the screen a moment later, looking exactly like the button
	# had deleted it. `resolve_version()` saves first, which is why it never
	# showed the bug. Any action that redraws has to do the same.
	save_config()

	_set_busy(true, "Testing…")
	var answer := await _request(
		FlockVersionResolver.game_url_for(api_url),
		FlockVersionResolver.headers_for(api_key))
	_set_busy(false)

	var status := int(answer["status"])
	var game := FlockVersionResolver.read_game(str(answer["body"]))

	# The server naming the game is the proof. A 2xx that carried nothing usable
	# is not a working connection, whatever the status said.
	_connection_verified = not game.is_empty()
	if _connection_verified:
		_game = game
		_connection_detail = "Connected to %s." % [FlockVersionResolver.describe_game(game)]
		# The same exchange the game resolve makes, so it answers the same
		# question: a key opening a game the developer did not name is the one
		# failure a working connection can still be hiding.
		var mismatch := FlockVersionResolver.name_mismatch(
			_game_name.text.strip_edges(), game)
		if mismatch.is_empty():
			_adopt_game(game)
			_say(_connection_detail, FlockSetupChecklist.DONE)
		else:
			_say(mismatch, FlockSetupChecklist.REQUIRED)
	else:
		_game = {}
		_connection_detail = FlockVersionResolver.failure_for(
			int(answer["result"]), status, str(answer["body"]))
		_say(_connection_detail, FlockSetupChecklist.REQUIRED)
	refresh()


## Writes a resolved game into the config: its id, and its name when nothing was
## typed. Answers false when the write failed, having already said so.
func _adopt_game(game: Dictionary) -> bool:
	if _config == null:
		return false
	_config.game_id = str(game.get("id", ""))
	if _config.game_name.strip_edges().is_empty():
		_config.game_name = str(game.get("name", ""))
	if ResourceSaver.save(_config, CONFIG_PATH) != OK:
		_say("Read the game but could not save %s." % [CONFIG_PATH],
			FlockSetupChecklist.REQUIRED)
		return false
	return true


# ── The request ──────────────────────────────────────────────────────────────

## One edit-time HTTP GET.
##
## Deliberately its own transport rather than [FlockHttpClient]: that one is a
## runtime object wired to a configured client, and the whole point here is to
## work [i]before[/i] a valid configuration exists.
func _request(url: String, headers: PackedStringArray) -> Dictionary:
	return await FlockVersionResolver.request_once(self, url, headers)


# ── Drawing ──────────────────────────────────────────────────────────────────

func _build_ui() -> void:
	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	add_child(root)

	root.add_child(_build_header())

	# The status line lives OUTSIDE the tabs on purpose: an action started on one
	# tab reports somewhere the developer can still see after switching.
	_status_row = MarginContainer.new()
	_status_row.add_theme_constant_override("margin_left", 16)
	_status_row.add_theme_constant_override("margin_right", 16)
	_status_row.add_theme_constant_override("margin_bottom", 6)
	_status = RichTextLabel.new()
	_status.bbcode_enabled = true
	_status.fit_content = true
	_status.scroll_active = false
	_status_row.add_child(_status)
	root.add_child(_status_row)
	# Hidden until there is something to say. An always-present empty box reads as
	# a broken layout rather than as a status line with no status.
	_status_row.visible = false

	_tabs = TabContainer.new()
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tabs.tab_alignment = TabBar.ALIGNMENT_LEFT
	root.add_child(_tabs)

	_tabs.add_child(_build_setup_tab())
	_tabs.add_child(_build_config_tab("Configuration"))
	_tabs.add_child(_build_config_tab("Advanced"))


func _build_header() -> Control:
	var panel := PanelContainer.new()
	var margin := MarginContainer.new()
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	panel.add_child(margin)

	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 12)
	margin.add_child(line)

	var title := Label.new()
	title.text = "Flock"
	title.add_theme_font_size_override("font_size", 20)
	line.add_child(title)

	var version := Label.new()
	version.text = "SDK %s" % [FlockVersion.SDK_VERSION]
	version.add_theme_color_override("font_color", Color(0.62, 0.62, 0.68))
	version.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(version)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(spacer)

	var refresh_button := Button.new()
	refresh_button.text = "Refresh"
	refresh_button.tooltip_text = "Re-read the project and redraw"
	refresh_button.pressed.connect(refresh)
	line.add_child(refresh_button)
	return panel


func _build_setup_tab() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Setup"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED

	var column := _padded_column(scroll)

	var blurb := Label.new()
	blurb.text = ("Everything the SDK needs before its first call. The game version is looked "
		+ "up here and baked into the config, so starting the game never contacts the server.")
	blurb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	blurb.add_theme_color_override("font_color", Color(0.72, 0.72, 0.76))
	column.add_child(blurb)

	column.add_child(_card_heading("Credentials"))

	var form := GridContainer.new()
	form.columns = 2
	form.add_theme_constant_override("h_separation", 10)
	form.add_theme_constant_override("v_separation", 6)
	column.add_child(form)

	# Each of these is the SAME setting as its Connection row on Configuration, so
	# every one writes through to the resource as it is committed and the other tab
	# is updated in place. Anything less makes the two tabs disagree.
	_api_url = _add_field(form, "API URL", "https://api-flock.qwacks.com", "api_url")
	_api_key = _add_field(form, "API key", "flock_...", "api_key")
	_api_key.secret = true
	_game_name = _add_field(form, "Game", "New  (the name in the dashboard)", "game_name")
	_game_id = _add_field(form, "Game id", "resolved for you")
	_game_id.editable = false
	_game_version = _add_field(form, "Game version", "1.0.0  (the name in the dashboard)",
		"game_version")
	_version_id = _add_field(form, "Version id", "resolved for you")
	_version_id.editable = false

	# Both name fields submit into the same action, because there is only one
	# resolve: it checks the game the key opens and then looks the version up.
	for field: LineEdit in [_game_name, _game_version]:
		field.text_submitted.connect(func(_value: String) -> void: await resolve_version())

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	column.add_child(buttons)

	_create_button = Button.new()
	_create_button.text = "Create config"
	_create_button.pressed.connect(create_config)
	buttons.add_child(_create_button)

	_resolve_button = Button.new()
	_resolve_button.text = "Resolve version"
	_resolve_button.tooltip_text = ("Check the game this key opens against the name above, then "
		+ "look the version id up by name — both are written into the config")
	_resolve_button.pressed.connect(func() -> void: await resolve_version())
	buttons.add_child(_resolve_button)

	_test_button = Button.new()
	_test_button.text = "Test connection"
	_test_button.pressed.connect(func() -> void: await test_connection())
	buttons.add_child(_test_button)

	column.add_child(_card_heading("Checklist"))

	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 8)
	column.add_child(_rows)
	return scroll


## One tab of generated settings, grouped exactly as the resource declares them.
##
## Built from [method FlockConfigForm.for_tab] rather than a hand-written list,
## so a field added to [FlockConfig] appears here without anyone remembering to
## add it - and cannot silently go missing.
func _build_config_tab(tab_name: String) -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = tab_name
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED

	var column := _padded_column(scroll)
	_tab_columns[tab_name] = column
	_populate_config_tab(tab_name)
	return scroll


func _populate_config_tab(tab_name: String) -> void:
	var column: VBoxContainer = _tab_columns.get(tab_name)
	if column == null:
		return
	# The controls about to be freed must leave the registry with them, or a later
	# mirror would write into a dying node instead of the one on screen.
	if _config != null:
		for field in FlockConfigForm.for_tab(_config, tab_name):
			_generated_fields.erase(str(field["name"]))
	for child in column.get_children():
		column.remove_child(child)
		child.queue_free()

	if _config == null:
		var empty := Label.new()
		empty.text = "No config yet - create one on the Setup tab."
		empty.add_theme_color_override("font_color", Color(0.72, 0.72, 0.76))
		column.add_child(empty)
		return

	var group := ""
	var form: GridContainer = null
	for field in FlockConfigForm.for_tab(_config, tab_name):
		var field_group := str(field["group"])
		if field_group != group:
			group = field_group
			column.add_child(_card_heading(group))
			form = GridContainer.new()
			form.columns = 2
			form.add_theme_constant_override("h_separation", 10)
			form.add_theme_constant_override("v_separation", 6)
			column.add_child(form)
		_add_config_row(form, field)


## One generated row: a label and whatever editor its declared type calls for.
func _add_config_row(form: GridContainer, field: Dictionary) -> void:
	var property := str(field["name"])
	var kind := str(field["kind"])
	# A resolved value is shown so a project can see what is baked in, and cannot
	# be typed over: an id edited by hand no longer matches the name beside it,
	# and nothing here could report the disagreement.
	var editable := bool(field.get("editable", true))

	var label := Label.new()
	label.text = FlockConfigForm.label_for(property)
	label.tooltip_text = property
	form.add_child(label)

	match kind:
		FlockConfigForm.BOOLEAN:
			var check := CheckBox.new()
			check.button_pressed = bool(_config.get(property))
			check.disabled = not editable
			check.toggled.connect(func(on: bool) -> void: _write(property, on))
			form.add_child(check)
			_generated_fields[property] = check
		FlockConfigForm.NUMBER:
			var limits := FlockConfigForm.range_of(str(field["hint_string"]))
			var spin := SpinBox.new()
			spin.min_value = limits["min"]
			spin.max_value = limits["max"]
			# A float field with no declared step would otherwise snap to whole
			# numbers and silently refuse the value the developer typed.
			var step: float = limits["step"]
			if step <= 0.0:
				step = 1.0 if int(field["type"]) == TYPE_INT else 0.01
			spin.step = step
			spin.allow_greater = limits["or_greater"]
			spin.allow_lesser = limits["or_less"]
			spin.value = float(_config.get(property))
			spin.editable = editable
			spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			spin.value_changed.connect(func(value: float) -> void:
				_write(property, int(value) if int(field["type"]) == TYPE_INT else value))
			form.add_child(spin)
			_generated_fields[property] = spin
		_:
			var edit := LineEdit.new()
			edit.text = str(_config.get(property))
			edit.secret = kind == FlockConfigForm.SECRET
			edit.editable = editable
			edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			if kind == FlockConfigForm.DIRECTORY and FlockConfigForm.empty_is_default(property):
				edit.placeholder_text = "leave empty for the default"
			if not editable:
				edit.placeholder_text = "resolved on the Setup tab"
				edit.tooltip_text = ("Resolved from the name you type on the Setup tab. "
					+ "Typing an id here would leave it disagreeing with that name.")
			else:
				edit.text_submitted.connect(func(value: String) -> void: _write(property, value))
				edit.focus_exited.connect(func() -> void: _write(property, edit.text))
			form.add_child(edit)
			_generated_fields[property] = edit


## Writes one setting and saves, so a field edited here is a field saved.
##
## Saving per edit rather than behind a button: a panel that silently discards
## what you typed when you switch tabs is worse than one that writes eagerly, and
## the resource is small enough that the cost does not matter.
func _write(property: String, value: Variant) -> void:
	if _config == null or _config.get(property) == value:
		return
	# A new address, key or version name leaves the resolved ids naming what the old one
	# found: they are cleared, so nothing reads as resolved, and looked up again.
	var resolve_again := FlockConfigForm.set_setting(_config, property, value)
	if ResourceSaver.save(_config, CONFIG_PATH) != OK:
		_say("Could not save %s." % [CONFIG_PATH], FlockSetupChecklist.REQUIRED)
		return
	# A credential lives on two tabs, so a change on one has to appear on the
	# other. Otherwise the developer fixes it where they are, switches tab, and
	# finds the old value with nothing to say which one is live.
	_mirror(property)
	# The checklist reads the config, so a setting that fixes a row should tick it
	# without the developer having to press Refresh.
	var facts := gather_facts()
	if resolve_again:
		_mirror("game_version_id")
		_sync_fields(facts)
	_draw_checklist(FlockSetupChecklist.build(facts))
	if resolve_again:
		resolve_version()


## Shows one setting's saved value everywhere it appears, except where it is
## being typed.
##
## [b]In place rather than by rebuilding the tab.[/b] Repopulating Configuration
## from inside a write would free the LineEdit whose own `focus_exited` is still
## running and take the cursor with it — so the controls are updated, not
## replaced. A focused field is skipped for the reason [method _fill] gives: it is
## being typed into.
func _mirror(property: String) -> void:
	if _config == null:
		return
	var value: Variant = _config.get(property)
	for registry: Dictionary in [_setup_fields, _generated_fields]:
		var control: Control = registry.get(property)
		if control == null or not is_instance_valid(control) or control.has_focus():
			continue
		if control is LineEdit:
			(control as LineEdit).text = str(value)
		elif control is CheckBox:
			(control as CheckBox).button_pressed = bool(value)
		elif control is SpinBox:
			(control as SpinBox).value = float(value)


func _padded_column(scroll: ScrollContainer) -> VBoxContainer:
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	scroll.add_child(margin)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.add_child(column)
	return column


func _card_heading(text: String) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 2)
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 15)
	box.add_child(label)
	box.add_child(HSeparator.new())
	return box


## One Setup row. Naming the setting it edits is what makes it a shortcut to that
## setting rather than a box whose value only reaches the resource when a button
## happens to be pressed.
func _add_field(form: GridContainer, label_text: String, placeholder: String,
		property: String = "") -> LineEdit:
	var label := Label.new()
	label.text = label_text
	form.add_child(label)

	var edit := LineEdit.new()
	edit.placeholder_text = placeholder
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.custom_minimum_size = Vector2(340, 0)
	form.add_child(edit)

	if not property.is_empty():
		_setup_fields[property] = edit
		# Committed on submit and on leaving the field, exactly like the generated
		# rows — so switching tab cannot discard what was typed, and the Connection
		# row shows it the moment it is committed.
		edit.text_submitted.connect(func(value: String) -> void: _write(property, value))
		edit.focus_exited.connect(func() -> void: _write(property, edit.text))
	return edit


func _sync_fields(facts: FlockSetupFacts) -> void:
	if _config == null:
		return
	# Only overwritten when the field is not being typed into, so a refresh
	# cannot eat a half-entered key — and never blanked, see _fill.
	_fill(_api_url, _config.api_url)
	_fill(_api_key, _config.api_key)
	_fill(_game_name, _config.game_name)
	_fill(_game_version, _config.game_version)
	_version_id.text = _config.game_version_id
	# The stage is the server's to know and is not stored, so it is shown beside
	# the id only while this session has actually asked.
	var stage := str(_game.get("stage", "")) if not _game.is_empty() else ""
	_game_id.text = _config.game_id if stage.is_empty() 		else "%s  (%s)" % [_config.game_id, stage]


## Shows a saved value in a field, without destroying what is in it.
##
## [b]Two rules, both earned.[/b] A focused field is being typed into, so a
## redraw must leave it alone. And a field holding text is never blanked just
## because the config has nothing for it yet — that is the shape of the bug where
## pressing a button appeared to delete the API key: the value had been read for
## the request but not yet saved, so the redraw that followed replaced it with
## the config's empty string.
##
## Actions persist the form before redrawing, which is the real fix; this is what
## stops the next action that forgets from being destructive.
func _fill(field: LineEdit, saved: String) -> void:
	if FlockConfigForm.should_fill(field.has_focus(), saved, field.text):
		field.text = saved


func _draw_checklist(items: Array[Dictionary]) -> void:
	for child in _rows.get_children():
		child.queue_free()

	for item in items:
		var state := str(item.get("state", ""))
		var line := HBoxContainer.new()
		line.add_theme_constant_override("separation", 8)

		var mark := Label.new()
		mark.text = str(_STATE_MARKS.get(state, "•"))
		mark.custom_minimum_size = Vector2(18, 0)
		mark.add_theme_color_override("font_color", _STATE_COLOURS.get(state, Color.WHITE))
		line.add_child(mark)

		var text := VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.add_theme_constant_override("separation", 2)

		var label := Label.new()
		label.text = str(item.get("label", ""))
		label.add_theme_color_override("font_color", _STATE_COLOURS.get(state, Color.WHITE))
		text.add_child(label)

		var detail := Label.new()
		detail.text = str(item.get("detail", ""))
		detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		detail.add_theme_font_size_override("font_size", 12)
		detail.add_theme_color_override("font_color", Color(0.70, 0.70, 0.74))
		text.add_child(detail)

		line.add_child(text)
		_rows.add_child(line)


func _update_buttons(facts: FlockSetupFacts) -> void:
	_create_button.disabled = facts.config_exists or _busy
	_resolve_button.disabled = not facts.config_exists or _busy
	_test_button.disabled = not facts.config_exists or _busy


func _set_busy(busy: bool, message: String = "") -> void:
	_busy = busy
	if not message.is_empty():
		_say(message, FlockSetupChecklist.MANUAL)
	_create_button.disabled = busy or ResourceLoader.exists(CONFIG_PATH)
	_resolve_button.disabled = busy or not ResourceLoader.exists(CONFIG_PATH)
	_test_button.disabled = busy or not ResourceLoader.exists(CONFIG_PATH)


func _say(message: String, state: String) -> void:
	var colour: Color = _STATE_COLOURS.get(state, Color.WHITE)
	_status.text = "[color=#%s]%s[/color]" % [colour.to_html(false), message]
	if _status_row != null:
		_status_row.visible = not message.strip_edges().is_empty()


## Whether the project wants to be warned before running with a broken setup:
## [member FlockConfig.play_mode_guard_enabled], stored on the config so the team
## shares it. With no config there is nothing to hold the switch, so the guard runs.
static func guard_enabled(config: FlockConfig = null) -> bool:
	if config == null and ResourceLoader.exists(CONFIG_PATH):
		config = load(CONFIG_PATH) as FlockConfig
	return config == null or config.play_mode_guard_enabled
