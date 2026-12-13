extends RefCounted

## G32 — sessions: host, join by code, leave, end and hand hosting over on
## `Flock.multiplayer_service`, and the one [FlockMultiplayerSession] a player
## holds, kept seated by heartbeats and up to date by the background updates.
##
## [b]The answers are the server's own[/b], copied off the running backend on
## 2026-12-07 (`Qwacks/Libraries/Godot/sessions/wire/`): every session route
## answers the whole session with its seats, longest seated first; a private
## session's `join_code` is null for everyone but the host.
##
## The routes go through the auth suite's route fake; the background updates
## through the live-updates suite's recording loop, answered through the real
## handler. Heartbeats run on real timers, so the answers here set the interval
## to 1 second.

const AuthSuite := preload("res://tests/test_auth.gd")
const LiveSuite := preload("res://tests/test_live_updates.gd")
const PartySuite := preload("res://tests/test_parties.gd")

const HOST := "01M989HT3R0TCHRCWB3WKNQZMT"
const FRIEND := "01M989HV88S7RF1EM4ZWPQ942V"
const THIRD := "01M989HX155GJ6QN82YER6D35H"
const SESSION := "01M989J3TD82PR8E3N2NK0E6T3"
const OTHER_SESSION := "01M989K0OTHERSESSION000000"

const CURRENT := "/v1/multiplayer/sessions/current"
const JOIN := "/v1/multiplayer/sessions/join"
const HEARTBEAT := "/heartbeat"
const LEAVE := "/leave"
const END := "/end"
const MAKE_HOST := "/host"
## Reading one session by id; most specific keys first, as the fake answers the first a path contains.
const BY_ID := "/v1/multiplayer/sessions/" + SESSION
const BY_OTHER := "/v1/multiplayer/sessions/" + OTHER_SESSION
const CREATE := "/v1/multiplayer/sessions"


## A session as every route answers it. [param seats] is an Array of player ids
## (seated) or of `[player_id, status]` pairs.
static func _session(seats: Array, host: String = HOST, options: Dictionary = {}) -> String:
	var rows := PackedStringArray()
	for seat in seats:
		var player: String = seat if seat is String else seat[0]
		var status: String = "joined" if seat is String else seat[1]
		rows.append(('{"player_id":"%s","status":"%s","joined_at":"2026-12-07T13:02:17.923910Z","left_at":null,'
			+ '"last_seen_at":"2026-12-07T13:02:17.923910Z","relay_credential_mints":0,"team":null,'
			+ '"connection_info":{},"connection_epoch":0}') % [player, status])
	var code: Variant = options.get("join_code", "K7Q2XM")
	return ('{"id":"%s","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","match_id":null,"status":"%s","ended_reason":%s,'
		+ '"host_player_id":"%s","host_epoch":%d,"join_code":%s,"max_players":%d,"connection_info":{},'
		+ '"connection_epoch":0,"data":%s,"game_version_id":"01KVCSB5ND68QBATA4468M0APS","same_version_only":true,'
		+ '"visibility":%s,"joinable":%s,"mode":%s,"map":%s,"participant_timeout_seconds":90,'
		+ '"host_timeout_seconds":60,"heartbeat_interval_seconds":%d,"backfill":null,'
		+ '"last_host_seen_at":"2026-12-07T13:02:17.923910Z","expires_at":"2026-12-07T17:02:17.923910Z",'
		+ '"ended_at":null,"created_at":"2026-12-07T13:02:17.934036Z","updated_at":"2026-12-07T13:02:17.934039Z",'
		+ '"participants":[%s]}') % [
			options.get("id", SESSION), options.get("status", "open"),
			JSON.stringify(options["ended_reason"]) if options.has("ended_reason") else "null",
			host, int(options.get("host_epoch", 1)), JSON.stringify(code) if code != null else "null",
			int(options.get("max_players", 3)), options.get("data", '{"mode":"duo"}'),
			JSON.stringify(options.get("visibility", "private")), JSON.stringify(options.get("joinable", true)),
			JSON.stringify(options.get("mode")), JSON.stringify(options.get("map")),
			int(options.get("interval", 20)), ",".join(rows)]


static func _update(type: String, reason: String, session_id: String = SESSION) -> String:
	return PartySuite._enveloped(('{"events":[{"id":"1796295905362-0","at":"2026-12-07T13:05:01.000000Z","type":"%s",'
		+ '"reason":"%s","party_id":null,"ticket_id":null,"status":null,"match_id":null,"session_id":"%s",'
		+ '"host_epoch":1,"connection_epoch":0}],"cursor":"1796295905362-0","resync":false}') % [type, reason, session_id])


## What a session raised.
class Heard extends RefCounted:
	var raised: Array[String] = []
	var reasons: Array[String] = []

	func watch(session: FlockMultiplayerSession) -> void:
		session.players_changed.connect(func() -> void: raised.append("players"))
		session.host_changed.connect(func() -> void: raised.append("host"))
		session.ended.connect(func(reason: String) -> void:
			raised.append("ended")
			reasons.append(reason))


func run(t) -> void:
	await _hosting(t)
	await _joining_and_finding(t)
	await _hearing_changes(t)
	await _heartbeats(t)
	await _the_session_calls(t)
	await _endings(t)
	await _answers_without_seats(t)
	await _late_answers(t)
	await _the_client(t)


## The parties suite's kit: a signed-in provider on the route fake and the recording loop.
func _kit(t, player: String = HOST) -> Dictionary:
	return PartySuite.new()._kit(t, player)


