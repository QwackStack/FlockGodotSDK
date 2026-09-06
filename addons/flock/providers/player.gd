class_name FlockPlayerProvider
extends FlockProviderBase

## Player data, the templates behind it, and the ban lookup — reached as
## [code]Flock.player[/code].
##
## [codeblock]
## var result := await Flock.player.get_my_data_by_template(template_id).completed
## if result.ok:
##     var level := result.value.data.get_int("Level", 1)
## [/codeblock]
##
## A [FlockPlayerTemplate] describes what one kind of saved row looks like; a
## [FlockPlayerData] is one player's row against it. Both carry their values in
## the same typed-field handle a game config uses.
##
## [b]Read-only.[/b] Writing a row goes through the game-command surface, not
## here — which is also where the offline queue and the money rules live.
##
## [b]The "my" reads need a signed-in player; the rest do not.[/b] Templates are
## game-wide content identified by the API key, so a loading screen can read
## them before anyone signs in.
##
## [b]The ban is never cached.[/b] Everything else here is, twice: an in-memory
## copy per launch, and — for the template list only — a snapshot that serves
## while the server is unreachable.

## First segment of every scope this provider writes, matching the category both
## reference implementations use. The game version leads, as the snapshot store
## requires, so a build shipping a new version can drop the previous one's.
const _SCOPE_LEAF := "player_template"

const _KEY_TEMPLATES := "all"
const _KEY_TEMPLATE := "template_"
const _KEY_TEMPLATE_BY_NAME := "template_name_"
const _KEY_TEMPLATE_DATA := "template_data_"
const _KEY_DATA := "player_data_"
const _KEY_MY_ROWS := "my_rows_"

## What [method get_all_data] asks for when the caller does not say.
##
## [b]Deliberately larger than the server's own default of 10.[/b] A game that
## reads one page and stops would silently see a fraction of what exists — no
## error, just a short list — and 10 is small enough that it would happen on
## almost every real account. Both reference implementations pick the same
## number for the same reason.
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

## Player id -> { template id -> [FlockPlayerData] }.
##
## [b]All-or-nothing per player.[/b] It is filled by walking that player's rows
## in full, so a hit means every row is present and there is no single-row
## refetch path to fall back on. Never written to disk: one player's save is not
## game-wide content, and serving it stale is worse than a request.
var _rows_by_player: Dictionary = {}

## Read key -> the handle already fetching it, so concurrent callers share one
## exchange rather than racing to the same answer.
var _in_flight: Dictionary = {}


# ── Templates ────────────────────────────────────────────────────────────────

## Every player template this game's key can see.
##
## Completes with an [Array] of [FlockPlayerTemplate].
func get_templates() -> FlockRequest:
	if _all_templates_fetched:
		return FlockRequest.succeeded(_all_templates)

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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	if _templates_by_id.has(template_id):
		return FlockRequest.succeeded(_templates_by_id[template_id])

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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template name is required.")
	if _template_id_by_name.has(name) and _templates_by_id.has(_template_id_by_name[name]):
		return FlockRequest.succeeded(_templates_by_id[_template_id_by_name[name]])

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
## first call. Both reference implementations do the same.
##
## Completes with null when no template carries the tag: a game asking "is there
## a currency template" is asking a question, not making a mistake.
##
## Completes with a [FlockPlayerTemplate], or a null value when no template carries the tag.
func get_template_by_tag(tag: String) -> FlockRequest:
	if tag.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template tag is required.")

	var out := FlockRequest.new()
	_when_done(get_templates(), func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		for template in (result.value as Array):
			if (template as FlockPlayerTemplate).tag == tag:
				out.complete(FlockResult.success(template))
				return
		out.complete(FlockResult.success(null)))
	return out


## Every player's rows against one template.
##
## An admin-shaped read: it spans players. For the signed-in player's own row,
## use [method get_my_data_by_template].
##
## Completes with an [Array] of [FlockPlayerData].
func get_template_player_data(template_id: String) -> FlockRequest:
	if template_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	if _template_data.has(template_id):
		return FlockRequest.succeeded(_template_data[template_id])

	return _read(_KEY_TEMPLATE_DATA + template_id, TYPE_ARRAY,
		func() -> FlockRequest:
			return _send("get_player_template_player_data", null,
				{"player_template_id": template_id}, {}, false),
		func(rows: Array) -> Variant:
			var data := _to_rows(rows)
			_template_data[template_id] = data
			return data)


