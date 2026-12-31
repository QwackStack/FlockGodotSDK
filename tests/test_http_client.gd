extends RefCounted

## F1b — transport behaviour: headers, encoding, retry policy, offline latch.
##
## Runs entirely against a fake exchange. Nothing here needs a server, which is
## the point: retry and reachability are policy, and policy should be provable
## without depending on a backend being up.


## Substitutes the one method that touches the network, feeding canned outcomes
## in sequence. Everything above it — decoding, retry, the latch, the queue —
## is the real implementation.
class FakeClient extends FlockHttpClient:
	var scripted: Array = []
	var attempts: int = 0
	var seen_urls: Array[String] = []
	var seen_headers: PackedStringArray = PackedStringArray()
	var seen_body: String = ""

	func _dispatch(state: Dictionary) -> void:
		attempts += 1
		seen_urls.append(str(state["url"]))
		seen_body = str(state["body"])
		seen_headers = _headers_for(state)

		var index: int = mini(attempts - 1, scripted.size() - 1)
		var canned: Dictionary = scripted[index] if not scripted.is_empty() else {}
		_handle_exchange(
			state,
			int(canned.get("result_code", HTTPRequest.RESULT_SUCCESS)),
			int(canned.get("status", 200)),
			str(canned.get("text", "")),
			PackedStringArray(canned.get("headers", [])))

	func header_value(prefix: String) -> String:
		for header in seen_headers:
			if header.begins_with(prefix):
				return header.substr(prefix.length())
		return ""

	func has_header(prefix: String) -> bool:
		for header in seen_headers:
			if header.begins_with(prefix):
				return true
		return false



## Holds every exchange until the test delivers it, so an answer can be made to
## land after the client has been configured again.
class HeldClient extends FlockHttpClient:
	var held: Array = []

	func _dispatch(state: Dictionary) -> void:
		held.append(state)

	func deliver(index: int, result_code: int, status: int = 0) -> void:
		_handle_exchange(held[index], result_code, status, "")


func run(t) -> void:
	await _guards(t)
	await _headers_and_encoding(t)
	await _retry(t)
	await _offline_latch(t)
	await _concurrency(t)
	await _paused_game(t)
	await _redirects(t)
	await _out_of_the_tree(t)


## The engine errors and error messages printed while [param body] runs, through a Logger (Godot
## 4.5 and later). On an engine without one it answers ["no logger"].
func _engine_errors_during(body: Callable) -> Array:
	if not ClassDB.class_exists("Logger"):
		await body.call()
		return ["no logger"]
	var source := GDScript.new()
	source.source_code = "\n".join([
		"extends Logger",
		"var errors: Array = []",
		"func _log_error(_function, _file, _line, code, rationale, _notify, _type, _backtraces):",
		"\terrors.append(str(rationale) if str(rationale) != \"\" else str(code))",
		# A Unicode parsing error reaches a logger as an error message, not as an error.
		"func _log_message(message, error):",
		"\tif error:",
		"\t\terrors.append(str(message))",
	])
	source.reload()
	var listener: Object = source.new()
	OS.call("add_logger", listener)
	await body.call()
	OS.call("remove_logger", listener)
	return listener.errors


func _make(t, scripted: Array) -> FakeClient:
	var client := FakeClient.new()
	client.scripted = scripted
	client.configure("https://api.example.test", "key-123")
	client.retry_base_delay_seconds = 0.01
	t.root.add_child(client)
	return client


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("FlockHttpClient (guards)")

	t.test("an unknown endpoint key fails without dispatching")
	var client := _make(t, [{}])
	var unknown: FlockResult = await t.await_request(client.send("no_such_endpoint"))
	t.check(not unknown.ok)
	t.equal(unknown.error.code, FlockError.INVALID_ARGUMENT)
	t.equal(client.attempts, 0)
	client.queue_free()

	t.test("an unconfigured client fails before touching the network")
	var bare := FakeClient.new()
	bare.scripted = [{}]
	t.root.add_child(bare)
	var not_ready: FlockResult = await t.await_request(bare.send("get_assets"))
	t.check(not not_ready.ok)
	t.equal(not_ready.error.code, FlockError.NOT_INITIALIZED)
	t.equal(bare.attempts, 0)
	bare.queue_free()


# ── Headers, body, URL ───────────────────────────────────────────────────────

func _headers_and_encoding(t) -> void:
	t.section("FlockHttpClient (headers and encoding)")

	t.test("the API key is sent on every request")
	var client := _make(t, [{"status": 200, "text": '{"error":{},"result":[]}'}])
	await t.await_request(client.send("get_assets"))
	t.equal(client.header_value("X-Flock-API-Key: "), "key-123")

	t.test("the game version header is ALWAYS sent, never conditionally")
	# It used to be appended only when set, which quietly turned a missing
	# setting into the server's misleading "not found". The client refuses to
	# initialize without a version, so the header is unconditional here and both
	# reference engines do the same.
	t.check(client.has_header("X-Game-Version-ID: "))

	t.test("no bearer header when signed out")
	t.check(not client.has_header("Authorization: "))

	t.test("the game version header appears once configured")
	client.game_version_id = "gv-9"
	await t.await_request(client.send("get_assets"))
	t.equal(client.header_value("X-Game-Version-ID: "), "gv-9")

	t.test("the bearer rides along once set")
	client.set_bearer("tok-abc")
	await t.await_request(client.send("get_assets"))
	t.equal(client.header_value("Authorization: "), "Bearer tok-abc")
	t.check(client.has_bearer())

	t.test("clearing the bearer removes the header")
	client.clear_bearer()
	await t.await_request(client.send("get_assets"))
	t.check(not client.has_header("Authorization: "))
	t.check(not client.has_bearer())

	t.test("a GET carries no body and no Content-Type")
	t.equal(client.seen_body, "")
	t.check(not client.has_header("Content-Type: "))

	t.test("null members are omitted from the body, not sent empty")
	await t.await_request(client.send(
		"login_player_with_email_password",
		{"email": "a@b.c", "password": "pw", "display_name": null}))
	var sent: Variant = JSON.parse_string(client.seen_body)
	t.check(typeof(sent) == TYPE_DICTIONARY)
	t.check(not (sent as Dictionary).has("display_name"), "null member should be omitted")
	t.equal((sent as Dictionary)["email"], "a@b.c")
	t.check(client.has_header("Content-Type: "))

	t.test("path parameters and query strings are built into the URL")
	await t.await_request(client.send(
		"get_shop", null, {"shop_id": "s 1"}, {"patch_id": "p&2"}))
	var url: String = client.seen_urls[client.seen_urls.size() - 1]
	t.check(url.contains("/v1/shop/s%201"), "path param should be encoded — got " + url)
	t.check(url.contains("patch_id=p%262"), "query value should be encoded — got " + url)

	t.test("a null query member is skipped")
	await t.await_request(client.send("get_assets", null, {}, {"cursor": null}))
	t.check(not client.seen_urls[client.seen_urls.size() - 1].contains("cursor"))
	client.queue_free()


