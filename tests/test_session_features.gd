extends RefCounted

## G45 — the session features the server added on 2026-10-19: settings when
## hosting ([FlockMultiplayerSessionSettings]), quick join, joining by id, the list of public
## sessions, a party's leader hosting for the party, and the host's update(),
## kick() and new_join_code().
##
## [b]The answers follow the server's own shapes[/b], read off its schemas
## (`Qwacks/Spikes/INTAKE-godot-G45-G46-2026-12-12.md`): every session route
## answers the whole session with its seats; the list answers a page at its root.
## The fakes and the session answer are the sessions suite's.

const AuthSuite := preload("res://tests/test_auth.gd")
const LiveSuite := preload("res://tests/test_live_updates.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")

const HOST := SessionSuite.HOST
const FRIEND := SessionSuite.FRIEND
const THIRD := SessionSuite.THIRD
const SESSION := SessionSuite.SESSION
const OTHER_SESSION := SessionSuite.OTHER_SESSION

const CURRENT := SessionSuite.CURRENT
const HEARTBEAT := SessionSuite.HEARTBEAT
const QUICK_JOIN := "/v1/multiplayer/sessions/quick-join"
const JOIN_BY_ID := "/v1/multiplayer/sessions/" + SESSION + "/join"
const KICK := "/kick"
const NEW_CODE := "/join-code"
## The list's address with its query; a GET, so it never matches the create's POST.
const BROWSE := "/v1/multiplayer/sessions?"
## Reading, updating (PATCH) and the other session's address; most specific keys go first.
const BY_ID := SessionSuite.BY_ID
const BY_OTHER := SessionSuite.BY_OTHER
const CREATE := SessionSuite.CREATE

## Kept for the whole run: its helpers await, and a suite made for one call would be freed mid-await.
var _sessions := SessionSuite.new()


func run(t) -> void:
	await _hosting_with_settings(t)
	await _refusing_settings(t)
	await _quick_join(t)
	await _joining_by_id(t)
	await _browsing(t)
	await _the_hosts_new_calls(t)
	await _changes_heard(t)
	await _a_party_hosting(t)


static func _answer(seats: Array, host: String = HOST, options: Dictionary = {}) -> String:
	return PartySuite._enveloped(SessionSuite._session(seats, host, options))


## The last request's HTTP method.
static func _last_method(http: AuthSuite.RouteFake) -> String:
	return http.methods[http.methods.size() - 1]


## A settings object with [param members] set.
static func _settings(members: Dictionary) -> FlockMultiplayerSessionSettings:
	var settings := FlockMultiplayerSessionSettings.new()
	for member in members:
		settings.set(member, members[member])
	return settings


# ── Hosting with settings ────────────────────────────────────────────────────

func _hosting_with_settings(t) -> void:
	t.section("Session features: hosting with settings")
	var kit: Dictionary = _sessions._kit(t)
	var http: AuthSuite.RouteFake = kit["http"]
	var hosted := _answer([HOST], HOST, {"visibility": "public", "joinable": false, "mode": "duel", "map": "dunes",
		"max_players": 6, "data": '{"a":1}'})
	http.routes = {HEARTBEAT: [{"text": hosted}], CREATE: [{"text": hosted}]}

	t.test("host_session sends each member the settings set, as the server names it")
	var settings := _settings({"public": true, "open_to_new_players": false, "mode": " duel ", "map": "dunes",
		"max_players": 6, "data": {"a": 1.0}, "same_version_only": true})
	var result: FlockResult = await t.await_request(kit["provider"].host_session(settings))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[CREATE], '{"data":{"a":1},"joinable":false,"map":"dunes","max_players":6,"mode":"duel","visibility":"public"}')
	t.equal(http.methods[0], "POST")

	t.test("the session reads its new members off the answer")
	var held: FlockMultiplayerSession = result.value
	t.check(held.public, "public")
	t.check(not held.open_to_new_players, "closed to new players")
	t.equal(held.mode, "duel")
	t.equal(held.map, "dunes")
	_sessions._free(kit)

	t.test("settings with nothing set, and no settings, send an empty body: the server's defaults")
	kit = _sessions._kit(t)
	hosted = _answer([HOST])
	kit["http"].routes = {HEARTBEAT: [{"text": hosted}], CREATE: [{"text": hosted}]}
	await t.await_request(kit["provider"].host_session(FlockMultiplayerSessionSettings.new()))
	t.equal(kit["http"].bodies[CREATE], '{}')
	await t.await_request(kit["provider"].host_session())
	t.equal(kit["http"].bodies[CREATE], '{}')

	t.test("same_version_only false lets every version join, and is sent only then")
	await t.await_request(kit["provider"].host_session(_settings({"same_version_only": false})))
	t.equal(kit["http"].bodies[CREATE], '{"same_version_only":false}')

	t.test("a private session's settings say so; an empty label and empty data are left out")
	await t.await_request(kit["provider"].host_session(
		_settings({"public": false, "open_to_new_players": true, "mode": "  ", "map": "", "data": {}})))
	t.equal(kit["http"].bodies[CREATE], '{"joinable":true,"visibility":"private"}')

	t.test("a private session read without labels reads not public, open, and empty labels")
	held = kit["provider"]._multiplayer_session
	t.check(not held.public and held.open_to_new_players, "the defaults")
	t.equal(held.mode, "")
	t.equal(held.map, "")
	_sessions._free(kit)


