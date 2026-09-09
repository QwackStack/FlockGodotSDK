@tool
class_name FlockSetupChecklist
extends RefCounted

## Turns [FlockSetupFacts] into the ordered rows the setup panel draws.
##
## [b]Pure — no editor calls, no network, no disk.[/b] That is what makes the
## setup policy testable at all: the headless suite has no editor, so a checklist
## that reached for one could never be covered. The panel gathers the facts; this
## decides what they mean.
##
## [b]The order is the fix-it order.[/b] Rows are listed in the sequence a
## developer should act on them, and the list stops at the first row that makes
## the ones after it meaningless — there is nothing useful to say about
## credentials when no config exists to hold them.

## Satisfied.
const DONE := "done"

## A hard blocker: the SDK will not start until it is fixed.
const REQUIRED := "required"

## Worth doing, but the SDK runs without it.
const ADVISORY := "advisory"

## Needs an explicit action before anything can be said — a connection test
## nobody has run is not a failure, it is an unknown.
const MANUAL := "manual"

## Every state, for a caller that wants to render each differently.
const STATES := [DONE, REQUIRED, ADVISORY, MANUAL]


## One row: a stable [code]key[/code] for tests and styling, a short
## [code]label[/code], a [code]state[/code] from the constants above, and a
## [code]detail[/code] written for a developer to act on.
static func row(key: String, label: String, state: String, detail: String) -> Dictionary:
	return {"key": key, "label": label, "state": state, "detail": detail}


## The ordered checklist for these facts.
static func build(facts: FlockSetupFacts) -> Array[Dictionary]:
	var items: Array[Dictionary] = []

	# The install itself. Checked rather than assumed from "the plugin is on",
	# because the editor applies an autoload change a frame late and a session
	# that ended before it landed leaves the plugin enabled and the autoload
	# absent — at which point every `Flock.` call in the project is a null.
	items.append(row("autoload", "Flock autoload",
		DONE if facts.autoload_registered else REQUIRED,
		"Registered." if facts.autoload_registered
			else "Not registered. Disable and re-enable Flock in Project Settings > Plugins."))

	items.append(row("config", "Config resource",
		DONE if facts.config_exists else REQUIRED,
		"Found." if facts.config_exists
			else "No flock_config.tres yet. Create one below."))

	# Nothing after this can be judged without a config to judge.
	if not facts.config_exists:
		return items

	# Credentials and the version are reported separately even though both make
	# validation fail, because they are fixed in completely different ways: one
	# is pasted from the dashboard, the other is looked up by this panel.
	items.append(row("credentials", "API URL and key",
		DONE if _credentials_ok(facts) else REQUIRED,
		"Set." if _credentials_ok(facts) else facts.config_error))

	items.append(row("version", "Game version",
		DONE if facts.version_resolved else REQUIRED,
		("Resolved." if facts.version_resolved
			else "Not resolved. The SDK will not start without it, and several routes answer a "
				+ "misleading \"not found\" rather than saying it is missing. Resolve it below.")))

	items.append(row("connection", "Connection",
		DONE if facts.connection_verified else MANUAL,
		facts.connection_detail if not facts.connection_detail.is_empty()
			else ("Verified." if facts.connection_verified else "Not tested yet.")))

	# With auto-init on there is nothing to add to a scene. With it off, a
	# project that forgets to call initialize() gets a client that never starts
	# and no error saying why — so say it here, where it is still cheap to fix.
	items.append(row("initialization", "Initialization",
		DONE if facts.auto_initialize else ADVISORY,
		"Automatic on startup." if facts.auto_initialize
			else "Auto-initialize is off — call Flock.initialize(config) yourself, or turn it on."))

	return items


## Whether anything in this list blocks the SDK from starting.
static func has_blockers(items: Array[Dictionary]) -> bool:
	for item in items:
		if str(item.get("state", "")) == REQUIRED:
			return true
	return false


## The blocking rows only, for a caller that wants to name them.
static func blockers(items: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for item in items:
		if str(item.get("state", "")) == REQUIRED:
			out.append(item)
	return out


## Credentials are judged on their own, not on whole-config validity, so a
## project whose only problem is an unresolved version does not also get told its
## API key is wrong.
static func _credentials_ok(facts: FlockSetupFacts) -> bool:
	if facts.config_valid:
		return true
	return _only_version_missing(facts)


static func _only_version_missing(facts: FlockSetupFacts) -> bool:
	return facts.config_error.begins_with("game_version_id")
