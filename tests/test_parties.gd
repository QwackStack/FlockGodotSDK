extends RefCounted

## G31 — parties: create, join by invite code, leave, kick, hand over leadership,
## update and disband on `Flock.multiplayer_service`, and the one [FlockParty] a
## player holds, kept up to date by the background updates.
##
## [b]The answers are the server's own[/b], copied off the running backend on
## 2026-12-07 (`Qwacks/Libraries/Godot/parties/wire/`): a write answers the party
## without its members, the two reads add them in the order they joined.
##
## The routes go through the auth suite's route fake; the background updates
## through the live-updates suite's recording loop, answered through the real
## handler.

const AuthSuite := preload("res://tests/test_auth.gd")
const LiveSuite := preload("res://tests/test_live_updates.gd")

const LEADER := "01M8XS8KX6WS23TZF07DZ801SE"
const FRIEND := "01M8XS9M3R2D0B4AA7XJ1QKQ0P"
const THIRD := "01M8XSA1Q0F6WB0R5Y3H8N2KQT"
const PARTY := "01M8XSB7P1VJ3E2K9D4C6H0ZRA"

const ME := "/v1/party/me"
const JOIN := "/v1/party/join"
## The player's own search, read whenever a party is held (G33).
const SEARCH := "/v1/matchmaking/ticket/current"
## The player's current session: a resync looks for a seat the leader gave.
const CURRENT_SESSION := "/v1/multiplayer/sessions/current"
const NO_SEARCH := '{"detail":{"code":"matchmaking.ticket_not_found","message":"No matchmaking ticket found"}}'
const KICK := "/kick"
const TRANSFER := "/transfer"
const LEAVE := "/leave"
## PATCH and DELETE of one party share their path; each test sets only the one it sends.
const BY_ID := "/v1/party/" + PARTY
const CREATE := "/v1/party"


static func _enveloped(payload: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":' + payload + "}"


## A party as every write answers it.
static func _party(leader: String = LEADER, max_size: int = 4, settings: String = "{}") -> String:
	return ('{"id":"%s","game_id":"01M8XRZ2GAME00000000000000","leader_player_id":"%s","status":"active",'
		+ '"invite_code":"K7Q2XM","max_size":%d,"settings":%s,'
		+ '"created_at":"2026-12-07T10:00:00.000000Z","updated_at":"2026-12-07T10:00:00.000000Z"}') \
		% [PARTY, leader, max_size, settings]


## A party as the two reads answer it, with its members in the order they joined.
static func _detail(members: Array, leader: String = LEADER, max_size: int = 4, settings: String = "{}") -> String:
	var rows := PackedStringArray()
	for member in members:
		rows.append('{"player_id":"%s","game_version_id":"gv-1","joined_at":"2026-12-07T10:00:00.000000Z"}' % member)
	var party := _party(leader, max_size, settings)
	return party.substr(0, party.length() - 1) + ',"members":[' + ",".join(rows) + "]}"


static func _refusal(status: int, code: String, message: String) -> Dictionary:
	return {"status": status, "text": '{"detail":{"code":"%s","message":"%s"}}' % [code, message]}


static func _update(type: String, reason: String, party_id: String = PARTY) -> String:
	return _enveloped(('{"events":[{"id":"1796295905362-0","at":"2026-12-07T10:00:01.000000Z","type":"%s",'
		+ '"reason":"%s","party_id":"%s"}],"cursor":"1796295905362-0","resync":false}') % [type, reason, party_id])


## What a party raised.
class Heard extends RefCounted:
	var raised: Array[String] = []
	var reasons: Array[String] = []

	func watch(party: FlockParty) -> void:
		party.members_changed.connect(func() -> void: raised.append("members"))
		party.leader_changed.connect(func() -> void: raised.append("leader"))
		party.settings_changed.connect(func() -> void: raised.append("settings"))
		party.session_hosted.connect(func(session: FlockMultiplayerSession) -> void: raised.append("session_hosted:" + session.id))
		party.ended.connect(func(reason: String) -> void:
			raised.append("ended")
			reasons.append(reason))


func run(t) -> void:
	await _creating(t)
	await _joining_and_finding(t)
	await _hearing_changes(t)
	await _the_party_calls(t)
	await _endings(t)
	await _sign_in_changes(t)
	await _late_answers(t)
	await _the_client(t)


