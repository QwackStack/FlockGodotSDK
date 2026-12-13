extends RefCounted

## G33 — matchmaking: `find_match` alone and `FlockParty.find_match` for a
## party, the one [FlockMatchSearch] a player holds, followed in the background
## until the server matches it (and the session it seats the player in is held)
## or it ends another way; `cancel()`, including a cancel that loses the race to a
## match; and the search ending on a sign-out, a party ending and the game closing.
##
## [b]The answers are the server's own[/b], copied off the running backend on
## 2026-12-08 (`Qwacks/Libraries/Godot/matchmaking/wire/`): a search answers a
## list with every member's ticket; a ticket reads `queued`, `matched` (with the
## `session_id` the match seated the player in and the match embedded),
## `cancelled` (with `cancel_reason` `player` or `party_changed`) or `expired`.

const AuthSuite := preload("res://tests/test_auth.gd")
const LiveSuite := preload("res://tests/test_live_updates.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")

const PLAYER := "01M9A7GCN7CDM5YQ3QW8419F5P"
const FRIEND := "01M9A7GD01Q56MX0QB3TFGTYT8"
const QUEUE := "01M8XPKP61R3WTPJMXFZ4RDA0Z"
const TICKET := "01M9A7H6PPTK1JFRRKBH9E0PDZ"
const FRIEND_TICKET := "01M9A7H6PPFRIENDTICKET0000"
const OLD_TICKET := "01M9A7H6PPOLDTICKET0000000"
const PARTY := PartySuite.PARTY
const SESSION := SessionSuite.SESSION

const BY_NAME := "/v1/matchmaking/queues/by-name/"
const CREATE := "/v1/matchmaking/ticket"
const CURRENT := "/v1/matchmaking/ticket/current"
const BY_ID := "/v1/matchmaking/ticket/" + TICKET
const CANCEL := "DELETE /v1/matchmaking/ticket/" + TICKET
const CANCEL_OLD := "DELETE /v1/matchmaking/ticket/" + OLD_TICKET
const SESSION_BY_ID := "/v1/multiplayer/sessions/" + SESSION
const SESSION_LEAVE := "/v1/multiplayer/sessions/" + SESSION + "/leave"
const HEARTBEAT := "/heartbeat"


## The route fake, telling a cancel (DELETE) from a reading of the same ticket:
## a key starting "DELETE " matches only a DELETE.
class Fake extends AuthSuite.RouteFake:
	var _verb: String = ""

	func _dispatch(state: Dictionary) -> void:
		_verb = str(state["endpoint"]["method"])
		super(state)

	## The longest key the URL contains, so a ticket's own route wins over the route that makes one.
	func _match(url: String) -> String:
		var best := ""
		for key in routes:
			if (str(key).begins_with("DELETE ")) == (_verb == "DELETE") \
					and url.contains(str(key).trim_prefix("DELETE ")) and str(key).length() > best.length():
				best = key
		return best if not best.is_empty() else "UNMATCHED " + _verb + " " + url


static func _queue(name: String = "duel") -> String:
	return PartySuite._enveloped(('{"id":"%s","name":"%s","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","min_players":2,'
		+ '"max_players":2,"allowed_segments":[],"criteria":{},"data":{},"match_same_version":true,'
		+ '"search_timeout_seconds":300,"team_count":null,"team_size":null,"created_at":"2026-12-03T10:00:00Z",'
		+ '"updated_at":"2026-12-03T10:00:00Z"}') % [QUEUE, name])


## One ticket as the server writes it. [param options]: player, status,
## cancel_reason, party, session.
static func _ticket(id: String = TICKET, options: Dictionary = {}) -> String:
	var status: String = options.get("status", "queued")
	var seat: Variant = options.get("session", SESSION if status == "matched" else null)
	var reason: Variant = options.get("cancel_reason", "player" if status == "cancelled" else null)
	var match_text := "null"
	if status == "matched":
		match_text = ('{"id":"01M9A7HFXVDVZZF3EBNH3GFEF3","queue_id":"%s","game_id":"01KVCSANMD9V0CRW85ADE1WJA1",'
			+ '"status":"ready","player_ids":["%s","%s"],"connection_info":{"mode":"p2p","session_id":%s},"teams":[],'
			+ '"created_at":"2026-12-08T07:05:29.275753Z"}') % [QUEUE, PLAYER, FRIEND, JSON.stringify(seat)]
	return ('{"id":"%s","queue_id":"%s","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","player_id":"%s","status":"%s",'
		+ '"attributes":{},"party_id":%s,"party_size":%d,"match_id":%s,"matched_at":null,'
		+ '"expires_at":"2026-12-08T07:10:19.830065Z","cancel_reason":%s,"game_version_id":"01KVCSB5ND68QBATA4468M0APS",'
		+ '"region":null,"skill":null,"pings":null,"team":null,"session_id":%s,"created_at":"2026-12-08T07:05:19.830065Z",'
		+ '"match":%s}') % [id, QUEUE, options.get("player", PLAYER), status,
			JSON.stringify(options["party"]) if options.has("party") else "null", 2 if options.has("party") else 1,
			'"01M9A7HFXVDVZZF3EBNH3GFEF3"' if status == "matched" else "null",
			JSON.stringify(reason), JSON.stringify(seat), match_text]


static func _one(id: String = TICKET, options: Dictionary = {}) -> String:
	return PartySuite._enveloped(_ticket(id, options))


static func _made(tickets: Array) -> String:
	return PartySuite._enveloped("[" + ",".join(tickets) + "]")


static func _refused(status: int, code: String) -> Dictionary:
	return {"status": status, "text": '{"detail":{"code":"%s","message":"refused"}}' % code}


static func _update(ticket_id: String = TICKET, status: String = "matched") -> String:
	return PartySuite._enveloped(('{"events":[{"id":"1796295905362-0","at":"2026-12-08T07:05:30.000000Z",'
		+ '"type":"ticket.changed","reason":"%s","party_id":null,"ticket_id":"%s","status":"%s","match_id":null,'
		+ '"session_id":null,"host_epoch":null,"connection_epoch":null}],"cursor":"1796295905362-0","resync":false}')
		% [status, ticket_id, status])


