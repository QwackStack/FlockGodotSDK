extends RefCounted

## Local players: several players signed in at once on one machine, each through
## a sign-in and a connection of their own.
##
## Built on a standalone client (the autoload's script, `.new()`, never in the
## tree), so nothing here reaches the network: every path tested either refuses
## before sending or changes state in memory. The live proof is the tester's
## `--flock-name-leaderboard` run.


const AuthSuite := preload("res://tests/test_auth.gd")
const _REFUSED := '{"detail":{"code":"player.invalid_refresh_token","message":"Invalid or expired refresh token"}}'


func run(t) -> void:
	t.section("Local players")

	t.test("adding a local player before initialize() gives nothing")
	var client: Node = load("res://addons/flock/core/flock_client.gd").new()
	t.check(client.add_local_player() == null)

	client.initialize(_config(t))
	var main_http: FlockHttpClient = client._http

	t.test("each local player gets a connection of their own, set up like the main one")
	var first: FlockLocalPlayer = client.add_local_player()
	var second: FlockLocalPlayer = client.add_local_player()
	t.check(first != null and second != null)
	t.check(first._http != main_http and second._http != main_http and first._http != second._http)
	t.equal(first._http.api_url, main_http.api_url)
	t.equal(first._http.api_key, main_http.api_key)
	t.equal(first._http.game_version_id, main_http.game_version_id)
	t.equal(first._http.max_attempts, main_http.max_attempts)
	t.equal(first._http.offline_grace_seconds, main_http.offline_grace_seconds)

	t.test("a local player's reads ask their own connection whether the server is reachable")
	main_http._arm_offline()
	t.check(main_http.is_likely_offline() and not first._http.is_likely_offline())
	t.check(not first.player._cache._is_likely_offline.call(), "the main connection being offline must not make a local player's reads offline")
	main_http._clear_offline()
	t.equal(client._local_players.size(), 2)

	t.test("a local player's sign-in changes no one else's, and is not raised on Flock.events")
	var main_sign_ins := [0]
	var local_sign_ins := [0]
	client.events.signed_in.connect(func(_info) -> void: main_sign_ins[0] += 1)
	first.events.signed_in.connect(func(_info) -> void: local_sign_ins[0] += 1)
	first._session.adopt({"player_id": "player-one", "access_token": "token-one", "refresh_token": "refresh-one"})
	first.auth._announce("device")
	await t.settle()
	t.equal(first.player_id(), "player-one")
	t.check(first.is_signed_in())
	t.check(not second.is_signed_in(), "the other local player must stay signed out")
	t.check(not client._session.is_signed_in(), "the main player must stay signed out")
	t.check(first._http.has_bearer() and not second._http.has_bearer() and not main_http.has_bearer(),
		"the token must ride only on the signed-in player's own connection")
	t.equal(local_sign_ins[0], 1)
	t.equal(main_sign_ins[0], 0)

	t.test("a removed local player refuses calls, saying how to fix it")
	var removed: FlockResult = await t.await_request(client.remove_local_player(second))
	t.check(removed.ok)
	t.equal(client._local_players.size(), 1)
	var after: FlockResult = await t.await_request(second.auth.sign_in_with_device("device-two"))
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
	client._session.adopt({"player_id": "shared-player", "access_token": "main-old", "refresh_token": "main-old-refresh"})
	var twin: FlockLocalPlayer = client.add_local_player()
	var twin_answer := FlockRequest.new()
	var twin_signing_in: FlockRequest = twin.auth._authenticate(twin_answer, "device")
	twin_answer._complete(FlockResult.success(
		{"player_id": "shared-player", "access_token": "newest", "refresh_token": "newest-refresh"}))
	var refused: FlockResult = await t.await_request(twin_signing_in)
	t.equal(refused.error_code(), FlockError.PLAYER_ALREADY_SIGNED_IN)
	t.check(not refused.error.hint().is_empty())
	t.check(not twin.auth.is_signed_in(), "the refused local player must stay signed out")
	t.equal(client._session._refresh_token, "newest-refresh",
		"the server now holds only the newest refresh token, so the main sign-in must carry it")
	t.equal(client._session.player_id(), "shared-player")

	t.test("two local players as the same player: the second is refused, the first keeps the new tokens")
	var other_answer := FlockRequest.new()
	var other_signing_in: FlockRequest = twin.auth._authenticate(other_answer, "device")
	other_answer._complete(FlockResult.success(
		{"player_id": "player-one", "access_token": "one-newest", "refresh_token": "one-newest-refresh"}))
	var second_as_one: FlockResult = await t.await_request(other_signing_in)
	t.equal(second_as_one.error_code(), FlockError.PLAYER_ALREADY_SIGNED_IN)
	t.equal(first._session._refresh_token, "one-newest-refresh")

	t.test("a local player signing in as a player no one here is signed in as is let in")
	var own_answer := FlockRequest.new()
	var own_signing_in: FlockRequest = twin.auth._authenticate(own_answer, "device")
	own_answer._complete(FlockResult.success(
		{"player_id": "player-three", "access_token": "three", "refresh_token": "three-refresh"}))
	var let_in: FlockResult = await t.await_request(own_signing_in)
	t.check(let_in.ok and twin.auth.player_id() == "player-three")
	# Signed out in memory first: this client is not in the tree, so a sign-out
	# that tried to tell the server could not send.
	client._session.forget_tokens_in_memory()
	twin._session.forget_tokens_in_memory()
	await t.await_request(client.remove_local_player(twin))

	t.test("a removed player's late sign-in as a player held here still hands the new tokens over")
	var main_session: FlockSession = client._session
	main_session.adopt({"player_id": "held-player", "access_token": "held-old", "refresh_token": "held-old-refresh"})
	var leaving: FlockLocalPlayer = client.add_local_player()
	var leaving_answer := FlockRequest.new()
	var leaving_signing_in: FlockRequest = leaving.auth._authenticate(leaving_answer, "device")
	await t.await_request(client.remove_local_player(leaving))
	leaving_answer._complete(FlockResult.success(
		{"player_id": "held-player", "access_token": "held-newest", "refresh_token": "held-newest-refresh"}))
	var leaving_result: FlockResult = await t.await_request(leaving_signing_in)
	t.equal(leaving_result.error_code(), FlockError.NOT_SIGNED_IN, "the removed player stays removed")
	t.equal(main_session._refresh_token, "held-newest-refresh",
		"the server replaced the held player's token all the same, so the holder must carry the new one")

	t.test("a handover keeps the holder's sign-in going, renewals on their way included")
	var sign_in_number: int = main_session._times_signed_in
	main_session.take_handed_over_tokens(
		{"player_id": "held-player", "access_token": "handed", "refresh_token": "handed-refresh"})
	t.equal(main_session._times_signed_in, sign_in_number, "a handover is not a new sign-in")
	# A renewal sent with the replaced token, refused by the server: the holder
	# carries on with the handed-over pair.
	var refused_renewal := FlockRequest.new()
	main_session._finish_refresh(refused_renewal, FlockResult.failure(FlockError.make(
		"player.invalid_refresh_token", "Invalid or expired refresh token", 401)),
		sign_in_number, "held-newest-refresh", "held-player")
	var refused_result: FlockResult = await t.await_request(refused_renewal)
	t.check(refused_result.ok, "a renewal refused after a handover must not end the sign-in")
	t.check(main_session.is_signed_in() and main_session._refresh_token == "handed-refresh")
	# A renewal the server answered before the handover's sign-in replaced it: the
	# handed-over pair is the newer one and stays.
	var answered_renewal := FlockRequest.new()
	main_session._finish_refresh(answered_renewal, FlockResult.success(
		{"player_id": "held-player", "access_token": "renewed", "refresh_token": "renewed-refresh"}),
		sign_in_number, "held-newest-refresh", "held-player")
	var answered_result: FlockResult = await t.await_request(answered_renewal)
	t.check(answered_result.ok)
	t.equal(main_session._refresh_token, "handed-refresh", "a renewal answered after a handover must not overwrite it")
	main_session.forget_tokens_in_memory()

	t.test("two sign-ins as one player whose answers cross: the pair held before is tried when the last one is refused")
	var crossed_http = AuthSuite.RouteFake.new()
	crossed_http.configure("https://api.example.test", "key-123", "gv-1")
	t.root.add_child(crossed_http)
	crossed_http.routes = {"/token/refresh": [{"status": 401, "text": _REFUSED},
		{"text": '{"player_id":"p","access_token":"renewed","refresh_token":"renewed-refresh"}'}]}
	var crossed_events := FlockEvents.new()
	var expired := [0]
	crossed_events.sign_in_expired.connect(func() -> void: expired[0] += 1)
	var crossed := FlockSession.new(crossed_http, crossed_events, FlockTokenStore.new())
	crossed.adopt({"player_id": "p", "access_token": "first", "refresh_token": "first-refresh"})
	# The server made "older" first and "newer" second; the answers arrive the other way round.
	crossed.take_handed_over_tokens({"player_id": "p", "access_token": "newer", "refresh_token": "newer-refresh"})
	crossed.take_handed_over_tokens({"player_id": "p", "access_token": "older", "refresh_token": "older-refresh"})
	t.check((await t.await_request(crossed.refresh())).ok, "the pair the server still takes was not tried")
	t.check(crossed_http.bodies["/token/refresh"].contains("newer-refresh"), crossed_http.bodies["/token/refresh"])
	await t.settle()
	t.check(crossed.is_signed_in() and crossed._refresh_token == "renewed-refresh" and expired[0] == 0)

	t.test("and after a restart too: the pair held before is saved with the sign-in")
	var disk := FlockTokenStore.new()
	var first_launch := FlockSession.new(crossed_http, crossed_events, disk)
	first_launch.adopt({"player_id": "p", "access_token": "newer", "refresh_token": "newer-refresh"})
	first_launch.adopt({"player_id": "p", "access_token": "older", "refresh_token": "older-refresh"})
	var next_launch := FlockSession.new(crossed_http, crossed_events, disk)
	t.check(next_launch.restore_from_store())
	crossed_http.routes["/token/refresh"] = [{"status": 401, "text": _REFUSED},
		{"text": '{"player_id":"p","access_token":"renewed","refresh_token":"renewed-refresh"}'}]
	t.check((await t.await_request(next_launch.refresh())).ok)
	t.check(crossed_http.bodies["/token/refresh"].contains("newer-refresh"), crossed_http.bodies["/token/refresh"])
	t.check(not disk.read_tokens().has(FlockTokenStore.KEY_HELD_BEFORE), "a renewed sign-in keeps no older pair")
	crossed_http.set_bearer(crossed._access_token)

	t.test("the counter-case: with both refused the sign-in ends, after one more try and no loop")
	crossed.take_handed_over_tokens({"player_id": "p", "access_token": "last", "refresh_token": "last-refresh"})
	crossed_http.routes["/token/refresh"] = [{"status": 401, "text": _REFUSED}]
	crossed_http.calls.clear()
	t.check(not (await t.await_request(crossed.refresh())).ok)
	await t.settle()
	t.equal(crossed_http.count("/token/refresh"), 2)
	t.check(not crossed.is_signed_in() and expired[0] == 1)

	t.test("signing in again as the same player on one session is covered too")
	crossed.adopt({"player_id": "p", "access_token": "newer", "refresh_token": "newer-refresh"})
	crossed.adopt({"player_id": "p", "access_token": "older", "refresh_token": "older-refresh"})
	t.equal(crossed._pair_held_before.get("refresh_token"), "newer-refresh")
	crossed.adopt({"player_id": "q", "access_token": "other", "refresh_token": "other-refresh"})
	t.equal(crossed._pair_held_before, {}, "another player's pair is never tried")
	crossed_http.queue_free()

	t.test("a sign-in answered after initialize() keeps the saved sign-in of the same player working")
	for asked_by_main in [false, true]:
		var store := FlockTokenStore.new()
		client.set_token_store(store)
		client._session.adopt({"player_id": "saved", "access_token": "old", "refresh_token": "old-refresh"}, "device")
		var asking: FlockAuthProvider = client.auth if asked_by_main else client.add_local_player().auth
		var duplicate := FlockRequest.new()
		var signing_in_twice: FlockRequest = asking._authenticate(duplicate, "device")
		client.initialize(_config(t))
		duplicate._complete(FlockResult.success(
			{"player_id": "saved", "access_token": "new", "refresh_token": "new-refresh"}))
		t.check(not (await t.await_request(signing_in_twice)).ok)
		t.equal(store.read_tokens().get("refresh_token"), "new-refresh",
			"asked by the %s player" % ["main" if asked_by_main else "local"])
		t.equal(store.read_tokens().get("auth_method"), "device")

		# Counter-cases: another player's answer, and one made with another API key.
		client._keep_tokens_for_the_same_player(
			{"player_id": "stranger", "access_token": "x", "refresh_token": "x-refresh"}, client._session._api_key_hash())
		client._keep_tokens_for_the_same_player(
			{"player_id": "saved", "access_token": "x", "refresh_token": "x-refresh"}, "another-key")
		t.equal(store.read_tokens().get("refresh_token"), "new-refresh")
	client.set_token_store(null)
	client.initialize(_config(t))

	t.test("a sign-in answered while its local player is being removed does not sign them in")
	var going: FlockLocalPlayer = client.add_local_player()
	var going_answer := FlockRequest.new()
	var going_signing_in: FlockRequest = going.auth._authenticate(going_answer, "device")
	going._session.adopt({"player_id": "going", "access_token": "g", "refresh_token": "g-refresh"})
	var signing_out_slowly := FlockRequest.new()
	going.auth._add_sign_out_step(func() -> FlockRequest: return signing_out_slowly)
	var removing: FlockRequest = client.remove_local_player(going)
	t.check(client._local_players_being_removed.has(going) and not going._http.is_closed(), "the removal must still be under way")
	going_answer._complete(FlockResult.success(
		{"player_id": "next", "access_token": "n", "refresh_token": "n-refresh"}))
	t.equal((await t.await_request(going_signing_in)).error_code(), FlockError.NOT_SIGNED_IN)
	t.check(going.player_id() != "next", "signed in as someone the removal's sign-out never ends")
	signing_out_slowly._complete(FlockResult.success())
	await t.await_request(removing)

	t.test("a removed local player's reads are not answered from what was saved while offline")
	var cut_off: FlockLocalPlayer = client.add_local_player()
	cut_off._http._arm_offline()
	t.check(cut_off.leaderboard._cache._is_likely_offline.call())
	cut_off._http.close("Removed.", "Add a new one.")
	t.check(not cut_off.leaderboard._cache._is_likely_offline.call())

	t.test("the main player signing in as a player a local player holds ends that local player")
	main_session = client._session
	var holding: FlockLocalPlayer = client.add_local_player()
	var told_signed_out := [0]
	holding.events.signed_out.connect(func() -> void: told_signed_out[0] += 1)
	holding._session.adopt({"player_id": "taken-player", "access_token": "local", "refresh_token": "local-refresh"})
	var bystander: FlockLocalPlayer = client.add_local_player()
	bystander._session.adopt({"player_id": "someone-else", "access_token": "other", "refresh_token": "other-refresh"})
	var main_answer := FlockRequest.new()
	var main_signing_in: FlockRequest = client.auth._authenticate(main_answer, "device")
	main_answer._complete(FlockResult.success(
		{"player_id": "taken-player", "access_token": "main", "refresh_token": "main-refresh"}))
	var main_result: FlockResult = await t.await_request(main_signing_in)
	t.check(main_result.ok, "the main sign-in goes through")
	t.equal(client._session.player_id(), "taken-player")
	t.check(not holding.is_signed_in() and not client._local_players.has(holding))
	await t.settle()
	t.equal(told_signed_out[0], 1, "the local player's own events say they were signed out")
	t.check(holding.events.signed_out.get_connections().is_empty(), "and then nothing holds the player")
	var after_main: FlockResult = await t.await_request(holding.leaderboard.get_standings("Board"))
	t.check(after_main.error.message.contains("main player signed in"), "the cause names the main sign-in")
	t.check(after_main.error.hint().contains("Flock.auth"), "the fix names the main player")
	t.check(bystander.is_signed_in() and client._local_players.has(bystander),
		"a local player signed in as someone else is left alone")
	client._session.forget_tokens_in_memory()
	bystander._session.forget_tokens_in_memory()
	await t.await_request(client.remove_local_player(bystander))

	t.test("a local player not signed in yet is told to sign in through their own auth")
	var fresh: FlockLocalPlayer = client.add_local_player()
	var unsigned: FlockResult = await t.await_request(fresh.player.get_my_data_by_template("template-1"))
	t.equal(unsigned.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(unsigned.error.hint().contains("sign_in_with_device"), "the fix must name the local player's own sign-in")
	t.check(not unsigned.error.hint().contains("restore_sign_in"), "a local player has nothing saved to restore")

	t.test("a sign-in answered after removal does not sign the player back in")
	var answer_on_its_way := FlockRequest.new()
	var signing_in: FlockRequest = fresh.auth._authenticate(answer_on_its_way, "device")
	await t.await_request(client.remove_local_player(fresh))
	answer_on_its_way._complete(FlockResult.success(
		{"player_id": "late-player", "access_token": "late-token", "refresh_token": "late-refresh"}))
	var late: FlockResult = await t.await_request(signing_in)
	t.equal(late.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(not fresh.auth.is_signed_in() and fresh.auth.player_id().is_empty())
	t.check(not fresh._http.has_bearer())

	t.test("initializing again while a removal is still signing out ends that player with its own cause")
	var still_leaving: FlockLocalPlayer = client.add_local_player()
	client._local_players.erase(still_leaving)
	client._local_players_being_removed.append(still_leaving)
	client.initialize(_config(t))
	var still_leaving_result: FlockResult = await t.await_request(still_leaving.leaderboard.get_standings("Board"))
	t.check(still_leaving_result.error.message.contains("initialized again"))
	t.equal(client._local_players_being_removed.size(), 0)

	t.test("initializing again ends every local player")
	client.initialize(_config(t))
	t.equal(client._local_players.size(), 0)
	t.check(not first.is_signed_in(), "a sign-in made under the old config must end")
	t.equal(first.player_id(), "")
	t.check(not first._http.has_bearer())
	var stale: FlockResult = await t.await_request(first.leaderboard.get_by_name("Board"))
	t.equal(stale.error_code(), FlockError.NOT_SIGNED_IN)
	t.check(stale.error.message.contains("initialized again"), "the cause must be the new initialize, not a removal")
	var restored: FlockResult = await t.await_request(first.auth.restore_sign_in())
	t.check(restored.ok and restored.value == false, "an ended local player has no sign-in to restore")

	client.free()


func _config(t) -> FlockConfig:
	var config: FlockConfig = t.client_config()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	# This client is never in the tree, so nothing may send: a main sign-in would
	# otherwise start an analytics session over a connection that cannot.
	config.analytics_enabled = false
	return config