func _kit(t, player: String = LEADER, every: float = 10.0) -> Dictionary:
	var auth = AuthSuite.new()
	var http := AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "version-1")
	t.root.add_child(http)
	var events := FlockEvents.new()
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	session.adopt(auth._login_payload(player, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	var loop := LiveSuite.RecordingLoop.new(http, session, events)
	t.root.add_child(loop)
	var provider := FlockMultiplayerProvider.new(http, session, events, null, loop, every)
	return {"auth": auth, "http": http, "events": events, "session": session, "loop": loop, "provider": provider}


func _free(kit: Dictionary) -> void:
	(kit["loop"] as Node).queue_free()
	(kit["http"] as Node).queue_free()


## A kit holding a party of [param members] led by the first, found through get_my_party.
func _holding(t, members: Array = [LEADER, FRIEND], player: String = LEADER) -> Dictionary:
	var kit := _kit(t, player)
	kit["http"].routes = {ME: [{"text": _enveloped(_detail(members, members[0]))}]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_party())
	kit["party"] = result.value
	kit["heard"] = Heard.new()
	(kit["heard"] as Heard).watch(result.value)
	return kit


# ── Creating ─────────────────────────────────────────────────────────────────

func _creating(t) -> void:
	t.section("Parties: creating one")
	var kit := _kit(t)
	var http: AuthSuite.RouteFake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]

	t.test("create_party sends the size and leaves empty settings out")
	http.routes = {CREATE: [{"text": _enveloped(_party())}]}
	var result: FlockResult = await t.await_request(provider.create_party())
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[CREATE], '{"max_size":4}')

	t.test("the party is the player's own: they lead it and are its only member")
	var party: FlockParty = result.value
	t.equal(party.id, PARTY)
	t.equal(party.invite_code, "K7Q2XM")
	t.check(party.is_leader())
	t.equal(FlockParty._member_ids(party.members), PackedStringArray([LEADER]))
	t.check(not party.has_ended())

	t.test("holding a party starts hearing its changes")
	t.equal(loop._listener_count(), 1)
	t.check(loop._is_holding())

	t.test("get_my_party hands back the same object")
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER]))}]}
	var again: FlockResult = await t.await_request(provider.get_my_party())
	t.check(again.value == party, "one party object per player")
	t.equal(loop._listener_count(), 1, "and one listener")
	_free(kit)

	t.test("settings are sent when given")
	kit = _kit(t)
	kit["http"].routes = {CREATE: [{"text": _enveloped(_party(LEADER, 8, '{"mode":"duo"}'))}]}
	result = await t.await_request(kit["provider"].create_party(8, {"mode": "duo"}))
	t.equal(kit["http"].bodies[CREATE], '{"max_size":8,"settings":{"mode":"duo"}}')
	t.equal((result.value as FlockParty).settings, {"mode": "duo"})

	t.test("a size outside 2 to 64 is refused before anything is sent")
	for size in [1, 65]:
		var refused: FlockResult = await t.await_request(kit["provider"].create_party(size))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not refused.error.fix.is_empty(), "a refusal says how to fix it")
	t.equal(kit["http"].count(CREATE), 1)

	t.test("a player already in a party is refused by the server's own code, and nothing is held")
	_free(kit)
	kit = _kit(t)
	kit["http"].routes = {CREATE: [_refusal(409, "party.already_in_party", "You are already in a party for this game")]}
	result = await t.await_request(kit["provider"].create_party())
	t.equal(result.error_code(), FlockError.PARTY_ALREADY_IN_PARTY)
	t.check(kit["provider"]._party == null)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("creating needs a signed-in player")
	kit = _kit(t)
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	result = await t.await_request(kit["provider"].create_party())
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0)
	_free(kit)

	t.test("whole numbers in settings go out whole, as a game reading them back holds them")
	kit = _kit(t)
	# Most specific first: the fake answers the first key a path contains.
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER], LEADER, 4, '{"round":3}'))}],
		BY_ID: [{"text": _enveloped(_party(LEADER, 4, '{"round":3}'))}],
		CREATE: [{"text": _enveloped(_party(LEADER, 4, '{"round":2}'))}]}
	result = await t.await_request(kit["provider"].create_party(4, {"round": 2.0}))
	t.equal(kit["http"].bodies[CREATE], '{"max_size":4,"settings":{"round":2}}')
	var held_party: FlockParty = result.value
	await t.await_request(held_party.update(0, {"round": held_party.settings["round"] + 1}))
	t.equal(kit["http"].bodies[BY_ID], '{"settings":{"round":3}}')
	_free(kit)

	t.test("a create cancelled after it went out still holds the party the server made")
	kit = _kit(t)
	kit["http"].routes = {CREATE: [{"text": _enveloped(_party()), "held": true}]}
	var creating: FlockRequest = kit["provider"].create_party()
	await t.process_frame
	creating.cancel()
	kit["http"].release()
	await t.wait(0.1)
	t.equal(creating.result.error_code(), FlockError.CANCELLED, "the game was told it was cancelled")
	t.check(kit["provider"]._party != null and kit["provider"]._party.id == PARTY,
		"the player is in it on the server, so the SDK holds it: get_my_party() hands it back")
	t.equal(kit["loop"]._listener_count(), 1)
	_free(kit)


# ── Joining and finding ──────────────────────────────────────────────────────

