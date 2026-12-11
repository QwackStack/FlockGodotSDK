extends RefCounted

## G30 — the background updates behind parties, sessions and searches: one held
## `GET /v1/live/updates`, its cursor and resync, reading at intervals after a 503
## or a 429, and everything that stops it.
##
## [b]The answers are copied off the running backend on 2026-12-03[/b]
## (`Qwacks/Libraries/Godot/multiplayer-spike/live-updates/wire/`, the spike's
## probe), except two the local backend would not send that day, taken from the
## code that raises them: the 503 (`live_updates/client_routes.py`, background
## updates were switched on) and the expired token (`player_auth_required.py`).
##
## The held call goes through [method FlockLiveUpdates._send_hold], which the fake
## below records instead of sending; a test answers it through the real handler.
## The session is real, over the auth suite's route fake (the renewal goes there).

const AuthSuite := preload("res://tests/test_auth.gd")

const REFRESH := "/v1/player/token/refresh"
const PLAYER := "01M8XS8KX6WS23TZF07DZ801SE"
const OTHER_PLAYER := "01M8XS9M3R2D0B4AA7XJ1QKQ0P"

## `GET /v1/live/updates` with no cursor: answers at once, resync.
const _FIRST := '{"error":{"code":null},"response":{"message":null,"code":null},' \
	+ '"result":{"events":[],"cursor":"1796295865914-0","resync":true}}'

## One party update, as it came off the wire.
const _ONE_UPDATE := '{"error":{"code":null},"response":{"message":null,"code":null},' \
	+ '"result":{"events":[{"id":"1796295905362-0","at":"2026-12-03T11:05:05.362000Z",' \
	+ '"type":"party.changed","reason":"settings_changed","party_id":"01M8XS8KX6WS23TZF07DZ801SE",' \
	+ '"ticket_id":null,"status":null,"match_id":null,"session_id":null,"host_epoch":null,' \
	+ '"connection_epoch":null}],"cursor":"1796295905362-0","resync":false}}'

## A hold that ended with nothing new.
const _NOTHING := '{"error":{"code":null},"response":{"message":null,"code":null},' \
	+ '"result":{"events":[],"cursor":"1796295865914-0","resync":false}}'

const _DISABLED := '{"detail":{"code":"live_updates.disabled",' \
	+ '"message":"Live updates are switched off; read the party, ticket and session instead"}}'
const _RATE_LIMITED := '{"detail":{"code":"request.rate_limited",' \
	+ '"message":"More than 60 live update requests a minute; wait and hold again"}}'
const _TOKEN_EXPIRED := '{"detail":{"code":"player.expired_token","message":"Expired token."}}'
const _BAD_CURSOR := '{"detail":{"code":"request.validation_failed",' \
	+ '"message":"query.after: String should match pattern"}}'
## A gateway's own 503 during a deploy: no code of the server's.
const _GATEWAY_503 := "<html><body>503 Service Unavailable</body></html>"
## A 200 without the cursor the read exists for.
const _NO_CURSOR := '{"error":{"code":null},"response":{"message":null,"code":null},' \
	+ '"result":{"events":[]}}'


## Records each held call instead of sending it.
class RecordingLoop extends FlockLiveUpdates:
	var sent: Array[Dictionary] = []

	func _send_hold(url: String, headers: PackedStringArray, hold_number: int, token_change_count: int) -> void:
		sent.append({"url": url, "headers": headers, "hold": hold_number, "tokens": token_change_count})

	## Answers the newest held call through the real handler, as though the server
	## held it the full wait; [method answer_at_once] for one that came straight back.
	func answer(status: int, text: String, headers: PackedStringArray = PackedStringArray(),
			result_code: int = HTTPRequest.RESULT_SUCCESS, which: int = -1) -> void:
		_hold_started_milliseconds -= (FlockLiveUpdates.WAIT_SECONDS + 1) * 1000
		answer_at_once(status, text, headers, result_code, which)

	func answer_at_once(status: int, text: String, headers: PackedStringArray = PackedStringArray(),
			result_code: int = HTTPRequest.RESULT_SUCCESS, which: int = -1) -> void:
		var call: Dictionary = sent[which]
		_on_hold_answered(int(call["hold"]), int(call["tokens"]), result_code, status, headers, text)


