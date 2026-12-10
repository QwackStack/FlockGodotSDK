class_name FlockEventSpool
extends RefCounted

## Analytics events and log entries held on disk until they reach the server.
##
## [codeblock]
## spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, body))
## var batch := spool.take(FlockSpooledEvent.KIND_EVENT, 50)
## # … send it …
## spool.drop(FlockSpooledEvent.KIND_EVENT, batch.size())
## [/codeblock]
##
## [b]State, not cache — so it lives under
## [constant FlockSnapshotStore.STATE_SCOPE].[/b] Everything else this SDK keeps
## on disk is a copy of something the server can re-answer, and the store puts
## the game version first so a new build drops the previous one's copies. A
## spooled event exists nowhere else: the server has never seen it, and deleting
## it does not cost a request, it loses the data. Up to 0.9.0 the command queue
## made exactly this mistake and a version bump silently ate a player's unsent
## writes; this surface is built the other way round from the start.
##
## [b]Deliberately NOT player-scoped, which is where it diverges from
## [FlockCommandProvider]'s queue — and the reason is measured, not stylistic.[/b]
## The command queue has to be scoped per player because those routes carry no
## bearer and the server identifies the row from `player_data_id` alone, so
## nothing server-side would refuse a replay made during someone else's session.
## An analytics event is different: `player_id` travels [i]in the body[/i]. An
## event recorded by one player and drained during another's session is still
## attributed to whoever recorded it, because the attribution is data rather than
## a property of whichever session happens to be open. Scoping it per player
## would buy nothing and would strand a signed-out player's events where the next
## drain could not see them.
##
## [b]The exception is an event recorded before anyone signed in[/b], which has
## no `player_id` to carry. Those are attributed to whoever authenticates next,
## which is right on a single-player device and
## over-attributes on a shared one. Recorded as a caveat rather than solved,
## because the alternative is discarding events a player legitimately generated
## before signing in. Log entries are never affected: `LogEventRequest` carries
## no player at all.
##
## [b]Bounded, unlike the snapshot store.[/b] Snapshots are unbudgeted because
## each one replaces the last; a spool only grows while the server is
## unreachable, so a long offline stretch would otherwise fill a player's disk.
## Oldest entries are dropped first — a cap that discarded the newest would make
## the spool useless exactly when it is doing its job.
##
## [b]Kept per launch[/b], in this launch's own folder under its game's scope
## ([FlockAnalyticsLaunches]): an entry is only ever sent to the game it was
## recorded for, since another game's backend has never seen the player and
## refuses the entry; and two copies of one game running at once never write over
## each other's spool. A launch that has ended hands its entries to the next one.

const _SPOOL_KEY := FlockAnalyticsState.SPOOLED_EVENTS_KEY

var _cache: FlockCache
var _scope: String
var _max_entries: int
var _verbose: bool

var _entries: Array[FlockSpooledEvent] = []
var _loaded: bool = false

## Entries dropped to stay under the cap since the SDK started. Diagnostics only
## — a game that sees this climbing is losing telemetry, which is worth being
## able to see rather than guess at.
var dropped_to_cap: int = 0


## [param scope] is where the spool is written — [method
## FlockAnalyticsLaunches.own_scope]. An empty one keeps nothing.
func _init(cache: FlockCache, scope: String, max_entries: int,
		verbose_logging: bool = false) -> void:
	_cache = cache
	_scope = scope
	_max_entries = max(0, max_entries)
	_verbose = verbose_logging


## Where the spool is written: this launch's folder, and not version-scoped — see
## the class note.
func scope() -> String:
	return _scope


## Moves the spool to [param scope], writing every entry it holds there. For a
## launch that had to move into a new folder ([method FlockAnalyticsLaunches.keep_alive]),
## and with an empty scope for one that let go of its folder: what it still holds
## then stays in memory, and nothing is written into a folder another launch may
## be taking over.
func move_to(scope: String) -> void:
	_load()
	_scope = scope
	if not _entries.is_empty():
		_persist()