# ── Retry policy ─────────────────────────────────────────────────────────────

func _retry(t) -> void:
	t.section("FlockHttpClient (retry)")

	t.test("a transient failure is retried and can succeed")
	var recovering := _make(t, [
		{"status": 503, "text": ""},
		{"status": 200, "text": '{"error":{},"result":{"ok":true}}'},
	])
	var healed: FlockResult = await t.await_request(recovering.send("get_assets"))
	t.check(healed.ok, "should have recovered on the second attempt")
	t.equal(recovering.attempts, 2)
	recovering.queue_free()

	t.test("a non-transient failure is not retried")
	var rejected := _make(t, [{"status": 400,
		"text": '{"detail":{"code":"player.bad_request","message":"nope"}}'}])
	var refused: FlockResult = await t.await_request(rejected.send("get_assets"))
	t.check(not refused.ok)
	t.equal(rejected.attempts, 1)
	t.equal(refused.error.code, "player.bad_request")
	rejected.queue_free()

	t.test("a registration that times out is sent once, though the next answer would succeed")
	var registered := '{"player_id":"p-1","access_token":"a","refresh_token":"r"}'
	var registering := _make(t, [
		{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0},
		{"status": 200, "text": registered},
	])
	var lost: FlockResult = await t.await_request(registering.send("register_player_with_device_id", {"device_id": "d-1"}))
	t.equal(lost.error.code if not lost.ok else "ok", FlockError.TIMEOUT)
	t.equal(registering.attempts, 1, "a second send would come back as already registered")
	registering.queue_free()

	# The counter-case: the same answers on a route a re-send cannot change.
	t.test("a sign-in that times out is sent again and succeeds")
	var signing_in := _make(t, [
		{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0},
		{"status": 200, "text": registered},
	])
	var signed_in: FlockResult = await t.await_request(signing_in.send("login_player_with_device_id", {"device_id": "d-1"}))
	t.check(signed_in.ok, "" if signed_in.ok else str(signed_in.error))
	t.equal(signing_in.attempts, 2)
	signing_in.queue_free()

	t.test("an HTML error page is the status's failure, with no engine error printed")
	# A proxy, a CDN or a wrong api_url answers with a page, not JSON.
	var html := _make(t, [{"status": 404, "text": "<!doctype html><title>404</title>"}])
	var errors: Array = await _engine_errors_during(func() -> void:
		var paged: FlockResult = await t.await_request(html.send("get_assets"))
		t.check(not paged.ok)
		t.equal(paged.error.code, FlockError.NOT_FOUND)
		t.equal(paged.error.status, 404))
	if errors.size() > 0 and errors[0] == "no logger":
		t.check(true)  # Godot 4.4 has no Logger to listen with; the result checks above still ran
	else:
		t.equal(errors, [], "a page from a proxy must not print an engine error")
	html.queue_free()

	t.test("an error page that is not UTF-8 reads as text, with no engine error printed")
	# A proxy's Latin-1 page: "café" with é as the single byte 0xE9.
	var latin1 := PackedByteArray([0x3C, 0x70, 0x3E, 0x63, 0x61, 0x66, 0xE9, 0x3C, 0x2F, 0x70, 0x3E])
	var answer := {"text": ""}
	var decode_errors: Array = await _engine_errors_during(func() -> void:
		answer["text"] = FlockHttpClient._answer_as_text(502, latin1))
	t.equal(answer["text"], "<p>café</p>", "read as Latin-1")
	if decode_errors.size() > 0 and decode_errors[0] == "no logger":
		t.check(true)  # Godot 4.4 has no Logger to listen with; the text check above still ran
	else:
		t.equal(decode_errors, [], "a Latin-1 page from a proxy must not print an engine error")

	t.test("the counter-case: the engine's own decode prints an error for that page")
	var engine_errors: Array = await _engine_errors_during(func() -> void:
		latin1.get_string_from_utf8())
	if engine_errors.size() > 0 and engine_errors[0] == "no logger":
		t.check(true)
	else:
		t.check(engine_errors.size() > 0, "the listener would not have caught the error it guards against")

	t.test("well-formed UTF-8 is decoded as it is")
	var arabic := "لاعب 🎮 café".to_utf8_buffer()
	t.check(FlockHttpClient.is_utf8(arabic))
	t.equal(FlockHttpClient.body_as_text(arabic), "لاعب 🎮 café")
	t.check(FlockHttpClient.is_utf8(PackedByteArray()), "an empty body is valid")

	t.test("malformed UTF-8 is refused: overlong, surrogate, past U+10FFFF, cut short, stray")
	for bad in [[0xC0, 0x80], [0xE0, 0x80, 0x80], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80],
			[0xF5, 0x80, 0x80, 0x80], [0x61, 0xE2, 0x82], [0x80], [0xC3, 0x28]]:
		t.check(not FlockHttpClient.is_utf8(PackedByteArray(bad)), "%s passed as UTF-8" % [str(bad)])
	t.check(FlockHttpClient.is_utf8(PackedByteArray([0xF4, 0x8F, 0xBF, 0xBF])), "U+10FFFF is the last valid one")
	t.check(FlockHttpClient.is_utf8(PackedByteArray([0xED, 0x9F, 0xBF])), "U+D7FF, just below the surrogates")

	t.test("an HTML page with a success status is an invalid response")
	var portal := _make(t, [{"status": 200, "text": "<html>sign in to the wifi</html>"}])
	var captive: FlockResult = await t.await_request(portal.send("get_assets"))
	t.check(not captive.ok)
	t.equal(captive.error.code, FlockError.INVALID_RESPONSE)
	t.equal(captive.error.message, "Response was not valid JSON")
	portal.queue_free()

	t.test("a success whose body is a bare null is refused on a route with no envelope too")
	# A bare-shape route would otherwise decode null as an answer.
	var bare := _make(t, [{"status": 200, "text": "null"}])
	var nothing: FlockResult = await t.await_request(bare.send("create_log_event", {}))
	t.equal(nothing.error.code if not nothing.ok else "ok", FlockError.INVALID_RESPONSE)
	bare.queue_free()

	t.test("an HTML page with a success status is refused on a route with no envelope too")
	var bare_page := _make(t, [{"status": 200, "text": "<html>sign in to the wifi</html>"}])
	var bare_captive: FlockResult = await t.await_request(bare_page.send("create_log_event", {}))
	t.equal(bare_captive.error.code if not bare_captive.ok else "ok", FlockError.INVALID_RESPONSE)
	bare_page.queue_free()

	t.test("a failed TLS handshake says so, still as the offline case")
	var untrusted := _make(t, [{"result_code": HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR, "status": 0}])
	untrusted.max_attempts = 1
	var refused_tls: FlockResult = await t.await_request(untrusted.send("get_assets"))
	t.equal(refused_tls.error.code, FlockError.NETWORK_UNREACHABLE)
	t.check(refused_tls.error.message.contains("TLS handshake failed")
		and refused_tls.error.message.contains("certificate"), refused_tls.error.message)
	untrusted.queue_free()

	t.test("each transport result is named, never shown as a bare number")
	var named := {}
	# Every failure HTTPRequest has: CHUNKED_BODY_SIZE_MISMATCH (1) to TIMEOUT (13).
	for result_code in range(HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH, HTTPRequest.RESULT_TIMEOUT + 1):
		var text := FlockError.describe_transport(result_code)
		t.check(not text.contains("result %d" % [result_code]), "result %d has no name" % [result_code])
		named[text] = true
	t.equal(named.size(), 13, "every result has its own wording")
	t.check(FlockError.describe_transport(99).contains("99"), "an unknown result still shows its number")

	t.test("retries stop at max_attempts")
	var failing := _make(t, [{"status": 500, "text": ""}])
	failing.max_attempts = 3
	var exhausted: FlockResult = await t.await_request(failing.send("get_assets"), 10.0)
	t.check(not exhausted.ok)
	t.equal(failing.attempts, 3)
	failing.queue_free()

	t.test("a money route is NEVER retried, even on a transient failure")
	# The server may already have applied the purchase; re-sending can charge twice.
	var purchase := _make(t, [{"status": 503, "text": ""}])
	var charged: FlockResult = await t.await_request(purchase.send("perform_transaction", {}))
	t.check(not charged.ok)
	t.equal(purchase.attempts, 1)
	purchase.queue_free()

	t.test("granting funds is NEVER retried either")
	var funds := _make(t, [{"status": 500, "text": ""}])
	await t.await_request(funds.send("add_game_funds", {}))
	t.equal(funds.attempts, 1)
	funds.queue_free()

	t.test("a transport failure is retried like any transient failure")
	var flaky := _make(t, [
		{"result_code": HTTPRequest.RESULT_CANT_CONNECT},
		{"status": 200, "text": '{"error":{},"result":1}'},
	])
	var reconnected: FlockResult = await t.await_request(flaky.send("get_assets"))
	t.check(reconnected.ok)
	t.equal(flaky.attempts, 2)
	flaky.queue_free()

	t.test("a retry waits real time, so it still goes out while Engine.time_scale is 0")
	var frozen := _make(t, [
		{"status": 503, "text": ""},
		{"status": 200, "text": '{"error":{},"result":1}'},
	])
	frozen.retry_use_jitter = false
	frozen.retry_base_delay_seconds = 0.05
	var time_scale := Engine.time_scale
	Engine.time_scale = 0.0
	# Polled on real time: the harness's own timeout timer runs on game time and would freeze too.
	var during_pause := frozen.send("get_assets")
	var deadline := Time.get_ticks_msec() + 2000
	while not during_pause.is_done() and Time.get_ticks_msec() < deadline:
		await t.process_frame
	Engine.time_scale = time_scale
	t.check(during_pause.is_done(), "the retry never went out while the game's clock was stopped")
	t.equal(frozen.attempts, 2)
	if not during_pause.is_done():
		during_pause.cancel()
	frozen.queue_free()

	t.test("a request cancelled while it waits to retry is not sent again")
	var dropped := _make(t, [
		{"status": 503, "text": ""},
		{"status": 200, "text": '{"error":{},"result":1}'},
	])
	dropped.retry_use_jitter = false
	dropped.retry_base_delay_seconds = 0.05
	var given_up := dropped.send("get_assets")
	given_up.cancel()
	await t.wait(0.3)
	t.equal(dropped.attempts, 1, "the retry went out for a request its caller had cancelled")
	t.equal(dropped.in_flight_count(), 0, "the cancelled request still holds a slot")
	var cancelled: FlockResult = await t.await_request(given_up)
	t.equal(cancelled.error.code if not cancelled.ok else "ok", FlockError.CANCELLED)
	dropped.queue_free()

	# A provider sends with a handle of its own; the game cancels the one it holds.
	for game_cancels in [true, false]:
		t.test("a request whose game handle is %s while it waits to retry is %s" % [
			["not cancelled", "cancelled"][int(game_cancels)], ["sent again", "not sent again"][int(game_cancels)]])
		var retrying := _make(t, [
			{"status": 503, "text": ""},
			{"status": 200, "text": '{"error":{},"result":1}'},
		])
		retrying.retry_use_jitter = false
		retrying.retry_base_delay_seconds = 0.05
		var game_handle := FlockRequest.new()
		var retried := retrying.send("get_assets", null, {}, {}, 0, game_handle)
		if game_cancels:
			game_handle.cancel()
		var retry_answer: FlockResult = await t.await_request(retried)
		t.equal(retrying.attempts, 1 if game_cancels else 2)
		t.equal(retry_answer.error_code() if not retry_answer.ok else "ok",
			FlockError.CANCELLED if game_cancels else "ok")
		retrying.queue_free()

	t.test("a retry goes out with the sign-in it was first sent with")
	# sign_out() revokes the token it sends; if another player signed in during the wait,
	# a retry carrying the new token would revoke theirs.
	var switching := _make(t, [
		{"status": 503, "text": ""},
		{"status": 200, "text": '{"error":{},"result":1}'},
	])
	switching.retry_use_jitter = false
	switching.retry_base_delay_seconds = 0.05
	switching.set_bearer("token-of-player-a")
	var first_player := switching.send("get_assets")
	switching.set_bearer("token-of-player-b")
	await t.await_request(first_player)
	t.equal(switching.attempts, 2)
	t.equal(switching.header_value("Authorization: "), "Bearer token-of-player-a",
		"the retry went out as the player who signed in since")

	t.test("the counter-case: a new request goes out with the sign-in in force now")
	await t.await_request(switching.send("get_assets"))
	t.equal(switching.header_value("Authorization: "), "Bearer token-of-player-b")
	switching.queue_free()


