class_name FlockCommandProvider
extends FlockProviderBase

## Writing to a player's saved data — reached as [code]Flock.commands[/code].
##
## [codeblock]
## var result := await Flock.commands.update_player_data_field(row_id, "Level", 7).completed
## if result.ok:
##     print("saved" if not result.value.was_queued else "queued until reconnect")
## [/codeblock]
##
## Four commands: granting currency, unlocking an achievement, and the two ways
## of writing a player-data row. Reading those rows back is
## [FlockPlayerProvider]'s job; this surface only changes them, and tells that
## provider what changed so a later read does not answer with stale values.
##
## [b]Three of the four survive being offline.[/b] A write made with no server to
## send it to is queued on disk and replayed when one is reachable, so a game can
## keep saving through a tunnel. [method add_game_funds] is the exception and
## fails instead — see the money rule below.
##
## [b]No bearer is involved.[/b] Measured against the running server: all four
## routes answer without an Authorization header, identifying the row from
## `player_data_id` alone. That is also why the queue is scoped per player by the
## SDK — the server would not refuse a replay made under a different sign-in.

## The feature segment of the scope this provider writes.
##
## [b]Public because the client names it when migrating a pre-0.10.0 queue[/b] —
## see [method FlockSnapshotStore.migrate_legacy_state]. One source of truth, so
## the migration cannot drift from the location it is migrating to.
const STATE_LEAF := "command"

## The one key it stores. Not a cached response — see [method clear_pending_writes].
const _PENDING_KEY := "pending_writes"

## The player template whose row [method add_game_funds] credits.
const _TAG_CURRENCY := "currency"

## The player template whose row [method unlock_achievement] writes into.
const _TAG_ACHIEVEMENT := "achievement"

## How many answered failures a queued write may collect before it is dropped.
##
## [b]A backstop, not a policy[/b] — see [member FlockPendingCommand.attempts]
## for why it exists and why only an answered exchange counts. High enough that a
## multi-day outage keeps a player's writes; low enough that one the classifier
## misread eventually stops holding up everything behind it.
const MAX_REPLAY_ATTEMPTS := 50

var _player: FlockPlayerProvider = null

## Oldest first; index 0 is the head. An [Array], not a queue type, because it is
## persisted as a list and read back the same way.
var _pending: Array[FlockPendingCommand] = []
var _queue_loaded: bool = false

## The player the loaded queue belongs to. Compared against the live id on every
## touch, so one player's writes can never be sent during another's session.
var _queue_player_id: String = ""

var _flush_in_flight: bool = false


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null, player: FlockPlayerProvider = null) -> void:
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
		_events.authenticated.connect(_on_authenticated)


# ── Commands ─────────────────────────────────────────────────────────────────

## Replaces the values in one player-data row.
##
## [codeblock]
## var row: FlockPlayerData = (await Flock.player.get_my_data_by_template(id).completed).value
## var fields := row.data.to_dictionary()
## fields["Level"]["Stage"] = 7
## await Flock.commands.update_player_data(row.id, fields).completed
## [/codeblock]
##
## [b]This replaces the whole row, and every field the template declares is
## required — nullable ones included.[/b] Measured against the running server:
## leaving a field out answers `game_command.template_validation_failed` naming
## it, whether or not the template says it may be null. So build [param fields]
## from [method FlockStructuredData.to_dictionary] on the row you read, as above,
## and change what you mean to change. Writing a partial object is not a partial
## update — it is a rejected one. Use [method update_player_data_field] to set a
## single field without reading first.
##
## Keys are the template's field names, kept exactly as authored. Values keep
## their own shape: a nested object is a [Dictionary], and a null is the value
## the field will hold rather than a field being left out.
## Completes with a [FlockCommandResult] carrying the row the server stored,
## and any leaderboard refusals the write provoked.
func update_player_data(player_data_id: String, fields: Dictionary) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")

	return _send_queueable("update_player_data",
		{"player_data_id": player_data_id, "data": _normalize(fields)},
		"Update player data", player_data_id, fields)


