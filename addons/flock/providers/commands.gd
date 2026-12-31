class_name FlockCommandProvider
extends FlockProviderBase

## Writing to a player's saved data, granting currency and unlocking achievements,
## with the offline write queue behind them. Internal: the [FlockPlayerProvider]
## owns one and a game reaches these calls through it, as [code]Flock.player[/code].
##
## [b]Three of the four commands survive being offline.[/b] A write made with no
## server to send it to is queued on disk and replayed when one is reachable.
## Granting funds is the exception and fails instead: money is never queued.
##
## [b]Every command needs a signed-in player[/b], whose token goes with it, and the
## queue is scoped per player, so one player's writes are never replayed under
## another's sign-in.

## The feature segment of the scope this provider writes. The client names it when
## it moves a queue an earlier version kept per game version — see
## [method FlockSnapshotStore.migrate_legacy_state] — so the two cannot drift.
const _STATE_LEAF := "command"

## The one key it stores. Not a cached response — see [method clear_pending_writes].
const _PENDING_KEY := "pending_writes"

## The fix a grant answers when it may have gone through: see [method _outcome_unknown].
const _FIX_GRANT_OUTCOME_UNKNOWN := "The outcome is unknown: the funds may have been granted, and " \
	+ "a grant is never sent again on its own. Before granting them again, read the player's wallet " \
	+ "with `Flock.player.get_wallet()`: it now comes from the server."

## The player template whose row [method add_game_funds] credits.
const _TAG_CURRENCY := "currency"

## The player template whose row [method unlock_achievement] writes into.
const _TAG_ACHIEVEMENT := "achievement"

## How many answered failures a queued write may collect before it is dropped.
##
## [b]A backstop, not a policy[/b] — see [member FlockPendingCommand.attempts]
## for why it exists and why only an answered exchange counts. A failure that
## passes on its own (a 5xx, 408 or 429) does not count either, nor does a refusal of
## the game's key or version, so neither an outage nor a wrong version of any length
## costs a player's writes; this is low enough that one the classifier
## misread eventually stops holding up everything behind it.
const _MAX_REPLAY_ATTEMPTS := 50

## The player provider that owns this one, held weakly: it holds this provider,
## and two objects holding each other would never be freed.
var _player_ref: WeakRef = null

## The player provider this one writes through to, or null once it is gone. Not
## typed: the player provider names this class, and two scripts that name each
## other are left loaded at exit.
var _player: RefCounted:
	get:
		return _player_ref.get_ref() if _player_ref != null else null
	set(value):
		_player_ref = weakref(value) if value != null else null

## Oldest first; index 0 is the head. An [Array], not a queue type, because it is
## persisted as a list and read back the same way.
var _pending: Array[FlockPendingCommand] = []
var _queue_loaded: bool = false

## The player the loaded queue belongs to. Compared against the live id on every
## touch, so one player's writes can never be sent during another's session.
var _queue_player_id: String = ""

## The replay running for each player's queue: one player's never waits for another's.
var _running_flushes: Dictionary = {}


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null, player: RefCounted = null) -> void:
	super(http, session, events, cache)
	_player = player

	# Replay on the two edges that can make a stalled queue deliverable: the
	# transport deciding it is no longer offline, and a player signing in.
	#
	# Both are existing signals, so there is no polling and no per-frame work —
	# the offline latch expires on a timer of its own and reports the lapse even
	# when the game is making no requests at all, which is exactly the moment a
	# queued write becomes worth retrying.
	if _events != null:
		_events.offline_changed.connect(_on_offline_changed)
		_events.signed_in.connect(_on_signed_in)


# ── Commands ─────────────────────────────────────────────────────────────────

## See [method FlockPlayerProvider.update_player_data], which a game calls.
func update_player_data(player_data_id: String, fields: Dictionary) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")

	return _send_queueable("update_player_data",
		{"player_data_id": player_data_id, "data": FlockProviderBase._normalize(fields)},
		"Update player data", player_data_id, fields)


## See [method FlockPlayerProvider.update_player_data_field], which a game calls.
func update_player_data_field(player_data_id: String, key: String, value: Variant) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")
	if key.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A field name is required.")

	return _send_queueable("update_player_data_key",
		{"player_data_id": player_data_id, "key": key, "value": _normalize(value)},
		"Update player data field", player_data_id, {key: value})