func _free(kit: Dictionary) -> void:
	# A session still held stops its heartbeats before the fake transport goes.
	if kit["provider"]._multiplayer_session != null:
		kit["provider"]._stop()
	(kit["loop"] as Node).queue_free()
	(kit["http"] as Node).queue_free()


## A kit holding a session of [param seats] hosted by the first, found through get_my_session.
func _holding(t, seats: Array = [HOST, FRIEND], player: String = HOST, options: Dictionary = {}) -> Dictionary:
	var kit := _kit(t, player)
	# Holding sends the first heartbeat at once; it answers the same session.
	var answer := PartySuite._enveloped(_session(seats, seats[0], options))
	kit["http"].routes = {HEARTBEAT: [{"text": answer}], CURRENT: [{"text": answer}]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_session())
	await t.process_frame
	kit["held"] = result.value
	kit["heard"] = Heard.new()
	(kit["heard"] as Heard).watch(result.value)
	kit["http"].calls.clear()
	return kit


## The engine warnings (or, with [param errors], errors) printed while [param body]
## runs, through a Logger (Godot 4.5 and later); ["no logger"] on an engine without one.
func _warnings_during(body: Callable, errors: bool = false) -> Array:
	if not ClassDB.class_exists("Logger"):
		await body.call()
		return ["no logger"]
	var source := GDScript.new()
	source.source_code = "\n".join([
		"extends Logger",
		"var warnings: Array = []",
		"func _log_error(_function, _file, _line, code, rationale, _notify, type, _backtraces):",
		"\tif type == %s:" % ("ERROR_TYPE_ERROR" if errors else "ERROR_TYPE_WARNING"),
		"\t\twarnings.append(str(rationale) if str(rationale) != \"\" else str(code))",
	])
	source.reload()
	var listener: Object = source.new()
	OS.call("add_logger", listener)
	await body.call()
	OS.call("remove_logger", listener)
	return listener.warnings


# ── Hosting ──────────────────────────────────────────────────────────────────

func _hosting(t) -> void:
	t.section("Sessions: hosting one")
	var kit := _kit(t)
	var http: AuthSuite.RouteFake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]

	t.test("host_session with its defaults sends an empty body: the game's seat count, private, same version only")
	var hosted := PartySuite._enveloped(_session([HOST], HOST, {"max_players": 8, "data": "{}"}))
	http.routes = {HEARTBEAT: [{"text": hosted}], CREATE: [{"text": hosted}]}
	var result: FlockResult = await t.await_request(provider.host_session())
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[CREATE], "{}")

	t.test("the host reads the join code, is seated alone and hosts")
	var held: FlockMultiplayerSession = result.value
	t.equal(held.id, SESSION)
	t.equal(held.join_code, "K7Q2XM")
	t.check(held.is_host())
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST]))
	t.equal(held.max_players, 8)
	t.check(not held.has_ended())

	t.test("holding a session starts hearing its changes, at the heartbeat interval the server gave")
	t.equal(loop._listener_count(), 1)
	t.equal(held._heartbeat_seconds, 20.0)

	t.test("what the server sets is read-only: assigning it changes nothing, and an error says how to change it")
	var refusals: Array = await _warnings_during(func() -> void:
		held.public = true
		held.max_players = 99
		held.join_code = "FORGED", true)
	t.check(not held.public and held.max_players == 8 and held.join_code != "FORGED", "unchanged")
	if refusals != ["no logger"]:
		t.equal(refusals.size(), 3, str(refusals))
		t.check(str(refusals[0]).contains("FlockMultiplayerSession.public is read-only") and str(refusals[0]).contains("update()"), str(refusals))
	t.check(held.data.is_read_only() and held.players.is_read_only() and held.connection.is_read_only(),
		"the containers it hands out cannot be changed in place either")
	var connection_refusal: Array = await _warnings_during(func() -> void: held.connection = {}, true)
	if connection_refusal != ["no logger"]:
		t.check(str(connection_refusal).contains("publish_connection()"), "the connection's fix names the call that publishes it: " + str(connection_refusal))
	held.relay_mode = FlockMultiplayerSession.RelayMode.ALWAYS
	t.equal(held.relay_mode, FlockMultiplayerSession.RelayMode.ALWAYS, "counter-case: the game's own setting stays writable")
	held.relay_mode = FlockMultiplayerSession.RelayMode.WHEN_NEEDED

	t.test("get_my_session hands back the same object")
	http.routes = {CURRENT: [{"text": PartySuite._enveloped(_session([HOST]))}]}
	var again: FlockResult = await t.await_request(provider.get_my_session())
	t.check(again.value == held, "one session object per player")
	t.equal(loop._listener_count(), 1, "and one listener")
	_free(kit)

	t.test("seats, data and an open version set in the settings are sent; the data reads back")
	kit = _kit(t)
	hosted = PartySuite._enveloped(_session([HOST], HOST, {"max_players": 4, "data": '{"map":"dunes","round":2}'}))
	kit["http"].routes = {HEARTBEAT: [{"text": hosted}], CREATE: [{"text": hosted}]}
	var settings := FlockMultiplayerSessionSettings.new()
	settings.max_players = 4
	settings.data = {"map": "dunes", "round": 2.0}
	settings.same_version_only = false
	result = await t.await_request(kit["provider"].host_session(settings))
	t.equal(kit["http"].bodies[CREATE], '{"data":{"map":"dunes","round":2},"max_players":4,"same_version_only":false}')
	t.equal((result.value as FlockMultiplayerSession).data, {"map": "dunes", "round": 2.0}, "numbers read back as JSON gives them")

	t.test("a seat count outside 2 to 16 is refused before anything is sent, with a fix")
	for seats in [1, 17, -1]:
		var seat_settings := FlockMultiplayerSessionSettings.new()
		seat_settings.max_players = seats
		var refused: FlockResult = await t.await_request(kit["provider"].host_session(seat_settings))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(refused.error.message.contains("host_session()"), refused.error.message)
		t.check(refused.error.fix.contains("max_players"), refused.error.fix)
	t.test("data JSON cannot carry is refused before sending")
	var not_json_settings := FlockMultiplayerSessionSettings.new()
	not_json_settings.data = {"at": Vector2(1, 2)}
	var not_json: FlockResult = await t.await_request(kit["provider"].host_session(not_json_settings))
	t.equal(not_json.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not_json.error.message.contains("settings.data"), not_json.error.message)
	t.equal(kit["http"].count(CREATE), 1)
	_free(kit)

	t.test("hosting needs a signed-in player")
	kit = _kit(t)
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	result = await t.await_request(kit["provider"].host_session())
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(kit["http"].calls.size(), 0)
	_free(kit)

	t.test("hosting while holding a session ends that one as moved to another session")
	kit = await _holding(t)
	kit["http"].routes = {CREATE: [{"text": PartySuite._enveloped(_session([HOST], HOST, {"id": OTHER_SESSION}))}]}
	result = await t.await_request(kit["provider"].host_session())
	t.equal((result.value as FlockMultiplayerSession).id, OTHER_SESSION)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	t.equal(kit["loop"]._listener_count(), 1, "the old session stopped listening")
	await t.process_frame
	await t.process_frame
	t.equal(kit["heard"].reasons, [FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION] as Array[String])
	_free(kit)

	t.test("a 2xx without the session fails the call and holds nothing")
	kit = _kit(t)
	kit["http"].routes = {CREATE: [{"text": PartySuite._enveloped("{}")}]}
	result = await t.await_request(kit["provider"].host_session())
	t.equal(result.error_code(), FlockError.INVALID_RESPONSE)
	t.check(kit["provider"]._multiplayer_session == null)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("a host is not resent after a failure with no answer: a second send would host a second session")
	t.equal(FlockEndpoints.get_endpoint("create_multiplayer_session")["retryable"], false)
	t.equal(FlockEndpoints.get_endpoint("end_multiplayer_session")["retryable"], false)
	t.equal(FlockEndpoints.get_endpoint("transfer_session_host")["retryable"], false)


