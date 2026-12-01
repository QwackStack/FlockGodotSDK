extends RefCounted

## A4 — account linking: link device/email/oauth, unlink, list accounts.
##
## [b]The defect this suite exists to catch is a field name.[/b] Signing in with
## Google sends `id_token`, with Apple `identity_token`, with Steam
## `session_ticket` — but [i]linking[/i] any of them sends a bare `token`, on a
## route one path segment away from the sign-in one. Two body shapes for the same
## credential, on adjacent routes, in the same file. A live run would catch it
## (the server answers 422 naming the field it wanted), but a fixture never can:
## a fixture is written to match whatever the SDK already sends, so it agrees
## with a typo. Only an assertion on the encoded body finds this.
##
## [method _the_two_body_shapes] therefore pins both directions — link sends
## `token` and never a sign-in field, sign-in sends its own field and never
## `token` — because getting either half backwards produces the same symptom.
##
## Reuses A1's route-aware fake, which answers on a later frame. A fake that
## resolved synchronously would take the fast path through every handle chain and
## prove nothing about the asynchronous one.

const AuthSuite := preload("res://tests/test_auth.gd")

const LINK_DEVICE := "/v1/player/link/device"
const LINK_EMAIL := "/v1/player/link/email"
const LINK_OAUTH := "/v1/player/link/oauth/"
const ACCOUNTS := "/v1/player/accounts"
const UNLINK := "/v1/player/unlink/"
const REFRESH := "/v1/player/token/refresh"
const SEND_VERIFICATION := "/v1/player/email/send-verification"
const VERIFY_EMAIL := "/v1/player/email/verify"

## Registered last, answering 500, so a call that lands on it fails loudly.
## `/v1/player/link` is a prefix of all three link routes and the fake matches by
## substring, so registering this first would swallow every one of them and the
## suite would pass while asserting nothing. Same trap as `/v1/player/login`.
const LINK_GENERIC := "/v1/player/link"


## Everything A4 must get right, per route: the endpoint key, the path it must
## resolve to, whether the route carries a body, and whether it may be re-sent.
##
## [b]`retryable` is the load-bearing column here.[/b] The four writes are not
## idempotent — a link the server applied but could not acknowledge comes back
## from a retry as an already-linked conflict, reporting failure for an operation
## that succeeded. Only the read may be re-sent freely.
static func _routes() -> Array:
	return [
		{"key": "player_link_device", "path": "/v1/player/link/device", "method": "POST", "body": true, "retryable": false},
		{"key": "player_link_email", "path": "/v1/player/link/email", "method": "POST", "body": true, "retryable": false},
		{"key": "player_link_oauth", "path": "/v1/player/link/oauth/{provider}", "method": "POST", "body": true, "retryable": false},
		{"key": "player_list_accounts", "path": "/v1/player/accounts", "method": "GET", "body": false, "retryable": true},
		{"key": "player_unlink", "path": "/v1/player/unlink/{provider}", "method": "POST", "body": false, "retryable": false},
	]


## The providers whose sign-in field name must never leak into a link body.
static func _providers() -> Array:
	return [
		{"name": "Google", "provider": FlockAuthInfo.METHOD_GOOGLE, "sign_in": "sign_in_with_google", "field": "id_token"},
		{"name": "Apple", "provider": FlockAuthInfo.METHOD_APPLE, "sign_in": "sign_in_with_apple", "field": "identity_token"},
		{"name": "Steam", "provider": FlockAuthInfo.METHOD_STEAM, "sign_in": "sign_in_with_steam", "field": "session_ticket"},
	]


func run(t) -> void:
	_endpoint_table(t)
	await _guards(t)
	await _routing(t)
	await _bodies(t)
	await _the_two_body_shapes(t)
	await _responses(t)
	await _async_and_seam(t)


# ── The table this suite trusts ──────────────────────────────────────────────