## See [method FlockPlayerProvider.add_game_funds], which a game calls.
func add_game_funds(currency: String, amount: int, currency_template_id: String = "") -> FlockRequest:
	if currency.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A currency name is required.")
	if amount <= 0:
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT,
			"Funds must be a positive amount; the server refuses anything else.")
	if _player == null:
		return FlockRequest._failed(
			FlockError.NOT_INITIALIZED, "The player surface is unavailable; cannot resolve the wallet.")

	# Checked before resolving the wallet as well as after. Resolving reads the
	# player's rows, which is itself a request — so with no server to reach, a
	# check only on the far side would spend a full timeout and then report that
	# timeout, when the answer was already known and is a different one: money is
	# not queued. The second check stays because the latch can arm during the
	# resolve.
	if _http.is_likely_offline():
		return FlockRequest._completed_with(FlockResult.failure(_money_needs_network()))

	var out := FlockRequest.new()
	_resolve_row(currency_template_id, _TAG_CURRENCY, "currency wallet",
		func(row: FlockPlayerData) -> void:
			# Cancelled while the wallet was read: the game was told nothing was granted.
			if out.is_done():
				return
			if _http.is_likely_offline():
				out._complete(FlockResult.failure(_money_needs_network()))
				return
			# Checked once the wallet is read, so a write queued during the read counts too.
			if pending_write_count() > 0:
				out._complete(FlockResult.failure(_grant_behind_queued_writes()))
				return
			_when_done(_post("add_game_funds",
					{"player_data_id": row.id, "currency": currency, "amount": amount},
					"Add game funds", out, true),
				func(result: FlockResult) -> void:
					if not result.ok and _outcome_unknown(result.error):
						# The wallet the fix tells the game to read must be the server's.
						result.error.fix = _FIX_GRANT_OUTCOME_UNKNOWN
						result.error.outcome_unknown = true
						if _player != null:
							_player.clear_player_data_cache()
					out._complete(result)),
		out)
	return out


## See [method FlockPlayerProvider.unlock_achievement], which a game calls.
func unlock_achievement(achievement_name: String) -> FlockRequest:
	if achievement_name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "An achievement name is required.")
	if _player == null:
		return FlockRequest._failed(
			FlockError.NOT_INITIALIZED, "The player surface is unavailable; cannot resolve the row.")

	var out := FlockRequest.new()
	_resolve_row("", _TAG_ACHIEVEMENT, "achievements row",
		func(row: FlockPlayerData) -> void:
			# Cancelled while the row was read: the game was told nothing was unlocked.
			if out.is_done():
				return
			# Nothing is overlaid locally: the server decides what an unlock
			# writes into the row (it stamps the time), so there is no value the
			# SDK could show in the meantime that would turn out to be right.
			_when_done(_send_queueable("unlock_achievement",
					{"player_data_id": row.id, "achievement_name": achievement_name},
					"Unlock achievement", row.id, {}, out),
				func(result: FlockResult) -> void: out._complete(result)),
		out)
	return out


# ── The offline queue ────────────────────────────────────────────────────────

## See [method FlockPlayerProvider.flush_pending_writes], which a game calls.
func flush_pending_writes() -> FlockRequest:
	_load_queue()
	if _running_flushes.has(_queue_player_id):
		return FlockRequest._following(_running_flushes[_queue_player_id])
	if _pending.is_empty() or _http.is_likely_offline():
		return FlockRequest._succeeded(FlockFlushResult.new())

	var live := _live_write_under_way()
	if live != null:
		# Still being sent, and older than what is queued, so it goes first.
		var once_sent := FlockRequest.new()
		live.completed.connect(func(_earlier: FlockResult) -> void:
			_when_done(flush_pending_writes(), func(result: FlockResult) -> void: once_sent._complete(result)),
			CONNECT_ONE_SHOT)
		return once_sent

	# Held in a local: a replay that finishes at once leaves _running_flushes first.
	var out := FlockRequest.new()
	_running_flushes[_queue_player_id] = out
	_flush_next(out, FlockFlushResult.new())
	# A handle of the caller's own: cancelling it must not end the replay for others.
	return FlockRequest._following(out)