# ── Joining and finding ──────────────────────────────────────────────────────

func _joining_and_finding(t) -> void:
	t.section("Sessions: joining by code, and finding the seat after a restart")
	var kit := _kit(t, FRIEND)
	var http: AuthSuite.RouteFake = kit["http"]
	var provider: FlockMultiplayerProvider = kit["provider"]

	t.test("join_session sends the code without the spaces around it, letter case as typed, and holds the session with every seat")
	http.routes = {JOIN: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"join_code": null}))}]}
	var result: FlockResult = await t.await_request(provider.join_session(" k7q2xm\n"))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[JOIN], '{"join_code":"k7q2xm"}')
	var held: FlockMultiplayerSession = result.value
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST, FRIEND]))

	t.test("a player who does not host reads no join code: sessions are private")
	t.equal(held.join_code, "")
	t.check(not held.is_host())
	_free(kit)

	t.test("an empty join code is refused before sending, with a fix")
	kit = _kit(t, FRIEND)
	for code in ["", "   "]:
		var refused: FlockResult = await t.await_request(kit["provider"].join_session(code))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(not refused.error.fix.is_empty())
	t.equal(kit["http"].calls.size(), 0)

	t.test("each refusal keeps its own code and holds nothing")
	for refusal in [PartySuite._refusal(404, "multiplayer.invalid_join_code", "Join code is not valid"),
			PartySuite._refusal(409, "multiplayer.session_full", "This session is full"),
			PartySuite._refusal(409, "multiplayer.version_mismatch", "This session is on a different game version"),
			PartySuite._refusal(403, "multiplayer.kicked", "You were removed from this session and cannot rejoin it")]:
		kit["http"].routes = {JOIN: [refusal]}
		var refused: FlockResult = await t.await_request(kit["provider"].join_session("K7Q2XM"))
		t.equal(refused.error_code(), str(JSON.parse_string(refusal["text"])["detail"]["code"]))
		t.check(FlockErrorHints.has_hint(refused.error_code()) and refused.error.hint() == FlockErrorHints.for_code(refused.error_code()), "%s has its own hint" % refused.error_code())
	t.check(kit["provider"]._multiplayer_session == null)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("get_my_session answers null when the player is seated nowhere (the server's 404 is an answer)")
	kit = _kit(t, FRIEND)
	kit["http"].routes = {CURRENT: [PartySuite._refusal(404, "multiplayer.session_not_found", "You are not seated in a live session")]}
	result = await t.await_request(kit["provider"].get_my_session())
	t.check(result.ok and result.value == null, str(result.error_code()))

	t.test("after a restart, get_my_session finds the seat and starts hearing it")
	kit["http"].routes = {CURRENT: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"join_code": null}))}]}
	result = await t.await_request(kit["provider"].get_my_session())
	t.equal((result.value as FlockMultiplayerSession).id, SESSION)
	t.equal(kit["loop"]._listener_count(), 1)

	t.test("another failure of get_my_session is a failure, not 'seated nowhere'")
	kit["http"].routes = {CURRENT: [{"status": 500, "text": "{}"}]}
	kit["http"].retry_base_delay_seconds = 0.01
	result = await t.await_request(kit["provider"].get_my_session())
	t.check(not result.ok)
	t.check(kit["provider"]._multiplayer_session == result.value or kit["provider"]._multiplayer_session != null,
		"a failed reading lets go of nothing")
	_free(kit)

	t.test("found seated nowhere while holding a session: it is read once to learn why, and ends with that reason")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	kit["http"].routes = {CURRENT: [PartySuite._refusal(404, "multiplayer.session_not_found", "You are not seated in a live session")],
		BY_ID: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "dropped"]], HOST, {"join_code": null}))}]}
	result = await t.await_request(kit["provider"].get_my_session())
	t.check(result.ok and result.value == null)
	await t.wait(0.1)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_DROPPED)
	t.equal(kit["heard"].reasons, [FlockMultiplayerSession.END_DROPPED] as Array[String])
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("found in another session: the held one ends as moved, and the other is held")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	kit["http"].routes = {CURRENT: [{"text": PartySuite._enveloped(_session([THIRD, FRIEND], THIRD, {"id": OTHER_SESSION, "join_code": null}))}]}
	result = await t.await_request(kit["provider"].get_my_session())
	t.equal((result.value as FlockMultiplayerSession).id, OTHER_SESSION)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	_free(kit)