func _refusing_settings(t) -> void:
	t.section("Session features: settings refused before sending")
	var kit: Dictionary = _sessions._kit(t)
	var provider: FlockMultiplayerProvider = kit["provider"]
	var http: AuthSuite.RouteFake = kit["http"]
	var long_mode := "m".repeat(33)
	var long_map := "m".repeat(65)

	t.test("a member of the wrong type or out of range is refused with a fix, and nothing is sent")
	for members in [{"public": "yes"}, {"open_to_new_players": 1}, {"mode": 5}, {"map": ["dunes"]},
			{"mode": long_mode}, {"map": long_map}, {"max_players": 1}, {"max_players": 17}, {"max_players": 4.0},
			{"data": ["a"]}, {"data": {"at": Vector2(1, 2)}}, {"same_version_only": "no"}]:
		var refused: FlockResult = await t.await_request(provider.host_session(_settings(members)))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT, str(members))
		t.check(not refused.error.fix.is_empty(), "a fix for %s" % str(members))
	t.equal(http.calls.size(), 0)

	t.test("the longest labels the server takes are sent: a mode of 32 characters, a map of 64")
	var hosted := _answer([HOST])
	http.routes = {HEARTBEAT: [{"text": hosted}], CREATE: [{"text": hosted}]}
	var result: FlockResult = await t.await_request(provider.host_session(
		_settings({"mode": "m".repeat(32), "map": "m".repeat(64)})))
	t.check(result.ok, str(result.error_code()))
	t.check(http.bodies[CREATE].contains('"mode":"%s"' % "m".repeat(32)), http.bodies[CREATE])
	_sessions._free(kit)


# ── Quick join ───────────────────────────────────────────────────────────────

static func refused_same_version_only(result: FlockResult) -> bool:
	return result.error_code() == FlockError.INVALID_ARGUMENT and result.error.message.contains("same_version_only") \
		and result.error.fix.contains("host_session()")


func _quick_join(t) -> void:
	t.section("Session features: quick join")
	var kit: Dictionary = _sessions._kit(t, FRIEND)
	var http: AuthSuite.RouteFake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]
	var joined := _answer([HOST, FRIEND], HOST, {"visibility": "public", "join_code": "K7Q2XM", "mode": "duel"})
	http.routes = {HEARTBEAT: [{"text": joined}], QUICK_JOIN: [{"text": joined}], CURRENT: [{"text": joined}]}

	t.test("quick_join() with no settings sends an empty body to its own route")
	var result: FlockResult = await t.await_request(provider.quick_join())
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[QUICK_JOIN], "{}")
	t.equal(http.methods[0], "POST")

	t.test("it holds the session it was seated in, kept like a joined one: heartbeats, listening, the same object")
	var held: FlockMultiplayerSession = result.value
	t.check(not held.is_host(), "seated in another player's session")
	t.check(held.public, "a quick join's session is public")
	t.equal(held.join_code, "K7Q2XM", "a public session's code reaches every player")
	t.equal(http.count(HEARTBEAT), 1)
	t.equal(kit["loop"]._listener_count(), 1)
	var again: FlockResult = await t.await_request(provider.get_my_session())
	t.check(again.value == held, "get_my_session answers the same object")

	t.test("settings send the labels to match, the seats and data to host with, and never whether it is public or open")
	await t.await_request(provider.quick_join(_settings({"public": true, "open_to_new_players": true, "mode": "duel",
		"map": " dunes", "max_players": 4, "data": {"round": 1}})))
	t.equal(http.bodies[QUICK_JOIN], '{"data":{"round":1},"map":"dunes","max_players":4,"mode":"duel"}')

	t.test("quick_join() sends same_version_only false, so a session of any version may seat the player")
	await t.await_request(provider.quick_join(_settings({"same_version_only": false})))
	t.equal(http.bodies[QUICK_JOIN], '{"same_version_only":false}')
	_sessions._free(kit)

	t.test("hosting when nothing fits: is_host() says so")
	kit = _sessions._kit(t)
	var hosted := _answer([HOST], HOST, {"visibility": "public"})
	kit["http"].routes = {HEARTBEAT: [{"text": hosted}], QUICK_JOIN: [{"text": hosted}]}
	result = await t.await_request(kit["provider"].quick_join())
	t.check((result.value as FlockMultiplayerSession).is_host())
	_sessions._free(kit)

	t.test("settings that would make it private or closed are refused before sending")
	kit = _sessions._kit(t)
	for members in [{"public": false}, {"open_to_new_players": false}, {"max_players": 30}]:
		var refused: FlockResult = await t.await_request(kit["provider"].quick_join(_settings(members)))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT, str(members))
		t.check(refused.error.fix.contains("null") or refused.error.fix.contains("2 to 16"), refused.error.fix)
	t.equal(kit["http"].calls.size(), 0)

	t.test("a refusal keeps its own code and hint, and holds nothing")
	kit["http"].routes = {QUICK_JOIN: [PartySuite._refusal(409, "multiplayer.already_in_session", "Already in a session")]}
	result = await t.await_request(kit["provider"].quick_join())
	t.equal(result.error_code(), FlockError.MULTIPLAYER_ALREADY_IN_SESSION)
	t.check(result.error.hint().contains("quick_join()"), result.error.hint())
	t.check(kit["provider"]._multiplayer_session == null)

	t.test("a quick join is not resent after a failure with no answer: the first may have seated the player")
	t.equal(FlockEndpoints.get_endpoint("quick_join_multiplayer_session")["retryable"], false)
	kit["http"].calls.clear()
	kit["http"].retry_base_delay_seconds = 0.01
	kit["http"].routes = {QUICK_JOIN: [{"status": 500, "text": "{}"}]}
	await t.await_request(kit["provider"].quick_join())
	t.equal(kit["http"].count(QUICK_JOIN), 1)

	t.test("quick join needs a signed-in player")
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["http"].calls.clear()
	result = await t.await_request(kit["provider"].quick_join())
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0)
	_sessions._free(kit)