# ── Offline latch ────────────────────────────────────────────────────────────

func _offline_latch(t) -> void:
	t.section("FlockHttpClient (offline latch)")

	t.test("a request that never reaches the server marks the client offline")
	var unreachable := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	unreachable.max_attempts = 1
	var lost: FlockResult = await t.await_request(unreachable.send("get_assets"))
	t.check(not lost.ok)
	t.equal(lost.error.code, FlockError.NETWORK_UNREACHABLE)
	t.check(unreachable.is_likely_offline())

	t.test("an error status CLEARS the latch — a 500 proves the server answered")
	unreachable.scripted = [{"status": 500, "text": ""}]
	unreachable.attempts = 0
	await t.await_request(unreachable.send("get_assets"))
	t.check(not unreachable.is_likely_offline(), "reachability is about arrival, not success")

	t.test("the latch reports changes exactly once per transition")
	var transitions: Array = []
	unreachable.offline_changed.connect(func(v: bool) -> void: transitions.append(v))
	unreachable.scripted = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]
	unreachable.attempts = 0
	await t.await_request(unreachable.send("get_assets"))
	unreachable.scripted = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]
	unreachable.attempts = 0
	await t.await_request(unreachable.send("get_assets"))
	t.equal(transitions.size(), 1)
	t.equal(transitions[0], true)
	unreachable.queue_free()

	t.test("a fresh client is not offline until proven otherwise")
	var fresh := _make(t, [{}])
	t.check(not fresh.is_likely_offline())
	fresh.queue_free()

	t.test("a TIMEOUT latches, because refusal usually reaches us as a timeout")
	# Measured on 4.7.1: an unreachable loopback port reports CANT_CONNECT after
	# ~30s with no timeout set, but TIMEOUT at the deadline when one is. The SDK
	# sets 30s by default, so the two race and the timer usually wins. Excluding
	# timeouts here would leave the latch rarely able to arm — while still
	# passing a test that fakes a connection error, which is how it went
	# unnoticed until a real server was pointed at.
	var slow := _make(t, [{"result_code": HTTPRequest.RESULT_TIMEOUT}])
	slow.max_attempts = 1
	var timed_out: FlockResult = await t.await_request(slow.send("get_assets"))
	t.check(not timed_out.ok)
	t.equal(timed_out.error.code, FlockError.TIMEOUT, "the caller still sees it as a timeout")
	t.check(slow.is_likely_offline(), "but reachability must treat it as unreachable")
	slow.queue_free()

	t.test("a timeout and an unreachable both report not-reached-server")
	t.check(not FlockError.make(FlockError.TIMEOUT, "").reached_server())
	t.check(not FlockError.make(FlockError.NETWORK_UNREACHABLE, "").reached_server())

	t.test("any status the server produced counts as reached")
	for status in [400, 401, 403, 404, 409, 422, 429, 500, 503]:
		t.check(FlockError.from_status(status).reached_server(),
			"status %d proves the server answered" % [status])

	t.test("the offline window lapses on its own, with no traffic to clear it")
	# Load-bearing: the cache layer serves snapshots without calling while
	# offline, so if only a completed exchange could clear the latch, nothing
	# ever would and the SDK would stay offline forever after one blip.
	var lapsing := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	lapsing.max_attempts = 1
	lapsing.offline_grace_seconds = 0.2
	var recovered: Array = []
	lapsing.offline_changed.connect(func(v: bool) -> void: recovered.append(v))
	await t.await_request(lapsing.send("get_assets"))
	t.check(lapsing.is_likely_offline(), "should latch immediately on a connection failure")
	# Generous on purpose. The lapse is noticed on a frame, not by a timer, so a
	# margin of a tenth of a second turned this into a test that failed whenever
	# the machine was busy — and a suite that fails at random is a suite nobody
	# reads. Waiting four times the window costs half a second and settles it.
	await t.wait(0.8)
	await t.settle()
	t.check(not lapsing.is_likely_offline(), "the window should have expired by itself")

	t.test("the lapse is reported, so the signal and the getter agree")
	t.equal(recovered, [true, false])
	lapsing.queue_free()

	t.test("a second failure re-arms the window rather than letting it lapse")
	# Otherwise a long outage would lapse halfway through and the SDK would keep
	# attempting calls it already knows will fail.
	var extending := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	extending.max_attempts = 1
	extending.offline_grace_seconds = 0.3
	await t.await_request(extending.send("get_assets"))
	await t.wait(0.2)
	extending.scripted = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]
	extending.attempts = 0
	await t.await_request(extending.send("get_assets"))
	await t.wait(0.2)
	t.check(extending.is_likely_offline(), "the second failure should have pushed the window out")
	extending.queue_free()

	t.test("an exchange from an earlier configuration does not arm the new one's latch")
	# Re-initializing keeps the transport, and a request sent before it still
	# carries the old address. Measured in the live sweep: a spooled analytics
	# drain aimed at a dead port kept failing after the config was restored, and
	# every failure took the restored SDK offline, serving reads from cache.
	var held := HeldClient.new()
	held.configure("https://api.example.test", "key-123")
	held.max_attempts = 1
	t.root.add_child(held)
	var before := held.send("get_assets")
	held.configure("https://other.example.test", "key-456")
	held.deliver(0, HTTPRequest.RESULT_CANT_CONNECT)
	var ended: FlockResult = await t.await_request(before)
	t.check(not ended.ok, "its caller still hears how it ended")
	t.check(not held.is_likely_offline(), "a dead old address took the new configuration offline")

	t.test("the counter-case: the same failure under the current configuration arms it")
	var now := held.send("get_assets")
	held.deliver(1, HTTPRequest.RESULT_CANT_CONNECT)
	await t.await_request(now)
	t.check(held.is_likely_offline())

	t.test("nor does an earlier configuration's answer clear the new one's latch")
	var clearing := HeldClient.new()
	clearing.configure("https://api.example.test", "key-123")
	clearing.max_attempts = 1
	t.root.add_child(clearing)
	var old_request := clearing.send("get_assets")
	clearing.configure("https://other.example.test", "key-456")
	var new_request := clearing.send("get_assets")
	clearing.deliver(1, HTTPRequest.RESULT_CANT_CONNECT)
	clearing.deliver(0, HTTPRequest.RESULT_SUCCESS, 500)
	await t.await_request(old_request)
	await t.await_request(new_request)
	t.check(clearing.is_likely_offline(), "an old address answering cleared the new configuration's latch")
	held.queue_free()
	clearing.queue_free()

	t.test("configuring a new address clears the latch the old one armed, and says so")
	# Measured in exported-game runs: after a step pointed at a dead address, the game
	# re-initialized at the real backend and its reads were refused as offline until
	# the window lapsed.
	var moving := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	moving.max_attempts = 1
	await t.await_request(moving.send("get_assets"))
	t.check(moving.is_likely_offline())
	var moved: Array = []
	moving.offline_changed.connect(func(v: bool) -> void: moved.append(v))
	moving.configure("https://other.example.test", "key-123")
	t.check(not moving.is_likely_offline(), "the old address's failure still takes the new one offline")
	t.equal(moved, [false])

	t.test("the counter-case: configuring the same address again keeps the latch")
	moving.scripted = [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]
	moving.attempts = 0
	await t.await_request(moving.send("get_assets"))
	moving.configure("https://other.example.test/", "key-456")
	t.check(moving.is_likely_offline(), "the same server is no more reachable for a new key")
	moving.queue_free()

	t.test("a retry scheduled before a re-configure is not sent to the old address")
	var retrying := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	retrying.max_attempts = 3
	retrying.retry_base_delay_seconds = 0.05
	var pending := retrying.send("get_assets")
	retrying.configure("https://other.example.test", "key-456")
	var gave_up: FlockResult = await t.await_request(pending)
	t.check(not gave_up.ok, "its caller hears the failure it already had")
	t.equal(retrying.attempts, 1, "a retry went out to an address the SDK no longer uses")
	retrying.queue_free()