## Adds entries an ended launch left, as rows of [method FlockSpooledEvent.to_dict],
## after the ones already here, keeping the cap by dropping the oldest. Answers
## whether they reached disk.
##
## [b]All or nothing.[/b] When the save fails the spool is put back as it was: the
## ended launch keeps those entries for a later launch, and an entry held in both
## places would be sent twice.
func add_rows(rows: Array) -> bool:
	if not is_enabled() or _scope.is_empty():
		return false
	_load()
	var before := _entries.duplicate()
	var dropped_before := dropped_to_cap
	for item in rows:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var entry := FlockSpooledEvent.from_dict(item)
		if entry != null:
			_entries.append(entry)
	while _entries.size() > _max_entries:
		_entries.remove_at(0)
		dropped_to_cap += 1
	if _persist():
		return true
	_entries = before
	dropped_to_cap = dropped_before
	return false


## Whether the spool can hold anything at all.
##
## False when there is no cache to write through or the cap is zero, which is how
## a project turns spooling off entirely. Checked [b]before[/b] a caller builds
## an expensive entry, so an error storm does not pay to walk a stack trace for
## something that would be discarded on arrival.
##
## A spool with no folder to write into (an empty scope) is still enabled: it holds
## its entries in memory and drains them, and only what is unsent at quit is lost.
func is_enabled() -> bool:
	return _cache != null and _cache.is_enabled() and _max_entries > 0


## Whether the spool is at its cap, so the next add evicts something.
func is_full() -> bool:
	_load()
	return _entries.size() >= _max_entries


## How many entries are waiting, of [param kind] or of every kind when empty.
func count(kind: String = "") -> int:
	_load()
	if kind.is_empty():
		return _entries.size()
	var total := 0
	for entry in _entries:
		if entry.kind == kind:
			total += 1
	return total


## The entries recorded before [param recorded_before] (an ISO time, as the entries
## carry it): how many events and log entries, and when the oldest of them was ("" for
## none).
func waiting_from_before(recorded_before: String) -> Dictionary:
	_load()
	var out := {"events": 0, "log_events": 0, "oldest_at": ""}
	var before := _comparable_time(recorded_before)
	for entry in _entries:
		var at := str(entry.body.get("timestamp", ""))
		if at.is_empty() or _comparable_time(at) >= before:
			continue
		out["events" if entry.kind == FlockSpooledEvent.KIND_EVENT else "log_events"] += 1
		if out["oldest_at"].is_empty() or _comparable_time(at) < _comparable_time(out["oldest_at"]):
			out["oldest_at"] = at
	return out


## [param at] in one form whichever way it was written, `2026-12-10 08:00:00` or
## `2026-12-10T08:00:00Z` (both UTC), so two times compare as text in time order.
static func _comparable_time(at: String) -> String:
	return at.replace("T", " ").trim_suffix("Z")


## Spools one entry, evicting the oldest when the cap is reached.
##
## Returns false when it did not reach disk, so a caller holding data that exists
## nowhere else can say so rather than reporting a success it did not get.
func add(entry: FlockSpooledEvent) -> bool:
	if entry == null or not is_enabled():
		return false
	_load()
	_entries.append(entry)
	while _entries.size() > _max_entries:
		_entries.remove_at(0)
		dropped_to_cap += 1
	return _persist()


## The next [param limit] entries of [param kind], oldest first, without
## removing them.
##
## [b]Taken rather than popped[/b], because an entry must not leave the spool
## until the server has answered for it. A drain that removed entries up front
## would lose the batch it was sending the moment the send failed.
func take(kind: String, limit: int) -> Array[FlockSpooledEvent]:
	_load()
	var batch: Array[FlockSpooledEvent] = []
	for entry in _entries:
		if entry.kind != kind:
			continue
		batch.append(entry)
		if batch.size() >= limit:
			break
	return batch


