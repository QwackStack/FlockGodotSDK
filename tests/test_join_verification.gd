extends RefCounted

## G35 — join verification: the host holds every player that connects through
## [method FlockMultiplayerSession.start_multiplayer] in Godot's authentication
## step until Flock has verified its join token and the game's own check
## ([member FlockMultiplayerSession.approve_joining_player]) agrees; anyone else is
## told why and dropped.
##
## [b]The answers are the server's own[/b], copied off the running backend on
## 2026-12-09 (`Qwacks/Libraries/Godot/join-verification/wire/`): a join token
## answers `{token, expires_in: 60}`; a verified one names the session and the
## player; a refused one is 400 `multiplayer.invalid_join_token`, a non-host 403
## `multiplayer.not_host`, an ended session 404 `multiplayer.session_not_found`.
##
## Godot's networking is real: ENet on the loopback, the host and its players in
## this one process, each on a SceneMultiplayer of its own that the tree polls.

const AuthSuite := preload("res://tests/test_auth.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")
const DirectSuite := preload("res://tests/test_direct_connect.gd")

const HOST := SessionSuite.HOST
const FRIEND := SessionSuite.FRIEND
const OTHER := "01M989HWQ0E6V7M5C0K7G2XB4D"
const PUBLISH := DirectSuite.PUBLISH
const MINT := "/join-token"
const VERIFY := "/verify-join-token"
const TOKEN := "MDFNOUQwWTc3RDNWQVMxNFczNkdTOEgzSkQuMDFNOUQwWTZRMDhLUUtYQ0NFMDIzSkEzNUsuMTc5NjgwNzMyOQ.hilmFrjzOrRE5NPqbVsoF65xPp_U2F8CS4hpxFG23DM"


static func _minted(token: String = TOKEN) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"token":"%s","expires_in":60}}' % token


static func _verified(player: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"session_id":"%s","player_id":"%s"}}' % [
		SessionSuite.SESSION, player]


static func _refused(status: int, code: String, message: String) -> Dictionary:
	return {"status": status, "text": JSON.stringify({"detail": {"code": code, "message": message}})}


func run(t) -> void:
	_refusal_messages(t)
	await _letting_in(t)
	await _flock_refusing(t)
	await _the_games_check(t)
	await _impostors(t)
	await _settings(t)


## A kit holding the session as [param player], answering the join-token routes.
func _holding(t, player: String, connection: Dictionary = {}, token: String = TOKEN) -> Dictionary:
	var kit: Dictionary = await DirectSuite.new()._holding(t, player, HOST, connection, 1 if not connection.is_empty() else 0)
	var provider: FlockMultiplayerProvider = kit["provider"]
	provider._stun_servers = []
	provider._told_public_address_unknown = true  # its warning is the direct-connect suite's
	provider._join_hold_seconds = 2.5  # the game's check then has 1.5 s
	provider._join_check_seconds = 0.6
	kit["http"].routes[MINT] = [{"text": _minted(token)}]
	kit["http"].routes[PUBLISH] = [{"text": DirectSuite._session([HOST, FRIEND], HOST, {"mode": "direct"}, 1)}]
	return kit


