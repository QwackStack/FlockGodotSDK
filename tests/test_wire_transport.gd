extends RefCounted

## F1b — the endpoint table and the response decoder.
##
## The decoder tests deliberately use the wire shapes the spec actually declares,
## not idealised ones. Every fixture here mirrors something the backend really
## sends, because a decoder tested against invented shapes proves nothing.


func run(t) -> void:
	_endpoints(t)
	_decode_success(t)
	_decode_errors(t)


# ── FlockEndpoints ───────────────────────────────────────────────────────────

func _endpoints(t) -> void:
	t.section("FlockEndpoints")

	t.test("the table covers the whole /v1 surface")
	t.equal(FlockEndpoints.ALL.size(), 123)

	t.test("every entry is complete and well-formed")
	var valid_shapes := [
		FlockEndpoints.SHAPE_ENVELOPED, FlockEndpoints.SHAPE_ENVELOPED_NULLABLE,
		FlockEndpoints.SHAPE_ROOT, FlockEndpoints.SHAPE_PAGINATED, FlockEndpoints.SHAPE_EMPTY,
	]
	var malformed := 0
	for key in FlockEndpoints.ALL:
		var ep: Dictionary = FlockEndpoints.ALL[key]
		if not (ep.has("method") and ep.has("path") and ep.has("shape")
				and ep.has("retryable") and ep.has("bearer")):
			malformed += 1
		elif not valid_shapes.has(ep["shape"]) or not str(ep["path"]).begins_with("/v1/"):
			malformed += 1
	t.equal(malformed, 0)

	t.test("lookup returns the endpoint, and an unknown key returns empty")
	# Keys come from the API's own handler names, so they read as intent rather
	# than as a transcription of the path.
	var login: Dictionary = FlockEndpoints.get_endpoint("login_player_with_email_password")
	t.check(not login.is_empty(), "the email login endpoint should exist")
	t.equal(login["path"], "/v1/player/login")
	t.equal(login["method"], "POST")
	t.equal(login["shape"], FlockEndpoints.SHAPE_ROOT)
	t.check(FlockEndpoints.get_endpoint("no_such_endpoint").is_empty())
	t.check(FlockEndpoints.has_endpoint("login_player_with_email_password"))
	t.check(not FlockEndpoints.has_endpoint("no_such_endpoint"))

	t.test("money routes are flagged non-retryable")
	# A re-send can charge a player twice, so retry must never touch these.
	t.check(not FlockEndpoints.get_endpoint("perform_transaction")["retryable"])
	t.check(not FlockEndpoints.get_endpoint("add_game_funds")["retryable"])
	t.check(not FlockEndpoints.get_endpoint("start_checkout")["retryable"])

	t.test("account-linking writes are flagged non-retryable")
	# Not money, but still not a no-op on a second send: a link the server
	# applied and could not acknowledge comes back from a retry as an
	# already-linked conflict, reporting failure for an operation that succeeded.
	# The read is deliberately left retryable.
	for key in ["player_link_device", "player_link_email", "player_link_oauth", "player_unlink"]:
		t.check(not FlockEndpoints.get_endpoint(key)["retryable"], key + " must not be re-sent")
	t.check(FlockEndpoints.get_endpoint("player_list_accounts")["retryable"],
		"listing accounts is a read and stays retryable")

	t.test("renewing a token is flagged non-retryable")
	# The server rotates both tokens as it answers. A second attempt after a lost
	# reply therefore carries a refresh token the server has already replaced, is
	# refused, and ends a sign-in that nothing was wrong with.
	t.check(not FlockEndpoints.get_endpoint("refresh_player_token")["retryable"],
		"a renewal must be sent once and no more")

	t.test("a transaction record is flagged non-retryable")
	# Every send records one, so a re-send after a lost reply records a purchase twice.
	t.check(not FlockEndpoints.get_endpoint("record_transaction")["retryable"])

	t.test("every registration is flagged non-retryable")
	# One that made the account and lost its reply comes back from a re-send as
	# already registered, reporting failure for an account that exists.
	var registrations := 0
	for key in FlockEndpoints.ALL:
		if str(key).begins_with("register_player_with_"):
			registrations += 1
			t.check(not FlockEndpoints.ALL[key]["retryable"], key + " must not be re-sent")
	t.equal(registrations, 5, "apple, device, email, google and steam")

	t.test("the email-code routes are flagged non-retryable")
	# Asking for a code replaces the one before, and using a code spends it, so a
	# re-send leaves a dead code or reports a wrong one after the first send worked.
	for key in ["player_password_forgot", "player_password_reset",
			"player_send_email_verification", "player_verify_email"]:
		t.check(not FlockEndpoints.get_endpoint(key)["retryable"], key + " must not be re-sent")

	t.test("a search is re-sent after a lost answer: the re-send is refused as already queued and replaces it")
	t.check(FlockEndpoints.get_endpoint("create_ticket")["retryable"])

	t.test("the non-retryable set is exactly these thirty-one and nothing else")
	# Named rather than counted: a count would pass just as happily if nineteen
	# entirely different routes had been flipped. `schedule_notification` joined in
	# N2 — a re-send is a second reminder the game can never cancel.
	# `refresh_player_token` joined in 0.18.0, for the rotation above.
	# `start_session` joined in 1.1.0: a start sent again after a lost reply opens a
	# second session on the server. Four party writes joined in 1.4.0, each measured
	# against the running backend: a second create, kick, transfer or disband is
	# refused (already in a party, not a member, not the leader, not found) after
	# the first one worked. Three session writes joined in 1.5.0, measured the same
	# way: a second host opens a second session and ends the first; a second end or
	# hand-over is refused (session not found, not the host). Two joined in 1.15.0:
	# a second kick is refused (not in the session) after the first worked, and a
	# second quick join may move the player out of the session the first seated
	# them in, once it is full. `validate_receipt` joined in 1.22.0: the shop sends it
	# again itself, keeping what an earlier send left unknown. `start_checkout` joined in
	# 1.23.0: a second send opens a second page the player could pay.
	var expected := [
		"add_game_funds", "perform_transaction", "consume_inventory_entry",
		"player_link_device", "player_link_email", "player_link_oauth", "player_unlink",
		"schedule_notification", "refresh_player_token", "record_transaction",
		"register_player_with_apple_route", "register_player_with_device_id",
		"register_player_with_email_password", "register_player_with_google_route",
		"register_player_with_steam_route", "player_password_forgot", "player_password_reset",
		"player_send_email_verification", "player_verify_email", "start_session",
		"create_party", "kick_party_member", "transfer_party_leadership", "disband_party",
		"create_multiplayer_session", "end_multiplayer_session", "transfer_session_host",
		"kick_multiplayer_session_player", "quick_join_multiplayer_session",
		"validate_receipt", "start_checkout",
	]
	var non_retryable: Array[String] = []
	for key in FlockEndpoints.ALL:
		if not FlockEndpoints.ALL[key]["retryable"]:
			non_retryable.append(key)
	non_retryable.sort()
	expected.sort()
	t.equal(non_retryable, expected)

	t.test("nullable routes carry the nullable shape")
	t.equal(FlockEndpoints.get_endpoint("get_my_party")["shape"],
		FlockEndpoints.SHAPE_ENVELOPED_NULLABLE)
	t.equal(FlockEndpoints.get_endpoint("get_player_ban")["shape"],
		FlockEndpoints.SHAPE_ENVELOPED_NULLABLE)

	t.test("shape does NOT follow the path prefix")
	# The whole reason the table is generated: these are not /v1/player/* yet
	# still answer a root model, while plenty of other routes are enveloped.
	t.equal(FlockEndpoints.get_endpoint("perform_transaction")["shape"], FlockEndpoints.SHAPE_ROOT)
	t.equal(FlockEndpoints.get_endpoint("add_game_funds")["shape"], FlockEndpoints.SHAPE_ROOT)

	t.test("build_path fills placeholders")
	t.equal(FlockEndpoints.build_path("/v1/shop/{shop_id}", {"shop_id": "abc"}), "/v1/shop/abc")

	t.test("build_path percent-encodes values")
	# A board name with a space must not silently change which route is called.
	t.equal(
		FlockEndpoints.build_path("/v1/leaderboard/by-name/{name}", {"name": "weekly high"}),
		"/v1/leaderboard/by-name/weekly%20high")

	t.test("build_path leaves an unfilled template alone")
	t.equal(FlockEndpoints.build_path("/v1/shop/{shop_id}"), "/v1/shop/{shop_id}")