## Asserts the suite's own expectations against [FlockEndpoints] before using
## them. Without this the fake could match a route the SDK never calls, and every
## assertion below would pass against a fiction.
func _endpoint_table(t) -> void:
	t.section("A4 — endpoint table")

	for r in _routes():
		var key: String = r["key"]

		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue

		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s" % [key, r["path"]])
		t.equal(endpoint["path"], r["path"])

		t.test("%s is %s, root-shaped and authenticated" % [key, r["method"]])
		t.equal(endpoint["method"], r["method"])
		t.equal(endpoint["shape"], FlockEndpoints.SHAPE_ROOT,
			"all five answer PlayerAccountsResponse at the root, not in an envelope")
		t.equal(endpoint["bearer"], true, "linking is always about the signed-in player")

		# Pins the idempotency decision rather than merely applying it. A link is
		# not a no-op on a second send, so a transient failure must surface
		# rather than be retried into an already-linked conflict.
		t.test("%s is %s" % [key, "retryable" if r["retryable"] else "NOT retryable — re-sending it is not a no-op"])
		t.equal(endpoint["retryable"], r["retryable"])

	t.test("the linking methods exist on FlockAuthProvider")
	var kit := _kit(t)
	var auth := FlockAuthProvider.new(kit["http"], kit["session"], kit["events"])
	for name in ["link_device", "link_email", "link_oauth", "list_linked_accounts", "unlink"]:
		t.check(auth.has_method(name), "missing " + name)


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("A4 — guards")

	# Every call on this surface needs a session: the bearer is what says which
	# account to link to, so without one there is nothing the server could do.
	var signed_out := [
		{"label": "link_device", "run": func(a): return a.link_device("dev-1")},
		{"label": "link_email", "run": func(a): return a.link_email("a@b.test", "pw")},
		{"label": "link_oauth", "run": func(a): return a.link_oauth("google", _jwt("tok"))},
		{"label": "list_linked_accounts", "run": func(a): return a.list_linked_accounts()},
		{"label": "unlink", "run": func(a): return a.unlink("google")},
	]

	for c in signed_out:
		var kit := _kit(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])

		t.test("%s refuses while signed out" % [c["label"]])
		var refused: FlockResult = await t.await_request(c["run"].call(auth))
		t.check(not refused.ok)
		t.equal(refused.error_code(), FlockError.NOT_SIGNED_IN)

		t.test("%s: a guard failure never reaches the network" % [c["label"]])
		t.equal(http.calls.size(), 0)

	var bad_args := [
		{"label": "link_email with no email", "run": func(a): return a.link_email("", "pw"),
			"code": FlockError.INVALID_ARGUMENT},
		{"label": "link_email with no password", "run": func(a): return a.link_email("a@b.test", ""),
			"code": FlockError.INVALID_ARGUMENT},
		{"label": "link_oauth with no provider", "run": func(a): return a.link_oauth("", "tok"),
			"code": FlockError.INVALID_ARGUMENT},
		{"label": "link_oauth with no token", "run": func(a): return a.link_oauth("google", ""),
			"code": FlockError.INVALID_ARGUMENT},
		{"label": "unlink with no provider", "run": func(a): return a.unlink(""),
			"code": FlockError.INVALID_ARGUMENT},
	]

	for c in bad_args:
		var kit := _sign_in(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])

		t.test("%s is refused before anything is sent" % [c["label"]])
		var refused: FlockResult = await t.await_request(c["run"].call(auth))
		t.check(not refused.ok)
		t.equal(refused.error_code(), c["code"])
		t.equal(http.calls.size(), 0, "an empty provider would otherwise address a different route")