## See [method FlockPlayerProvider.pending_write_count], which a game calls.
func pending_write_count() -> int:
	_load_queue()
	return _pending.size()


## See [method FlockPlayerProvider.clear_pending_writes], which a game calls.
func clear_pending_writes() -> void:
	_load_queue()
	var discarded := _pending
	_pending = []
	_persist_queue()
	if _player != null:
		for entry in discarded:
			_player._evict_player_cache_by_row(entry.player_data_id)


# ── Internals: sending ───────────────────────────────────────────────────────

## Sends a command, or queues it when there is no server to send it to — or when
## the player's earlier writes are still queued, so this one cannot overtake them
## and be overwritten by an older value when they replay.
##
## Refused while nobody is signed in: a queue belongs to a player, and one kept for
## no player would never be replayed. [param caller] is as [method _post] takes it.
##
## [b]One live write of a player at a time.[/b] Each waits until the one before it
## has finished, retries included, so an older write the transport sends again
## cannot land after a newer one and overwrite it. Offline nothing waits: a write is
## saved in the queue at once, and so is any still waiting, the oldest first.
func _send_queueable(endpoint_key: String, body: Dictionary, context: String,
		player_data_id: String, overlay: Dictionary, caller: FlockRequest = null) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in(context)
	if _goes_into_the_queue():
		_queue_waiting_writes()
		return _send_or_queue(endpoint_key, body, context, player_data_id, overlay, caller, null)
	var sign_in := _session._sign_in_number()
	var before := _live_write_under_way()
	var finished := FlockRequest.new()
	_last_live_writes[_session.player_id()] = finished
	if before == null:
		return _send_or_queue(endpoint_key, body, context, player_data_id, overlay, caller, finished)

	var out := FlockRequest.new()
	var held_by_game := caller if caller != null else out
	var waiting := WaitingWrite.new()
	waiting.sign_in = sign_in
	waiting.held_by_game = held_by_game
	waiting.out = out
	waiting.entry = FlockPendingCommand.make(endpoint_key, body, context, player_data_id)
	waiting.overlay = overlay.duplicate(true)
	_waiting_writes.append(waiting)
	before.completed.connect(func(_earlier: FlockResult) -> void:
		_waiting_writes.erase(waiting)
		if waiting.is_queued:
			finished._complete(FlockResult.success())
			return
		if held_by_game.is_done():
			# Cancelled while it waited: the game was told nothing was written.
			finished._complete(FlockResult.success())
			return
		if _session._sign_in_number() != sign_in:
			finished._complete(FlockResult.success())
			out._complete(FlockResult.fail(FlockError.CANCELLED,
				"%s: the player signed out or changed while the write waited for the one before it, so nothing was sent." % [context]))
			return
		_when_done(_send_or_queue(endpoint_key, body, context, player_data_id, overlay, held_by_game, finished),
			func(result: FlockResult) -> void: out._complete(result)),
		CONNECT_ONE_SHOT)
	return out


## A live write waiting for the one before it.
class WaitingWrite extends RefCounted:
	var sign_in: int = 0
	var held_by_game: FlockRequest = null
	var out: FlockRequest = null
	var entry: FlockPendingCommand = null
	var overlay: Dictionary = {}
	## It went into the queue instead of waiting on.
	var is_queued: bool = false


## Oldest first.
var _waiting_writes: Array[WaitingWrite] = []


## Puts every write waiting its turn into the queue, oldest first, so none is lost if
## the game closes before then.
func _queue_waiting_writes() -> void:
	var waiting := _waiting_writes
	_waiting_writes = []
	for write in waiting:
		if write.sign_in != _session._sign_in_number() or write.held_by_game.is_done():
			continue
		write.is_queued = true
		write.out._complete(FlockResult.success(_enqueue(write.entry.endpoint_key, write.entry.body,
			write.entry.context, write.entry.player_data_id, write.overlay)))


## Whether a write made now is queued: offline, or behind older ones queued already.
func _goes_into_the_queue() -> bool:
	_load_queue()
	# A write being replayed counts although the game cleared the queue under it: it may still be sent again.
	return is_instance_valid(_http) and (_http.is_likely_offline() or not _pending.is_empty()
		or _running_flushes.has(_queue_player_id))