## What one listener heard.
class Heard extends RefCounted:
	var updates: Array = []
	var read_again: int = 0

	func on_update(update: Dictionary) -> void:
		updates.append(update)

	func on_read_again() -> void:
		read_again += 1


func run(t) -> void:
	await _who_holds(t)
	await _cursor_and_resync(t)
	await _late_answers(t)
	await _when_the_server_cannot_hold(t)
	await _failures(t)
	await _renewal(t)
	await _listeners_changing_during_an_answer(t)
	await _the_client(t)


func _kit(t, signed_in: bool = true) -> Dictionary:
	var auth = AuthSuite.new()
	var http := AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", "version-1")
	t.root.add_child(http)
	var events := FlockEvents.new()
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if signed_in:
		session.adopt(auth._login_payload(PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	var loop := RecordingLoop.new(http, session, events)
	t.root.add_child(loop)
	return {"auth": auth, "http": http, "events": events, "session": session, "loop": loop}


func _free(kit: Dictionary) -> void:
	(kit["loop"] as Node).queue_free()
	(kit["http"] as Node).queue_free()


func _listen(loop: FlockLiveUpdates, heard: Heard, every: float = 10.0) -> int:
	return loop._listen(loop._session._sign_in_number(), heard.on_update, heard.on_read_again, every)


# ── Who holds, and when ──────────────────────────────────────────────────────

func _who_holds(t) -> void:
	t.section("Live updates: holding only while someone listens")

	t.test("nothing is sent while nobody listens")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	await t.process_frame
	t.equal(loop.sent.size(), 0)

	t.test("the first listener starts one hold, with no cursor and the wait")
	var heard := Heard.new()
	var first := _listen(loop, heard)
	t.equal(loop.sent.size(), 1)
	var url: String = loop.sent[0]["url"]
	t.equal(url, "https://api.example.test/v1/live/updates?wait=20")
	t.check(loop._is_holding())

	t.test("the held call carries the player's token, the API key and the game version")
	var headers: PackedStringArray = loop.sent[0]["headers"]
	t.check(headers.has("Authorization: Bearer " + (kit["session"] as FlockSession)._access_token), str(headers))
	t.check(headers.has("X-Flock-API-Key: key-123"), str(headers))
	t.check(headers.has("X-Game-Version-ID: version-1"), str(headers))

	t.test("a second listener shares the hold on the wire")
	var second_heard := Heard.new()
	var second := _listen(loop, second_heard)
	t.equal(loop.sent.size(), 1)

	t.test("the last listener out stops the hold, and its answer raises nothing")
	loop._stop_listening(first)
	t.check(loop._is_holding(), "one listener is left")
	loop._stop_listening(second)
	t.check(not loop._is_holding())
	loop.answer(200, _ONE_UPDATE)
	t.equal(heard.updates.size(), 0)
	await t.process_frame
	t.equal(loop.sent.size(), 1, "nothing more is sent")
	_free(kit)

	t.test("a listener whose object is gone is dropped when an answer reaches it, and the loop stops")
	kit = _kit(t)
	loop = kit["loop"]
	var dropped := Heard.new()
	_listen(loop, dropped)
	dropped = null
	loop.answer(200, _FIRST)
	t.equal(loop._listener_count(), 0)
	t.check(not loop._is_holding())
	await t.process_frame
	t.equal(loop.sent.size(), 1, "nothing more is sent")
	_free(kit)

	t.test("a quiet listener whose object is gone is dropped before the next hold")
	kit = _kit(t)
	loop = kit["loop"]
	dropped = Heard.new()
	_listen(loop, dropped)
	dropped = null
	loop.answer(200, _NOTHING)
	t.equal(loop._listener_count(), 0)
	t.check(not loop._is_holding())
	t.equal(loop.sent.size(), 1, "the quiet answer sent no other hold")
	_free(kit)

	t.test("signed out, a listener starts nothing")
	kit = _kit(t, false)
	loop = kit["loop"]
	var signed_out_heard := Heard.new()
	_listen(loop, signed_out_heard)
	t.equal(loop.sent.size(), 0)
	_free(kit)


# ── The cursor and resync ────────────────────────────────────────────────────

func _cursor_and_resync(t) -> void:
	t.section("Live updates: the cursor and resync")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var a := Heard.new()
	var b := Heard.new()
	_listen(loop, a)
	_listen(loop, b)

	t.test("a resync has every listener read again, and the next hold sends the cursor")
	loop.answer(200, _FIRST)
	t.equal(a.read_again, 1)
	t.equal(b.read_again, 1)
	t.equal(loop.sent.size(), 2)
	t.check(str(loop.sent[1]["url"]).ends_with("wait=20&after=1796295865914-0"), str(loop.sent[1]["url"]))

	t.test("an update reaches every listener as the server sent it, and moves the cursor")
	loop.answer(200, _ONE_UPDATE)
	t.equal(a.updates.size(), 1)
	t.equal(b.updates.size(), 1)
	t.equal(str(a.updates[0].get("type")), "party.changed")
	t.equal(str(a.updates[0].get("party_id")), PLAYER)
	t.equal(a.read_again, 1, "no resync, no read")
	t.check(str(loop.sent[2]["url"]).ends_with("after=1796295905362-0"), str(loop.sent[2]["url"]))

	t.test("a hold that ended with nothing holds again with the same cursor")
	loop.answer(200, _NOTHING)
	t.equal(loop.sent.size(), 4)
	t.check(str(loop.sent[3]["url"]).ends_with("after=1796295865914-0"))

	t.test("an empty answer faster than a second waits before holding again")
	loop.answer_at_once(200, _NOTHING)
	t.equal(loop.sent.size(), 4, "not at once")
	await t.create_timer(1.15).timeout
	t.equal(loop.sent.size(), 5, "after the second")

	t.test("so does a resync that came straight back, and it is read once")
	loop.answer_at_once(200, _FIRST)
	t.equal(a.read_again, 2)
	t.equal(loop.sent.size(), 5, "not at once")
	await t.create_timer(1.15).timeout
	t.equal(loop.sent.size(), 6, "after the second")

	t.test("an answer without its cursor is a failure: nothing delivered, the cursor kept")
	loop.answer(200, _NO_CURSOR)
	t.equal(a.updates.size(), 1)
	t.equal(loop._cursor, "1796295865914-0")
	t.equal(loop.sent.size(), 6, "held again only after a pause")
	await t.create_timer(1.4).timeout
	t.equal(loop.sent.size(), 7)
	_free(kit)

	t.test("a listener that stops the loop from its own call ends the delivery there")
	kit = _kit(t)
	loop = kit["loop"]
	var stopping_loop := loop
	loop._listen(loop._session._sign_in_number(), func(_u: Dictionary) -> void: stopping_loop._stop(), func() -> void: pass, 10.0)
	var later := Heard.new()
	_listen(loop, later)
	loop.answer(200, _ONE_UPDATE)
	t.equal(later.updates.size(), 0)
	t.check(not loop._is_holding())
	await t.process_frame
	t.equal(loop.sent.size(), 1, "and nothing more is sent")
	_free(kit)


# ── Late answers ─────────────────────────────────────────────────────────────

func _late_answers(t) -> void:
	t.section("Live updates: answers after the sign-in ended")

	t.test("an answer landing after a sign-out, before its event, raises nothing and stops")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var heard := Heard.new()
	_listen(loop, heard)
	(kit["session"] as FlockSession).clear()
	loop.answer(200, _FIRST)
	t.equal(heard.read_again, 0)
	t.equal(loop._listener_count(), 0)
	t.equal(loop._cursor, "")
	await t.process_frame
	t.equal(loop.sent.size(), 1, "nothing more is sent")
	_free(kit)

	t.test("the sign-out event stops the hold on the wire, and its answer raises nothing")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	_listen(loop, heard)
	(kit["session"] as FlockSession).clear()
	(kit["events"] as FlockEvents)._raise((kit["events"] as FlockEvents).signed_out)
	await t.process_frame
	t.check(not loop._is_holding())
	t.equal(loop._listener_count(), 0)
	loop.answer(200, _ONE_UPDATE)
	t.equal(heard.updates.size(), 0)
	t.equal(loop.sent.size(), 1)
	_free(kit)

	t.test("an answer to a hold stopped before a newer one went out raises nothing")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	var first_id := _listen(loop, heard)
	loop._stop_listening(first_id)
	_listen(loop, heard)
	t.equal(loop.sent.size(), 2)
	loop.answer(200, _ONE_UPDATE, PackedStringArray(), HTTPRequest.RESULT_SUCCESS, 0)
	t.equal(heard.updates.size(), 0, "the first hold's answer")
	t.check(loop._is_holding(), "the newer hold is still on the wire")
	loop.answer(200, _ONE_UPDATE)
	t.equal(heard.updates.size(), 1, "the newer hold's answer is heard")
	_free(kit)

	t.test("counter-case: without the sign-out the same answer is heard and the loop holds again")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	_listen(loop, heard)
	loop.answer(200, _ONE_UPDATE)
	t.equal(heard.updates.size(), 1)
	t.equal(loop.sent.size(), 2)
	_free(kit)

	t.test("another player signing in drops the first player's listeners, cursor and hold")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	_listen(loop, heard)
	loop.answer(200, _FIRST)
	(kit["session"] as FlockSession).adopt(
		(kit["auth"])._login_payload(OTHER_PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	loop.answer(200, _ONE_UPDATE)
	t.equal(heard.updates.size(), 0)
	t.equal(loop._cursor, "")
	t.equal(loop._listener_count(), 0)

	t.test("the new player's first listener starts over with no cursor")
	var new_player_heard := Heard.new()
	_listen(loop, new_player_heard)
	t.equal(str(loop.sent[-1]["url"]), "https://api.example.test/v1/live/updates?wait=20")
	_free(kit)


# ── 503 and 429 ──────────────────────────────────────────────────────────────

func _when_the_server_cannot_hold(t) -> void:
	t.section("Live updates: reading at intervals after 503 or 429")

	t.test("503 live_updates.disabled stops holding until Retry-After")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var heard := Heard.new()
	_listen(loop, heard, 1.0)
	loop.answer(200, _FIRST)
	heard.read_again = 0
	loop.answer(503, _DISABLED, PackedStringArray(["Retry-After: 3"]))
	t.check(not loop._is_holding())
	t.equal(loop.sent.size(), 2)

	t.test("meanwhile each listener reads again at its own interval")
	await t.create_timer(2.5).timeout
	t.check(heard.read_again >= 1 and heard.read_again <= 2, "read %d times" % heard.read_again)
	t.equal(loop.sent.size(), 2, "still not holding, never before Retry-After")

	t.test("after Retry-After it holds again, with the cursor it had")
	# Retry-After is spread only later, by a quarter at most: 3.75 s.
	await t.create_timer(1.6).timeout
	t.equal(loop.sent.size(), 3)
	t.check(str(loop.sent[2]["url"]).ends_with("after=1796295865914-0"), str(loop.sent[2]["url"]))
	t.check(not (kit["http"] as FlockHttpClient).is_likely_offline(), "never marks the game offline")
	_free(kit)

	t.test("an interval of 0 never reads at intervals, and still reads on a resync")
	kit = _kit(t)
	loop = kit["loop"]
	var never := Heard.new()
	var counted := Heard.new()
	_listen(loop, never, 0.0)
	_listen(loop, counted, 1.0)
	loop.answer(200, _FIRST)
	t.equal(never.read_again, 1, "the resync")
	never.read_again = 0
	counted.read_again = 0
	loop.answer(503, _DISABLED, PackedStringArray(["Retry-After: 3"]))
	await t.create_timer(2.5).timeout
	t.check(counted.read_again >= 1, "the control reads at its interval")
	t.equal(never.read_again, 0)
	_free(kit)

	t.test("a listener for a sign-in that ended is refused, and nothing is held")
	kit = _kit(t)
	loop = kit["loop"]
	var earlier: int = (kit["session"] as FlockSession)._sign_in_number()
	(kit["session"] as FlockSession).adopt(kit["auth"]._login_payload(OTHER_PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	t.equal(loop._listen(earlier, never.on_update, never.on_read_again, 10.0), 0)
	t.equal(loop._listener_count(), 0)
	t.equal(loop.sent.size(), 0)
	t.check(_listen(loop, never) != 0, "the sign-in in force is taken")
	_free(kit)

	t.test("429 does the same, by its own Retry-After")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	_listen(loop, heard, 1.0)
	loop.answer(429, _RATE_LIMITED, PackedStringArray(["retry-after: 2"]))
	t.check(not loop._is_holding())
	await t.create_timer(1.9).timeout
	t.equal(loop.sent.size(), 1, "not before Retry-After")
	await t.create_timer(0.8).timeout
	t.equal(loop.sent.size(), 2)
	_free(kit)

	t.test("a 503 that is not live_updates.disabled (a gateway's) is an ordinary failure")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	_listen(loop, heard)
	loop.answer(503, _GATEWAY_503)
	await t.create_timer(1.4).timeout
	t.equal(loop.sent.size(), 2, "held again after the first pause, not after 300 s")
	_free(kit)

	t.test("a listener stopping and another starting during the pause does not hold early")
	kit = _kit(t)
	loop = kit["loop"]
	var first_heard := Heard.new()
	var id := _listen(loop, first_heard, 1.0)
	loop.answer(503, _DISABLED, PackedStringArray(["Retry-After: 2"]))
	loop._stop_listening(id)
	heard = Heard.new()
	_listen(loop, heard, 1.0)
	t.equal(loop.sent.size(), 1)
	await t.create_timer(1.9).timeout
	t.check(heard.read_again >= 1, "the new listener is read again meanwhile")
	t.equal(loop.sent.size(), 1)
	await t.create_timer(0.8).timeout
	t.equal(loop.sent.size(), 2, "and holds once the pause is over")
	_free(kit)

	t.test("a tick that comes before a listener is due comes back for it, rather than skipping it until the pause ends")
	kit = _kit(t)
	loop = kit["loop"]
	heard = Heard.new()
	id = _listen(loop, heard, 1.0)
	loop.answer(503, _DISABLED, PackedStringArray(["Retry-After: 3"]))
	loop._listeners[id]["next_read_again_milliseconds"] = Time.get_ticks_msec() + 300
	loop._tick()  # as a timer ending early would: nothing is due yet
	t.equal(heard.read_again, 0, "not read before it is due")
	await t.create_timer(0.7).timeout
	t.equal(heard.read_again, 1, "read about 300 ms later, not at the next whole second or the pause's end")
	_free(kit)

	t.test("Retry-After: missing or not seconds falls back to the defaults, and is kept from 1 s to an hour")
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(), 300.0), 300.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: soon"]), 60.0), 60.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: 42"]), 60.0), 42.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: 0"]), 60.0), 1.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: 99999"]), 60.0), 3600.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: 100000000000000000000"]), 60.0), 60.0)
	t.equal(FlockLiveUpdates._retry_after_seconds(PackedStringArray(["Retry-After: -5"]), 60.0), 60.0)


