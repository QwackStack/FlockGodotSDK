extends RefCounted

## Local players: several players signed in at once on one machine, each through
## a sign-in and a connection of their own.
##
## Built on a standalone client (the autoload's script, `.new()`, never in the
## tree), so nothing here reaches the network: every path tested either refuses
## before sending or changes state in memory. The live proof is the tester's
## `--flock-name-leaderboard` run.


func run(t) -> void:
	t.section("Local players")

	t.test("adding a local player before initialize() gives nothing")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	t.check(client.add_local_player() == null)

	client.initialize(_config())
	var main_http: FlockHttpClient = client.http()

	t.test("each local player gets a connection of their own, set up like the main one")
	var first: FlockLocalPlayer = client.add_local_player()
	var second: FlockLocalPlayer = client.add_local_player()
	t.check(first != null and second != null)
	t.check(first._http != main_http and second._http != main_http and first._http != second._http)
	t.equal(first._http.api_url, main_http.api_url)
	t.equal(first._http.api_key, main_http.api_key)
	t.equal(first._http.game_version_id, main_http.game_version_id)
	t.equal(first._http.max_attempts, main_http.max_attempts)
	t.equal(first._http.offline_latch_seconds, main_http.offline_latch_seconds)

	t.test("a local player's reads ask their own connection whether the server is reachable")
	main_http._arm_offline()
	t.check(main_http.is_likely_offline() and not first._http.is_likely_offline())
	t.check(not first.player._cache._is_likely_offline.call(), "the main connection being offline must not make a local player's reads offline")
	main_http._clear_offline()
	t.equal(client._local_players.size(), 2)

	t.test("a local player's sign-in changes no one else's, and is not raised on Flock.events")
	var main_sign_ins := [0]
	var local_sign_ins := [0]
	client.events.authenticated.connect(func(_info) -> void: main_sign_ins[0] += 1)
	first.events.authenticated.connect(func(_info) -> void: local_sign_ins[0] += 1)
	first._session.adopt({"player_id": "player-one", "access_token": "token-one", "refresh_token": "refresh-one"})
	first.auth._announce("device")
	await t.settle()
	t.equal(first.player_id(), "player-one")
	t.check(first.is_signed_in())
	t.check(not second.is_signed_in(), "the other local player must stay signed out")
	t.check(not client.session().is_signed_in(), "the main player must stay signed out")
	t.check(first._http.has_bearer() and not second._http.has_bearer() and not main_http.has_bearer(),
		"the token must ride only on the signed-in player's own connection")
	t.equal(local_sign_ins[0], 1)
	t.equal(main_sign_ins[0], 0)

	t.test("a removed local player refuses calls, saying how to fix it")
	var removed: FlockResult = await t.await_request(client.remove_local_player(second))
	t.check(removed.ok)
	t.equal(client._local_players.size(), 1)
	var after: FlockResult = await t.await_request(second.auth.login_with_device("device-two"))
	t.equal(after.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(after.error.message.contains("remove_local_player"))
	t.check(after.error.hint().contains("add_local_player"))
	t.check(not second.is_signed_in())
	# A call that checks for a signed-in player before sending gives the same
	# cause and fix, not "sign in first".
	var guarded: FlockResult = await t.await_request(second.player.get_my_data_by_template("template-1"))
	t.equal(guarded.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(guarded.error.hint().contains("add_local_player"), "a guarded call must name the fix too")

	t.test("closing a connection fails what was still waiting for a slot")
	var waiting_connection: FlockHttpClient = first._http
	var queued := FlockRequest.new()
	waiting_connection._queue.append({"request": queued})
	waiting_connection.close("closed for the test", "a fix")
	var queued_result: FlockResult = await t.await_request(queued)
	t.equal(queued_result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(waiting_connection._queue.size(), 0)

	t.test("removing a local player twice is refused, with a fix")
	var twice: FlockResult = await t.await_request(client.remove_local_player(second))
	t.equal(twice.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(not twice.error.hint().is_empty())

	t.test("a removed player's connection is freed once nothing holds the player")
	var spare: FlockLocalPlayer = client.add_local_player()
	var spare_connection: FlockHttpClient = spare._http
	await t.await_request(client.remove_local_player(spare))
	t.check(is_instance_valid(spare_connection), "still held through the player, so it must stay")
	spare = null
	client._free_unused_connections()
	await t.settle()
	t.check(not is_instance_valid(spare_connection), "nothing holds the player any more, so it must go")

	t.test("a local player signing in as the main player is refused, and the main sign-in keeps the new tokens")
	client.session().adopt({"player_id": "shared-player", "access_token": "main-old", "refresh_token": "main-old-refresh"})
	var twin: FlockLocalPlayer = client.add_local_player()
	var twin_answer := FlockRequest.new()
	var twin_signing_in: FlockRequest = twin.auth._authenticate(twin_answer, "device")
	twin_answer.complete(FlockResult.success(
		{"player_id": "shared-player", "access_token": "newest", "refresh_token": "newest-refresh"}))
	var refused: FlockResult = await t.await_request(twin_signing_in)
	t.equal(refused.error_code(), FlockError.PLAYER_ALREADY_SIGNED_IN)
	t.check(not refused.error.hint().is_empty())
	t.check(not twin.auth.is_signed_in(), "the refused local player must stay signed out")
	t.equal(client.session()._refresh_token, "newest-refresh",
		"the server now holds only the newest refresh token, so the main sign-in must carry it")
	t.equal(client.session().player_id(), "shared-player")

	t.test("two local players as the same player: the second is refused, the first keeps the new tokens")
	var other_answer := FlockRequest.new()
	var other_signing_in: FlockRequest = twin.auth._authenticate(other_answer, "device")
	other_answer.complete(FlockResult.success(
		{"player_id": "player-one", "access_token": "one-newest", "refresh_token": "one-newest-refresh"}))
	var second_as_one: FlockResult = await t.await_request(other_signing_in)
	t.equal(second_as_one.error_code(), FlockError.PLAYER_ALREADY_SIGNED_IN)
	t.equal(first._session._refresh_token, "one-newest-refresh")

	t.test("a local player signing in as a player no one here is signed in as is let in")
	var own_answer := FlockRequest.new()
	var own_signing_in: FlockRequest = twin.auth._authenticate(own_answer, "device")
	own_answer.complete(FlockResult.success(
		{"player_id": "player-three", "access_token": "three", "refresh_token": "three-refresh"}))
	var let_in: FlockResult = await t.await_request(own_signing_in)
	t.check(let_in.ok and twin.auth.player_id() == "player-three")
	# Signed out in memory first: this client is not in the tree, so a sign-out
	# that tried to tell the server could not send.
	client.session().forget_tokens_in_memory()
	twin._session.forget_tokens_in_memory()
	await t.await_request(client.remove_local_player(twin))

	t.test("a local player not signed in yet is told to sign in through their own auth")
	var fresh: FlockLocalPlayer = client.add_local_player()
	var unsigned: FlockResult = await t.await_request(fresh.player.get_my_data_by_template("template-1"))
	t.equal(unsigned.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(unsigned.error.hint().contains("login_with_device"), "the fix must name the local player's own sign-in")
	t.check(not unsigned.error.hint().contains("try_restore_session"), "a local player has nothing saved to restore")

	t.test("a sign-in answered after removal does not sign the player back in")
	var answer_on_its_way := FlockRequest.new()
	var signing_in: FlockRequest = fresh.auth._authenticate(answer_on_its_way, "device")
	await t.await_request(client.remove_local_player(fresh))
	answer_on_its_way.complete(FlockResult.success(
		{"player_id": "late-player", "access_token": "late-token", "refresh_token": "late-refresh"}))
	var late: FlockResult = await t.await_request(signing_in)
	t.equal(late.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(not fresh.auth.is_signed_in() and fresh.auth.player_id().is_empty())
	t.check(not fresh._http.has_bearer())

	t.test("initializing again ends every local player")
	client.initialize(_config())
	t.equal(client._local_players.size(), 0)
	t.check(not first.is_signed_in(), "a sign-in made under the old config must end")
	t.equal(first.player_id(), "")
	t.check(not first._http.has_bearer())
	var stale: FlockResult = await t.await_request(first.leaderboard.get_by_name("Board"))
	t.equal(stale.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(stale.error.message.contains("initialized again"), "the cause must be the new initialize, not a removal")
	var restored: FlockResult = await t.await_request(first.auth.try_restore_session())
	t.check(restored.ok and restored.value == false, "an ended local player has no sign-in to restore")

	client.free()


func _config() -> FlockConfig:
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_session = false
	return config