## The session the match seated the player in, as reading it by id answers.
static func _seated() -> String:
	return PartySuite._enveloped(SessionSuite._session([FRIEND, PLAYER], FRIEND, {"join_code": null}))


## What a search raised.
class Heard extends RefCounted:
	var raised: Array[String] = []
	var session: FlockMultiplayerSession

	func watch(search: FlockMatchSearch) -> void:
		search.matched.connect(func(seated: FlockMultiplayerSession) -> void:
			raised.append("matched")
			session = seated)
		search.ended.connect(func(reason: String) -> void: raised.append("ended:" + reason))


func run(t) -> void:
	await _searching(t)
	await _matched(t)
	await _other_endings(t)
	await _cancelling(t)
	await _a_search_left_from_before(t)
	await _late_answers(t)
	await _parties(t)
	await _sign_in_and_closing(t)


func _kit(t, player: String = PLAYER, read_again_seconds: float = 10.0) -> Dictionary:
	var auth = AuthSuite.new()
	var http := Fake.new()
	http.configure("https://api.example.test", "key-123", "version-1")
	t.root.add_child(http)
	var events := FlockEvents.new()
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	session.adopt(auth._login_payload(player, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	http.set_bearer(session._access_token)
	var loop := LiveSuite.RecordingLoop.new(http, session, events)
	t.root.add_child(loop)
	var provider := FlockMultiplayerProvider.new(http, session, events, null, loop, read_again_seconds)
	return {"auth": auth, "http": http, "events": events, "session": session, "loop": loop, "provider": provider}


func _free(kit: Dictionary) -> void:
	kit["provider"]._stop()
	(kit["loop"] as Node).queue_free()
	(kit["http"] as Node).queue_free()


## A kit holding a search alone, made through find_match, its loop past the first resync.
func _searching_kit(t, read_again_seconds: float = 10.0) -> Dictionary:
	var kit := _kit(t, PLAYER, read_again_seconds)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()])}],
		BY_ID: [{"text": _one()}]}
	var result: FlockResult = await t.await_request(kit["provider"].find_match("duel"))
	kit["search"] = result.value
	kit["heard"] = Heard.new()
	(kit["heard"] as Heard).watch(result.value)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	kit["http"].calls.clear()
	return kit


# ── Searching ────────────────────────────────────────────────────────────────

func _searching(t) -> void:
	t.section("Matchmaking: searching")
	var kit := _kit(t)
	var http: Fake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]

	t.test("find_match looks the queue up by its name, spaces around it dropped, then searches in it")
	http.routes = {BY_NAME: [{"text": _queue("Ranked Duel")}], CREATE: [{"text": _made([_ticket()])}]}
	var with_attributes := FlockMatchRules.new()
	with_attributes.attributes = {"mode": "duel", "round": 2.0}
	var result: FlockResult = await t.await_request(provider.find_match("  Ranked Duel\n", with_attributes))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.calls, [BY_NAME, CREATE] as Array[String])
	t.check(http.last_url.ends_with("/v1/matchmaking/ticket"))
	t.equal(JSON.parse_string(http.bodies[CREATE]), {"queue_id": QUEUE, "attributes": {"mode": "duel", "round": 2.0}})
	t.check(http.bodies[CREATE].contains('"round":2'), "whole numbers go out whole")

	t.test("it completes with the search, held and heard in the background")
	var search: FlockMatchSearch = result.value
	t.equal(search.id, TICKET)
	t.equal(search.queue_id, QUEUE)
	t.equal(search.party_id, "")
	t.check(search.session == null)
	t.check(not search.has_ended())
	t.check(provider._search == search)
	t.equal(kit["loop"]._listener_count(), 1)
	_free(kit)

	t.test("a search alone sends no attributes when none are given")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()])}]}
	await t.await_request(kit["provider"].find_match("duel"))
	t.equal(kit["http"].bodies[CREATE], '{"queue_id":"%s"}' % QUEUE)
	t.check(kit["http"].last_url.contains("/v1/matchmaking/ticket"))
	_free(kit)

	t.test("the queue name reaches the by-name route encoded")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()])}]}
	kit["http"].routes[BY_NAME][0]["held"] = true
	var waiting: FlockRequest = kit["provider"].find_match("Ranked Duel")
	await t.process_frame
	t.check(kit["http"].last_url.ends_with("/v1/matchmaking/queues/by-name/Ranked%20Duel"), kit["http"].last_url)
	kit["http"].release()
	await t.await_request(waiting)
	_free(kit)

	for refused in [["", "no queue name"], ["   ", "only spaces"]]:
		t.test("a queue name of %s is refused before anything is sent, with a fix" % refused[1])
		kit = _kit(t)
		result = await t.await_request(kit["provider"].find_match(refused[0]))
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not result.error.fix.is_empty())
		t.equal(kit["http"].calls.size(), 0)
		_free(kit)

	t.test("attributes JSON cannot carry are refused before anything is sent")
	kit = _kit(t)
	var not_json := FlockMatchRules.new()
	not_json.attributes = {"spot": Vector2(1, 2)}
	result = await t.await_request(kit["provider"].find_match("duel", not_json))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.message.contains("attributes"), result.error.message)
	t.equal(kit["http"].calls.size(), 0)
	_free(kit)

	t.test("a queue the game does not have is refused with its code and hint, and no search is sent")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [_refused(404, "matchmaking.queue_not_found")]}
	result = await t.await_request(kit["provider"].find_match("nope"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_QUEUE_NOT_FOUND)
	t.check(result.error.hint().contains("letter case"), result.error.hint())
	t.equal(kit["http"].calls, [BY_NAME] as Array[String])
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a search refused by the server holds nothing (another code passes through untouched)")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [_refused(403, "matchmaking.player_not_eligible")]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_PLAYER_NOT_ELIGIBLE)
	t.equal(kit["http"].count(CREATE), 1, "a search is never sent twice")
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a second find_match while the first is on its way is refused before anything is sent")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()]), "held": true}]}
	var first: FlockRequest = kit["provider"].find_match("duel")
	await t.wait(0.1)
	var calls_before: int = kit["http"].calls.size()
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not result.error.fix.is_empty())
	t.equal(kit["http"].calls.size(), calls_before)
	kit["http"].release()
	t.check((await t.await_request(first)).ok, "the first still completes")
	_free(kit)

	t.test("a search whose answer was lost is sent again; refused as already queued, it replaces its own search")
	kit = _kit(t)
	kit["http"].max_attempts = 2
	kit["http"].retry_base_delay_seconds = 0.01
	kit["http"].routes = {BY_NAME: [{"text": _queue()}],
		CREATE: [{"status": 503, "text": "{}"}, _refused(409, "matchmaking.already_queued"), {"text": _made([_ticket()])}],
		CURRENT: [{"text": _one()}], CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.check(result.ok, str(result.error_code()))
	t.equal(kit["http"].calls, [BY_NAME, CREATE, CREATE, CURRENT, CANCEL, CREATE] as Array[String])
	_free(kit)

	t.test("an answer without the player's own ticket is a misread, and nothing is held")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket(FRIEND_TICKET, {"player": FRIEND})])}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.INVALID_RESPONSE)
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a player who is not signed in is refused before anything is sent")
	kit = _kit(t)
	(kit["session"] as FlockSession).clear()
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0)
	_free(kit)