## Writes one field of a player-data row, leaving the rest alone.
##
## [param key] is a [b]top-level field name, not a path[/b]: the server stores it
## as the literal key it is given, so "Level.Stage" would be written under that
## exact string and then refused by template validation. Write the whole nested
## object instead — pass a [Dictionary] as [param value].
##
## [param value] may be null, and that means the field is set to null rather than
## left unwritten. Nullable fields exist to hold one.
## Completes with a [FlockCommandResult] carrying the row the server stored,
## and any leaderboard refusals the write provoked.
func update_player_data_field(player_data_id: String, key: String, value: Variant) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")
	if key.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A field name is required.")

	return _send_queueable("update_player_data_key",
		{"player_data_id": player_data_id, "key": key, "value": _normalize(value)},
		"Update player data field", player_data_id, {key: value})


## Credits [param amount] of [param currency] to the signed-in player's wallet.
##
## [codeblock]
## await Flock.commands.add_game_funds("Gold", 100).completed
## [/codeblock]
##
## The wallet is the player's row against the template tagged
## [code]currency[/code], resolved for you — so there is no row id to pass.
## [param currency] is a field name inside that row, as the dashboard spells it.
##
## [b]Never queued, and never retried.[/b] A grant that failed ambiguously may
## already have been applied, and nothing the client can see tells it which — so
## replaying one later risks crediting the player twice. With no reachable server
## this fails with [constant FlockError.NETWORK_UNREACHABLE] rather than
## promising to deliver it. The other three commands queue.
##
## [param currency_template_id] skips resolving the template by tag when the id
## is already known. Generated code passes the id baked at sync time; an empty
## value resolves it at runtime.
##
## Completes with a [FlockCommandResult] carrying the wallet afterwards.
func add_game_funds(currency: String, amount: int, currency_template_id: String = "") -> FlockRequest:
	if currency.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A currency name is required.")
	if amount <= 0:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT,
			"Funds must be a positive amount; the server refuses anything else.")
	if _player == null:
		return FlockRequest.failed(
			FlockError.NOT_INITIALIZED, "The player surface is unavailable; cannot resolve the wallet.")

	# Checked before resolving the wallet as well as after. Resolving reads the
	# player's rows, which is itself a request — so with no server to reach, a
	# check only on the far side would spend a full timeout and then report that
	# timeout, when the answer was already known and is a different one: money is
	# not queued. The second check stays because the latch can arm during the
	# resolve.
	if _http.is_likely_offline():
		return FlockRequest.completed_with(FlockResult.failure(_money_needs_network()))

	var out := FlockRequest.new()
	_resolve_row(currency_template_id, _TAG_CURRENCY, "currency wallet",
		func(row: FlockPlayerData) -> void:
			if _http.is_likely_offline():
				out.complete(FlockResult.failure(_money_needs_network()))
				return
			_when(_post("add_game_funds",
					{"player_data_id": row.id, "currency": currency, "amount": amount},
					"Add game funds"),
				func(result: FlockResult) -> void: out.complete(result)),
		out)
	return out


