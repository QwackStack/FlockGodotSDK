@tool
class_name FlockSetupClassifier
extends RefCounted

## Decides what pressing Play should do when the SDK is not set up.
##
## [b]Pure — no editor calls.[/b] Same reason as [FlockSetupChecklist]: the
## headless suite has no editor, and a policy that reached for one could not be
## covered at all. The plugin gathers facts and acts on the verdict; this decides
## what the verdict is.
##
## [b]Why a verdict rather than "just let them run".[/b] Without a resolved
## `game_version_id` the SDK refuses to initialize, and several routes answer a
## misleading "not found" instead of saying what is wrong — so a project that
## runs anyway spends its debugging time on the wrong question. Saying so at the
## moment Play is pressed costs one dialog and saves that.

## Nothing to say — run.
const OK := "ok"

## Run, but say something first. Used for anything the SDK survives.
const WARN := "warn"

## Do not run. Used only where the SDK provably cannot start.
const BLOCK := "block"


## The verdict for these facts.
##
## [param guard_enabled] is the project's own opt-out. A developer who has turned
## the guard off is never interfered with, whatever the facts say — that is the
## first rule, checked before anything else, because a guard a project cannot
## switch off is a guard it will work around.
static func classify(facts: FlockSetupFacts, guard_enabled: bool = true) -> String:
	if not guard_enabled:
		return OK

	# A project with no config at all is not necessarily broken: the SDK is
	# offline-safe and a project may be using Flock in one scene it is not
	# currently running. Blocking that would be wrong; saying nothing would let a
	# genuine "I forgot" run silently.
	if not facts.config_exists:
		return WARN

	# The autoload is the install. Without it, every `Flock.` reference in the
	# project is a null and the failure surfaces far from the cause.
	if not facts.autoload_registered:
		return BLOCK

	# The one hard blocker in the config: initialize() refuses without it, so the
	# run cannot do anything the developer intended.
	if not facts.version_resolved:
		return BLOCK

	# Anything else validation rejects also stops initialize(), so it blocks too.
	if not facts.config_valid:
		return BLOCK

	# Everything the SDK needs is present. An untested connection and a manual
	# initialize() are both legitimate ways to ship, so neither is worth a word.
	return OK


## A one-line reason for the verdict, written for the dialog that shows it.
##
## Returns an empty String for [constant OK], so a caller can use emptiness as
## "nothing to say" rather than checking the verdict twice.
static func reason(facts: FlockSetupFacts, guard_enabled: bool = true) -> String:
	match classify(facts, guard_enabled):
		BLOCK:
			if not facts.autoload_registered:
				return ("The Flock autoload is not registered, so every Flock call in this "
					+ "project would be null. Disable and re-enable Flock in "
					+ "Project Settings > Plugins.")
			if not facts.version_resolved:
				return ("Flock has no game version. The SDK will not start without one, and "
					+ "several routes answer a misleading \"not found\" rather than saying it "
					+ "is missing. Open Project > Tools > Flock > Open Flock setup to resolve it.")
			return "Flock cannot start: " + facts.config_error
		WARN:
			return ("No flock_config.tres was found, so Flock will start uninitialized. "
				+ "Open Project > Tools > Flock > Open Flock setup to create one.")
	return ""