# ── Matched ──────────────────────────────────────────────────────────────────

func _matched(t) -> void:
	t.section("Matchmaking: matched, and the session it seats the player in")
	var kit := await _searching_kit(t)
	var http: Fake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]
	var search: FlockMatchSearch = kit["search"]
	var heard: Heard = kit["heard"]

	t.test("an update for another ticket reads nothing")
	kit["loop"].answer(200, _update(FRIEND_TICKET))
	await t.wait(0.1)
	t.equal(http.calls.size(), 0)

	t.test("the update saying it matched reads the ticket, then the session by its id")
	http.routes = {BY_ID: [{"text": _one(TICKET, {"status": "matched"})}], SESSION_BY_ID: [{"text": _seated()}],
		HEARTBEAT: [{"text": _seated()}]}
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	t.equal(http.calls.slice(0, 2), [BY_ID, SESSION_BY_ID] as Array[String])

	t.test("matched hands over the session the SDK now keeps, then ended says matched")
	t.equal(heard.raised, ["matched", "ended:matched"] as Array[String])
	t.check(heard.session != null and heard.session == provider._multiplayer_session, "the held session")
	t.equal(heard.session.id, SESSION)
	t.check(search.session == heard.session)
	t.equal(search.end_reason(), FlockMatchSearch.END_MATCHED)

	t.test("a search's members the server sets are read-only: assigning one changes nothing, and an error says how it changes")
	var held_session := search.session
	var refusals: Array = await SessionSuite.new()._warnings_during(func() -> void:
		search.id = "forged"
		search.queue_id = "forged"
		search.party_id = "forged"
		search.session = null, true)
	t.equal(search.id, TICKET)
	t.equal(search.queue_id, QUEUE)
	t.equal(search.party_id, "")
	t.check(search.session == held_session and held_session != null, "the matched session stays")
	if refusals != ["no logger"]:
		t.equal(refusals.size(), 4, str(refusals))
		t.check(str(refusals[3]).contains("FlockMatchSearch.session is read-only") and str(refusals[3]).contains("cancel()"), str(refusals))

	t.test("get_my_session answers the same session object")
	http.routes[SessionSuite.CURRENT] = [{"text": _seated()}]
	var mine: FlockResult = await t.await_request(provider.get_my_session())
	t.check(mine.value == heard.session)

	t.test("the search is let go: no listener of its own, and cancel() is refused before sending")
	t.check(provider._search == null)
	http.calls.clear()
	var refused: FlockResult = await t.await_request(search.cancel())
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not refused.error.fix.is_empty())
	t.equal(http.calls.size(), 0)
	_free(kit)

	t.test("a match whose session cannot be read yet keeps the search running, and is read again after the interval")
	kit = await _searching_kit(t, 0.4)
	kit["http"].max_attempts = 1
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "matched"})}],
		SESSION_BY_ID: [{"status": 500, "text": "{}"}, {"text": _seated()}], HEARTBEAT: [{"text": _seated()}]}
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	t.check(not kit["search"].has_ended(), "still running")
	t.equal(kit["heard"].raised, [] as Array[String])
	await t.wait(0.5)
	t.equal(kit["heard"].raised, [] as Array[String], "an interval under a second waits the second")
	await t.wait(0.5)
	t.equal(kit["heard"].raised, ["matched", "ended:matched"] as Array[String])
	_free(kit)

	t.test("a failed reading of the search is sent again after the interval, so a match announced once is not missed")
	kit = await _searching_kit(t, 0.4)
	kit["http"].max_attempts = 1
	kit["http"].routes = {BY_ID: [{"status": 500, "text": "{}"}, {"text": _one(TICKET, {"status": "expired"})}]}
	kit["loop"].answer(200, _update(TICKET, "expired"))
	await t.wait(0.2)
	t.check(not kit["search"].has_ended())
	await t.wait(0.5)
	t.check(not kit["search"].has_ended(), "an interval under a second waits the second")
	await t.wait(0.5)
	t.equal(kit["heard"].raised, ["ended:expired"] as Array[String])
	_free(kit)

	t.test("a newer reading of another session landing first does not hide the match's session")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "matched"})}],
		SESSION_BY_ID: [{"text": _seated(), "held": true}], HEARTBEAT: [{"text": _seated()}]}
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	kit["provider"]._number_answer_of_change((kit["session"] as FlockSession)._sign_in_number())
	kit["http"].release()
	await t.wait(0.2)
	t.equal(kit["heard"].raised, ["matched", "ended:matched"] as Array[String])
	t.check(kit["provider"]._multiplayer_session != null and kit["provider"]._multiplayer_session.id == SESSION)
	_free(kit)

	t.test("a match whose seat is already gone ends the search matched, with no session")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "matched"})}],
		SESSION_BY_ID: [_refused(404, "multiplayer.session_not_found")]}
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	t.equal(kit["heard"].raised, ["ended:matched"] as Array[String])
	t.check(kit["search"].session == null)
	_free(kit)

	t.test("a match while holding another session moves the player: that one ends as moved")
	kit = await _searching_kit(t)
	var other := SessionSuite._session([PLAYER], PLAYER, {"id": SessionSuite.OTHER_SESSION})
	kit["http"].routes = {SessionSuite.CURRENT: [{"text": PartySuite._enveloped(other)}],
		HEARTBEAT: [{"text": PartySuite._enveloped(other)}]}
	var before: FlockMultiplayerSession = (await t.await_request(kit["provider"].get_my_session())).value
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "matched"})}], SESSION_BY_ID: [{"text": _seated()}],
		HEARTBEAT: [{"text": _seated()}]}
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	t.equal(before.end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	t.equal(kit["provider"]._multiplayer_session.id, SESSION)
	_free(kit)


# ── Other endings ────────────────────────────────────────────────────────────

func _other_endings(t) -> void:
	t.section("Matchmaking: a search that ends without a match")
	for case in [["cancelled", "player", FlockMatchSearch.END_CANCELLED],
			["cancelled", "party_changed", FlockMatchSearch.END_PARTY_CHANGED],
			["expired", null, FlockMatchSearch.END_EXPIRED]]:
		t.test("a ticket read as %s (%s) ends the search as %s, and lets it go" % case)
		var kit := await _searching_kit(t)
		kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": case[0], "cancel_reason": case[1]})}]}
		kit["loop"].answer(200, _update(TICKET, case[0]))
		await t.wait(0.2)
		t.equal(kit["heard"].raised, ["ended:" + case[2]] as Array[String])
		t.check(kit["provider"]._search == null)
		t.equal(kit["loop"]._listener_count(), 0, "the loop stops with its last listener")
		_free(kit)

	t.test("a reason the server adds ends the search with it")
	var kit := await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "withdrawn"})}]}
	kit["loop"].answer(200, _update(TICKET, "withdrawn"))
	await t.wait(0.2)
	t.equal(kit["heard"].raised, ["ended:withdrawn"] as Array[String])
	_free(kit)

	t.test("a resync reads the search again, and still queued changes nothing")
	kit = await _searching_kit(t)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.2)
	t.equal(kit["http"].calls, [BY_ID] as Array[String])
	t.equal(kit["heard"].raised, [] as Array[String])
	_free(kit)