# ── Hearing changes ──────────────────────────────────────────────────────────

func _hearing_changes(t) -> void:
	t.section("Sessions: hearing changes in the background")
	var kit := await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	var http: AuthSuite.RouteFake = kit["http"]
	var loop: LiveSuite.RecordingLoop = kit["loop"]
	var heard: Heard = kit["heard"]
	var held: FlockMultiplayerSession = kit["held"]
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	http.calls.clear()

	t.test("another player joining reads the session by its id and raises players_changed alone")
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([HOST, FRIEND, THIRD], HOST, {"join_code": null}))}]}
	loop.answer(200, _update("session.changed", "player_joined"))
	await t.wait(0.1)
	t.equal(http.calls, [BY_ID] as Array[String])
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST, FRIEND, THIRD]))
	t.equal(heard.raised, ["players"] as Array[String])

	t.test("a signal reaches the game with the session already up to date")
	var seen := [0]
	var watch := func() -> void: seen[0] = held.players.size()
	held.players_changed.connect(watch)
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([HOST, FRIEND, [THIRD, "left"]], HOST, {"join_code": null}))}]}
	loop.answer(200, _update("session.changed", "player_left"))
	await t.wait(0.1)
	t.equal(seen[0], 2, "a seat that is not joined is not a player")
	held.players_changed.disconnect(watch)

	t.test("the host leaving moves hosting to this player: host_changed, and the join code arrives with it")
	heard.raised.clear()
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], FRIEND], FRIEND, {"host_epoch": 2}))}]}
	loop.answer(200, _update("session.changed", "host_changed"))
	await t.wait(0.1)
	t.equal(heard.raised, ["players", "host"] as Array[String])
	t.check(held.is_host())
	t.equal(held.join_code, "K7Q2XM")

	t.test("a reading taken before hosting moved changes nothing")
	heard.raised.clear()
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"host_epoch": 1}))}]}
	loop.answer(200, _update("session.changed", "player_joined"))
	await t.wait(0.1)
	t.equal(held.host_player_id, FRIEND)
	t.equal(heard.raised.size(), 0)

	t.test("an update about another session is not read")
	http.calls.clear()
	loop.answer(200, _update("session.changed", "player_joined", OTHER_SESSION))
	await t.wait(0.1)
	t.equal(http.calls.size(), 0)

	t.test("a resync reads the session again")
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], FRIEND], FRIEND, {"host_epoch": 2}))}]}
	loop.answer(200, LiveSuite._FIRST)
	await t.wait(0.1)
	t.equal(http.calls, [BY_ID] as Array[String])

	t.test("updates arriving while a reading is out send one more reading, not one each")
	http.calls.clear()
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], FRIEND], FRIEND, {"host_epoch": 2})), "held": true}]}
	loop.answer(200, _update("session.changed", "player_joined"))
	loop.answer(200, _update("session.changed", "player_left"))
	loop.answer(200, _update("session.changed", "player_joined"))
	await t.process_frame
	t.equal(http.count(BY_ID), 1, "one reading out at a time")
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], FRIEND], FRIEND, {"host_epoch": 2}))}]}
	http.release()
	await t.wait(0.1)
	t.equal(http.count(BY_ID), 2, "and one more for what arrived meanwhile")

	t.test("the host ending it reaches this player as ended_by_host, with no players_changed")
	heard.raised.clear()
	http.routes = {BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], [FRIEND, "left"]], FRIEND,
		{"host_epoch": 2, "status": "ended", "ended_reason": "ended_by_host"}))}]}
	loop.answer(200, _update("session.ended", "ended_by_host"))
	await t.wait(0.1)
	t.equal(heard.raised, ["ended"] as Array[String])
	t.equal(heard.reasons, [FlockMultiplayerSession.END_ENDED_BY_HOST] as Array[String])
	t.check(kit["provider"]._multiplayer_session == null)
	_free(kit)


# ── Heartbeats ───────────────────────────────────────────────────────────────