## A host listening on a free port, verifying with [param verify]; holds "api", "port", "peer" and "joined".
func _host(t, verify: Array, name: String = "join_host") -> Dictionary:
	var kit := await _holding(t, HOST)
	# "/join-token" would match the check's own path first.
	kit["http"].routes.erase(MINT)
	kit["http"].routes[VERIFY] = verify
	var api := DirectSuite.new()._api(t, name)
	var port := DirectSuite._free_port()
	var result: FlockResult = await t.await_request(kit["held"].start_multiplayer(port, api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	kit["api"] = api
	kit["name"] = name
	kit["port"] = port
	var joined := []
	kit["joined"] = joined
	# Not the kit: a callback holding it would hold the API, the kit holding the API.
	api.peer_connected.connect(func(id: int) -> void: joined.append(id))
	return kit


func _player(t, host: Dictionary, as_player: String = FRIEND, name: String = "join_player") -> Dictionary:
	var kit := await _holding(t, as_player, {"mode": "direct", "address": "127.0.0.1", "port": host["port"]})
	kit["api"] = DirectSuite.new()._api(t, name)
	kit["name"] = name
	return kit


func _drop(t, kit: Dictionary) -> void:
	DirectSuite.new()._drop_api(t, kit["api"], kit["name"])
	DirectSuite.new()._free(kit)


## A plain Godot client on [param port], no SDK: with [param sends] it answers
## the host's authentication with those bytes, else it has no authentication at all.
func _stranger(t, port: int, name: String, sends: Variant = null) -> SceneMultiplayer:
	var api := DirectSuite.new()._api(t, name)
	if sends != null:
		api.auth_callback = func(_id: int, _data: PackedByteArray) -> void: pass
		api.peer_authenticating.connect(api.send_auth.bind(sends))
	var peer := ENetMultiplayerPeer.new()
	peer.create_client("127.0.0.1", port)
	api.multiplayer_peer = peer
	return api


static func _wait_until(t, condition: Callable, seconds: float) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not condition.call() and Time.get_ticks_msec() < until:
		await t.process_frame
	return condition.call()


# ── What a refused player reads ──────────────────────────────────────────────

func _refusal_messages(t) -> void:
	t.section("Join verification: what a refused player reads")
	var cases := {
		FlockJoinChecks.JOIN_TOKEN_INVALID: ["not valid", "new token"],
		FlockJoinChecks.ALREADY_CONNECTED: ["already connected", "Close the other connection"],
		FlockJoinChecks.FLOCK_UNREACHABLE: ["Flock's answer", "again in a moment"],
		FlockJoinChecks.SESSION_ENDED: ["session has ended", "Host or join another session"],
		FlockJoinChecks.NOT_HOST: ["no longer hosts", "new host publishes"],
		FlockJoinChecks.GAME_CHECK_FAILED: ["gave no answer", "approve_joining_player"],
		FlockJoinChecks.NO_JOIN_TOKEN: ["no join token", "start_multiplayer()"],
		"a_reason_a_newer_host_sends": ["a_reason_a_newer_host_sends", "again"],
	}
	for reason: String in cases:
		t.test("a refusal for %s says what happened and what to do, with join_refused" % reason)
		var checks := FlockJoinChecks.new()
		checks._refusal = {"refused": reason, "message": ""}
		var error := checks.refusal_error(10.0)
		t.equal(error.code, FlockError.JOIN_REFUSED)
		t.check(error.message.contains(cases[reason][0]), error.message)
		t.check(error.fix.contains(cases[reason][1]), error.fix)

	t.test("the game's own reason is quoted; without one it says the game refused")
	var game := FlockJoinChecks.new()
	game._refusal = {"refused": FlockJoinChecks.REFUSED_BY_THE_GAME, "message": "The lobby is full."}
	t.check(game.refusal_error(10.0).message.contains("\"The lobby is full.\""), game.refusal_error(10.0).message)
	game._refusal = {"refused": FlockJoinChecks.REFUSED_BY_THE_GAME, "message": ""}
	t.equal(game.refusal_error(10.0).message, "The host's game refused this player.")
	t.check(game.refusal_error(10.0).fix.contains("ask the host why"), "no reason to act on: " + game.refusal_error(10.0).fix)

	t.test("a host that sent nothing says how long it held the player, and both causes")
	var silent := FlockJoinChecks.new()
	var error := silent.refusal_error(10.0)
	t.check(error.message.contains("within 10 seconds."), error.message)
	t.check(error.fix.contains("1.8.0"), error.fix)

	t.test("a game check that failed names the time it has, in whole seconds")
	var failed := FlockJoinChecks.new()
	failed._refusal = {"refused": FlockJoinChecks.GAME_CHECK_FAILED, "message": ""}
	t.check(failed.refusal_error(10.0).fix.contains("within 9 seconds"), failed.refusal_error(10.0).fix)


# ── A session player gets in ─────────────────────────────────────────────────

func _letting_in(t) -> void:
	t.section("Join verification: a session player gets in")
	var host := await _host(t, [{"text": _verified(FRIEND)}])
	var player := await _player(t, host)

	t.test("a player asks Flock for a join token, the host verifies it, and the player is let in")
	var result: FlockResult = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(player["http"].count(MINT), 1, "one token asked")
	t.check(player["http"].last_url.ends_with("/v1/multiplayer/sessions/%s/join-token" % SessionSuite.SESSION), player["http"].last_url)
	t.equal(host["http"].count(VERIFY), 1, "one check asked")
	t.equal(JSON.parse_string(host["http"].bodies[VERIFY]), {"token": TOKEN}, "the minted token reached the host")
	await t.settle()
	t.equal(host["joined"].size(), 1, "the game's peer_connected fired once, after the check")
	t.check(player["api"].get_peers().has(1), "the player sees the host")

	t.test("player_id_of_peer names each side's Flock player")
	var friend_peer: int = player["api"].get_unique_id()
	t.equal(host["held"].player_id_of_peer(friend_peer), FRIEND, "the host knows the verified player")
	t.equal(host["held"].player_id_of_peer(1), HOST, "peer 1 is the host")
	t.equal(player["held"].player_id_of_peer(1), HOST, "a player knows the host")
	t.equal(player["held"].player_id_of_peer(friend_peer), FRIEND, "a player knows itself")
	t.equal(host["held"].player_id_of_peer(424242), "", "an unknown peer is no one")

	t.test("peer_id_of_player names each side's peer, for rpc_id")
	t.equal(host["held"].peer_id_of_player(FRIEND), friend_peer, "the host knows the verified player's peer")
	t.equal(host["held"].peer_id_of_player(HOST), 1, "the host is peer 1")
	t.equal(player["held"].peer_id_of_player(HOST), 1, "a player knows the host")
	t.equal(player["held"].peer_id_of_player(FRIEND), friend_peer, "a player knows itself")
	t.equal(host["held"].peer_id_of_player("player-nobody"), 0, "a player not connected is no peer")
	t.equal(host["held"].peer_id_of_player(""), 0, "no player id is no peer")

	t.test("a second connection of the same player is refused while the first is here")
	var twin := await _player(t, host, FRIEND, "join_twin")
	result = await t.await_request(twin["held"].start_multiplayer(7777, twin["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("already connected"), result.error.message)
	t.check(not twin["api"].multiplayer_peer is ENetMultiplayerPeer, "its peer is taken off")
	await t.settle()
	t.equal(host["joined"].size(), 1, "the twin never reached the game")
	_drop(t, twin)

	t.test("once the player leaves it is no one, and the same player gets in again")
	player["api"].multiplayer_peer.close()
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_peers().is_empty(), 3.0), "the host saw it go")
	t.equal(host["held"].player_id_of_peer(friend_peer), "")
	t.equal(player["held"].player_id_of_peer(1), "", "a stopped peer names no one")
	player["api"].multiplayer_peer = OfflineMultiplayerPeer.new()
	await t.settle()
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(player["http"].count(MINT), 2, "a new token for each start")

	t.test("stop_multiplayer() closes the peer, puts the offline peer and the API's own settings back, and keeps the seat")
	var timeout_before: float = FlockJoinChecks._running[player["api"].get_instance_id()]._timeout_before
	var running_peer: MultiplayerPeer = player["api"].multiplayer_peer
	player["held"].stop_multiplayer()
	t.check(player["api"].multiplayer_peer is OfflineMultiplayerPeer, "the offline peer is back at once")
	t.equal(running_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED, "the peer is closed")
	t.check(not player["api"].auth_callback.is_valid(), "the game's own authentication setting (none) is back")
	t.equal(player["api"].auth_timeout, timeout_before, "and its timeout")
	t.equal(player["held"].peer_id_of_player(HOST), 0, "a stopped peer names no one")
	t.check(not player["held"].has_ended(), "the seat stays the player's")
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_peers().is_empty(), 3.0), "the host saw it go")
	player["held"].stop_multiplayer()
	t.check(player["api"].multiplayer_peer is OfflineMultiplayerPeer, "a second stop changes nothing")

	t.test("stop_multiplayer() during a start fails that start, naming the call, and leaves the offline peer")
	var starting: FlockRequest = player["held"].start_multiplayer(7777, player["api"])
	player["held"].stop_multiplayer()
	result = await t.await_request(starting, 5.0)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("stop_multiplayer()") and not result.error.fix.is_empty(), result.error.message)
	await t.settle()
	t.check(not player["api"].multiplayer_peer is ENetMultiplayerPeer, "no peer left running")

	t.test("start_multiplayer() after stop_multiplayer() gets in again")
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")

	t.test("stop_multiplayer() after the host went away still puts the offline peer back")
	var dropped_peer: MultiplayerPeer = player["api"].multiplayer_peer
	host["api"].multiplayer_peer.disconnect_peer(player["api"].get_unique_id())
	t.check(await _wait_until(t, func() -> bool: return not FlockJoinChecks._running.has(player["api"].get_instance_id()), 3.0),
		"the checks removed themselves once the peer dropped")
	t.equal(player["api"].multiplayer_peer, dropped_peer, "the dropped peer is still on the API")
	player["held"].stop_multiplayer()
	t.check(player["api"].multiplayer_peer is OfflineMultiplayerPeer, "the offline peer is back")
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")

	t.test("stop_multiplayer() leaves alone a peer the game set itself, and closes its own")
	var own_peer: MultiplayerPeer = player["api"].multiplayer_peer
	var games_peer := OfflineMultiplayerPeer.new()
	player["api"].multiplayer_peer = games_peer
	player["held"].stop_multiplayer()
	t.equal(player["api"].multiplayer_peer, games_peer, "the game's peer stays on the API")
	t.equal(own_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED, "the peer the session started is closed")
	player["api"].multiplayer_peer = OfflineMultiplayerPeer.new()
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")

	t.test("counter-case: a kick the server refuses disconnects no one")
	var kicked_peer: int = player["api"].get_unique_id()
	host["http"].routes["/kick"] = [_refused(403, "multiplayer.not_host", "Only the host can perform this action")]
	result = await t.await_request(host["held"].kick(FRIEND))
	t.equal(result.error_code(), "multiplayer.not_host")
	await t.wait(0.3)
	t.check(host["api"].get_peers().has(kicked_peer), "still connected")

	t.test("a player the host kicks is disconnected from the host's game at once, not only from the seat")
	host["http"].routes["/kick"] = [{"text": DirectSuite._session([HOST], HOST, {"mode": "direct"}, 1)}]
	result = await t.await_request(host["held"].kick(FRIEND))
	t.check(result.ok, str(result.error_code()))
	t.check(await _wait_until(t, func() -> bool: return not host["api"].get_peers().has(kicked_peer), 3.0), "the host let it go")
	t.check(await _wait_until(t, func() -> bool: return player["api"].get_peers().is_empty(), 3.0), "and the player saw the host go")

	t.test("a peer the game swapped out names no one, in the same frame")
	var swapped: MultiplayerPeer = player["api"].multiplayer_peer
	player["api"].multiplayer_peer = OfflineMultiplayerPeer.new()
	t.equal(player["held"].player_id_of_peer(1), "", "before the checks see the swap")
	swapped.close()
	_drop(t, player)

	t.test("stop_multiplayer() on the host during a start fails it as flock.could_not_start and lets the port go at once")
	host["held"].stop_multiplayer()
	var hosting: FlockRequest = host["held"].start_multiplayer(host["port"], host["api"])
	host["held"].stop_multiplayer()
	var stopped: FlockResult = await t.await_request(hosting, 5.0)
	t.equal(stopped.error_code(), FlockError.COULD_NOT_START)
	var again: FlockResult = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(again.ok, "the same port listens again: " + (again.error.describe() if not again.ok else ""))

	t.test("stop_multiplayer() stops a session started on two MultiplayerAPIs on both, so neither listens without the checks")
	var direct := DirectSuite.new()
	var second_api: SceneMultiplayer = direct._api(t, "join_second_api")
	var second: FlockResult = await t.await_request(host["held"].start_multiplayer(DirectSuite._free_port(), second_api), 5.0)
	t.check(second.ok, second.error.describe() if not second.ok else "")
	var first_peer: MultiplayerPeer = host["api"].multiplayer_peer
	host["held"].stop_multiplayer()
	t.check(host["api"].multiplayer_peer is OfflineMultiplayerPeer and second_api.multiplayer_peer is OfflineMultiplayerPeer, "both APIs are offline")
	t.equal(first_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED, "the first start's peer is closed too")
	direct._drop_api(t, second_api, "join_second_api")
	_drop(t, host)


