class_name FlockPlayerProvider
extends FlockProviderBase

## Player data and the templates behind it, writing it, granting currency,
## unlocking achievements, the offline write queue, and the ban lookup — reached
## as [code]Flock.player[/code].
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_my_data_by_template(template_id).completed
## if result.ok:
##     var level := result.value.data.get_int("Level", 1)
## [/codeblock]
##
## A [FlockPlayerTemplate] describes what one kind of saved row looks like; a
## [FlockPlayerData] is one player's row against it. Both carry their values in
## the same typed-field handle a game config uses.
##
## [b]The "my" reads and every write need a signed-in player; the rest do not.[/b]
## Templates are game-wide content identified by the API key, so a loading screen
## can read them before anyone signs in.
##
## [b]Writes survive being offline, except a grant of funds.[/b] A write made with
## no server to send it to is queued on disk and replayed when one is reachable, so
## a game can keep saving through a tunnel. Money is never queued.
##
## [b]The ban and the listing pages are never cached.[/b] Everything else here is,
## twice: an in-memory copy per launch, and a snapshot that serves while the
## server is unreachable — all but the signed-in player's walked rows, which stay
## in memory.
##
## [b]A cached answer is shared, so treat it as read-only.[/b] The models and lists
## a read hands back are the ones the cache holds, and the next read of the same
## thing answers them again: change a copy you made, and write changes through
## [method update_player_data].

## First segment of every scope this provider writes. The game version leads, as the snapshot store
## requires, so a build shipping a new version can drop the previous one's.
const _SCOPE_LEAF := "player_template"

const _KEY_TEMPLATES := "all"
const _KEY_TEMPLATE := "template_"
const _KEY_TEMPLATE_BY_NAME := "template_name_"
const _KEY_TEMPLATE_DATA := "template_data_"
const _KEY_DATA := "player_data_"
const _KEY_MY_ROWS := "my_rows_"

## What [method get_player_data] and [method get_my_data] ask for when the caller does not say.
##
## [b]Deliberately larger than the server's own default of 10.[/b] A game that
## reads one page and stops would silently see a fraction of what exists — no
## error, just a short list — and 10 is small enough that it would happen on
## almost every real account.
const DEFAULT_PAGE_SIZE := 100

## Hard ceiling on the pages [method get_my_data_by_template] will walk.
##
## The paging loop stops when the total is covered, so this only matters if the
## server ever reported a total it does not deliver. Bounded rather than
## trusting, because the failure without it is an endless request loop.
const _MAX_PAGES := 50

var _templates_by_id: Dictionary = {}
var _template_id_by_name: Dictionary = {}
var _all_templates: Array = []
var _all_templates_fetched: bool = false
var _template_data: Dictionary = {}
var _data_by_id: Dictionary = {}

## The ids in [member _data_by_id] a write put there (see [method _apply_server_player_data]),
## which a reconnect must not drop: a queued write's change would vanish before it is sent.
## Each maps to the [member _row_changes] count the write made.
var _rows_from_writes: Dictionary = {}

## Counts every write, eviction and clear of player rows. A walk of a player's rows that
## sees it move while its pages are on the way holds rows from before the change, so it
## answers its caller but does not keep them for the launch.
var _row_changes: int = 0

## Player id -> { template id -> [FlockPlayerData] }.
##
## [b]All-or-nothing per player.[/b] It is filled by walking that player's rows
## in full, so a hit means every row is present and there is no single-row
## refetch path to fall back on. Never written to disk: one player's save is not
## game-wide content, and serving it stale is worse than a request.
var _rows_by_player: Dictionary = {}

## Writing, granting and unlocking, with the offline write queue behind them. The
## calls under "Writing" reach it; nothing else should.
var _commands: FlockCommandProvider


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null) -> void:
	super(http, session, events, cache)
	_commands = FlockCommandProvider.new(http, session, events, cache, self)


# ── Templates ────────────────────────────────────────────────────────────────