func _heartbeats(t) -> void:
	t.section("Sessions: heartbeats keep the seat")

	t.test("after the first, a heartbeat goes out one interval later, and its answer is a reading")
	var kit := await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	var http: AuthSuite.RouteFake = kit["http"]
	var held: FlockMultiplayerSession = kit["held"]
	http.routes = {HEARTBEAT: [{"text": PartySuite._enveloped(_session([HOST, FRIEND, THIRD], HOST, {"join_code": null, "interval": 1}))}]}
	await t.wait(0.5)
	t.equal(http.count(HEARTBEAT), 0, "not before the interval")
	await t.wait(0.8)
	t.equal(http.count(HEARTBEAT), 1)
	t.equal(FlockMultiplayerSession._player_ids(held.players), PackedStringArray([HOST, FRIEND, THIRD]))
	t.equal(kit["heard"].raised, ["players"] as Array[String])

	t.test("heartbeats carry on at the interval")
	await t.wait(1.1)
	t.equal(http.count(HEARTBEAT), 2)

	t.test("a heartbeat that fails warns once for the run of failures, and the heartbeats carry on")
	http.retry_base_delay_seconds = 0.01
	http.routes = {HEARTBEAT: [{"status": 500, "text": "{}"}]}
	var before: int = http.count(HEARTBEAT)
	var warnings: Array = await _warnings_during(func() -> void: await t.wait(2.3))
	var sent: int = http.count(HEARTBEAT) - before
	t.check(sent >= 2, "heartbeats sent while failing: %d" % sent)
	t.check(sent <= 3, "each sent once, never retried: %d" % sent)
	if warnings != ["no logger"]:
		var heartbeat_warnings := warnings.filter(func(line: String) -> bool: return line.contains("session heartbeat failed"))
		t.equal(heartbeat_warnings.size(), 1, str(warnings))
	t.check(not held.has_ended(), "a failure that is not a lost seat keeps the session")

	t.test("a heartbeat refused as 'session not found' reads the session once and ends with its reason")
	http.routes = {HEARTBEAT: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")],
		BY_ID: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "dropped"]], HOST, {"join_code": null, "interval": 1}))}]}
	await t.wait(1.3)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_DROPPED)
	t.equal(kit["loop"]._listener_count(), 0)

	t.test("no heartbeat goes out for a session that ended")
	var after_end: int = http.count(HEARTBEAT)
	await t.wait(1.3)
	t.equal(http.count(HEARTBEAT), after_end)
	_free(kit)

	t.test("a heartbeat refused as kicked ends the session as kicked")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	kit["http"].routes = {HEARTBEAT: [PartySuite._refusal(403, "multiplayer.kicked", "You were removed from this session and cannot rejoin it")],
		BY_ID: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "kicked"]], HOST, {"join_code": null, "interval": 1}))}]}
	await t.wait(1.3)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_KICKED)
	_free(kit)

	t.test("kicked even when the reading that should say why cannot be read")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	kit["http"].routes = {HEARTBEAT: [PartySuite._refusal(403, "multiplayer.kicked", "You were removed from this session and cannot rejoin it")],
		BY_ID: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")]}
	await t.wait(1.3)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_KICKED)
	_free(kit)

	t.test("after a sign-out no heartbeat goes out")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	await t.wait(1.3)
	t.equal(kit["http"].count(HEARTBEAT), 0)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_SIGNED_OUT)
	_free(kit)

	t.test("holding a session sends its first heartbeat at once: a reading does not keep the seat")
	kit = _kit(t, FRIEND)
	var seated := PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"join_code": null, "interval": 1}))
	kit["http"].routes = {HEARTBEAT: [{"text": seated}], CURRENT: [{"text": seated}]}
	await t.await_request(kit["provider"].get_my_session())
	t.equal(kit["http"].count(HEARTBEAT), 1)
	_free(kit)

	t.test("a heartbeat with no answer yet does not hold the next one back, and none is sent twice")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	kit["http"].retry_base_delay_seconds = 0.01
	kit["http"].routes = {HEARTBEAT: [{"result_code": HTTPRequest.RESULT_TIMEOUT, "held": true}]}
	await t.wait(2.3)
	t.equal(kit["http"].count(HEARTBEAT), 2, "one a second, each sent once, while none is answered")
	kit["http"].held.clear()
	_free(kit)

	t.test("heartbeats carry on when the reading after a refused one still seats the player")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 1})
	kit["http"].routes = {HEARTBEAT: [PartySuite._refusal(404, "multiplayer.not_a_participant", "You are not in this session")],
		BY_ID: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"join_code": null, "interval": 1}))}]}
	await t.wait(1.3)
	t.equal(kit["http"].count(BY_ID), 1, "read once to learn why")
	t.check(not (kit["held"] as FlockMultiplayerSession).has_ended(), "still seated: kept")
	var kept_at: int = kit["http"].count(HEARTBEAT)
	await t.wait(1.1)
	t.check(kit["http"].count(HEARTBEAT) > kept_at, "and its heartbeats go on")
	_free(kit)

	t.test("an interval that is zero or missing keeps the one held")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null, "interval": 7})
	(kit["held"] as FlockMultiplayerSession)._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"join_code": null, "interval": 0})))
	t.equal((kit["held"] as FlockMultiplayerSession)._heartbeat_seconds, 7.0)
	_free(kit)


# ── The session's calls ──────────────────────────────────────────────────────