# ── FlockEnvelope — success paths ────────────────────────────────────────────

func _decode_success(t) -> void:
	t.section("FlockEnvelope (success)")

	t.test("ENVELOPED unwraps result")
	var enveloped := {"error": {}, "response": {}, "result": {"n": 1}}
	var r := FlockEnvelope.decode(enveloped, 200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(r.ok)
	t.equal(r.value["n"], 1)

	t.test("an empty `error` object is NOT an error")
	# The schema defaults `error` to {}, so presence alone means nothing. Treating
	# {} as a failure would make every successful enveloped call fail.
	t.check(FlockEnvelope.decode(
		{"error": {}, "result": "ok"}, 200, FlockEndpoints.SHAPE_ENVELOPED).ok)
	t.check(FlockEnvelope.decode(
		{"error": null, "result": "ok"}, 200, FlockEndpoints.SHAPE_ENVELOPED).ok)

	t.test("a present-but-null `error.code` is NOT an error — the real server's shape")
	# This is what a live 200 actually looks like, copied off the wire rather
	# than imagined: `{"error": {"code": null}, "response": {"message": null,
	# "code": null}, "result": {...}}`.
	#
	# It broke every enveloped route and no fixture caught it, because the two
	# cases above ({} and null) were the shapes we guessed the server used.
	# `Dictionary.get(key, default)` applies the default only when the key is
	# MISSING; present-and-null returns the null, and str(null) is "<null>" —
	# non-empty, so a success was reported as an error whose code read `<null>`.
	var real_success := {
		"error": {"code": null},
		"response": {"message": null, "code": null},
		"result": {"id": "g-1"},
	}
	var live := FlockEnvelope.decode(real_success, 200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(live.ok, "a real 200 must decode as success — got " + str(live.error))
	t.equal(live.value["id"], "g-1")

	t.test("a present-but-null `response.message` does not become the text \"<null>\"")
	var null_message := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"}, "response": {"message": null}, "result": null},
		200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not null_message.ok)
	t.equal(null_message.error.message, "shop.insufficient_funds",
		"with no message the code is the fallback, never the literal <null>")

	t.test("a populated `error.code` IS an error")
	var coded := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"}, "response": {}, "result": null},
		200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not coded.ok)
	t.equal(coded.error.code, "shop.insufficient_funds")

	t.test("the envelope's response.message is preferred over the bare code")
	var described := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"},
		 "response": {"message": "Not enough Gold"}, "result": null},
		200, FlockEndpoints.SHAPE_ENVELOPED)
	t.equal(described.error.message, "Not enough Gold")

	t.test("ENVELOPED without a result is a decode failure")
	var missing := FlockEnvelope.decode(
		{"error": {}, "response": {}}, 200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not missing.ok)
	t.equal(missing.error.code, FlockError.INVALID_RESPONSE)

	t.test("ENVELOPED_NULLABLE treats a null result as the answer")
	var no_party := FlockEnvelope.decode(
		{"error": {}, "result": null}, 200, FlockEndpoints.SHAPE_ENVELOPED_NULLABLE)
	t.check(no_party.ok, "no party / no ban is a legitimate answer")
	t.check(no_party.value == null)

	t.test("ENVELOPED_NULLABLE tolerates a missing result key")
	var absent := FlockEnvelope.decode({"error": {}}, 200, FlockEndpoints.SHAPE_ENVELOPED_NULLABLE)
	t.check(absent.ok)
	t.check(absent.value == null)

	t.test("ROOT returns the body as the model")
	var root := FlockEnvelope.decode(
		{"access_token": "abc"}, 200, FlockEndpoints.SHAPE_ROOT)
	t.check(root.ok)
	t.equal(root.value["access_token"], "abc")

	t.test("EMPTY succeeds regardless of body")
	t.check(FlockEnvelope.decode(null, 200, FlockEndpoints.SHAPE_EMPTY).ok)
	t.check(FlockEnvelope.decode(null, 204, FlockEndpoints.SHAPE_EMPTY).value == null)

	t.test("PAGINATED exposes items and total")
	var page := {"items": [{"id": 1}, {"id": 2}], "total": 7, "page": 1, "limit": 2}
	var paged := FlockEnvelope.decode(page, 200, FlockEndpoints.SHAPE_PAGINATED)
	t.check(paged.ok)
	t.equal(FlockEnvelope.page_items(paged.value).size(), 2)
	t.equal(FlockEnvelope.page_total(paged.value), 7)

	t.test("page helpers are safe on the wrong shape")
	t.equal(FlockEnvelope.page_items("nonsense").size(), 0)
	t.equal(FlockEnvelope.page_total(null), -1)

	t.test("an enveloped shape rejects a non-object body")
	var wrong := FlockEnvelope.decode([1, 2, 3], 200, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not wrong.ok)
	t.equal(wrong.error.code, FlockError.INVALID_RESPONSE)