func _joining_and_finding(t) -> void:
	t.section("Parties: joining by invite code, and finding the player's party")
	var kit := _kit(t, FRIEND)
	var http: AuthSuite.RouteFake = kit["http"]

	t.test("join_party sends the code without the spaces around it, letter case as typed, then reads the party with its members")
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}],
		JOIN: [{"text": _enveloped(_party())}], SEARCH: [{"status": 404, "text": NO_SEARCH}]}
	var result: FlockResult = await t.await_request(kit["provider"].join_party(" k7q2xm\n"))
	t.check(result.ok, str(result.error_code()))
	t.equal(JSON.parse_string(http.bodies[JOIN]), {"invite_code": "k7q2xm"},
		"a code pasted with a space or a line break still works; the server matches any letter case")
	# Then the player's search is read once, so a member follows a search the party already runs.
	t.equal(http.calls, [JOIN, ME, SEARCH] as Array[String])
	var party: FlockParty = result.value
	t.equal(FlockParty._member_ids(party.members), PackedStringArray([LEADER, FRIEND]))
	t.check(not party.is_leader())
	t.equal(kit["loop"]._listener_count(), 1)
	_free(kit)

	t.test("an empty invite code is refused before anything is sent")
	kit = _kit(t, FRIEND)
	result = await t.await_request(kit["provider"].join_party("  "))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0)

	t.test("a code no open party has is refused by its own code")
	kit["http"].routes = {JOIN: [_refusal(404, "party.invalid_invite_code", "Invite code is not valid")]}
	result = await t.await_request(kit["provider"].join_party("ZZZZZZ"))
	t.equal(result.error_code(), FlockError.PARTY_INVALID_INVITE_CODE)

	t.test("a full party is refused by its own code")
	kit["http"].routes = {JOIN: [_refusal(409, "party.full", "This party is full")]}
	result = await t.await_request(kit["provider"].join_party("K7Q2XM"))
	t.equal(result.error_code(), FlockError.PARTY_FULL)
	t.check(kit["provider"]._party == null)

	t.test("a party that ends as the player joins is not handed over")
	kit["http"].routes = {ME: [{"text": _enveloped("null")}], JOIN: [{"text": _enveloped(_party())}]}
	result = await t.await_request(kit["provider"].join_party("K7Q2XM"))
	t.equal(result.error_code(), FlockError.PARTY_NOT_FOUND)
	t.check(not result.error.fix.is_empty())
	_free(kit)

	t.test("a join cancelled after it went out still holds the party the player is in")
	kit = _kit(t, FRIEND)
	kit["http"].routes = {JOIN: [{"text": _enveloped(_party()), "held": true}],
		ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}]}
	var joining: FlockRequest = kit["provider"].join_party("K7Q2XM")
	await t.process_frame
	joining.cancel()
	kit["http"].release()
	await t.wait(0.1)
	t.equal(joining.result.error_code(), FlockError.CANCELLED)
	t.check(kit["provider"]._party != null, "the server put the player in it")
	t.equal(FlockParty._member_ids(kit["provider"]._party.members), PackedStringArray([LEADER, FRIEND]))
	_free(kit)

	t.test("a join whose reading failed says the join went through")
	kit = _kit(t, FRIEND)
	kit["http"].routes = {JOIN: [{"text": _enveloped(_party())}], ME: [{"status": 500, "text": ""}]}
	result = await t.await_request(kit["provider"].join_party("K7Q2XM"))
	t.check(not result.ok)
	t.check(result.error.fix.begins_with("The player is in the party: call get_my_party()"), result.error.fix)
	_free(kit)

	t.test("get_my_party answers null for a player in no party, and listens to nothing")
	kit = _kit(t)
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	result = await t.await_request(kit["provider"].get_my_party())
	t.check(result.ok and result.value == null)
	t.equal(kit["loop"]._listener_count(), 0)
	t.equal(kit["loop"].sent.size(), 0, "no held call for a player in no party")

	t.test("an answer naming no party fails the read instead of holding an empty party")
	kit["http"].routes = {ME: [{"text": _enveloped('{"invite_code":"K7Q2XM"}')}]}
	result = await t.await_request(kit["provider"].get_my_party())
	t.equal(result.error_code(), FlockError.INVALID_RESPONSE)
	t.check(kit["provider"]._party == null)
	_free(kit)


# ── Hearing changes ──────────────────────────────────────────────────────────