# ── Flock refusing ───────────────────────────────────────────────────────────

func _flock_refusing(t) -> void:
	t.section("Join verification: a player Flock refuses is told why")
	var cases := [
		["a join token Flock finds not valid", _refused(400, "multiplayer.invalid_join_token", "Join token is not valid"), "not valid"],
		["a host that no longer hosts", _refused(403, "multiplayer.not_host", "Only the host can perform this action"), "no longer hosts"],
		["a session that has ended", _refused(404, "multiplayer.session_not_found", "Session not found"), "session has ended"],
		["Flock failing", {"status": 500, "text": ""}, "Flock's answer"],
		["Flock rate-limiting the host", _refused(429, "request.rate_limited", "More than 60 join token checks a minute"), "Flock's answer"],
		["an answer naming no player", {"text": '{"error":{"code":null},"response":{"message":null,"code":null},"result":{}}'}, "Flock's answer"],
		["an answer whose player is null", {"text": '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"session_id":"%s","player_id":null}}' % SessionSuite.SESSION}, "Flock's answer"],
	]
	for case: Array in cases:
		t.test("%s: the player's start fails with join_refused and the game never sees it" % case[0])
		var host := await _host(t, [case[1]])
		var player := await _player(t, host)
		var began := Time.get_ticks_msec()
		var result: FlockResult = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
		t.equal(result.error_code(), FlockError.JOIN_REFUSED)
		t.check(result.error.message.contains(case[2]), result.error.message)
		t.check(Time.get_ticks_msec() - began < 2000, "told and dropped at once, not held to the end (%d ms)" % (Time.get_ticks_msec() - began))
		t.check(player["api"].multiplayer_peer is OfflineMultiplayerPeer, "the refused peer is taken off")
		t.equal(host["joined"].size(), 0, "peer_connected never fired")
		t.check(host["api"].get_peers().is_empty(), "the host holds nobody")
		_drop(t, player)
		_drop(t, host)

	t.test("Flock not answering in time refuses the player, and the check is not sent again")
	var slow := await _host(t, [{"text": _verified(FRIEND), "held": true}])
	var waiting := await _player(t, slow)
	var result: FlockResult = await t.await_request(waiting["held"].start_multiplayer(7777, waiting["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("Flock's answer"), result.error.message)
	await t.wait(0.5)
	t.equal(slow["http"].count(VERIFY), 1, "one check, never retried after giving up")
	slow["http"].release()
	await t.settle()
	t.equal(slow["joined"].size(), 0, "a late answer lets nobody in")
	_drop(t, waiting)
	_drop(t, slow)

	t.test("a check given up on is cancelled: Flock's failing answer is not sent again")
	var failing := await _host(t, [{"status": 500, "text": ""}])
	failing["http"].retry_use_jitter = false
	failing["http"].retry_base_delay_seconds = 0.25
	var trying := await _player(t, failing)
	result = await t.await_request(trying["held"].start_multiplayer(7777, trying["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	var sent: int = failing["http"].count(VERIFY)
	await t.wait(1.5)
	t.equal(failing["http"].count(VERIFY), sent, "no retry after giving up (%d sent before)" % sent)
	_drop(t, trying)
	_drop(t, failing)

	t.test("the session ending while Flock's yes is on its way refuses the player as the session ended")
	var racing := await _host(t, [{"text": _verified(FRIEND), "held": true}])
	(FlockJoinChecks._running[racing["api"].get_instance_id()] as FlockJoinChecks)._check_seconds = 5.0
	var racer := await _player(t, racing)
	var racing_start: FlockRequest = racer["held"].start_multiplayer(7777, racer["api"])
	t.check(await _wait_until(t, func() -> bool: return racing["http"].count(VERIFY) == 1, 3.0), "the check went out")
	racing["provider"]._end_session(racing["held"], FlockMultiplayerSession.END_EXPIRED)
	racing["http"].release()
	result = await t.await_request(racing_start, 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("session has ended"), result.error.message)
	t.equal(racing["joined"].size(), 0, "never reached the game")
	_drop(t, racer)
	_drop(t, racing)

	t.test("the session ending while Flock checks refuses the player as the session ended")
	var ending := await _host(t, [{"text": _verified(FRIEND), "held": true}])
	var late := await _player(t, ending)
	var started: FlockRequest = late["held"].start_multiplayer(7777, late["api"])
	t.check(await _wait_until(t, func() -> bool: return ending["http"].count(VERIFY) == 1, 3.0), "the check went out")
	ending["provider"]._end_session(ending["held"], FlockMultiplayerSession.END_EXPIRED)
	result = await t.await_request(started, 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("session has ended"), result.error.message)
	_drop(t, late)
	_drop(t, ending)

	t.test("a player that leaves while Flock checks is forgotten, and the late answer admits nothing")
	var holding := await _host(t, [{"text": _verified(FRIEND), "held": true}])
	var leaving := await _player(t, holding)
	var leaving_start: FlockRequest = leaving["held"].start_multiplayer(7777, leaving["api"])
	t.check(await _wait_until(t, func() -> bool: return holding["http"].count(VERIFY) == 1, 3.0), "the check went out")
	leaving_start.cancel()
	(leaving["api"].multiplayer_peer as MultiplayerPeer).close()
	t.check(await _wait_until(t, func() -> bool: return holding["api"].get_authenticating_peers().is_empty(), 3.0), "the host let it go")
	holding["http"].release()
	await t.settle()
	await t.settle()
	t.equal(holding["joined"].size(), 0)
	t.check(holding["held"].player_id_of_peer(2).is_empty() and holding["api"].get_peers().is_empty(), "nothing remembered")
	for checks: FlockJoinChecks in FlockJoinChecks._running.values():
		t.check(checks._players.is_empty() and checks._deciding.is_empty(), "no claim left for the peer that left")
	_drop(t, leaving)
	_drop(t, holding)


# ── The game's own check ─────────────────────────────────────────────────────

func _the_games_check(t) -> void:
	t.section("Join verification: the host game's own check")
	var host := await _host(t, [{"text": _verified(FRIEND)}])
	var asked := []
	host["held"].approve_joining_player = func(peer_id: int, player_id: String) -> Variant:
		asked.append([peer_id, player_id])
		return "The lobby is full."

	t.test("it runs after Flock's check, with the peer id and the verified player, and a reason refuses, quoted")
	var player := await _player(t, host)
	var result: FlockResult = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("\"The lobby is full.\""), result.error.message)
	t.equal(asked.size(), 1)
	t.equal(asked[0][1] if not asked.is_empty() else "", FRIEND)
	t.check(not asked.is_empty() and asked[0][0] > 1, "a joining peer's id")
	t.equal(host["joined"].size(), 0)

	t.test("two connections of one player while the check awaits: one gets in, the other is refused as already connected")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> bool:
		await t.create_timer(0.3).timeout
		return true
	var twin := await _player(t, host, FRIEND, "join_twin")
	var first: FlockRequest = player["held"].start_multiplayer(7777, player["api"])
	var second: FlockRequest = twin["held"].start_multiplayer(7777, twin["api"])
	var results := [await t.await_request(first, 5.0), await t.await_request(second, 5.0)]
	t.equal(results.filter(func(r: FlockResult) -> bool: return r.ok).size(), 1, "one let in")
	var other: FlockResult = results[1] if results[0].ok else results[0]
	t.check(other.error_code() == FlockError.JOIN_REFUSED and other.error.message.contains("already connected"),
		other.error.describe() if not other.ok else "both let in")
	_drop(t, twin)
	player["api"].multiplayer_peer.close()
	player["api"].multiplayer_peer = OfflineMultiplayerPeer.new()
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_peers().is_empty(), 3.0), "the host saw it go")
	host["joined"].clear()

	t.test("false refuses without a reason")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> bool: return false
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.equal(result.error.message, "The host's game refused this player.")

	t.test("an answer that is neither true, false nor a reason refuses the player")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> Variant: return null
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("gave no answer"), result.error.message)

	t.test("an empty reason refuses without a reason")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> String: return ""
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.equal(result.error.message, "The host's game refused this player.")

	t.test("a check whose object was freed refuses the player; it never lets everyone in")
	var gate := LetEveryoneIn.new()
	host["held"].approve_joining_player = gate.check
	gate = null
	t.check(not host["held"].approve_joining_player.is_valid() and not host["held"].approve_joining_player.is_null(), "a freed check")
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("gave no answer"), result.error.message)
	t.equal(host["joined"].size(), 0, "never reached the game")

	t.test("a check still awaiting 1 s before the hold ends refuses the player, who is told why")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> bool:
		await t.create_timer(2.0).timeout
		return true
	var slow_began := Time.get_ticks_msec()
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("gave no answer"), result.error.message)
	t.check(Time.get_ticks_msec() - slow_began < 2400, "refused before Godot's hold ends (%d ms)" % (Time.get_ticks_msec() - slow_began))
	t.equal(host["joined"].size(), 0)

	t.test("a check that awaits holds the player, then true lets it in")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> bool:
		await t.create_timer(0.2).timeout
		return true
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	await t.settle()
	t.equal(host["joined"].size(), 1)
	player["api"].multiplayer_peer.close()
	player["api"].multiplayer_peer = OfflineMultiplayerPeer.new()
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_peers().is_empty(), 3.0), "the host saw it go")
	host["joined"].clear()

	t.test("the session ending while the game's check awaits refuses the player as the session ended")
	host["held"].approve_joining_player = func(_peer_id: int, _player_id: String) -> bool:
		host["provider"]._end_session(host["held"], FlockMultiplayerSession.END_EXPIRED)
		await t.create_timer(0.1).timeout
		return true
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("session has ended"), result.error.message)
	t.equal(host["joined"].size(), 0, "never reached the game")
	host["held"].approve_joining_player = Callable()
	_drop(t, player)
	_drop(t, host)