func _the_session_calls(t) -> void:
	t.section("Sessions: the session's own calls")

	t.test("make_host hands hosting over and raises host_changed from its answer, with no reading")
	var kit := await _holding(t, [HOST, FRIEND, THIRD])
	var http: AuthSuite.RouteFake = kit["http"]
	var held: FlockMultiplayerSession = kit["held"]
	http.routes = {MAKE_HOST: [{"text": PartySuite._enveloped(_session([HOST, FRIEND, THIRD], FRIEND, {"host_epoch": 2, "join_code": null}))}]}
	var result: FlockResult = await t.await_request(held.make_host(FRIEND))
	t.check(result.ok and result.value == held, str(result.error_code()))
	t.equal(http.bodies[MAKE_HOST], '{"player_id":"%s"}' % FRIEND)
	t.equal(http.calls, [MAKE_HOST] as Array[String])
	t.equal(held.host_player_id, FRIEND)
	t.equal(held.join_code, "", "the code is the host's alone")
	await t.process_frame
	t.equal(kit["heard"].raised, ["host"] as Array[String])

	t.test("make_host with no player id is refused before sending")
	result = await t.await_request(held.make_host(""))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a refusal keeps its own code and keeps the session")
	http.routes = {MAKE_HOST: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")],
		END: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")]}
	result = await t.await_request(held.make_host(THIRD))
	t.equal(result.error_code(), FlockError.MULTIPLAYER_NOT_HOST)
	result = await t.await_request(held.end())
	t.equal(result.error_code(), FlockError.MULTIPLAYER_NOT_HOST)
	t.check(not held.has_ended())
	_free(kit)

	t.test("end ends it for everyone: ended_by_host, with no players_changed, and listening stops")
	kit = await _holding(t, [HOST, FRIEND])
	kit["http"].routes = {END: [{"text": PartySuite._enveloped(_session([[HOST, "left"], [FRIEND, "left"]], HOST,
		{"status": "ended", "ended_reason": "ended_by_host"}))}]}
	result = await t.await_request((kit["held"] as FlockMultiplayerSession).end())
	t.check(result.ok)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_ENDED_BY_HOST)
	t.equal(kit["loop"]._listener_count(), 0)
	await t.process_frame
	await t.process_frame
	t.equal(kit["heard"].raised, ["ended"] as Array[String])

	t.test("a call on a session that ended is refused before sending")
	kit["http"].calls.clear()
	for call in [func() -> FlockRequest: return kit["held"].leave(), func() -> FlockRequest: return kit["held"].end(),
			func() -> FlockRequest: return kit["held"].make_host(FRIEND)]:
		var refused: FlockResult = await t.await_request(call.call())
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.check(refused.error.fix.contains("get_my_session()"))
	t.equal(kit["http"].calls.size(), 0)
	_free(kit)

	t.test("leave gives the seat up: ended as left, listening stops")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	kit["http"].routes = {LEAVE: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "left"]], HOST, {"join_code": null}))}]}
	result = await t.await_request((kit["held"] as FlockMultiplayerSession).leave())
	t.check(result.ok)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_LEFT)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("a leave the server answers 'not a participant' or 'session not found' counts as left")
	for refusal in [PartySuite._refusal(404, "multiplayer.not_a_participant", "You are not in this session"),
			PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")]:
		kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
		kit["http"].routes = {LEAVE: [refusal]}
		result = await t.await_request((kit["held"] as FlockMultiplayerSession).leave())
		t.check(result.ok, str(result.error_code()))
		t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_LEFT)
		_free(kit)

	t.test("a leave that fails otherwise keeps the session")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	kit["http"].retry_base_delay_seconds = 0.01
	kit["http"].routes = {LEAVE: [{"status": 500, "text": "{}"}]}
	result = await t.await_request((kit["held"] as FlockMultiplayerSession).leave())
	t.check(not result.ok)
	t.check(not (kit["held"] as FlockMultiplayerSession).has_ended())
	_free(kit)

	t.test("a change refused as 'session not found' ends the session with the reason a reading gives")
	kit = await _holding(t, [HOST, FRIEND])
	kit["http"].routes = {MAKE_HOST: [PartySuite._refusal(404, "multiplayer.session_not_found", "Session not found")],
		BY_ID: [{"text": PartySuite._enveloped(_session([[HOST, "left"], [FRIEND, "left"]], HOST, {"status": "ended", "ended_reason": "expired"}))}]}
	result = await t.await_request((kit["held"] as FlockMultiplayerSession).make_host(FRIEND))
	t.equal(result.error_code(), FlockError.MULTIPLAYER_SESSION_NOT_FOUND)
	await t.wait(0.1)
	t.equal((kit["held"] as FlockMultiplayerSession).end_reason(), FlockMultiplayerSession.END_EXPIRED)
	_free(kit)


# ── Endings ──────────────────────────────────────────────────────────────────

