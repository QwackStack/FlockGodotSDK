extends RefCounted

## F1a — the wire layer's value types.
##
## No network here. These are the types every provider signature is written in,
## so their contracts are worth pinning before anything is built on them.


func run(t) -> void:
	_result(t)
	_errors(t)
	await _request(t)


# ── FlockResult ──────────────────────────────────────────────────────────────

func _result(t) -> void:
	t.section("FlockResult")

	t.test("success carries its payload")
	var ok := FlockResult.success({"id": 7})
	t.check(ok.ok)
	t.equal(ok.value["id"], 7)
	t.check(ok.error == null)

	t.test("failure carries an error and no payload")
	var bad := FlockResult.fail(FlockError.NOT_SIGNED_IN, "nope")
	t.check(not bad.ok)
	t.check(bad.value == null)
	t.equal(bad.error.code, FlockError.NOT_SIGNED_IN)

	t.test("a null payload on success is data, not failure")
	# Several routes answer with no body, and party/me and player-ban answer a
	# nullable model. `ok` has to be the only success test.
	var empty := FlockResult.success(null)
	t.check(empty.ok, "null payload must not read as failure")
	t.check(empty.value == null)

	t.test("value_or falls back only on failure")
	t.equal(FlockResult.success(3).value_or(9), 3)
	t.equal(FlockResult.fail(FlockError.UNKNOWN, "x").value_or(9), 9)
	t.equal(FlockResult.success(null).value_or(9), null)

	t.test("error_code is empty on success")
	t.equal(FlockResult.success().error_code(), "")
	t.equal(FlockResult.fail("shop.insufficient_funds", "x").error_code(), "shop.insufficient_funds")


# ── FlockError ───────────────────────────────────────────────────────────────

func _errors(t) -> void:
	t.section("FlockError")

	t.test("transport failures are transient")
	t.check(FlockError.make(FlockError.NETWORK_UNREACHABLE, "").is_transient())
	t.check(FlockError.make(FlockError.TIMEOUT, "").is_transient())

	t.test("408, 429 and 5xx are transient")
	for status in [408, 429, 500, 502, 503]:
		t.check(FlockError.from_status(status).is_transient(), "status %d should be transient" % status)

	t.test("a game with no signing key is NOT transient, though it answers 500")
	t.check(not FlockError.make("player.game_jwk_not_configured", "", 500).is_transient())

	t.test("402 is NOT transient — a quota refusal refuses identically forever")
	t.check(not FlockError.from_status(402).is_transient())
	t.equal(FlockError.from_status(402).code, FlockError.PAYMENT_REQUIRED)

	t.test("409 is NOT transient — a conflict does not resolve by waiting")
	t.check(not FlockError.from_status(409).is_transient())
	t.equal(FlockError.from_status(409).code, FlockError.CONFLICT)

	t.test("422 is NOT transient — malformed request is a bug, not a condition")
	t.check(not FlockError.from_status(422).is_transient())
	t.equal(FlockError.from_status(422).code, FlockError.VALIDATION_FAILED)

	t.test("other 4xx are not transient")
	for status in [400, 401, 403, 404]:
		t.check(not FlockError.from_status(status).is_transient(), "status %d should not retry" % status)

	t.test("status codes map to distinct client codes")
	t.equal(FlockError.code_for_status(401), FlockError.UNAUTHORIZED)
	t.equal(FlockError.code_for_status(403), FlockError.FORBIDDEN)
	t.equal(FlockError.code_for_status(404), FlockError.NOT_FOUND)
	t.equal(FlockError.code_for_status(429), FlockError.RATE_LIMITED)
	t.equal(FlockError.code_for_status(503), FlockError.SERVER_ERROR)

	t.test("408 maps to the same code as a client-side timeout")
	t.equal(FlockError.code_for_status(408), FlockError.TIMEOUT)

	t.test("a coded server error keeps its own namespace and does not retry")
	var coded := FlockError.make("shop.insufficient_funds", "no funds", 400)
	t.equal(coded.code, "shop.insufficient_funds")
	t.check(not coded.is_transient())

	t.test("client codes are namespaced so they cannot collide with server codes")
	t.check(FlockError.NOT_SIGNED_IN.begins_with("flock."))
	t.check(FlockError.PAYMENT_REQUIRED.begins_with("flock."))


# ── FlockRequest ─────────────────────────────────────────────────────────────