# ── Concurrency ──────────────────────────────────────────────────────────────

func _concurrency(t) -> void:
	t.section("FlockHttpClient (concurrency)")

	t.test("requests beyond the cap are queued, not dropped")
	# A client that never answers, so everything stays in flight.
	var stalled := StalledClient.new()
	stalled.configure("https://api.example.test", "key-123")
	stalled.max_concurrent_requests = 2
	t.root.add_child(stalled)

	var handles: Array[FlockRequest] = []
	for i in 5:
		handles.append(stalled.send("get_assets"))
	t.equal(stalled.in_flight_count(), 2)
	t.equal(stalled.queued_count(), 3)

	t.test("finishing one request admits the next from the queue")
	stalled.release_one(FlockResult.success(null))
	await t.settle()
	t.equal(stalled.queued_count(), 2)
	t.equal(stalled.in_flight_count(), 2)

	for handle in handles:
		handle.cancel()
	stalled.queue_free()

	t.test("cancelling a queued request drops it from the queue")
	var cancelling := StalledClient.new()
	cancelling.configure("https://api.example.test", "key-123")
	cancelling.max_concurrent_requests = 1
	t.root.add_child(cancelling)

	var live := cancelling.send("get_assets")          # takes the only slot
	var abandoned := cancelling.send("get_assets")     # queued
	var wanted := cancelling.send("get_assets")        # queued behind it
	t.equal(cancelling.queued_count(), 2)

	abandoned.cancel()
	await t.settle()
	t.equal(cancelling.queued_count(), 1)

	t.test("...and it is never dispatched when a slot frees")
	# The whole point: a cancelled request must not spend a round trip on a
	# result nothing can receive.
	var dispatched_before: int = cancelling.held.size()
	cancelling.release_one(FlockResult.success(null))
	await t.settle()
	var cancelled_result: FlockResult = await t.await_request(abandoned)
	t.equal(cancelled_result.error.code, FlockError.CANCELLED)
	t.equal(cancelling.dispatch_count - dispatched_before, 1)
	t.check(cancelling.queued_count() == 0, "the live request should have been admitted")

	t.test("the request behind a cancelled one still runs")
	cancelling.release_one(FlockResult.success("served"))
	var served: FlockResult = await t.await_request(wanted)
	t.check(served.ok)
	t.equal(served.value, "served")

	live.cancel()
	cancelling.queue_free()

	t.test("a request still waiting for a slot when Flock is configured again is failed, not sent")
	# It was built for the old address, and would go out there with the new API key.
	var waiting := StalledClient.new()
	waiting.configure("https://api.example.test", "key-123")
	waiting.max_concurrent_requests = 1
	t.root.add_child(waiting)
	var sent_first := waiting.send("get_assets")      # takes the only slot
	var made_before := waiting.send("get_assets")     # waits, under the old settings
	waiting.configure("https://other.example.test", "key-456")
	var made_after := waiting.send("get_assets")      # waits, under the new settings
	waiting.release_one(FlockResult.success(null))
	var not_sent: FlockResult = await t.await_request(made_before)
	t.equal(not_sent.error.code if not not_sent.ok else "ok", FlockError.CANCELLED)
	t.check(not not_sent.ok and not_sent.error.message.contains("initialized again")
		and not not_sent.error.fix.is_empty(), "the failure must say why and how to fix it")
	t.equal(waiting.dispatch_count, 2, "only the first request and the current one may be sent")

	t.test("the counter-case: a request waiting under the current settings is still sent")
	t.equal(waiting.held.size(), 1)
	t.check(not waiting.held.is_empty() and str(waiting.held[0]["url"]).begins_with("https://other.example.test"),
		"the request made after configure() should have taken the free slot")
	await t.await_request(sent_first)
	made_after.cancel()
	waiting.queue_free()

	t.test("of the routes that are never sent twice, only a transaction record goes again after a 429")
	var after_429 := FlockEndpoints.ALL.keys().filter(func(key: String) -> bool:
		return FlockEndpoints.ALL[key].get("retry_after_429", false))
	t.equal(after_429, ["record_transaction"])
	var granting := _make(t, [{"status": 429, "text": "{}"}])
	await t.await_request(granting.send("add_game_funds", {}))
	t.equal(granting.attempts, 1, "the counter-case: a grant of funds is not sent again")
	granting.queue_free()

	# A provider sends with a handle of its own; the game cancels the one it holds.
	for game_cancels in [true, false]:
		t.test("a request whose game handle is %s while it waits for a slot is %s" % [
			["not cancelled", "cancelled"][int(game_cancels)], ["sent", "not sent"][int(game_cancels)]])
		var slot := StalledClient.new()
		slot.configure("https://api.example.test", "key-123")
		slot.max_concurrent_requests = 1
		t.root.add_child(slot)
		var in_the_slot := slot.send("get_assets")
		var game_handle := FlockRequest.new()
		var queued_behind := slot.send("get_assets", null, {}, {}, 0, game_handle)
		if game_cancels:
			game_handle.cancel()
		slot.release_one(FlockResult.success(null))
		await t.settle()
		t.equal(slot.dispatch_count, 1 if game_cancels else 2)
		t.equal(queued_behind.result.error_code() if queued_behind.is_done() else "waiting",
			FlockError.CANCELLED if game_cancels else "waiting")
		t.check(in_the_slot.is_done(), "the request in the slot should have ended")
		queued_behind.cancel()
		slot.queue_free()


