extends RefCounted

## A1 — auth core: JWT expiry, token store, session, the 401 seam, the provider.
##
## Runs entirely against a route-aware fake transport. Nothing here needs a
## server: the interesting behaviour is all policy — when to refresh, when to
## clear a session, when to retry — and policy should be provable without one.


## Feeds canned responses per route and records what was actually called.
##
## [b]Routes are matched by substring, so specific ones must be registered
## first.[/b] `/v1/player/login` is a prefix of `/v1/player/login/device`, so
## registering the short one first would swallow every device call and the tests
## would pass while asserting nothing. This is the same first-match-wins trap the
## canonical SDK's fake transport hit; [method _routes] encodes the ordering.
class RouteFake extends FlockHttpClient:
	## Route substring -> Array of canned responses, consumed in order. The last
	## entry repeats once the queue is down to one, so a route that always
	## answers the same way needs a single entry.
	var routes: Dictionary = {}

	## Route keys in call order — this is how "no request was sent" is proven.
	var calls: Array[String] = []

	## The bearer each call carried, in the order of [member calls].
	var bearers: Array[String] = []

	## The HTTP method of each call, in the order of [member calls]: a route's key
	## cannot tell a PATCH from a GET of the same address.
	var methods: Array[String] = []

	## Route key -> the JSON body last sent to it.
	var bodies: Dictionary = {}

	## The full URL of the most recent call, query string included. Bodies alone
	## cannot check a GET, whose parameters travel in the query.
	var last_url: String = ""

	## Answers whose canned entry carried `"held": true`, kept back until
	## [method release] — the way to make a reply land after one sent later.
	var held: Array = []

	## [b]Answers on a later frame, never inline.[/b] A fake that completes
	## synchronously cannot exercise single-flight at all: the in-flight handle
	## would be resolved and cleared before the second caller ever ran, so a
	## broken implementation that starts one exchange per caller would pass.
	## A real transport is asynchronous, and the fake has to be too.
	func _dispatch(state: Dictionary) -> void:
		var key := _match(str(state["url"]))
		calls.append(key)
		bearers.append(str(state.get("bearer", "")))
		methods.append(str((state["endpoint"] as Dictionary).get("method", "")))
		bodies[key] = str(state["body"])
		last_url = str(state["url"])

		var canned: Dictionary = {}
		var queue: Array = routes.get(key, [])
		if not queue.is_empty():
			canned = queue[0] if queue.size() == 1 else queue.pop_front()

		var answer := [state, int(canned.get("result_code", HTTPRequest.RESULT_SUCCESS)),
			int(canned.get("status", 200)), str(canned.get("text", ""))]
		if bool(canned.get("held", false)):
			held.append(answer)
			return
		_handle_exchange.call_deferred(answer[0], answer[1], answer[2], answer[3])

	## Delivers the oldest held answer and no other, so a test can run a caller in
	## the gap between two answers that are both on their way. [method release]
	## delivers them all at once, which leaves no such gap.
	func release_oldest() -> void:
		if held.is_empty():
			return
		var answer: Array = held.pop_front()
		_handle_exchange.call_deferred(answer[0], answer[1], answer[2], answer[3])

	## Delivers every held answer, in the order the requests were sent.
	func release() -> void:
		var pending := held.duplicate()
		held.clear()
		for answer in pending:
			_handle_exchange.call_deferred(answer[0], answer[1], answer[2], answer[3])

	func _match(url: String) -> String:
		for key in routes:
			if url.contains(key):
				return key
		return "UNMATCHED " + url

	func count(key: String) -> int:
		var n := 0
		for c in calls:
			if c == key:
				n += 1
		return n

	## The bearers the calls to [param key] carried, in order.
	func bearers_of(key: String) -> Array[String]:
		var sent: Array[String] = []
		for i in calls.size():
			if calls[i] == key:
				sent.append(bearers[i])
		return sent


## Exposes the protected send seam so the 401 behaviour can be driven directly.
class ProbeProvider extends FlockProviderBase:
	func call_route(key: String, authenticated: bool = true) -> FlockRequest:
		return _send(key, null, {}, {}, authenticated)


const LOGIN_DEVICE := "/v1/player/login/device"
## The key every kit here is configured with, as a saved sign-in carries it.
var _saved_key_hash := "key-123".sha256_text().substr(0, 16)
const LOGIN := "/v1/player/login"
const REGISTER_DEVICE := "/v1/player/register/device"
const REGISTER := "/v1/player/register"
const REFRESH := "/v1/player/token/refresh"
const REVOKE := "/v1/player/token/revoke"
const AUTH_TEST := "/v1/player/auth-test"


func run(t) -> void:
	_jwt(t)
	_token_store(t)
	await _session(t)
	await _refresh_seam(t)
	await _renewal_across_sign_ins(t)
	await _renewal_failures(t)
	await _renewal_across_clients(t)
	await _provider(t)
	await _retry_across_sign_ins(t)
	await _cancelled_during_renewal(t)
	await _renewal_beside_a_sign_in(t)
	await _sign_out_with_an_expired_token(t)
	await _renewal_handles(t)
	await _sign_in_advice(t)


## `player.invalid_login_credentials` means something else for each way in, so the
## fix names the call for that way in (Godot-47: a device was told its password was wrong).
func _sign_in_advice(t) -> void:
	const STEAM := "/v1/player/login/steam"
	var refused := {"status": 400,
		"text": '{"detail":{"code":"player.invalid_login_credentials","message":"Invalid login credentials"}}'}
	var cases := [
		["device", LOGIN_DEVICE, "register_with_device()"],
		["email", LOGIN, "register_with_email(email, password)"],
		["steam", STEAM, "link_oauth(\"steam\", token)"],
	]
	for case in cases:
		t.test("an unknown %s sign-in names the call that registers it" % [case[0]])
		var kit := _kit(t)
		var http: RouteFake = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = {case[1]: [refused]}
		var request: FlockRequest
		match case[0]:
			"device": request = auth.sign_in_with_device("dev-unknown")
			"email": request = auth.sign_in_with_email("a@b.c", "wrong")
			"steam": request = auth.sign_in_with_steam("ticket")
		var result: FlockResult = await t.await_request(request)
		t.equal(result.error_code(), "player.invalid_login_credentials", "the server's code is kept")
		t.check(result.error.hint().contains(case[2]),
			"the fix names %s: %s" % [case[2], result.error.hint()])
		http.queue_free()

	t.test("the counter-case: another code keeps its own advice")
	var other_kit := _kit(t)
	var other_http: RouteFake = other_kit["http"]
	var other_auth := FlockAuthProvider.new(other_http, other_kit["session"], other_kit["events"])
	other_http.routes = {LOGIN_DEVICE: [{"status": 403,
		"text": '{"detail":{"code":"player.banned","message":"Banned"}}'}]}
	var banned: FlockResult = await t.await_request(other_auth.sign_in_with_device("dev-1"))
	t.equal(banned.error.hint(), FlockErrorHints.for_failure(banned.error),
		"only invalid_login_credentials gets the sign-in advice")
	t.check(not banned.error.hint().contains("register_with_device"), "and it is not the device advice")
	other_http.queue_free()


# ── FlockJwt ─────────────────────────────────────────────────────────────────

func _jwt(t) -> void:
	t.section("FlockJwt")

	t.test("reads the exp claim out of a well-formed token")
	t.equal(FlockJwt.expires_at(_token(1893456000.0)), 1893456000.0)

	t.test("a token with no exp claim reports no expiry")
	var no_exp := "h.%s.s" % [_b64({"sub": "p-1"})]
	t.equal(FlockJwt.expires_at(no_exp), FlockJwt.NO_EXPIRY)

	t.test("malformed input reports no expiry rather than raising")
	for bad in ["", "not-a-jwt", "only.two", "a.b.c.d", "h.!!!not-base64!!!.s"]:
		t.equal(FlockJwt.expires_at(bad), FlockJwt.NO_EXPIRY, "input: " + bad)

	t.test("a payload that is not an object reports no expiry")
	t.equal(FlockJwt.expires_at("h.%s.s" % [_b64_raw("[1,2,3]")]), FlockJwt.NO_EXPIRY)

	t.test("a non-numeric exp reports no expiry")
	t.equal(FlockJwt.expires_at("h.%s.s" % [_b64({"exp": "soon"})]), FlockJwt.NO_EXPIRY)

	t.test("an expired token is reported expired")
	t.check(FlockJwt.is_expired(_token(Time.get_unix_time_from_system() - 60.0)))

	t.test("a live token is not reported expired")
	t.check(not FlockJwt.is_expired(_token(Time.get_unix_time_from_system() + 3600.0)))

	t.test("leeway expires a token that would die mid-flight")
	var nearly := _token(Time.get_unix_time_from_system() + 10.0)
	t.check(FlockJwt.is_expired(nearly, 30.0), "10s left, 30s leeway")
	t.check(not FlockJwt.is_expired(nearly, 0.0), "10s left, no leeway")

	t.test("an unreadable expiry is treated as NOT expired")
	# The cheaper mistake: letting it through costs one rejected request, while
	# assuming expiry would burn a refresh on every unreadable token.
	t.check(not FlockJwt.is_expired("garbage"))

	t.test("claims come back as a dictionary")
	var claims := FlockJwt.decode_claims(_token(123.0))
	t.equal(claims.get("sub"), "p-1")


# ── FlockTokenStore ──────────────────────────────────────────────────────────

func _token_store(t) -> void:
	t.section("FlockTokenStore (in-memory default)")

	var store := FlockTokenStore.new()

	t.test("a fresh store holds nothing")
	t.check(store.read_tokens().is_empty())

	t.test("written tokens read back")
	t.check(store.write_tokens({FlockTokenStore.KEY_ACCESS_TOKEN: "a", FlockTokenStore.KEY_PLAYER_ID: "p1"}))
	t.equal(store.read_tokens()[FlockTokenStore.KEY_ACCESS_TOKEN], "a")

	t.test("read_tokens hands back a copy, not the store's own dictionary")
	# Otherwise a caller mutating the result would silently rewrite the session.
	var taken := store.read_tokens()
	taken[FlockTokenStore.KEY_ACCESS_TOKEN] = "tampered"
	t.equal(store.read_tokens()[FlockTokenStore.KEY_ACCESS_TOKEN], "a")

	t.test("clear forgets everything")
	store.clear_tokens()
	t.check(store.read_tokens().is_empty())

	t.test("the default store declares itself non-persistent")
	# A2 replaces it; until then the SDK can say plainly that a restore will find
	# nothing rather than reporting a mysterious empty result.
	t.check(not store.is_persistent())


# ── FlockSession ─────────────────────────────────────────────────────────────