# ── Cancelling ───────────────────────────────────────────────────────────────

func _cancelling(t) -> void:
	t.section("Matchmaking: cancel()")
	var kit := await _searching_kit(t)
	kit["http"].routes = {CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}

	t.test("cancel() sends the cancel and completes with the search, ended as cancelled")
	var result: FlockResult = await t.await_request(kit["search"].cancel())
	await t.process_frame
	t.check(result.ok, str(result.error_code()))
	t.check(result.value == kit["search"])
	t.equal(kit["http"].calls, [CANCEL] as Array[String])
	t.equal(kit["heard"].raised, ["ended:cancelled"] as Array[String])
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a search the server no longer has counts as cancelled")
	kit = await _searching_kit(t)
	kit["http"].routes = {CANCEL: [_refused(404, "matchmaking.ticket_not_found")]}
	result = await t.await_request(kit["search"].cancel())
	t.check(result.ok)
	t.equal(kit["search"].end_reason(), FlockMatchSearch.END_CANCELLED)
	_free(kit)

	t.test("a cancel that lost the race to a match gives the seat up: ended as cancelled, matched never raised")
	kit = await _searching_kit(t)
	kit["http"].routes = {CANCEL: [_refused(409, "matchmaking.ticket_not_cancelable")],
		BY_ID: [{"text": _one(TICKET, {"status": "matched"})}], SESSION_LEAVE: [{"text": _seated()}]}
	result = await t.await_request(kit["search"].cancel())
	await t.process_frame
	t.check(result.ok, str(result.error_code()))
	t.equal(kit["http"].calls, [CANCEL, BY_ID, SESSION_LEAVE] as Array[String])
	t.equal(kit["heard"].raised, ["ended:cancelled"] as Array[String])
	t.check(kit["provider"]._multiplayer_session == null, "no session is held")
	_free(kit)

	t.test("a lost race whose session is already held leaves it through the session: ended as left")
	kit = await _searching_kit(t)
	kit["http"].routes = {SessionSuite.CURRENT: [{"text": _seated()}], HEARTBEAT: [{"text": _seated()}]}
	var held: FlockMultiplayerSession = (await t.await_request(kit["provider"].get_my_session())).value
	kit["http"].routes = {CANCEL: [_refused(409, "matchmaking.ticket_not_cancelable")],
		BY_ID: [{"text": _one(TICKET, {"status": "matched"})}], SESSION_LEAVE: [{"text": _seated()}]}
	result = await t.await_request(kit["search"].cancel())
	t.check(result.ok)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_LEFT)
	_free(kit)

	t.test("a cancel arriving after the search expired ends it as expired")
	kit = await _searching_kit(t)
	kit["http"].routes = {CANCEL: [_refused(409, "matchmaking.ticket_not_cancelable")],
		BY_ID: [{"text": _one(TICKET, {"status": "expired"})}]}
	result = await t.await_request(kit["search"].cancel())
	t.check(result.ok)
	t.equal(kit["search"].end_reason(), FlockMatchSearch.END_EXPIRED)
	_free(kit)

	t.test("a cancel that fails another way keeps the search, and passes the failure on")
	kit = await _searching_kit(t)
	kit["http"].max_attempts = 1
	kit["http"].routes = {CANCEL: [{"status": 500, "text": "{}"}]}
	result = await t.await_request(kit["search"].cancel())
	t.check(not result.ok)
	t.check(not kit["search"].has_ended())
	t.check(not kit["search"]._cancelling, "readings count again")
	_free(kit)

	t.test("a reading dropped while a cancel was out is read again when the cancel fails")
	kit = await _searching_kit(t)
	kit["http"].max_attempts = 1
	kit["http"].routes = {CANCEL: [{"status": 500, "text": "{}", "held": true}],
		BY_ID: [{"text": _one(TICKET, {"status": "expired"})}]}
	var failing: FlockRequest = kit["search"].cancel()
	kit["loop"].answer(200, _update(TICKET, "expired"))
	await t.wait(0.2)
	t.check(not kit["search"].has_ended(), "dropped while cancelling")
	kit["http"].release()
	await t.await_request(failing)
	await t.wait(0.2)
	t.equal(kit["heard"].raised, ["ended:expired"] as Array[String])
	_free(kit)

	t.test("a reading landing while the cancel is out changes nothing: matched is never raised")
	kit = await _searching_kit(t)
	kit["http"].routes = {CANCEL: [_refused(409, "matchmaking.ticket_not_cancelable").merged({"held": true})],
		BY_ID: [{"text": _one(TICKET, {"status": "matched"})}], SESSION_LEAVE: [{"text": _seated()}]}
	var cancelling: FlockRequest = kit["search"].cancel()
	kit["loop"].answer(200, _update())
	await t.wait(0.2)
	t.equal(kit["http"].count(SESSION_BY_ID), 0, "the session is not read to be held")
	kit["http"].release()
	await t.await_request(cancelling)
	await t.process_frame
	t.equal(kit["heard"].raised, ["ended:cancelled"] as Array[String])
	_free(kit)