## Each player's live write sent last, finished once nothing more of it will go out.
## That player's next live write waits for it, also after someone else played between.
var _last_live_writes: Dictionary = {}


## The signed-in player's live write that still has something to send, or null.
func _live_write_under_way() -> FlockRequest:
	var last: FlockRequest = _last_live_writes.get(_session.player_id())
	return null if last == null or last.is_done() else last


## The sending or queueing half of [method _send_queueable], run once the write before
## it has finished. [param finished] completes once nothing more of it will go out.
func _send_or_queue(endpoint_key: String, body: Dictionary, context: String,
		player_data_id: String, overlay: Dictionary, caller: FlockRequest, finished: FlockRequest) -> FlockRequest:
	if _goes_into_the_queue():
		if finished != null:
			finished._complete(FlockResult.success())
		var queued := _enqueue(endpoint_key, body, context, player_data_id, overlay)
		_trigger_flush()
		return FlockRequest._succeeded(queued)
	return _post(endpoint_key, body, context, caller, false, finished)


## One command exchange, applying whatever the server answers to the cached row.
##
## [param caller] is the call a game holds for this write, when it is not the handle
## this returns: once the game cancels it, nothing is sent again after a renewal.
## [param moves_money] sends it as [method _send_money] does: again only after an
## expired token was renewed. [param finished] completes once nothing more is sent,
## whatever the game did with its handle.
func _post(endpoint_key: String, body: Dictionary, context: String,
		caller: FlockRequest = null, moves_money: bool = false, finished: FlockRequest = null) -> FlockRequest:
	var out := FlockRequest.new()
	var held_by_game := caller if caller != null else out
	var sending := _send_money(endpoint_key, body, {}, held_by_game) if moves_money \
		else _send(endpoint_key, body, {}, {}, true, 0, held_by_game)
	_when_done(sending,
		func(result: FlockResult) -> void:
			if finished != null:
				finished._complete(result)
			if not result.ok:
				out._complete(result)
				return
			if typeof(result.value) != TYPE_DICTIONARY:
				out._complete(FlockResult.failure(FlockError.make(
					FlockError.INVALID_RESPONSE,
					"%s: the server did not answer with a player data row." % [context])))
				return
			var answer := FlockCommandResult.from_dict(result.value)
			if _player != null:
				_player._apply_server_player_data(answer.row)
				if finished != null and answer.row != null:
					_overlay_queued_writes(answer.row.id)
			out._complete(FlockResult.success(answer)))
	return out


## Why a grant refuses rather than queues. Stated once, so both checks say it
## the same way.
static func _money_needs_network() -> FlockError:
	return FlockError.make(
		FlockError.NETWORK_UNREACHABLE,
		"Granting funds needs a reachable server; money is never queued offline.")


## A grant is never queued, so sending it past waiting writes would apply it
## before writes the game made earlier.
func _grant_behind_queued_writes() -> FlockError:
	return FlockError.make(
		FlockError.INVALID_ARGUMENT,
		"Granting funds while %d earlier writes are waiting to be sent would apply the grant before them." \
			% [pending_write_count()]
		).with_fix("Call Flock.player.flush_pending_writes() and grant once it reports no write left waiting.")


## Resolves the row a tag-addressed command targets, then hands it to
## [param then]. Failures complete [param out] directly, and so does the player
## signing out or changing during the read, with `flock.cancelled`.
func _resolve_row(template_id: String, tag: String, what: String,
		then: Callable, out: FlockRequest) -> void:
	if not _session.is_signed_in():
		_when_done(_require_sign_in("Writing your own player data"),
			func(result: FlockResult) -> void: out._complete(result))
		return

	var sign_in := _session._sign_in_number()
	var reading: FlockRequest = _player.get_my_data_by_template(template_id) if not template_id.is_empty() \
		else _player.get_my_data_by_tag(tag)

	_when_done(reading, func(result: FlockResult) -> void:
		# Sent for the player it was asked for, never as one who signed in meanwhile.
		if _session._sign_in_number() != sign_in:
			out._complete(FlockResult.fail(FlockError.CANCELLED,
				"The player signed out or changed while the %s was read, so nothing was sent." % [what]))
			return
		if not result.ok:
			out._complete(result)
			return
		var row: FlockPlayerData = result.value
		if row == null or row.id.is_empty():
			# Absent rather than failed: the template exists but this player has
			# no row against it yet, or nothing carries the tag at all.
			out._complete(FlockResult.failure(FlockError.make(
				FlockError.INVALID_ARGUMENT,
				"No %s found for the signed-in player. Check a player template is tagged \"%s\"."
					% [what, tag])))
			return
		then.call(row))


