extends RefCounted

## G46 — matchmaking rules, teams and replacement players: what [FlockMatchRules]
## puts on a search (alone and as a party) and what it refuses before sending; the
## team on each seat; the session's [FlockReplacementSearch] and the host's
## find_replacement_players() / stop_finding_replacement_players(); and a searching
## player picked as a replacement, whose search ends matched with the running session.
##
## [b]The answers follow the server's own shapes[/b], read off its schemas
## (`Qwacks/Spikes/INTAKE-godot-G45-G46-2026-12-12.md` sections 3 to 5): a session's
## `backfill` is its newest search for replacement players, whatever became of it, and
## a seat's `team` is null outside a queue with teams. The fakes and answers are the
## matchmaking and sessions suites'.

const AuthSuite := preload("res://tests/test_auth.gd")
const LiveSuite := preload("res://tests/test_live_updates.gd")
const MatchSuite := preload("res://tests/test_matchmaking.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")

# The searching player and the party's other member, as the matchmaking suite names them.
const PLAYER := MatchSuite.PLAYER
const FRIEND := MatchSuite.FRIEND
const QUEUE := MatchSuite.QUEUE
const TICKET := MatchSuite.TICKET
const PARTY := MatchSuite.PARTY
const SEARCH := MatchSuite.CREATE
const BY_NAME := MatchSuite.BY_NAME
# The seated players, as the sessions suite names them.
const HOST := SessionSuite.HOST
const SEATED := SessionSuite.FRIEND
const THIRD := SessionSuite.THIRD
const SESSION := SessionSuite.SESSION
const HEARTBEAT := SessionSuite.HEARTBEAT
const BY_ID := SessionSuite.BY_ID
## Finding (POST) and stopping (DELETE) share it; it goes before BY_ID, whose address it holds.
const REPLACEMENTS := "/backfill"

## Kept for the whole run: their helpers await, and a suite made for one call would be freed mid-await.
var _matching := MatchSuite.new()
var _sessions := SessionSuite.new()


func run(t) -> void:
	await _rules_on_the_wire(t)
	await _a_partys_rules(t)
	await _rules_refused(t)
	await _teams(t)
	await _the_replacement_search(t)
	await _finding_and_stopping(t)
	await _picked_as_a_replacement(t)


## Rules with [param values] set.
static func _rules(values: Dictionary) -> FlockMatchRules:
	var rules := FlockMatchRules.new()
	for member in values:
		rules.set(member, values[member])
	return rules


## A session answer, enveloped: the sessions suite's, each seat on its team in
## [param teams] (null for the rest), and [param search] as its `backfill`.
static func _session(seats: Array, host: String = HOST, options: Dictionary = {}, teams: Dictionary = {},
		search: Variant = null) -> String:
	var answer: Dictionary = JSON.parse_string(SessionSuite._session(seats, host, options))
	for seat in answer["participants"]:
		seat["team"] = teams.get(seat["player_id"])
	answer["backfill"] = search
	return PartySuite._enveloped(JSON.stringify(answer))


## A session's `backfill` as the server writes it.
static func _search(status: String, seats_open: int, seats_filled: int) -> Dictionary:
	return {"id": "01M9B0BACKF1LLREQUEST00000", "status": status, "queue_id": QUEUE, "target_players": 4,
		"seats_open": seats_open, "seats_filled": seats_filled, "expires_at": "2026-12-12T10:05:00.000000Z",
		"ended_at": null, "created_at": "2026-12-12T10:00:00.000000Z"}


## The update a player picked as a replacement hears: its ticket matched into a running session.
static func _picked() -> String:
	return PartySuite._enveloped(('{"events":[{"id":"1796295905362-0","at":"2026-12-12T10:01:00.000000Z",'
		+ '"type":"ticket.changed","reason":"backfilled","party_id":null,"ticket_id":"%s","status":"matched",'
		+ '"match_id":"01M9A7HFXVDVZZF3EBNH3GFEF3","session_id":"%s","host_epoch":null,"connection_epoch":null}],'
		+ '"cursor":"1796295905362-0","resync":false}') % [TICKET, SESSION])


## A search alone carrying [param rules]; the body it sent.
func _searched_with(t, rules: FlockMatchRules) -> String:
	var kit: Dictionary = _matching._kit(t)
	kit["http"].routes = {BY_NAME: [{"text": MatchSuite._queue()}], SEARCH: [{"text": MatchSuite._made([MatchSuite._ticket()])}]}
	var result: FlockResult = await t.await_request(kit["provider"].find_match("ranked", rules))
	t.check(result.ok, str(result.error_code()))
	var body: String = kit["http"].bodies.get(SEARCH, "")
	_matching._free(kit)
	return body