func _request(t) -> void:
	t.section("FlockRequest")

	# The contract the whole async design rests on. If completion were synchronous,
	# a caller connecting after the method returns would miss it and await forever.
	t.test("a handle NEVER completes synchronously")
	var fast := FlockRequest._succeeded("value")
	var fired := {"yes": false}
	fast.completed.connect(func(_r: FlockResult) -> void: fired["yes"] = true)
	t.check(not fired["yes"], "emitted before the caller could connect")
	t.check(fast.is_done(), "should already be marked done even though it has not emitted")

	t.test("...and the late subscriber still receives it")
	await t.settle()
	t.check(fired["yes"], "signal never reached a subscriber that connected after the call")

	# `t` is untyped (the harness has no class_name), so results coming back
	# through it must be annotated rather than inferred with `:=`.
	t.test("succeeded() resolves to a successful result")
	var ok: FlockResult = await t.await_request(FlockRequest._succeeded({"n": 1}))
	t.check(ok.ok)
	t.equal(ok.value["n"], 1)

	t.test("failed() resolves to a failure carrying the code")
	var bad: FlockResult = await t.await_request(
		FlockRequest._failed(FlockError.NOT_INITIALIZED, "not configured"))
	t.check(not bad.ok)
	t.equal(bad.error.code, FlockError.NOT_INITIALIZED)

	t.test("a handle completed later still delivers")
	var pending := FlockRequest.new()
	_complete_after_delay(t, pending, "arrived-later")
	var late: FlockResult = await t.await_request(pending)
	t.check(late.ok)
	t.equal(late.value, "arrived-later")

	t.test("_complete() is idempotent — a late retry cannot overwrite the result")
	var once := FlockRequest.new()
	once._complete(FlockResult.success("first"))
	once._complete(FlockResult.success("second"))
	var settled: FlockResult = await t.await_request(once)
	t.equal(settled.value, "first")

	t.test("cancel() completes with the cancelled code")
	var cancelled := FlockRequest.new()
	cancelled.cancel()
	var c: FlockResult = await t.await_request(cancelled)
	t.check(not c.ok)
	t.equal(c.error.code, FlockError.CANCELLED)
	t.check(cancelled.was_cancelled())

	t.test("a handle nothing else references still delivers its result")
	# Regression. A Signal connection stores an object id rather than a strong
	# reference, and call_deferred does not keep its target alive either — so a
	# handle held only by the code that connected to it is collected before its
	# own deferred emit runs, and `completed` is delivered to nobody. The symptom
	# is an await that hangs forever with no error, on exactly the intermediate
	# handles the SDK creates internally (a refresh inside a session, a fetch
	# inside the cache). FlockRequest keeps itself alive across the emit.
	var delivered := {"result": null}
	_complete_and_drop(func(r: FlockResult) -> void: delivered["result"] = r)
	await t.settle()
	t.check(delivered["result"] != null, "the completed signal was never delivered")
	t.equal(delivered["result"].value, "delivered")

	t.test("cancel() after completion is ignored")
	var done := FlockRequest._succeeded("kept")
	done.cancel()
	var kept: FlockResult = await t.await_request(done)
	t.check(kept.ok, "cancelling a finished request must not rewrite it")
	t.equal(kept.value, "kept")
	t.check(not done.was_cancelled())

	t.test("a fresh handle is not done and has no result")
	var fresh := FlockRequest.new()
	t.check(not fresh.is_done())
	t.check(fresh.result == null)

	t.test("the result is retained, so a late reader is not stranded")
	# The signal fires once and is never replayed, so anything connecting after
	# completion would wait forever. The outcome stays readable on the handle.
	var retained := FlockRequest._succeeded("kept-value")
	await t.settle()
	t.check(retained.result != null, "result should survive the emit")
	t.equal(retained.result.value, "kept-value")

	t.test("a cancelled handle retains its cancellation")
	var dropped := FlockRequest.new()
	dropped.cancel()
	t.equal(dropped.result.error.code, FlockError.CANCELLED)


## Completes [param request] on a later frame.
##
## Deliberately NOT a coroutine. A coroutine called without `await` suspends at its
## first await and is never resumed, so the handle would stay pending forever — the
## exact stall this helper exists to avoid. A timer callback has no such trap, and
## the timer holds the lambda (which holds the request) alive until it fires.
func _complete_after_delay(t, request: FlockRequest, value: Variant) -> void:
	var timer: SceneTreeTimer = t.create_timer(0.05)
	timer.timeout.connect(
		func() -> void: request._complete(FlockResult.success(value)),
		CONNECT_ONE_SHOT)


## Creates a handle, connects [param handler], completes it, and drops every
## reference before returning. The handle must survive long enough to deliver.
##
## The lambda deliberately captures only `handler`, never the request, so
## nothing outside FlockRequest itself is keeping it alive.
func _complete_and_drop(handler: Callable) -> void:
	var request := FlockRequest.new()
	request.completed.connect(
		func(result: FlockResult) -> void: handler.call(result), CONNECT_ONE_SHOT)
	request._complete(FlockResult.success("delivered"))