func _session(t) -> void:
	t.section("FlockSession")

	var kit := _kit(t)
	var session: FlockSession = kit["session"]
	var http: RouteFake = kit["http"]

	t.test("a fresh session is signed out")
	t.check(not session.is_signed_in())
	t.equal(session.player_id(), "")

	t.test("adopting a login response signs in and arms the bearer")
	var token_changes := session._token_change_count()
	t.check(session.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL))
	t.check(session.is_signed_in())
	t.equal(session.player_id(), "p-1")
	t.equal(session.auth_method(), FlockAuthInfo.METHOD_EMAIL)
	t.check(http.has_bearer(), "the transport must carry the token after sign-in")
	t.check(session._token_change_count() > token_changes, "the token-change count must move on every token change")

	t.test("adopting persists to the token store")
	t.equal(session.store().read_tokens()[FlockTokenStore.KEY_PLAYER_ID], "p-1")

	t.test("a response with no access token is rejected outright")
	# Half-signed-in is the state to avoid: a player id with no usable token.
	t.check(not session.adopt({"player_id": "p-2"}))
	t.check(not session.adopt("not a dictionary"))
	t.equal(session.player_id(), "p-1", "a rejected adopt must not disturb the live session")

	t.test("clear wipes the session, the bearer and the store")
	session.clear()
	t.check(not session.is_signed_in())
	t.check(not http.has_bearer())
	t.check(session.store().read_tokens().is_empty())

	t.test("restoring from an empty store reports nothing to restore")
	t.check(not session.restore_from_store())

	t.test("restoring from a populated store arms the session without a call")
	session.store().write_tokens({
		FlockTokenStore.KEY_PLAYER_ID: "p-9",
		FlockTokenStore.KEY_ACCESS_TOKEN: _token(Time.get_unix_time_from_system() + 3600.0),
		FlockTokenStore.KEY_REFRESH_TOKEN: "r-9",
		FlockTokenStore.KEY_AUTH_METHOD: FlockAuthInfo.METHOD_DEVICE,
		FlockTokenStore.KEY_API_KEY_HASH: _saved_key_hash,
	})
	var before := http.calls.size()
	t.check(session.restore_from_store())
	t.equal(session.player_id(), "p-9")
	t.check(http.has_bearer())
	t.equal(http.calls.size(), before, "restoring must not touch the network")

	# Owner-55 (2026-11-29): a sign-in belongs to the API key it was made with.
	# Restored under another key, every call would go out as a player that game
	# does not have (analytics sends the player id in the body).
	t.test("a sign-in saved under another API key or by an older SDK is not restored")
	for saved_under in ["key-456", ""]:
		var kit_other := _kit(t)
		var tokens := _stored("p-2", 3600.0)
		if saved_under.is_empty():
			tokens.erase(FlockTokenStore.KEY_API_KEY_HASH)
		else:
			tokens[FlockTokenStore.KEY_API_KEY_HASH] = saved_under.sha256_text().substr(0, 16)
		kit_other["store"].write_tokens(tokens)
		var auth_other := FlockAuthProvider.new(kit_other["http"], kit_other["session"], kit_other["events"])
		var restored: FlockResult = await t.await_request(auth_other.restore_sign_in())
		var label: String = saved_under if not saved_under.is_empty() else "no key saved"
		t.check(restored.ok and restored.value == false, "%s: nothing restored" % label)
		t.check(not kit_other["session"].is_signed_in(), "%s: nobody signed in" % label)
		t.check(not kit_other["http"].has_bearer(), "%s: no token on the transport" % label)
		t.equal(kit_other["http"].calls.size(), 0, "%s: nothing sent" % label)
		t.equal(str(kit_other["store"].read_tokens().get(FlockTokenStore.KEY_PLAYER_ID, "")), "p-2",
			"%s: the session itself deletes nothing" % label)

	t.test("the counter-case: the same key at another address is restored")
	# A backend moved to a new address with the same key keeps its players; and the
	# tester's offline steps re-initialize with a dead address and expect the sign-in.
	var kit_same := _kit(t)
	kit_same["http"].configure("https://moved.example.test", " key-123 ")
	kit_same["store"].write_tokens(_stored("p-3", 3600.0))
	t.check(kit_same["session"].restore_from_store(), "another address, spaces around the same key")
	t.equal(kit_same["session"].player_id(), "p-3")

	t.test("the session itself refuses another key's sign-in, whoever asks it to restore")
	var kit_direct := _kit(t)
	var foreign := _stored("p-5", 3600.0)
	foreign[FlockTokenStore.KEY_API_KEY_HASH] = "key-456".sha256_text().substr(0, 16)
	kit_direct["store"].write_tokens(foreign)
	t.check(not kit_direct["session"].restore_from_store(), "restore_from_store refuses it")
	t.check(not kit_direct["session"].is_signed_in())

	t.test("a renewal does not take a pair saved under another key")
	# Another copy of the game on another key saved a newer pair for this player id:
	# it is not this session's sign-in to carry on with.
	var kit_renew := _kit(t)
	kit_renew["session"].adopt(_login_payload("p-6", -60.0), FlockAuthInfo.METHOD_EMAIL)
	var elsewhere := _stored("p-6", 3600.0)
	elsewhere[FlockTokenStore.KEY_REFRESH_TOKEN] = "r-saved-under-another-key"
	elsewhere[FlockTokenStore.KEY_API_KEY_HASH] = "key-456".sha256_text().substr(0, 16)
	kit_renew["store"].write_tokens(elsewhere)
	t.check(not kit_renew["session"]._take_a_newer_saved_sign_in("r-p-6"), "another key's pair is not taken")
	elsewhere[FlockTokenStore.KEY_API_KEY_HASH] = _saved_key_hash
	kit_renew["store"].write_tokens(elsewhere)
	t.check(kit_renew["session"]._take_a_newer_saved_sign_in("r-p-6"), "the counter-case: this key's pair is taken")

	t.test("a sign-in is saved with its key's hash, never the key")
	var kit_saved := _kit(t)
	kit_saved["session"].adopt(_login_payload("p-4", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	t.equal(str(kit_saved["store"].read_tokens().get(FlockTokenStore.KEY_API_KEY_HASH, "")), _saved_key_hash)
	t.check(not JSON.stringify(kit_saved["store"].read_tokens()).contains("key-123"), "the key itself is never saved")


# ── Refresh ──────────────────────────────────────────────────────────────────

func _refresh_seam(t) -> void:
	t.section("FlockSession (refresh)")

	t.test("refreshing without a session fails without sending anything")
	var kit := _kit(t)
	var session: FlockSession = kit["session"]
	var http: RouteFake = kit["http"]
	var refused: FlockResult = await t.await_request(session.refresh())
	t.check(not refused.ok)
	t.equal(refused.error.code, FlockError.NOT_SIGNED_IN)
	t.equal(http.calls.size(), 0)

	t.test("a successful refresh adopts the new token and raises sign_in_renewed")
	var kit2 := _kit(t)
	var session2: FlockSession = kit2["session"]
	var events2: FlockEvents = kit2["events"]
	var http2: RouteFake = kit2["http"]
	var refreshed := {"n": 0}
	events2.sign_in_renewed.connect(func() -> void: refreshed["n"] += 1)
	session2.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http2.routes = {REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var token_changes2 := session2._token_change_count()
	var ok: FlockResult = await t.await_request(session2.refresh())
	await t.settle()
	t.check(ok.ok)
	t.check(session2._token_change_count() > token_changes2)
	t.equal(refreshed["n"], 1)
	t.check(not session2.is_access_token_expired(), "the new token should be live")

	t.test("the refresh body carries player_id and refresh_token")
	var sent: Dictionary = JSON.parse_string(http2.bodies[REFRESH])
	t.equal(sent["player_id"], "p-1")
	t.equal(sent["refresh_token"], "r-p-1")

	t.test("a rejected refresh clears the session and raises sign_in_expired")
	var kit3 := _kit(t)
	var session3: FlockSession = kit3["session"]
	var events3: FlockEvents = kit3["events"]
	var expired := {"n": 0}
	events3.sign_in_expired.connect(func() -> void: expired["n"] += 1)
	session3.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit3["http"].routes = {REFRESH: [{"status": 401, "text": ""}]}
	var rejected: FlockResult = await t.await_request(session3.refresh())
	await t.settle()
	t.check(not rejected.ok)
	t.check(not session3.is_signed_in(), "a refresh token the server rejects will not start working")
	t.equal(expired["n"], 1)

	t.test("an unreachable refresh does NOT clear the session")
	# The request may never have arrived. Retiring the tokens on a transport
	# failure would sign a player out for walking into a lift.
	var kit4 := _kit(t)
	var session4: FlockSession = kit4["session"]
	var events4: FlockEvents = kit4["events"]
	var expired4 := {"n": 0}
	events4.sign_in_expired.connect(func() -> void: expired4["n"] += 1)
	session4.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit4["http"].max_attempts = 1
	kit4["http"].routes = {REFRESH: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var lost: FlockResult = await t.await_request(session4.refresh())
	await t.settle()
	t.check(not lost.ok)
	t.check(session4.is_signed_in(), "the session must survive a request that never arrived")
	t.equal(expired4["n"], 0, "sign_in_expired must not fire for a network failure")

	t.test("concurrent refreshes share one exchange")
	# Single-flight. GDScript cannot interleave two callers between the null
	# check and the assignment, so no lock is involved -- but the second caller
	# must still attach to the first handle rather than starting its own.
	var kit5 := _kit(t)
	var session5: FlockSession = kit5["session"]
	var http5: RouteFake = kit5["http"]
	session5.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	var sign_in_number_before_renewals := session5._sign_in_number()
	http5.routes = {REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var first := session5.refresh()
	var second := session5.refresh()
	var r1: FlockResult = await t.await_request(first)
	var r2: FlockResult = await t.await_request(second)
	t.check(r1.ok)
	t.check(r2.ok, "the attached caller must see the same outcome")
	t.equal(http5.count(REFRESH), 1, "two callers, one exchange")

	t.test("a refresh after the first completes starts a new exchange")
	# The single-flight guard must release, or the session could never refresh
	# twice in one run.
	http5.routes = {REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 7200.0))}]}
	await t.await_request(session5.refresh())
	t.equal(http5.count(REFRESH), 2)

	t.test("renewing twice inside one sign-in keeps the same sign-in number")
	# The counter must answer "is this the same signed-in player", so a renewal
	# must not move it. If it did, the second renewal of a sign-in would discard
	# its own answer.
	t.equal(session5._sign_in_number(), sign_in_number_before_renewals, "one sign-in, however many renewals")

	t.test("no two sessions in one process share a sign-in number")
	# A party made under one session must not pass for a sign-in of the session a
	# token store swap or a re-initialize put in its place.
	var other_session := FlockSession.new(kit5["http"], FlockEvents.new(), FlockTokenStore.new())
	other_session.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	t.check(other_session._sign_in_number() != session5._sign_in_number(),
		"%d and %d" % [other_session._sign_in_number(), session5._sign_in_number()])


# ── A renewal answered after the player it was sent for has gone ─────────────
#
# The session that sent a renewal may not be the session its answer lands in: a
# sign-out, another player signing in, or a restored session can all come first.
# Applying such an answer signs the player who left back in over whoever is here
# now; refusing one signs the player who is here now out. Every test holds the
# answer back with `"held": true` and releases it after the transition, which is
# the only way to put a real transition inside the window.

func _renewal_across_sign_ins(t) -> void:
	t.section("FlockSession (a renewal answered after its sign-in ended)")

	t.test("an answer that lands after a sign-out takes nothing and raises nothing")
	var kit := _kit(t)
	var session: FlockSession = kit["session"]
	var events: FlockEvents = kit["events"]
	var http: RouteFake = kit["http"]
	var seen := {"refreshed": 0, "expired": 0}
	events.sign_in_renewed.connect(func() -> void: seen["refreshed"] += 1)
	events.sign_in_expired.connect(func() -> void: seen["expired"] += 1)
	session.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var renewing := session.refresh()
	session.clear()
	http.release()
	var answered: FlockResult = await t.await_request(renewing)
	await t.settle()
	t.check(not answered.ok, "the caller is told its sign-in ended")
	t.equal(answered.error.code, FlockError.NOT_SIGNED_IN)
	t.check(not session.is_signed_in(), "a signed-out player must not be signed back in")
	t.equal(seen["refreshed"], 0, "nothing was renewed")
	t.equal(seen["expired"], 0, "and nothing expired")

	t.test("the counter-case: the same held answer is taken when nobody signed out")
	# Without this, a guard that discarded every held answer would pass above.
	var kit2 := _kit(t)
	var session2: FlockSession = kit2["session"]
	var events2: FlockEvents = kit2["events"]
	var http2: RouteFake = kit2["http"]
	var renewed2 := {"n": 0}
	events2.sign_in_renewed.connect(func() -> void: renewed2["n"] += 1)
	session2.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http2.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var renewing2 := session2.refresh()
	http2.release()
	var taken: FlockResult = await t.await_request(renewing2)
	await t.settle()
	t.check(taken.ok, "a held answer for the player still signed in is taken")
	t.check(not session2.is_access_token_expired(), "with its new token live")
	t.equal(renewed2["n"], 1)

	t.test("an answer that lands after another player signed in is not applied to them")
	# The defect this ticket exists for: one player's renewal overwriting the
	# next player's tokens, in memory, on the transport and on disk.
	var kit3 := _kit(t)
	var session3: FlockSession = kit3["session"]
	var http3: RouteFake = kit3["http"]
	var store3: FlockTokenStore = kit3["store"]
	session3.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http3.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var for_first_player := session3.refresh()
	session3.clear()
	session3.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http3.release()
	await t.await_request(for_first_player)
	await t.settle()
	t.equal(session3.player_id(), "p-2", "the player signed in now stays signed in")
	var kept: Dictionary = store3.read_tokens()
	t.equal(str(kept.get(FlockTokenStore.KEY_PLAYER_ID, "")), "p-2",
		"and the saved sign-in is still theirs, not the earlier player's")
	t.equal(str(kept.get(FlockTokenStore.KEY_REFRESH_TOKEN, "")), "r-p-2")

	t.test("a refusal that lands after another player signed in does not sign them out")
	# The same window, the other answer: a 401 for a token that was never this
	# player's must not clear their session or raise sign_in_expired at them.
	var kit4 := _kit(t)
	var session4: FlockSession = kit4["session"]
	var events4: FlockEvents = kit4["events"]
	var http4: RouteFake = kit4["http"]
	var expired4 := {"n": 0}
	events4.sign_in_expired.connect(func() -> void: expired4["n"] += 1)
	session4.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http4.routes = {REFRESH: [{"held": true, "status": 401, "text": ""}]}
	var refused_for_first := session4.refresh()
	session4.clear()
	session4.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http4.release()
	await t.await_request(refused_for_first)
	await t.settle()
	t.check(session4.is_signed_in(), "the player signed in now is still signed in")
	t.equal(session4.player_id(), "p-2")
	t.equal(expired4["n"], 0, "sign_in_expired must not be raised at a player who was never refused")

	t.test("the counter-case: a refusal for the player still signed in does clear and raise")
	var kit5 := _kit(t)
	var session5: FlockSession = kit5["session"]
	var events5: FlockEvents = kit5["events"]
	var expired5 := {"n": 0}
	events5.sign_in_expired.connect(func() -> void: expired5["n"] += 1)
	session5.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit5["http"].routes = {REFRESH: [{"held": true, "status": 401, "text": ""}]}
	var refused_for_current := session5.refresh()
	kit5["http"].release()
	await t.await_request(refused_for_current)
	await t.settle()
	t.check(not session5.is_signed_in(), "a refusal of the current player's token does end their sign-in")
	t.equal(expired5["n"], 1)

	t.test("an answer that lands after a restored session is discarded")
	# Restoring reads a saved pair that may be another player's than the one in
	# memory, so it is a sign-in of its own.
	var kit6 := _kit(t)
	var session6: FlockSession = kit6["session"]
	var http6: RouteFake = kit6["http"]
	var store6: FlockTokenStore = kit6["store"]
	session6.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http6.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var before_restore := session6.refresh()
	store6.write_tokens(_stored("p-3", 3600.0))
	t.check(session6.restore_from_store(), "a saved sign-in is there to restore")
	http6.release()
	var after: FlockResult = await t.await_request(before_restore)
	await t.settle()
	t.check(not after.ok)
	t.equal(session6.player_id(), "p-3", "the restored player stays")

	t.test("a renewal started after a player change does not attach to the earlier one")
	# Attaching would hand the new player's caller an answer that is about to be
	# discarded, and leave their own renewal unsent.
	var kit7 := _kit(t)
	var session7: FlockSession = kit7["session"]
	var http7: RouteFake = kit7["http"]
	session7.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http7.routes = {REFRESH: [
		{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))},
		{"held": true, "text": JSON.stringify(_login_payload("p-2", 7200.0))},
	]}
	var earlier := session7.refresh()
	session7.clear()
	session7.adopt(_login_payload("p-2", -60.0), FlockAuthInfo.METHOD_EMAIL)
	var later := session7.refresh()
	t.equal(http7.count(REFRESH), 2, "the new player's renewal is sent, not attached to the old one")

	t.test("a discarded answer does not release the renewal that is still in flight")
	# The handle is released by the renewal that registered it and no other.
	# Only the earlier, discarded answer is delivered here, so the later renewal
	# is still on its way when the next caller arrives: it must attach to that
	# one rather than start a third exchange.
	http7.release_oldest()
	await t.settle()
	var discarded: FlockResult = await t.await_request(earlier)
	t.check(not discarded.ok, "the earlier player's answer was discarded")
	var attached := session7.refresh()
	t.equal(http7.count(REFRESH), 2,
		"the caller attached to the renewal still in flight instead of sending a third")

	http7.release()
	var applied: FlockResult = await t.await_request(later)
	await t.settle()
	t.check(applied.ok, "the later renewal is the one applied")
	t.check((await t.await_request(attached)).ok, "and the attached caller sees its outcome")
	t.equal(session7.player_id(), "p-2")

	t.test("restoring the pair already held does not send the same token twice")
	# Restoring what this session is already on is the same sign-in. Calling it a
	# new one would push the renewal in flight out of it, so the next caller would
	# send the same refresh token again — and the server, having answered one of
	# them, refuses the other and ends a sign-in nothing was wrong with.
	var kit8 := _kit(t)
	var session8: FlockSession = kit8["session"]
	var http8: RouteFake = kit8["http"]
	var store8: FlockTokenStore = kit8["store"]
	var expired8 := {"n": 0}
	kit8["events"].sign_in_expired.connect(func() -> void: expired8["n"] += 1)
	session8.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	store8.write_tokens(_stored("p-1", -60.0))
	http8.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var first_renewal := session8.refresh()
	t.check(session8.restore_from_store(), "the saved pair is this session's own")
	var joined := session8.refresh()
	t.equal(http8.count(REFRESH), 1, "one renewal, not two sends of one refresh token")
	http8.release()
	t.check((await t.await_request(first_renewal)).ok)
	t.check((await t.await_request(joined)).ok, "the second caller joined the first")
	await t.settle()
	t.check(session8.is_signed_in(), "and nobody was signed out")
	t.equal(expired8["n"], 0)

	t.test("the counter-case: restoring somebody else's pair is a sign-in of its own")
	var kit9 := _kit(t)
	var session9: FlockSession = kit9["session"]
	var http9: RouteFake = kit9["http"]
	session9.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit9["store"].write_tokens(_stored("p-9", 3600.0))
	http9.routes = {REFRESH: [
		{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))},
		{"held": true, "text": JSON.stringify(_login_payload("p-9", 3600.0))},
	]}
	var for_p1 := session9.refresh()
	t.check(session9.restore_from_store())
	session9.refresh()
	t.equal(http9.count(REFRESH), 2, "a different player means a renewal of its own")
	http9.release()
	t.check(not (await t.await_request(for_p1)).ok, "and the earlier player's answer is discarded")

	t.test("a session replaced by the client keeps the saved sign-in and ends its own")
	# What a new initialize() or a swapped token store does to the session it
	# drops. The sign-in has to end, or a renewal on its way writes the old
	# player's tokens through the transport and store the new session shares.
	var kit10 := _kit(t)
	var session10: FlockSession = kit10["session"]
	session10.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	var sign_in_before := session10._sign_in_number()
	session10.forget_tokens_in_memory()
	t.check(not session10.is_signed_in(), "the sign-in is over for the session being dropped")
	t.check(session10._sign_in_number() > sign_in_before, "so its renewals stop being its own")
	t.check(not kit10["store"].read_tokens().is_empty(),
		"but the saved sign-in stays, because the session replacing it restores that")

	t.test("the counter-case: signing out does delete the saved sign-in")
	var kit11 := _kit(t)
	kit11["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	kit11["session"].clear()
	t.check(kit11["store"].read_tokens().is_empty(), "a sign-out leaves nothing saved")

	t.test("a discarded renewal saves its live pair where the dead one is still saved")
	# The server rotated the pair as it answered, so what was sent is already dead.
	# Where the save still holds that dead pair, the next launch would restore it,
	# be refused and sign the player out — so the live pair is written there.
	var kit12 := _kit(t)
	var session12: FlockSession = kit12["session"]
	var store12: FlockTokenStore = kit12["store"]
	session12.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit12, "p-1", "r-p-1-renewed")
	var dropped := session12.refresh()
	session12.forget_tokens_in_memory()
	kit12["http"].release()
	t.check(not (await t.await_request(dropped)).ok, "the answer itself is still discarded")
	await t.settle()
	t.equal(str(store12.read_tokens().get(FlockTokenStore.KEY_REFRESH_TOKEN, "")), "r-p-1-renewed",
		"the saved sign-in now holds the pair that works")

	t.test("the counter-case: it writes nothing where somebody else's pair is saved")
	var kit13 := _kit(t)
	var session13: FlockSession = kit13["session"]
	var store13: FlockTokenStore = kit13["store"]
	session13.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit13, "p-1", "r-p-1-renewed")
	var dropped13 := session13.refresh()
	session13.clear()
	store13.write_tokens(_stored("p-7", 3600.0))
	kit13["http"].release()
	await t.await_request(dropped13)
	await t.settle()
	t.equal(str(store13.read_tokens().get(FlockTokenStore.KEY_REFRESH_TOKEN, "")), "r-p-7",
		"the other player's saved sign-in is left exactly as it was")