# ── A search left from before ────────────────────────────────────────────────

func _a_search_left_from_before(t) -> void:
	t.section("Matchmaking: a search left from an earlier launch")
	var kit := _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}],
		CREATE: [_refused(409, "matchmaking.already_queued"), {"text": _made([_ticket()])}],
		CURRENT: [{"text": _one(OLD_TICKET)}], CANCEL_OLD: [{"text": _one(OLD_TICKET, {"status": "cancelled"})}]}

	t.test("a search alone this game does not hold is cancelled, and this one made in its place, once")
	var result: FlockResult = await t.await_request(kit["provider"].find_match("duel"))
	t.check(result.ok, str(result.error_code()))
	t.equal(kit["http"].calls, [BY_NAME, CREATE, CURRENT, CANCEL_OLD, CREATE] as Array[String])
	t.equal((result.value as FlockMatchSearch).id, TICKET)
	_free(kit)

	t.test("refused again after that, the refusal is the answer: no second replacement")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [_refused(409, "matchmaking.already_queued")],
		CURRENT: [{"text": _one(OLD_TICKET)}], CANCEL_OLD: [{"text": _one(OLD_TICKET, {"status": "cancelled"})}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_ALREADY_QUEUED)
	t.equal(kit["http"].count(CREATE), 2)
	t.equal(kit["http"].count(CANCEL_OLD), 1)
	_free(kit)

	t.test("the party's search is never cancelled for a search alone: the refusal is the answer")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [_refused(409, "matchmaking.already_queued")],
		CURRENT: [{"text": _one(OLD_TICKET, {"party": PARTY})}], CANCEL_OLD: [{"text": _one(OLD_TICKET, {"status": "cancelled"})}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_ALREADY_QUEUED)
	t.check(not result.error.hint().is_empty())
	t.equal(kit["http"].count(CANCEL_OLD), 0)
	_free(kit)

	t.test("the search this game holds is not replaced either: cancel it first")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [_refused(409, "matchmaking.already_queued")],
		CURRENT: [{"text": _one()}], CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_ALREADY_QUEUED)
	t.equal(kit["http"].count(CANCEL), 0)
	t.check(not kit["search"].has_ended())
	_free(kit)

	t.test("while a held search runs, searching again is refused here, even where the server would make a second")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket(OLD_TICKET)])}]}
	var sent_before: int = kit["http"].calls.size()
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_ALREADY_QUEUED)
	t.check(not result.error.fix.is_empty())
	t.equal(kit["http"].calls.size(), sent_before)
	t.check(not kit["search"].has_ended())
	_free(kit)

	t.test("once the held search ended, searching again is sent")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket(OLD_TICKET)])}],
		CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	await t.await_request(kit["search"].cancel())
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.check(result.ok, str(result.error_code()))
	t.equal((result.value as FlockMatchSearch).id, OLD_TICKET)
	_free(kit)

	t.test("one that already ended is not cancelled: the refusal is the answer")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [_refused(409, "matchmaking.already_queued")],
		CURRENT: [{"text": _one(OLD_TICKET, {"status": "expired"})}]}
	result = await t.await_request(kit["provider"].find_match("duel"))
	t.equal(result.error_code(), FlockError.MATCHMAKING_ALREADY_QUEUED)
	t.equal(kit["http"].count(CANCEL_OLD), 0)
	_free(kit)


# ── Late answers ─────────────────────────────────────────────────────────────