# ── Joining by id ────────────────────────────────────────────────────────────

func _joining_by_id(t) -> void:
	t.section("Session features: joining by id")
	var kit: Dictionary = _sessions._kit(t, FRIEND)
	var http: AuthSuite.RouteFake = kit["http"]
	var joined := _answer([HOST, FRIEND], HOST, {"visibility": "public"})
	http.routes = {HEARTBEAT: [{"text": joined}], JOIN_BY_ID: [{"text": joined}], CURRENT: [{"text": joined}]}

	t.test("join_session_by_id posts to the session's own join, with no body and the spaces around the id dropped")
	var result: FlockResult = await t.await_request(kit["provider"].join_session_by_id(" %s\n" % SESSION))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.calls[0], JOIN_BY_ID)
	t.equal(http.methods[0], "POST")
	t.equal(http.bodies[JOIN_BY_ID], "")

	t.test("it holds the session with every seat, the same object get_my_session answers")
	var held: FlockMultiplayerSession = result.value
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST, FRIEND]))
	t.equal(kit["loop"]._listener_count(), 1)
	var again: FlockResult = await t.await_request(kit["provider"].get_my_session())
	t.check(again.value == held)

	t.test("joining another session by id ends the held one as moved")
	var other_join := "/v1/multiplayer/sessions/" + OTHER_SESSION + "/join"
	var other := _answer([THIRD, FRIEND], THIRD, {"id": OTHER_SESSION, "visibility": "public"})
	http.routes = {HEARTBEAT: [{"text": other}], other_join: [{"text": other}]}
	result = await t.await_request(kit["provider"].join_session_by_id(OTHER_SESSION))
	t.equal((result.value as FlockMultiplayerSession).id, OTHER_SESSION)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	_sessions._free(kit)

	t.test("an empty id is refused before sending, with a fix")
	kit = _sessions._kit(t, FRIEND)
	for id in ["", "  "]:
		var refused: FlockResult = await t.await_request(kit["provider"].join_session_by_id(id))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(refused.error.fix.contains("browse_sessions()"), refused.error.fix)
	t.equal(kit["http"].calls.size(), 0)

	t.test("each refusal keeps its own code and hint, and holds nothing")
	for refusal in [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found"),
			PartySuite._refusal(403, "multiplayer.kicked", "You were removed from this session and cannot rejoin it"),
			PartySuite._refusal(409, "multiplayer.session_closed", "This session is not accepting new players"),
			PartySuite._refusal(409, "multiplayer.session_full", "This session is full"),
			PartySuite._refusal(409, "multiplayer.version_mismatch", "This session is on a different game version")]:
		kit["http"].routes = {JOIN_BY_ID: [refusal]}
		var refused: FlockResult = await t.await_request(kit["provider"].join_session_by_id(SESSION))
		var code := str(JSON.parse_string(refusal["text"])["detail"]["code"])
		t.equal(refused.error_code(), code)
		t.check(FlockErrorHints.has_hint(code) and refused.error.hint() == FlockErrorHints.for_code(code), "%s has its own hint" % code)
	t.check(kit["provider"]._multiplayer_session == null)
	t.check(FlockErrorHints.for_code("multiplayer.session_not_found").contains("join_session_by_id()"),
		"the not-found hint says when a session is found by id")
	t.check(FlockErrorHints.for_code("multiplayer.session_closed").contains("open_to_new_players"),
		"the closed hint says how the host opens it again")
	_sessions._free(kit)