## Unlocks [param achievement_name] on the signed-in player's achievements row.
##
## The row is the player's one against the template tagged
## [code]achievement[/code], resolved for you. [param achievement_name] must be a
## field that template declares; anything else answers
## `game_command.achievement_not_found`.
##
## [b]Unlocking twice is not an error.[/b] Measured: a second unlock answers the
## row unchanged, keeping the first unlock's timestamp — which is what makes this
## safe to queue and replay.
##
## Completes with a [FlockCommandResult] carrying the achievements row.
func unlock_achievement(achievement_name: String) -> FlockRequest:
	if achievement_name.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "An achievement name is required.")
	if _player == null:
		return FlockRequest.failed(
			FlockError.NOT_INITIALIZED, "The player surface is unavailable; cannot resolve the row.")

	var out := FlockRequest.new()
	_resolve_row("", _TAG_ACHIEVEMENT, "achievements row",
		func(row: FlockPlayerData) -> void:
			# Nothing is overlaid locally: the server decides what an unlock
			# writes into the row (it stamps the time), so there is no value the
			# SDK could show in the meantime that would turn out to be right.
			_when(_send_queueable("unlock_achievement",
					{"player_data_id": row.id, "achievement_name": achievement_name},
					"Unlock achievement", row.id, {}),
				func(result: FlockResult) -> void: out.complete(result)),
		out)
	return out


# ── The offline queue ────────────────────────────────────────────────────────

## Replays queued commands oldest first, completing with how many were delivered.
##
## Stops at the first failure the server did not answer, leaving that command and
## everything behind it queued in order. Drops one the server rejected outright,
## since it will never succeed and would otherwise block everything after it.
##
## Called for you when the transport stops believing it is offline and when a
## player signs in, so a game rarely needs this. Single-flight: a second call
## while one is running completes immediately with zero.
##
## Completes with an [int] — how many queued commands were delivered.
func flush_pending_writes() -> FlockRequest:
	if _flush_in_flight:
		return FlockRequest.succeeded(0)
	_load_queue()
	if _pending.is_empty() or _http.is_likely_offline():
		return FlockRequest.succeeded(0)

	_flush_in_flight = true
	var out := FlockRequest.new()
	_flush_next(out, 0)
	return out


## How many commands are waiting for the signed-in player. Reads the queue off
## disk the first time it is asked.
func pending_write_count() -> int:
	_load_queue()
	return _pending.size()


## Discards the signed-in player's queued commands without sending them.
##
## [b]This is the only thing that drops the queue, and it is named for what it
## does.[/b] There is deliberately no `clear_cache()` on this provider: it caches
## nothing, and a queued write is state rather than a response that can be
## fetched again — dropping it under a cache-shaped name would silently throw
## away changes a player made and believes are saved.
func clear_pending_writes() -> void:
	_load_queue()
	_pending.clear()
	_persist_queue()


# ── Internals: sending ───────────────────────────────────────────────────────

## Sends a command, or queues it when there is no server to send it to.
func _send_queueable(endpoint_key: String, body: Dictionary, context: String,
		player_data_id: String, overlay: Dictionary) -> FlockRequest:
	if _http.is_likely_offline():
		return FlockRequest.succeeded(_enqueue(endpoint_key, body, context, player_data_id, overlay))
	return _post(endpoint_key, body, context)


## One command exchange, applying whatever the server answers to the cached row.
func _post(endpoint_key: String, body: Dictionary, context: String) -> FlockRequest:
	var out := FlockRequest.new()
	_when(_send(endpoint_key, body, {}, {}, false),
		func(result: FlockResult) -> void:
			if not result.ok:
				out.complete(result)
				return
			if typeof(result.value) != TYPE_DICTIONARY:
				out.complete(FlockResult.failure(FlockError.make(
					FlockError.INVALID_RESPONSE,
					"%s: the server did not answer with a player data row." % [context])))
				return
			var answer := FlockCommandResult.from_dict(result.value)
			if _player != null:
				_player._apply_server_player_data(answer.row)
			out.complete(FlockResult.success(answer)))
	return out


## Why a grant refuses rather than queues. Stated once, so both checks say it
## the same way.
static func _money_needs_network() -> FlockError:
	return FlockError.make(
		FlockError.NETWORK_UNREACHABLE,
		"Granting funds needs a reachable server; money is never queued offline.")