## A matchmaking kit holding the party [PLAYER, FRIEND], PLAYER leading.
func _party_kit(t) -> Dictionary:
	var kit: Dictionary = _matching._kit(t)
	kit["http"].routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		MatchSuite.CURRENT: [MatchSuite._refused(404, "matchmaking.ticket_not_found")]}
	kit["party"] = (await t.await_request(kit["provider"].get_my_party())).value
	kit["http"].routes = {BY_NAME: [{"text": MatchSuite._queue()}], SEARCH: [{"text": MatchSuite._made([
		MatchSuite._ticket(MatchSuite.FRIEND_TICKET, {"player": FRIEND, "party": PARTY}), MatchSuite._ticket(TICKET, {"party": PARTY})])}]}
	kit["http"].calls.clear()
	return kit


## A sessions kit holding [param answer], found through get_my_session.
func _holding(t, answer: String, player: String = HOST) -> Dictionary:
	var kit: Dictionary = _sessions._kit(t, player)
	kit["http"].routes = {HEARTBEAT: [{"text": answer}], SessionSuite.CURRENT: [{"text": answer}]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_session())
	await t.process_frame
	kit["held"] = result.value
	kit["http"].calls.clear()
	kit["http"].methods.clear()
	return kit


# ── Rules on the wire ────────────────────────────────────────────────────────

func _rules_on_the_wire(t) -> void:
	t.section("Match rules: what a search alone sends")

	t.test("region, skill and pings go out as the server names them, spaces around a region dropped and pings whole")
	var body := await _searched_with(t, _rules({"region": " eu-west ", "skill": 1450,
		"pings": {"eu-west": 32, " us-east ": 95.0}}))
	t.equal(body, '{"pings":{"eu-west":32,"us-east":95},"queue_id":"%s","region":"eu-west","skill":1450}' % QUEUE)

	t.test("a skill of 0 is sent: only null leaves it out; a fraction is sent as it is, a whole float whole")
	t.equal(await _searched_with(t, _rules({"skill": 0})), '{"queue_id":"%s","skill":0}' % QUEUE)
	t.equal(await _searched_with(t, _rules({"skill": -12.5})), '{"queue_id":"%s","skill":-12.5}' % QUEUE)
	t.equal(await _searched_with(t, _rules({"skill": 1450.0})), '{"queue_id":"%s","skill":1450}' % QUEUE)

	t.test("rules with nothing set, a region of spaces, or no rules at all send what find_match() alone sends")
	for rules in [null, FlockMatchRules.new(), _rules({"region": "   "})]:
		t.equal(await _searched_with(t, rules), '{"queue_id":"%s"}' % QUEUE, str(rules))

	t.test("what the rules held when find_match() was called is sent: a change during the queue's lookup is not")
	var kit: Dictionary = _matching._kit(t)
	kit["http"].routes = {BY_NAME: [{"text": MatchSuite._queue()}], SEARCH: [{"text": MatchSuite._made([MatchSuite._ticket()])}]}
	var changed := _rules({"region": "eu-west"})
	var request: FlockRequest = kit["provider"].find_match("ranked", changed)
	changed.region = "r".repeat(40)
	changed.skill = 7
	await t.await_request(request)
	t.equal(kit["http"].bodies.get(SEARCH, ""), '{"queue_id":"%s","region":"eu-west"}' % QUEUE)
	_matching._free(kit)

	t.test("the server's limits are sent, not refused: a 32-character region, +/-1,000,000,000, 32 pings, 0 and 60,000 ms")
	var pings := {}
	for i in 32:
		pings["region-%02d" % i] = 0 if i == 0 else 60000
	body = await _searched_with(t, _rules({"region": "r".repeat(32), "skill": -1000000000, "pings": pings}))
	var sent: Dictionary = JSON.parse_string(body)
	t.equal(sent.get("region"), "r".repeat(32))
	t.equal(sent.get("skill"), -1000000000.0)
	t.equal((sent.get("pings", {}) as Dictionary).size(), 32)
	t.check(body.contains('"region-00":0') and body.contains('"region-31":60000'), body)
	t.equal((JSON.parse_string(await _searched_with(t, _rules({"skill": 1000000000}))) as Dictionary).get("skill"), 1000000000.0)