# ── The list of public sessions ──────────────────────────────────────────────

# A variable, not a constant: Godot 4.4 cannot fold a % format into a constant.
var _listed := ('{"items":[{"id":"%s","status":"open","host_player_id":"%s","max_players":4,"seated_count":3,'
	+ '"free_seats":1,"mode":"duel","map":null,"data":{"round":2},"game_version_id":null,"same_version_only":false,'
	+ '"visibility":"public","joinable":true,"created_at":"2026-12-12T10:00:00Z","expires_at":null}],'
	+ '"total":3,"page":1,"limit":1}') % [SESSION, HOST]


func _browsing(t) -> void:
	t.section("Session features: the list of public sessions")
	var kit: Dictionary = _sessions._kit(t)
	var http: AuthSuite.RouteFake = kit["http"]
	http.routes = {BROWSE: [{"text": _listed}]}

	t.test("browse_sessions() with its defaults reads the first page of 20, with no label")
	var result: FlockResult = await t.await_request(kit["provider"].browse_sessions())
	t.check(result.ok, str(result.error_code()))
	t.check(http.last_url.ends_with("/v1/multiplayer/sessions?page=1&limit=20"), http.last_url)
	t.equal(http.methods[0], "GET")

	t.test("the page reads each listing off the answer at its root")
	var page: FlockMultiplayerSessionListPage = result.value
	t.equal(page.items.size(), 1)
	var listing: FlockMultiplayerSessionListing = page.items[0]
	t.equal(listing.id, SESSION)
	t.equal(listing.host_player_id, HOST)
	t.equal(listing.max_players, 4)
	t.equal(listing.players_seated, 3)
	t.equal(listing.free_seats, 1)
	t.equal(listing.mode, "duel")
	t.equal(listing.map, "", "a null label reads empty")
	t.equal(listing.data, {"round": 2.0})
	t.equal(listing.game_version_id, "")
	t.check(not listing.same_version_only)
	t.check(page.has_more(), "1 of 3 seen")
	page.page = 3
	t.check(not page.has_more(), "the last page")

	t.test("the labels are sent without the spaces around them, with the page and the limit asked for")
	await t.await_request(kit["provider"].browse_sessions(" duel ", "dunes", 2, 50))
	t.check(http.last_url.ends_with("/v1/multiplayer/sessions?page=2&limit=50&mode=duel&map=dunes"), http.last_url)

	t.test("a page below 1, a limit outside 1 to 50 and a label too long are refused before sending")
	http.calls.clear()
	for call in [func() -> FlockRequest: return kit["provider"].browse_sessions("", "", 0),
			func() -> FlockRequest: return kit["provider"].browse_sessions("", "", 1, 0),
			func() -> FlockRequest: return kit["provider"].browse_sessions("", "", 1, 51),
			func() -> FlockRequest: return kit["provider"].browse_sessions("m".repeat(33)),
			func() -> FlockRequest: return kit["provider"].browse_sessions("", "m".repeat(65))]:
		var refused: FlockResult = await t.await_request(call.call())
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not refused.error.fix.is_empty())
	t.equal(http.calls.size(), 0)

	t.test("listing too often is refused with request.rate_limited, whose hint names the list")
	http.retry_base_delay_seconds = 0.01
	http.routes = {BROWSE: [PartySuite._refusal(429, "request.rate_limited", "Too many requests")]}
	result = await t.await_request(kit["provider"].browse_sessions())
	t.equal(result.error_code(), FlockError.REQUEST_RATE_LIMITED)
	t.check(result.error.hint().contains("browse_sessions()"), result.error.hint())

	t.test("an answer that is not a page fails the call")
	http.routes = {BROWSE: [{"text": "[1]"}]}
	result = await t.await_request(kit["provider"].browse_sessions())
	t.equal(result.error_code(), FlockError.INVALID_RESPONSE)

	t.test("listing needs a signed-in player")
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	http.calls.clear()
	result = await t.await_request(kit["provider"].browse_sessions())
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(http.calls.size(), 0)
	_sessions._free(kit)


# ── The host's new calls ─────────────────────────────────────────────────────