# ── Internals: the queue ─────────────────────────────────────────────────────

## Queues a command and overlays its change onto the cached row, so a read that
## follows a write sees what the player just did.
func _enqueue(endpoint_key: String, body: Dictionary, context: String,
		player_data_id: String, overlay: Dictionary) -> FlockCommandResult:
	_load_queue()
	_pending.append(FlockPendingCommand.make(endpoint_key, body, context, player_data_id))

	# The overlay below is applied whether or not this reached disk, so a queue
	# that could not be written has to say so: the change is live in memory and
	# will be gone if the game closes before reconnecting.
	if _persist_queue():
		push_warning("[Flock] %s: queued, and sent once the server is reachable and the writes queued before it are delivered." % [context])
	else:
		push_error("[Flock] %s: queued, and the queue could not be saved. This change is lost if the game closes before it is sent. Keep FlockConfig.offline_cache_enabled on, and check the game can write to its user:// folder."
			% [context])

	return FlockCommandResult.queued(_overlay(player_data_id, overlay))


## Applies [param fields] to the cached copy of [param player_data_id] and
## returns it, or null when there is no cached copy to change.
func _overlay(player_data_id: String, fields: Dictionary) -> FlockPlayerData:
	if _player == null:
		return null
	var cached: FlockPlayerData = _player._try_get_cached_row(player_data_id)
	if cached == null or fields.is_empty():
		return cached

	var merged := cached.data.to_dictionary()
	for key in fields:
		merged[key] = fields[key]

	var updated := FlockPlayerData.new()
	updated.id = cached.id
	updated.player_template_id = cached.player_template_id
	updated.game_id = cached.game_id
	updated.player_id = cached.player_id
	updated.created_at = cached.created_at
	updated.updated_at = cached.updated_at
	updated.data = FlockStructuredData.from_wire(merged)

	_player._apply_server_player_data(updated)
	return updated


## Replays the head, then recurses. [param flushed] counts what has landed and
## what was dropped.
func _flush_next(out: FlockRequest, flushed: FlockFlushResult) -> void:
	if _pending.is_empty():
		_finish_flush(out, flushed)
		return

	var head := _pending[0]
	var flush_player := _queue_player_id
	var sign_in := _session._sign_in_number()
	_when_done(_post(head.endpoint_key, head.body, head.context),
		func(result: FlockResult) -> void:
			# The queue can be replaced while a replay is in flight, and the
			# signed-in player can change under it without the queue being
			# reloaded at all — nothing on the sign-out path touches it, and the
			# sign-in trigger returns early while a flush is running. So the
			# head's bytes are not enough on their own: continuing here would
			# post the *next* entry during someone else's session.
			#
			# A different signed-in player specifically. Signing out mid-flush is
			# not this hazard, and treating it as one would abandon the flush on
			# the very failure being processed.
			var live := _session.player_id()
			if (not live.is_empty() and live != flush_player) or _queue_player_id != flush_player \
					or _pending.is_empty() or not _pending[0].matches(head):
				if result.ok:
					_remove_delivered_head(flush_player, head)
					flushed.sent += 1
				_finish_flush(out, flushed)
				# Whoever is signed in now may have writes of their own waiting,
				# and their sign-in's trigger found this flush still running.
				_trigger_flush()
				return

			if result.ok:
				_pending.remove_at(0)
				_persist_queue()
				# The server's row has only this write: the ones still queued behind it stay laid over it.
				if result.value.row != null:
					_overlay_queued_writes(result.value.row.id)
				flushed.sent += 1
				_flush_next(out, flushed)
				return

			# Counted only when the server answered with something that will not pass on
			# its own: a 401 clears on the next sign-in, and a 5xx, 408 or 429 once the
			# server recovers, and a refused key or version once the game's setup is fixed.
			# Every write replays the queue, so counting those would spend the budget in
			# minutes of ordinary saving.
			var counted := result.error != null and result.error.status != 0 \
				and result.error.status != 401 and not result.error.is_transient() \
				and not result.error._is_about_the_games_key_or_version()
			if counted:
				_pending[0].attempts += 1
			var attempts := _pending[0].attempts
			var rejected := _is_permanent_failure(result.error)
			var exhausted := counted and attempts >= _MAX_REPLAY_ATTEMPTS

			if not rejected and not exhausted:
				# Not the server's verdict, and there is budget left. Keep it and
				# stop, so the order the player made these in survives.
				if counted:
					# Only persist when the count actually moved; a halt because
					# nothing could be reached stays a read-only halt.
					_persist_queue()
				push_warning("[Flock] Pending write '%s' halted (attempt %d of %d), will retry: %s"
					% [head.context, attempts, _MAX_REPLAY_ATTEMPTS, result.error.describe()])
				_finish_flush(out, flushed)
				if _session._sign_in_number() != sign_in:
					# The same player signed in again, and that sign-in's trigger found this flush running.
					_trigger_flush()
				return

			var why: String
			if rejected:
				why = "refused by the server (HTTP %d): %s" % [result.error.status, result.error.describe()]
			else:
				# Nobody ever refused this one; it simply never became
				# deliverable. Said plainly, because a change the player made is
				# being thrown away.
				why = "given up after %d failed replays, never deliverable: %s" % [attempts, result.error.describe()]

			push_error("[Flock] Dropping queued write '%s', %s" % [head.context, why])
			flushed.refused += 1
			if flushed.first_refusal.is_empty():
				flushed.first_refusal = "%s: %s" % [head.context, why]
			# Either way the server never took it, so the value shown for it
			# locally has to go as well.
			_pending.remove_at(0)
			_persist_queue()
			if _player != null:
				_evict_unless_still_queued(head.player_data_id)
			_flush_next(out, flushed))