# ── Other failures ───────────────────────────────────────────────────────────

func _failures(t) -> void:
	t.section("Live updates: failures")

	t.test("no answer holds again after a pause, and never marks the game offline")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var failing_heard := Heard.new()
	_listen(loop, failing_heard)
	loop.answer(0, "", PackedStringArray(), HTTPRequest.RESULT_TIMEOUT)
	t.equal(loop.sent.size(), 1, "not at once")
	t.check(not (kit["http"] as FlockHttpClient).is_likely_offline())
	await t.create_timer(1.4).timeout
	t.equal(loop.sent.size(), 2)

	t.test("the pause grows with each failure in a row")
	loop.answer(0, "", PackedStringArray(), HTTPRequest.RESULT_CONNECTION_ERROR)
	await t.create_timer(1.4).timeout
	t.equal(loop.sent.size(), 2, "the second pause is two seconds, give or take a quarter")
	await t.create_timer(1.3).timeout
	t.equal(loop.sent.size(), 3)

	t.test("a refused cursor starts over without one")
	loop.answer(200, _FIRST)
	loop.answer(422, _BAD_CURSOR)
	await t.create_timer(1.4).timeout
	t.equal(str(loop.sent[-1]["url"]), "https://api.example.test/v1/live/updates?wait=20")
	_free(kit)

	t.test("while failures keep the loop from holding, listeners are read again at their interval")
	kit = _kit(t)
	loop = kit["loop"]
	var heard := Heard.new()
	_listen(loop, heard, 1.0)
	loop.answer(200, _FIRST)
	heard.read_again = 0
	for i in 3:
		loop.answer(404, '{"detail":"Not Found"}')
		await t.create_timer(1.4 if i == 0 else 2.6).timeout
	t.check(heard.read_again >= 2, "read %d times while the route kept failing" % heard.read_again)
	_free(kit)


