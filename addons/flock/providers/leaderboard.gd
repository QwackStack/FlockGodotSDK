class_name FlockLeaderboardProvider
extends FlockProviderBase

## Boards, standings and where the player stands — reached as `Flock.leaderboard`.
##
## [codeblock]
## var page := await Flock.leaderboard.get_standings("HighScores").completed
## if page.ok:
##     for entry in page.value.items:
##         print(entry.rank, " ", entry.player_id, " ", entry.score)
##
## var mine := await Flock.leaderboard.get_my_rank("HighScores").completed
## if mine.ok and mine.value.is_ranked():
##     print("you are #", mine.value.rank)
## [/codeblock]
##
## [b]Four reads and nothing else.[/b] A game never writes a score here. Boards
## project over player data, so a score changes by writing the field the board
## watches — [method FlockCommandProvider.update_player_data_field] — and a board
## that then turns the update away says so on that write, as a
## [FlockLeaderboardRefusal].
##
## [b]Boards are addressed by name, and only by name.[/b] This API has no
## id-addressed read; [member FlockLeaderboard.id] is carried for logging and for
## matching a refusal back to its board, not for reading one. A name this game
## does not have answers `leaderboard.not_found`, which is a caller mistake
## rather than an empty board.
##
## [b]Only a board's configuration is cached; nothing else is, at either
## layer.[/b] A board's shape is authored in the dashboard and changes when a
## developer changes it, so it caches exactly like the shop catalogue. Standings
## and placements change continuously through other players, so a stored copy is
## not a slightly old version of the truth but a picture of a race that has since
## moved on — and it would be served as though it were current. The same rule
## already covers the ban lookup and everything player-side in the shop.
##
## Two consequences worth naming. Reading standings while the transport believes
## it is offline [b]fails[/b] rather than answering an old board, which is the
## honest result. And because nothing player-scoped is ever stored,
## [method clear_cache] has no player-scoped state to get wrong: one player's
## placement can never be served to the next on a shared device, and signing out
## needs no call here.

## First segment of every scope this provider writes. The game version comes
## first, as the snapshot store requires, so a build shipping a new version drops
## the previous one's answers.
const _SCOPE_LEAF := "leaderboard"

const _KEY_BOARD := "board:"

## What the server itself defaults `limit` to on the standings route. Sent
## explicitly rather than left off, because the response carries no page size to
## echo back and [method FlockStandings.has_more] is computed against the one the
## SDK asked for.
const DEFAULT_PAGE_SIZE := 50

## What the server defaults `n` to on the around-me route.
const DEFAULT_NEIGHBOURS := 5

var _boards_by_name: Dictionary = {}
var _in_flight: Dictionary = {}


