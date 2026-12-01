class_name FlockConsentStore
extends RefCounted

## Whether the player has agreed to analytics being collected.
##
## [b]Two modes, and which one is in play is a project's decision rather than a
## player's.[/b] With [member FlockConfig.analytics_require_explicit_consent]
## off — the default, matching the rest of this SDK — collection is on and this
## store answers true without reading anything. With it on, nothing is collected,
## written to disk, or sent until [method grant] is called, which is the shape a
## GDPR-style opt-in flow needs.
##
## [b]The decision is state, not cache.[/b] A player who opted out and finds
## themselves opted back in after a game update has been failed in a way that is
## hard to notice and expensive to have got wrong, so it lives under
## [constant FlockSnapshotStore.STATE_SCOPE] like the spool and is never pruned.
##
## [b]Kept for the install, not per game[/b]
## ([method FlockAnalyticsState.install_scope]), unlike the spool. It is the
## player's privacy decision on this device: one who opted out must not find
## themselves opted back in because the game's API URL or API key changed.
##
## [b]Defaults to withheld when it cannot be read.[/b] An unreadable consent file
## under an opt-in policy answers "not granted" — the same pessimistic-default
## rule the editor panel's facts follow. Guessing the permissive answer because
## the disk was unreadable is the one mistake this class must not make.

const _CONSENT_KEY := FlockAnalyticsState.CONSENT_KEY

var _cache: FlockCache
var _require_explicit: bool

## The player's decision, or null when they have never made one.
##
## [b]Tri-state, and the third state is why.[/b] With consent not required, a
## project that has never asked is collecting — but a game may still offer an
## opt-out toggle, and a player who uses it must actually stop being collected.
## A plain bool cannot tell "no decision, so the project default applies" from
## "decided no", so [method withdraw] on a project that does not require consent
## would compare false against false, report nothing changed, and silently do
## nothing at all. Found by the live sweep: an entry survived a withdrawal.
var _decision: Variant = null
var _loaded: bool = false


func _init(cache: FlockCache, require_explicit: bool) -> void:
	_cache = cache
	_require_explicit = require_explicit


## Whether this project asks the player before collecting anything.
func requires_explicit_consent() -> bool:
	return _require_explicit


## Whether the player has granted or withdrawn, as opposed to never answered.
func has_decision() -> bool:
	_load()
	return _decision != null


## Whether collection is permitted right now.
func is_granted() -> bool:
	_load()
	if _decision != null:
		# An explicit decision always wins, in both directions and under either
		# policy. Ignoring a withdrawal because the project does not require
		# consent would make the opt-out button a no-op.
		return bool(_decision)
	return not _require_explicit


## Records that the player agreed. Answers whether the decision changed, so a
## caller can raise [signal FlockEvents.consent_changed] only when it did.
func grant() -> bool:
	return _record(true)


## Records that the player declined or withdrew.
##
## [b]Withdrawing does not itself delete anything[/b] — the provider drops the
## live session and its marker, because those are its to own, and erasing what
## was already spooled is a separate request
## ([method FlockAnalyticsProvider.clear_local_data]). Keeping the two apart means
## this class stays a pure decision and the deletion is visible where it happens.
func withdraw() -> bool:
	return _record(false)


## Reads the saved decision again: another copy of the game running beside this one
## may have recorded one since. Keeps the decision in force when none can be read.
func read_again() -> void:
	var saved: Variant = _read_saved()
	if saved != null:
		_decision = saved
		_loaded = true


# ── Internals ────────────────────────────────────────────────────────────────

## Named `_record` rather than `_set`, which is not a style choice: `_set` is an
## [Object] virtual (`_set(StringName, Variant) -> bool`), and declaring one with
## a different signature is a hard parse error that takes every dependent script
## down with it. The same class of trap as a class constant shadowing a global —
## check a new private helper's name against Object's virtuals.
func _record(value: bool) -> bool:
	var before := is_granted()
	_decision = value
	if _cache != null and _cache.is_enabled():
		_cache.store().write(_scope(), _CONSENT_KEY, {"granted": value})
	# Compared against what collection actually WAS, not against the stored
	# decision: recording the first explicit "yes" on a project that was already
	# collecting changes nothing observable, and should not claim it did.
	return before != value


func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_decision = _read_saved()


## The saved decision, or null when none is saved or it cannot be read.
func _read_saved() -> Variant:
	if _cache == null or not _cache.is_enabled():
		return null
	var hit := _cache.store().read(_scope(), _CONSENT_KEY)
	if not hit.found or typeof(hit.data) != TYPE_DICTIONARY:
		return null
	# Explicit null check rather than get(key, false): a key present holding null
	# hands the null straight back, and bool(null) is false only by accident. A
	# stored null therefore stays "never decided" rather than becoming a refusal.
	var raw: Variant = (hit.data as Dictionary).get("granted")
	return null if raw == null else bool(raw)


func _scope() -> String:
	return FlockAnalyticsState.install_scope()