func _the_hosts_new_calls(t) -> void:
	t.section("Session features: update, kick and a new join code")
	var kit: Dictionary = await _sessions._holding(t, [HOST, FRIEND, THIRD])
	var http: AuthSuite.RouteFake = kit["http"]
	var held: FlockMultiplayerSession = kit["held"]

	t.test("update() sends a PATCH with only the members set: one member is a body of one")
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND, THIRD], HOST, {"joinable": false})}]}
	var result: FlockResult = await t.await_request(held.update(_settings({"open_to_new_players": false})))
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.bodies[BY_ID], '{"joinable":false}')
	t.equal(_last_method(http), "PATCH")
	t.equal(http.calls, [BY_ID] as Array[String], "the answer is the reading: nothing else is sent")
	t.check(not held.open_to_new_players, "up to date when it completes")

	t.test("an empty label clears it, empty data clears the data, and every member goes out as the server names it")
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND, THIRD], HOST, {"visibility": "public", "mode": "duel",
		"max_players": 5, "data": "{}"})}]}
	result = await t.await_request(held.update(_settings({"public": true, "open_to_new_players": true, "mode": "duel",
		"map": "", "max_players": 5, "data": {}})))
	t.equal(http.bodies[BY_ID], '{"data":{},"joinable":true,"map":"","max_players":5,"mode":"duel","visibility":"public"}')
	t.check(held.public and held.open_to_new_players, "read off the answer")
	t.equal(held.mode, "duel")
	t.equal(held.map, "")
	t.equal(held.max_players, 5)
	t.equal(held.data, {})

	t.test("a null inside the game's data is the game's own value, and is sent")
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND, THIRD], HOST, {"data": '{"flag":null}'})}]}
	result = await t.await_request(held.update(_settings({"data": {"flag": null}})))
	t.equal(http.bodies[BY_ID], '{"data":{"flag":null}}')

	t.test("settings_changed is raised once when an answer changes a setting, and not for the same answer again")
	var settings_raised := [0]
	held.settings_changed.connect(func() -> void: settings_raised[0] += 1)
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND, THIRD], HOST, {"data": '{"flag":null}', "map": "dunes"})}]}
	await t.await_request(held.update(_settings({"map": "dunes"})))
	await t.wait(0.1)
	t.equal(settings_raised[0], 1)
	await t.await_request(held.update(_settings({"map": "dunes"})))
	await t.wait(0.1)
	t.equal(settings_raised[0], 1, "nothing changed: nothing raised")

	t.test("update() with no settings, nothing set, or a wrong value is refused before sending")
	http.calls.clear()
	for settings in [null, FlockMultiplayerSessionSettings.new(), _settings({"max_players": 20}), _settings({"public": "no"}),
			_settings({"same_version_only": false, "map": "dunes"})]:
		var refused: FlockResult = await t.await_request(held.update(settings))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not refused.error.fix.is_empty())
	t.check(refused_same_version_only(await t.await_request(held.update(_settings({"same_version_only": true})))),
		"same_version_only is refused in update(), whichever way it is set")
	t.equal(http.calls.size(), 0)

	t.test("a seat count below the players seated keeps its own code and hint, and the session")
	http.routes = {BY_ID: [PartySuite._refusal(409, "multiplayer.max_players_below_seated",
		"3 players are seated; max_players cannot go below that")]}
	result = await t.await_request(held.update(_settings({"max_players": 2})))
	t.equal(result.error_code(), FlockError.MULTIPLAYER_MAX_PLAYERS_BELOW_SEATED)
	t.check(result.error.hint().contains("kick()"), result.error.hint())
	t.check(not held.has_ended())

	t.test("kick() posts the player to remove; the answer seats the others, and players_changed is raised")
	http.calls.clear()
	kit["heard"].raised.clear()
	http.routes = {KICK: [{"text": _answer([HOST, [FRIEND, "kicked"], THIRD])}]}
	result = await t.await_request(held.kick(FRIEND))
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.bodies[KICK], '{"player_id":"%s"}' % FRIEND)
	t.equal(_last_method(http), "POST")
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST, THIRD]))
	await t.process_frame
	t.equal(kit["heard"].raised, ["players"] as Array[String])

	t.test("kick() with no player id is refused before sending; a kick is not resent")
	http.calls.clear()
	result = await t.await_request(held.kick(""))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0)
	t.equal(FlockEndpoints.get_endpoint("kick_multiplayer_session_player")["retryable"], false)

	t.test("each kick refusal keeps its own code and hint, and the session")
	for refusal in [PartySuite._refusal(404, "multiplayer.target_not_a_participant", "That player is not in this session"),
			PartySuite._refusal(400, "multiplayer.cannot_kick_host", "The host cannot kick themselves")]:
		http.routes = {KICK: [refusal]}
		var refused: FlockResult = await t.await_request(held.kick(FRIEND))
		var code := str(JSON.parse_string(refusal["text"])["detail"]["code"])
		t.equal(refused.error_code(), code)
		t.check(refused.error.hint() == FlockErrorHints.for_code(code) and FlockErrorHints.has_hint(code), code)
	t.check(not held.has_ended())

	t.test("new_join_code() posts with no body and reads the new code off the answer")
	http.calls.clear()
	http.routes = {NEW_CODE: [{"text": _answer([HOST, THIRD], HOST, {"join_code": "N3WC0D"})}]}
	result = await t.await_request(held.new_join_code())
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.calls, [NEW_CODE] as Array[String])
	t.equal(http.bodies[NEW_CODE], "")
	t.equal(_last_method(http), "POST")
	t.equal(held.join_code, "N3WC0D")

	t.test("a player who does not host is refused by the server on each, and keeps the session")
	for call in [func() -> FlockRequest: return held.update(_settings({"mode": "duel"})),
			func() -> FlockRequest: return held.kick(THIRD), func() -> FlockRequest: return held.new_join_code()]:
		# The kick's and the new code's addresses hold the session's: their keys go first.
		http.routes = {KICK: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")],
			NEW_CODE: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")],
			BY_ID: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")]}
		var refused: FlockResult = await t.await_request(call.call())
		t.equal(refused.error_code(), FlockError.MULTIPLAYER_NOT_HOST)
	t.check(FlockErrorHints.for_code("multiplayer.not_host").contains("new_join_code()"))
	t.check(not held.has_ended())

	t.test("a change refused as 'session not found' ends the session with the reason a reading gives")
	http.routes = {NEW_CODE: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")],
		BY_ID: [{"text": _answer([[HOST, "left"], [THIRD, "left"]], HOST, {"status": "ended", "ended_reason": "expired"})}]}
	result = await t.await_request(held.new_join_code())
	t.equal(result.error_code(), FlockError.MULTIPLAYER_SESSION_NOT_FOUND)
	await t.wait(0.1)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_EXPIRED)

	t.test("the new calls on a session that ended are refused before sending")
	http.calls.clear()
	for call in [func() -> FlockRequest: return held.update(_settings({"mode": "duel"})),
			func() -> FlockRequest: return held.kick(THIRD), func() -> FlockRequest: return held.new_join_code()]:
		var refused: FlockResult = await t.await_request(call.call())
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(refused.error.fix.contains("get_my_session()"))
	t.equal(http.calls.size(), 0)
	_sessions._free(kit)