func _a_partys_rules(t) -> void:
	t.section("Match rules: a party's search")
	var kit := await _party_kit(t)
	var party: FlockParty = kit["party"]
	var http: AuthSuite.RouteFake = kit["http"]

	t.test("the leader's values go at the top, a member's own under members; a member with nothing set is left out")
	var rules := _rules({"region": "eu-west", "skill": 1200})
	rules.set_for_member(FRIEND, _rules({"skill": 1500, "pings": {"us-east": 40}}))
	rules.set_for_member(PLAYER, FlockMatchRules.new())
	var result: FlockResult = await t.await_request(party.find_match("squad", rules))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[SEARCH], ('{"members":{"%s":{"pings":{"us-east":40},"skill":1500}},"party_id":"%s",'
		+ '"queue_id":"%s","region":"eu-west","skill":1200}') % [FRIEND, PARTY, QUEUE])
	_matching._free(kit)

	t.test("the party's search carries the leader's attributes at the top; a member's own rules with attributes are refused")
	kit = await _party_kit(t)
	var with_attributes := _rules({"region": "eu-west", "attributes": {"mode": "squad"}})
	await t.await_request((kit["party"] as FlockParty).find_match("squad", with_attributes))
	t.equal(kit["http"].bodies[SEARCH], '{"attributes":{"mode":"squad"},"party_id":"%s","queue_id":"%s","region":"eu-west"}' % [PARTY, QUEUE])
	kit["http"].calls.clear()
	with_attributes.set_for_member(FRIEND, _rules({"attributes": {"mode": "solo"}}))
	var refused: FlockResult = await t.await_request((kit["party"] as FlockParty).find_match("squad", with_attributes))
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(refused.error.message.contains("attributes") and refused.error.fix.contains("FlockParty.find_match()"), refused.error.fix)
	t.equal(kit["http"].calls.size(), 0, "nothing sent")
	_matching._free(kit)

	t.test("set_for_member() with null takes the member back to the leader's values")
	kit = await _party_kit(t)
	rules.set_for_member(FRIEND, null)
	await t.await_request((kit["party"] as FlockParty).find_match("squad", rules))
	t.equal(kit["http"].bodies[SEARCH], '{"party_id":"%s","queue_id":"%s","region":"eu-west","skill":1200}' % [PARTY, QUEUE])
	_matching._free(kit)

	t.test("rules for 16 members are sent: the most a party's search carries")
	kit = await _party_kit(t)
	var sixteen := FlockMatchRules.new()
	for i in 16:
		sixteen.set_for_member("player-%02d" % i, _rules({"skill": i}))
	result = await t.await_request((kit["party"] as FlockParty).find_match("squad", sixteen))
	t.check(result.ok, str(result.error_code()))
	t.equal(((JSON.parse_string(kit["http"].bodies[SEARCH]) as Dictionary).get("members", {}) as Dictionary).size(), 16)
	_matching._free(kit)

	t.test("a queue that needs a value no player sent keeps its own code, with a hint naming FlockMatchRules")
	kit = await _party_kit(t)
	kit["http"].routes[SEARCH] = [PartySuite._refusal(400, "matchmaking.search_input_required",
		"This queue matches by region and player %s sent no region" % FRIEND)]
	result = await t.await_request((kit["party"] as FlockParty).find_match("squad", _rules({"skill": 3})))
	t.equal(result.error_code(), FlockError.MATCHMAKING_SEARCH_INPUT_REQUIRED)
	t.check(result.error.hint() == FlockErrorHints.for_code("matchmaking.search_input_required"))
	t.check(result.error.hint().contains("FlockMatchRules") and result.error.hint().contains("set_for_member()"),
		result.error.hint())
	t.check(result.error.hint().contains('"Same region only"') and result.error.hint().contains('"Similar skill only"'),
		"and the way out for a game without one: " + result.error.hint())
	t.equal(kit["http"].count(SEARCH), 1, "a search is never sent twice")
	t.check(kit["provider"]._search == null, "nothing is held")
	_matching._free(kit)


# ── Refused before sending ───────────────────────────────────────────────────