func _hearing_changes(t) -> void:
	t.section("Parties: hearing changes in the background")
	var kit := await _holding(t)
	var http: AuthSuite.RouteFake = kit["http"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]
	var heard: Heard = kit["heard"]
	var party: FlockParty = kit["party"]
	loop.answer(200, LiveSuite._FIRST)
	await t.process_frame
	http.calls.clear()

	t.test("another player joining reads the party again and raises members_changed alone")
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND, THIRD]))}]}
	loop.answer(200, _update("party.changed", "member_joined"))
	await t.wait(0.1)
	t.equal(http.calls, [ME] as Array[String])
	t.equal(FlockParty._member_ids(party.members), PackedStringArray([LEADER, FRIEND, THIRD]))
	t.equal(heard.raised, ["members"] as Array[String])

	t.test("a signal reaches the game with the party already up to date")
	var seen_size := [0]
	var watch := func() -> void: seen_size[0] = party.members.size()
	party.members_changed.connect(watch)
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}]}
	loop.answer(200, _update("party.changed", "member_left"))
	await t.wait(0.1)
	t.equal(seen_size[0], 2)
	party.members_changed.disconnect(watch)

	t.test("leadership moving raises leader_changed")
	heard.raised.clear()
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], FRIEND))}]}
	loop.answer(200, _update("party.changed", "leader_changed"))
	await t.wait(0.1)
	t.equal(heard.raised, ["leader"] as Array[String])
	t.check(not party.is_leader())

	t.test("the leader changing the size or settings raises settings_changed")
	heard.raised.clear()
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], FRIEND, 6, '{"map":"dunes"}'))}]}
	loop.answer(200, _update("party.changed", "settings_changed"))
	await t.wait(0.1)
	t.equal(heard.raised, ["settings"] as Array[String])
	t.equal(party.max_size, 6)
	t.equal(party.settings, {"map": "dunes"})

	t.test("a reading that changes nothing raises nothing")
	heard.raised.clear()
	loop.answer(200, LiveSuite._ONE_UPDATE.replace("01M8XS8KX6WS23TZF07DZ801SE", PARTY))
	await t.wait(0.1)
	t.equal(heard.raised.size(), 0)

	t.test("an update about another party is not read")
	http.calls.clear()
	loop.answer(200, _update("party.changed", "member_joined", "01M8XSOTHERPARTY0000000000"))
	await t.wait(0.1)
	t.equal(http.calls.size(), 0)

	t.test("a resync reads the party again, the player's search while none is held, and the seat a leader may have given")
	http.routes[SEARCH] = [{"status": 404, "text": NO_SEARCH}]
	http.routes[CURRENT_SESSION] = [_refusal(404, "multiplayer.session_not_found", "You are not seated in a live session")]
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	t.equal(http.calls, [ME, SEARCH, CURRENT_SESSION] as Array[String])

	t.test("updates arriving while a reading is out send one more reading, not one each")
	http.calls.clear()
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], FRIEND, 6, '{"map":"dunes"}')), "held": true}]}
	loop.answer(200, _update("party.changed", "member_joined"))
	loop.answer(200, _update("party.changed", "member_left"))
	loop.answer(200, _update("party.changed", "member_joined"))
	await t.process_frame
	t.equal(http.count(ME), 1, "one reading out at a time")
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], FRIEND, 6, '{"map":"dunes"}'))}]}
	http.release()
	await t.wait(0.1)
	t.equal(http.count(ME), 2, "and one more for what arrived meanwhile")
	_free(kit)


# ── The party's calls ────────────────────────────────────────────────────────