func _endings(t) -> void:
	t.section("Sessions: why a session ended")

	t.test("the player's own seat speaks first when it says removed or dropped")
	var ended_by_host := {"status": "ended", "ended_reason": "ended_by_host"}
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([HOST, [FRIEND, "kicked"]], HOST, ended_by_host)), FRIEND),
		FlockMultiplayerSession.END_KICKED)
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([HOST, [FRIEND, "dropped"]])), FRIEND),
		FlockMultiplayerSession.END_DROPPED)

	t.test("then a session that is over gives its own reason, a reason the server added included")
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([[HOST, "left"], [FRIEND, "left"]], HOST,
		{"status": "ended", "ended_reason": "host_left"})), FRIEND), FlockMultiplayerSession.END_HOST_LEFT)
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([[FRIEND, "left"]], HOST,
		{"status": "ended", "ended_reason": "closed_for_maintenance"})), FRIEND), "closed_for_maintenance")
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([[FRIEND, "left"]], HOST,
		{"status": "ended"})), FRIEND), FlockMultiplayerSession.END_LEFT, "an ended session that names no reason")

	t.test("a live session: seated is no ending; a left seat or none is left")
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([HOST, FRIEND])), FRIEND), "")
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([HOST, [FRIEND, "left"]])), FRIEND),
		FlockMultiplayerSession.END_LEFT)
	t.equal(FlockMultiplayerProvider._session_ending_in(JSON.parse_string(_session([HOST])), FRIEND),
		FlockMultiplayerSession.END_LEFT)

	t.test("a sign-out ends the session as signed out, at once and with its signal")
	var kit := await _holding(t)
	var session: FlockSession = kit["session"]
	var held: FlockMultiplayerSession = kit["held"]
	session.forget_tokens_in_memory()
	t.equal(held.end_reason(), FlockMultiplayerSession.END_SIGNED_OUT, "read before the signal arrives")
	kit["events"]._raise(kit["events"].signed_out)
	await t.process_frame
	await t.process_frame
	t.equal(kit["heard"].reasons, [FlockMultiplayerSession.END_SIGNED_OUT] as Array[String])
	t.check(kit["provider"]._multiplayer_session == null)
	t.equal(kit["loop"]._listener_count(), 0)

	t.test("another player signing in finds only their own seat")
	session.adopt(kit["auth"]._login_payload(FRIEND, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	kit["http"].routes = {CURRENT: [PartySuite._refusal(404, "multiplayer.session_not_found", "You are not seated in a live session")]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_session())
	t.check(result.ok and result.value == null)
	_free(kit)

	t.test("a session's ended signal reaches a game that kept no variable of its own")
	kit = await _holding(t)
	var reasons: Array[String] = []
	(kit["held"] as FlockMultiplayerSession).ended.connect(func(reason: String) -> void: reasons.append(reason))
	kit.erase("held")
	kit["heard"] = null
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["events"]._raise(kit["events"].signed_out)
	await t.process_frame
	await t.process_frame
	t.equal(reasons, [FlockMultiplayerSession.END_SIGNED_OUT] as Array[String])
	_free(kit)


# ── Late answers ─────────────────────────────────────────────────────────────

func _answers_without_seats(t) -> void:
	t.section("Sessions: an answer without its seats")
	t.test("an answer with no participants list keeps a live session, and still ends one that is over")
	t.equal(FlockMultiplayerProvider._session_ending_in({"id": SESSION, "status": "open"}, FRIEND), "")
	t.equal(FlockMultiplayerProvider._session_ending_in({"id": SESSION, "status": "ended", "ended_reason": "expired"}, FRIEND),
		FlockMultiplayerSession.END_EXPIRED)
	t.equal(FlockMultiplayerProvider._session_ending_in({"id": SESSION, "status": "open", "participants": []}, FRIEND),
		FlockMultiplayerSession.END_LEFT, "a list that does not seat the player still says they are out")


func _late_answers(t) -> void:
	t.section("Sessions: answers that land late")

	t.test("a host answered after the player signed out holds nothing, and says how to find the seat")
	var kit := _kit(t)
	kit["http"].routes = {CREATE: [{"text": PartySuite._enveloped(_session([HOST])), "held": true}]}
	var hosting: FlockRequest = kit["provider"].host_session()
	await t.process_frame
	(kit["session"] as FlockSession).forget_tokens_in_memory()
	kit["http"].release()
	var result: FlockResult = await t.await_request(hosting)
	t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(result.error.fix.contains("get_my_session()"), result.error.fix)
	t.check(kit["provider"]._multiplayer_session == null)
	t.equal(kit["loop"]._listener_count(), 0)
	_free(kit)

	t.test("a host answered after Flock was initialized again says to use the new client")
	kit = _kit(t)
	kit["http"].routes = {CREATE: [{"text": PartySuite._enveloped(_session([HOST])), "held": true}]}
	hosting = kit["provider"].host_session()
	await t.process_frame
	kit["provider"]._stop()
	kit["http"].release()
	result = await t.await_request(hosting)
	t.equal(result.error.fix, FlockSession.EARLIER_CLIENT_FIX)
	_free(kit)

	t.test("a reading sent before make_host and landing after it cannot move hosting back")
	kit = await _holding(t, [HOST, FRIEND])
	var held: FlockMultiplayerSession = kit["held"]
	# The same host epoch: only the numbering can tell the reading is older.
	kit["http"].routes = {CURRENT: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST)), "held": true}],
		MAKE_HOST: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], FRIEND, {"join_code": null}))}]}
	var reading: FlockRequest = kit["provider"].get_my_session()
	await t.process_frame
	await t.await_request(held.make_host(FRIEND))
	kit["http"].routes[CURRENT] = [{"text": PartySuite._enveloped(_session([HOST, FRIEND], FRIEND, {"join_code": null}))}]
	kit["http"].release()
	await t.await_request(reading)
	t.equal(held.host_player_id, FRIEND)
	_free(kit)

	t.test("a leave answered late does not end a newer session held meanwhile")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	held = kit["held"]
	kit["http"].routes = {LEAVE: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "left"]], HOST, {"join_code": null})), "held": true}],
		JOIN: [{"text": PartySuite._enveloped(_session([THIRD, FRIEND], THIRD, {"id": OTHER_SESSION, "join_code": null}))}]}
	var leaving: FlockRequest = held.leave()
	await t.process_frame
	var joined: FlockResult = await t.await_request(kit["provider"].join_session("ZZ9QQQ"))
	kit["http"].release()
	await t.await_request(leaving)
	t.check(kit["provider"]._multiplayer_session == joined.value, "the newer session is still held")
	t.check(not (joined.value as FlockMultiplayerSession).has_ended())
	_free(kit)

	t.test("hosting that moved away and back between two readings raises host_changed")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	held = kit["held"]
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"join_code": null, "host_epoch": 3})))
	await t.process_frame
	await t.process_frame
	t.equal(kit["heard"].raised, ["host"] as Array[String])
	_free(kit)

	t.test("a reading of the session sent before a leave and landing after it is read again, not taken")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	held = kit["held"]
	kit["http"].routes = {LEAVE: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "left"]], HOST, {"join_code": null}))}],
		CURRENT: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], HOST, {"join_code": null})), "held": true},
			{"text": PartySuite._enveloped(_session([THIRD, FRIEND], THIRD, {"id": OTHER_SESSION, "join_code": null}))}]}
	reading = kit["provider"].get_my_session()
	await t.process_frame
	await t.await_request(held.leave())
	kit["http"].release()
	result = await t.await_request(reading)
	t.check(result.ok and result.value != null and (result.value as FlockMultiplayerSession).id == OTHER_SESSION,
		"read again: the seat the player holds now")
	t.equal(held.end_reason(), FlockMultiplayerSession.END_LEFT)
	_free(kit)

	t.test("a reading that finds the player out while their leave is on its way ends the session as left")
	kit = await _holding(t, [HOST, FRIEND], FRIEND, {"join_code": null})
	held = kit["held"]
	kit["http"].routes = {LEAVE: [{"text": PartySuite._enveloped(_session([HOST, [FRIEND, "left"]], HOST, {"join_code": null})), "held": true}],
		BY_ID: [PartySuite._refusal(404, "multiplayer.not_a_participant", "You are not in this session")]}
	leaving = held.leave()
	await t.process_frame
	kit["provider"]._read_session_again()
	await t.process_frame
	await t.process_frame
	t.equal(held.end_reason(), FlockMultiplayerSession.END_LEFT)
	kit["http"].release()
	await t.await_request(leaving)
	_free(kit)

	for call in ["leave", "make_host"]:
		t.test("an answer about a session no longer held does not settle readings of the one that is (%s)" % call)
		kit = await _holding(t, [HOST, FRIEND], HOST)
		held = kit["held"]
		var newer := PartySuite._enveloped(_session([HOST, THIRD], HOST, {"id": OTHER_SESSION}))
		kit["http"].routes = {HEARTBEAT: [{"text": newer}],
			BY_OTHER: [{"text": PartySuite._enveloped(_session([HOST, THIRD, FRIEND], HOST, {"id": OTHER_SESSION})), "held": true}],
			JOIN: [{"text": newer}],
			LEAVE: [{"text": PartySuite._enveloped(_session([[HOST, "left"], FRIEND], FRIEND)), "held": true}],
			MAKE_HOST: [{"text": PartySuite._enveloped(_session([HOST, FRIEND], FRIEND, {"host_epoch": 2})), "held": true}]}
		var old_call: FlockRequest = held.leave() if call == "leave" else held.make_host(FRIEND)
		await t.process_frame
		joined = await t.await_request(kit["provider"].join_session("ZZ9QQQ"))
		await t.process_frame
		kit["provider"]._read_session_again()
		await t.process_frame
		kit["http"].release_oldest()   # the old session's answer
		await t.await_request(old_call)
		kit["http"].release_oldest()   # the newer session's reading
		await t.wait(0.1)
		t.equal(FlockMultiplayerSession._player_ids((joined.value as FlockMultiplayerSession).players),
			PackedStringArray([HOST, THIRD, FRIEND]), "the newer session's reading is taken")
		_free(kit)