## Resolves the row a tag-addressed command targets, then hands it to
## [param then]. Failures complete [param out] directly.
func _resolve_row(template_id: String, tag: String, what: String,
		then: Callable, out: FlockRequest) -> void:
	if not _session.is_signed_in():
		_when(_require_sign_in("Writing your own player data"),
			func(result: FlockResult) -> void: out.complete(result))
		return

	var reading := _player.get_my_data_by_template(template_id) if not template_id.is_empty() \
		else _player.get_my_data_by_tag(tag)

	_when(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		var row: FlockPlayerData = result.value
		if row == null or row.id.is_empty():
			# Absent rather than failed: the template exists but this player has
			# no row against it yet, or nothing carries the tag at all.
			out.complete(FlockResult.failure(FlockError.make(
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
		push_warning("[Flock] %s: offline — queued for sync on reconnect." % [context])
	else:
		push_error("[Flock] %s: offline, and the queue could not be saved. This change is lost if the game closes before the server is reachable again."
			% [context])

	return FlockCommandResult.queued(_overlay(player_data_id, overlay))


## Applies [param fields] to the cached copy of [param player_data_id] and
## returns it, or null when there is no cached copy to change.
func _overlay(player_data_id: String, fields: Dictionary) -> FlockPlayerData:
	if _player == null:
		return null
	var cached := _player._try_get_cached_row(player_data_id)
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


## Replays the head, then recurses. [param delivered] counts what has landed.
func _flush_next(out: FlockRequest, delivered: int) -> void:
	if _pending.is_empty():
		_finish_flush(out, delivered)
		return

	var head := _pending[0]
	_when(_post(head.endpoint_key, head.body, head.context),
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
			if (not live.is_empty() and live != _queue_player_id) \
					or _pending.is_empty() or not _pending[0].matches(head):
				_finish_flush(out, delivered)
				return

			if result.ok:
				_pending.remove_at(0)
				_persist_queue()
				_flush_next(out, delivered + 1)
				return

			var answered := result.error != null and result.error.status != 0
			if answered:
				_pending[0].attempts += 1
			var attempts := _pending[0].attempts
			var rejected := _is_permanent_failure(result.error)
			var exhausted := answered and attempts >= MAX_REPLAY_ATTEMPTS

			if not rejected and not exhausted:
				# Not the server's verdict, and there is budget left. Keep it and
				# stop, so the order the player made these in survives.
				if answered:
					# Only persist when the count actually moved; a halt because
					# nothing could be reached stays a read-only halt.
					_persist_queue()
				push_warning("[Flock] Pending write '%s' halted (attempt %d of %d), will retry: %s"
					% [head.context, attempts, MAX_REPLAY_ATTEMPTS, result.error.message])
				_finish_flush(out, delivered)
				return

			if rejected:
				push_error("[Flock] Dropping rejected queued write '%s' (HTTP %d): %s"
					% [head.context, result.error.status, result.error.message])
			else:
				# Nobody ever refused this one; it simply never became
				# deliverable. Said plainly, because a change the player made is
				# being thrown away.
				push_error("[Flock] Dropping queued write '%s' after %d failed replays — it never became deliverable: %s"
					% [head.context, attempts, result.error.message])

			# Either way the server never took it, so the value shown for it
			# locally has to go as well.
			_pending.remove_at(0)
			_persist_queue()
			if _player != null:
				_evict_unless_still_queued(head.player_data_id)
			# Dropped, not delivered — the count reports what reached the server.
			_flush_next(out, delivered))


func _finish_flush(out: FlockRequest, delivered: int) -> void:
	_flush_in_flight = false
	out.complete(FlockResult.success(delivered))


## Drops the optimistic copy of a rejected write, unless another queued command
## still targets the same row — that one's overlay has to survive.
func _evict_unless_still_queued(player_data_id: String) -> void:
	if player_data_id.is_empty():
		return
	for entry in _pending:
		if entry.player_data_id == player_data_id:
			return
	_player._evict_player_cache_by_row(player_data_id)


## Whether the server authoritatively refused this write, so replaying it can
## never succeed.
##
## [b]An unreadable response is not a refusal.[/b] It says the SDK could not
## make sense of what came back, which is silent on whether the server applied
## the write — a captive portal answering HTML with a 200 arrives here. Judged by
## status it looks transient and stalls the queue; judged by kind it looks
## permanent and discards a change the server never saw. Keeping it is the
## recoverable mistake, and [constant MAX_REPLAY_ATTEMPTS] bounds the stall.
##
## [b]401 is not a refusal either[/b] — it clears on the next sign-in. A 403 is
## only this backend's answer when it carries a coded body; a bare one came from
## a proxy or gateway that never consulted the backend at all.
##
## Everything else goes by status, where a permanent 4xx really is the server
## saying no.
static func _is_permanent_failure(error: FlockError) -> bool:
	if error == null:
		return false
	if error.code == FlockError.INVALID_RESPONSE:
		return false
	if error.status == 401 or error.code == FlockError.UNAUTHORIZED:
		return false
	if error.status == 403:
		return not error.code.begins_with("flock.")
	if error.status == 408 or error.status == 429:
		return false
	return error.status >= 400 and error.status < 500


## Loads the queue for whoever is signed in, reloading when that changes.
##
## Signing out loads the empty queue kept for no player. The previous player's
## entries are dropped from memory so they cannot be sent during this session;
## their file stays under their own scope and is picked up again when they sign
## back in.
func _load_queue() -> void:
	var player := _session.player_id() if _session != null else ""
	if _queue_loaded and _queue_player_id == player:
		return
	_queue_loaded = true
	_queue_player_id = player
	_pending = []

	if _cache == null or not _cache.is_enabled():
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


## Writes the queue back, answering false when it did not reach disk.
func _persist_queue() -> bool:
	if _cache == null or not _cache.is_enabled():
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
	return "%s/%s/%s" % [
		FlockSnapshotStore.STATE_SCOPE,
		STATE_LEAF,
		_queue_player_id if not _queue_player_id.is_empty() else "_"]


# ── Internals: triggers and helpers ──────────────────────────────────────────

func _on_offline_changed(is_offline: bool) -> void:
	if not is_offline:
		_trigger_flush()


func _on_authenticated(_info) -> void:
	_trigger_flush()


## Flushes without a caller waiting on the answer. Never while signed out —
## replays are scoped to a player, so there is nothing safe to send.
func _trigger_flush() -> void:
	if _session == null or not _session.is_signed_in():
		return
	_load_queue()
	if _pending.is_empty():
		return
	_when(flush_pending_writes(), func(result: FlockResult) -> void:
		if result.ok and int(result.value) > 0:
			_log("Replayed %d queued command(s)." % [result.value]))


## Rewrites integral floats as integers, throughout.
##
## [b]Godot parses every JSON number as a float[/b], so a row read back and
## written again would carry `1.0` where the template declares an integer — and
## the server accepts that and stores the float, silently changing the type of
## every whole number on the row. Measured: writing `Stage: 1.0` answers 200 and
## the row then reads `1.0`.
##
## Going the other way is harmless: a field declared float accepts a whole number
## and the typed getters absorb the difference either way. So the only value that
## survives this unchanged is one that was already right.
static func _normalize(value: Variant) -> Variant:
	match typeof(value):
		TYPE_FLOAT:
			var number: float = value
			return int(number) if number == floor(number) and is_finite(number) else number
		TYPE_DICTIONARY:
			var out := {}
			for key in (value as Dictionary):
				out[key] = _normalize((value as Dictionary)[key])
			return out
		TYPE_ARRAY:
			var list := []
			for item in (value as Array):
				list.append(_normalize(item))
			return list
	return value


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure completes before anything can
## connect, and connecting to a signal that has already fired would wait forever.
func _when(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)


func _log(message: String) -> void:
	print("[Flock] commands: %s" % [message])
