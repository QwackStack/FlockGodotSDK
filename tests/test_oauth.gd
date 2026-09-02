extends RefCounted

## A3 — OAuth providers: Google, Apple and Steam sign-in and registration.
##
## [b]This suite carries weight the others do not.[/b] A3 is the one feature that
## cannot be proven against a real backend — it needs genuine Google, Apple and
## Steam credentials, which no automated run can hold. The mistakes a live run
## would normally catch have to be caught here instead, and the chief one is that
## each provider names its credential differently on the wire (`id_token`,
## `identity_token`, `session_ticket`). Sending the right token under the wrong
## name is rejected by the server, never by the SDK, so nothing but an assertion
## on the encoded body can find it.
##
## Reuses A1's route-aware fake rather than declaring a second one. It answers on
## a later frame, which is what makes the asynchronous path real rather than
## short-circuited — a synchronous fake would pass while proving nothing.

const AuthSuite := preload("res://tests/test_auth.gd")

## The generic routes, registered last so they cannot shadow the provider paths.
## `/v1/player/login` is a prefix of `/v1/player/login/google`, and the fake
## matches by substring, so registering these first would swallow every OAuth
## call and the suite would pass while asserting nothing.
const LOGIN := "/v1/player/login"
const REGISTER := "/v1/player/register"


## Everything A3 must get right about a provider, in one table: the endpoint key
## the SDK calls, the path that key must resolve to, the field the credential
## travels under, and the method the session is stamped with.
static func _providers() -> Array:
	return [
		{
			"name": "Google",
			"sign_in": "sign_in_with_google",
			"register": "register_with_google",
			"login_key": "login_player_with_google_route",
			"login_path": "/v1/player/login/google",
			"register_key": "register_player_with_google_route",
			"register_path": "/v1/player/register/google",
			"field": "id_token",
			"method": FlockAuthInfo.METHOD_GOOGLE,
		},
		{
			"name": "Apple",
			"sign_in": "sign_in_with_apple",
			"register": "register_with_apple",
			"login_key": "login_player_with_apple_route",
			"login_path": "/v1/player/login/apple",
			"register_key": "register_player_with_apple_route",
			"register_path": "/v1/player/register/apple",
			"field": "identity_token",
			"method": FlockAuthInfo.METHOD_APPLE,
		},
		{
			"name": "Steam",
			"sign_in": "sign_in_with_steam",
			"register": "register_with_steam",
			"login_key": "login_player_with_steam_route",
			"login_path": "/v1/player/login/steam",
			"register_key": "register_player_with_steam_route",
			"register_path": "/v1/player/register/steam",
			"field": "session_ticket",
			"method": FlockAuthInfo.METHOD_STEAM,
		},
	]


func run(t) -> void:
	_endpoint_table(t)
	await _guards(t)
	await _routing(t)
	await _bodies(t)
	await _session_effects(t)


# ── The table this suite trusts ──────────────────────────────────────────────

## Asserts the suite's own expectations against [FlockEndpoints] before using
## them. Without this the fake could match a route the SDK never calls, and every
## test below would pass against a fiction.
func _endpoint_table(t) -> void:
	t.section("A3 — endpoint table")

	for p in _providers():
		for pair in [["login_key", "login_path"], ["register_key", "register_path"]]:
			var key: String = p[pair[0]]
			var expected: String = p[pair[1]]

			t.test("%s: %s is in the endpoint table" % [p["name"], key])
			t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
			if not FlockEndpoints.has_endpoint(key):
				continue

			var endpoint := FlockEndpoints.get_endpoint(key)
			t.test("%s: %s routes to %s" % [p["name"], key, expected])
			t.equal(endpoint["path"], expected)

			t.test("%s: %s is POST, root-shaped and unauthenticated" % [p["name"], key])
			t.equal(endpoint["method"], "POST")
			t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ROOT)
			t.equal(endpoint["bearer"], false, "signing in must not require a bearer")

	t.test("the provider methods exist on FlockAuthProvider")
	var kit := _kit(t)
	var auth := FlockAuthProvider.new(kit["http"], kit["session"], kit["events"])
	for p in _providers():
		t.check(auth.has_method(p["sign_in"]), "missing " + p["sign_in"])
		t.check(auth.has_method(p["register"]), "missing " + p["register"])


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("A3 — credential guards")

	for p in _providers():
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])

		t.test("%s sign-in refuses an empty credential" % p["name"])
		var refused: FlockResult = await t.await_request(auth.call(p["sign_in"], ""))
		t.check(not refused.ok)
		t.equal(refused.error.code, FlockError.INVALID_ARGUMENT)

		t.test("%s registration refuses an empty credential" % p["name"])
		var refused_reg: FlockResult = await t.await_request(auth.call(p["register"], "", "Ada"))
		t.check(not refused_reg.ok)
		t.equal(refused_reg.error.code, FlockError.INVALID_ARGUMENT)

		t.test("%s: a guard failure never reaches the network" % p["name"])
		t.equal(http.calls.size(), 0)


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("A3 — routing")

	for p in _providers():
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		# Specific routes first; the generic ones answer 500 so a shadowed call
		# fails loudly instead of quietly succeeding on the wrong endpoint.
		http.routes = _routes(p, {"text": JSON.stringify(_payload("p-1"))}, {"text": JSON.stringify(_payload("p-2"))})

		t.test("%s sign-in posts to its own route, not the generic one" % p["name"])
		var signed: FlockResult = await t.await_request(auth.call(p["sign_in"], _cred(p, "cred-1")))
		t.check(signed.ok, "sign-in should have succeeded")
		t.equal(http.count(p["login_path"]), 1)
		t.equal(http.count(LOGIN), 0, "the generic login route must not have been used")

		t.test("%s registration posts to its own route, not the generic one" % p["name"])
		var registered: FlockResult = await t.await_request(auth.call(p["register"], _cred(p, "cred-2")))
		t.check(registered.ok, "registration should have succeeded")
		t.equal(http.count(p["register_path"]), 1)
		t.equal(http.count(REGISTER), 0, "the generic register route must not have been used")