func _rules_refused(t) -> void:
	t.section("Match rules: refused before sending")
	var kit: Dictionary = _matching._kit(t)
	var provider: FlockMultiplayerProvider = kit["provider"]
	var too_many := {}
	for i in 33:
		too_many["region-%02d" % i] = 30
	var with_a_member := _rules({"region": "eu-west"})
	with_a_member.set_for_member(FRIEND, _rules({"skill": 1}))

	t.test("a value the server would refuse, and another player's rules on a search alone, are refused with a fix")
	for rules in [_rules({"region": "r".repeat(33)}), _rules({"region": " %s " % "r".repeat(33)}),
			_rules({"skill": NAN}), _rules({"skill": INF}), _rules({"skill": -INF}), _rules({"skill": 1000000001}),
			_rules({"skill": -1000000000.5}), _rules({"skill": "1450"}), _rules({"skill": true}),
			_rules({"pings": too_many}), _rules({"pings": {"": 30}}), _rules({"pings": {"   ": 30}}),
			_rules({"pings": {"r".repeat(33): 30}}), _rules({"pings": {5: 30}}),
			_rules({"pings": {"eu": -1}}), _rules({"pings": {"eu": 60001}}), _rules({"pings": {"eu": 32.5}}),
			_rules({"pings": {"eu": "32"}}), _rules({"pings": {"eu": NAN}}), _rules({"pings": {"eu": 300, " eu ": 40}}), with_a_member]:
		var refused: FlockResult = await t.await_request(provider.find_match("ranked", rules))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT,
			"%s / %s / %s" % [rules.region, str(rules.skill), str(rules.pings)])
		t.check(not refused.error.fix.is_empty(), refused.error.message)
	t.equal(kit["http"].calls.size(), 0, "nothing is sent, not even the queue's lookup")

	t.test("another player's rules on a search alone say how to search as a party")
	var refused: FlockResult = await t.await_request(provider.find_match("ranked", with_a_member))
	t.check(refused.error.fix.contains("FlockParty.find_match()"), refused.error.fix)
	_matching._free(kit)

	t.test("a party's search with rules for 17 members, a member's rules setting members, or a member's bad value is refused")
	kit = await _party_kit(t)
	var seventeen := FlockMatchRules.new()
	for i in 17:
		seventeen.set_for_member("player-%02d" % i, _rules({"skill": i}))
	var nested := FlockMatchRules.new()
	var friends := FlockMatchRules.new()
	friends.set_for_member(PLAYER, _rules({"skill": 1}))
	nested.set_for_member(FRIEND, friends)
	var bad_member := FlockMatchRules.new()
	bad_member.set_for_member(FRIEND, _rules({"region": "r".repeat(40)}))
	for rules in [seventeen, nested, bad_member]:
		refused = await t.await_request((kit["party"] as FlockParty).find_match("squad", rules))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not refused.error.fix.is_empty(), refused.error.message)
	t.check(refused.error.message.contains(FRIEND), "the member's bad value names the member: " + refused.error.message)
	t.equal(kit["http"].calls.size(), 0)
	_matching._free(kit)


# ── Teams ────────────────────────────────────────────────────────────────────

func _teams(t) -> void:
	t.section("Match rules: the team on each seat")
	var kit := await _holding(t, _session([HOST, SEATED, THIRD], HOST, {}, {HOST: 1, SEATED: 2}))
	var held: FlockMultiplayerSession = kit["held"]

	t.test("each seat reads its team, and a seat with none (joined by code) reads 0")
	t.equal(held.players.size(), 3)
	t.equal([held.players[0].team, held.players[1].team, held.players[2].team], [1, 2, 0])

	t.test("a session with no teams reads 0 on every seat")
	kit["http"].routes = {BY_ID: [{"text": _session([HOST, SEATED])}]}
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	kit["loop"].answer(200, SessionSuite._update("session.changed", "player_left"))
	await t.wait(0.1)
	t.equal(held.players.size(), 2)
	t.equal([held.players[0].team, held.players[1].team], [0, 0])
	_sessions._free(kit)


# ── The replacement search on the session ────────────────────────────────────