# ── A refused token ──────────────────────────────────────────────────────────

func _renewal(t) -> void:
	t.section("Live updates: a refused token")

	t.test("401 renews the sign-in and holds again with the new token")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var http: AuthSuite.RouteFake = kit["http"]
	var renewed: Dictionary = kit["auth"]._login_payload(PLAYER, 7200.0)
	http.routes = {REFRESH: [{"text": JSON.stringify(renewed)}]}
	var renewing_heard := Heard.new()
	_listen(loop, renewing_heard)
	loop.answer(401, _TOKEN_EXPIRED)
	await t.create_timer(0.2).timeout
	t.equal(http.count(REFRESH), 1)
	t.equal(loop.sent.size(), 2)
	t.check((loop.sent[1]["headers"] as PackedStringArray).has("Authorization: Bearer " + str(renewed["access_token"])))

	t.test("a 401 straight after a renewal that worked waits a pause before trying again")
	loop.answer(401, _TOKEN_EXPIRED)
	await t.create_timer(0.3).timeout
	t.equal(loop.sent.size(), 2, "not at network speed")
	await t.create_timer(2.4).timeout
	t.equal(loop.sent.size(), 3, "after the pause")
	_free(kit)

	t.test("a token already replaced since the hold went out is not renewed again")
	kit = _kit(t)
	loop = kit["loop"]
	http = kit["http"]
	http.routes = {REFRESH: [{"text": JSON.stringify(renewed)}]}
	_listen(loop, renewing_heard)
	(kit["session"] as FlockSession).take_handed_over_tokens(kit["auth"]._login_payload(PLAYER, 9000.0))
	loop.answer(401, _TOKEN_EXPIRED)
	await t.create_timer(0.2).timeout
	t.equal(http.count(REFRESH), 0)
	t.equal(loop.sent.size(), 2)
	_free(kit)