# ── Anyone else ──────────────────────────────────────────────────────────────

func _impostors(t) -> void:
	t.section("Join verification: anyone else is refused")
	var host := await _host(t, [_refused(400, "multiplayer.invalid_join_token", "Join token is not valid")])
	var told := []

	t.test("a token Flock says is the host's own player's is refused as already connected")
	var own := await _host(t, [{"text": _verified(HOST)}], "join_own_host")
	var heard := []
	var twin_of_host := _stranger(t, own["port"], "join_host_twin", JSON.stringify({"join_token": TOKEN}).to_utf8_buffer())
	twin_of_host.auth_callback = func(_id: int, data: PackedByteArray) -> void: heard.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not heard.is_empty(), 3.0), "told")
	t.equal(heard[0].get("refused") if not heard.is_empty() else null, FlockJoinChecks.ALREADY_CONNECTED)
	t.equal(own["joined"].size(), 0)
	DirectSuite.new()._drop_api(t, twin_of_host, "join_host_twin")
	_drop(t, own)

	t.test("a message far longer than a join token is refused unread, and Flock is never asked")
	var huge := _stranger(t, host["port"], "join_huge", JSON.stringify({"join_token": "x", "padding": "y".repeat(3000)}).to_utf8_buffer())
	huge.auth_callback = func(_id: int, data: PackedByteArray) -> void: told.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not told.is_empty(), 3.0), "told")
	t.equal(told[0].get("refused") if not told.is_empty() else null, FlockJoinChecks.NO_JOIN_TOKEN)
	t.equal(host["http"].count(VERIFY), 0)
	DirectSuite.new()._drop_api(t, huge, "join_huge")
	told.clear()

	t.test("a client with no authentication is held, then dropped by Godot; Flock is never asked")
	var plain := _stranger(t, host["port"], "join_plain")
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().size() == 1, 3.0), "held")
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().is_empty(), 4.0), "dropped")
	t.equal(host["joined"].size(), 0)
	t.equal(host["http"].count(VERIFY), 0)
	DirectSuite.new()._drop_api(t, plain, "join_plain")

	t.test("the host has room for more connections than the session's seats, so raising max_players needs no restart")
	t.equal(host["held"].max_players, 3, "a session of three seats: two other players")
	var crowd: Array[SceneMultiplayer] = []
	for i in 4:
		crowd.append(_stranger(t, host["port"], "join_crowd_%d" % i))
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().size() == 4, 3.0),
		"four reach the join checks: %s" % [host["api"].get_authenticating_peers()])
	for i in 4:
		DirectSuite.new()._drop_api(t, crowd[i], "join_crowd_%d" % i)
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().is_empty(), 3.0), "and gone")

	t.test("a client sending no join token is refused at once, told why, and Flock is never asked")
	var garbage := _stranger(t, host["port"], "join_garbage", "hello".to_utf8_buffer())
	garbage.auth_callback = func(_id: int, data: PackedByteArray) -> void: told.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not told.is_empty(), 3.0), "the reason arrived before the drop")
	t.equal(told[0].get("refused") if not told.is_empty() else null, FlockJoinChecks.NO_JOIN_TOKEN)
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().is_empty(), 3.0), "dropped")
	t.equal(host["http"].count(VERIFY), 0)
	t.equal(host["joined"].size(), 0)
	DirectSuite.new()._drop_api(t, garbage, "join_garbage")

	t.test("an empty join token is refused as no token, without asking Flock")
	told.clear()
	var empty := _stranger(t, host["port"], "join_empty", JSON.stringify({"join_token": ""}).to_utf8_buffer())
	empty.auth_callback = func(_id: int, data: PackedByteArray) -> void: told.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not told.is_empty(), 3.0), "told")
	t.equal(told[0].get("refused") if not told.is_empty() else null, FlockJoinChecks.NO_JOIN_TOKEN)
	t.equal(host["http"].count(VERIFY), 0)
	DirectSuite.new()._drop_api(t, empty, "join_empty")

	t.test("a token too long for Flock is refused as not valid, without asking it")
	told.clear()
	var long := _stranger(t, host["port"], "join_long", JSON.stringify({"join_token": "x".repeat(513)}).to_utf8_buffer())
	long.auth_callback = func(_id: int, data: PackedByteArray) -> void: told.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not told.is_empty(), 3.0), "told")
	t.equal(told[0].get("refused") if not told.is_empty() else null, FlockJoinChecks.JOIN_TOKEN_INVALID)
	t.equal(host["http"].count(VERIFY), 0)
	DirectSuite.new()._drop_api(t, long, "join_long")

	t.test("a client with a token Flock refuses is told why and dropped; its traffic never reaches the game")
	told.clear()
	var forged := _stranger(t, host["port"], "join_forged", JSON.stringify({"join_token": "not-a-token"}).to_utf8_buffer())
	forged.auth_callback = func(_id: int, data: PackedByteArray) -> void: told.append(JSON.parse_string(data.get_string_from_utf8()))
	t.check(await _wait_until(t, func() -> bool: return not told.is_empty(), 3.0), "told")
	t.equal(told[0].get("refused") if not told.is_empty() else null, FlockJoinChecks.JOIN_TOKEN_INVALID)
	t.equal(JSON.parse_string(host["http"].bodies[VERIFY]), {"token": "not-a-token"})
	t.check(await _wait_until(t, func() -> bool: return host["api"].get_authenticating_peers().is_empty(), 3.0), "dropped")
	t.equal(host["joined"].size(), 0)
	DirectSuite.new()._drop_api(t, forged, "join_forged")

	t.test("a host that holds the player without answering refuses it after the hold, saying so")
	var silent := DirectSuite.new()._api(t, "join_silent_host")
	silent.auth_callback = func(_id: int, _data: PackedByteArray) -> void: pass
	var silent_peer := ENetMultiplayerPeer.new()
	var silent_port := DirectSuite._free_port()
	silent_peer.create_server(silent_port)
	silent.multiplayer_peer = silent_peer
	var player := await _holding(t, FRIEND, {"mode": "direct", "address": "127.0.0.1", "port": silent_port})
	player["api"] = DirectSuite.new()._api(t, "join_player")
	player["name"] = "join_player"
	var result: FlockResult = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 6.0)
	t.equal(result.error_code(), FlockError.JOIN_REFUSED)
	t.check(result.error.message.contains("did not let this player in within 2.5 seconds"), result.error.message)
	_drop(t, player)
	DirectSuite.new()._drop_api(t, silent, "join_silent_host")
	_drop(t, host)