func _the_party_calls(t) -> void:
	t.section("Parties: the party's own calls")
	var kit := await _holding(t, [LEADER, FRIEND, THIRD])
	var http: AuthSuite.RouteFake = kit["http"]
	var party: FlockParty = kit["party"]
	var heard: Heard = kit["heard"]

	t.test("kick sends the player, reads the party again and completes with it")
	http.calls.clear()
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}], KICK: [{"text": _enveloped(_party())}]}
	var result: FlockResult = await t.await_request(party.kick(THIRD))
	t.check(result.ok and result.value == party)
	t.equal(JSON.parse_string(http.bodies[KICK]), {"player_id": THIRD})
	t.equal(http.calls, [KICK, ME] as Array[String])
	await t.process_frame
	t.equal(heard.raised, ["members"] as Array[String], "the signal comes from the reading, as another player's change would")

	t.test("make_leader hands leadership over and raises leader_changed")
	heard.raised.clear()
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], FRIEND))}],
		TRANSFER: [{"text": _enveloped(_party(FRIEND))}]}
	result = await t.await_request(party.make_leader(FRIEND))
	await t.process_frame
	t.equal(JSON.parse_string(http.bodies[TRANSFER]), {"player_id": FRIEND})
	t.equal(heard.raised, ["leader"] as Array[String])

	t.test("a call only the leader can make is refused by its own code once leadership moved")
	http.routes = {KICK: [_refusal(403, "party.not_party_leader", "Only the party leader can perform this action")]}
	result = await t.await_request(party.kick(FRIEND))
	t.equal(result.error_code(), FlockError.PARTY_NOT_PARTY_LEADER)
	t.check(not party.has_ended(), "a refusal keeps the party")

	t.test("the leader cannot be removed: refused by its own code")
	http.routes = {KICK: [_refusal(400, "party.cannot_kick_leader", "The leader cannot be kicked; leave or transfer leadership instead")]}
	result = await t.await_request(party.kick(FRIEND))
	t.equal(result.error_code(), FlockError.PARTY_CANNOT_KICK_LEADER)

	t.test("a player not in the party: refused by its own code")
	http.routes = {TRANSFER: [_refusal(404, "party.target_not_a_member", "That player is not a member of this party")]}
	result = await t.await_request(party.make_leader(THIRD))
	t.equal(result.error_code(), FlockError.PARTY_TARGET_NOT_A_MEMBER)

	t.test("kick and make_leader with no player id are refused before anything is sent")
	http.calls.clear()
	t.equal((await t.await_request(party.kick(""))).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal((await t.await_request(party.make_leader(""))).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0)
	_free(kit)

	t.test("update sends only what it changes: a size of 0 keeps the size")
	kit = await _holding(t)
	http = kit["http"]
	party = kit["party"]
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND], LEADER, 4, '{"map":"dunes"}'))}],
		BY_ID: [{"text": _enveloped(_party(LEADER, 4, '{"map":"dunes"}'))}]}
	result = await t.await_request(party.update(0, {"map": "dunes"}))
	t.check(result.ok)
	t.equal(JSON.parse_string(http.bodies[BY_ID]), {"settings": {"map": "dunes"}})
	t.equal(party.settings, {"map": "dunes"})

	t.test("update with nothing to change, a size out of range or settings of another type is refused unsent")
	http.calls.clear()
	t.equal((await t.await_request(party.update())).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal((await t.await_request(party.update(1))).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal((await t.await_request(party.update(0, "duo"))).error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0)

	t.test("settings JSON cannot carry are refused unsent, with a fix, by update and create_party")
	var vector_settings := {"spawn": Vector2(1, 2)}
	var refused: FlockResult = await t.await_request(party.update(0, vector_settings))
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not refused.error.fix.is_empty())
	refused = await t.await_request(kit["provider"].create_party(4, {"ratio": INF}))
	t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not refused.error.fix.is_empty())
	t.equal(http.calls.size(), 0, "nothing reaches the server as text")

	t.test("a size below the players in it is refused by the server's own code")
	http.routes = {BY_ID: [_refusal(400, "party.full", "Party size cannot be set below the current member count")]}
	t.equal((await t.await_request(party.update(2))).error_code(), FlockError.PARTY_FULL)

	t.test("a change that worked but whose reading failed still completes: the party is changed")
	http.routes = {BY_ID: [{"text": _enveloped(_party(LEADER, 5))}], ME: [{"status": 500, "text": ""}]}
	result = await t.await_request(party.update(5))
	t.check(result.ok)
	_free(kit)


# ── Endings ──────────────────────────────────────────────────────────────────