# ── Listeners coming and going during an answer ──────────────────────────────

func _listeners_changing_during_an_answer(t) -> void:
	t.section("Live updates: listeners changing while an answer is handed out")

	t.test("a listener that starts another from its own call loses none of the answer")
	var kit := _kit(t)
	var loop: RecordingLoop = kit["loop"]
	var a := Heard.new()
	var b := Heard.new()
	var c := Heard.new()
	var listening_loop := loop
	loop._listen(loop._session._sign_in_number(), func(update: Dictionary) -> void:
			a.on_update(update)
			if a.updates.size() == 1:
				listening_loop._listen(listening_loop._session._sign_in_number(), c.on_update, c.on_read_again, 10.0),
		a.on_read_again, 10.0)
	_listen(loop, b)
	var two := _ONE_UPDATE.replace('"events":[', '"events":[' + _update_text("1796295905361-0") + ",")
	loop.answer(200, two)
	t.equal(a.updates.size(), 2, "the first listener heard both")
	t.equal(b.updates.size(), 2, "the second heard both")
	t.equal(loop.sent.size(), 2, "one hold after the answer, not one more from inside it")
	t.equal(loop._listener_count(), 3)
	_free(kit)


func _update_text(id: String) -> String:
	return '{"id":"%s","at":"2026-12-03T11:05:05.361000Z","type":"party.changed","reason":"member_joined",' % [id] \
		+ '"party_id":"01M8XS8KX6WS23TZF07DZ801SE","ticket_id":null,"status":null,"match_id":null,' \
		+ '"session_id":null,"host_epoch":null,"connection_epoch":null}'