func _late_answers(t) -> void:
	t.section("Matchmaking: answers that land late")

	t.test("a search the game gave up on while it was being made is cancelled once made, and nothing is held")
	var kit := _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()]), "held": true}],
		CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	var waiting: FlockRequest = kit["provider"].find_match("duel")
	await t.wait(0.1)
	waiting.cancel()
	kit["http"].release()
	await t.wait(0.2)
	t.equal(kit["http"].count(CANCEL), 1)
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a party's search given up on, already held by a reading, is cancelled and ends here as cancelled")
	kit = _kit(t)
	kit["http"].routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [_refused(404, "matchmaking.ticket_not_found")]}
	var leading: FlockParty = (await t.await_request(kit["provider"].get_my_party())).value
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket(TICKET, {"party": PARTY})]), "held": true}],
		CURRENT: [{"text": _one(TICKET, {"party": PARTY})}, {"text": _one(TICKET, {"party": PARTY, "status": "cancelled"})}],
		CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	waiting = leading.find_match("duel")
	await t.wait(0.1)
	kit["provider"]._look_for_party_search()
	await t.wait(0.1)
	var found: FlockMatchSearch = kit["provider"]._search
	t.check(found != null, "the reading held it first")
	waiting.cancel()
	kit["http"].release()
	await t.wait(0.2)
	t.equal(kit["http"].count(CANCEL), 1)
	t.equal(found.end_reason(), FlockMatchSearch.END_CANCELLED)
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a search answered after the player signed out holds nothing, and says why")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()]), "held": true}]}
	waiting = kit["provider"].find_match("duel")
	await t.wait(0.1)
	(kit["session"] as FlockSession).clear()
	kit["http"].release()
	var result: FlockResult = await t.await_request(waiting)
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(result.error.fix.contains("Search again"), result.error.fix)
	t.check(kit["provider"]._search == null)
	_free(kit)

	t.test("a reading sent before the search was made, landing after, changes nothing")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(TICKET, {"status": "expired"}), "held": true}]}
	kit["provider"]._read_search_again()
	await t.process_frame
	kit["provider"]._settle_search_reads_sent_so_far()
	kit["http"].release()
	await t.wait(0.2)
	t.check(not kit["search"].has_ended(), "an older reading cannot end it")
	_free(kit)

	t.test("a reading the next player's search asked for is sent when the last player's reading lands")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(), "held": true}]}
	kit["loop"].answer(200, _update(TICKET, "queued"))
	await t.process_frame
	var session: FlockSession = kit["session"]
	session.forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	session.adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	var friend_ticket := "/v1/matchmaking/ticket/" + FRIEND_TICKET
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket(FRIEND_TICKET, {"player": FRIEND})])}],
		friend_ticket: [{"text": _one(FRIEND_TICKET, {"player": FRIEND})}]}
	var next_search: FlockMatchSearch = (await t.await_request(kit["provider"].find_match("duel"))).value
	# The new search's first answer asks for a reading while the last player's is still out.
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].calls.clear()
	kit["http"].release()
	await t.wait(0.1)
	t.equal(kit["http"].count(friend_ticket), 1, "the reading asked for meanwhile")
	t.check(next_search != null and not next_search.has_ended(), "the next player's search runs on")
	_free(kit)

	t.test("updates arriving while a reading is out send one more reading, not one each")
	kit = await _searching_kit(t)
	kit["http"].routes = {BY_ID: [{"text": _one(), "held": true}]}
	kit["loop"].answer(200, _update(TICKET, "queued"))
	kit["loop"].answer(200, _update(TICKET, "queued"))
	kit["loop"].answer(200, _update(TICKET, "queued"))
	await t.process_frame
	t.equal(kit["http"].count(BY_ID), 1)
	kit["http"].routes = {BY_ID: [{"text": _one()}]}
	kit["http"].release()
	await t.wait(0.2)
	t.equal(kit["http"].count(BY_ID), 2)
	_free(kit)


# ── Parties ──────────────────────────────────────────────────────────────────