# ── FlockEnvelope — error paths ──────────────────────────────────────────────

func _decode_errors(t) -> void:
	t.section("FlockEnvelope (errors)")

	t.test("a coded error arrives under `detail`")
	# CodedErrorResponse = {"detail": {"code", "message"}} — not the envelope.
	var coded := FlockEnvelope.decode(
		{"detail": {"code": "shop.insufficient_funds", "message": "Not enough Gold"}},
		400, FlockEndpoints.SHAPE_ROOT)
	t.check(not coded.ok)
	t.equal(coded.error.code, "shop.insufficient_funds")
	t.equal(coded.error.message, "Not enough Gold")
	t.equal(coded.error.status, 400)

	t.test("422 arrives with `detail` as an ARRAY, not an object")
	var invalid := FlockEnvelope.decode(
		{"detail": [{"loc": ["body", "email"], "msg": "field required", "type": "missing"}]},
		422, FlockEndpoints.SHAPE_ROOT)
	t.check(not invalid.ok)
	t.equal(invalid.error.code, FlockError.VALIDATION_FAILED)
	t.check(invalid.error.message.contains("email"), "should name the offending field")
	t.check(not invalid.error.is_transient(), "a malformed request is a bug, not a wait")

	t.test("402 maps to payment required and does not retry")
	var quota := FlockEnvelope.decode(
		{"detail": {"code": "billing.quota_exceeded", "message": "Out of relay minutes"}},
		402, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not quota.ok)
	t.equal(quota.error.status, 402)
	t.check(not quota.error.is_transient())

	t.test("an error status with no usable body falls back to the status")
	var bare := FlockEnvelope.decode(null, 404, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not bare.ok)
	t.equal(bare.error.code, FlockError.NOT_FOUND)

	t.test("a 5xx is transient")
	t.check(FlockEnvelope.decode(null, 503, FlockEndpoints.SHAPE_ROOT).error.is_transient())

	t.test("an error status wins over the declared shape")
	# A 404 on an enveloped route must not be parsed as an envelope.
	var not_found := FlockEnvelope.decode(
		{"detail": {"code": "shop.not_found", "message": "No such shop"}},
		404, FlockEndpoints.SHAPE_ENVELOPED)
	t.check(not not_found.ok)
	t.equal(not_found.error.code, "shop.not_found")

	t.test("a plain string detail is used as the message")
	var plain := FlockEnvelope.decode({"detail": "Not authenticated"}, 401, FlockEndpoints.SHAPE_ROOT)
	t.equal(plain.error.code, FlockError.UNAUTHORIZED)
	t.equal(plain.error.message, "Not authenticated")

	t.test("a coded error keeps the server's own message as server_message")
	t.equal(coded.error.server_message, "Not enough Gold")
	var enveloped_coded := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"}, "response": {"message": "Not enough Gold"}},
		400, FlockEndpoints.SHAPE_ENVELOPED)
	t.equal(enveloped_coded.error.server_message, "Not enough Gold", "the error riding the envelope, on a failed status")
	var success_shaped := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"}, "response": {"message": "Not enough Gold"}, "result": null},
		200, FlockEndpoints.SHAPE_ENVELOPED)
	t.equal(success_shaped.error.server_message, "Not enough Gold", "and on a success status")

	t.test("a coded error with no message of its own leaves server_message empty")
	var unsaid := FlockEnvelope.decode({"detail": {"code": "shop.insufficient_funds", "message": null}},
		400, FlockEndpoints.SHAPE_ROOT)
	t.equal(unsaid.error.server_message, "")
	t.equal(unsaid.error.message, "shop.insufficient_funds", "the code stands in, never the text <null>")
	var unsaid_enveloped := FlockEnvelope.decode(
		{"error": {"code": "shop.insufficient_funds"}, "response": {"message": null}, "result": null},
		200, FlockEndpoints.SHAPE_ENVELOPED)
	t.equal(unsaid_enveloped.error.server_message, "")

	t.test("an answer with no Flock code, or none at all, leaves server_message empty")
	t.equal(plain.error.server_message, "", "a string detail carries no code")
	t.equal(invalid.error.server_message, "", "nor does a validation list")
	t.equal(bare.error.server_message, "", "nor a bare status")
	t.equal(FlockError.make(FlockError.TIMEOUT, "No answer from the server: no answer in time").server_message, "",
		"a transport failure never reached a server that could say anything")