# ── The client: re-initialize, a store swap, teardown ────────────────────────

func _the_client(t) -> void:
	t.section("Live updates: the client")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	client.initialize(_config(t))

	t.test("Flock.multiplayer_service is built with its loop")
	t.check(client.multiplayer_service is FlockMultiplayerProvider)
	var first: FlockLiveUpdates = client._live_updates
	t.check(first != null and first.is_inside_tree())
	t.check(client.multiplayer_service._live_updates == first)

	t.test("the real held call waits longer than the server holds")
	first._session.adopt(AuthSuite.new()._login_payload(PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	first._listen(first._session._sign_in_number(), func(_u: Dictionary) -> void: pass, func() -> void: pass, 10.0)
	t.check(first._is_holding())
	t.check(first._request != null and first._request.timeout > FlockLiveUpdates.WAIT_SECONDS,
		"a timeout at or under the wait times out every quiet hold")

	t.test("re-initialize stops the old loop, frees its request and builds a new loop")
	var old_request: HTTPRequest = first._request
	client.initialize(_config(t))
	t.check(not first._is_holding())
	t.equal(first._listener_count(), 0)
	t.check(first._request == null and old_request.is_queued_for_deletion(), "the request on the wire is let go")
	t.check(client._live_updates != first)
	t.check(client.multiplayer_service._live_updates == client._live_updates)

	t.test("a token store swapped in points the loop at the new session, stopped")
	var loop: FlockLiveUpdates = client._live_updates
	client._session.adopt(AuthSuite.new()._login_payload(PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	loop._listen(loop._session._sign_in_number(), func(_u: Dictionary) -> void: pass, func() -> void: pass, 10.0)
	client.set_token_store(FlockTokenStore.new())
	t.check(not loop._is_holding())
	t.check(loop._session == client._session)

	t.test("the client's teardown stops the loop")
	client._session.adopt(AuthSuite.new()._login_payload(PLAYER, 3600.0), FlockAuthInfo.METHOD_DEVICE)
	loop._listen(loop._session._sign_in_number(), func(_u: Dictionary) -> void: pass, func() -> void: pass, 10.0)
	t.check(loop._is_holding())
	t.root.remove_child(client)
	t.check(not loop._is_holding())
	t.equal(loop._listener_count(), 0)
	client.queue_free()


func _config(t) -> FlockConfig:
	var config: FlockConfig = t.client_config()
	# Nothing listens there: a hold the real loop sends gets no answer before the test ends.
	config.api_url = "http://127.0.0.1:9"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	return config