func _parties(t) -> void:
	t.section("Matchmaking: a party searching together")
	var kit := _kit(t)
	var http: Fake = kit["http"]
	http.routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [_refused(404, "matchmaking.ticket_not_found")]}
	var party: FlockParty = (await t.await_request(kit["provider"].get_my_party())).value
	var started: Array = []
	party.search_started.connect(func(search: FlockMatchSearch) -> void: started.append(search))

	t.test("the leader's find_match sends the party, and search_started reaches the leader's game too")
	http.routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([
		_ticket(FRIEND_TICKET, {"player": FRIEND, "party": PARTY}), _ticket(TICKET, {"party": PARTY})])}]}
	var result: FlockResult = await t.await_request(party.find_match("duel"))
	await t.process_frame
	t.check(result.ok, str(result.error_code()))
	t.equal(JSON.parse_string(http.bodies[CREATE]), {"queue_id": QUEUE, "party_id": PARTY})
	var search: FlockMatchSearch = result.value
	t.equal(search.id, TICKET, "the player's own ticket, whatever order the server gives")
	t.equal(search.party_id, PARTY)
	t.equal(started, [search])

	t.test("the party ending here ends its search at once, as party_changed")
	var heard := Heard.new()
	heard.watch(search)
	kit["provider"]._end_party(party, FlockParty.END_LEFT)
	await t.process_frame
	t.equal(heard.raised, ["ended:party_changed"] as Array[String])
	_free(kit)

	t.test("an ended party's find_match is refused before anything is sent")
	t.equal((await t.await_request(party.find_match("duel"))).error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a member's game hears the leader's search: its own ticket is read and held, and search_started raised")
	kit = _kit(t, FRIEND)
	http = kit["http"]
	http.routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [_refused(404, "matchmaking.ticket_not_found")]}
	party = (await t.await_request(kit["provider"].get_my_party())).value
	started = []
	party.search_started.connect(func(found: FlockMatchSearch) -> void: started.append(found))
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	http.calls.clear()
	http.routes = {CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY})}],
		"/v1/matchmaking/ticket/" + FRIEND_TICKET: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY})}]}
	kit["loop"].answer(200, _update(FRIEND_TICKET, "queued"))
	await t.wait(0.2)
	t.equal(http.calls.slice(0, 1), [CURRENT] as Array[String])
	t.equal(started.size(), 1)
	search = started[0]
	t.equal(search.id, FRIEND_TICKET)
	t.check(kit["provider"]._search == search)

	t.test("the member's search follows the leader's to the match")
	heard = Heard.new()
	heard.watch(search)
	http.routes = {"/v1/matchmaking/ticket/" + FRIEND_TICKET: [{"text": _one(FRIEND_TICKET,
		{"player": FRIEND, "party": PARTY, "status": "matched"})}], SESSION_BY_ID: [{"text": _seated()}],
		HEARTBEAT: [{"text": _seated()}]}
	kit["loop"].answer(200, _update(FRIEND_TICKET, "matched"))
	await t.wait(0.2)
	t.equal(heard.raised, ["matched", "ended:matched"] as Array[String])
	_free(kit)

	t.test("a member's game that reads the party's search only once matched follows it to the match")
	kit = _kit(t, FRIEND)
	http = kit["http"]
	http.routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY, "status": "matched"}), "held": true}],
		SESSION_BY_ID: [{"text": _seated()}], HEARTBEAT: [{"text": _seated()}]}
	party = (await t.await_request(kit["provider"].get_my_party())).value
	var raised: Array[String] = []
	party.search_started.connect(func(followed: FlockMatchSearch) -> void:
		raised.append("search_started")
		followed.matched.connect(func(_seated_in: FlockMultiplayerSession) -> void: raised.append("matched")))
	http.release()
	await t.wait(0.2)
	t.equal(raised, ["search_started", "matched"] as Array[String])
	t.check(kit["provider"]._multiplayer_session != null and kit["provider"]._multiplayer_session.id == SESSION)
	_free(kit)

	t.test("an old match of the party (its session over) is left alone")
	kit = _kit(t, FRIEND)
	kit["http"].routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY, "status": "matched"})}],
		SESSION_BY_ID: [{"text": PartySuite._enveloped(SessionSuite._session([FRIEND, PLAYER], FRIEND, {"join_code": null, "status": "ended"})), "held": true}]}
	var old_party: FlockParty = (await t.await_request(kit["provider"].get_my_party())).value
	var started_searches: Array = []
	old_party.search_started.connect(func(followed: FlockMatchSearch) -> void: started_searches.append(followed))
	kit["http"].release()
	await t.wait(0.2)
	t.equal(kit["http"].count(SESSION_BY_ID), 1, "the session was read")
	t.equal(started_searches.size(), 0, "an old match raised search_started")
	t.check(kit["provider"]._search == null)
	t.check(kit["provider"]._multiplayer_session == null)
	_free(kit)

	for seat_status in ["left", "kicked"]:
		t.test("an old match whose session runs on with this member's seat %s is left alone, on a resync too" % seat_status)
		kit = _kit(t, FRIEND)
		kit["http"].routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
			CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY, "status": "matched"})}],
			SESSION_BY_ID: [{"text": PartySuite._enveloped(SessionSuite._session([[FRIEND, seat_status], PLAYER], PLAYER,
				{"join_code": null, "status": "active"}))}]}
		var gone_party: FlockParty = (await t.await_request(kit["provider"].get_my_party())).value
		var followed: Array = []
		gone_party.search_started.connect(func(found: FlockMatchSearch) -> void: followed.append(found))
		await t.wait(0.2)
		kit["loop"].answer(200, LiveSuite._FIRST)
		await t.wait(0.2)
		t.equal(kit["http"].count(SESSION_BY_ID), 2, "the match's session was read, and again on the resync")
		t.equal(followed.size(), 0, "search_started raised for a match the player is no longer seated in")
		t.check(kit["provider"]._search == null and kit["provider"]._multiplayer_session == null)
		_free(kit)

	t.test("a member's second reading that lands after the search was held ends it, though its update was used up")
	kit = _kit(t, FRIEND)
	http = kit["http"]
	http.routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [_refused(404, "matchmaking.ticket_not_found")]}
	await t.await_request(kit["provider"].get_my_party())
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	http.routes = {CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY}), "held": true},
		{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY, "status": "cancelled"}), "held": true}]}
	kit["loop"].answer(200, _update(FRIEND_TICKET, "queued"))
	kit["loop"].answer(200, _update(FRIEND_TICKET, "cancelled"))
	await t.wait(0.1)
	http.release()
	await t.wait(0.2)
	t.check(kit["provider"]._search == null, "ended by the second reading")
	_free(kit)

	t.test("a member's own search alone, or one already over, is not taken for the party's")
	for found in [_one(FRIEND_TICKET, {"player": FRIEND}), _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY, "status": "cancelled"})]:
		kit = _kit(t, FRIEND)
		kit["http"].routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
			CURRENT: [{"text": found}]}
		await t.await_request(kit["provider"].get_my_party())
		await t.wait(0.1)
		t.check(kit["provider"]._search == null)
		_free(kit)

	t.test("when the party's search ends unmatched, the leader's next search is looked for and found")
	kit = _kit(t, FRIEND)
	http = kit["http"]
	http.routes = {PartySuite.ME: [{"text": PartySuite._enveloped(PartySuite._detail([PLAYER, FRIEND], PLAYER))}],
		CURRENT: [{"text": _one(FRIEND_TICKET, {"player": FRIEND, "party": PARTY})}]}
	party = (await t.await_request(kit["provider"].get_my_party())).value
	await t.wait(0.1)
	var first: FlockMatchSearch = kit["provider"]._search
	t.check(first != null, "found when the party was held")
	http.routes = {"/v1/matchmaking/ticket/" + FRIEND_TICKET: [{"text": _one(FRIEND_TICKET,
		{"player": FRIEND, "party": PARTY, "status": "cancelled"})}],
		CURRENT: [{"text": _one(OLD_TICKET, {"player": FRIEND, "party": PARTY})}]}
	kit["loop"].answer(200, _update(FRIEND_TICKET, "cancelled"))
	await t.wait(0.3)
	t.equal(first.end_reason(), FlockMatchSearch.END_CANCELLED)
	t.check(kit["provider"]._search != null and kit["provider"]._search.id == OLD_TICKET, "the next one is held")
	_free(kit)


# ── Sign-in, initialize and closing ──────────────────────────────────────────