## Every player template this game's key can see.
##
## Completes with an [Array] of [FlockPlayerTemplate].
func get_templates() -> FlockRequest:
	if _all_templates_fetched:
		return FlockRequest._succeeded(_all_templates)

	return _read(_KEY_TEMPLATES, TYPE_ARRAY,
		func() -> FlockRequest: return _send("get_player_templates", null, {}, {}, false),
		func(rows: Array) -> Variant:
			_all_templates = _to_templates(rows)
			_all_templates_fetched = true
			for template in _all_templates:
				_templates_by_id[(template as FlockPlayerTemplate).id] = template
				_template_id_by_name[(template as FlockPlayerTemplate).name] = (template as FlockPlayerTemplate).id
			return _all_templates)


## One template by its dashboard id.
func get_template(template_id: String) -> FlockRequest:
	if template_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	if _templates_by_id.has(template_id):
		return FlockRequest._succeeded(_templates_by_id[template_id])

	return _read(_KEY_TEMPLATE + template_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_template", null, {"player_template_id": template_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var template := FlockPlayerTemplate.from_dict(dict)
			_templates_by_id[template_id] = template
			return template)


## One template by the name the dashboard shows.
##
## [b]Resolved against [member FlockConfig.game_version_id].[/b] Names are unique per
## version rather than per game, so the server resolves this against the version
## header — and without one it answers
## [code]player_template.not_found_by_name[/code], which is indistinguishable
## from a genuinely wrong name. The SDK refuses to initialize without a version,
## so that ambiguity is unreachable rather than guarded here.
func get_template_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template name is required.")
	if _template_id_by_name.has(name) and _templates_by_id.has(_template_id_by_name[name]):
		return FlockRequest._succeeded(_templates_by_id[_template_id_by_name[name]])

	return _read(_KEY_TEMPLATE_BY_NAME + name, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_template_by_name", null, {"name": name}, {}, false),
		func(dict: Dictionary) -> Variant:
			var template := FlockPlayerTemplate.from_dict(dict)
			_templates_by_id[template.id] = template
			_template_id_by_name[name] = template.id
			return template)


## The first template carrying [param tag].
##
## [b]No route of its own — this reads the list and matches locally.[/b] The API
## exposes no by-tag lookup, so the cost is one template list, cached after the
## first call.
##
## Completes with null when no template carries the tag: a game asking "is there
## a currency template" is asking a question, not making a mistake.
##
## Completes with a [FlockPlayerTemplate], or a null value when no template carries the tag.
func get_template_by_tag(tag: String) -> FlockRequest:
	if tag.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template tag is required.")

	var out := FlockRequest.new()
	_when_done(get_templates(), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		for template in (result.value as Array):
			if (template as FlockPlayerTemplate).tag == tag:
				out._complete(FlockResult.success(template))
				return
		out._complete(FlockResult.success(null)))
	return out


## The rows against one template that the server shows the signed-in player:
## their own. With nobody signed in, the server answers every player's rows for
## as long as it still accepts calls without a player, so do not build on that.
## For the signed-in player's one row, use [method get_my_data_by_template].
##
## Remembered per player, in memory and in the snapshot, so a player signing in
## on the same device is never answered with the previous one's rows.
##
## Completes with an [Array] of [FlockPlayerData].
func get_template_player_data(template_id: String) -> FlockRequest:
	if template_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	var key := "%s%s_%s" % [_KEY_TEMPLATE_DATA, template_id, _session.player_id()]
	if _template_data.has(key):
		return FlockRequest._succeeded(_template_data[key])

	return _read(key, TYPE_ARRAY,
		func() -> FlockRequest:
			return _send("get_player_template_player_data", null,
				{"player_template_id": template_id}, {}, true),
		func(rows: Array) -> Variant:
			var data := _to_rows(rows)
			_template_data[key] = data
			return data)


# ── Player data ──────────────────────────────────────────────────────────────