func _endings(t) -> void:
	t.section("Parties: how a party ends")

	t.test("leave ends the party as left, lets go of it and stops listening")
	var kit := await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["http"].routes = {LEAVE: [{"text": _enveloped(_party())}]}
	var party: FlockParty = kit["party"]
	var result: FlockResult = await t.await_request(party.leave())
	t.check(result.ok and result.value == party)
	t.equal(party.end_reason(), FlockParty.END_LEFT)
	t.check(kit["provider"]._party == null)
	t.equal(kit["loop"]._listener_count(), 0)
	await t.process_frame
	t.equal(kit["heard"].reasons, [FlockParty.END_LEFT] as Array[String])

	t.test("a call on an ended party is refused before anything is sent")
	kit["http"].calls.clear()
	result = await t.await_request(party.kick(LEADER))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.message.contains("left"), result.error.message)
	t.equal(kit["http"].calls.size(), 0)

	t.test("ended is raised once")
	await t.process_frame
	t.equal(kit["heard"].reasons.size(), 1)
	_free(kit)

	t.test("a leave the server answers 'not a member' counts as leaving")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["http"].routes = {LEAVE: [_refusal(404, "party.not_a_member", "You are not a member of this party")]}
	result = await t.await_request(kit["party"].leave())
	t.check(result.ok)
	t.equal(kit["party"].end_reason(), FlockParty.END_LEFT)
	_free(kit)

	t.test("a leave that failed any other way keeps the party")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["http"].routes = {LEAVE: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	result = await t.await_request(kit["party"].leave())
	t.check(not result.ok)
	t.check(not kit["party"].has_ended())
	t.equal(kit["loop"]._listener_count(), 1)
	_free(kit)

	t.test("disband ends the party as disbanded")
	kit = await _holding(t)
	kit["http"].routes = {BY_ID: [{"text": _enveloped(_party())}]}
	result = await t.await_request(kit["party"].disband())
	t.check(result.ok)
	t.equal(kit["party"].end_reason(), FlockParty.END_DISBANDED)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("being removed by the leader ends the party as kicked")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	kit["loop"].answer(200, _update("party.ended", "kicked"))
	await t.wait(0.1)
	t.equal(kit["heard"].reasons, [FlockParty.END_KICKED] as Array[String])
	t.equal(kit["loop"]._listener_count(), 0)

	t.test("rejoined after a kick, leaving from another device reads as removed, not kicked again")
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}], JOIN: [{"text": _enveloped(_party())}]}
	var rejoined: FlockParty = (await t.await_request(kit["provider"].join_party("K7Q2XM"))).value
	var heard_again := Heard.new()
	heard_again.watch(rejoined)
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	kit["provider"]._read_party_again()
	await t.wait(0.1)
	t.equal(heard_again.reasons, [FlockParty.END_REMOVED] as Array[String])
	_free(kit)

	t.test("the leader disbanding it ends the party as disbanded for the others")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	kit["loop"].answer(200, _update("party.ended", "disbanded"))
	await t.wait(0.1)
	t.equal(kit["heard"].reasons, [FlockParty.END_DISBANDED] as Array[String])
	_free(kit)

	t.test("a reading that finds the player out of the party, with no word why, ends it as removed")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	t.equal(kit["heard"].reasons, [FlockParty.END_REMOVED] as Array[String])
	_free(kit)

	t.test("a change the server answers 'party not found' ends the party and fails the call")
	kit = await _holding(t)
	kit["http"].routes = {KICK: [_refusal(404, "party.not_found", "Party not found")]}
	result = await t.await_request(kit["party"].kick(FRIEND))
	t.equal(result.error_code(), FlockError.PARTY_NOT_FOUND)
	t.equal(kit["party"].end_reason(), FlockParty.END_REMOVED)
	_free(kit)

	t.test("a leave in flight and a reading that finds the party gone end it once, as left")
	kit = await _holding(t, [LEADER, FRIEND], FRIEND)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	kit["http"].routes = {LEAVE: [{"text": _enveloped(_party()), "held": true}], ME: [{"text": _enveloped("null")}]}
	var leaving: FlockRequest = kit["party"].leave()
	kit["loop"].answer(200, _update("party.changed", "member_left"))
	await t.wait(0.1)
	t.equal(kit["party"].end_reason(), FlockParty.END_LEFT, "the reading ended it first, as this game's own leave")
	kit["http"].release()
	await t.await_request(leaving)
	await t.process_frame
	t.equal(kit["heard"].reasons, [FlockParty.END_LEFT] as Array[String])
	_free(kit)

	t.test("an ended party the game never kept still raises ended")
	# Held straight from an answer, so no request of the test's own keeps it.
	kit = _kit(t)
	var reasons: Array[String] = []
	var still_there: WeakRef = weakref(kit["provider"]._hold(JSON.parse_string(_detail([LEADER, FRIEND]))))
	(still_there.get_ref() as FlockParty).ended.connect(func(reason: String) -> void: reasons.append(reason))
	await t.process_frame
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	await t.process_frame
	await t.process_frame
	t.equal(reasons, [FlockParty.END_SIGNED_OUT] as Array[String], "the SDK let go of it; only the raise keeps it")
	t.check(still_there.get_ref() == null, "and lets go once the signal is out")
	_free(kit)


# ── Sign-in changes ──────────────────────────────────────────────────────────

func _sign_in_changes(t) -> void:
	t.section("Parties: a sign-in that ends")

	t.test("a sign-out ends the party as signed out, at once and with its signal")
	var kit := await _holding(t)
	var session: FlockSession = kit["session"]
	var party: FlockParty = kit["party"]
	session.forget_tokens_in_memory()
	t.equal(party.end_reason(), FlockParty.END_SIGNED_OUT, "read before the signal arrives")
	kit["events"]._raise(kit["events"].signed_out)
	await t.process_frame
	await t.process_frame
	t.equal(kit["heard"].reasons, [FlockParty.END_SIGNED_OUT] as Array[String])
	t.check(kit["provider"]._party == null)

	t.test("another player signing in finds no party of the first one's")
	session.adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].routes = {ME: [{"text": _enveloped("null")}]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_party())
	t.check(result.ok and result.value == null)

	t.test("an ended party's listener cannot attach to the next player's updates")
	# The loop's own check: an object made for one sign-in listening after the next.
	var id: int = kit["loop"]._listen(party._sign_in_number, func(_u: Dictionary) -> void: pass,
		func() -> void: pass, 10.0)
	t.equal(id, 0)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)


# ── Late answers ─────────────────────────────────────────────────────────────

