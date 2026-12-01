extends RefCounted

## P6 — leaderboards: boards, standings, my rank, around me.
##
## [b]Every fixture here is copied off the running backend on 2026-09-06[/b],
## nulls and all. Two of those nulls are the whole ticket:
##
## - [b]An unranked player.[/b] `me` answers `{"rank": null, "score": null}`
##   with both keys [i]present[/i] — the P1 trap, where `get(key, 0)` hands back
##   the stored null. It is also the ordinary state of every new player, not an
##   edge case, so it is pinned in both directions: ranked and unranked.
## - [b]`country` on every standings row.[/b] Present-as-null on all ten live
##   entries, so a naive read produces the non-empty `"<null>"`.
##
## Three failures worth fearing on this surface:
##
## - [b]Route shadowing.[/b] `/v1/leaderboard/by-name/{name}` is a strict prefix
##   of all three of its siblings, so a general-first route table silently
##   swallows standings, my-rank and around-me alike. Proved by registering the
##   fake general-first.
## - [b]Caching live competition.[/b] The board's configuration is authored
##   content and caches; standings and placements are a race in progress and
##   must not, at either layer. Asserted behaviourally, not by file name.
## - [b]`page = 0`.[/b] The server answers it with a 500, so the local guard is a
##   correctness requirement rather than a nicety.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/leaderboard"

# Route substrings for the fake. Order matters — see _route_table(). The bare
# by-name route is a prefix of the other three, so it is registered LAST.
const STANDINGS := "/v1/leaderboard/by-name/HighScoreTest/standings"
const MY_RANK := "/v1/leaderboard/by-name/HighScoreTest/me"
const AROUND_ME := "/v1/leaderboard/by-name/HighScoreTest/around-me"
const BOARD := "/v1/leaderboard/by-name/"


# ── Fixtures, off the wire ───────────────────────────────────────────────────

## `GET /v1/leaderboard/by-name/HighScoreTest`, verbatim.
const _BOARD := '{"id":"01KZ3ZY8RQHTXRK9VS8H89P296","name":"HighScoreTest",' \
	+ '"value_type":"integer","direction":"higher","aggregation":"best",' \
	+ '"window_type":"never","scope":"global"}'

## `GET .../standings?page=1&limit=50`, trimmed to three rows.
##
## `country` and `block_mode` are null on every live row and are kept that way.
## The third row's null `player_name` is the one constructed member: no current
## entry has one, but the server builds the name with a dict lookup that answers
## None for a player row it cannot find (a deleted player keeps its entry), and
## it travels the identical code path `country` does.
const _STANDINGS := '{"window":"all","total":11,"items":[' \
	+ '{"rank":1,"player_id":"01M0CB5H13PX5THS12FGDG1YRJ","player_name":"lb-50508c93",' \
	+ '"score":501.0,"country":null,"achieved_at":"2026-08-19T06:26:04.230035","block_mode":null},' \
	+ '{"rank":2,"player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","player_name":"SalmanQwacksGodot",' \
	+ '"score":42.0,"country":"US","achieved_at":"2026-09-06T12:54:30.169642","block_mode":null},' \
	+ '{"rank":3,"player_id":"01KYMERPHQGSE6M26JDY6B68G6","player_name":null,' \
	+ '"score":0.0,"country":null,"achieved_at":"2026-08-03T14:20:14.498585","block_mode":null}' \
	+ '],"refused_recently":0,"bounds_refused_recently":0}'

## `GET .../me` for a player who is on the board.
const _RANKED := '{"player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","window":"all","rank":3,"score":42.0}'

## `GET .../me?window=2026-W31` — a window this player has no entry in. The
## ordinary answer for a new player on any board.
const _UNRANKED := '{"player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","window":"2026-W31",' \
	+ '"rank":null,"score":null}'

## `GET .../around-me?n=2` for an unranked player: no position to centre on, so
## no rows — while `total` still reports the board's size.
const _AROUND_EMPTY := '{"window":"all","total":10,"items":[],' \
	+ '"refused_recently":0,"bounds_refused_recently":0}'