## A held renewal answering with a new pair for [param player_id], whose refresh
## token is [param renewed_refresh_token] rather than the one that was sent.
func http_routes_renewing(kit: Dictionary, player_id: String, renewed_refresh_token: String) -> void:
	var renewed := _login_payload(player_id, 3600.0)
	renewed["refresh_token"] = renewed_refresh_token
	(kit["http"] as RouteFake).routes = {REFRESH: [{"held": true, "text": JSON.stringify(renewed)}]}


# ── What ends a sign-in when a renewal fails ─────────────────────────────────
#
# Only the server refusing the token. Everything else keeps it, because throwing
# away a refresh token that still works signs a player out over an outage that
# would have passed — and a backend restart answers every lapsed player at once.

func _renewal_failures(t) -> void:
	t.section("FlockSession (what ends a sign-in)")

	for answer in [
		{"status": 503, "what": "a server restarting"},
		{"status": 500, "what": "a server error"},
		{"status": 502, "what": "a gateway answering for it"},
		{"status": 429, "what": "a rate limit"},
		{"status": 404, "what": "a route that is not there"},
		{"status": 200, "text": "<html>sign in to the wifi</html>", "what": "a captive portal"},
		# The route never answers 403, so one came from something in front of the server.
		{"status": 403, "what": "a 403 carrying no code"},
		{"status": 403, "text": '{"detail":{"code":"request.forbidden","message":"Forbidden"}}',
			"what": "a coded 403"},
	]:
		t.test("%s does not sign the player out" % [answer["what"]])
		var kit := _kit(t)
		var session: FlockSession = kit["session"]
		var expired := {"n": 0}
		kit["events"].sign_in_expired.connect(func() -> void: expired["n"] += 1)
		session.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
		kit["http"].max_attempts = 1
		kit["http"].routes = {REFRESH: [{"status": answer["status"], "text": str(answer.get("text", ""))}]}
		var failed: FlockResult = await t.await_request(session.refresh())
		await t.settle()
		t.check(not failed.ok, "the renewal still reports its failure")
		t.check(session.is_signed_in(), "but the player keeps a refresh token that may still work")
		t.check(not kit["store"].read_tokens().is_empty(), "and the saved sign-in survives")
		t.equal(expired["n"], 0, "sign_in_expired must not fire for an outage")

	t.test("the counter-case: the route's refusal code and a 401 carrying no code each end the sign-in")
	for refusal in ['{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}', ""]:
		var kit2 := _kit(t)
		var session2: FlockSession = kit2["session"]
		var expired2 := {"n": 0}
		kit2["events"].sign_in_expired.connect(func() -> void: expired2["n"] += 1)
		session2.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
		kit2["http"].max_attempts = 1
		kit2["http"].routes = {REFRESH: [{"status": 401, "text": refusal}]}
		await t.await_request(session2.refresh())
		await t.settle()
		t.check(not session2.is_signed_in(), "a 401 of '%s' means that token will never work again" % [refusal])
		t.equal(expired2["n"], 1, "and the game is told once, for '%s'" % [refusal])