# ── A paused game ────────────────────────────────────────────────────────────

func _paused_game(t) -> void:
	t.section("FlockHttpClient (a paused game)")

	t.test("the transport and the asset downloader keep running while the scene tree is paused")
	var transport := FlockHttpClient.new()
	t.equal(transport.process_mode, Node.PROCESS_MODE_ALWAYS)
	transport.free()
	var downloader := FlockAssetDownloader.new()
	t.equal(downloader.process_mode, Node.PROCESS_MODE_ALWAYS)
	downloader.free()

	t.test("a request sent while the tree is paused still ends")
	# A real exchange with a port nothing listens on: refused, or timed out, either way an answer.
	var real := FlockHttpClient.new()
	real.configure("http://127.0.0.1:9", "key-123")
	real.timeout_seconds = 0.5
	real.max_attempts = 1
	t.root.add_child(real)
	t.paused = true
	var while_paused: FlockResult = await t.await_request(real.send("get_assets"))
	t.paused = false
	t.check(not while_paused.ok and while_paused.error.code in [FlockError.TIMEOUT, FlockError.NETWORK_UNREACHABLE],
		"got %s" % [while_paused.error.code if not while_paused.ok else "ok"])
	real.queue_free()

	t.test("a real Latin-1 error page over a socket prints no engine error")
	# Through the real _dispatch, which every fake client replaces.
	var page := PackedByteArray([0x3C, 0x70, 0x3E, 0x63, 0x61, 0x66, 0xE9, 0x3C, 0x2F, 0x70, 0x3E])
	var host := OneAnswerHost.new()
	var port := host.start(("HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html; charset=iso-8859-1\r\n"
		+ "Content-Length: %d\r\nConnection: close\r\n\r\n" % [page.size()]).to_utf8_buffer() + page)
	var proxied := FlockHttpClient.new()
	proxied.configure("http://127.0.0.1:%d" % [port], "key-123")
	proxied.timeout_seconds = 5.0
	proxied.max_attempts = 1
	t.root.add_child(proxied)
	var outcome := {}
	var socket_errors: Array = await _engine_errors_during(func() -> void:
		outcome["result"] = await t.await_request(proxied.send("get_assets")))
	host.finish()
	var through_proxy: FlockResult = outcome["result"]
	t.check(not through_proxy.ok and through_proxy.error.status == 502,
		"expected the 502, got %s" % [through_proxy.error if not through_proxy.ok else "ok"])
	if socket_errors.size() > 0 and socket_errors[0] == "no logger":
		t.check(true)  # Godot 4.4 has no Logger to listen with; the status check above still ran
	else:
		t.equal(socket_errors, [], "the real transport printed an engine error for a Latin-1 page")
	proxied.queue_free()