static func _routes() -> Array:
	return [
		{"key": "get_leaderboard_by_name", "path": "/v1/leaderboard/by-name/{name}",
			"bearer": false},
		{"key": "get_standings", "path": "/v1/leaderboard/by-name/{name}/standings",
			"bearer": false},
		{"key": "get_my_rank", "path": "/v1/leaderboard/by-name/{name}/me",
			"bearer": true},
		{"key": "get_around_me", "path": "/v1/leaderboard/by-name/{name}/around-me",
			"bearer": true},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_constants(t)
	_board_model(t)
	_format_score(t)
	_window_keys(t)
	_entry_model(t)
	_standings_model(t)
	_rank_model(t)
	await _guards(t)
	await _routing(t)
	await _shadowing(t)
	await _decoding(t)
	await _board_cached(t)
	await _never_cached(t)
	await _in_flight(t)
	await _clear_cache(t)
	_withheld_members(t)
	_hints(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("P6 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], "GET", "every route on this surface is a read")

		t.test("%s is enveloped" % [key])
		# All four wrap their model in `result`. Unusually for this API the whole
		# surface agrees, so there is no odd one out to get wrong — but it is
		# still read off the spec rather than assumed from the path.
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ENVELOPED)

		t.test("%s carries the bearer rule the server enforces" % [key])
		# Measured: /me and /around-me answer 401 `player.missing_token` without
		# one; the board and its standings are public.
		t.equal(endpoint["bearer"], r["bearer"])

		t.test("%s stays retryable" % [key])
		t.check(endpoint["retryable"], "a read has no side effect to re-apply")

	t.test("no id-addressed leaderboard route is in the table")
	# The by-id reads do not exist on /v1 and are not coming — owner-confirmed.
	# An unused builder for a route that does not exist is what shipped a dead
	# read surface on two other engines, so the absence is asserted rather than
	# assumed.
	for key in FlockEndpoints.ALL:
		var path: String = FlockEndpoints.ALL[key]["path"]
		if path.begins_with("/v1/leaderboard"):
			t.check(path.begins_with("/v1/leaderboard/by-name/"),
				"%s addresses a board by something other than its name" % [key])

	t.test("the leaderboard methods exist on FlockLeaderboardProvider")
	var kit := _kit(t)
	var provider := FlockLeaderboardProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"])
	for name in ["get_by_name", "get_standings", "get_my_rank", "get_around_me", "clear_cache"]:
		t.check(provider.has_method(name), "missing " + name)

	t.test("the provider writes nothing")
	# A score is written through the command surface, never here. If a write ever
	# appears on this provider it must be a deliberate decision, not a drift.
	#
	# Comment lines are stripped first, and that is not a detail: the class doc
	# deliberately points a reader at `update_player_data_field` as the way to
	# move a score, so a raw substring scan would fail on the documentation it
	# wants to keep. Scan the code, not the prose.
	var source := _code_only(FileAccess.get_file_as_string(
		"res://addons/flock/providers/leaderboard.gd"))
	for verb in ['"POST"', '"PATCH"', '"DELETE"', "update_player_data", "add_game_funds"]:
		t.check(not source.contains(verb), "the provider must not " + verb)

	t.test("and the stripper leaves real code alone")
	# The control: without it the check above would pass just as happily against
	# a stripper that returned an empty string.
	t.check(_code_only(FileAccess.get_file_as_string(
		"res://addons/flock/providers/leaderboard.gd")).contains('_send("get_standings"'),
		"the code the provider really runs must survive stripping")


# ── Constants ────────────────────────────────────────────────────────────────

func _constants(t) -> void:
	t.section("P6 — constants")

	t.test("the wire vocabularies match the spec's enums")
	# Read off the OpenAPI document, not invented. An unfamiliar value passes
	# through verbatim, so these are the values to compare against rather than
	# the values the server is limited to.
	t.equal(FlockLeaderboard.VALUE_TYPE_INTEGER, "integer")
	t.equal(FlockLeaderboard.VALUE_TYPE_FLOAT, "float")
	t.equal(FlockLeaderboard.VALUE_TYPE_DURATION, "duration")
	t.equal(FlockLeaderboard.DIRECTION_HIGHER, "higher")
	t.equal(FlockLeaderboard.DIRECTION_LOWER, "lower")
	t.equal(FlockLeaderboard.AGGREGATION_BEST, "best")
	t.equal(FlockLeaderboard.AGGREGATION_LATEST, "latest")
	t.equal(FlockLeaderboard.AGGREGATION_SUM, "sum")
	t.equal(FlockLeaderboard.WINDOW_TYPE_NEVER, "never")
	t.equal(FlockLeaderboard.WINDOW_TYPE_WEEKLY, "weekly")
	t.equal(FlockLeaderboard.WINDOW_TYPE_SEASONAL, "seasonal")
	t.equal(FlockLeaderboard.SCOPE_GLOBAL, "global")
	t.equal(FlockLeaderboard.SCOPE_COUNTRY, "country")

	t.test("every constant here carries a domain prefix, so none can shadow a global")
	# A GDScript class constant shadows a global of the same name, silently and
	# totally: naming one of these TYPE_* would make `typeof(x) == TYPE_STRING`
	# compare an int against the String "string" and be false forever, so every
	# typed read would return its fallback and nothing would report a fault.
	#
	# [b]This is a naming-discipline check, not a collision proof, and the engine
	# is the reason.[/b] Measured on 4.7.1: `ClassDB.class_exists("@GlobalScope")`
	# is false and `class_get_integer_constant_list("@GlobalScope")` errors, and
	# `Expression` resolves no global constant at all — `TYPE_STRING` parses and
	# then fails to execute exactly as an invented name does. So nothing at
	# runtime can enumerate global scope or tell a real collision from a
	# nonexistent one, and an in-engine probe would be inert while looking
	# thorough. What is checkable is asserted: the class-name space, the prefix,
	# and (above) that each constant still holds its wire value.
	for name in [
		"VALUE_TYPE_INTEGER", "VALUE_TYPE_FLOAT", "VALUE_TYPE_DURATION",
		"DIRECTION_HIGHER", "DIRECTION_LOWER",
		"AGGREGATION_BEST", "AGGREGATION_LATEST", "AGGREGATION_SUM",
		"WINDOW_TYPE_NEVER", "WINDOW_TYPE_WEEKLY", "WINDOW_TYPE_SEASONAL",
		"SCOPE_GLOBAL", "SCOPE_COUNTRY",
	]:
		t.check(not ClassDB.class_exists(name), name + " collides with a class name")
		var prefixed := false
		for prefix in ["VALUE_TYPE_", "DIRECTION_", "AGGREGATION_", "WINDOW_TYPE_", "SCOPE_"]:
			if name.begins_with(prefix):
				prefixed = true
		t.check(prefixed, name + " has no domain prefix to keep it out of global scope")


# ── Models ───────────────────────────────────────────────────────────────────

func _board_model(t) -> void:
	t.section("P6 — FlockLeaderboard")

	var board := FlockLeaderboard.from_dict(_parse(_BOARD))

	t.test("a board decodes")
	t.equal(board.id, "01KZ3ZY8RQHTXRK9VS8H89P296")
	t.equal(board.name, "HighScoreTest")
	t.equal(board.value_type, FlockLeaderboard.VALUE_TYPE_INTEGER)
	t.equal(board.direction, FlockLeaderboard.DIRECTION_HIGHER)
	t.equal(board.aggregation, FlockLeaderboard.AGGREGATION_BEST)
	t.equal(board.window_type, FlockLeaderboard.WINDOW_TYPE_NEVER)
	t.equal(board.scope, FlockLeaderboard.SCOPE_GLOBAL)

	t.test("is_higher_better reads the direction, in both directions")
	t.check(board.is_higher_better())
	var lower := FlockLeaderboard.from_dict({"direction": "lower"})
	t.check(not lower.is_higher_better(), "a best-time board is not higher-is-better")
	t.check(lower.has_known_direction())

	t.test("a direction this build predates is not silently 'lower'")
	# The check is `== higher`, deliberately not `!= lower`, so an unfamiliar
	# direction answers false to is_higher_better — and has_known_direction is
	# what tells a caller that false means "unknown" rather than "lower".
	var future := FlockLeaderboard.from_dict({"direction": "closest_to_par"})
	t.check(not future.is_higher_better())
	t.check(not future.has_known_direction(),
		"an unfamiliar direction must not pass as a known one")
	t.equal(future.direction, "closest_to_par", "the value passes through verbatim")


func _format_score(t) -> void:
	t.section("P6 — FlockLeaderboard.format_score")

	var integer := FlockLeaderboard.from_dict({"value_type": "integer"})
	var decimal := FlockLeaderboard.from_dict({"value_type": "float"})
	var duration := FlockLeaderboard.from_dict({"value_type": "duration"})

	t.test("an integer board renders the float the wire actually sends")
	# This is the point of the method. Every JSON number reaches GDScript as a
	# float, so a live `integer` board answers 42.0 and renders as "42.0"
	# everywhere that does not know better.
	t.equal(integer.format_score(42.0), "42")
	t.equal(integer.format_score(501.0), "501")
	t.equal(integer.format_score(0.0), "0")
	t.equal(integer.format_score(-7.0), "-7")

	t.test("a float board keeps its decimals and drops the padding")
	t.equal(decimal.format_score(1.5), "1.5")
	t.equal(decimal.format_score(2.0), "2")
	t.equal(decimal.format_score(3.25), "3.25")

	t.test("a duration board renders seconds as a clock")
	# The wire says "duration" and nothing else; that the unit is seconds is
	# knowledge that lives here or nowhere.
	t.equal(duration.format_score(91.5), "1:31.500")
	t.equal(duration.format_score(3725.25), "1:02:05.250")
	t.equal(duration.format_score(0.0), "0:00.000")
	t.equal(duration.format_score(-12.0), "-0:12.000")

	t.test("a value type this build predates renders as a whole number")
	var future := FlockLeaderboard.from_dict({"value_type": "elo_bracket"})
	t.equal(future.format_score(1234.0), "1234",
		"an unfamiliar type must not invent precision the board may not have")

	t.test("a score that is not there renders as nothing, not as zero")
	# So an unranked FlockPlayerRank.score can be passed straight in.
	t.equal(integer.format_score(null), "")
	t.equal(integer.format_score(NAN), "")
	t.equal(integer.format_score(INF), "")
	t.equal(integer.format_score("not a number"), "")


func _window_keys(t) -> void:
	t.section("P6 — FlockLeaderboardWindow")

	t.test("the live window is the empty key, and is never sent")
	t.equal(FlockLeaderboardWindow.LIVE, "")

	t.test("a season key carries the prefix the server expects")
	t.equal(FlockLeaderboardWindow.season("winter24"), "season:winter24")

	t.test("an empty season id answers LIVE, not a malformed prefix")
	# `"season:"` would be a window the board has nothing under, which answers
	# 200 with an empty board — a typo that reads as "nobody has scored".
	t.equal(FlockLeaderboardWindow.season(""), FlockLeaderboardWindow.LIVE)

	t.test("a raw period key passes through verbatim")
	t.equal(FlockLeaderboardWindow.period("2026-W31"), "2026-W31")

	t.test("a window key is not a board's window type")
	# Two vocabularies that share no values. Sending WINDOW_TYPE_WEEKLY as a
	# window key reads as a key the board has nothing under.
	t.check(FlockLeaderboardWindow.LIVE != FlockLeaderboard.WINDOW_TYPE_NEVER)


func _entry_model(t) -> void:
	t.section("P6 — FlockStandingEntry")

	var rows: Array = _parse(_STANDINGS)["items"]
	var first := FlockStandingEntry.from_dict(rows[0])
	var second := FlockStandingEntry.from_dict(rows[1])
	var third := FlockStandingEntry.from_dict(rows[2])

	t.test("an entry decodes")
	t.equal(first.rank, 1)
	t.equal(first.player_id, "01M0CB5H13PX5THS12FGDG1YRJ")
	t.equal(first.player_name, "lb-50508c93")
	t.equal(first.score, 501.0)
	t.equal(first.achieved_at, "2026-08-19T06:26:04.230035",
		"the timestamp is kept as sent — no timezone, microsecond fraction and all")

	t.test("a null country does not become \"<null>\"")
	# Present-as-null on every live row, so `get("country", "")` returns the
	# stored null and `str(null)` is the non-empty "<null>".
	t.equal(first.country, "")
	t.check(not first.has_country())

	t.test("a country that IS sent survives — the null handling is not a blanket wipe")
	t.equal(second.country, "US")
	t.check(second.has_country())

	t.test("a null player name does not become \"<null>\" either")
	t.equal(third.player_name, "")
	t.check(not third.has_player_name())

	t.test("a player name that IS sent survives")
	t.equal(second.player_name, "SalmanQwacksGodot")
	t.check(second.has_player_name())


func _standings_model(t) -> void:
	t.section("P6 — FlockStandings")

	var page_one := FlockStandings.from_dict(_parse(_STANDINGS), 1, 3)

	t.test("a slice decodes")
	t.equal(page_one.window, "all",
		"a board that never buckets resolves to 'all', not to its window_type")
	t.equal(page_one.total, 11)
	t.equal(page_one.items.size(), 3)
	t.check(page_one.items[0] is FlockStandingEntry)

	t.test("has_more counts against the total, not against how full the page came back")
	# Page 1 of 3 out of 11: a "was the page full" check would agree here and
	# disagree on the last page, which is exactly where it costs an empty
	# request to find out.
	t.check(page_one.is_paged())
	t.check(page_one.has_more())
	t.equal(page_one.seen(), 3)

	t.test("a final page that is exactly full still reports no more")
	var last := FlockStandings.from_dict(_parse(_STANDINGS), 4, 3)
	t.check(not last.has_more(), "4 * 3 >= 11, so there is nothing beyond it")
	t.equal(last.seen(), 11, "seen never overruns the total")

	t.test("an unpaged slice says so, and never claims there is more")
	# around-me returns a window centred on the player, not a page — and the
	# response carries no page size to echo, so 0/0 is what the provider stamps.
	var around := FlockStandings.from_dict(_parse(_AROUND_EMPTY), 1, 0)
	t.check(not around.is_paged())
	t.equal(around.page, 1, "the first page is 1 everywhere, an around-me slice included")
	t.equal(FlockStandings.new().page, 1)
	t.check(not around.has_more(), "has_more has no meaning on an unpaged read")
	t.equal(around.seen(), 0)

	t.test("an unranked player's around-me is empty while the board is not")
	t.equal(around.items.size(), 0)
	t.equal(around.total, 10, "the board's size is still reported")

	t.test("contains_player finds the signed-in player in a page")
	t.check(page_one.contains_player("01M0XFVSBZDY5NNNRMR5GMQ6RC"))
	t.check(not page_one.contains_player("nobody"))


func _rank_model(t) -> void:
	t.section("P6 — FlockPlayerRank")

	t.test("a ranked player decodes")
	var ranked := FlockPlayerRank.from_dict(_parse(_RANKED))
	t.check(ranked.is_ranked())
	t.equal(ranked.rank, 3)
	t.equal(ranked.score, 42.0)
	t.equal(ranked.window, "all")
	t.equal(ranked.player_id, "01M0XFVSBZDY5NNNRMR5GMQ6RC")

	t.test("an unranked player is a successful read, not a failure")
	# Both members are present-as-null, so `get("rank", 0)` returns the stored
	# null rather than 0 — and this is the ordinary state of a new player on
	# every board in the game.
	var unranked := FlockPlayerRank.from_dict(_parse(_UNRANKED))
	t.check(not unranked.is_ranked())
	t.equal(unranked.rank, 0)
	t.equal(unranked.score, 0.0)
	t.equal(unranked.window, "2026-W31", "the window is still echoed back")
	t.equal(unranked.player_id, "01M0XFVSBZDY5NNNRMR5GMQ6RC")

	t.test("is_ranked is the only test — a zero score is not an absent one")
	# A score of exactly 0 is legitimate on any board, and negative scores are
	# legitimate on a lower-is-better one, so neither member can carry its own
	# absence.
	var zero := FlockPlayerRank.from_dict(
		_parse('{"player_id":"p","window":"all","rank":9,"score":0.0}'))
	t.check(zero.is_ranked())
	t.equal(zero.score, 0.0)
	var negative := FlockPlayerRank.from_dict(
		_parse('{"player_id":"p","window":"all","rank":1,"score":-12.5}'))
	t.check(negative.is_ranked())
	t.equal(negative.score, -12.5)

	t.test("an unranked score formats as nothing rather than as zero")
	var board := FlockLeaderboard.from_dict(_parse(_BOARD))
	t.equal(board.format_score(unranked.score if unranked.is_ranked() else null), "")


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("P6 — guards")

	var kit := _kit(t)
	var provider := FlockLeaderboardProvider.new(
		kit["http"], kit["session"], kit["events"], kit["cache"])

	t.test("every read refuses an empty board name without sending")
	for call in [
		provider.get_by_name(""), provider.get_standings(""),
		provider.get_my_rank(""), provider.get_around_me(""),
	]:
		var result: FlockResult = await t.await_request(call)
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0, "nothing should have been sent")

	t.test("page 0 is refused locally")
	# Not a style guard: measured against the live server, `page=0` answers a
	# 500 `internal_error`, so an off-by-one at a call site would surface as a
	# backend fault rather than as the caller mistake it is.
	var bad_page: FlockResult = await t.await_request(provider.get_standings("B", 0))
	t.equal(bad_page.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("an empty page and no neighbours are refused too")
	var bad_limit: FlockResult = await t.await_request(provider.get_standings("B", 1, 0))
	t.equal(bad_limit.error_code(), FlockError.INVALID_ARGUMENT)
	var bad_n: FlockResult = await t.await_request(provider.get_around_me("B", 0))
	t.equal(bad_n.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0, "still nothing sent")

	t.test("the two bearer reads refuse a signed-out player without spending a request")
	var no_rank: FlockResult = await t.await_request(provider.get_my_rank("HighScoreTest"))
	t.equal(no_rank.error_code(), FlockError.NOT_SIGNED_IN)
	var no_around: FlockResult = await t.await_request(provider.get_around_me("HighScoreTest"))
	t.equal(no_around.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0, "a guaranteed 401 is not worth a round trip")

	t.test("the two public reads have NO sign-in guard")
	# Asserted as an absence. Both routes are open to signed-out players, so
	# adding a guard here would look like consistency while being a regression:
	# a menu that describes a board before anyone signs in would stop working.
	var open_kit := _kit(t)
	var open_provider := FlockLeaderboardProvider.new(
		open_kit["http"], open_kit["session"], open_kit["events"], open_kit["cache"])
	open_kit["http"].routes = _route_table()
	var board: FlockResult = await t.await_request(open_provider.get_by_name("HighScoreTest"))
	t.check(board.ok, "reading a board signed out must reach the server")
	var standings: FlockResult = await t.await_request(
		open_provider.get_standings("HighScoreTest"))
	t.check(standings.ok, "reading standings signed out must reach the server")
	t.equal(open_kit["http"].calls.size(), 2)


# ── Routing and the wire ─────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("P6 — routing")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	t.test("each read calls its own route")
	await t.await_request(provider.get_by_name("HighScoreTest"))
	t.equal(http.calls[-1], BOARD)
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.equal(http.calls[-1], STANDINGS)
	await t.await_request(provider.get_my_rank("HighScoreTest"))
	t.equal(http.calls[-1], MY_RANK)
	await t.await_request(provider.get_around_me("HighScoreTest"))
	t.equal(http.calls[-1], AROUND_ME)

	t.test("standings sends the page it was asked for")
	await t.await_request(provider.get_standings("HighScoreTest", 2, 25))
	t.check(http.last_url.contains("page=2"), http.last_url)
	t.check(http.last_url.contains("limit=25"), http.last_url)

	t.test("the SDK names a page size rather than leaving the server to default it")
	# The response carries no page size to echo back, so has_more() is computed
	# against what was asked for — which means it has to be asked for.
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.check(http.last_url.contains("limit=%d" % [FlockLeaderboardProvider.DEFAULT_PAGE_SIZE]),
		http.last_url)

	t.test("around-me sends its neighbour count")
	await t.await_request(provider.get_around_me("HighScoreTest", 3))
	t.check(http.last_url.contains("n=3"), http.last_url)

	t.test("the optional filters are omitted when empty, not sent blank")
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.check(not http.last_url.contains("window="), http.last_url)
	t.check(not http.last_url.contains("country="), http.last_url)

	t.test("and are sent when given")
	await t.await_request(provider.get_standings(
		"HighScoreTest", 1, 50, FlockLeaderboardWindow.season("winter24"), "US"))
	t.check(http.last_url.contains("window=season%3Awinter24"),
		"the colon must be encoded: " + http.last_url)
	t.check(http.last_url.contains("country=US"), http.last_url)

	t.test("my-rank carries the filters too, and no page")
	await t.await_request(provider.get_my_rank(
		"HighScoreTest", FlockLeaderboardWindow.period("2026-W31")))
	t.check(http.last_url.contains("window=2026-W31"), http.last_url)
	t.check(not http.last_url.contains("page="), "my-rank does not page")

	t.test("a board name is percent-encoded into the path")
	# A name with a space or a slash must not silently address another route.
	http.routes = {"/v1/leaderboard/by-name/": [{"text": _enveloped(_BOARD)}]}
	await t.await_request(provider.get_by_name("Top Scores/Weekly"))
	t.check(http.last_url.contains("Top%20Scores%2FWeekly"), http.last_url)


func _shadowing(t) -> void:
	t.section("P6 — route shadowing")

	t.test("the bare by-name route is a prefix of all three of its siblings")
	# Stated as an assertion because it is the reason the fake's table below is
	# ordered, and the reason a first-match route table has to be built
	# specific-first everywhere in this SDK.
	for path in [
		FlockEndpoints.get_endpoint("get_standings")["path"],
		FlockEndpoints.get_endpoint("get_my_rank")["path"],
		FlockEndpoints.get_endpoint("get_around_me")["path"],
	]:
		t.check(path.begins_with(FlockEndpoints.get_endpoint("get_leaderboard_by_name")["path"]),
			path + " no longer extends the by-name route")

	t.test("a general-first route table swallows the three specific reads")
	# The counter-case for the ordering above: with the bare route registered
	# first, every sibling matches it and answers a board where standings were
	# asked for. Dictionary iteration is insertion-ordered, so this is a real
	# hazard rather than a hypothetical one.
	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	http.routes = {
		BOARD: [{"text": _enveloped(_BOARD)}],
		STANDINGS: [{"text": _enveloped(_STANDINGS)}],
	}
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.equal(http.calls[-1], BOARD,
		"general-first means the standings read matched the board route")


func _decoding(t) -> void:
	t.section("P6 — decoding through the transport")

	var kit := _kit(t, false, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	t.test("an enveloped board unwraps to the model")
	var board: FlockResult = await t.await_request(provider.get_by_name("HighScoreTest"))
	t.check(board.ok, board.error_code())
	t.check(board.value is FlockLeaderboard)
	t.equal(board.value.name, "HighScoreTest")

	t.test("standings unwrap, and the requested page reaches the model")
	var page: FlockResult = await t.await_request(
		provider.get_standings("HighScoreTest", 1, 3))
	t.check(page.ok, page.error_code())
	t.check(page.value is FlockStandings)
	t.equal(page.value.page, 1)
	t.equal(page.value.limit, 3, "the model carries what the SDK asked for")
	t.check(page.value.has_more())

	t.test("around-me unwraps unpaged")
	var around: FlockResult = await t.await_request(provider.get_around_me("HighScoreTest"))
	t.check(around.ok, around.error_code())
	t.check(around.value is FlockStandings)
	t.check(not around.value.is_paged(), "around-me must never claim to be a page")

	t.test("my rank unwraps")
	var mine: FlockResult = await t.await_request(provider.get_my_rank("HighScoreTest"))
	t.check(mine.ok, mine.error_code())
	t.check(mine.value is FlockPlayerRank)
	t.check(mine.value.is_ranked())

	t.test("an unknown board name propagates the server's own code")
	# A caller mistake, not an empty board — and the code is what a caller
	# branches on.
	http.routes = {BOARD: [{"status": 404, "text":
		'{"detail":{"code":"leaderboard.not_found","message":"Leaderboard \'Nope\' not found"}}'}]}
	var missing: FlockResult = await t.await_request(provider.get_by_name("Nope"))
	t.check(not missing.ok)
	t.equal(missing.error_code(), "leaderboard.not_found")

	t.test("a payload that is not an object is reported as an SDK-side misread")
	http.routes = {BOARD: [{"text": '{"error":{"code":null},"result":[1,2,3]}'}]}
	var wrong: FlockResult = await t.await_request(provider.get_by_name("Weird"))
	t.check(not wrong.ok)
	t.equal(wrong.error_code(), FlockError.INVALID_RESPONSE)


# ── Caching ──────────────────────────────────────────────────────────────────

func _board_cached(t) -> void:
	t.section("P6 — a board's configuration caches at both layers")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	t.test("a repeat read of the same board costs no request")
	await t.await_request(provider.get_by_name("HighScoreTest"))
	var sent: int = http.calls.size()
	var again: FlockResult = await t.await_request(provider.get_by_name("HighScoreTest"))
	t.check(again.ok)
	t.equal(http.calls.size(), sent, "the second read should have been served in memory")

	t.test("a board survives to a fresh provider through the snapshot, while offline")
	# The snapshot is not a freshness cache: FlockCache serves it only while the
	# transport believes it is offline, and otherwise calls and writes through.
	var offline := _kit(t, true, true, true)
	offline["cache"] = FlockCache.new(
		FlockSnapshotStore.new(ROOT), func() -> bool: return true)
	var cold := FlockLeaderboardProvider.new(
		offline["http"], offline["session"], offline["events"], offline["cache"])
	var served: FlockResult = await t.await_request(cold.get_by_name("HighScoreTest"))
	t.check(served.ok, "an unreachable server must still answer a board it has seen")
	t.equal(served.value.name, "HighScoreTest")
	t.equal(offline["http"].calls.size(), 0, "and must not have called to do it")


func _never_cached(t) -> void:
	t.section("P6 — standings and placements never reach either layer")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	t.test("a repeat read of the same standings page calls again")
	# The behavioural assertion, not a file-name one. A memoizing implementation
	# would serve the second read for free and this is what notices.
	await t.await_request(provider.get_standings("HighScoreTest"))
	var after_first: int = http.calls.size()
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.equal(http.calls.size(), after_first + 1, "standings must be re-read, never memoized")

	await t.await_request(provider.get_my_rank("HighScoreTest"))
	var after_rank: int = http.calls.size()
	await t.await_request(provider.get_my_rank("HighScoreTest"))
	t.equal(http.calls.size(), after_rank + 1, "a placement must be re-read")

	await t.await_request(provider.get_around_me("HighScoreTest"))
	var after_around: int = http.calls.size()
	await t.await_request(provider.get_around_me("HighScoreTest"))
	t.equal(http.calls.size(), after_around + 1, "around-me must be re-read")

	t.test("nothing but a board reached disk")
	# Boards are counted by prefix and everything else by exclusion, which is the
	# only form that can catch the bug: a caching implementation picks its own
	# key, so a test looking for a specific standings file name would not see it.
	# Anything under this scope that is not a board is the failure.
	var files := _files_in(scope_of(ROOT))
	t.check(not files.is_empty(), "the board should have been snapshotted at least")
	for name in files:
		t.check(str(name).begins_with("board_"),
			"a non-board snapshot reached disk: " + str(name))

	t.test("and while offline they FAIL rather than serving a stale board")
	# The consequence worth stating: a leaderboard read that cannot reach the
	# server is honestly a failure. Serving a race that has since moved on, as
	# though it were current, is the worse answer.
	var offline := _kit(t, true, true, true)
	offline["cache"] = FlockCache.new(
		FlockSnapshotStore.new(ROOT), func() -> bool: return true)
	var cold := FlockLeaderboardProvider.new(
		offline["http"], offline["session"], offline["events"], offline["cache"])
	var board: FlockResult = await t.await_request(cold.get_by_name("HighScoreTest"))
	t.check(board.ok, "the board is authored content and still answers")
	var standings: FlockResult = await t.await_request(cold.get_standings("HighScoreTest"))
	t.check(not standings.ok, "standings must not be served from a snapshot")
	var mine: FlockResult = await t.await_request(cold.get_my_rank("HighScoreTest"))
	t.check(not mine.ok, "a placement must not be served from a snapshot")

	t.test("so clear_cache has no player-scoped state to get wrong")
	# The settlement of the cross-player scope both reference engines carry: not
	# a scoped key, but nothing player-scoped stored at all. Asserted as source
	# absence because there is no behaviour left to observe once the data is
	# never written. In-flight keys are scoped by player in FlockProviderBase, so
	# this provider has no reason to name the player anywhere at all.
	var source := FileAccess.get_file_as_string(
		"res://addons/flock/providers/leaderboard.gd")
	t.check(not source.contains("player_id()"),
		"a player-scoped key here either duplicates the base class's scoping or caches placements")


func _in_flight(t) -> void:
	t.section("P6 — in-flight coalescing")

	var kit := _kit(t, false, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	t.test("two callers on the same frame share one exchange")
	# Only testable because the fake answers on a later frame. A synchronous
	# fake would resolve the first handle before the second caller ran, and an
	# implementation that sends twice would pass.
	var first := provider.get_standings("HighScoreTest")
	var second := provider.get_standings("HighScoreTest")
	var a: FlockResult = await t.await_request(first)
	var b: FlockResult = await t.await_request(second)
	t.check(a.ok and b.ok)
	t.equal(http.calls.size(), 1, "two callers, one request")

	t.test("different pages are different reads")
	http.calls.clear()
	var p1 := provider.get_standings("HighScoreTest", 1, 10)
	var p2 := provider.get_standings("HighScoreTest", 2, 10)
	await t.await_request(p1)
	await t.await_request(p2)
	t.equal(http.calls.size(), 2, "coalescing must key on the whole query, not the board")

	t.test("and the handle is released once it settles")
	http.calls.clear()
	await t.await_request(provider.get_standings("HighScoreTest"))
	t.equal(http.calls.size(), 1, "a settled handle must not be handed out again")

	t.test("a request settling after a clear does not release the one that replaced it")
	# clear_cache() empties the map while a read is on its way, and a new call then
	# registers under the same key. The older reply must not remove the newer
	# registration, or the next caller sends a second exchange.
	var older := FlockRequest.new()
	var newer := FlockRequest.new()
	provider._share("probe", older)
	provider.clear_cache()
	provider._share("probe", newer)
	older._complete(FlockResult.success(1))
	await t.settle()
	t.check(provider._in_flight.values().has(newer), "the late settle released the newer request")
	newer._complete(FlockResult.success(2))
	await t.settle()
	t.check(provider._joining("probe") == null, "and the newer one is still released when it settles")


func _clear_cache(t) -> void:
	t.section("P6 — clear_cache")

	var kit := _kit(t, true, false, true)
	var http = kit["http"]
	http.routes = _route_table()
	var provider := FlockLeaderboardProvider.new(
		http, kit["session"], kit["events"], kit["cache"])

	await t.await_request(provider.get_by_name("HighScoreTest"))
	t.check(not _files_in(scope_of(ROOT)).is_empty(), "a snapshot should exist first")

	provider.clear_cache()

	t.test("it drops the in-memory copy")
	var sent: int = http.calls.size()
	await t.await_request(provider.get_by_name("HighScoreTest"))
	t.equal(http.calls.size(), sent + 1, "the board should have been re-read")

	t.test("it drops the snapshot too")
	provider.clear_cache()
	t.equal(_files_in(scope_of(ROOT)).size(), 0)


# ── Members the server sends and the SDK deliberately does not read ──────────

func _withheld_members(t) -> void:
	t.section("P6 — studio-only members are deliberately not modelled")

	# Three members are declared in the spec and present on every client
	# response, and all three are structurally constant there: the backend
	# computes them only when `include_shadowed` is set, which is a studio route
	# and never a /v1 one. Modelling any of them would put a permanent 0 or null
	# on the surface where a game would fairly read it as information.
	#
	# This is the inverse of `leaderboard_refusals`, which IS information and
	# which this SDK does model — on the write that caused it. The test is not
	# "is it declared" but "can it ever carry a value here".
	var source := FileAccess.get_file_as_string("res://addons/flock/models/standings.gd")
	var entry_source := FileAccess.get_file_as_string(
		"res://addons/flock/models/standing_entry.gd")

	t.test("refused_recently is not read off the standings payload")
	t.check(not source.contains('get("refused_recently'),
		"always 0 on a client read — the counts are moderation state")
	t.check(not source.contains('get("bounds_refused_recently'))

	t.test("block_mode is not read off a standings entry")
	t.check(not entry_source.contains('get("block_mode'),
		"always null on a client read — a shadowed player must never learn they are")

	t.test("a standings slice decoded off the wire exposes none of them")
	# Asserted against the real property list rather than the source, so a member
	# added by any route — a wire read, a later edit — is caught.
	var standings := FlockStandings.from_dict(_parse(_STANDINGS), 1, 3)
	for withheld in ["refused_recently", "bounds_refused_recently"]:
		t.check(not _has_property(standings, withheld),
			withheld + " must not exist on the model at all")
	t.check(not _has_property(standings.items[0], "block_mode"),
		"block_mode must not exist on an entry")

	t.test("but the members that DO carry information are there")
	# The control. Without it the loop above would pass against a model that had
	# lost every member, which is not what it is meant to prove.
	for present in ["window", "total", "items", "page", "limit"]:
		t.check(_has_property(standings, present), "missing " + present)

	t.test("the refusals a game CAN see are still modelled, on the write")
	# The counter-case at the level of the decision: this surface withholds the
	# aggregate counts, and the command surface reports the refusals themselves.
	# Both are correct, and confusing the two would either leak moderation state
	# or drop feedback a game genuinely needs.
	var refusal := FlockLeaderboardRefusal.from_dict({
		"leaderboard_id": "lb-1", "leaderboard_name": "HighScoreTest",
		"reason": "gain_limit", "retryable": true, "retry_after_seconds": 30})
	t.equal(refusal.leaderboard_name, "HighScoreTest")
	t.check(refusal.retryable)
	t.equal(refusal.retry_after_seconds, 30)
	t.check(refusal.has_retry_delay())


# ── Hints ────────────────────────────────────────────────────────────────────

func _hints(t) -> void:
	t.section("P6 — error hints")

	t.test("the board-not-found code has a hint")
	t.check(FlockErrorHints.has_hint("leaderboard.not_found"))

	t.test("it names this SDK's surface and no other engine's")
	var hint := FlockErrorHints.for_code("leaderboard.not_found")
	t.check(hint.contains("FlockStandings"), hint)
	for foreign in ["Unity", "Unreal", "MonoBehaviour", "Blueprint", "UPROPERTY"]:
		t.check(not hint.contains(foreign), "hint text mentions " + foreign)


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("P6 — FlockClient -> Flock.leaderboard")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	t.test("leaderboard is null before initialize")
	t.equal(client.leaderboard, null)

	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	t.check(client.initialize(config).ok)

	t.test("initialize builds the leaderboard provider")
	t.check(client.leaderboard is FlockLeaderboardProvider)

	t.test("it shares the client's transport, session and cache")
	t.check(client.leaderboard._http == client._http)
	t.check(client.leaderboard._session != null)
	t.check(client.leaderboard._cache != null)

	client.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

## The fake's table, specific routes FIRST — the bare by-name route is a prefix
## of all three of its siblings, and matching is first-hit over an
## insertion-ordered Dictionary.
func _route_table() -> Dictionary:
	return {
		STANDINGS: [{"text": _enveloped(_STANDINGS)}],
		MY_RANK: [{"text": _enveloped(_RANKED)}],
		AROUND_ME: [{"text": _enveloped(_AROUND_EMPTY)}],
		BOARD: [{"text": _enveloped(_BOARD)}],
	}


## Wraps a payload the way every route on this surface really answers —
## including the `"error": {"code": null}` a real 200 carries, which is the
## shape that broke every enveloped route in P1.
func _enveloped(payload: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":' \
		+ payload + "}"


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


## [param source] with every comment line removed, so a source scan measures
## what the file does rather than what its documentation mentions.
func _code_only(source: String) -> String:
	var kept := PackedStringArray()
	for line in source.split("\n"):
		if not str(line).strip_edges().begins_with("#"):
			kept.append(line)
	return "\n".join(kept)


## Whether [param object] declares [param name] as a script property.
##
## `get(name)` cannot answer this — it returns null both for a member holding
## null and for one that does not exist, which is the same conflation this whole
## section is about.
func _has_property(object: Object, name: String) -> bool:
	for entry in object.get_property_list():
		if str(entry.get("name", "")) == name:
			return true
	return false


func _kit(t, caching: bool = true, offline: bool = false, signed_in: bool = false) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if signed_in:
		session.adopt({
			"player_id": "01M0XFVSBZDY5NNNRMR5GMQ6RC",
			"access_token": "access-token",
			"refresh_token": "refresh-token",
		}, "email")
	return {"http": http, "events": events, "cache": cache, "session": session}


func scope_of(root: String) -> String:
	return ProjectSettings.globalize_path(root).path_join("gv-1").path_join("leaderboard")


func _files_in(absolute: String) -> Array:
	if not DirAccess.dir_exists_absolute(absolute):
		return []
	var names: Array = []
	var dir := DirAccess.open(absolute)
	if dir == null:
		return names
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not dir.current_is_dir():
			names.append(entry)
		entry = dir.get_next()
	dir.list_dir_end()
	return names


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		var full := path.path_join(entry)
		if dir.current_is_dir():
			_delete_tree(full)
		else:
			DirAccess.remove_absolute(full)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)
