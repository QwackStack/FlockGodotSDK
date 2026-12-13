@tool
class_name FlockConfigForm
extends RefCounted

## Builds editable fields for a [FlockConfig] from the resource itself.
##
## [b]Generated, not hand-listed.[/b] The config declares 40-odd fields across
## nine groups, and every one of them already carries its type, its range and its
## documentation as export metadata. Re-typing that here would mean a second
## description of the same thing, drifting the moment a field is added — and a
## field silently absent from the panel is exactly the kind of gap this project
## keeps finding. `get_property_list()` is the single source instead.
##
## [b]The mapping is pure; only the widgets are not.[/b] Deciding which kind of
## editor a property needs, and which tab a group belongs on, are both plain
## functions the headless suite covers. Creating the [Control] is the part that
## cannot be tested, and it is the part that contains no decisions.

## Field kinds this form can build. A property that maps to none of them is a
## gap, not a default — see [method field_kind].
const TEXT := "text"
const SECRET := "secret"
const DIRECTORY := "directory"
const FILE := "file"
const BOOLEAN := "boolean"
const NUMBER := "number"

const KINDS := [TEXT, SECRET, DIRECTORY, FILE, BOOLEAN, NUMBER]

## Groups shown on the Configuration tab — what a project must get right before
## anything works.
const PRIMARY_GROUPS := ["Connection", "HTTP", "Initialization"]

## Everything else, on the Advanced tab.
const ADVANCED_GROUPS := ["Offline Cache", "Assets", "Analytics", "Content Code",
	"Editor", "Diagnostics"]

## Godot's own `Resource` members, which are not this SDK's settings.
const _SKIPPED_GROUPS := ["Resource", ""]

## Fields whose value should not be shown in plain text.
const _SECRET_FIELDS := ["api_key"]

## Settings the Setup tab RESOLVES rather than accepts, so the generated tabs
## must not offer a second, conflicting editor for them.
##
## [b]A resolved value typed by hand is an id that no longer matches the name
## beside it[/b] — and nothing can report the disagreement, because a config
## cannot see the dashboard. That is the whole failure the Setup tab's resolve
## exists to prevent, so an editable copy of the answer would reopen it.
##
## [b]Hidden and read-only are different answers, and the split is deliberate.[/b]
## [code]game_id[/code] is dropped: it is purely the answer to
## [code]game_name[/code], never sent on the wire, and there is nothing to do with
## it but read it off the Setup tab. [code]game_version_id[/code] stays visible,
## because it is the one identity field that reaches the server and a project has
## to be able to SEE what is baked in — it simply cannot be typed.
##
## [b]Declared, never inferred.[/b] A rule like "anything ending in _id" would
## have hidden both, and a field silently absent from the panel is exactly the gap
## this form exists to close — so the suite asserts each name here is a real
## property, and that nothing outside these lists lost its editor.
const HIDDEN_FIELDS := ["game_id"]
const READ_ONLY_FIELDS := ["game_version_id"]

## The settings the Setup tab offers as shortcuts, in the order it shows them.
##
## [b]Shortcuts, not a second set of settings.[/b] Every one of these is also a
## row in the Connection group on Configuration, so a value typed on either tab is
## the same value and must appear on both. **Two views of one setting that can
## disagree are worse than one view**: the developer fixes it where they are
## looking, switches tab, and finds the old value staring back with nothing to say
## which is live.
##
## Declared here rather than only in the panel so the suite can assert it — that
## each name is a real setting, that each is editable, and that each really does
## land in [b]Connection[/b] rather than merely existing somewhere.
const SETUP_CREDENTIAL_FIELDS := ["api_url", "api_key", "game_name", "game_version"]

## The settings the resolved [code]game_id[/code] and [code]game_version_id[/code]
## were looked up with. Changing one leaves both naming what the old value found,
## so [method set_setting] clears them and the panel looks them up again.
const RESOLVED_FROM_FIELDS := ["api_url", "api_key", "game_version"]


## Which kind of editor a property needs, or an empty String when this form
## cannot express it.
##
## [b]Empty is a gap to fix, never a fallback to render.[/b] A property quietly
## drawn as text when it is really a range would let a developer type nonsense
## into it; the suite asserts every real config property maps to something, so a
## field with a new type fails a test rather than appearing broken.
static func field_kind(property_name: String, type: int, hint: int) -> String:
	if property_name in _SECRET_FIELDS:
		return SECRET
	match type:
		TYPE_BOOL:
			return BOOLEAN
		TYPE_INT, TYPE_FLOAT:
			return NUMBER if hint == PROPERTY_HINT_RANGE else ""
		TYPE_STRING:
			match hint:
				PROPERTY_HINT_DIR, PROPERTY_HINT_GLOBAL_DIR:
					return DIRECTORY
				PROPERTY_HINT_FILE, PROPERTY_HINT_GLOBAL_FILE, PROPERTY_HINT_SAVE_FILE:
					return FILE
				PROPERTY_HINT_NONE:
					return TEXT
	return ""


