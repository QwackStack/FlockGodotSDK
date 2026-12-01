extends SceneTree

## Live smoke test — exercises the wire layer against a real backend.
##
##     godot --headless --path . --script res://tests/live_smoke.gd
##
## [b]Separate from the unit suite on purpose.[/b] `run_tests.gd` must pass with
## nothing running; this one deliberately requires a backend and fails loudly
## without it, so a red unit suite always means a real defect rather than a
## stopped container.
##
## It needs no credentials. Every assertion is about the transport and the
## decoder — that a request arrives, that the shapes the server really sends
## decode into the right [FlockError], and that reachability is tracked correctly.
## Those are exactly the things a fixture cannot prove.

const DEFAULT_URL := "http://localhost:8001"

var _passed: int = 0
var _failed: int = 0
var _current: String = ""
var _started: bool = false


## Sends no API key, to confirm the server really does require the header the
## endpoint table says is required on all 92 operations.
class KeylessClient extends FlockHttpClient:
	func _build_headers(_has_body: bool) -> PackedStringArray:
		return PackedStringArray(["Accept: application/json"])


func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		Callable(self, "_run").call_deferred()
	return false


func _run() -> void:
	var base_url := _resolve_url()
	print("Flock live smoke — SDK %s against %s\n" % [FlockVersion.SDK_VERSION, base_url])

	if not await _reachable(base_url):
		printerr("Backend is not reachable at %s." % [base_url])
		printerr("Start the stack (docker compose up) and try again.")
		quit(2)
		return

	await _rejects_missing_api_key(base_url)
	await _rejects_invalid_api_key(base_url)
	await _reachability_tracking(base_url)

	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


# ── Checks ───────────────────────────────────────────────────────────────────

## The server enforces `X-Flock-API-Key`, and its 422 carries `detail` as an
## ARRAY — the shape a hand-written decoder assuming an object would mangle.
func _rejects_missing_api_key(base_url: String) -> void:
	_section("Missing API key")

	var client := KeylessClient.new()
	client.configure(base_url, "placeholder-not-sent")
	client.max_attempts = 1
	root.add_child(client)

	_test("a request with no API key is rejected")
	var result: FlockResult = await _await_request(client.send("get_assets"))
	_check(not result.ok, "server should refuse a keyless request")
	_equal(result.error.status, 422)

	_test("the validation detail decodes, keeping the server's own code")
	_equal(result.error.code, "request.validation_failed")
	_check(result.error.message.to_lower().contains("flock-api-key"),
		"should name the missing header — got: " + result.error.message)

	_test("a validation failure is not transient")
	_check(not result.error.is_transient(), "retrying a malformed request cannot help")

	client.queue_free()


## The 401 carries `detail` as a STRING, a third shape again.
func _rejects_invalid_api_key(base_url: String) -> void:
	_section("Invalid API key")

	var client := FlockHttpClient.new()
	client.configure(base_url, "definitely-not-a-real-key")
	client.max_attempts = 1
	root.add_child(client)

	_test("an unknown API key is rejected")
	var result: FlockResult = await _await_request(client.send("get_assets"))
	_check(not result.ok)
	_equal(result.error.status, 401)
	_equal(result.error.code, "game.invalid_api_key")

	_test("the string-shaped detail becomes the message")
	_check(not result.error.message.is_empty(), "should carry the server's text")

	_test("an enveloped route fails the same way")
	# The route's declared shape must not change how an error status is read.
	var enveloped: FlockResult = await _await_request(client.send("get_game_configs"))
	_equal(enveloped.error.status, 401)

	client.queue_free()


func _reachability_tracking(base_url: String) -> void:
	_section("Reachability")

	var client := FlockHttpClient.new()
	client.configure(base_url, "definitely-not-a-real-key")
	client.max_attempts = 1
	root.add_child(client)

	_test("a 401 leaves the client online — the server answered")
	await _await_request(client.send("get_assets"))
	_check(not client.is_likely_offline(), "an error status still proves reachability")

	_test("an unroutable port marks the client offline")
	# Short transport timeout: a closed port does not always refuse promptly, and
	# the check is about the latch, not about how long a dead socket takes.
	client.configure("http://127.0.0.1:9", "definitely-not-a-real-key")
	client.timeout_seconds = 3.0
	var lost: FlockResult = await _await_request(client.send("get_assets"), 25.0)
	_check(not lost.ok)
	_check(client.is_likely_offline(), "a request that never arrived means offline")

	_test("moving to the real address clears the latch the dead one armed")
	client.configure(base_url, "definitely-not-a-real-key")
	_check(not client.is_likely_offline(), "the real address has not failed")
	client.timeout_seconds = 15.0
	await _await_request(client.send("get_assets"))
	_check(not client.is_likely_offline(), "an answer, even a refusal, keeps it online")

	client.queue_free()


# ── Harness ──────────────────────────────────────────────────────────────────

func _resolve_url() -> String:
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("http"):
			return argument.rstrip("/")
	return DEFAULT_URL


func _reachable(base_url: String) -> bool:
	var probe := HTTPRequest.new()
	probe.timeout = 5.0
	root.add_child(probe)
	if probe.request(base_url + "/openapi.json") != OK:
		probe.queue_free()
		return false
	var response: Array = await probe.request_completed
	probe.queue_free()
	return int(response[0]) == HTTPRequest.RESULT_SUCCESS


func _await_request(request: FlockRequest, timeout_seconds: float = 15.0) -> FlockResult:
	var state := {"done": false, "result": null, "expired": false}
	request.completed.connect(func(r: FlockResult) -> void:
		state["done"] = true
		state["result"] = r, CONNECT_ONE_SHOT)
	create_timer(timeout_seconds).timeout.connect(
		func() -> void: state["expired"] = true, CONNECT_ONE_SHOT)
	while not state["done"] and not state["expired"]:
		await process_frame
	if not state["done"]:
		_check(false, "request never completed within %.0fs" % [timeout_seconds])
		return FlockResult.fail(FlockError.TIMEOUT, "live await timed out")
	return state["result"]


func _section(name: String) -> void:
	print(name)


func _test(name: String) -> void:
	_current = name


func _check(condition: bool, detail: String = "") -> void:
	if condition:
		_passed += 1
	else:
		_failed += 1
		printerr("  FAIL  %s%s" % [_current, (" — " + detail) if detail else ""])


func _equal(actual: Variant, expected: Variant) -> void:
	_check(actual == expected, "expected %s, got %s" % [expected, actual])