# ── The 401 seam and the provider ────────────────────────────────────────────

func _provider(t) -> void:
	t.section("FlockProviderBase (401 seam)")

	t.test("a successful call passes straight through")
	var kit := _kit(t)
	var probe := ProbeProvider.new(kit["http"], kit["session"], kit["events"])
	kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	kit["http"].routes = {AUTH_TEST: [{"text": '{"sub":"p-1"}'}]}
	var fine: FlockResult = await t.await_request(probe.call_route("player_auth_test"))
	t.check(fine.ok)
	t.equal(kit["http"].count(REFRESH), 0, "no refresh should happen on a healthy call")

	t.test("a 401 refreshes once and retries the original call")
	var kit2 := _kit(t)
	var http2: RouteFake = kit2["http"]
	var probe2 := ProbeProvider.new(http2, kit2["session"], kit2["events"])
	kit2["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http2.max_attempts = 1
	http2.routes = {
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
		AUTH_TEST: [{"status": 401, "text": ""}, {"text": '{"sub":"p-1"}'}],
	}
	var recovered: FlockResult = await t.await_request(probe2.call_route("player_auth_test"))
	t.check(recovered.ok, "the retry should succeed")
	t.equal(http2.count(REFRESH), 1)
	t.equal(http2.count(AUTH_TEST), 2, "original call, then the retry")

	t.test("the retry is not itself retried on a second 401")
	# Otherwise a token the server will never accept becomes an infinite loop.
	var kit3 := _kit(t)
	var http3: RouteFake = kit3["http"]
	var probe3 := ProbeProvider.new(http3, kit3["session"], kit3["events"])
	kit3["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http3.max_attempts = 1
	http3.routes = {
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
		AUTH_TEST: [{"status": 401, "text": ""}],
	}
	var still_401: FlockResult = await t.await_request(probe3.call_route("player_auth_test"))
	t.check(not still_401.ok)
	t.equal(http3.count(REFRESH), 1, "exactly one refresh, however many rejections")
	t.equal(http3.count(AUTH_TEST), 2)

	t.test("a failed refresh reports the original rejection")
	var kit4 := _kit(t)
	var http4: RouteFake = kit4["http"]
	var probe4 := ProbeProvider.new(http4, kit4["session"], kit4["events"])
	kit4["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http4.max_attempts = 1
	http4.routes = {
		REFRESH: [{"status": 401, "text": ""}],
		AUTH_TEST: [{"status": 401, "text": ""}],
	}
	var dead: FlockResult = await t.await_request(probe4.call_route("player_auth_test"))
	t.check(not dead.ok)
	t.equal(dead.error.status, 401)

	t.test("a 403 does not trigger a refresh")
	# The token was understood; the player is not allowed. Refreshing changes
	# nothing and would hide a permissions bug behind a second failure.
	var kit5 := _kit(t)
	var http5: RouteFake = kit5["http"]
	var probe5 := ProbeProvider.new(http5, kit5["session"], kit5["events"])
	kit5["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http5.max_attempts = 1
	http5.routes = {AUTH_TEST: [{"status": 403, "text": ""}]}
	var forbidden: FlockResult = await t.await_request(probe5.call_route("player_auth_test"))
	t.check(not forbidden.ok)
	t.equal(http5.count(REFRESH), 0)

	t.test("an unauthenticated call never refreshes on 401")
	# A wrong password 401s. Refreshing there would report the wrong error.
	var kit6 := _kit(t)
	var http6: RouteFake = kit6["http"]
	var probe6 := ProbeProvider.new(http6, kit6["session"], kit6["events"])
	kit6["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http6.max_attempts = 1
	http6.routes = {AUTH_TEST: [{"status": 401, "text": ""}]}
	await t.await_request(probe6.call_route("player_auth_test", false))
	t.equal(http6.count(REFRESH), 0)

	t.test("a signed-out client does not refresh on 401")
	var kit7 := _kit(t)
	var http7: RouteFake = kit7["http"]
	var probe7 := ProbeProvider.new(http7, kit7["session"], kit7["events"])
	http7.max_attempts = 1
	http7.routes = {AUTH_TEST: [{"status": 401, "text": ""}]}
	await t.await_request(probe7.call_route("player_auth_test"))
	t.equal(http7.count(REFRESH), 0, "there is no refresh token to use")

	await _auth_provider(t)


func _auth_provider(t) -> void:
	t.section("FlockAuthProvider")

	t.test("email sign-in validates before sending anything")
	var kit := _kit(t)
	var auth := FlockAuthProvider.new(kit["http"], kit["session"], kit["events"])
	for bad in [["", "pw"], ["a@b.c", ""], ["", ""]]:
		var refused: FlockResult = await t.await_request(auth.sign_in_with_email(bad[0], bad[1]))
		t.check(not refused.ok)
		t.equal(refused.error.code, FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0, "a guard failure must not reach the network")

	t.test("email sign-in signs the session in and raises signed_in")
	var kit2 := _kit(t)
	var http2: RouteFake = kit2["http"]
	var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
	var seen := {"info": null}
	kit2["events"].signed_in.connect(func(info) -> void: seen["info"] = info)
	http2.routes = {LOGIN_DEVICE: [{}], LOGIN: [{"text": JSON.stringify(_login_payload("p-7", 3600.0))}]}
	var ok: FlockResult = await t.await_request(auth2.sign_in_with_email("a@b.c", "pw"))
	await t.settle()
	t.check(ok.ok)
	t.check(auth2.is_signed_in())
	t.equal(auth2.player_id(), "p-7")
	t.check(seen["info"] != null, "signed_in should have carried a payload")
	t.equal(seen["info"].player_id, "p-7")
	t.equal(seen["info"].method, FlockAuthInfo.METHOD_EMAIL)
	t.check(not seen["info"].restored)

	t.test("a sign-in completes with who signed in, the model signed_in carries, and no tokens")
	t.check(ok.value is FlockAuthInfo, "not the server's dictionary: %s" % [ok.value])
	t.check(ok.value == seen["info"], "the same model the signal carried")
	t.check(not str(ok.value).contains("access") and not "access_token" in ok.value,
		"no token reaches the game")

	t.test("checking the sign-in with the server completes with the player id it sees")
	http2.routes[AUTH_TEST] = [{"text": '{"sub":"p-7","email":"","permissions":[]}'}]
	var checked: FlockResult = await t.await_request(auth2.check_sign_in_with_server())
	t.equal(typeof(checked.value), TYPE_STRING, "a player id, not the server's dictionary")
	t.equal(str(checked.value), "p-7")
	t.test("the counter-case: an answer naming no player is not a player id")
	http2.routes[AUTH_TEST] = [{"text": '{"email":""}'}]
	var nameless: FlockResult = await t.await_request(auth2.check_sign_in_with_server())
	t.equal(nameless.error_code(), FlockError.INVALID_RESPONSE)

	t.test("the login body carries the login_type discriminator")
	var body: Dictionary = JSON.parse_string(http2.bodies[LOGIN])
	t.equal(body["login_type"], FlockAuthInfo.METHOD_EMAIL)
	t.equal(body["email"], "a@b.c")

	t.test("device sign-in hits the device route, not the generic one")
	# The route-shadowing check: /v1/player/login is a prefix of the device path.
	var kit3 := _kit(t)
	var http3: RouteFake = kit3["http"]
	var auth3 := FlockAuthProvider.new(http3, kit3["session"], kit3["events"])
	http3.routes = {
		LOGIN_DEVICE: [{"text": JSON.stringify(_login_payload("p-8", 3600.0))}],
		LOGIN: [{"status": 500, "text": ""}],
	}
	var device: FlockResult = await t.await_request(auth3.sign_in_with_device("dev-123"))
	t.check(device.ok)
	t.equal(http3.count(LOGIN_DEVICE), 1)
	t.equal(http3.count(LOGIN), 0)

	t.test("a game with no signing key is told once, not after every attempt")
	# 500 player.game_jwk_not_configured answers every sign-in the same until the
	# key is issued on the server. The counter-case: any other 500 is retried.
	for case in [["player.game_jwk_not_configured", 1], ["request.failed", 0]]:
		var kit_key := _kit(t)
		var http_key: RouteFake = kit_key["http"]
		http_key.retry_base_delay_seconds = 0.01
		var auth_key := FlockAuthProvider.new(http_key, kit_key["session"], kit_key["events"])
		http_key.routes = {LOGIN_DEVICE: [{"status": 500,
			"text": '{"detail":{"code":"%s","message":"x"}}' % case[0]}]}
		var refused: FlockResult = await t.await_request(auth_key.sign_in_with_device("dev-123"))
		t.equal(refused.error_code(), case[0])
		if case[1] == 1:
			t.equal(http_key.count(LOGIN_DEVICE), 1, "sent once")
		else:
			t.check(http_key.count(LOGIN_DEVICE) > 1, "another 500 is retried")

	t.test("the device body carries device_id and device_type")
	var device_body: Dictionary = JSON.parse_string(http3.bodies[LOGIN_DEVICE])
	t.equal(device_body["device_id"], "dev-123")
	t.equal(device_body["device_type"], OS.get_name())

	t.test("an optional display name is omitted when blank, not sent empty")
	var kit4 := _kit(t)
	var http4: RouteFake = kit4["http"]
	var auth4 := FlockAuthProvider.new(http4, kit4["session"], kit4["events"])
	http4.routes = {REGISTER_DEVICE: [{"text": JSON.stringify(_login_payload("p-9", 3600.0))}], REGISTER: [{}]}
	await t.await_request(auth4.register_with_device("dev-1"))
	t.check(not JSON.parse_string(http4.bodies[REGISTER_DEVICE]).has("name"))
	await t.await_request(auth4.register_with_device("dev-1", "Ada"))
	t.equal(JSON.parse_string(http4.bodies[REGISTER_DEVICE])["name"], "Ada")

	t.test("restore with nothing stored succeeds with false")
	# "No stored session" is a first launch, not a failure -- the game branches
	# on the value, not on ok.
	var kit5 := _kit(t)
	var auth5 := FlockAuthProvider.new(kit5["http"], kit5["session"], kit5["events"])
	var restored := {"value": null}
	kit5["events"].sign_in_restored.connect(func(v: bool) -> void: restored["value"] = v)
	var none: FlockResult = await t.await_request(auth5.restore_sign_in())
	await t.settle()
	t.check(none.ok, "an absent session is not an error")
	t.equal(none.value, false)
	t.equal(restored["value"], false)

	t.test("restore of a live token signs in without refreshing")
	var kit6 := _kit(t)
	var http6: RouteFake = kit6["http"]
	var auth6 := FlockAuthProvider.new(http6, kit6["session"], kit6["events"])
	var announced := {"info": null}
	kit6["events"].signed_in.connect(func(info) -> void: announced["info"] = info)
	kit6["store"].write_tokens(_stored("p-5", 3600.0))
	var live: FlockResult = await t.await_request(auth6.restore_sign_in())
	await t.settle()
	t.check(live.ok)
	t.equal(live.value, true)
	t.equal(http6.count(REFRESH), 0, "a live token needs no refresh")
	t.equal(announced["info"].method, FlockAuthInfo.METHOD_SIGN_IN_RESTORE)
	t.check(announced["info"].restored, "a restored session is not a fresh credential")

	t.test("restore of an expired token refreshes first")
	# The one place the SDK reads exp: spending a refresh here beats starting a
	# session that is already dead.
	var kit7 := _kit(t)
	var http7: RouteFake = kit7["http"]
	var auth7 := FlockAuthProvider.new(http7, kit7["session"], kit7["events"])
	kit7["store"].write_tokens(_stored("p-6", -60.0))
	http7.routes = {REFRESH: [{"text": JSON.stringify(_login_payload("p-6", 3600.0))}]}
	var renewed: FlockResult = await t.await_request(auth7.restore_sign_in())
	await t.settle()
	t.check(renewed.ok)
	t.equal(renewed.value, true)
	t.equal(http7.count(REFRESH), 1)
	t.check(auth7.is_signed_in())

	t.test("restore reports false when the refresh is rejected")
	var kit8 := _kit(t)
	var http8: RouteFake = kit8["http"]
	var auth8 := FlockAuthProvider.new(http8, kit8["session"], kit8["events"])
	kit8["store"].write_tokens(_stored("p-6", -60.0))
	http8.max_attempts = 1
	http8.routes = {REFRESH: [{"status": 401, "text": ""}]}
	var dead: FlockResult = await t.await_request(auth8.restore_sign_in())
	await t.settle()
	t.check(dead.ok, "a dead stored session is still an answer, not an error")
	t.equal(dead.value, false)
	t.check(not auth8.is_signed_in())

	for outage in [{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0, "what": "no answer in time"},
			{"status": 503, "text": "", "what": "a server failure"}]:
		t.test("restore of an expired token whose renewal meets %s restores the player" % [outage["what"]])
		# Only a refusal ends a sign-in. The player plays offline, and a later call renews the token.
		var kit_off := _kit(t)
		var http_off: RouteFake = kit_off["http"]
		var auth_off := FlockAuthProvider.new(http_off, kit_off["session"], kit_off["events"])
		var heard := {"info": null, "restored": null}
		kit_off["events"].signed_in.connect(func(info) -> void: heard["info"] = info)
		kit_off["events"].sign_in_restored.connect(func(v: bool) -> void: heard["restored"] = v)
		kit_off["store"].write_tokens(_stored("p-6", -60.0))
		http_off.max_attempts = 1
		http_off.routes = {REFRESH: [outage]}
		var kept: FlockResult = await t.await_request(auth_off.restore_sign_in())
		await t.settle()
		t.equal(kept.value, true, "the player is restored")
		t.check(auth_off.is_signed_in() and auth_off.player_id() == "p-6")
		t.equal(heard["restored"], true)
		t.check(heard["info"] != null and heard["info"].method == FlockAuthInfo.METHOD_SIGN_IN_RESTORE,
			"and announced as a restore, as a live token is")
		t.check(not kit_off["store"].read_tokens().is_empty(), "and the saved sign-in is kept for the renewal")

	t.test("the counter-case: a saved sign-in with no refresh token to renew it is not restored")
	var kit_bare := _kit(t)
	var auth_bare := FlockAuthProvider.new(kit_bare["http"], kit_bare["session"], kit_bare["events"])
	var bare := _stored("p-6", -60.0)
	bare.erase(FlockTokenStore.KEY_REFRESH_TOKEN)
	kit_bare["store"].write_tokens(bare)
	var unrenewable: FlockResult = await t.await_request(auth_bare.restore_sign_in())
	t.equal(unrenewable.value, false)
	t.check(not auth_bare.is_signed_in() and not kit_bare["http"].has_bearer(),
		"answering false leaves no sign-in on the transport")
	t.equal(kit_bare["http"].count(REFRESH), 0, "and nothing was sent")

	t.test("sign-out clears locally even when the server call fails")
	# A player who pressed sign out ends up signed out; an unreachable server
	# does not get to veto that.
	var kit9 := _kit(t)
	var http9: RouteFake = kit9["http"]
	var auth9 := FlockAuthProvider.new(http9, kit9["session"], kit9["events"])
	var out := {"n": 0}
	kit9["events"].signed_out.connect(func() -> void: out["n"] += 1)
	kit9["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http9.max_attempts = 1
	http9.routes = {REVOKE: [{"status": 500, "text": ""}]}
	var revoked: FlockResult = await t.await_request(auth9.sign_out())
	await t.settle()
	t.check(not revoked.ok, "the result still reports what the server said")
	t.check(not auth9.is_signed_in(), "but the local session is gone regardless")
	t.check(not http9.has_bearer())
	t.equal(out["n"], 1)

	t.test("a sign-out deletes the saved sign-in before its steps and its revoke")
	# A game that quits straight after sign_out() must start signed out next launch.
	var kit_first := _kit(t)
	var http_first: RouteFake = kit_first["http"]
	var store_first: FlockTokenStore = kit_first["store"]
	var auth_first := FlockAuthProvider.new(http_first, kit_first["session"], kit_first["events"])
	kit_first["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	t.check(not store_first.read_tokens().is_empty(), "the precondition: the sign-in is saved")
	var seen_by_step := {"saved": null}
	auth_first._add_sign_out_step(func() -> void: seen_by_step["saved"] = not store_first.read_tokens().is_empty())
	http_first.routes = {REVOKE: [{"held": true, "text": '{"revoked":true}'}]}
	var leaving_first := auth_first.sign_out()
	await t.settle()
	t.equal(seen_by_step["saved"], false, "the release steps run with the save already gone")
	t.check(store_first.read_tokens().is_empty(), "and it is gone while the revoke is out")
	t.check(http_first.count(REVOKE) == 1 and not http_first.bearers_of(REVOKE)[0].is_empty(),
		"the revoke still carries the player's token, kept in memory")
	http_first.release()
	t.check((await t.await_request(leaving_first)).ok)
	t.check(not auth_first.is_signed_in())

	t.test("a revoke answered after another player signed in leaves that player signed in")
	var kit_switch := _kit(t)
	var http_switch: RouteFake = kit_switch["http"]
	var auth_switch := FlockAuthProvider.new(http_switch, kit_switch["session"], kit_switch["events"])
	var told := {"n": 0}
	kit_switch["events"].signed_out.connect(func() -> void: told["n"] += 1)
	kit_switch["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http_switch.max_attempts = 1
	http_switch.routes = {REVOKE: [{"status": 200, "held": true, "text": "{}"}]}
	var leaving := auth_switch.sign_out()
	await t.settle()
	kit_switch["session"].adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http_switch.release()
	await t.await_request(leaving)
	await t.settle()
	t.equal(kit_switch["session"].player_id(), "p-2", "the player who signed in since is still signed in")
	t.check(not kit_switch["store"].read_tokens().is_empty(), "and their sign-in is still saved")
	t.equal(told["n"], 0, "and nobody is told of a sign-out")

	t.test("a sign-in answered after Flock was initialized again says so, not that the answer was empty")
	var kit_late := _kit(t)
	var http_late: RouteFake = kit_late["http"]
	var auth_late := FlockAuthProvider.new(http_late, kit_late["session"], kit_late["events"])
	http_late.routes = {LOGIN_DEVICE: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var signing_in := auth_late.sign_in_with_device("dev-1")
	await t.settle()
	# What initialize() does to the session it replaces.
	kit_late["session"].forget_tokens_in_memory(true)
	http_late.release()
	var late: FlockResult = await t.await_request(signing_in)
	t.equal(late.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(late.error.fix if late.error != null else "", FlockSession.EARLIER_CLIENT_FIX,
		"with the fix that sends the game to the client in use now")

	t.test("the counter-case: a sign-in answered with no access token is still an invalid response")
	var kit_empty := _kit(t)
	var auth_empty := FlockAuthProvider.new(kit_empty["http"], kit_empty["session"], kit_empty["events"])
	kit_empty["http"].routes = {LOGIN_DEVICE: [{"text": '{"player_id":"p-1"}'}]}
	var empty: FlockResult = await t.await_request(auth_empty.sign_in_with_device("dev-1"))
	t.equal(empty.error_code(), FlockError.INVALID_RESPONSE)

	t.test("signing out when already signed out sends nothing")
	var kit10 := _kit(t)
	var auth10 := FlockAuthProvider.new(kit10["http"], kit10["session"], kit10["events"])
	var quiet: FlockResult = await t.await_request(auth10.sign_out())
	t.check(quiet.ok)
	t.equal(kit10["http"].calls.size(), 0)

	t.test("auth-test refuses to spend a request while signed out")
	var kit11 := _kit(t)
	var auth11 := FlockAuthProvider.new(kit11["http"], kit11["session"], kit11["events"])
	var guarded: FlockResult = await t.await_request(auth11.check_sign_in_with_server())
	t.check(not guarded.ok)
	t.equal(guarded.error.code, FlockError.NOT_SIGNED_IN)
	t.equal(kit11["http"].calls.size(), 0)

	t.test("device sign-in without a usable id names the platform limitation")
	var kit12 := _kit(t)
	var auth12 := FlockAuthProvider.new(kit12["http"], kit12["session"], kit12["events"])
	# Passing a blank id with none available is what web and iOS produce.
	if FlockAuthProvider.this_device_id().is_empty():
		var blank: FlockResult = await t.await_request(auth12.sign_in_with_device())
		t.check(not blank.ok)
		t.equal(blank.error.code, FlockError.INVALID_ARGUMENT)
	else:
		t.check(not FlockAuthProvider.this_device_id().is_empty(),
			"this platform has a device id, so the empty path cannot be driven here")
	t.check(FlockAuthProvider.device_type() == OS.get_name())

	t.test("on the Web the device id is empty without asking the engine, which would print an error")
	t.equal(FlockAuthProvider._device_id_on(true), "")
	t.equal(FlockAuthProvider._device_id_on(false), OS.get_unique_id(), "elsewhere it is the engine's id")
	t.equal(FlockAuthProvider.this_device_id(), FlockAuthProvider._device_id_on(OS.has_feature("web")))


# ── Helpers ──────────────────────────────────────────────────────────────────

## A transport, events hub, token store and session wired together the way the
## client wires them, so the tests exercise the real collaboration.
func _kit(t) -> Dictionary:
	var http := RouteFake.new()
	http.configure("https://api.example.test", "key-123")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var store := FlockTokenStore.new()
	return {
		"http": http,
		"events": events,
		"store": store,
		"session": FlockSession.new(http, events, store),
	}


## A login/refresh response body, with an access token expiring in
## [param expires_in] seconds (negative for one already dead).
func _login_payload(player_id: String, expires_in: float) -> Dictionary:
	return {
		"player_id": player_id,
		"access_token": _token(Time.get_unix_time_from_system() + expires_in),
		"refresh_token": "r-" + player_id,
	}


func _stored(player_id: String, expires_in: float) -> Dictionary:
	return {
		FlockTokenStore.KEY_PLAYER_ID: player_id,
		FlockTokenStore.KEY_ACCESS_TOKEN: _token(Time.get_unix_time_from_system() + expires_in),
		FlockTokenStore.KEY_REFRESH_TOKEN: "r-" + player_id,
		FlockTokenStore.KEY_AUTH_METHOD: FlockAuthInfo.METHOD_DEVICE,
		FlockTokenStore.KEY_API_KEY_HASH: _saved_key_hash,
	}


## A token shaped like a JWT: three dot-separated segments, payload base64url.
## The signature is never checked by the SDK and is not checked here either.
func _token(exp_unix: float) -> String:
	return "h.%s.s" % [_b64({"sub": "p-1", "exp": exp_unix})]


func _b64(claims: Dictionary) -> String:
	return _b64_raw(JSON.stringify(claims))


func _b64_raw(payload: String) -> String:
	return Marshalls.utf8_to_base64(payload).replace("+", "-").replace("/", "_").rstrip("=")


# ── A rejection answered after the player changed ────────────────────────────
#
# The same defect class as a renewal outliving its sign-in, one layer up. A call
# is sent as one player; its 401 can land after another player has signed in. The
# call must not be sent again then, because it would go as whoever is here now —
# reading or writing their data under a call the game made for somebody else.

func _retry_across_sign_ins(t) -> void:
	t.section("FlockProviderBase (a rejection answered after the player changed)")

	t.test("a rejection that lands after a player change is not sent again")
	var kit := _kit(t)
	var http: RouteFake = kit["http"]
	var session: FlockSession = kit["session"]
	var probe := ProbeProvider.new(http, session, kit["events"])
	session.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http.max_attempts = 1
	http.routes = {
		REFRESH: [{"text": JSON.stringify(_login_payload("p-2", 3600.0))}],
		AUTH_TEST: [{"held": true, "status": 401, "text": ""}, {"text": '{"sub":"p-2"}'}],
	}
	var asked_as_p1 := probe.call_route("player_auth_test")
	session.clear()
	session.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http.release()
	var answered: FlockResult = await t.await_request(asked_as_p1)
	await t.settle()
	t.check(not answered.ok, "the caller is told what its own call was answered")
	t.equal(answered.error.status, 401)
	t.equal(http.count(AUTH_TEST), 1, "the call was never sent again as the next player")
	t.equal(http.count(REFRESH), 0, "and no renewal was spent on them either")

	t.test("the counter-case: the same rejection inside one sign-in is retried")
	# Without this, a seam that simply stopped retrying would pass above.
	var kit2 := _kit(t)
	var http2: RouteFake = kit2["http"]
	var session2: FlockSession = kit2["session"]
	var probe2 := ProbeProvider.new(http2, session2, kit2["events"])
	session2.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http2.max_attempts = 1
	http2.routes = {
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
		AUTH_TEST: [{"held": true, "status": 401, "text": ""}, {"text": '{"sub":"p-1"}'}],
	}
	var asked := probe2.call_route("player_auth_test")
	http2.release()
	var recovered: FlockResult = await t.await_request(asked)
	await t.settle()
	t.check(recovered.ok, "the player is still the one who asked, so the call goes again")
	t.equal(http2.count(REFRESH), 1)
	t.equal(http2.count(AUTH_TEST), 2)


# ── A call cancelled while its sign-in is renewed ────────────────────────────
# The game was told the call was cancelled, so it must not be sent again once the
# renewal answers: a purchase sent then would charge the player all the same.

func _cancelled_during_renewal(t) -> void:
	t.section("FlockProviderBase (a call cancelled while its sign-in is renewed)")

	for cancelled in [true, false]:
		t.test("a call %s while the renewal is held is %s" % [
			["not cancelled", "cancelled"][int(cancelled)],
			["sent again once", "not sent again"][int(cancelled)]])
		var kit := _kit(t)
		var http: RouteFake = kit["http"]
		var probe := ProbeProvider.new(http, kit["session"], kit["events"])
		kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
		http.max_attempts = 1
		http.routes = {
			REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}],
			AUTH_TEST: [{"status": 401, "text": ""}, {"text": '{"sub":"p-1"}'}],
		}
		var asked := probe.call_route("player_auth_test")
		await t.settle()
		await t.settle()
		t.equal(http.count(REFRESH), 1, "the precondition: the renewal is on its way")
		if cancelled:
			asked.cancel()
		http.release()
		var answered: FlockResult = await t.await_request(asked)
		await t.settle()
		t.equal(http.count(AUTH_TEST), 1 if cancelled else 2)
		t.equal(answered.error_code() if cancelled else str(answered.ok),
			FlockError.CANCELLED if cancelled else "true")

	for cancelled in [true, false]:
		t.test("a call %s after another caller renewed the token is %s" % [
			["not cancelled", "cancelled"][int(cancelled)],
			["sent again once", "not sent again"][int(cancelled)]])
		var kit := _kit(t)
		var http: RouteFake = kit["http"]
		var session: FlockSession = kit["session"]
		var probe := ProbeProvider.new(http, session, kit["events"])
		session.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
		http.max_attempts = 1
		http.routes = {
			REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
			AUTH_TEST: [{"held": true, "status": 401, "text": ""}, {"text": '{"sub":"p-1"}'}],
		}
		var asked := probe.call_route("player_auth_test")
		await t.await_request(session.refresh())
		if cancelled:
			asked.cancel()
		http.release()
		await t.await_request(asked)
		await t.settle()
		t.equal(http.count(AUTH_TEST), 1 if cancelled else 2)
		t.equal(http.count(REFRESH), 1, "one renewal, the other caller's")


# ── A renewal answered on the frame another player signs in ──────────────────
# A call refused for an expired token waits for the renewal, and another player's
# sign-in can answer on the same frame. Sent again then, the call carries the next
# player's token: a sign-out's revoke would end their sign-in on the server.

func _renewal_beside_a_sign_in(t) -> void:
	t.section("FlockProviderBase (a renewal answered on the frame another player signs in)")

	for signs_in in [true, false]:
		t.test("a revoke whose renewal answers %s is %s" % [
			["alone", "beside another player's sign-in"][int(signs_in)],
			["sent again with the renewed token", "not sent again"][int(signs_in)]])
		var kit := _kit(t)
		var http: RouteFake = kit["http"]
		var session: FlockSession = kit["session"]
		var auth := FlockAuthProvider.new(http, session, kit["events"])
		var first := _tagged_payload("p-1", "first")
		var renewed := _tagged_payload("p-1", "renewed")
		var next := _tagged_payload("p-2", "next")
		session.adopt(first, FlockAuthInfo.METHOD_EMAIL)
		http.max_attempts = 1
		http.routes = {
			REVOKE: [{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Expired token."}}'},
				{"text": '{"revoked":true}'}],
			REFRESH: [{"held": true, "text": JSON.stringify(renewed)}],
			LOGIN: [{"held": true, "text": JSON.stringify(next)}],
		}
		var signing_out := auth.sign_out()
		for _frame in 20:
			if http.count(REFRESH) > 0:
				break
			await t.settle()
		t.equal(http.count(REFRESH), 1, "the precondition: the renewal is on its way")
		if signs_in:
			auth.sign_in_with_email("p2@example.test", "secret")
			for _frame in 20:
				if http.count(LOGIN) > 0:
					break
				await t.settle()
			t.equal(http.held.size(), 2, "the precondition: the renewal and the sign-in answer together")
		http.release()
		await t.await_request(signing_out)
		for _frame in 5:
			await t.settle()
		t.check(not http.bearers_of(REVOKE).has(next["access_token"]),
			"the next player's token was never revoked: %s" % [http.bearers_of(REVOKE)])
		if signs_in:
			t.equal(http.count(REVOKE), 1)
			t.equal(session.player_id(), "p-2", "and the next player is still signed in")
		else:
			t.equal(str(http.bearers_of(REVOKE)), str([first["access_token"], renewed["access_token"]]),
				"the counter-case: refused with the first token, sent again with the renewed one")
		http.queue_free()


## A sign-in answer whose access token says who it is for, so a test can tell which
## player's token a call carried.
func _tagged_payload(player_id: String, tag: String) -> Dictionary:
	var claims := {"sub": player_id, "exp": Time.get_unix_time_from_system() + 3600.0, "tag": tag}
	return {"player_id": player_id, "access_token": "h.%s.s" % [_b64(claims)], "refresh_token": "r-" + tag}


# ── A sign-out whose access token expired ────────────────────────────────────

func _sign_out_with_an_expired_token(t) -> void:
	t.section("FlockAuthProvider (a sign-out whose access token expired)")

	t.test("the revoke refused for an expired token is renewed and sent once more")
	var kit := _kit(t)
	var http: RouteFake = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	var told := {"n": 0}
	kit["events"].signed_out.connect(func() -> void: told["n"] += 1)
	kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http.max_attempts = 1
	http.routes = {
		REVOKE: [{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Expired token."}}'},
			{"text": '{"revoked":true}'}],
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
	}
	var out: FlockResult = await t.await_request(auth.sign_out())
	await t.settle()
	t.check(out.ok, "the second revoke was answered")
	t.equal(http.count(REVOKE), 2)
	t.equal(http.count(REFRESH), 1)
	t.check(not auth.is_signed_in() and kit["store"].read_tokens().is_empty(), "and the player is signed out")
	t.equal(told["n"], 1)

	t.test("the pair that renewal gives is not saved again while the revoke is out")
	var renewing_kit := _kit(t)
	var renewing_http: RouteFake = renewing_kit["http"]
	var renewing_auth := FlockAuthProvider.new(renewing_http, renewing_kit["session"], renewing_kit["events"])
	renewing_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	renewing_http.max_attempts = 1
	renewing_http.routes = {
		REVOKE: [{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Expired token."}}'},
			{"held": true, "text": '{"revoked":true}'}],
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}],
	}
	var renewing_out := renewing_auth.sign_out()
	for _frame in 20:
		if renewing_http.count(REVOKE) == 2:
			break
		await t.settle()
	t.equal(renewing_http.count(REFRESH), 1, "the precondition: the token was renewed")
	t.check(renewing_kit["store"].read_tokens().is_empty(),
		"a game quitting now must not restore the player it was signing out")
	renewing_http.release()
	await t.await_request(renewing_out)
	t.test("the counter-case: a renewal outside a sign-out is saved")
	var saved_kit := _kit(t)
	saved_kit["session"].adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	saved_kit["http"].routes = {REFRESH: [{"text": JSON.stringify(_tagged_payload("p-1", "renewed"))}]}
	t.check((await t.await_request(saved_kit["session"].refresh())).ok)
	t.equal(str(saved_kit["store"].read_tokens().get(FlockTokenStore.KEY_REFRESH_TOKEN, "")),
		str(_tagged_payload("p-1", "renewed")["refresh_token"]))

	t.test("the counter-case: a revoke answered the first time is sent once, with no renewal")
	var once_kit := _kit(t)
	var once_http: RouteFake = once_kit["http"]
	var once_auth := FlockAuthProvider.new(once_http, once_kit["session"], once_kit["events"])
	once_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	once_http.routes = {REVOKE: [{"text": '{"revoked":true}'}],
		REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	t.check((await t.await_request(once_auth.sign_out())).ok)
	t.equal(once_http.count(REVOKE), 1)
	t.equal(once_http.count(REFRESH), 0)

	t.test("a revoke whose renewal is refused still signs the player out, and says so once")
	var dead_kit := _kit(t)
	var dead_http: RouteFake = dead_kit["http"]
	var dead_auth := FlockAuthProvider.new(dead_http, dead_kit["session"], dead_kit["events"])
	var dead_told := {"out": 0, "expired": 0}
	dead_kit["events"].signed_out.connect(func() -> void: dead_told["out"] += 1)
	dead_kit["events"].sign_in_expired.connect(func() -> void: dead_told["expired"] += 1)
	dead_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	dead_http.max_attempts = 1
	dead_http.routes = {
		REVOKE: [{"status": 401, "text": '{"detail":{"code":"player.expired_token","message":"Expired token."}}'}],
		REFRESH: [{"status": 401, "text":
			'{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}'}],
	}
	var dead: FlockResult = await t.await_request(dead_auth.sign_out())
	await t.settle()
	t.equal(dead.error_code(), "player.expired_token", "the revoke's own answer")
	t.equal(dead_http.count(REVOKE), 1)
	t.equal(dead_http.count(REFRESH), 1, "a refused token is not sent again")
	t.check(not dead_auth.is_signed_in())
	t.equal(dead_told["out"], 1, "the game hears the sign-out it asked for")
	t.equal(dead_told["expired"], 0, "a player signing out is not told their sign-in expired")

	t.test("a renewal refused while the sign-out's own answer is still on its way raises no expiry")
	# The server took the revoke first and refused the renewal, and the refusal arrived first.
	FlockSession._forget_every_renewal_on_its_way()
	var racing_kit := _kit(t)
	var racing_http: RouteFake = racing_kit["http"]
	var racing_auth := FlockAuthProvider.new(racing_http, racing_kit["session"], racing_kit["events"])
	var racing_told := {"out": 0, "expired": 0}
	racing_kit["events"].signed_out.connect(func() -> void: racing_told["out"] += 1)
	racing_kit["events"].sign_in_expired.connect(func() -> void: racing_told["expired"] += 1)
	racing_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	racing_http.max_attempts = 1
	racing_http.routes = {
		REVOKE: [{"held": true, "text": '{"revoked":true}'}],
		REFRESH: [{"status": 401, "text":
			'{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}'}],
	}
	var racing_renewal := racing_auth.renew_sign_in()
	var racing_out := racing_auth.sign_out()
	var racing_refused: FlockResult = await t.await_request(racing_renewal)
	await t.settle()
	t.check(not racing_out.is_done(), "the precondition: the sign-out is still waiting")
	t.equal(racing_refused.error_code(), FlockError.NOT_SIGNED_IN, "the ended sign-in, not a fault to act on")
	t.equal(racing_told, {"out": 0, "expired": 0})
	racing_http.release()
	t.check((await t.await_request(racing_out)).ok)
	await t.settle()
	t.check(not racing_auth.is_signed_in())
	t.equal(racing_told, {"out": 1, "expired": 0}, "one sign-out, as asked")
	t.equal(racing_http.count(REFRESH), 1)

	t.test("a token refused during a sign-out is not sent again by the calls the sign-out still makes")
	racing_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	racing_http.routes[REVOKE] = [{"held": true, "status": 401,
		"text": '{"detail":{"code":"player.expired_token","message":"Expired token."}}'}]
	var dead_renewal := racing_auth.renew_sign_in()
	var dead_out := racing_auth.sign_out()
	await t.await_request(dead_renewal)
	racing_http.release()
	t.equal((await t.await_request(dead_out)).error_code(), "player.expired_token", "the revoke's own answer")
	await t.settle()
	t.equal(racing_http.count(REFRESH), 2, "one renewal for each of the two sign-outs")
	t.equal(racing_told, {"out": 2, "expired": 0})

	t.test("the counter-case: a refusal after that player signed in again is an expiry")
	racing_kit["session"].adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	var refused_later: FlockResult = await t.await_request(racing_auth.renew_sign_in())
	await t.settle()
	t.equal(refused_later.error_code(), FlockError.PLAYER_INVALID_REFRESH_TOKEN)
	t.check(not racing_auth.is_signed_in())
	t.equal(racing_told, {"out": 2, "expired": 1})


# ── One caller's renewal is its own ──────────────────────────────────────────

func _renewal_handles(t) -> void:
	t.section("FlockSession (a caller's renewal handle is its own)")

	t.test("cancelling one caller's renewal leaves the others with the real answer")
	# `Flock.auth.renew_sign_in()` hands its handle to the game, and a game may
	# cancel what it asked for. If that handle were the exchange itself, the cancel
	# would complete it for everybody waiting, and a 401 recovery happening at the
	# same time would read its renewal as cancelled and give up.
	var kit := _kit(t)
	var session: FlockSession = kit["session"]
	var http: RouteFake = kit["http"]
	session.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http.routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var gives_up := session.refresh()
	var still_waiting := session.refresh()
	t.equal(http.count(REFRESH), 1, "the precondition: both are on one exchange")
	gives_up.cancel()
	http.release()
	var waited: FlockResult = await t.await_request(still_waiting)
	await t.settle()
	t.check(waited.ok, "the caller that did not cancel gets the renewal that happened")
	t.check(session.is_signed_in(), "and the session took the new token")
	t.equal((await t.await_request(gives_up)).error.code, FlockError.CANCELLED,
		"while the one that cancelled sees only its own cancellation")

	t.test("a renewal for a sign-in that is over says what to do, and it is not 'sign in'")
	# The generic advice for this code tells the game to sign in or restore a
	# session — and restoring one is itself a way to end a sign-in like this. A
	# developer reading that would be sent in a circle.
	var kit2 := _kit(t)
	var session2: FlockSession = kit2["session"]
	session2.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit2["http"].routes = {REFRESH: [{"held": true, "text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var for_p1 := session2.refresh()
	session2.clear()
	session2.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	kit2["http"].release()
	var ended: FlockResult = await t.await_request(for_p1)
	await t.settle()
	t.check(not ended.error.hint().is_empty(), "every failure says how to fix it")
	t.check(not ended.error.hint().to_lower().contains("sign in,"),
		"and this one must not send a signed-in game to sign in again")
	t.check(not ended.error.hint().to_lower().contains("restore_sign_in"),
		"nor to restore a session, which is one of the things that ends a sign-in this way")
	t.check(session2.is_signed_in(), "the precondition: somebody is in fact signed in")


# ── One saved sign-in, two sessions of it ────────────────────────────────────
#
# Calling initialize() again builds a second session over the same saved file and
# the same transport, so the pair one of them is renewing is the pair the other
# reads off disk. Nothing inside a single session can see that, which is why the
# register of tokens on their way is shared by all of them.

func _renewal_across_clients(t) -> void:
	t.section("FlockSession (one saved sign-in, two sessions)")

	t.test("a refresh token already on its way is not sent a second time")
	FlockSession._forget_every_renewal_on_its_way()
	var kit := _kit(t)
	var first: FlockSession = kit["session"]
	first.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit, "p-1", "r-renewed")
	first.refresh()
	await t.settle()
	t.equal(kit["http"].count(REFRESH), 1, "the first session sent it")
	# Exactly what initialize() does: let the old session go, build a new one over
	# the same transport and the same store.
	first.forget_tokens_in_memory(true)
	var second := FlockSession.new(kit["http"], kit["events"], kit["store"])
	t.check(second.restore_from_store(), "the new session reads that pair off disk")
	var second_renewal := second.refresh()
	await t.settle()
	t.equal(kit["http"].count(REFRESH), 1,
		"the second must wait for the answer, not spend the same token again")

	t.test("and it carries on with the pair that answer saved")
	kit["http"].release()
	await t.settle()
	await t.settle()
	var carried: FlockResult = second_renewal.result
	t.check(carried != null and carried.ok, "the waiting session is renewed, not refused")
	t.equal(second._refresh_token, "r-renewed", "and holds the pair the answer rotated to")
	t.equal(str(kit["store"].read_tokens().get(FlockTokenStore.KEY_REFRESH_TOKEN, "")),
		"r-renewed", "which is the pair on disk, so the next launch restores a live one")

	t.test("the counter-case: a session holding a different token sends its own")
	# Without this, the check above would be satisfied by never renewing at all.
	FlockSession._forget_every_renewal_on_its_way()
	var kit2 := _kit(t)
	var one: FlockSession = kit2["session"]
	one.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit2, "p-1", "r-renewed")
	one.refresh()
	await t.settle()
	var other := FlockSession.new(kit2["http"], kit2["events"], FlockTokenStore.new())
	other.adopt(_login_payload("p-2", -60.0), FlockAuthInfo.METHOD_EMAIL)
	other.refresh()
	await t.settle()
	t.equal(kit2["http"].count(REFRESH), 2, "another player's token is its own exchange")

	t.test("a refusal does not delete a saved sign-in that has moved on")
	# The same race answered the other way round: another leg spent this token and
	# saved the pair it rotated to, so the server refuses the one sent here.
	# Clearing would delete a sign-in that works, seconds after the SDK wrote it.
	FlockSession._forget_every_renewal_on_its_way()
	var kit3 := _kit(t)
	var refused: FlockSession = kit3["session"]
	var expired := {"n": 0}
	kit3["events"].sign_in_expired.connect(func() -> void: expired["n"] += 1)
	refused.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit3["store"].write_tokens({
		FlockTokenStore.KEY_PLAYER_ID: "p-1",
		FlockTokenStore.KEY_ACCESS_TOKEN: _token(Time.get_unix_time_from_system() + 3600.0),
		FlockTokenStore.KEY_REFRESH_TOKEN: "r-from-the-other-leg",
		FlockTokenStore.KEY_AUTH_METHOD: FlockAuthInfo.METHOD_EMAIL,
		FlockTokenStore.KEY_API_KEY_HASH: _saved_key_hash,
	})
	kit3["http"].max_attempts = 1
	kit3["http"].routes = {REFRESH: [{"status": 401, "text": JSON.stringify({"detail":
		{"code": FlockSession.REFRESH_TOKEN_REFUSED_CODE,
		"message": "Invalid or expired refresh token"}})}]}
	var kept: FlockResult = await t.await_request(refused.refresh())
	await t.settle()
	t.check(kept.ok, "the sign-in carries on with the saved pair")
	t.check(refused.is_signed_in())
	t.equal(refused._refresh_token, "r-from-the-other-leg")
	t.check(not kit3["store"].read_tokens().is_empty(), "and the saved sign-in is still there")
	t.equal(expired["n"], 0, "nobody is told their sign-in expired")

	t.test("the counter-case: a refusal with nothing newer saved does end the sign-in")
	FlockSession._forget_every_renewal_on_its_way()
	var kit4 := _kit(t)
	var dead: FlockSession = kit4["session"]
	var expired4 := {"n": 0}
	kit4["events"].sign_in_expired.connect(func() -> void: expired4["n"] += 1)
	dead.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit4["http"].max_attempts = 1
	kit4["http"].routes = {REFRESH: [{"status": 401, "text": JSON.stringify({"detail":
		{"code": FlockSession.REFRESH_TOKEN_REFUSED_CODE,
		"message": "Invalid or expired refresh token"}})}]}
	await t.await_request(dead.refresh())
	await t.settle()
	t.check(not dead.is_signed_in(), "the saved pair is the one that was refused")
	t.equal(expired4["n"], 1, "so the game is told, once")

	t.test("a 401 about the game's own API key does not sign the player out")
	# The backend checks the API key before the renewal handler is entered, so
	# this 401 never looked at the player's token. Signing out on the status alone
	# emptied every player's save because a build shipped with a stale key.
	for code in FlockSession.CODES_THAT_ARE_THE_GAMES_OWN_SETUP:
		FlockSession._forget_every_renewal_on_its_way()
		var kit5 := _kit(t)
		var keyed: FlockSession = kit5["session"]
		var expired5 := {"n": 0}
		kit5["events"].sign_in_expired.connect(func() -> void: expired5["n"] += 1)
		keyed.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
		kit5["http"].max_attempts = 1
		kit5["http"].routes = {REFRESH: [{"status": 401, "text": JSON.stringify({"detail": {"code": code, "message": "Invalid API Key"}})}]}
		var key_failure: FlockResult = await t.await_request(keyed.refresh())
		await t.settle()
		t.check(not key_failure.ok, "the renewal still reports the failure for %s" % [code])
		t.check(keyed.is_signed_in(), "%s is the game's setup, not the player's token" % [code])
		t.check(not kit5["store"].read_tokens().is_empty(), "the save survives %s" % [code])
		t.equal(expired5["n"], 0, "and sign_in_expired must not fire for %s" % [code])

	t.test("a renewal that was never answered says so, even once the sign-in has ended")
	# Reporting "the sign-in ended, nothing needs doing" names a cause that is not
	# the cause and hides an outage — and it is what let a broken renewal read as
	# the ordinary sign-out race in the live tester.
	FlockSession._forget_every_renewal_on_its_way()
	var kit6 := _kit(t)
	var outage: FlockSession = kit6["session"]
	outage.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit6["http"].max_attempts = 1
	kit6["http"].routes = {REFRESH: [{"held": true, "status": 503, "text": ""}]}
	var during := outage.refresh()
	await t.settle()
	outage.clear()
	kit6["http"].release()
	await t.settle()
	await t.settle()
	var reported: FlockResult = during.result
	t.check(reported != null and not reported.ok)
	t.equal(reported.error.status, 503, "the caller is told what actually happened")
	t.check(reported.error.code != FlockError.NOT_SIGNED_IN,
		"a 503 is not the sign-in ending: %s" % [reported.error.code])

	t.test("the counter-case: one answered after it ended reports the ended sign-in")
	FlockSession._forget_every_renewal_on_its_way()
	var kit7 := _kit(t)
	var ended: FlockSession = kit7["session"]
	ended.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit7, "p-1", "r-renewed")
	var over := ended.refresh()
	await t.settle()
	ended.clear()
	kit7["http"].release()
	await t.settle()
	await t.settle()
	var over_result: FlockResult = over.result
	t.check(over_result != null and not over_result.ok)
	t.equal(over_result.error.code, FlockError.NOT_SIGNED_IN)
	t.check(not over_result.error.hint().is_empty(), "and it carries its own fix")

	t.test("a refusal that lands after the sign-out reports the ended sign-in, and changes nothing")
	# Measured live: the sign-out's revoke reaches the server first, so the renewal
	# sent before it is refused. That refusal is the same ended sign-in, not a fault
	# the caller should act on — and the player signed in since must be left alone.
	FlockSession._forget_every_renewal_on_its_way()
	var kit_late := _kit(t)
	var signed_out_then_back: FlockSession = kit_late["session"]
	var expired_late := {"n": 0}
	kit_late["events"].sign_in_expired.connect(func() -> void: expired_late["n"] += 1)
	signed_out_then_back.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit_late["http"].max_attempts = 1
	kit_late["http"].routes = {REFRESH: [{"held": true, "status": 401, "text": JSON.stringify({"detail":
		{"code": FlockSession.REFRESH_TOKEN_REFUSED_CODE,
		"message": "Invalid or expired refresh token"}})}]}
	var refused_late := signed_out_then_back.refresh()
	await t.settle()
	signed_out_then_back.clear()
	signed_out_then_back.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	kit_late["http"].release()
	await t.settle()
	await t.settle()
	var late_result: FlockResult = refused_late.result
	t.check(late_result != null and not late_result.ok)
	t.equal(late_result.error.code if late_result != null else "", FlockError.NOT_SIGNED_IN,
		"the caller is told the sign-in ended, not the server's refusal")
	t.check(signed_out_then_back.is_signed_in(), "the player signed in since is still signed in")
	t.equal(expired_late["n"], 0, "and nobody is told their sign-in expired")

	t.test("a renewal answering for another player is refused, and changes nothing")
	# The whole subject of this area is that one player's tokens must not land on
	# another. An answer naming somebody else is the one case the session could
	# still have taken on trust.
	FlockSession._forget_every_renewal_on_its_way()
	var kit8 := _kit(t)
	var crossed: FlockSession = kit8["session"]
	crossed.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	var somebody_else := _login_payload("p-2", 3600.0)
	kit8["http"].max_attempts = 1
	kit8["http"].routes = {REFRESH: [{"text": JSON.stringify(somebody_else)}]}
	var crossed_result: FlockResult = await t.await_request(crossed.refresh())
	await t.settle()
	t.check(not crossed_result.ok, "an answer for another player is not taken")
	t.equal(crossed.player_id(), "p-1", "the session is still the player it was")
	t.check(crossed._access_token != str(somebody_else["access_token"]),
		"and the other player's token is not on this session")

	t.test("the counter-case: an answer for the same player is taken")
	FlockSession._forget_every_renewal_on_its_way()
	var kit9 := _kit(t)
	var same: FlockSession = kit9["session"]
	same.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	kit9["http"].max_attempts = 1
	kit9["http"].routes = {REFRESH: [{"text": JSON.stringify(_login_payload("p-1", 3600.0))}]}
	var same_result: FlockResult = await t.await_request(same.refresh())
	await t.settle()
	t.check(same_result.ok, "the ordinary renewal still works")
	t.equal(same.player_id(), "p-1")

	t.test("a session the client replaced renews nothing and restores nothing")
	# It shares the transport with the session that replaced it, so restoring here
	# would put the earlier environment's token on that transport under whoever is
	# signed in now, and every later call would go out as the earlier player.
	FlockSession._forget_every_renewal_on_its_way()
	var kit10 := _kit(t)
	var replaced: FlockSession = kit10["session"]
	replaced.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	replaced.forget_tokens_in_memory(true)
	var live := FlockSession.new(kit10["http"], kit10["events"], kit10["store"])
	live.adopt(_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	t.check(not replaced.restore_from_store(), "a replaced session restores nothing")
	t.equal(live.player_id(), "p-2", "the live session is untouched")
	var replaced_renewal: FlockResult = await t.await_request(replaced.refresh())
	t.equal(replaced_renewal.error.code, FlockError.NOT_SIGNED_IN)
	t.check(replaced_renewal.error.message.contains("initialized again"),
		"and says which client it belongs to: %s" % [replaced_renewal.error.message])
	t.check(not replaced.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL),
		"and it cannot be signed in again")

	t.test("the counter-case: a session that merely signed out restores normally")
	FlockSession._forget_every_renewal_on_its_way()
	var kit11 := _kit(t)
	var out_session: FlockSession = kit11["session"]
	out_session.adopt(_login_payload("p-1", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	out_session.forget_tokens_in_memory()
	t.check(out_session.restore_from_store(), "the saved sign-in is still its to pick up")
	t.equal(out_session.player_id(), "p-1")

	t.test("a renewal answered after Flock moved to another API key leaves that key's saved sign-in alone")
	# The default store cannot decrypt another key's file and deletes it, so even
	# reading the save under the old key signed the new key's player out.
	FlockSession._forget_every_renewal_on_its_way()
	var moved_path := _fresh_session_file("key_change.dat")
	var kit12 := _kit(t)
	var http12: RouteFake = kit12["http"]
	var under_old_key := FlockSession.new(http12, kit12["events"], FlockEncryptedTokenStore.new(moved_path, "key-123"))
	under_old_key.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit12, "p-1", "r-renewed")
	var late_renewal := under_old_key.refresh()
	await t.settle()
	# What initialize() with another key does: the shared transport takes the new key,
	# the old session lets go, and a new one over the same file signs a player in.
	http12.configure("https://api.example.test", "key-456")
	under_old_key.forget_tokens_in_memory(true)
	var new_key_store := FlockEncryptedTokenStore.new(moved_path, "key-456")
	FlockSession.new(http12, kit12["events"], new_key_store).adopt(
		_login_payload("p-2", 3600.0), FlockAuthInfo.METHOD_EMAIL)
	http12.release()
	await t.await_request(late_renewal)
	await t.settle()
	t.equal(str(new_key_store.read_tokens().get(FlockTokenStore.KEY_PLAYER_ID, "")), "p-2",
		"the new key's player is still saved")
	new_key_store.clear_tokens()

	t.test("the counter-case: under the same key the renewed pair is saved where the sent one was")
	FlockSession._forget_every_renewal_on_its_way()
	var kept_path := _fresh_session_file("same_key.dat")
	var kit13 := _kit(t)
	var http13: RouteFake = kit13["http"]
	var same_key := FlockSession.new(http13, kit13["events"], FlockEncryptedTokenStore.new(kept_path, "key-123"))
	same_key.adopt(_login_payload("p-1", -60.0), FlockAuthInfo.METHOD_EMAIL)
	http_routes_renewing(kit13, "p-1", "r-renewed")
	var renewal13 := same_key.refresh()
	await t.settle()
	http13.configure("https://api.example.test", "key-123")
	same_key.forget_tokens_in_memory(true)
	var same_key_store := FlockEncryptedTokenStore.new(kept_path, "key-123")
	http13.release()
	await t.await_request(renewal13)
	await t.settle()
	t.equal(str(same_key_store.read_tokens().get(FlockTokenStore.KEY_REFRESH_TOKEN, "")), "r-renewed",
		"the save holds the pair that works, so the next launch restores a live one")
	same_key_store.clear_tokens()


## A session file under `user://` with nothing in it yet.
func _fresh_session_file(file_name: String) -> String:
	var path := "user://flock_test/auth".path_join(file_name)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	return path