func _late_answers(t) -> void:
	t.section("Parties: answers that land late")

	t.test("a create answered after the player signed out holds nothing")
	var kit := _kit(t)
	kit["http"].routes = {CREATE: [{"text": _enveloped(_party()), "held": true}]}
	var creating: FlockRequest = kit["provider"].create_party()
	await t.process_frame
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["http"].release()
	var result: FlockResult = await t.await_request(creating)
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(not result.error.fix.is_empty())
	t.check(kit["provider"]._party == null)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("a create answered after another player signed in says to read that player's party")
	kit = _kit(t)
	kit["http"].routes = {CREATE: [{"text": _enveloped(_party()), "held": true}]}
	creating = kit["provider"].create_party()
	await t.process_frame
	(kit["session"] as FlockSession).adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].release()
	result = await t.await_request(creating)
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(result.error.fix.contains("get_my_party()") and not result.error.fix.begins_with("Sign"), result.error.fix)

	t.test("a create answered after Flock was initialized again says to use the new client")
	kit["http"].routes = {CREATE: [{"text": _enveloped(_party()), "held": true}]}
	creating = kit["provider"].create_party()
	await t.process_frame
	kit["provider"]._stop()
	kit["http"].release()
	result = await t.await_request(creating)
	t.equal(result.error.fix, FlockSession.EARLIER_CLIENT_FIX)
	_free(kit)

	t.test("create's answer landing after a reading that already holds the party keeps that object")
	kit = _kit(t)
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND])), "held": true}],
		CREATE: [{"text": _enveloped(_party()), "held": true}]}
	var reading: FlockRequest = kit["provider"].get_my_party()
	await t.process_frame
	creating = kit["provider"].create_party()
	await t.process_frame
	kit["http"].release_oldest()
	var read_first: FlockResult = await t.await_request(reading)
	kit["http"].release_oldest()
	result = await t.await_request(creating)
	await t.process_frame
	t.check(result.value == read_first.value, "one object while it is the player's")
	t.check(not (read_first.value as FlockParty).has_ended(), "ended as %s" % (read_first.value as FlockParty).end_reason())
	t.equal(FlockParty._member_ids((result.value as FlockParty).members), PackedStringArray([LEADER, FRIEND]),
		"the reading's members are newer than create's answer")
	_free(kit)

	t.test("a reading sent before a disband refused as 'party not found' holds nothing when it lands")
	kit = await _holding(t)
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND])), "held": true}, {"text": _enveloped("null")}],
		BY_ID: [_refusal(404, "party.not_found", "Party not found")]}
	reading = kit["provider"].get_my_party()
	await t.process_frame
	result = await t.await_request((kit["party"] as FlockParty).disband())
	t.equal(result.error_code(), FlockError.PARTY_NOT_FOUND)
	kit["http"].release()
	var late: FlockResult = await t.await_request(reading)
	t.check(late.ok and late.value == null, "read again: the party is gone")
	t.check(kit["provider"]._party == null)
	_free(kit)

	t.test("a reading sent before a kick refused as 'party not found' holds nothing when it lands")
	kit = await _holding(t)
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND])), "held": true}, {"text": _enveloped("null")}],
		KICK: [_refusal(404, "party.not_found", "Party not found")]}
	reading = kit["provider"].get_my_party()
	await t.process_frame
	result = await t.await_request((kit["party"] as FlockParty).kick(FRIEND))
	t.equal(result.error_code(), FlockError.PARTY_NOT_FOUND)
	kit["http"].release()
	late = await t.await_request(reading)
	t.check(late.ok and late.value == null, "read again: the party is gone")
	t.check(kit["provider"]._party == null)
	_free(kit)

	t.test("a reading asked for between a sign-in change and its signal is not sent as the next player")
	kit = await _holding(t)
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	(kit["session"] as FlockSession).adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].calls.clear()
	kit["provider"]._read_party_again()
	await t.wait(0.1)
	t.equal(kit["http"].count(ME), 0)
	t.equal((kit["party"] as FlockParty).end_reason(), FlockParty.END_SIGNED_OUT)
	_free(kit)

	t.test("a 'no party' reading sent before create_party lands after it and ends nothing")
	kit = _kit(t)
	# The reading overtaken by the create is read again, and then answers the new party.
	kit["http"].routes = {ME: [{"text": _enveloped("null"), "held": true}, {"text": _enveloped(_detail([LEADER]))}],
		CREATE: [{"text": _enveloped(_party())}]}
	var finding: FlockRequest = kit["provider"].get_my_party()
	await t.process_frame
	result = await t.await_request(kit["provider"].create_party())
	var created: FlockParty = result.value
	kit["http"].release()
	var found: FlockResult = await t.await_request(finding)
	await t.process_frame
	t.check(not created.has_ended(), "ended as %s" % created.end_reason())
	t.check(found.value == created, "the reading taken over is read again and finds the new party")
	t.check(kit["provider"]._party == created)
	_free(kit)

	t.test("a reading sent before a change lands after it and changes nothing")
	kit = await _holding(t, [LEADER, FRIEND, THIRD])
	var http: AuthSuite.RouteFake = kit["http"]
	var party: FlockParty = kit["party"]
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	# A reading of the party as it was, held back.
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND, THIRD])), "held": true}]}
	kit["loop"].answer(200, _update("party.changed", "member_joined"))
	await t.process_frame
	# The kick and its own reading go through first.
	http.routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND]))}], KICK: [{"text": _enveloped(_party())}]}
	await t.await_request(party.kick(THIRD))
	t.equal(FlockParty._member_ids(party.members), PackedStringArray([LEADER, FRIEND]))
	http.release_oldest()
	await t.wait(0.1)
	t.equal(FlockParty._member_ids(party.members), PackedStringArray([LEADER, FRIEND]),
		"the older reading would put the removed player back")
	_free(kit)

	t.test("a reading answered after the sign-in ended raises nothing")
	kit = await _holding(t)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND, THIRD])), "held": true}]}
	kit["loop"].answer(200, _update("party.changed", "member_joined"))
	await t.process_frame
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["http"].release()
	await t.wait(0.1)
	t.check(not kit["heard"].raised.has("members"), str(kit["heard"].raised))
	_free(kit)

	t.test("a change answered after another player signed in reads nothing as that player")
	kit = await _holding(t, [LEADER, FRIEND, THIRD])
	kit["http"].routes = {KICK: [{"text": _enveloped(_party()), "held": true}],
		ME: [{"text": _enveloped(_detail([FRIEND]))}]}
	var kicking: FlockRequest = (kit["party"] as FlockParty).kick(THIRD)
	await t.process_frame
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	(kit["session"] as FlockSession).adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].calls.clear()
	kit["http"].release()
	result = await t.await_request(kicking)
	await t.wait(0.1)
	t.check(result.ok, "the kick happened")
	t.equal(kit["http"].count(ME), 0, "no reading goes out with the next player's token")
	_free(kit)

	t.test("a reading the next player's party asked for is sent when the last player's reading lands")
	kit = await _holding(t)
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([LEADER, FRIEND, THIRD])), "held": true}]}
	kit["loop"].answer(200, _update("party.changed", "member_joined"))
	await t.process_frame
	var session: FlockSession = kit["session"]
	session.forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	session.adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].routes = {ME: [{"text": _enveloped(_detail([FRIEND, THIRD], FRIEND))}],
		CREATE: [{"text": _enveloped(_party(FRIEND))}]}
	result = await t.await_request(kit["provider"].create_party())
	var next_party: FlockParty = result.value
	# The new party's first answer asks for a reading while the last player's is still out.
	kit["loop"].answer(200, LiveSuite._FIRST)
	await t.process_frame
	kit["http"].calls.clear()
	kit["http"].release()
	await t.wait(0.1)
	t.equal(kit["http"].count(ME), 1, "the reading asked for meanwhile")
	t.equal(FlockParty._member_ids(next_party.members), PackedStringArray([FRIEND, THIRD]))
	_free(kit)

	t.test("a leave answered after another party was made does not settle readings of the new one")
	kit = await _holding(t)
	var other := "01M8XSC0OTHERPARTY00000000"
	kit["http"].routes = {LEAVE: [{"text": _enveloped(_party()), "held": true}],
		ME: [{"text": _enveloped(_detail([LEADER, THIRD]).replace(PARTY, other)), "held": true}],
		CREATE: [{"text": _enveloped(_party().replace(PARTY, other))}]}
	var leaving: FlockRequest = (kit["party"] as FlockParty).leave()
	await t.process_frame
	var made: FlockResult = await t.await_request(kit["provider"].create_party())
	kit["provider"]._read_party_again()
	await t.process_frame
	kit["http"].release_oldest()   # the old party's leave
	await t.await_request(leaving)
	kit["http"].release_oldest()   # the new party's reading
	await t.wait(0.1)
	t.equal(FlockParty._member_ids((made.value as FlockParty).members), PackedStringArray([LEADER, THIRD]),
		"the new party's reading is taken")
	_free(kit)


