extends RefCounted

## A5 — account recovery, local credential validation, and the error-hint table.
##
## Three things land together because they close out auth as a feature, not
## because they share a mechanism.
##
## [b]The recovery routes carry one rule that is easy to "fix" into a bug:[/b]
## the two email routes have **no** client-side signed-in guard. The bearer rides
## along when there is one and the server answers 401 when there is not, so a
## guard here would invent a rule the API does not have and reject calls the
## server would accept. That absence is asserted below, because an absence is
## exactly what a later change removes without noticing.

const AuthSuite := preload("res://tests/test_auth.gd")

const NAME_AVAILABLE := "/v1/player/name-available"
const FORGOT := "/v1/player/password/forgot"
const RESET := "/v1/player/password/reset"
const SEND_VERIFY := "/v1/player/email/send-verification"
const VERIFY := "/v1/player/email/verify"
const LOGIN_GOOGLE := "/v1/player/login/google"

## Registered last, answering 500. `/v1/player/email` is a prefix of both email
## routes and the fake matches by substring, so a call landing here means one of
## them resolved to the wrong path.
const EMAIL_GENERIC := "/v1/player/email"


static func _routes() -> Array:
	return [
		{"key": "player_name_available", "path": "/v1/player/name-available", "method": "GET", "bearer": false},
		{"key": "player_password_forgot", "path": "/v1/player/password/forgot", "method": "POST", "bearer": false},
		{"key": "player_password_reset", "path": "/v1/player/password/reset", "method": "POST", "bearer": false},
		{"key": "player_send_email_verification", "path": "/v1/player/email/send-verification", "method": "POST", "bearer": true},
		{"key": "player_verify_email", "path": "/v1/player/email/verify", "method": "POST", "bearer": true},
	]


func run(t) -> void:
	_endpoint_table(t)
	await _guards(t)
	await _no_sign_in_guard(t)
	await _routing_and_bodies(t)
	await _responses(t)
	await _credential_validation(t)
	_hints(t)


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("A5 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s as %s" % [key, r["path"], r["method"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], r["method"])
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ROOT)
		t.equal(endpoint["bearer"], r["bearer"])

	t.test("the recovery methods exist on FlockAuthProvider")
	var kit := _kit(t)
	var auth := FlockAuthProvider.new(kit["http"], kit["session"], kit["events"])
	for name in ["is_name_available", "forgot_password", "reset_password",
			"send_email_verification", "verify_email"]:
		t.check(auth.has_method(name), "missing " + name)


# ── Argument guards ──────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("A5 — argument guards")

	var cases := [
		{"label": "check_name_available with no name", "run": func(a): return a.is_name_available("")},
		{"label": "request_password_reset with no email", "run": func(a): return a.forgot_password("")},
		{"label": "reset_password with no email", "run": func(a): return a.reset_password("", "c", "pw")},
		{"label": "reset_password with no code", "run": func(a): return a.reset_password("a@b.test", "", "pw")},
		{"label": "reset_password with no new password", "run": func(a): return a.reset_password("a@b.test", "c", "")},
		{"label": "verify_email with no code", "run": func(a): return a.verify_email("")},
	]

	for c in cases:
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])

		t.test("%s is refused before anything is sent" % [c["label"]])
		var refused: FlockResult = await t.await_request(c["run"].call(auth))
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT)
		t.equal(http.calls.size(), 0)


# ── The guard that must NOT exist ────────────────────────────────────────────

## The email routes must reach the network while signed out.
##
## [b]Asserting an absence, on purpose.[/b] Every other authenticated call on
## this provider refuses locally without a session, so adding the same guard here
## looks like consistency rather than like a regression. These two must not have
## it: the server decides, and it answers 401.
func _no_sign_in_guard(t) -> void:
	t.section("A5 — the email routes have no signed-in guard")

	var cases := [
		{"label": "send_email_verification", "path": SEND_VERIFY,
			"run": func(a): return a.send_email_verification()},
		{"label": "verify_email", "path": VERIFY,
			"run": func(a): return a.verify_email("code-1")},
	]

	for c in cases:
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = {
			c["path"]: [{"status": 401, "text": '{"detail":{"code":"player.missing_token"}}'}],
			EMAIL_GENERIC: [{"status": 500, "text": ""}],
		}

		t.test("%s is sent even with no session" % [c["label"]])
		t.check(not auth.is_signed_in(), "precondition: signed out")
		var result: FlockResult = await t.await_request(c["run"].call(auth))

		t.equal(http.count(c["path"]), 1,
			"a client-side signed-in guard here would reject calls the server accepts")

		t.test("%s reports the server's 401, not a local guard failure" % [c["label"]])
		t.check(not result.ok)
		t.equal(result.error_code(), "player.missing_token")
		t.check(result.error_code() != FlockError.NOT_SIGNED_IN,
			"the SDK must not answer for the server here")