# ── Changes heard in the background ──────────────────────────────────────────

func _changes_heard(t) -> void:
	t.section("Session features: the host's changes reach the other players")
	var kit: Dictionary = await _sessions._holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	var http: AuthSuite.RouteFake = kit["http"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]
	var held: FlockMultiplayerSession = kit["held"]
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)

	t.test("before any change the session reads private, open and with no labels")
	t.check(not held.public and held.open_to_new_players)
	t.equal(held.mode, "")

	t.test("the host's settings change reads the session again and brings each new member")
	http.calls.clear()
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND], HOST, {"visibility": "public", "joinable": false,
		"mode": "duel", "map": "dunes", "join_code": "K7Q2XM"})}]}
	loop.answer(200, SessionSuite._update("session.changed", "settings_changed"))
	await t.wait(0.1)
	t.equal(http.calls, [BY_ID] as Array[String])
	t.check(held.public, "public")
	t.check(not held.open_to_new_players, "closed")
	t.equal(held.mode, "duel")
	t.equal(held.map, "dunes")
	t.equal(held.join_code, "K7Q2XM", "a public session's code reaches the other players")

	t.test("labels the host cleared read empty again, and a private session hides the code again")
	http.routes = {BY_ID: [{"text": _answer([HOST, FRIEND], HOST, {"join_code": null})}]}
	loop.answer(200, SessionSuite._update("session.changed", "settings_changed"))
	await t.wait(0.1)
	t.check(not held.public and held.open_to_new_players)
	t.equal(held.mode, "")
	t.equal(held.map, "")
	t.equal(held.join_code, "")

	t.test("a player the host removed hears it as ended, kicked")
	http.routes = {BY_ID: [{"text": _answer([HOST, [FRIEND, "kicked"]], HOST, {"join_code": null})}]}
	loop.answer(200, SessionSuite._update("session.ended", "kicked"))
	await t.wait(0.1)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_KICKED)
	_sessions._free(kit)


# ── A party's leader hosting for the party ───────────────────────────────────