# ── The client: re-initialize and a token store swap ─────────────────────────

func _the_client(t) -> void:
	t.section("Parties: the client")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config: FlockConfig = t.client_config()
	config.api_url = "http://127.0.0.1:9"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.multiplayer_read_again_seconds = 0.0
	client.initialize(config)

	t.test("the read-again setting reaches the provider; 0 never reads at intervals")
	t.equal(client.multiplayer_service._read_again_every_seconds, 0.0)

	t.test("re-initialize ends the old provider's party and lets go of the old loop's listener")
	client._session.adopt(AuthSuite.new()._login_payload(LEADER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	var old_provider: FlockMultiplayerProvider = client.multiplayer_service
	var old_loop: FlockLiveUpdates = client._live_updates
	var party := old_provider._hold(JSON.parse_string(_detail([LEADER, FRIEND])))
	t.equal(old_loop._listener_count(), 1)
	var heard := Heard.new()
	heard.watch(party)
	client.initialize(config)
	t.equal(party.end_reason(), FlockParty.END_SIGNED_OUT)
	t.equal(old_loop._listener_count(), 0)
	await t.process_frame
	await t.process_frame
	t.equal(heard.reasons, [FlockParty.END_SIGNED_OUT] as Array[String])

	t.test("a party call kept from before re-initialize is refused, not sent on the freed loop")
	var result: FlockResult = await t.await_request(party.leave())
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a token store swapped in ends the party of the session it replaced")
	client._session.adopt(AuthSuite.new()._login_payload(LEADER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	party = client.multiplayer_service._hold(JSON.parse_string(_detail([LEADER, FRIEND])))
	client.set_token_store(FlockTokenStore.new())
	t.equal(party.end_reason(), FlockParty.END_SIGNED_OUT)
	t.check(client.multiplayer_service._party == null)
	client.queue_free()