func _finish_flush(out: FlockRequest, flushed: FlockFlushResult) -> void:
	_running_flushes.erase(_running_flushes.find_key(out))
	out._complete(FlockResult.success(flushed))


## Takes a delivered [param head] off the front of [param player]'s queue when the
## replay landed after that queue stopped being the one in memory — left there, it
## would be sent again when that player next signs in.
func _remove_delivered_head(player: String, head: FlockPendingCommand) -> void:
	if player == _queue_player_id:
		if not _pending.is_empty() and _same_write(_pending[0], head):
			_pending.remove_at(0)
			_persist_queue()
		return
	if _cache == null or not _cache.is_enabled():
		return
	var scope := _queue_scope_of(player)
	var hit := _cache.store().read(scope, _PENDING_KEY)
	if not hit.found or typeof(hit.data) != TYPE_ARRAY or (hit.data as Array).is_empty():
		return
	var rows: Array = hit.data
	var first := FlockPendingCommand.from_dict(rows[0]) if typeof(rows[0]) == TYPE_DICTIONARY else null
	if first != null and _same_write(first, head):
		_cache.store().write(scope, _PENDING_KEY, rows.slice(1))


## [method FlockPendingCommand.matches], made blind to a whole number read back
## off disk as a float.
static func _same_write(a: FlockPendingCommand, b: FlockPendingCommand) -> bool:
	return a.endpoint_key == b.endpoint_key \
		and JSON.stringify(_normalize(a.body)) == JSON.stringify(_normalize(b.body))


## Drops the optimistic copy of a rejected write, unless another queued command
## still targets the same row — that one's overlay has to survive.
func _evict_unless_still_queued(player_data_id: String) -> void:
	if player_data_id.is_empty():
		return
	for entry in _pending:
		if entry.player_data_id == player_data_id:
			return
	_player._evict_player_cache_by_row(player_data_id)


## Lays the writes still queued for a row over its cached copy, oldest first: an
## answer to an older write lacks them.
func _overlay_queued_writes(player_data_id: String) -> void:
	_load_queue()
	for entry in _pending:
		if entry.player_data_id != player_data_id:
			continue
		if entry.body.has("data"):
			_overlay(player_data_id, entry.body["data"])
		elif entry.body.has("key"):
			_overlay(player_data_id, {entry.body["key"]: entry.body.get("value")})