## Whether a setting accepts input, or is only shown.
##
## Read-only is not disabled-for-neatness: see [constant READ_ONLY_FIELDS] for why
## a resolved value must not have a second editor.
static func is_editable(property_name: String) -> bool:
	return not (property_name in READ_ONLY_FIELDS)


## Which tab a group belongs on, or an empty String for a group that is not the
## SDK's to show.
static func tab_for_group(group: String) -> String:
	if group in _SKIPPED_GROUPS:
		return ""
	if group in PRIMARY_GROUPS:
		return "Configuration"
	return "Advanced"


## Every SDK setting on a config, as `{name, group, type, hint, hint_string}`.
##
## Godot's own `Resource` properties are dropped, so the form shows the SDK's
## settings and nothing else.
static func describe(config: FlockConfig) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if config == null:
		return out

	var group := ""
	for property in config.get_property_list():
		var usage: int = property["usage"]
		if usage & PROPERTY_USAGE_GROUP:
			group = str(property["name"])
			continue
		if not (usage & PROPERTY_USAGE_EDITOR):
			continue

		var name := str(property["name"])
		if name.begins_with("_") or name == "script" or tab_for_group(group).is_empty():
			continue
		if name in HIDDEN_FIELDS:
			continue

		out.append({
			"name": name,
			"group": group,
			"type": int(property["type"]),
			"hint": int(property["hint"]),
			"hint_string": str(property["hint_string"]),
			"kind": field_kind(name, int(property["type"]), int(property["hint"])),
			"editable": is_editable(name),
		})
	return out


## The settings belonging on one tab, still in declaration order.
static func for_tab(config: FlockConfig, tab: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for field in describe(config):
		if tab_for_group(str(field["group"])) == tab:
			out.append(field)
	return out


## Sets [param property] on [param config]. When it is one of
## [constant RESOLVED_FROM_FIELDS] and its value really changed (spaces aside),
## the resolved ids are cleared too, and this answers true: resolve again.
static func set_setting(config: FlockConfig, property: String, value: Variant) -> bool:
	var stale: bool = property in RESOLVED_FROM_FIELDS \
		and str(config.get(property)).strip_edges() != str(value).strip_edges()
	config.set(property, value)
	if stale:
		config.game_id = ""
		config.game_version_id = ""
	return stale


## `min,max,step` out of a range hint, with a usable step when none was given,
## and whether "or_greater" or "or_less" lets a value past either end.
static func range_of(hint_string: String) -> Dictionary:
	var parts := hint_string.split(",")
	var minimum := float(parts[0]) if parts.size() > 0 else 0.0
	var maximum := float(parts[1]) if parts.size() > 1 else 100.0
	var step := float(parts[2]) if parts.size() > 2 else 0.0
	var flags := Array(parts).map(func(part: String) -> String: return part.strip_edges())
	return {"min": minimum, "max": maximum, "step": step,
		"or_greater": flags.has("or_greater"), "or_less": flags.has("or_less")}


## Whether leaving a setting empty gives its default: so exactly when the
## default is empty (an empty cache folder means the one under user://).
static func empty_is_default(property_name: String) -> bool:
	return str(FlockConfig.new().get(property_name)).is_empty()


## Whether a redraw may replace what is currently in a field.
##
## [b]Pure, and here rather than in the panel for the reason this whole file
## exists:[/b] the headless suite cannot focus a [LineEdit] or press a button, so
## a rule living inside the panel could only ever be asserted as "the function
## exists" — which is exactly the vacuous test this replaced.
##
## Two rules, both earned by a real bug. A focused field is being typed into, so
## a redraw leaves it alone. And a field holding text is never blanked merely
## because the config has nothing saved for it yet: that is the shape of the
## defect where pressing Test connection appeared to delete the API key — the
## value had been read for the request but not saved, so the redraw that followed
## replaced it with the config's empty string.
static func should_fill(focused: bool, saved: String, current: String) -> bool:
	if focused:
		return false
	if saved.is_empty() and not current.strip_edges().is_empty():
		return false
	return true


## A property name as a label: `retry_base_delay_seconds` -> `Retry base delay
## seconds`. Matches how the inspector presents the same field, so the panel and
## the inspector do not look like two different settings.
static func label_for(property_name: String) -> String:
	var words := property_name.replace("_", " ").strip_edges()
	return words.substr(0, 1).to_upper() + words.substr(1) if not words.is_empty() else ""