func _a_party_hosting(t) -> void:
	t.section("Session features: a party's leader hosts for the party")
	var kit: Dictionary = await PartySuite.new()._holding(t, [PartySuite.LEADER, PartySuite.FRIEND])
	var http: AuthSuite.RouteFake = kit["http"]
	var party: FlockParty = kit["party"]
	var seated := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"visibility": "public"})
	http.routes = {HEARTBEAT: [{"text": seated}], CURRENT: [{"text": seated}], CREATE: [{"text": seated}]}
	http.calls.clear()

	t.test("a party's members the server sets are read-only: assigning one changes nothing, and an error says how to change it")
	var size_before := party.max_players
	var refusals: Array = await _sessions._warnings_during(func() -> void:
		party.max_players = 64
		party.data = {"forged": true}, true)
	t.check(party.max_players == size_before and not party.data.has("forged"), "unchanged")
	t.check(party.data.is_read_only() and party.members.is_read_only(), "its data and members cannot be changed in place either")
	if refusals != ["no logger"]:
		t.equal(refusals.size(), 2, str(refusals))
		t.check(str(refusals[0]).contains("FlockParty.max_players is read-only") and str(refusals[0]).contains("update()"), str(refusals))

	t.test("host_session on the party sends the party's id with the settings")
	var result: FlockResult = await t.await_request(party.host_session(_settings({"max_players": 4, "public": true})))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[CREATE], '{"max_players":4,"party_id":"%s","visibility":"public"}' % PartySuite.PARTY)

	t.test("the leader holds the session, with every member seated: the same object get_my_session answers")
	var held: FlockMultiplayerSession = result.value
	await t.wait(0.1)
	t.equal((kit["heard"] as PartySuite.Heard).raised.count("session_hosted:" + held.id), 1, "session_hosted in the leader's game too")
	t.check(held.is_host())
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([PartySuite.LEADER, PartySuite.FRIEND]))
	var again: FlockResult = await t.await_request(kit["provider"].get_my_session())
	t.check(again.value == held)

	t.test("a member's refusal and a party too large keep their own codes, with hints that name the call")
	for refusal in [PartySuite._refusal(403, "party.not_party_leader", "Only the party leader can perform this action"),
			PartySuite._refusal(409, "multiplayer.session_full", "This session allows 2 players; 3 would be seated")]:
		http.routes = {CREATE: [refusal]}
		var refused: FlockResult = await t.await_request(party.host_session(_settings({"max_players": 2})))
		var code := str(JSON.parse_string(refusal["text"])["detail"]["code"])
		t.equal(refused.error_code(), code)
		t.check(FlockErrorHints.has_hint(code), code)
	t.check(FlockErrorHints.for_code("multiplayer.session_full").contains("FlockParty.host_session()"))

	t.test("bad arguments are refused before sending, naming the party's call")
	http.calls.clear()
	result = await t.await_request(party.host_session(_settings({"max_players": 20})))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.message.contains("FlockParty.host_session()"), result.error.message)
	result = await t.await_request(party.host_session(_settings({"mode": 3})))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0)
	t.check(not party.has_ended(), "the party's own refusals keep it")

	t.test("a party the server no longer has for the player ends here, as for any change to it")
	http.routes = {CREATE: [PartySuite._refusal(404, "party.not_found", "Party not found")]}
	result = await t.await_request(party.host_session(_settings({"max_players": 2})))
	t.equal(result.error_code(), "party.not_found")
	t.check(FlockErrorHints.has_hint("party.not_found"))
	await t.wait(0.1)
	t.check(party.has_ended(), "ended")
	t.check(kit["provider"]._party == null, "and let go of")
	_sessions._free(kit)

	t.test("a party that ended refuses before sending")
	kit = await PartySuite.new()._holding(t, [PartySuite.LEADER, PartySuite.FRIEND])
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	kit["http"].calls.clear()
	result = await t.await_request((kit["party"] as FlockParty).host_session())
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0)
	_sessions._free(kit)

	t.test("a member's game holding the party holds the session the leader hosted, when the server says it seated them")
	kit = await PartySuite.new()._holding(t, [PartySuite.LEADER, PartySuite.FRIEND], PartySuite.FRIEND)
	http = kit["http"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]
	var for_member := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"join_code": null})
	http.routes = {HEARTBEAT: [{"text": for_member}], BY_ID: [{"text": for_member}],
		CURRENT: [PartySuite._refusal(404, "multiplayer.session_not_found", "You are not seated in a live session"), {"text": for_member}],
		PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PartySuite.LEADER, PartySuite.FRIEND]))}],
		PartySuite.SEARCH: [{"status": 404, "text": PartySuite.NO_SEARCH}]}
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	t.equal(http.count(CURRENT), 1, "a resync with no session held looks for a seat the leader gave")
	t.equal(kit["provider"]._multiplayer_session, null, "seated nowhere yet: nothing held")
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.seated", "party_session"))
	await t.wait(0.1)
	t.equal(http.count(CURRENT), 1, "the player's session is read once")
	var member_held: FlockMultiplayerSession = kit["provider"]._multiplayer_session
	t.check(member_held != null and member_held.id == SESSION, "and held")
	t.equal((kit["heard"] as PartySuite.Heard).raised.count("session_hosted:" + SESSION), 1, "the member's game is told, with the session")
	t.equal(loop._listener_count(), 2, "the party's listener and the session's")

	t.test("the same update while that session is held is read by the session's listener alone, once")
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.seated", "party_session"))
	await t.wait(0.1)
	t.equal(http.calls, [BY_ID] as Array[String], "its own session's update: read by its id")

	t.test("seated by the party in another session: the held one ends as moved, the new one is held")
	var moved := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"id": OTHER_SESSION, "join_code": null})
	http.routes = {HEARTBEAT: [{"text": moved}], CURRENT: [{"text": moved}]}
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.seated", "party_session", OTHER_SESSION))
	await t.wait(0.1)
	t.equal(http.count(CURRENT), 1, "read once, not once per listener")
	t.equal(member_held.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	t.equal((kit["provider"]._multiplayer_session as FlockMultiplayerSession).id, OTHER_SESSION)

	t.test("the old session's own ending heard with the seat, as the server sends them together: still moved")
	var moved_from: FlockMultiplayerSession = kit["provider"]._multiplayer_session
	var old_one_ended := _answer([PartySuite.LEADER], PartySuite.LEADER,
		{"id": OTHER_SESSION, "join_code": null, "status": "ended", "ended_reason": "empty"})
	var back := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"join_code": null})
	# The player's session is answered last: the old session's own reading lands first and must not end it as empty.
	http.routes = {"/v1/multiplayer/sessions/" + OTHER_SESSION: [{"text": old_one_ended}], CURRENT: [{"text": back, "held": true}],
		HEARTBEAT: [{"text": back}]}
	loop.answer(200, PartySuite._enveloped(('{"events":['
		+ '{"id":"1796295905363-0","at":"2026-12-07T13:05:02.000000Z","type":"session.ended","reason":"empty",'
		+ '"party_id":null,"ticket_id":null,"status":null,"match_id":null,"session_id":"%s","host_epoch":1,"connection_epoch":0},'
		+ '{"id":"1796295905363-1","at":"2026-12-07T13:05:02.000000Z","type":"session.seated","reason":"party_session",'
		+ '"party_id":null,"ticket_id":null,"status":null,"match_id":null,"session_id":"%s","host_epoch":1,"connection_epoch":0}],'
		+ '"cursor":"1796295905363-1","resync":false}') % [OTHER_SESSION, SESSION]))
	await t.wait(0.2)
	t.equal(http.held.size(), 1, "the player's session is still on its way")
	t.equal(moved_from.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION, "not the ending its own reading gives")
	http.release()
	await t.wait(0.1)
	t.equal((kit["provider"]._multiplayer_session as FlockMultiplayerSession).id, SESSION)

	t.test("another session's change is not a seat: nothing is read")
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.changed", "player_joined", OTHER_SESSION))
	await t.wait(0.1)
	t.equal(http.calls.size(), 0)

	t.test("a seat heard of that is older than the player's own join: the session the reading answers is kept")
	var kept: FlockMultiplayerSession = kit["provider"]._multiplayer_session
	var hosted_before := (kit["heard"] as PartySuite.Heard).raised.count("session_hosted:" + SESSION)
	var still_here := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"join_code": null})
	http.routes = {CURRENT: [{"text": still_here}], HEARTBEAT: [{"text": still_here}], BY_ID: [{"text": still_here}]}
	loop.answer(200, SessionSuite._update("session.seated", "party_session", OTHER_SESSION))
	await t.wait(0.2)
	t.check(not kept.has_ended(), "not ended: %s" % kept.end_reason())
	t.check(kit["provider"]._multiplayer_session == kept, "the same object, still held")
	t.equal((kit["heard"] as PartySuite.Heard).raised.count("session_hosted:" + SESSION), hosted_before, "and session_hosted is not raised for it again")

	t.test("the seat found given up without a leave while the party is held, the update missed: where to is read, and it ends as moved")
	var given_up := _answer([[PartySuite.LEADER, "joined"], [PartySuite.FRIEND, "left"]], PartySuite.LEADER, {"join_code": null})
	var elsewhere := _answer([PartySuite.LEADER, PartySuite.FRIEND], PartySuite.LEADER, {"id": OTHER_SESSION, "join_code": null})
	http.routes = {BY_ID: [{"text": given_up}], CURRENT: [{"text": elsewhere}], HEARTBEAT: [{"text": elsewhere}]}
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.changed", "player_left", SESSION))
	await t.wait(0.2)
	t.equal(kept.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	t.equal((kit["provider"]._multiplayer_session as FlockMultiplayerSession).id, OTHER_SESSION)

	t.test("counter-case: seated nowhere, the same reading ends it as left, after one look")
	var moved_to: FlockMultiplayerSession = kit["provider"]._multiplayer_session
	var left_this := _answer([[PartySuite.LEADER, "joined"], [PartySuite.FRIEND, "left"]], PartySuite.LEADER,
		{"id": OTHER_SESSION, "join_code": null})
	http.routes = {"/v1/multiplayer/sessions/" + OTHER_SESSION: [{"text": left_this}], HEARTBEAT: [{"text": left_this}],
		CURRENT: [PartySuite._refusal(404, "multiplayer.session_not_found", "You are not seated in a live session")]}
	http.calls.clear()
	loop.answer(200, SessionSuite._update("session.changed", "player_left", OTHER_SESSION))
	await t.wait(0.2)
	t.equal(moved_to.end_reason(), FlockMultiplayerSession.END_LEFT)
	t.equal(http.count(CURRENT), 1, "looked once, not again for the same session")
	t.equal(kit["provider"]._multiplayer_session, null)
	_sessions._free(kit)