## One row by its id.
func get_data_by_id(player_data_id: String) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")
	if _data_by_id.has(player_data_id):
		return FlockRequest._succeeded(_data_by_id[player_data_id])

	return _read(_KEY_DATA + player_data_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_data", null, {"player_data_id": player_data_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var row := FlockPlayerData.from_dict(dict)
			_data_by_id[player_data_id] = row
			return row)


## A page of one player's rows. [method get_my_data] is the signed-in player's.
##
## Completes with a [FlockPlayerDataPage]; check
## [method FlockPlayerDataPage.has_more] before assuming the list is whole.
## Not cached — a page is a snapshot of a moving set.
func get_player_data(player_id: String, page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if player_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A player id is required. For the signed-in player's rows, call get_my_data().")
	if page < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one row.")

	var query := {"page": page, "limit": limit, "player_id": player_id}

	return _uncached("", TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("list_player_data", null, {}, query, false),
		func(dict: Dictionary) -> Variant: return FlockPlayerDataPage.from_dict(dict))


## A page of the signed-in player's rows.
##
## Completes with a [FlockPlayerDataPage].
func get_my_data(page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")
	return get_player_data(_session.player_id(), page, limit)


## The signed-in player's row for one template — [b]the code generation seam[/b].
##
## [codeblock]
## var result: FlockResult = await Flock.player.get_my_data_by_template(id).completed
## if result.ok and result.value != null:
##     var level := result.value.data.get_int("Level", 1)
## [/codeblock]
##
## Completes with null when the player has no row against that template yet,
## which is an ordinary state rather than a failure — a row is created the first
## time something writes one.
##
## Walks the player's rows once and keeps them for the launch, so asking for a
## second template costs nothing.
##
## Completes with a [FlockPlayerData], or a null value when the player has no row yet.
func get_my_data_by_template(template_id: String) -> FlockRequest:
	if template_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")

	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	_when_done(_my_rows(), func(result: FlockResult) -> void:
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		if not result.ok:
			out._complete(result)
			return
		var rows: Dictionary = result.value
		out._complete(FlockResult.success(rows.get(template_id) if rows.has(template_id) else null)))
	return out


## The signed-in player's row for the first template carrying [param tag].
##
## Completes with null when no template carries the tag, or when the player has
## no row against the one that does.
##
## Completes with a [FlockPlayerData], or a null value when there is no such row.
func get_my_data_by_tag(tag: String) -> FlockRequest:
	if tag.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template tag is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")

	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	_when_done(get_template_by_tag(tag), func(result: FlockResult) -> void:
		if _stopped_for_cancel_or_player_change(out, sign_in):
			return
		if not result.ok:
			out._complete(result)
			return
		if result.value == null:
			out._complete(FlockResult.success(null))
			return
		_when_done(get_my_data_by_template((result.value as FlockPlayerTemplate).id),
			func(row: FlockResult) -> void: out._complete(row)))
	return out


## The signed-in player's wallet: what they hold, by currency code.
##
## Completes with a [FlockWallet], or fails with [constant FlockError.SHOP_WALLET_NOT_FOUND]
## for a player who has none.
##
## Read from the server once per launch and kept, like the player's other rows, so
## a shop screen can ask every time it opens. The SDK's own purchases, consumes and
## grants of funds keep it current. A balance changed anywhere else (another device,
## the dashboard, a dashboard trigger) is not noticed: call [method clear_player_data_cache] first to read
## it from the server again.
func get_wallet() -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(get_my_data_by_tag("currency"), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
		elif result.value == null:
			out._complete(FlockResult.failure(FlockError.make(FlockError.SHOP_WALLET_NOT_FOUND,
				"The signed-in player has no wallet in this game version.").with_fix(FlockErrorHints.PLAYER_HAS_NO_WALLET)))
		else:
			out._complete(FlockResult.success(FlockWallet._from_row(result.value))))
	return out


# ── Writing ──────────────────────────────────────────────────────────────────

## Replaces the values in one player-data row.
##
## [codeblock]
## var row: FlockPlayerData = (await Flock.player.get_my_data_by_template(id).completed).value
## var fields := row.data.to_dictionary()
## fields["Level"]["Stage"] = 7
## await Flock.player.update_player_data(row.id, fields).completed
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
	return _commands.update_player_data(player_data_id, fields)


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
	return _commands.update_player_data_field(player_data_id, key, value)


## Credits [param amount] of [param currency] to the signed-in player's wallet.
##
## [codeblock]
## await Flock.player.add_game_funds("Gold", 100).completed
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
## promising to deliver it. The other three kinds of write queue. A failure that may
## still have gone through (no answer, a server failure, an answer that could not
## be read) says so in its fix, and drops the player's cached rows so the wallet a
## game reads next comes from the server. The one refusal it is sent again after
## is [code]player.expired_token[/code], once the sign-in is renewed: the server
## checks the token before it credits anything. A grant cancelled before it is
## sent, or while its sign-in is renewed, is not sent.
##
## [b]Refused while earlier writes are waiting[/b] ([method pending_write_count]
## above 0), with [constant FlockError.INVALID_ARGUMENT]: the grant would reach the
## server before them. Call [method flush_pending_writes] first.
##
## [param currency_template_id] skips resolving the template by tag when the id
## is already known; an empty value resolves it at runtime.
##
## Completes with a [FlockCommandResult] carrying the wallet afterwards.
func add_game_funds(currency: String, amount: int, currency_template_id: String = "") -> FlockRequest:
	return _commands.add_game_funds(currency, amount, currency_template_id)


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
	return _commands.unlock_achievement(achievement_name)


## Sends the signed-in player's queued writes, oldest first.
##
## Stops at the first failure that is not a refusal of the write itself, leaving that write and
## everything behind it queued in order. Drops one the server refused for good,
## since it will never succeed and would otherwise block everything after it.
##
## Called for you when the transport stops believing it is offline, when a
## player signs in and when a write is queued behind earlier ones, so a game
## rarely needs this. Asked while one is running, it completes with that one's
## result, as [method FlockAnalyticsProvider.flush] does.
##
## Completes with a [FlockFlushResult]: how many queued writes the server took,
## and how many were dropped, with why the first went.
func flush_pending_writes() -> FlockRequest:
	return _commands.flush_pending_writes()


## How many writes are waiting for the signed-in player. Reads the queue off
## disk the first time it is asked.
func pending_write_count() -> int:
	return _commands.pending_write_count()


## Discards the signed-in player's queued writes without sending them.
##
## [b]This is the only thing that drops the queue, and it is named for what it
## does.[/b] [method clear_cache] leaves the queue alone: a queued write is state
## rather than a response that can be fetched again, and dropping it under a
## cache-shaped name would silently throw away changes a player made and believes
## are saved.
##
## The values the discarded writes were showing go with them, so the next read
## answers what the server holds.
func clear_pending_writes() -> void:
	_commands.clear_pending_writes()


# ── Bans ─────────────────────────────────────────────────────────────────────

## Whether the signed-in player is banned, and from what. See [method get_player_ban].
##
## Completes with a [FlockPlayerBan].
func get_my_ban() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Checking your own ban")
	return get_player_ban(_session.player_id())


## Whether a player is banned, and from what.
##
## [b]Not being banned is a success.[/b] The server answers 200 with a null
## result for a player with no ban, and that becomes an empty
## [FlockPlayerBan] — [method FlockPlayerBan.is_banned] is the test, not the
## result being null.
##
## [b]Never cached.[/b] A ban is security state the server can change at any
## moment, and a stale "not banned" is the one answer this must never give.
##
## Completes with a [FlockPlayerBan].
func get_player_ban(player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A player id is required. For the signed-in player's ban, call get_my_ban().")
	var subject := player_id

	var out := FlockRequest.new()
	# The route wants the player as a query parameter — it is not in the path,
	# and calling without it answers 422 rather than defaulting to the bearer.
	_when_done(_send("get_player_ban", null, {}, {"player_id": subject}, false),
		func(result: FlockResult) -> void:
			if not result.ok:
				out._complete(result)
				return
			# A null result is the documented "no ban". Anything else must be
			# the record itself.
			if result.value == null:
				out._complete(FlockResult.success(FlockPlayerBan.none()))
				return
			if typeof(result.value) != TYPE_DICTIONARY:
				out._complete(FlockResult.fail(
					FlockError.INVALID_RESPONSE,
					"The server's answer did not carry a ban record."))
				return
			out._complete(FlockResult.success(FlockPlayerBan.from_dict(result.value))))
	return out


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets everything this provider has cached, in memory and on disk.
func clear_cache() -> void:
	_clear_cached_content(_scope())
	_data_by_id.clear()
	_rows_from_writes.clear()
	_rows_by_player.clear()
	_row_changes += 1


## Forgets the per-player rows only, keeping the templates.
##
## For sign-out: templates are game-version content and stay valid across a
## change of player, while one player's rows must never be served to the next.
func clear_player_data_cache() -> void:
	_rows_by_player.clear()
	_data_by_id.clear()
	_rows_from_writes.clear()
	_row_changes += 1
	_forget_in_flight(_KEY_MY_ROWS)


# ── Write-through seams ──────────────────────────────────────────────────────
#
# Called by the command provider when a write changes a row this provider may be
# holding a copy of. Underscored because they are SDK-internal: a game changes a
# row through the writes above, never by handing this provider a new one.


## Records [param row] as the current state of the row it identifies.
##
## Called after a command the server accepted, so a read that follows does not
## answer with what the row held before the write.
##
## [b]Writes through to the snapshot as well as memory.[/b] Leaving the disk copy
## alone would let an offline read serve a value the SDK already knows is out of
## date, which is worse than having no snapshot at all.
func _apply_server_player_data(row: FlockPlayerData) -> void:
	if row == null or row.id.is_empty():
		return
	_row_changes += 1
	_data_by_id[row.id] = row
	_rows_from_writes[row.id] = _row_changes

	# Only when that player's rows have already been walked. The map is
	# all-or-nothing — a hit means every row is present — so seeding it with a
	# single row here would make a partial set look complete and hide the rest
	# for the whole launch.
	if _rows_by_player.has(row.player_id) and not row.player_template_id.is_empty():
		(_rows_by_player[row.player_id] as Dictionary)[row.player_template_id] = row

	if _cache != null and _cache.is_enabled():
		# The whole row, in the shape a read stores: a later offline read decodes it.
		_cache.put(_scope(), _KEY_DATA + row.id, {"id": row.id, "player_template_id": row.player_template_id,
			"game_id": row.game_id, "player_id": row.player_id, "data": row.data.to_dictionary(),
			"created_at": row.created_at, "updated_at": row.updated_at})


## The cached copy of one row, or null when there is none.
##
## Only the in-memory copy: the offline path uses this to overlay a change the
## player can see immediately, and a snapshot read would need to go to disk for
## something that is about to be replaced anyway.
func _try_get_cached_row(player_data_id: String) -> FlockPlayerData:
	if player_data_id.is_empty() or not _data_by_id.has(player_data_id):
		return null
	return _data_by_id[player_data_id]


## Forgets one row everywhere it is held, so the next read refetches it.
##
## For a write the server rejected after the SDK had already shown the player the
## change: the optimistic copy is not what the row holds, and no local value can
## be substituted for what the server actually has.
func _evict_player_cache_by_row(player_data_id: String) -> void:
	if player_data_id.is_empty():
		return
	_data_by_id.erase(player_data_id)
	_rows_from_writes.erase(player_data_id)
	_row_changes += 1
	_forget_in_flight(_KEY_DATA + player_data_id)

	# The walked map cannot lose one row and stay all-or-nothing, so the player
	# it belonged to is dropped whole and walked again on the next ask.
	for player in _rows_by_player.keys():
		if (_rows_by_player[player] as Dictionary).values().any(
				func(row: FlockPlayerData) -> bool: return row.id == player_data_id):
			_rows_by_player.erase(player)
			_in_flight.erase(_flight_key_for(str(player), _KEY_MY_ROWS))

	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_scope(), _KEY_DATA + player_data_id)


# ── Internals ────────────────────────────────────────────────────────────────

func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## The signed-in player's rows, keyed by template id, fetched once per launch.
##
## Pages until the reported total is covered — the server's own default page is
## small enough that one page is rarely the whole set.
func _my_rows() -> FlockRequest:
	var player := _session.player_id()
	if _rows_by_player.has(player):
		return FlockRequest._succeeded(_rows_by_player[player])

	var key := _KEY_MY_ROWS
	var joined := _joining(key)
	if joined != null:
		return joined

	var out := FlockRequest.new()
	_share(key, out)
	_walk_pages(out, player, 1, {}, _row_changes)
	return out


## One page of the walk, recursing until the total is covered. [param changes_at_start]
## is [member _row_changes] when the walk began.
func _walk_pages(out: FlockRequest, player: String, page: int, collected: Dictionary,
		changes_at_start: int) -> void:
	_when_done(get_player_data(player, page, DEFAULT_PAGE_SIZE),
		func(result: FlockResult) -> void:
			if not result.ok:
				out._complete(result)
				return
			var answer: FlockPlayerDataPage = result.value
			for row in answer.items:
				# Last row wins for a template with more than one row; the server
				# creates one row per template per player.
				collected[(row as FlockPlayerData).player_template_id] = row
			if answer.has_more() and page < _MAX_PAGES:
				_walk_pages(out, player, page + 1, collected, changes_at_start)
				return
			if _row_changes != changes_at_start:
				# A write, eviction or clear landed while the pages were on the way: these
				# rows may predate it, so they are not kept, and a row written meanwhile
				# replaces the one the server sent before the write.
				for row_id in _rows_from_writes:
					var written: FlockPlayerData = _data_by_id.get(row_id)
					if written != null and written.player_id == player \
							and int(_rows_from_writes[row_id]) > changes_at_start \
							and not written.player_template_id.is_empty():
						collected[written.player_template_id] = written
			else:
				_rows_by_player[player] = collected
			out._complete(FlockResult.success(collected)))


func _to_templates(rows: Array) -> Array:
	var templates: Array = []
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			templates.append(FlockPlayerTemplate.from_dict(row))
	return templates


func _to_rows(rows: Array) -> Array:
	var data: Array = []
	for row in rows:
		if typeof(row) == TYPE_DICTIONARY:
			data.append(FlockPlayerData.from_dict(row))
	return data


func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	return _cached_read(_scope(), key, expected, fetch, build)


## What [method _read] remembers. Two things stay: the rows walked for each player,
## which never touch the snapshot, and a row a write put in memory — the server's answer
## to it, or the change a write queued offline shows until it is sent.
func _forget_in_memory() -> void:
	_templates_by_id.clear()
	_template_id_by_name.clear()
	_template_data.clear()
	for row_id in _data_by_id.keys():
		if not _rows_from_writes.has(row_id):
			_data_by_id.erase(row_id)
	_all_templates = []
	_all_templates_fetched = false


## The same, with no snapshot layer. Pass an empty [param key] to skip
## coalescing as well — for a read whose answer depends on arguments that are
## not in the key, such as a page number.
func _uncached(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	var joined: FlockRequest = _joining(key) if not key.is_empty() else null
	if joined != null:
		return joined
	var request := _finish_read(fetch.call(), expected, build)
	return request if key.is_empty() else _share(key, request)