# ── Routing and bodies ───────────────────────────────────────────────────────

func _routing_and_bodies(t) -> void:
	t.section("A5 — routing and request bodies")

	var kit := _kit(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = _route_table()

	t.test("check_name_available sends the name as a query parameter")
	# A GET with a body would be silently dropped by the server, so the name has
	# to travel in the query string rather than in a payload.
	var available: FlockResult = await t.await_request(auth.is_name_available("Ada Lovelace"))
	t.check(available.ok, "the name check should have succeeded")
	t.equal(http.count(NAME_AVAILABLE), 1)
	t.equal(http.bodies[NAME_AVAILABLE], "", "a GET carries no body")
	t.check(http.last_url.contains("name=Ada%20Lovelace"),
		"the name must be percent-encoded into the query — got: " + http.last_url)

	await t.await_request(auth.forgot_password("ada@example.test"))
	var forgot_body: Dictionary = JSON.parse_string(http.bodies[FORGOT])
	t.test("request_password_reset sends only the email")
	t.equal(forgot_body.get("email", null), "ada@example.test")
	t.equal(forgot_body.size(), 1)

	await t.await_request(auth.reset_password("ada@example.test", "code-9", "hunter2"))
	var reset_body: Dictionary = JSON.parse_string(http.bodies[RESET])
	t.test("reset_password sends email, code and new_password")
	t.equal(reset_body.get("email", null), "ada@example.test")
	t.equal(reset_body.get("code", null), "code-9")
	t.equal(reset_body.get("new_password", null), "hunter2")
	t.equal(reset_body.size(), 3, "the route takes exactly these three")

	t.test("send_email_verification sends no body")
	await t.await_request(auth.send_email_verification())
	t.equal(http.bodies[SEND_VERIFY], "")

	await t.await_request(auth.verify_email("code-7"))
	var verify_body: Dictionary = JSON.parse_string(http.bodies[VERIFY])
	t.test("verify_email sends only the code")
	t.equal(verify_body.get("code", null), "code-7")
	t.equal(verify_body.size(), 1)

	t.test("no email call fell through to the generic /v1/player/email route")
	t.equal(http.count(EMAIL_GENERIC), 0)


# ── Responses ────────────────────────────────────────────────────────────────

func _responses(t) -> void:
	t.section("A5 — response decoding")

	t.test("check_name_available completes with the boolean, not the envelope")
	for expected in [true, false]:
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		http.routes = {NAME_AVAILABLE: [{"text": JSON.stringify(
			{"name": "Ada", "available": expected})}]}
		var result: FlockResult = await t.await_request(auth.is_name_available("Ada"))
		t.check(result.ok)
		t.equal(result.value, expected)

	# `available` is declared required, so its absence means the SDK misread the
	# response. Guessing is worse either way: true sends the player into a
	# registration that will be rejected, false refuses a name that was free.
	for bad in ['{"name":"Ada"}', '{"name":"Ada","available":"yes"}']:
		var kit2 := _kit(t)
		var http2 = kit2["http"]
		var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
		http2.routes = {NAME_AVAILABLE: [{"text": bad}]}

		t.test("a name check with no usable `available` fails rather than guessing: " + bad)
		var malformed: FlockResult = await t.await_request(auth2.is_name_available("Ada"))
		t.check(not malformed.ok)
		t.equal(malformed.error_code(), FlockError.INVALID_RESPONSE)

	t.test("the auth-action routes complete with the success flag")
	var kit3 := _kit(t)
	var http3 = kit3["http"]
	var auth3 := FlockAuthProvider.new(http3, kit3["session"], kit3["events"])
	http3.routes = {FORGOT: [{"text": '{"success":false}'}]}
	var reported: FlockResult = await t.await_request(auth3.forgot_password("a@b.test"))
	t.check(reported.ok, "a 200 is still a successful call")
	t.equal(reported.value, false, "the server said the action did not happen")

	# The opposite of the account list, and deliberately so: `accounts` is
	# required so its absence is a misread, while `success` is optional with a
	# documented default of true, so a 200 without it means the action was done.
	for body in ['{}', '']:
		var kit4 := _kit(t)
		var http4 = kit4["http"]
		var auth4 := FlockAuthProvider.new(http4, kit4["session"], kit4["events"])
		http4.routes = {FORGOT: [{"text": body}]}

		t.test("an omitted `success` defaults to true, not to a failure: '%s'" % [body])
		var defaulted: FlockResult = await t.await_request(auth4.forgot_password("a@b.test"))
		t.check(defaulted.ok)
		t.equal(defaulted.value, true)

	t.test("a recovery call completes on a later frame, never inline")
	var kit5 := _kit(t)
	var http5 = kit5["http"]
	var auth5 := FlockAuthProvider.new(http5, kit5["session"], kit5["events"])
	http5.routes = _route_table()
	var handle: FlockRequest = auth5.forgot_password("a@b.test")
	t.check(not handle.is_done(),
		"a handle resolved before the call returned would be missed by every subscriber")
	var settled: FlockResult = await t.await_request(handle)
	t.check(settled.ok)


# ── Local credential validation ──────────────────────────────────────────────

## Catches the two provider-credential failures the SDK can identify without a
## key, so they cost no request and produce a message that names the cause.
##
## Everything else about a credential is the server's to judge, and it collapses
## every reason into one `player.oauth_failed`.
func _credential_validation(t) -> void:
	t.section("A5 — local credential validation")

	var kit := _kit(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = {LOGIN_GOOGLE: [{"text": _login_body()}]}

	t.test("a Google credential that is not a JWT is refused without a request")
	var not_jwt: FlockResult = await t.await_request(auth.sign_in_with_google("ya29.an-access-token"))
	t.check(not not_jwt.ok)
	t.equal(not_jwt.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.calls.size(), 0, "the round trip must not be spent")

	t.test("the message names the likely mistake rather than just 'invalid'")
	# An OAuth access token where an ID token belongs is the usual mix-up, and
	# the server answers a generic player.oauth_failed for it.
	t.check(not_jwt.error.message.to_lower().contains("id token"),
		"got: " + not_jwt.error.message)

	t.test("an expired Google credential is refused without a request")
	var expired: FlockResult = await t.await_request(auth.sign_in_with_google(_jwt("x", -3600.0)))
	t.check(not expired.ok)
	t.equal(expired.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(expired.error.message.to_lower().contains("expired"),
		"got: " + expired.error.message)
	t.equal(http.calls.size(), 0)

	t.test("a well-formed unexpired Google credential is sent")
	var good: FlockResult = await t.await_request(auth.sign_in_with_google(_jwt("ok", 3600.0)))
	t.check(good.ok, "a valid-looking token must reach the server")
	t.equal(http.count(LOGIN_GOOGLE), 1)

	t.test("an unreadable expiry is sent rather than refused")
	# FlockJwt reports "not expired" when it cannot read the claim, and that
	# asymmetry is deliberate: refusing a token the SDK merely failed to parse
	# would block a sign-in the server would have accepted.
	var kit2 := _kit(t)
	var http2 = kit2["http"]
	var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
	http2.routes = {LOGIN_GOOGLE: [{"text": _login_body()}]}
	var opaque: FlockResult = await t.await_request(auth2.sign_in_with_google("h.!!!not-base64!!!.s"))
	t.check(opaque.ok, "three segments with an unreadable payload must still be sent")
	t.equal(http2.count(LOGIN_GOOGLE), 1)

	t.test("a Steam ticket is never JWT-validated — it is opaque hex")
	# The control for the whole check: validating Steam would reject every real
	# ticket, so the rule has to be membership rather than "not empty".
	var kit3 := _kit(t)
	var http3 = kit3["http"]
	var auth3 := FlockAuthProvider.new(http3, kit3["session"], kit3["events"])
	http3.routes = {"/v1/player/login/steam": [{"text": _login_body()}]}
	var steam: FlockResult = await t.await_request(auth3.sign_in_with_steam("140000deadbeef"))
	t.check(steam.ok, "an opaque Steam ticket must not be rejected as a malformed JWT")
	t.equal(http3.count("/v1/player/login/steam"), 1)

	t.test("linking validates the same way sign-in does")
	var kit4 := _sign_in(t)
	var http4 = kit4["http"]
	var auth4 := FlockAuthProvider.new(http4, kit4["session"], kit4["events"])
	var linked: FlockResult = await t.await_request(
		auth4.link_oauth(FlockAuthInfo.METHOD_GOOGLE, "not-a-jwt"))
	t.check(not linked.ok)
	t.equal(linked.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http4.calls.size(), 0)

	t.test("an unknown provider is never JWT-validated")
	# The provider set is open — the server can learn a new one — so the SDK must
	# not assume an unfamiliar provider sends a JWT and reject its credential.
	var kit5 := _sign_in(t)
	var http5 = kit5["http"]
	var auth5 := FlockAuthProvider.new(http5, kit5["session"], kit5["events"])
	http5.routes = {"/v1/player/link/oauth/nintendo": [{"text": _accounts_body()}]}
	var unknown: FlockResult = await t.await_request(auth5.link_oauth("nintendo", "opaque-ticket"))
	t.check(unknown.ok, "an unfamiliar provider's credential must be passed through")


# ── Error hints ──────────────────────────────────────────────────────────────

func _hints(t) -> void:
	t.section("A5 — error hints")

	t.test("the code this table exists for has a hint")
	# player.oauth_failed covers a malformed token, an expired one, a wrong aud,
	# an unconfigured provider and a server defect. The hint cannot make the
	# server specific, but it can list what to check.
	t.check(FlockErrorHints.has_hint("player.oauth_failed"))
	t.check(FlockErrorHints.for_code("player.oauth_failed").to_lower().contains("aud"),
		"the hint should name the audience check")

	t.test("an unknown code yields an empty hint rather than a placeholder")
	# The long tail of server codes has no hint and that is the normal case, so a
	# caller shows the message alone rather than treating absence as a fault.
	t.equal(FlockErrorHints.for_code("some.code.we.have.never.seen"), "")
	t.check(not FlockErrorHints.has_hint("some.code.we.have.never.seen"))

	t.test("every hint is non-empty and ends as a sentence")
	for code in FlockErrorHints.codes():
		var text := FlockErrorHints.for_code(code)
		t.check(not text.strip_edges().is_empty(), "empty hint for " + code)
		t.check(text.strip_edges().ends_with("."), "hint for %s should end in a period" % [code])

	t.test("no hint mentions another engine's SDK")
	# Shipped code never names another engine. Hint text is shipped code, and it
	# is the easiest place for a ported phrase to slip through.
	for code in FlockErrorHints.codes():
		var text := FlockErrorHints.for_code(code).to_lower()
		for foreign in ["unity", "unreal", "monobehaviour", "blueprint", "c#", "uproperty"]:
			t.check(not text.contains(foreign),
				"hint for %s mentions %s" % [code, foreign])

	t.test("every call a hint shows exists and takes the arguments shown")
	# A hint is copied from the API once and falls behind it: version_mismatch kept showing
	# host_session(max_players, data, false) after host_session took a settings object.
	var methods := {}   # name -> [[required, total], ...] across the addon's classes and the autoload
	var scripts: Array = [load("res://addons/flock/core/flock_client.gd")]
	for listed in ProjectSettings.get_global_class_list():
		if str(listed["path"]).begins_with("res://addons/flock/"):
			scripts.append(load(listed["path"]))
	for script: Script in scripts:
		for method in script.get_script_method_list():
			var total: int = (method["args"] as Array).size()
			methods.get_or_add(method["name"], []).append([total - (method["default_args"] as Array).size(), total])
	var shown := RegEx.create_from_string("`[\\w.]*?(\\w+)\\(([^`)]*)\\)")
	var calls_checked := 0
	for code in FlockErrorHints.codes():
		for found in shown.search_all(FlockErrorHints.for_code(code)):
			# `name()` names the call; arguments, when shown, must fit it.
			var named_only := found.get_string(2).strip_edges().is_empty()
			var given: int = found.get_string(2).split(",").size()
			var fits := false
			for counts: Array in methods.get(found.get_string(1), []):
				fits = fits or named_only or (given >= counts[0] and given <= counts[1])
			t.check(fits, "hint for %s shows %s, which no addon method takes" % [code, found.get_string()])
			calls_checked += 1
	t.check(calls_checked > 20, "the hints show %d calls; the pattern must still find them" % [calls_checked])

	t.test("the SDK's own error codes are all hinted")
	# A client-side code is raised by this SDK, so if anything can carry advice
	# it is these — there is no server to blame for the wording.
	for code in [FlockError.NOT_INITIALIZED, FlockError.NOT_SIGNED_IN,
			FlockError.NETWORK_UNREACHABLE, FlockError.TIMEOUT,
			FlockError.INVALID_RESPONSE, FlockError.VALIDATION_FAILED]:
		t.check(FlockErrorHints.has_hint(code), "no hint for " + code)

	t.test("FlockError surfaces the hint without rewriting its message")
	# `message` is what the server said, and callers already log and compare it.
	# The hint is additive; describe() is for wanting both.
	var err := FlockError.make("player.oauth_failed", "OAuth authentication failed", 400)
	t.equal(err.message, "OAuth authentication failed", "message must be untouched")
	t.check(not err.hint().is_empty())
	t.check(err.describe().begins_with("OAuth authentication failed"))
	t.check(err.describe().contains("Fix:"))

	t.test("a server code is compared through its named constant")
	# A game writes `result.error_code() == FlockError.MULTIPLAYER_SESSION_FULL`; the constant
	# must be the string the server sends, and a typo in it fails to compile rather than never matching.
	var full := FlockError.make("multiplayer.session_full", "Session is full", 409, "Session is full")
	t.equal(full.code, FlockError.MULTIPLAYER_SESSION_FULL)
	t.equal(FlockResult.failure(full).error_code(), FlockError.MULTIPLAYER_SESSION_FULL)
	t.check(full.hint().contains("no free seats"), "the constant's code reaches its own fix")
	t.check(FlockError.from_status(409, "x").code != FlockError.MULTIPLAYER_SESSION_FULL,
		"the counter-case: a 409 with no code is not read as the server's code")

	t.test("every multiplayer, party, matchmaking and background-update code has a fix of its own")
	# No call reaches these routes yet; the hints are written first so the first call to fail is explained.
	# Walked from FlockError's constants, which a game compares with, not from the table's own keys:
	# a key misspelt in the table would otherwise count itself.
	var written := 0
	for code in (FlockError as Script).get_script_constant_map().values():
		if code is String and (code.begins_with("multiplayer.") or code.begins_with("party.") \
				or code.begins_with("matchmaking.") or code.begins_with("live_updates.")):
			written += 1
			var e := FlockError.make(code, "x", 409)
			t.check(not e.hint().contains("has no advice"), code + " falls back to the shrug")
	t.equal(written, 39, "19 session, 8 party, 11 matchmaking and 1 background-update code")
	t.check(FlockError.make("multiplayer.brand_new", "x", 409).hint().contains("has no advice"),
		"the counter-case: a code with no entry does fall back")

	t.test("a write race the server could not name has a fix")
	# One player creating or joining two parties at once answers the bare `conflict`, with no feature prefix.
	t.check(not FlockError.make("conflict", "x", 409).hint().contains("has no advice"))

	t.test("background updates switched off is waited out, never a refusal")
	var off := FlockError.make(FlockError.LIVE_UPDATES_DISABLED, "x", 503)
	t.check(off.is_transient(), "a 503 clears once the server switches the channel back on")
	t.check(not off.is_permanently_refused())

	t.test("an error whose code has no advice of its own still says how to fix it")
	# Every failure says what is wrong and how to fix it. A code newer than this
	# SDK has no table entry, so the fix names it rather than going silent.
	var plain := FlockError.make("some.unhinted.code", "Something went wrong", 400)
	t.check(plain.hint().contains("some.unhinted.code"), "a code newer than the SDK is named in the fix")
	t.equal(plain.describe(), "Something went wrong\nFix: " + plain.hint())
	t.check(str(plain).contains("Fix:"))

	t.test("every status without a reason reads as a cause and carries a fix")
	for status in [400, 401, 403, 404, 405, 408, 409, 413, 418, 422, 429, 500, 502, 503]:
		var bare := FlockError.from_status(status)
		t.check(not bare.message.is_empty(), "HTTP %d says what is wrong" % [status])
		t.check(not bare.message.begins_with("HTTP "), "HTTP %d is more than its number" % [status])
		t.check(not bare.hint().is_empty(), "HTTP %d says how to fix it" % [status])
		t.check(bare.describe().contains("\nFix: "), "HTTP %d shows the fix" % [status])
		if status >= 500:
			t.check(bare.hint().contains("failed while handling the call"), "HTTP %d is a server failure" % [status])
		elif status in [401, 403, 404, 405, 409, 413, 418]:
			# Flock's game API always sends a code, so an answer without one came from something else.
			t.check(bare.hint().contains("no Flock error code"), "HTTP %d is not Flock's answer" % [status])
			t.check(bare.hint().contains("api_url"), "HTTP %d points at api_url" % [status])
	t.check(not FlockError.from_status(403).message.to_lower().contains("authent"),
		"a bare 403 is a refusal, not a sign-in problem")

	t.test("every failure the SDK finds itself carries a fix")
	for code in [FlockError.NETWORK_UNREACHABLE, FlockError.TIMEOUT, FlockError.INVALID_RESPONSE,
			FlockError.NOT_INITIALIZED, FlockError.NOT_SIGNED_IN, FlockError.INVALID_ARGUMENT,
			FlockError.CANCELLED, FlockError.UNKNOWN, FlockError.NOT_FOUND]:
		t.check(not FlockError.make(code, "x").hint().is_empty(), "no fix for " + code)
	t.check(FlockError.make(FlockError.INVALID_RESPONSE, "x").hint().contains("captive portal"),
		"an unreadable answer is one that did not come from Flock")

	t.test("the server's own codes for any route are hinted")
	# Measured against the local backend on 2026-10-15.
	for code in ["request.not_found", "request.method_not_allowed", "request.validation_failed",
			"request.unauthorized", "request.forbidden", "request.conflict", "request.payload_too_large",
			"request.rate_limited", "request.failed", "game.missing_api_key", "game.invalid_api_key",
			"player.missing_token", "player.invalid_token", "player.expired_token"]:
		t.check(FlockErrorHints.has_hint(code), "no hint for " + code)
	t.check(FlockErrorHints.for_code("request.not_found").contains("api_url"),
		"a bare not-found points at api_url")

	t.test("the shop's codes are hinted, and the item ones say which id a purchase takes")
	for code in ["shop.item_not_found", "shop_item.shop_item_not_found", "shop.player_not_found",
			"shop.shop_not_found", "shop_item.shop_not_found", "shop.insufficient_funds",
			"shop.wallet_not_found", "shop.currency_template_not_found", "shop.currency_not_held",
			"shop.reward_currency_not_held", "shop.real_currency_needs_checkout",
			"game_command.currency_not_found"]:
		t.check(FlockErrorHints.has_hint(code), "no hint for " + code)
	for code in ["shop.item_not_found", "shop_item.shop_item_not_found"]:
		t.check(FlockErrorHints.for_code(code).contains("FlockShopItem.id"), code + " names the id")
		t.check(FlockErrorHints.for_code(code).contains("not the item's name or the shop's id"), code)
	# A wallet is made at registration; adding funds never creates one.
	for code in ["shop.wallet_not_found", "shop.currency_not_held", "shop.reward_currency_not_held"]:
		t.check(not FlockErrorHints.for_code(code).contains("add_game_funds"),
			code + " must not send the player to a call that refuses the same way")

	t.test("the payment codes decode to their constants and their own fix")
	# The server's bodies, measured on the local backend on 2026-12-14
	# (Libraries/Backend/payment-route-probes, 58 of 58 cases), except the last three, which
	# need a real store or gateway and are the backend's own examples, read from its routes.
	var answers: Array = [
		[422, FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "Receipt rejected: no transaction_id supplied"],
		[503, FlockError.PAYMENT_PROVIDER_STORE_UNAVAILABLE,
			"apple_app_store could not be asked about this receipt ([Errno 111] Connection refused); try again later"],
		[422, FlockError.PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED,
			"Apple rejected this game's store credentials (HTTP 401); the studio's payment settings need fixing before receipts can be verified"],
		[422, FlockError.PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH, "This item has no google_play product id configured"],
		[422, FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE, "'steam' is not a store; use the checkout endpoint instead"],
		[404, FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_FOUND, "Provider 'apple_app_store' is not configured for this game"],
		[503, FlockError.PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE, "Google service account credentials are unusable"],
		[422, FlockError.SHOP_NOT_A_REAL_CURRENCY_ITEM, "'Gold' is a game currency; buy this through the transaction endpoint instead"],
		[422, FlockError.SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE, "This game has no web payment provider configured"],
		[503, FlockError.SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE,
			"PAYMENT_WEBHOOK_BASE_URL is not configured, so the provider would have nowhere to confirm this payment"],
		[422, FlockError.SHOP_WEBHOOK_PROVIDER_UNKNOWN, "Several payment providers are active; name one of stripe, tap"],
		[422, FlockError.SHOP_INVALID_PURCHASE_STATUS, "Unknown purchase status 'done'"],
		[404, FlockError.SHOP_PURCHASE_NOT_FOUND, "Purchase not found"],
		[409, FlockError.SHOP_IDEMPOTENCY_KEY_REUSED, "idempotency_key was already used for a different item"],
		[422, FlockError.PAYMENT_PROVIDER_RECEIPT_PENDING, "Google reports this payment as still in progress; ask again later"],
		[403, FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER,
			"Receipt refused: the store purchase belongs to a different player"],
		[502, FlockError.PAYMENT_PROVIDER_CHECKOUT_FAILED, "Could not open a tap checkout: gateway timeout"],
	]
	var unhinted := FlockErrorHints.for_failure(FlockError.make("payment_provider.not_a_code", "x", 422))
	for answer: Array in answers:
		var error := FlockEnvelope.decode_error({"detail": {"code": answer[1], "message": answer[2]}}, answer[0])
		t.equal(error.code, answer[1], "the code is kept")
		t.equal(error.server_message, answer[2], "the server's reason is kept")
		t.check(FlockErrorHints.has_hint(answer[1]) and error.hint() == FlockErrorHints.for_code(answer[1]),
			answer[1] + " has a fix of its own")
		t.check(error.hint() != unhinted, answer[1] + " must not fall back to the no-advice text")
	# The counter-case: a payment code with no hint (the store notification route's own) gets the
	# no-advice text, so the checks above can fail.
	t.check(not FlockErrorHints.has_hint("payment_provider.notification_signature_invalid"))
	t.check(FlockErrorHints.for_failure(FlockError.make(
		"payment_provider.notification_signature_invalid", "x", 401)).begins_with("The message is the server's own reason"),
		"an unhinted payment code reads the no-advice text")

	t.test("a receipt the store has not settled is sent again later; a refused one is not")
	# The store busy or a payment still pending is not final, so the receipt stays unfinished at
	# the store and is redeemed again; telling the game it is final would lose a paid purchase.
	for code in [FlockError.PAYMENT_PROVIDER_STORE_UNAVAILABLE, FlockError.PAYMENT_PROVIDER_RECEIPT_PENDING,
			FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID]:
		t.check(FlockErrorHints.for_code(code).contains(FlockErrorHints.SEND_THE_RECEIPT_AGAIN_LATER), code)
	for code in [FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER,
			FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE, FlockError.PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED]:
		t.check(not FlockErrorHints.for_code(code).contains(FlockErrorHints.SEND_THE_RECEIPT_AGAIN_LATER),
			code + " is not fixed by sending it again")

	t.test("a setup fault a redeem meets says the player has already paid the store")
	# Each of these can answer a receipt the store already charged for; the receipt redeems once fixed.
	for code in [FlockError.SHOP_WALLET_NOT_FOUND, FlockError.SHOP_CURRENCY_TEMPLATE_NOT_FOUND,
			FlockError.SHOP_REWARD_CURRENCY_NOT_HELD, FlockError.SHOP_MALFORMED_REWARD,
			FlockError.SHOP_PACK_GRANTS_NOTHING, FlockError.PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE,
			FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_FOUND, FlockError.PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH,
			FlockError.SHOP_PLAYER_NOT_FOUND, FlockError.SHOP_ITEM_NOT_FOUND]:
		t.check(FlockErrorHints.for_code(code).ends_with(FlockErrorHints.PAID_IN_THE_STORE_ALREADY), code)
	# An emptied note would end every text; it must say what it is for, and the time Google gives.
	t.check(FlockErrorHints.PAID_IN_THE_STORE_ALREADY.contains("already paid the store")
		and FlockErrorHints.PAID_IN_THE_STORE_ALREADY.contains("three days"))
	# The counter-case: a wallet-only refusal never meets a store receipt.
	t.check(not FlockErrorHints.for_code(FlockError.SHOP_INSUFFICIENT_FUNDS).contains("paid the store"))

	t.test("a payment code with several causes names each one as the server words it")
	# [code, the words the fix quotes, the server's message carrying them]. Measured on the local
	# backend on 2026-12-14 where the probe reaches the cause; otherwise the message is read off
	# the backend's raise path (payment_provider/adapters/stores.py, shop/services/redeem_receipt.py).
	var causes: Array = [
		[FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "unreadable", "Receipt rejected: the store returned an unreadable response"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "returned no product id", "Receipt rejected: Apple returned no product id"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "Google returned 400", "Receipt rejected: Google returned 400"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "revoked",
			"Receipt rejected: Apple reports this transaction as refunded or revoked"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_INVALID, "purchase state is 2", "Receipt rejected: purchase state is 2, not purchased"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER, "belongs to a different player",
			"Receipt refused: the store purchase belongs to a different player"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER, "redeemed by another player",
			"Receipt refused: this store transaction was redeemed by another player"],
		[FlockError.PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED, "cannot act as",
			"Google rejected this game's store credentials (Flock cannot act as a@b.iam.gserviceaccount.com (HTTP 403))"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH, "product id configured", "This item has no google_play product id configured"],
		[FlockError.PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH, "but this item sells", "Receipt is for 'gems_10', but this item sells 'gems_100'"],
		[FlockError.SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE, "no web payment provider configured",
			"This game has no web payment provider configured"],
		[FlockError.SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE, "PAYMENT_WEBHOOK_BASE_URL is not configured",
			"PAYMENT_WEBHOOK_BASE_URL is not configured, so the provider would have nowhere to confirm this payment"],
		[FlockError.SHOP_WEBHOOK_PROVIDER_UNKNOWN, "does not open web checkouts", "'paypal' does not open web checkouts"],
		[FlockError.SHOP_WEBHOOK_PROVIDER_UNKNOWN, "Several payment providers are active",
			"Several payment providers are active; name one of stripe, tap"],
		[FlockError.PAYMENT_PROVIDER_CHECKOUT_FAILED, "not valid JSON", "Could not open a tap checkout: response was not valid JSON"],
	]
	for cause: Array in causes:
		t.check(str(cause[2]).contains(cause[1]), "the server says \"%s\" for this cause" % [cause[1]])
		t.check(FlockErrorHints.for_code(cause[0]).contains(cause[1]), "%s names \"%s\"" % [cause[0], cause[1]])
	# The counter-case: a cause the fix does not name is caught.
	t.check(not FlockErrorHints.for_code(FlockError.SHOP_WEBHOOK_PROVIDER_UNKNOWN).contains("purchase state is 2"))

	t.test("a payment setting fault is not worth sending again, and a payment not yet final is not refused for good")
	# The server's settings: no attempt clears them, so a retry only delays the fix.
	for code in [FlockError.PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE, FlockError.SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE]:
		t.check(not FlockError.make(code, "x", 503).is_transient(), code + " is a setting")
	t.check(FlockError.make(FlockError.PAYMENT_PROVIDER_STORE_UNAVAILABLE, "x", 503).is_transient(),
		"the counter-case: a busy store is worth sending again")
	# The same receipt redeems once the payment or the setup is done.
	for answer: Array in [[422, FlockError.PAYMENT_PROVIDER_RECEIPT_PENDING],
			[422, FlockError.PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED], [404, FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_FOUND]]:
		t.check(not FlockError.make(answer[1], "x", answer[0]).is_permanently_refused(), answer[1] + " is not final")
	for answer: Array in [[403, FlockError.PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER],
			[422, FlockError.PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE]]:
		t.check(FlockError.make(answer[1], "x", answer[0]).is_permanently_refused(), "the counter-case: %s is final" % [answer[1]])


# ── Helpers ──────────────────────────────────────────────────────────────────

func _route_table() -> Dictionary:
	return {
		NAME_AVAILABLE: [{"text": '{"name":"Ada","available":true}'}],
		FORGOT: [{"text": '{"success":true}'}],
		RESET: [{"text": '{"success":true}'}],
		SEND_VERIFY: [{"text": '{"success":true}'}],
		VERIFY: [{"text": '{"success":true}'}],
		EMAIL_GENERIC: [{"status": 500, "text": ""}],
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


func _sign_in(t) -> Dictionary:
	var kit := _kit(t)
	(kit["session"] as FlockSession).adopt(
		JSON.parse_string(_login_body()), FlockAuthInfo.METHOD_DEVICE)
	return kit


## A JWT-shaped token expiring [param in_seconds] from now — negative for one
## that is already dead.
func _jwt(tag: String, in_seconds: float) -> String:
	var claims := {"sub": tag, "exp": Time.get_unix_time_from_system() + in_seconds}
	var payload := Marshalls.utf8_to_base64(JSON.stringify(claims)) \
		.replace("+", "-").replace("/", "_").rstrip("=")
	return "h.%s.s" % [payload]


func _login_body() -> String:
	return JSON.stringify({
		"player_id": "p-1",
		"access_token": _jwt("p-1", 3600.0),
		"refresh_token": "r-p-1",
	})


func _accounts_body() -> String:
	return JSON.stringify({"accounts": [
		{"provider": "device_id", "provider_user_id": "dev-1", "email": null},
	]})