func _the_replacement_search(t) -> void:
	t.section("Replacement players: the search the session reads")
	var kit := await _holding(t, _session([HOST, SEATED], HOST, {}, {}, _search("open", 2, 0)))
	var held: FlockMultiplayerSession = kit["held"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]
	var http: AuthSuite.RouteFake = kit["http"]
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)

	t.test("a session's open search reads its status, seats and end")
	var search := held.replacement_search
	t.check(search != null, "read off the session")
	t.equal(search.status, FlockReplacementSearch.STATUS_OPEN)
	t.equal(search.seats_open, 2)
	t.equal(search.seats_filled, 0)
	t.equal(search.expires_at, "2026-12-12T10:05:00.000000Z")

	t.test("the server's change brings the search as it is now")
	http.calls.clear()
	http.routes = {BY_ID: [{"text": _session([HOST, SEATED, PLAYER, FRIEND], HOST, {}, {}, _search("filled", 0, 2))}]}
	loop.answer(200, SessionSuite._update("session.changed", "backfill_changed"))
	await t.wait(0.1)
	t.equal(http.calls, [BY_ID] as Array[String])
	t.equal(held.replacement_search.status, FlockReplacementSearch.STATUS_FILLED)
	t.equal(held.replacement_search.seats_open, 0)
	t.equal(held.replacement_search.seats_filled, 2)
	t.check(held.replacement_search != search, "a new object for each reading")
	t.equal(search.status, FlockReplacementSearch.STATUS_OPEN, "the one read before is left as it was")

	t.test("a status the server added is kept as it is")
	http.routes = {BY_ID: [{"text": _session([HOST, SEATED], HOST, {}, {}, _search("paused", 2, 0))}]}
	loop.answer(200, SessionSuite._update("session.changed", "backfill_changed"))
	await t.wait(0.1)
	t.equal(held.replacement_search.status, "paused")

	t.test("a session with no search reads null")
	http.routes = {BY_ID: [{"text": _session([HOST, SEATED])}]}
	loop.answer(200, SessionSuite._update("session.changed", "backfill_changed"))
	await t.wait(0.1)
	t.check(held.replacement_search == null)
	_sessions._free(kit)


# ── Finding and stopping ─────────────────────────────────────────────────────