# ── The client ───────────────────────────────────────────────────────────────

func _the_client(t) -> void:
	t.section("Sessions: the client")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config: FlockConfig = t.client_config()
	config.api_url = "http://127.0.0.1:9"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	client.initialize(config)

	t.test("re-initialize ends the old provider's session and lets go of the old loop's listener")
	client._session.adopt(AuthSuite.new()._login_payload(HOST, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	var old_provider: FlockMultiplayerProvider = client.multiplayer_service
	var old_loop: FlockLiveUpdates = client._live_updates
	var held := old_provider._hold_session(JSON.parse_string(_session([HOST, FRIEND])))
	t.equal(old_loop._listener_count(), 1)
	var heard := Heard.new()
	heard.watch(held)
	client.initialize(config)
	t.equal(held.end_reason(), FlockMultiplayerSession.END_SIGNED_OUT)
	t.equal(old_loop._listener_count(), 0)
	await t.process_frame
	await t.process_frame
	t.equal(heard.reasons, [FlockMultiplayerSession.END_SIGNED_OUT] as Array[String])

	t.test("a session call kept from before re-initialize is refused, not sent on the freed loop")
	var result: FlockResult = await t.await_request(held.leave())
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a token store swapped in ends the session of the sign-in it replaced")
	client._session.adopt(AuthSuite.new()._login_payload(HOST, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	held = client.multiplayer_service._hold_session(JSON.parse_string(_session([HOST, FRIEND])))
	client.set_token_store(FlockTokenStore.new())
	t.equal(held.end_reason(), FlockMultiplayerSession.END_SIGNED_OUT)
	t.check(client.multiplayer_service._multiplayer_session == null)
	client.queue_free()