## A redirect is never followed: it would carry the API key and the player's token to
## the address it names. Godot answers the five it would follow with
## RESULT_REDIRECT_LIMIT_REACHED and any other 3xx as a success, so both are driven.
func _redirects(t) -> void:
	t.test("every request that carries a token or the API key follows no redirect (only asset downloads, which carry neither, may)")
	for path in ["res://addons/flock/core/http_client.gd", "res://addons/flock/core/live_updates.gd",
			"res://addons/flock/editor/version_resolver.gd", "res://addons/flock/core/asset_downloader.gd"]:
		var source := FileAccess.get_file_as_string(path)
		t.check(source.contains("HTTPRequest.new()"), "%s still makes its own request" % path)
		if not path.ends_with("asset_downloader.gd"):
			t.check(source.contains("max_redirects = 0"), "%s follows no redirect" % path)
	for path in _files_making_requests("res://addons/flock"):
		t.check(path in ["res://addons/flock/core/http_client.gd", "res://addons/flock/core/live_updates.gd",
			"res://addons/flock/editor/version_resolver.gd", "res://addons/flock/core/asset_downloader.gd"],
			"%s makes a request this check does not know about: decide whether it may follow redirects" % path)

	t.section("FlockHttpClient (redirects)")

	for answer in [{"result_code": HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, "status": 307,
				"headers": ["Content-Length: 0", "location: https://api.example.com/v1/assets"]},
			{"status": 304, "text": ""}]:
		t.test("an HTTP %d fails the call as a redirect, sent once" % [answer["status"]])
		var client := _make(t, [answer])
		var moved: FlockResult = await t.await_request(client.send("get_assets"))
		t.equal(moved.error_code(), FlockError.REDIRECTED)
		t.equal(moved.error.status, answer["status"])
		t.equal(client.attempts, 1, "a redirect answers the same every time, so it is not retried")
		t.check(moved.error.reached_server() and not client.is_likely_offline(), "the server answered")
		t.check(moved.error.hint().contains("api_url"), "the fix names the setting: %s" % [moved.error.hint()])
		if answer.has("headers"):
			t.check(moved.error.message.contains("https://api.example.com/v1/assets"),
				"the message names where it points: %s" % [moved.error.message])
		client.queue_free()

	t.test("a route that declares no answer is not a success on a redirect, nor on a 1xx")
	t.equal(FlockEnvelope.decode(null, 302, FlockEndpoints.SHAPE_EMPTY).error_code(), FlockError.REDIRECTED)
	t.equal(FlockEnvelope.decode(null, 101, FlockEndpoints.SHAPE_EMPTY).error_code(), FlockError.INVALID_RESPONSE)
	t.check(FlockEnvelope.decode(null, 204, FlockEndpoints.SHAPE_EMPTY).ok, "the counter-case: a 2xx still is")

	t.test("the real transport does not follow a redirect")
	# Through the real _dispatch. Followed, this would go on to a port nothing listens on.
	var host := OneAnswerHost.new()
	var port := host.start(("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:9/v1/elsewhere\r\n"
		+ "Content-Length: 0\r\nConnection: close\r\n\r\n").to_utf8_buffer())
	var real := FlockHttpClient.new()
	real.configure("http://127.0.0.1:%d" % [port], "key-123")
	real.timeout_seconds = 2.0
	real.max_attempts = 1
	t.root.add_child(real)
	var redirected: FlockResult = await t.await_request(real.send("get_assets"))
	host.finish()
	t.equal(redirected.error_code(), FlockError.REDIRECTED)
	t.check(redirected.error != null and redirected.error.message.contains("http://127.0.0.1:9/v1/elsewhere"),
		"the message names the Location: %s" % [redirected.error])
	real.queue_free()