## Whether the server authoritatively refused this write, so replaying it can
## never succeed.
##
## [b]The reasoning now lives on [method FlockError.is_permanently_refused][/b],
## because the analytics spool needs exactly the same verdict and two copies of
## it would drift. This stays as a named wrapper so the call sites below still
## read as what they are asking, and so a null error is answered here rather
## than at each of them.
##
## The one part that stays here because it is this surface's: an unreadable
## response is deliberately kept rather than dropped, and
## [constant _MAX_REPLAY_ATTEMPTS] is what bounds the stall that keeping it can
## cause.
static func _is_permanent_failure(error: FlockError) -> bool:
	return error != null and error.is_permanently_refused()


## Loads the queue for whoever is signed in, reloading when that changes.
##
## Signed out, the queue is empty: nobody's writes may be sent then, and a write
## needs a signed-in player. The previous player's entries are dropped from memory
## so they cannot be sent during this session; their file stays under their own
## scope and is picked up again when they sign back in.
func _load_queue() -> void:
	var player := _session.player_id() if _session != null else ""
	if _queue_loaded and _queue_player_id == player:
		return
	_queue_loaded = true
	_queue_player_id = player
	_pending = []

	if player.is_empty() or _cache == null or not _cache.is_enabled():
		return
	var hit := _cache.store().read(_queue_scope(), _PENDING_KEY)
	if not hit.found or typeof(hit.data) != TYPE_ARRAY:
		return
	for item in (hit.data as Array):
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var entry := FlockPendingCommand.from_dict(item)
		if entry != null:
			_pending.append(entry)


## Writes the queue back, answering false when it did not reach disk. Signed out
## there is no queue to write.
func _persist_queue() -> bool:
	if _queue_player_id.is_empty() or _cache == null or not _cache.is_enabled():
		return false
	var rows: Array = []
	for entry in _pending:
		rows.append(entry.to_dict())
	return _cache.store().write(_queue_scope(), _PENDING_KEY, rows)


## Player-scoped, so one player's queued writes are isolated on disk from
## another's.
##
## Uses the id the queue was loaded for rather than the live one, so a write back
## always lands in the scope it was read from.
##
## [b]NOT version-scoped, and that is the point.[/b] Every other scope in this SDK
## starts with the game version so a new build drops the previous one's cached
## answers. A queued write is not a cached answer — it exists nowhere else, and
## the server has never seen it. Up to 0.9.0 this scope did start with the
## version, so shipping a build with a new `game_version_id` had
## [method FlockSnapshotStore.prune_other_versions] delete the player's unsent
## writes: no error, no log, and the player simply lost what they did on the
## plane. It now lives under [constant FlockSnapshotStore.STATE_SCOPE], which the
## pruner never touches.
##
## A write queued against an older version still routes, because
## [FlockPendingCommand] stores the endpoint [i]key[/i] rather than a URL, and
## still addresses the right row, because `player_data_id` is version-independent.
## If a template changed underneath it the server refuses the replay — an
## [i]answered[/i] failure, which the queue drops and reports. That is a far
## better outcome than deleting the write unasked.
func _queue_scope() -> String:
	return _queue_scope_of(_queue_player_id)


func _queue_scope_of(player: String) -> String:
	return "%s/%s/%s" % [FlockSnapshotStore.STATE_SCOPE, _STATE_LEAF, player]


# ── Internals: triggers and helpers ──────────────────────────────────────────

func _on_offline_changed(is_offline: bool) -> void:
	if not is_offline:
		_trigger_flush()
	elif not _waiting_writes.is_empty():
		_load_queue()
		_queue_waiting_writes()


func _on_signed_in(_info) -> void:
	_trigger_flush()


## Flushes without a caller waiting on the answer. Never while signed out —
## replays are scoped to a player, so there is nothing safe to send.
func _trigger_flush() -> void:
	if _session == null or not _session.is_signed_in():
		return
	_load_queue()
	if _pending.is_empty():
		return
	_when_done(flush_pending_writes(), func(result: FlockResult) -> void:
		if result.ok and (result.value as FlockFlushResult).sent > 0:
			_log("Replayed %d queued command(s)." % [(result.value as FlockFlushResult).sent]))




func _log(message: String) -> void:
	print("[Flock] commands: %s" % [message])