# ── Player data ──────────────────────────────────────────────────────────────

## One row by its id.
func get_data_by_id(player_data_id: String) -> FlockRequest:
	if player_data_id.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A player data id is required.")
	if _data_by_id.has(player_data_id):
		return FlockRequest.succeeded(_data_by_id[player_data_id])

	return _read(_KEY_DATA + player_data_id, TYPE_DICTIONARY,
		func() -> FlockRequest:
			return _send("get_player_data", null, {"player_data_id": player_data_id}, {}, false),
		func(dict: Dictionary) -> Variant:
			var row := FlockPlayerData.from_dict(dict)
			_data_by_id[player_data_id] = row
			return row)


## A page of rows, optionally narrowed to one player.
##
## [b]An empty [param player_id] means every player[/b] — an admin-shaped query
## rather than "mine". [method get_my_data] is the one that answers for the
## signed-in player, and it is named separately so the two cannot be confused at
## a call site.
##
## Completes with a [FlockPlayerDataPage]; check
## [method FlockPlayerDataPage.has_more] before assuming the list is whole.
## Not cached — a page of an admin query is a snapshot of a moving set.
func get_all_data(player_id: String = "", page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if page < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A page must hold at least one row.")

	var query := {"page": page, "limit": limit}
	if not player_id.is_empty():
		query["player_id"] = player_id

	return _uncached("", TYPE_DICTIONARY,
		func() -> FlockRequest: return _send("list_player_data", null, {}, query, false),
		func(dict: Dictionary) -> Variant: return FlockPlayerDataPage.from_dict(dict))


## A page of the signed-in player's rows.
func get_my_data(page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")
	return get_all_data(_session.player_id(), page, limit)


## The signed-in player's row for one template — [b]the code generation seam[/b].
##
## [codeblock]
## var result := await Flock.player.get_my_data_by_template(id).completed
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
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template id is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")

	var out := FlockRequest.new()
	_when_done(_my_rows(), func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		var rows: Dictionary = result.value
		out.complete(FlockResult.success(rows.get(template_id) if rows.has(template_id) else null)))
	return out


## The signed-in player's row for the first template carrying [param tag].
##
## Completes with null when no template carries the tag, or when the player has
## no row against the one that does.
##
## Completes with a [FlockPlayerData], or a null value when there is no such row.
func get_my_data_by_tag(tag: String) -> FlockRequest:
	if tag.is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A template tag is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading your own player data")

	var out := FlockRequest.new()
	_when_done(get_template_by_tag(tag), func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if result.value == null:
			out.complete(FlockResult.success(null))
			return
		_when_done(get_my_data_by_template((result.value as FlockPlayerTemplate).id),
			func(row: FlockResult) -> void: out.complete(row)))
	return out


# ── Bans ─────────────────────────────────────────────────────────────────────

## Whether a player is banned, and from what.
##
## [param player_id] defaults to the signed-in player.
##
## [b]Not being banned is a success.[/b] The server answers 200 with a null
## result for a player with no ban, and that becomes an empty
## [FlockPlayerBan] — [method FlockPlayerBan.is_banned] is the test, not the
## result being null.
##
## [b]Never cached.[/b] A ban is security state the server can change at any
## moment, and a stale "not banned" is the one answer this must never give.
func get_ban(player_id: String = "") -> FlockRequest:
	var subject := player_id
	if subject.is_empty():
		if not _session.is_signed_in():
			return _require_sign_in("Checking a ban without naming a player")
		subject = _session.player_id()

	var out := FlockRequest.new()
	# The route wants the player as a query parameter — it is not in the path,
	# and calling without it answers 422 rather than defaulting to the bearer.
	_when_done(_send("get_player_ban", null, {}, {"player_id": subject}, false),
		func(result: FlockResult) -> void:
			if not result.ok:
				out.complete(result)
				return
			# A null result is the documented "no ban". Anything else must be
			# the record itself.
			if result.value == null:
				out.complete(FlockResult.success(FlockPlayerBan.none()))
				return
			if typeof(result.value) != TYPE_DICTIONARY:
				out.complete(FlockResult.fail(
					FlockError.INVALID_RESPONSE,
					"The server's answer did not carry a ban record."))
				return
			out.complete(FlockResult.success(FlockPlayerBan.from_dict(result.value))))
	return out


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets everything this provider has cached, in memory and on disk.
func clear_cache() -> void:
	_templates_by_id.clear()
	_template_id_by_name.clear()
	_template_data.clear()
	_data_by_id.clear()
	_rows_by_player.clear()
	_all_templates = []
	_all_templates_fetched = false
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())


## Forgets the per-player rows only, keeping the templates.
##
## For sign-out: templates are game-version content and stay valid across a
## change of player, while one player's rows must never be served to the next.
func clear_player_data_cache() -> void:
	_rows_by_player.clear()
	_data_by_id.clear()
	for key in _in_flight.keys():
		if str(key).begins_with(_KEY_MY_ROWS):
			_in_flight.erase(key)


# ── Write-through seams ──────────────────────────────────────────────────────
#
# Called by the command surface when a write changes a row this provider may be
# holding a copy of. Underscored because they are SDK-internal: a game changes a
# row through `Flock.commands`, never by handing this provider a new one.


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
	_data_by_id[row.id] = row

	# Only when that player's rows have already been walked. The map is
	# all-or-nothing — a hit means every row is present — so seeding it with a
	# single row here would make a partial set look complete and hide the rest
	# for the whole launch.
	if _rows_by_player.has(row.player_id) and not row.player_template_id.is_empty():
		(_rows_by_player[row.player_id] as Dictionary)[row.player_template_id] = row

	if _cache != null and _cache.is_enabled():
		_cache.put(_scope(), _KEY_DATA + row.id, row.data.to_dictionary())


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
	_in_flight.erase(_KEY_DATA + player_data_id)

	# The walked map cannot lose one row and stay all-or-nothing, so the player
	# it belonged to is dropped whole and walked again on the next ask.
	for player in _rows_by_player.keys():
		if (_rows_by_player[player] as Dictionary).values().any(
				func(row: FlockPlayerData) -> bool: return row.id == player_data_id):
			_rows_by_player.erase(player)
			_in_flight.erase(_KEY_MY_ROWS + str(player))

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
		return FlockRequest.succeeded(_rows_by_player[player])

	var key := _KEY_MY_ROWS + player
	if _in_flight.has(key):
		return _in_flight[key]

	var out := FlockRequest.new()
	_share(key, out)
	_walk_pages(out, player, 1, {})
	return out


## One page of the walk, recursing until the total is covered.
func _walk_pages(out: FlockRequest, player: String, page: int, collected: Dictionary) -> void:
	_when_done(get_all_data(player, page, DEFAULT_PAGE_SIZE),
		func(result: FlockResult) -> void:
			if not result.ok:
				out.complete(result)
				return
			var answer: FlockPlayerDataPage = result.value
			for row in answer.items:
				# Last row wins for a template with more than one row — the
				# reference implementations key the same way, and the server
				# creates one row per template per player.
				collected[(row as FlockPlayerData).player_template_id] = row
			if answer.has_more() and page < _MAX_PAGES:
				_walk_pages(out, player, page + 1, collected)
				return
			_rows_by_player[player] = collected
			out.complete(FlockResult.success(collected)))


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


## One cached read: cache policy, payload check, then [param build] turns the
## payload into models and records it in memory.
func _read(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()
	return _share(key, _finish(reading, expected, build))


## The same, with no snapshot layer. Pass an empty [param key] to skip
## coalescing as well — for a read whose answer depends on arguments that are
## not in the key, such as a page number.
func _uncached(key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	if not key.is_empty() and _in_flight.has(key):
		return _in_flight[key]
	var request := _finish(fetch.call(), expected, build)
	return request if key.is_empty() else _share(key, request)


## Registers [param request] as the one in flight for [param key], releasing it
## when it settles. A handle already done is never registered — there is nothing
## left to join, and it would hand out a stale answer while it sat there.
func _share(key: String, request: FlockRequest) -> FlockRequest:
	if request.is_done():
		return request
	_in_flight[key] = request
	request.completed.connect(
		func(_result: FlockResult) -> void: _in_flight.erase(key), CONNECT_ONE_SHOT)
	return request


func _finish(reading: FlockRequest, expected: int, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != expected:
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected %s."
					% ["list" if expected == TYPE_ARRAY else "object"]))
			return
		out.complete(FlockResult.success(build.call(result.value))))
	return out


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure or an in-memory hit completes
## before anything can connect, and connecting to a signal that has already
## fired would wait forever.
func _when_done(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)