func _sign_in_and_closing(t) -> void:
	t.section("Matchmaking: sign-out, initialize again and the game closing")

	t.test("a sign-out's step cancels the search with the player's bearer, sent once")
	var kit := await _searching_kit(t)
	kit["http"].routes = {CANCEL: [{"status": 500, "text": "{}"}]}
	var step: Variant = kit["provider"]._cancel_search_before_signing_out()
	t.check(step is FlockRequest)
	await t.await_request(step)
	t.equal(kit["http"].count(CANCEL), 1, "sent once, never retried")
	t.check(kit["http"].bearers[0].length() > 0)

	t.test("then the sign-in ending ends the search as signed_out, and nothing more is read")
	(kit["session"] as FlockSession).clear()
	kit["events"].signed_out.emit()
	await t.process_frame
	t.equal(kit["heard"].raised, ["ended:signed_out"] as Array[String])
	t.check(kit["provider"]._search == null)
	t.equal(kit["provider"]._cancel_search_before_signing_out(), null, "no search: no step")
	_free(kit)

	t.test("a sign-out while the search is still being made waits for it, then cancels it with the bearer")
	kit = _kit(t)
	kit["http"].routes = {BY_NAME: [{"text": _queue()}], CREATE: [{"text": _made([_ticket()]), "held": true}],
		CANCEL: [{"text": _one(TICKET, {"status": "cancelled"})}]}
	var making: FlockRequest = kit["provider"].find_match("duel")
	await t.wait(0.1)
	step = kit["provider"]._cancel_search_before_signing_out()
	t.check(step is FlockRequest, "a step that waits")
	kit["http"].release()
	await t.await_request(step)
	t.equal(kit["http"].count(CANCEL), 1)
	t.check((await t.await_request(making)).ok)
	_free(kit)

	t.test("another player signing in ends it as signed_out too")
	kit = await _searching_kit(t)
	(kit["session"] as FlockSession).adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["events"].signed_in.emit(null)
	await t.process_frame
	t.equal(kit["heard"].raised, ["ended:signed_out"] as Array[String])
	_free(kit)

	t.test("initialize() again ends it as signed_out")
	kit = await _searching_kit(t)
	kit["provider"]._stop()
	await t.process_frame
	t.equal(kit["heard"].raised, ["ended:signed_out"] as Array[String])
	_free(kit)

	t.test("the game closing sends one cancel for the search still running, with the key and the bearer")
	kit = await _searching_kit(t)
	var sent: Array = []
	kit["provider"]._send_waiting_briefly = func(url: String, headers: PackedStringArray) -> void:
		sent.append([url, headers])
	kit["provider"]._cancel_search_and_wait_briefly()
	kit["provider"]._cancel_search_and_wait_briefly()
	t.equal(sent.size(), 1, "once")
	t.equal(sent[0][0], "https://api.example.test/v1/matchmaking/ticket/" + TICKET)
	var headers := "\n".join(sent[0][1])
	t.check(headers.contains("X-Flock-API-Key: key-123"), headers)
	t.check(headers.contains("Authorization: Bearer " + kit["session"]._access_token), headers)

	t.test("no search running, nothing is sent as the game closes")
	_free(kit)
	kit = _kit(t)
	sent.clear()
	kit["provider"]._send_waiting_briefly = func(url: String, headers_sent: PackedStringArray) -> void:
		sent.append(url)
	kit["provider"]._cancel_search_and_wait_briefly()
	t.equal(sent.size(), 0)
	_free(kit)

	t.test("the client makes cancelling the search a sign-out step, and a token-store swap keeps it")
	var holder: Node = load("res://addons/flock/core/flock_client.gd").new()
	var holder_config: FlockConfig = t.client_config()
	holder_config.api_key = "key-123"
	holder_config.game_version_id = "gv-9"
	t.check(holder.initialize(holder_config).ok)
	var cancel_steps := func() -> int:
		return holder.auth._sign_out_steps.filter(func(step: Callable) -> bool:
			return step.get_object() == holder.multiplayer_service 				and step.get_method() == &"_cancel_search_before_signing_out").size()
	t.equal(cancel_steps.call(), 1)
	holder.set_token_store(FlockTokenStore.new())
	t.equal(cancel_steps.call(), 1, "a rebuilt auth lost the step, or has it twice")
	holder.free()

	for when in ["initialize() runs again", "the game closes"]:
		t.test("the client cancels a running search when %s, before the bearer goes" % when)
		var client: Node = load("res://addons/flock/core/flock_client.gd").new()
		var config: FlockConfig = t.client_config()
		config.api_url = "https://api.example.test"
		config.api_key = "key-123"
		config.game_version_id = "gv-9"
		t.check(client.initialize(config).ok)
		var provider: FlockMultiplayerProvider = client.multiplayer_service
		provider._search = FlockMatchSearch._from_ticket(provider, provider._session, {"id": TICKET})
		client._http.set_bearer("the-bearer")
		var bearers: Array = []
		provider._send_waiting_briefly = func(url: String, headers_sent: PackedStringArray) -> void:
			bearers.append("\n".join(headers_sent).contains("Bearer the-bearer"))
		if when == "the game closes":
			client._exit_tree()
		else:
			client.initialize(config)
		t.equal(bearers, [true])
		client.free()

	t.test("the cancel sent as the game closes reaches the server, and waits at most a second for its answer")
	var server := TCPServer.new()
	t.check(server.listen(0, "127.0.0.1") == OK)
	var started := Time.get_ticks_msec()
	FlockMultiplayerProvider._send_and_wait_briefly("http://127.0.0.1:%d/v1/matchmaking/ticket/%s" % [server.get_local_port(), TICKET],
		PackedStringArray(["X-Flock-API-Key: key-123", "Authorization: Bearer abc"]))
	var waited := Time.get_ticks_msec() - started
	t.check(waited >= 900 and waited < 1500, "waited %d ms for a server that never answered" % waited)
	t.check(server.is_connection_available())
	var peer := server.take_connection()
	peer.poll()
	var request := peer.get_utf8_string(peer.get_available_bytes())
	t.check(request.begins_with("DELETE /v1/matchmaking/ticket/" + TICKET + " HTTP/1.1"), request)
	t.check(request.contains("Authorization: Bearer abc"), request)
	server.stop()

	t.test("a server that cannot be reached costs no more than the second")
	started = Time.get_ticks_msec()
	FlockMultiplayerProvider._send_and_wait_briefly("http://127.0.0.1:9/v1/matchmaking/ticket/" + TICKET, PackedStringArray())
	t.check(Time.get_ticks_msec() - started < 1500)