## Removes the oldest [param howmany] entries of [param kind], after the server
## has taken them.
func drop(kind: String, howmany: int) -> bool:
	if howmany <= 0:
		return true
	_load()
	var removed := 0
	var kept: Array[FlockSpooledEvent] = []
	for entry in _entries:
		if entry.kind == kind and removed < howmany:
			removed += 1
			continue
		kept.append(entry)
	_entries = kept
	return _persist()


## Removes exactly [param entries], by identity.
##
## [b]Not [method drop], which removes the oldest N of a kind.[/b] A drain can
## legitimately skip an entry — one still waiting for a player is not sendable
## yet — so the batch that was sent is no longer guaranteed to be the head of the
## spool. Removing by count would then delete a held entry and keep a delivered
## one, silently swapping which data is lost.
func remove(entries: Array[FlockSpooledEvent]) -> bool:
	if entries.is_empty():
		return true
	_load()
	var kept: Array[FlockSpooledEvent] = []
	for entry in _entries:
		if not entries.has(entry):
			kept.append(entry)
	_entries = kept
	return _persist()


## Counts one answered failure against every entry in [param batch].
##
## Only answered exchanges reach here — see [member FlockSpooledEvent.attempts].
func count_failed_send(batch: Array[FlockSpooledEvent]) -> void:
	for entry in batch:
		entry.attempts += 1
	_persist()


## Attributes every unattributed event to [param player_id].
##
## Answers how many were retagged, so a caller can log it rather than guessing
## whether anything happened.
func attribute_orphans(player_id: String) -> int:
	if player_id.is_empty():
		return 0
	_load()
	var tagged := 0
	for entry in _entries:
		if entry.needs_player():
			entry.attribute_to(player_id)
			tagged += 1
	if tagged > 0:
		_persist()
	return tagged


## Whether [param entry] is still queued (not sent, dropped or erased since).
func holds(entry: FlockSpooledEvent) -> bool:
	_load()
	return _entries.has(entry)


## Drops everything. Used by a game clearing its local data
## ([method FlockAnalyticsProvider.clear_local_data]); withdrawing consent stops
## collection and sending but erases nothing.
func clear() -> void:
	_load()
	_entries = []
	_persist()


# ── Internals ────────────────────────────────────────────────────────────────

## Reads the spool off disk once per run.
##
## Every read failure is a miss and leaves an empty spool, matching
## [FlockSnapshotStore]: a spool that cannot be read is telemetry lost, never an
## error a game has to handle.
func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_entries = []
	# Checks is_enabled(), not just the cache: a project that has turned spooling
	# off with a cap of zero must not have entries from a previous build's spool
	# resurface and start draining. "Off" has to mean holding nothing, not merely
	# accepting nothing.
	if not is_enabled() or _scope.is_empty():
		return
	var hit := _cache.store().read(_scope, _SPOOL_KEY)
	if not hit.found:
		return
	for item in rows_from_saved(hit.data):
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var entry := FlockSpooledEvent.from_dict(item)
		if entry != null:
			_entries.append(entry)


func _persist() -> bool:
	if _cache == null or not _cache.is_enabled() or _scope.is_empty():
		return false
	var rows: Array = []
	for entry in _entries:
		rows.append(entry.to_dict())
	return _cache.store().write(_scope, _SPOOL_KEY, rows)


## The rows a spool file holds: the plain array it is written as. Anything else is
## no rows.
##
## Plain JSON has one kind of number, so a whole number comes back as a decimal:
## [method FlockSpooledEvent.from_dict] turns it back into an integer.
static func rows_from_saved(data: Variant) -> Array:
	return data if typeof(data) == TYPE_ARRAY else []


func _log(message: String) -> void:
	if _verbose:
		print("[Flock] analytics spool: %s" % [message])