func _finding_and_stopping(t) -> void:
	t.section("Replacement players: find_replacement_players() and stop_finding_replacement_players()")
	var kit := await _holding(t, _session([HOST, SEATED]))
	var held: FlockMultiplayerSession = kit["held"]
	var http: AuthSuite.RouteFake = kit["http"]
	var opened := _session([HOST, SEATED], HOST, {}, {}, _search("open", 2, 0))
	var searches_raised: Array = []
	held.replacement_search_changed.connect(func(search: FlockReplacementSearch) -> void: searches_raised.append(search.status))

	t.test("find_replacement_players() posts with no body for the queue's own time limit; the answer is the reading")
	http.routes = {REPLACEMENTS: [{"text": opened}]}
	var result: FlockResult = await t.await_request(held.find_replacement_players())
	t.check(result.ok and result.value == held, str(result.error_code()))
	await t.wait(0.1)
	t.equal(searches_raised, [FlockReplacementSearch.STATUS_OPEN], "replacement_search_changed with the open search")
	t.equal(http.calls, [REPLACEMENTS] as Array[String])
	t.equal(http.methods, ["POST"] as Array[String])
	t.equal(http.bodies[REPLACEMENTS], "")
	t.equal(held.replacement_search.status, FlockReplacementSearch.STATUS_OPEN)
	t.equal(held.replacement_search.seats_open, 2)

	t.test("a time limit goes out as time_limit_seconds; 15 and 3600 are the server's own limits")
	for seconds in [60, 15, 3600]:
		await t.await_request(held.find_replacement_players(seconds))
		t.equal(http.bodies[REPLACEMENTS], '{"time_limit_seconds":%d}' % seconds)

	t.test("a time limit outside 15 to 3600 (0 aside) is refused before sending, with a fix")
	http.calls.clear()
	for seconds in [14, 3601, -1]:
		var refused: FlockResult = await t.await_request(held.find_replacement_players(seconds))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT, str(seconds))
		t.check(refused.error.fix.contains("15 to 3600"), refused.error.fix)
	t.equal(http.calls.size(), 0)

	t.test("stop_finding_replacement_players() sends a DELETE with no body, and reads the search stopped")
	http.methods.clear()
	http.routes = {REPLACEMENTS: [{"text": _session([HOST, SEATED], HOST, {}, {}, _search("cancelled", 0, 1))}]}
	result = await t.await_request(held.stop_finding_replacement_players())
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.calls, [REPLACEMENTS] as Array[String])
	t.equal(http.methods, ["DELETE"] as Array[String])
	t.equal(http.bodies[REPLACEMENTS], "")
	t.equal(held.replacement_search.status, FlockReplacementSearch.STATUS_CANCELLED)
	await t.wait(0.1)
	t.equal(searches_raised, [FlockReplacementSearch.STATUS_OPEN, FlockReplacementSearch.STATUS_CANCELLED],
		"raised again only when it changed: the same open search answered three times raised nothing more")

	t.test("a search that had already ended counts as stopped: the session is read so it says what ended it")
	http.calls.clear()
	http.methods.clear()
	http.routes = {REPLACEMENTS: [PartySuite._refusal(404, "multiplayer.backfill_not_found", "No backfill request is open for this session")],
		BY_ID: [{"text": _session([HOST, SEATED, PLAYER], HOST, {}, {}, _search("filled", 0, 1))}]}
	result = await t.await_request(held.stop_finding_replacement_players())
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.calls, [REPLACEMENTS, BY_ID] as Array[String])
	t.equal(http.methods, ["DELETE", "GET"] as Array[String])
	t.equal(held.replacement_search.status, FlockReplacementSearch.STATUS_FILLED, "read before it completed")
	t.check(not held.has_ended())

	t.test("each is sent again after a lost answer: finding answers the open search, stopping counts the re-send as stopped")
	http.max_attempts = 2
	http.retry_base_delay_seconds = 0.01
	t.check(FlockEndpoints.get_endpoint("find_session_replacement_players")["retryable"])
	t.check(FlockEndpoints.get_endpoint("stop_finding_session_replacement_players")["retryable"])
	http.calls.clear()
	http.routes = {REPLACEMENTS: [{"status": 503, "text": "{}"}, {"text": opened}]}
	result = await t.await_request(held.find_replacement_players())
	t.check(result.ok, str(result.error_code()))
	t.equal(http.count(REPLACEMENTS), 2)
	http.calls.clear()
	http.routes = {REPLACEMENTS: [{"status": 503, "text": "{}"},
		PartySuite._refusal(404, "multiplayer.backfill_not_found", "No backfill request is open for this session")],
		BY_ID: [{"text": opened}]}
	result = await t.await_request(held.stop_finding_replacement_players())
	t.check(result.ok, str(result.error_code()))
	t.equal(http.count(REPLACEMENTS), 2)

	t.test("each other refusal keeps its own code and hint, naming the call, and the session")
	for case in [["find", 409, "multiplayer.session_closed", "Reopen the session to new players before asking for replacements"],
			["find", 409, "multiplayer.backfill_unavailable", "Only a session formed by a matchmaking queue can be backfilled"],
			["find", 409, "multiplayer.no_open_seats", "The session already holds 4 of the queue's 4 players"],
			["find", 403, "multiplayer.not_host", "Only the host can perform this action"],
			["stop", 403, "multiplayer.not_host", "Only the host can perform this action"]]:
		http.routes = {REPLACEMENTS: [PartySuite._refusal(case[1], case[2], case[3])]}
		var refused: FlockResult = await t.await_request(
			held.find_replacement_players() if case[0] == "find" else held.stop_finding_replacement_players())
		t.equal(refused.error_code(), case[2], "%s: %s" % [case[0], case[2]])
		t.check(FlockErrorHints.has_hint(case[2]) and refused.error.hint() == FlockErrorHints.for_code(case[2]), case[2])
		t.check(refused.error.hint().contains("replacement_players()"), "%s names the call: %s" % [case[2], refused.error.hint()])
	t.check(not held.has_ended())

	t.test("stopped, but the reading afterwards finds the seat gone: still stopped, and the session ends with the reason a reading gives")
	http.routes = {REPLACEMENTS: [PartySuite._refusal(404, "multiplayer.backfill_not_found", "No backfill request is open for this session")],
		BY_ID: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found"),
			{"text": _session([[HOST, "left"], [SEATED, "left"]], HOST, {"status": "ended", "ended_reason": "expired"})}]}
	var other_kit := await _holding(t, _session([HOST, SEATED]))
	var gone_meanwhile: FlockMultiplayerSession = other_kit["held"]
	(other_kit["http"] as AuthSuite.RouteFake).routes = http.routes
	result = await t.await_request(gone_meanwhile.stop_finding_replacement_players())
	t.check(result.ok, str(result.error_code()))
	await t.wait(0.1)
	t.equal(gone_meanwhile.end_reason(), FlockMultiplayerSession.END_EXPIRED)
	_sessions._free(other_kit)

	t.test("a refusal saying the session is gone ends it with the reason a reading gives")
	http.routes = {REPLACEMENTS: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")],
		BY_ID: [{"text": _session([[HOST, "left"], [SEATED, "left"]], HOST, {"status": "ended", "ended_reason": "expired"})}]}
	result = await t.await_request(held.find_replacement_players())
	t.equal(result.error_code(), FlockError.MULTIPLAYER_SESSION_NOT_FOUND)
	await t.wait(0.1)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_EXPIRED)

	t.test("both calls on a session that ended are refused before sending")
	http.calls.clear()
	for call in [func() -> FlockRequest: return held.find_replacement_players(),
			func() -> FlockRequest: return held.find_replacement_players(60),
			func() -> FlockRequest: return held.stop_finding_replacement_players()]:
		var refused: FlockResult = await t.await_request(call.call())
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(refused.error.fix.contains("get_my_session()"), refused.error.fix)
	t.equal(http.calls.size(), 0)
	_sessions._free(kit)