# ── Routing ──────────────────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("A4 — routing")

	var kit := _sign_in(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = _route_table()

	t.test("link_device posts to /v1/player/link/device")
	var linked_device: FlockResult = await t.await_request(auth.link_device("dev-1"))
	t.check(linked_device.ok, "link_device should have succeeded")
	t.equal(http.count(LINK_DEVICE), 1)

	t.test("link_email posts to /v1/player/link/email")
	var linked_email: FlockResult = await t.await_request(auth.link_email("a@b.test", "pw"))
	t.check(linked_email.ok, "link_email should have succeeded")
	t.equal(http.count(LINK_EMAIL), 1)

	t.test("link_oauth puts the provider in the path")
	var linked_oauth: FlockResult = await t.await_request(auth.link_oauth("google", _jwt("tok")))
	t.check(linked_oauth.ok, "link_oauth should have succeeded")
	t.equal(http.count(LINK_OAUTH + "google"), 1)

	t.test("list_linked_accounts gets /v1/player/accounts")
	var listed: FlockResult = await t.await_request(auth.list_linked_accounts())
	t.check(listed.ok, "list_linked_accounts should have succeeded")
	t.equal(http.count(ACCOUNTS), 1)

	t.test("unlink puts the provider in the path")
	var unlinked: FlockResult = await t.await_request(auth.unlink("google"))
	t.check(unlinked.ok, "unlink should have succeeded")
	t.equal(http.count(UNLINK + "google"), 1)

	t.test("no linking call fell through to the generic /v1/player/link route")
	t.equal(http.count(LINK_GENERIC), 0)

	# `link` is a substring of `unlink`, which is exactly the shape that has
	# silently swallowed calls in this project before.
	t.test("unlink is not matched by any of the link routes")
	t.equal(http.count(LINK_DEVICE), 1, "still one — unlink must not have landed here")
	t.equal(http.count(LINK_EMAIL), 1)

	t.test("device_id reaches the path unmangled — it is the odd value out")
	# Every other provider is its own lowercase name; this one carries an
	# underscore, and a percent-encoded one would address a route that does not
	# exist while looking almost right in a log.
	var kit2 := _sign_in(t)
	var http2 = kit2["http"]
	var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
	http2.routes = {UNLINK + "device_id": [{"text": _accounts_body()}]}
	var dropped: FlockResult = await t.await_request(auth2.unlink(FlockAuthInfo.METHOD_DEVICE))
	t.check(dropped.ok, "unlink device_id should have succeeded")
	t.equal(http2.count(UNLINK + "device_id"), 1)


# ── Bodies ───────────────────────────────────────────────────────────────────

func _bodies(t) -> void:
	t.section("A4 — request bodies")

	var kit := _sign_in(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = _route_table()

	await t.await_request(auth.link_device("dev-1"))
	var device_body: Dictionary = JSON.parse_string(http.bodies[LINK_DEVICE])

	t.test("link_device sends device_type and device_id")
	t.equal(device_body.get("device_id", null), "dev-1")
	t.equal(device_body.get("device_type", null), FlockAuthProvider.device_type())

	t.test("link_device sends nothing else — the route takes two members")
	t.equal(device_body.size(), 2)

	t.test("link_device defaults to this device's own id")
	var calls_before_default: int = http.calls.size()
	var linked: FlockResult = await t.await_request(auth.link_device())
	# A machine can report no id (web, iOS, a Linux container with no machine id): then
	# nothing is sent and the call says why, instead of linking a blank id.
	if FlockAuthProvider.this_device_id().is_empty():
		t.equal(linked.error.code if linked.error else "", FlockError.INVALID_ARGUMENT)
		t.equal(http.calls.size(), calls_before_default)
	else:
		t.equal(JSON.parse_string(http.bodies[LINK_DEVICE])["device_id"],
			FlockAuthProvider.this_device_id())

	await t.await_request(auth.link_email("ada@example.test", "pw-1"))
	var email_body: Dictionary = JSON.parse_string(http.bodies[LINK_EMAIL])

	t.test("link_email sends email and password")
	t.equal(email_body.get("email", null), "ada@example.test")
	t.equal(email_body.get("password", null), "pw-1")

	t.test("link_email sends no display name — the link route takes none")
	t.equal(email_body.size(), 2)

	t.test("unlink sends no body at all")
	# The provider names which credential to drop and the bearer names whose, so
	# there is nothing left to put in a body.
	await t.await_request(auth.unlink("google"))
	t.equal(http.bodies[UNLINK + "google"], "")

	t.test("list_linked_accounts sends no body")
	await t.await_request(auth.list_linked_accounts())
	t.equal(http.bodies[ACCOUNTS], "")


# ── The trap: two body shapes for the same credential ───────────────────────

## Pins both directions of the link-vs-sign-in field split.
##
## Asserting only that a link sends `token` would still pass if the SDK had
## somehow started sending `token` on sign-in too, and vice versa. The mistake is
## symmetric, so the assertions have to be.
func _the_two_body_shapes(t) -> void:
	t.section("A4 — the bare `token` link body")

	for p in _providers():
		var kit := _sign_in(t)
		var http = kit["http"]
		var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
		var link_route: String = LINK_OAUTH + str(p["provider"])
		http.routes = {
			link_route: [{"text": _accounts_body()}],
			"/v1/player/login/" + str(p["provider"]): [{"text": _login_body()}],
			LINK_GENERIC: [{"status": 500, "text": ""}],
		}

		var link_cred := _cred(p, "cred-link")
		await t.await_request(auth.link_oauth(p["provider"], link_cred))
		var link_body: Dictionary = JSON.parse_string(http.bodies[link_route])

		t.test("linking %s sends the credential as a bare `token`" % [p["name"]])
		t.equal(link_body.get("token", null), link_cred)

		t.test("linking %s does NOT send `%s` — that is the sign-in name" % [p["name"], p["field"]])
		t.check(not link_body.has(p["field"]),
			"the link route takes `token`; sending %s is the mistake this suite exists for"
				% [p["field"]])

		t.test("linking %s sends no other provider's sign-in field either" % [p["name"]])
		for other in _providers():
			t.check(not link_body.has(other["field"]), "must not send " + str(other["field"]))

		t.test("linking %s sends `token` and nothing else" % [p["name"]])
		t.equal(link_body.size(), 1)

		# The other half. Same provider, same credential, adjacent route, and the
		# field name must NOT have converged on the link route's spelling.
		# Captured in a variable rather than rebuilt inline: a JWT fixture embeds
		# `exp`, so calling _cred twice would produce two different strings and
		# the comparison below would be asserting nothing.
		var signin_cred := _cred(p, "cred-signin")
		await t.await_request(auth.call(p["sign_in"], signin_cred))
		var login_body: Dictionary = JSON.parse_string(
			http.bodies["/v1/player/login/" + str(p["provider"])])

		t.test("signing in with %s still sends `%s`, not `token`" % [p["name"], p["field"]])
		t.equal(login_body.get(p["field"], null), signin_cred)
		t.check(not login_body.has("token"),
			"sign-in must not have adopted the link route's field name")


# ── Responses ────────────────────────────────────────────────────────────────

func _responses(t) -> void:
	t.section("A4 — PlayerAccountsResponse")

	var kit := _sign_in(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = {ACCOUNTS: [{"text": JSON.stringify({"accounts": [
		{
			"provider": "email",
			"provider_user_id": "ada@example.test",
			"email": "ada@example.test",
			"email_verified": true,
		},
		{"provider": "device_id", "provider_user_id": "dev-1", "email": null},
		"not an object",
	]})}]}

	var listed: FlockResult = await t.await_request(auth.list_linked_accounts())

	t.test("the account list decodes into FlockLinkedAccount values")
	t.check(listed.ok, "listing should have succeeded")
	t.equal(listed.value.size(), 2, "the malformed entry is skipped, not turned into a blank account")

	var first: FlockLinkedAccount = listed.value[0]
	t.test("every member of a linked account is read")
	t.equal(first.provider, "email")
	t.equal(first.provider_user_id, "ada@example.test")
	t.equal(first.email, "ada@example.test")
	t.equal(first.email_verified, true)
	t.check(first.has_email())

	var second: FlockLinkedAccount = listed.value[1]
	t.test("a null email reads as absent, not as the string \"<null>\"")
	t.equal(second.email, "")
	t.check(not second.has_email())

	t.test("email_verified defaults to false when the server omits it")
	t.equal(second.email_verified, false)

	t.test("an empty accounts array is an empty list, not a failure")
	var kit2 := _sign_in(t)
	var http2 = kit2["http"]
	var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
	http2.routes = {ACCOUNTS: [{"text": '{"accounts":[]}'}]}
	var empty: FlockResult = await t.await_request(auth2.list_linked_accounts())
	t.check(empty.ok)
	t.equal(empty.value.size(), 0)

	# An absent `accounts` is the SDK having misread the response. Reporting it
	# as an empty list would tell a game the player has no way into their account.
	for bad in ['{"other":1}', '{"accounts":"nope"}']:
		var kit3 := _sign_in(t)
		var http3 = kit3["http"]
		var auth3 := FlockAuthProvider.new(http3, kit3["session"], kit3["events"])
		http3.routes = {ACCOUNTS: [{"text": bad}]}

		t.test("a response with no accounts array fails rather than reporting none: " + bad)
		var malformed: FlockResult = await t.await_request(auth3.list_linked_accounts())
		t.check(not malformed.ok, "an unreadable list must not look like an empty one")
		t.equal(malformed.error_code(), FlockError.INVALID_RESPONSE)

	t.test("a link answers with the whole updated list, so no re-read is needed")
	var kit4 := _sign_in(t)
	var http4 = kit4["http"]
	var auth4 := FlockAuthProvider.new(http4, kit4["session"], kit4["events"])
	http4.routes = _route_table()
	var after_link: FlockResult = await t.await_request(auth4.link_email("a@b.test", "pw"))
	t.check(after_link.ok)
	t.equal(after_link.value.size(), 2, "the link response carries the full credential list")
	t.equal(http4.count(ACCOUNTS), 0, "linking must not need a follow-up read")

	t.test("a server error passes through untouched")
	var kit5 := _sign_in(t)
	var http5 = kit5["http"]
	var auth5 := FlockAuthProvider.new(http5, kit5["session"], kit5["events"])
	http5.max_attempts = 1
	http5.routes = {LINK_EMAIL: [{"status": 409, "text": '{"detail":{"code":"player.already_linked"}}'}]}
	var conflict: FlockResult = await t.await_request(auth5.link_email("a@b.test", "pw"))
	t.check(not conflict.ok)
	t.equal(conflict.error.status if conflict.error != null else -1, 409)


# ── The asynchronous path and the 401 seam ──────────────────────────────────

func _async_and_seam(t) -> void:
	t.section("A4 — deferred completion and the 401 seam")

	var kit := _sign_in(t)
	var http = kit["http"]
	var auth := FlockAuthProvider.new(http, kit["session"], kit["events"])
	http.routes = _route_table()

	t.test("a linking call completes on a later frame, never inline")
	# The whole handle shape rests on this: a subscriber connects after the
	# method returns, so a handle already resolved would be missed entirely.
	var handle: FlockRequest = auth.list_linked_accounts()
	t.check(not handle.is_done(),
		"a handle resolved before the call returned would be missed by every subscriber")
	var listed: FlockResult = await t.await_request(handle)
	t.check(listed.ok)

	t.test("the result survives the extra handle chain _accounts_from adds")
	# _accounts_from wraps the transport's handle in a second one. An
	# intermediate handle nothing else references is exactly the object that has
	# been collected before its own deferred emit in this codebase before,
	# turning an await into a silent hang.
	await t.settle()
	t.check(handle.is_done() and handle.result != null)

	t.test("a 401 on a link refreshes once and retries")
	var kit2 := _sign_in(t)
	var http2 = kit2["http"]
	var auth2 := FlockAuthProvider.new(http2, kit2["session"], kit2["events"])
	http2.max_attempts = 1
	http2.routes = {
		LINK_EMAIL: [{"status": 401, "text": ""}, {"text": _accounts_body()}],
		REFRESH: [{"text": _login_body()}],
		LINK_GENERIC: [{"status": 500, "text": ""}],
	}
	var recovered: FlockResult = await t.await_request(auth2.link_email("a@b.test", "pw"))
	t.check(recovered.ok, "the retry should have succeeded")
	t.equal(http2.count(REFRESH), 1)
	t.equal(http2.count(LINK_EMAIL), 2, "original call, then the retry")

	var writes := [
		{"label": "link_device", "route": LINK_DEVICE,
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.link_device("dev-1")},
		{"label": "link_email", "route": LINK_EMAIL,
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.link_email("a@b.test", "pw")},
		{"label": "link_oauth", "route": LINK_OAUTH + "google",
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.link_oauth("google", _jwt("tok"))},
		{"label": "unlink", "route": UNLINK + "google",
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.unlink("google")},
		{"label": "send_email_verification", "route": SEND_VERIFICATION,
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.send_email_verification()},
		{"label": "verify_email", "route": VERIFY_EMAIL,
			"run": func(a: FlockAuthProvider) -> FlockRequest: return a.verify_email("123456")},
	]
	for write in writes:
		for cancelled in [true, false]:
			t.test("%s %s while its renewal is held is %s" % [write["label"],
				["not cancelled", "cancelled"][int(cancelled)],
				["sent again once", "not sent again"][int(cancelled)]])
			var kit_c := _sign_in(t)
			var http_c = kit_c["http"]
			var auth_c := FlockAuthProvider.new(http_c, kit_c["session"], kit_c["events"])
			http_c.routes = _route_table()
			http_c.routes[SEND_VERIFICATION] = [{"text": '{"success":true}'}]
			http_c.routes[VERIFY_EMAIL] = [{"text": '{"success":true}'}]
			http_c.routes[write["route"]] = [{"status": 401, "text": ""},
				http_c.routes.get(write["route"], [{"text": _accounts_body()}])[0]]
			http_c.routes[REFRESH] = [{"held": true, "text": _login_body()}]
			var sending: FlockRequest = write["run"].call(auth_c)
			for _frame in 20:
				if http_c.count(REFRESH) > 0:
					break
				await t.settle()
			t.equal(http_c.count(REFRESH), 1, "the precondition: the renewal is on its way")
			if cancelled:
				sending.cancel()
			http_c.release()
			var answered: FlockResult = await t.await_request(sending)
			for _frame in 3:
				await t.settle()
			t.equal(http_c.count(write["route"]), 1 if cancelled else 2,
				"nothing is sent for a call the game was told was cancelled")
			t.check(answered.ok != cancelled, answered.error_code() if not answered.ok else "ok")

	# The table says these writes are not retryable; this proves the transport
	# acts on it. Asserting the flag alone would pass even if the retry policy
	# ignored it entirely.
	for key in ["link_email", "link_device", "unlink"]:
		var kit_w := _sign_in(t)
		var http_w = kit_w["http"]
		var auth_w := FlockAuthProvider.new(http_w, kit_w["session"], kit_w["events"])
		http_w.max_attempts = 4
		http_w.routes = {
			LINK_EMAIL: [{"status": 500, "text": ""}],
			LINK_DEVICE: [{"status": 500, "text": ""}],
			UNLINK + "google": [{"status": 500, "text": ""}],
			LINK_GENERIC: [{"status": 500, "text": ""}],
		}

		var route: String = LINK_EMAIL
		var handle_w: FlockRequest = null
		match key:
			"link_email": handle_w = auth_w.link_email("a@b.test", "pw")
			"link_device":
				route = LINK_DEVICE
				handle_w = auth_w.link_device("dev-1")
			"unlink":
				route = UNLINK + "google"
				handle_w = auth_w.unlink("google")

		t.test("%s is sent once and never retried, even on a transient 500" % [key])
		# A 500 is transient, so only the route's own non-idempotency stops the
		# re-send — a write the server may already have applied must not go twice.
		var failed_w: FlockResult = await t.await_request(handle_w)
		t.check(not failed_w.ok)
		t.equal(http_w.count(route), 1, "a re-sent link would come back as an already-linked conflict")

	t.test("listing accounts IS retried — a read is safe to re-send")
	# The contrast matters: turning off retry for the whole surface would cost
	# the read its resilience for no reason.
	var kit_r := _sign_in(t)
	var http_r = kit_r["http"]
	var auth_r := FlockAuthProvider.new(http_r, kit_r["session"], kit_r["events"])
	http_r.max_attempts = 3
	http_r.routes = {ACCOUNTS: [{"status": 500, "text": ""}]}
	var read_failed: FlockResult = await t.await_request(auth_r.list_linked_accounts())
	t.check(not read_failed.ok)
	t.equal(http_r.count(ACCOUNTS), 3, "the read should exhaust its attempts")

	t.test("unlinking does not sign the player out")
	# The access token stays valid until it expires or is revoked; what changes
	# is how the player gets back in next time.
	var kit3 := _sign_in(t)
	var http3 = kit3["http"]
	var auth3 := FlockAuthProvider.new(http3, kit3["session"], kit3["events"])
	http3.routes = _route_table()
	await t.await_request(auth3.unlink("google"))
	t.check(auth3.is_signed_in(), "unlink must not clear the session")
	t.equal(auth3.player_id(), "p-1")


# ── Helpers ──────────────────────────────────────────────────────────────────

## Specific routes first, the generic `/v1/player/link` decoy last. It answers
## 500, so a call that falls through to it fails loudly instead of quietly
## succeeding on the wrong endpoint.
func _route_table() -> Dictionary:
	return {
		LINK_DEVICE: [{"text": _accounts_body()}],
		LINK_EMAIL: [{"text": _accounts_body()}],
		LINK_OAUTH + "google": [{"text": _accounts_body()}],
		ACCOUNTS: [{"text": _accounts_body()}],
		UNLINK + "google": [{"text": _accounts_body()}],
		LINK_GENERIC: [{"status": 500, "text": ""}],
	}


## A JWT-shaped, unexpired credential. A5 validates Google and Apple tokens
## locally before sending, so an opaque string never reaches the transport.
func _jwt(tag: String) -> String:
	var claims := {"sub": tag, "exp": Time.get_unix_time_from_system() + 3600.0}
	var payload := Marshalls.utf8_to_base64(JSON.stringify(claims)) 		.replace("+", "-").replace("/", "_").rstrip("=")
	return "h.%s.s" % [payload]


## Per-provider credential: a JWT for Google and Apple, opaque hex for Steam,
## matching what each platform actually hands the caller.
func _cred(provider: Dictionary, tag: String) -> String:
	return tag if provider["provider"] == FlockAuthInfo.METHOD_STEAM else _jwt(tag)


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


## A kit whose session is already signed in — the precondition of every call on
## this surface.
func _sign_in(t) -> Dictionary:
	var kit := _kit(t)
	(kit["session"] as FlockSession).adopt(
		JSON.parse_string(_login_body()), FlockAuthInfo.METHOD_DEVICE)
	return kit


## A `PlayerAccountsResponse`: the player reachable through two credentials.
func _accounts_body() -> String:
	return JSON.stringify({"accounts": [
		{"provider": "device_id", "provider_user_id": "dev-1", "email": null},
		{
			"provider": "email",
			"provider_user_id": "ada@example.test",
			"email": "ada@example.test",
			"email_verified": true,
		},
	]})


## A login/refresh response carrying a token that has not expired, so nothing
## refreshes unless a route is made to answer 401 on purpose.
func _login_body() -> String:
	var claims := {"sub": "p-1", "exp": Time.get_unix_time_from_system() + 3600.0}
	var payload := Marshalls.utf8_to_base64(JSON.stringify(claims)) \
		.replace("+", "-").replace("/", "_").rstrip("=")
	return JSON.stringify({
		"player_id": "p-1",
		"access_token": "h.%s.s" % [payload],
		"refresh_token": "r-p-1",
	})