# ── Bodies — the checks that stand in for a live run ─────────────────────────

func _bodies(t) -> void:
	t.section("A3 — request bodies")

	for p in _providers():
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = _routes(p, {"text": JSON.stringify(_payload("p-1"))}, {"text": JSON.stringify(_payload("p-2"))})

		var signin_cred := _cred(p, "cred-signin")
		await t.await_request(auth.call(p["sign_in"], signin_cred))
		var login_body: Dictionary = JSON.parse_string(http.bodies[p["login_path"]])

		t.test("%s sign-in sends its credential as `%s`" % [p["name"], p["field"]])
		t.equal(login_body.get(p["field"], null), signin_cred)

		t.test("%s sign-in sends no other provider's field" % p["name"])
		for other in _providers():
			if other["field"] != p["field"]:
				t.check(not login_body.has(other["field"]),
					"%s must not send %s" % [p["name"], other["field"]])

		t.test("%s sign-in carries no display name — the login route takes none" % p["name"])
		t.check(not login_body.has("name"))

		var register_cred := _cred(p, "cred-register")
		await t.await_request(auth.call(p["register"], register_cred))
		var reg_body: Dictionary = JSON.parse_string(http.bodies[p["register_path"]])

		t.test("%s registration sends its credential as `%s`" % [p["name"], p["field"]])
		t.equal(reg_body.get(p["field"], null), register_cred)

		t.test("%s registration omits a blank display name rather than sending it empty" % p["name"])
		t.check(not reg_body.has("name"))

		await t.await_request(auth.call(p["register"], register_cred, "Ada"))
		t.test("%s registration sends a display name when given one" % p["name"])
		t.equal(JSON.parse_string(http.bodies[p["register_path"]])["name"], "Ada")


# ── Session effects ──────────────────────────────────────────────────────────

func _session_effects(t) -> void:
	t.section("A3 — session effects")

	for p in _providers():
		var kit := _kit(t)
		var http = kit["http"]
		var events = kit["events"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = _routes(p, {"text": JSON.stringify(_payload("p-oauth"))}, {})

		var seen := {"info": null}
		events.authenticated.connect(func(info) -> void: seen["info"] = info)

		t.test("%s sign-in completes on a later frame, never inline" % p["name"])
		var handle: FlockRequest = auth.call(p["sign_in"], _cred(p, "cred"))
		t.check(not handle.is_done(),
			"a handle resolved before the call returned would be missed by every subscriber")

		var result: FlockResult = await t.await_request(handle)
		await t.settle()

		t.test("%s sign-in signs the session in" % p["name"])
		t.check(result.ok)
		t.check(auth.is_signed_in())
		t.equal(auth.player_id(), "p-oauth")

		t.test("%s sign-in stamps the session with the provider" % p["name"])
		t.check(seen["info"] != null, "authenticated should have carried a payload")
		t.equal(seen["info"].method, p["method"])
		t.check(not seen["info"].restored)

	for p in _providers():
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = _routes(p, {"status": 401, "text": '{"detail":"invalid token"}'}, {})

		t.test("%s: a rejected credential leaves the session signed out" % p["name"])
		var rejected: FlockResult = await t.await_request(auth.call(p["sign_in"], _cred(p, "bad")))
		t.check(not rejected.ok)
		t.check(not auth.is_signed_in(), "a failed sign-in must not adopt a session")


# ── Helpers ──────────────────────────────────────────────────────────────────

## Route table for one provider, ordered so the specific paths win. The generic
## routes answer 500 unless overridden, so a shadowed call fails rather than
## passing on the wrong endpoint.
func _routes(provider: Dictionary, login: Dictionary, register: Dictionary) -> Dictionary:
	return {
		provider["login_path"]: [login],
		provider["register_path"]: [register],
		LOGIN: [{"status": 500, "text": ""}],
		REGISTER: [{"status": 500, "text": ""}],
	}


func _kit(t) -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	return {
		"http": http,
		"events": events,
		"session": FlockSession.new(http, events, FlockTokenStore.new()),
	}


## A credential shaped the way each provider actually sends one.
##
## [b]A5 made this matter.[/b] Google and Apple credentials are JWTs, and the SDK
## now checks shape and expiry locally before spending a request — so an opaque
## string no longer reaches the transport for those two, and a fixture that used
## one would be testing a path production cannot take. A Steam session ticket is
## opaque hex with no claims and is deliberately not validated, which is exactly
## what makes Steam the control in these tests.
func _cred(provider: Dictionary, tag: String) -> String:
	if provider["method"] == FlockAuthInfo.METHOD_STEAM:
		return tag
	var claims := {"sub": tag, "exp": Time.get_unix_time_from_system() + 3600.0}
	var payload := Marshalls.utf8_to_base64(JSON.stringify(claims)) 		.replace("+", "-").replace("/", "_").rstrip("=")
	return "h.%s.s" % [payload]


## A login response. The access token is an opaque String on purpose: nothing in
## the OAuth path reads [i]this[/i] token's claims — it is what the server hands
## back, not what the caller sends.
func _payload(player_id: String) -> Dictionary:
	return {
		"player_id": player_id,
		"access_token": "at-" + player_id,
		"refresh_token": "rt-" + player_id,
	}