## A host on a thread of its own that sends one prepared answer to the first request.
class OneAnswerHost extends RefCounted:
	var _server := TCPServer.new()
	var _thread := Thread.new()
	var _answer := PackedByteArray()

	## Starts serving and answers the port.
	func start(answer: PackedByteArray) -> int:
		_answer = answer
		_server.listen(0, "127.0.0.1")
		_thread.start(_serve)
		return _server.get_local_port()

	func finish() -> void:
		_thread.wait_to_finish()
		_server.stop()

	func _serve() -> void:
		var deadline := Time.get_ticks_msec() + 5000
		while not _server.is_connection_available() and Time.get_ticks_msec() < deadline:
			OS.delay_msec(10)
		if not _server.is_connection_available():
			return
		var peer := _server.take_connection()
		while Time.get_ticks_msec() < deadline:
			peer.poll()
			if peer.get_available_bytes() > 0:
				peer.get_data(peer.get_available_bytes())
				peer.put_data(_answer)
				break
			OS.delay_msec(10)
		OS.delay_msec(200)
		peer.disconnect_from_host()


## Holds every dispatch open so queueing can be observed.
class StalledClient extends FlockHttpClient:
	var held: Array[Dictionary] = []
	var dispatch_count: int = 0

	func _dispatch(state: Dictionary) -> void:
		dispatch_count += 1
		held.append(state)

	func release_one(result: FlockResult) -> void:
		if held.is_empty():
			return
		_complete(held.pop_front(), result)