# ── The SceneMultiplayer's own settings ──────────────────────────────────────

func _settings(t) -> void:
	t.section("Join verification: the SceneMultiplayer's settings")
	var kit := await _holding(t, HOST)
	var held: FlockMultiplayerSession = kit["held"]

	t.test("the checks hold the auth step while the peer runs, then put back what the game had")
	var api := DirectSuite.new()._api(t, "join_settings")
	api.auth_timeout = 5.0
	var result: FlockResult = await t.await_request(held.start_multiplayer(DirectSuite._free_port(), api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.check(FlockJoinChecks.is_ours(api), "the SDK's auth_callback")
	t.equal(api.auth_timeout, 2.5, "the hold set (shortened in tests from 10)")
	api.multiplayer_peer.close()
	await t.settle()
	t.check(not api.auth_callback.is_valid(), "auth_callback put back")
	t.equal(api.auth_timeout, 5.0, "auth_timeout put back")
	t.check(FlockJoinChecks._running.is_empty(), "nothing kept")

	t.test("a game's own peer set in its place also takes the checks off")
	api.multiplayer_peer = OfflineMultiplayerPeer.new()
	result = await t.await_request(held.start_multiplayer(DirectSuite._free_port(), api), 5.0)
	t.check(result.ok)
	api.multiplayer_peer = OfflineMultiplayerPeer.new()
	await t.settle()
	t.check(not api.auth_callback.is_valid())
	(result.value as MultiplayerPeer).close()

	t.test("an auth_callback the game set since is left alone")
	result = await t.await_request(held.start_multiplayer(DirectSuite._free_port(), api), 5.0)
	var games := func(_id: int, _data: PackedByteArray) -> void: pass
	api.auth_callback = games
	api.multiplayer_peer.close()
	await t.settle()
	t.check(api.auth_callback == games, "the game's own kept")
	api.auth_callback = Callable()

	t.test("an auth_callback of the game's own is refused with invalid_argument, naming approve_joining_player")
	api.multiplayer_peer = OfflineMultiplayerPeer.new()
	api.auth_callback = games
	kit["http"].calls.clear()
	result = await t.await_request(held.start_multiplayer(DirectSuite._free_port(), api))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.fix.contains("approve_joining_player"), result.error.fix)
	t.equal(kit["http"].calls.size(), 0, "nothing sent")
	api.auth_callback = Callable()

	t.test("a player's start on an API with the game's own auth_callback is refused before asking for a token")
	var listening_first := await _host(t, [{"text": _verified(FRIEND)}], "join_settings_first")
	var refused_player := await _player(t, listening_first, FRIEND, "join_settings_refused")
	refused_player["api"].auth_callback = games
	result = await t.await_request(refused_player["held"].start_multiplayer(7777, refused_player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(refused_player["http"].count(MINT), 0, "no token asked")
	refused_player["api"].auth_callback = Callable()
	_drop(t, refused_player)
	_drop(t, listening_first)

	t.test("an auth_callback the game sets while a player's start waits for its token is kept, and the start refused")
	var listening := await _host(t, [{"text": _verified(FRIEND)}], "join_settings_host")
	var joining := await _player(t, listening)
	joining["http"].routes[MINT] = [{"text": _minted(TOKEN), "held": true}]
	var starting: FlockRequest = joining["held"].start_multiplayer(7777, joining["api"])
	t.check(await _wait_until(t, func() -> bool: return joining["http"].count(MINT) == 1, 3.0), "the token asked")
	joining["api"].auth_callback = games
	joining["http"].release()
	result = await t.await_request(starting, 5.0)
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(joining["api"].auth_callback == games, "the game's own not overwritten")
	t.check(not joining["api"].multiplayer_peer is ENetMultiplayerPeer, "no peer started")
	joining["api"].auth_callback = Callable()
	_drop(t, joining)
	_drop(t, listening)

	t.test("a MultiplayerAPI that is not a SceneMultiplayer is refused with invalid_argument")
	var custom := MultiplayerAPIExtension.new()
	result = await t.await_request(held.start_multiplayer(DirectSuite._free_port(), custom))
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.message.contains("SceneMultiplayer"), result.error.message)
	DirectSuite.new()._drop_api(t, api, "join_settings")
	DirectSuite.new()._free(kit)

	t.test("a player whose join token Flock will not give fails with the server's code, starting nothing")
	var player := await _holding(t, FRIEND, {"mode": "direct", "address": "127.0.0.1", "port": DirectSuite._free_port()})
	player["http"].routes[MINT] = [_refused(403, "multiplayer.kicked", "You were removed from this session and cannot rejoin it")]
	var player_api := DirectSuite.new()._api(t, "join_settings_player")
	result = await t.await_request(player["held"].start_multiplayer(7777, player_api))
	t.equal(result.error_code(), FlockError.MULTIPLAYER_KICKED)
	t.check(not player_api.multiplayer_peer is ENetMultiplayerPeer, "no peer started")
	t.check(not player_api.auth_callback.is_valid(), "no checks installed")
	DirectSuite.new()._drop_api(t, player_api, "join_settings_player")
	DirectSuite.new()._free(player)


## A game's check on an object of its own, freed in one test.
class LetEveryoneIn extends RefCounted:
	func check(_peer_id: int, _player_id: String) -> bool:
		return true