## A board's configuration, by the name the dashboard gives it.
##
## [b]Open to signed-out players[/b] — the route carries no bearer, so a menu can
## describe a board before anyone has signed in.
##
## Cached in memory for the launch and snapshotted for offline reads, because a
## board's shape is authored content rather than live state.
func get_by_name(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A leaderboard name is required.")

	if _boards_by_name.has(name):
		return FlockRequest.succeeded(_boards_by_name[name])

	return _read(_KEY_BOARD + name,
		func() -> FlockRequest:
			return _send("get_leaderboard_by_name", null, {"name": name}, {}, false),
		func(data: Dictionary) -> Variant:
			var board := FlockLeaderboard.from_dict(data)
			_boards_by_name[name] = board
			return board)


## One page of a board's standings, best rank first.
##
## [param page] is 1-based. [param window] selects which bucket to read — see
## [FlockLeaderboardWindow]; the default reads the board's live window.
## [param country] narrows to one country on a
## [constant FlockLeaderboard.SCOPE_COUNTRY] board.
##
## [b]Needs no signed-in player.[/b] Standings are public.
##
## [b]Neither the window nor the country is validated by the server.[/b] A window
## key or a country the board has nothing under answers 200 with an empty board
## rather than an error, so an empty result means "nothing matched" and
## [member FlockStandings.window] echoes back what was actually read.
func get_standings(
	name: String,
	page: int = 1,
	limit: int = DEFAULT_PAGE_SIZE,
	window: String = FlockLeaderboardWindow.LIVE,
	country: String = ""
) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A leaderboard name is required.")
	# Not a style guard: the server answers `page=0` with a 500, so an unchecked
	# off-by-one at a call site would surface as a backend fault.
	if page < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A page must hold at least one entry.")

	var query := {"page": page, "limit": limit}
	_add_filters(query, window, country)

	return _live("standings:%s:%d:%d:%s:%s" % [name, page, limit, window, country],
		func() -> FlockRequest:
			return _send("get_standings", null, {"name": name}, query, false),
		func(data: Dictionary) -> Variant:
			return FlockStandings.from_dict(data, page, limit))


## Where the signed-in player stands on one board.
##
## Answers a [FlockPlayerRank] whose [method FlockPlayerRank.is_ranked] is false
## when they have no entry — a new player, or a window they did not play in.
## That is a successful read, not a failure.
func get_my_rank(
	name: String,
	window: String = FlockLeaderboardWindow.LIVE,
	country: String = ""
) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A leaderboard name is required.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading your rank")

	var query := {}
	_add_filters(query, window, country)

	return _live("me:%s:%s:%s" % [name, window, country],
		func() -> FlockRequest:
			return _send("get_my_rank", null, {"name": name}, query, true),
		func(data: Dictionary) -> Variant: return FlockPlayerRank.from_dict(data))


## The entries either side of the signed-in player, for a "you are here" view.
##
## [param neighbours] is how many to show on each side.
##
## [b]An unranked player gets an empty slice, not their neighbours.[/b] There is
## no position to centre on, so [member FlockStandings.items] comes back empty
## while [member FlockStandings.total] still reports the board's size — a real
## state every new player is in, and worth asking
## [method get_my_rank] about before showing this.
##
## The result is not paged: [method FlockStandings.has_more] is false on it, and
## [method FlockStandings.is_paged] says so.
func get_around_me(
	name: String,
	neighbours: int = DEFAULT_NEIGHBOURS,
	window: String = FlockLeaderboardWindow.LIVE,
	country: String = ""
) -> FlockRequest:
	if name.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A leaderboard name is required.")
	if neighbours < 1:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "Ask for at least one neighbour.")
	if not _session.is_signed_in():
		return _require_sign_in("Reading the standings around you")

	var query := {"n": neighbours}
	_add_filters(query, window, country)

	return _live("around:%s:%d:%s:%s" % [name, neighbours, window, country],
		func() -> FlockRequest:
			return _send("get_around_me", null, {"name": name}, query, true),
		# Unpaged: 0/0 is what makes has_more() false, rather than a lie computed
		# from a page size this read never had.
		func(data: Dictionary) -> Variant: return FlockStandings.from_dict(data, 0, 0))


# ── Cache ────────────────────────────────────────────────────────────────────

## Forgets the board configurations this provider has cached, in memory and on
## disk.
##
## [b]There is no player-scoped counterpart because nothing player-scoped is ever
## cached.[/b] Standings, placements and around-me results never reach either
## layer, so this cannot drop one player's data on behalf of another — call it
## after editing a board in the dashboard, not on sign-out.
func clear_cache() -> void:
	_boards_by_name.clear()
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_scope())


# ── Internals ────────────────────────────────────────────────────────────────

func _scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF]


## Adds the two optional filters both standings reads share.
##
## Omitted when empty rather than sent blank, per the wire convention — and
## because an empty `country` on a country-scoped board would otherwise read as a
## deliberate filter on the empty country rather than as no filter at all.
static func _add_filters(query: Dictionary, window: String, country: String) -> void:
	if not window.is_empty():
		query["window"] = window
	if not country.is_empty():
		query["country"] = country


## A cached read: in-memory, then the snapshot policy, coalesced while in flight.
func _read(key: String, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	var reading := _cache.read_through(_scope(), key, fetch) if _cache != null else fetch.call()
	return _share(key, _finish(reading, build))


## A read that touches neither cache layer, but still coalesces.
##
## Coalescing costs nothing and is right here in a way it is not for a purchase:
## two callers asking the same board for the same page on one frame want the same
## answer, and sending twice would only spend a request to get it. What it does
## [i]not[/i] do is remember that answer — the next call sends again, which is
## the whole point.
func _live(key: String, fetch: Callable, build: Callable) -> FlockRequest:
	if _in_flight.has(key):
		return _in_flight[key]
	return _share(key, _finish(fetch.call(), build))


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


func _finish(reading: FlockRequest, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != TYPE_DICTIONARY:
			# All four routes are enveloped and the decoder has already unwrapped
			# `result`; anything else means the SDK misread the response rather
			# than the server answering oddly.
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected object."))
			return
		out.complete(FlockResult.success(build.call(result.value))))
	return out


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure or an in-memory hit completes
## before anything can connect, and connecting to a signal that has already fired
## would wait forever.
func _when_done(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)