static func _files_making_requests(folder: String) -> Array[String]:
	var found: Array[String] = []
	for file in DirAccess.get_files_at(folder):
		if file.ends_with(".gd") and FileAccess.get_file_as_string(folder + "/" + file).contains("HTTPRequest.new()"):
			found.append(folder + "/" + file)
	for sub in DirAccess.get_directories_at(folder):
		found.append_array(_files_making_requests(folder + "/" + sub))
	return found


# ── Leaving the scene tree ───────────────────────────────────────────────────

func _out_of_the_tree(t) -> void:
	t.section("FlockHttpClient (its node leaves the scene tree)")
	var silent := TCPServer.new()
	silent.listen(0, "127.0.0.1")
	var address := "http://127.0.0.1:%d" % [silent.get_local_port()]

	t.test("a call on the wire and one waiting for a slot both end when the node is removed")
	var client := FlockHttpClient.new()
	client.max_concurrent_requests = 1
	client.configure(address, "key-123")
	t.root.add_child(client)
	var on_the_wire := client.send("perform_transaction", {"shop_item_id": "item-1"})
	var waiting := client.send("perform_transaction", {"shop_item_id": "item-1"})
	await t.settle()
	t.check(not on_the_wire.is_done() and client.queued_count() == 1)
	t.root.remove_child(client)
	var ended: FlockResult = await t.await_request(on_the_wire)
	t.equal(ended.error_code(), FlockError.CANCELLED)
	t.check(ended.error.hint().contains("scene tree"), ended.error.hint())
	t.check(ended.error.outcome_unknown, "the server may have the write that was on the wire")
	var never_sent: FlockResult = await t.await_request(waiting)
	t.equal(never_sent.error_code(), FlockError.CANCELLED)
	t.check(not never_sent.error.outcome_unknown, "the one that waited was never sent")
	t.check(client.in_flight_count() == 0 and client.queued_count() == 0)
	t.check(not client.is_likely_offline(), "nothing was learned about the server")

	t.test("a call made out of the tree is refused at once, with no engine error")
	var refused: Array = []
	var said := await _engine_errors_during(func() -> void:
		refused.append(await t.await_request(client.send("get_game"))))
	t.equal(refused[0].error_code(), FlockError.CANCELLED)
	t.check(refused[0].error.message.contains("not sent"), refused[0].error.message)
	t.check(said in [[], ["no logger"]], str(said))

	t.test("back in the tree it sends again, and a read cut short is not marked as unknown")
	t.root.add_child(client)
	var read := client.send("get_game")
	await t.settle()
	t.check(not read.is_done() and client.in_flight_count() == 1)

	t.test("a call ends when the node is freed too")
	client.free()
	var freed: FlockResult = await t.await_request(read)
	t.equal(freed.error_code(), FlockError.CANCELLED)
	t.check(not freed.error.outcome_unknown)

	t.test("two clients and a downloader that leave on one frame all end their calls")
	var leaving := Node.new()
	var cut: Array[FlockRequest] = []
	t.root.add_child(leaving)
	for n in 2:
		var one := FlockHttpClient.new()
		one.configure(address, "key-123")
		leaving.add_child(one)
		cut.append(one.send("get_game"))
	var downloader := FlockAssetDownloader.new()
	leaving.add_child(downloader)
	cut.append(downloader.download(address + "/a.png", "user://flock_test/cut_short.png"))
	await t.settle()
	leaving.free()
	for call in cut:
		t.equal((await t.await_request(call)).error_code(), FlockError.CANCELLED)

	t.test("a call waiting for its retry ends as well, and is not sent again")
	var retrying := _make(t, [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}])
	retrying.retry_base_delay_seconds = 0.2
	retrying.retry_use_jitter = false
	var again := retrying.send("get_game")
	await t.settle()
	t.root.remove_child(retrying)
	t.equal((await t.await_request(again)).error_code(), FlockError.CANCELLED)
	await t.wait(0.4)
	t.equal(retrying.attempts, 1)
	retrying.free()

	t.test("a game that quits is told nothing about its calls")
	var printed: Array = []
	OS.execute(OS.get_executable_path(), ["--headless", "--path", ProjectSettings.globalize_path("res://"),
		"--script", "res://tests/quit_with_a_call_on_the_wire.gd"], printed, true)
	t.check(printed[0].contains("ON THE WIRE 1"), printed[0])
	t.check(not printed[0].contains("TOLD THE GAME") and not printed[0].contains("ERROR"), printed[0])