# ── Picked as a replacement ──────────────────────────────────────────────────

func _picked_as_a_replacement(t) -> void:
	t.section("Replacement players: a searching player picked as one")
	# The running session the engine seats the player in: hosted by another player,
	# already active, the player seated last.
	var running := _session([MatchSuite.FRIEND, THIRD, PLAYER], MatchSuite.FRIEND,
		{"status": "active", "join_code": null}, {}, _search("filled", 0, 1))
	var routes := {MatchSuite.BY_ID: [{"text": MatchSuite._one(TICKET, {"status": "matched"})}],
		MatchSuite.SESSION_BY_ID: [{"text": running}], HEARTBEAT: [{"text": running}]}

	t.test("the update saying the search was picked reads the ticket, then the running session")
	var kit: Dictionary = await _matching._searching_kit(t)
	var heard: MatchSuite.Heard = kit["heard"]
	kit["http"].routes = routes.duplicate(true)
	kit["loop"].answer(200, _picked())
	await t.wait(0.2)
	t.equal(kit["http"].calls.slice(0, 2), [MatchSuite.BY_ID, MatchSuite.SESSION_BY_ID] as Array[String])

	t.test("matched hands over the running session the SDK now keeps, then ended says matched")
	t.equal(heard.raised, ["matched", "ended:matched"] as Array[String])
	t.check(heard.session != null and heard.session == kit["provider"]._multiplayer_session, "the held session")
	# Read off what was held, so a search that never ended fails here rather than stopping the suite.
	var seated: FlockMultiplayerSession = heard.session if heard.session != null else FlockMultiplayerSession.new()
	t.equal(seated.id, SESSION)
	t.check(not seated.is_host(), "another player hosts it")
	t.equal(FlockMultiplayerSession._player_ids(seated.players), PackedStringArray([MatchSuite.FRIEND, THIRD, PLAYER]))
	t.equal((kit["search"] as FlockMatchSearch).end_reason(), FlockMatchSearch.END_MATCHED)
	_matching._free(kit)

	t.test("found by a reading rather than an update (a resync), the search ends matched the same way")
	kit = await _matching._searching_kit(t)
	kit["http"].routes = routes.duplicate(true)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.2)
	t.equal(kit["heard"].raised, ["matched", "ended:matched"] as Array[String])
	t.check((kit["heard"] as MatchSuite.Heard).session != null \
		and (kit["heard"] as MatchSuite.Heard).session.id == SESSION, "the running session is handed over")
	t.check(kit["provider"]._search == null, "the search is let go")
	_matching._free(kit)

	t.test("picked while seated in another session: that one ends as moved, the running one is held")
	kit = await _matching._searching_kit(t)
	var other := SessionSuite._session([PLAYER], PLAYER, {"id": SessionSuite.OTHER_SESSION})
	kit["http"].routes = {SessionSuite.CURRENT: [{"text": PartySuite._enveloped(other)}],
		HEARTBEAT: [{"text": PartySuite._enveloped(other)}]}
	var before: FlockMultiplayerSession = (await t.await_request(kit["provider"].get_my_session())).value
	kit["http"].routes = routes.duplicate(true)
	kit["loop"].answer(200, _picked())
	await t.wait(0.2)
	t.equal(before.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	t.check(kit["provider"]._multiplayer_session != null and kit["provider"]._multiplayer_session.id == SESSION,
		"the running session is held")
	t.equal(kit["heard"].raised, ["matched", "ended:matched"] as Array[String])
	_matching._free(kit)
