extends RefCounted

## N2 — notification templates, scheduling, and push tokens on `Flock.notifications`.
##
## Every fixture is copied off the live backend (2026-09-13), nulls included. The
## routes share prefixes, so every route table registers the specific path first:
## the list URL carries a query (`schedule?`) and a cancel carries an id
## (`schedule/`), and both would otherwise be swallowed by the create route.
##
## The sign-out release is driven through a real [FlockAuthProvider] wired the way the
## client wires it, because the invariant is an ORDER — the unregister has to go out
## while the session can still prove who is asking.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/notification_scheduling"

const PLAYER := "01M0XFVSBZDY5NNNRMR5GMQ6RC"
const OTHER_PLAYER := "01M0XFW5PTF9JRHA73ZVGVAWR2"

const BY_NAME := "/v1/notification_template/by-name"
const TEMPLATES := "/v1/notification_template"
const LIST := "/v1/notification/schedule?"
const CANCEL := "/v1/notification/schedule/"
const SCHEDULE := "/v1/notification/schedule"
const REGISTER := "/v1/device_token/register"
const UNREGISTER := "/v1/device_token/unregister"
const REVOKE := "/v1/player/token/revoke"
const REFRESH := "/v1/player/token/refresh"

const TPL_ID := "01KZ5VQRMB6FK33V26BPM1CXNE"
const TPL_ID_RECREATED := "01KZX21759PY2HFV1ZF3XHK6C5"
const IOS_TOKEN := "abababababababababababababababababababababababababababababababab"
const ANDROID_TOKEN := "flockprobe:APA91b-not-a-real-android-token"

const _TEMPLATE := '{"id":"01KZ5VQRMB6FK33V26BPM1CXNE","name":"GameplayTest","category":"Test"}'
const _TEMPLATE_RECREATED := '{"id":"01KZX21759PY2HFV1ZF3XHK6C5","name":"GameplayTest","category":"Test"}'
const _TEMPLATE_LIST := '[{"id":"01KZ5VQRMB6FK33V26BPM1CXNE","name":"GameplayTest","category":"Test"},{"id":"01KZX21759PY2HFV1ZF3XHK6C5","name":"SelfTestReminder","category":"Test"}]'
const _SCHEDULED := '{"id":"01M2D88NV6PNCTDVN8AFRJZDKM","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","studio_id":"01KHZVY9HC6Q3G94EE67XBNXVK","player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","template_id":"01KZ5VQRMB6FK33V26BPM1CXNE","variables":{},"channels":[],"deliver_at":"2027-09-13T11:25:59.479810","status":"pending","source":"sdk","notification_id":null,"delivered_at":null,"canceled_at":null,"created_at":"2026-09-13T11:25:59.526362","updated_at":"2026-09-13T11:25:59.526366"}'
const _CANCELED := '{"id":"01M2D88NV6PNCTDVN8AFRJZDKM","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","studio_id":"01KHZVY9HC6Q3G94EE67XBNXVK","player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","template_id":"01KZ5VQRMB6FK33V26BPM1CXNE","variables":{},"channels":[],"deliver_at":"2027-09-13T11:25:59.479810","status":"canceled","source":"sdk","notification_id":null,"delivered_at":null,"canceled_at":"2026-09-13T11:26:00.014671","created_at":"2026-09-13T11:25:59.526362","updated_at":"2026-09-13T11:26:00.016262"}'
const _DEVICE_TOKEN := '{"id":"01M2D88PKV1SP39S98NMHK6BAQ","player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","game_id":"01KVCSANMD9V0CRW85ADE1WJA1","platform":"ios","is_active":true,"last_seen_at":"2026-09-13T11:26:00.315609","created_at":"2026-09-13T11:26:00.315737"}'
const _DEACTIVATED := '{"deactivated":true}'
const _NOT_DEACTIVATED := '{"deactivated":false}'

const _TEMPLATE_NOT_FOUND := '{"detail":{"code":"notification_template.not_found","message":"No active notification template with this name"}}'
const _TEMPLATE_GONE := '{"detail":{"code":"request.not_found","message":"Notification template not found"}}'
const _CONFLICT := '{"detail":{"code":"request.conflict","message":"Scheduled notification not found or not pending"}}'
const _SERVER_ERROR := '{"detail":{"code":"internal_error","message":"boom"}}'
## Read off the backend's pending-cap guard: a plain-string detail, not a coded body.
const _PENDING_CAP := '{"detail":"Too many pending scheduled notifications for this player (max 100)"}'
const _EXPIRED := '{"detail":{"code":"player.expired_token","message":"Token expired"}}'
const _REFRESH_REJECTED := '{"detail":{"code":"player.invalid_refresh_token","message":"Invalid refresh token"}}'
const _RENEWED := '{"player_id":"01M0XFVSBZDY5NNNRMR5GMQ6RC","access_token":"access-2","refresh_token":"refresh-2"}'


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_models(t)
	await _guards(t)
	await _templates(t)
	await _scheduling(t)
	await _listing(t)
	await _cancelling(t)
	await _cancel_all(t)
	await _device_tokens(t)
	await _cancelled_writes(t)
	await _sign_out_release(t)
	_client_wiring(t)
	_hints(t)
	_shared_normalize(t)
	_cleanup()


# ── Endpoint table ───────────────────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("N2 — endpoint table")

	t.test("the schedule list is in the table, paginated at the root, with the bearer")
	t.check(FlockEndpoints.has_endpoint("list_scheduled_notifications"))
	var listing := FlockEndpoints.get_endpoint("list_scheduled_notifications")
	t.equal(listing.get("path"), "/v1/notification/schedule")
	t.equal(listing.get("method"), "GET")
	# Measured: `{items,total,page,limit}` at the root. Declared enveloped, it would
	# decode every real page as a failure.
	t.equal(listing.get("shape"), FlockEndpoints.SHAPE_PAGINATED)
	t.check(listing.get("bearer") == true)

	t.test("scheduling is never re-sent — a second send is a second reminder")
	t.check(FlockEndpoints.get_endpoint("schedule_notification").get("retryable") == false)

	t.test("cancelling and both token routes stay retryable — each lands on the same end state")
	for key in ["cancel_scheduled_notification", "register_device_token", "unregister_device_token"]:
		t.check(FlockEndpoints.get_endpoint(key).get("retryable") == true, key)

	t.test("the template routes take no bearer — the catalogue belongs to the game")
	for key in ["get_notification_templates", "get_notification_template_by_name"]:
		t.check(FlockEndpoints.get_endpoint(key).get("bearer") == false, key)


# ── Models ───────────────────────────────────────────────────────────────────

func _models(t) -> void:
	t.section("N2 — models")

	var pending := FlockScheduledNotification.from_dict(_parse(_SCHEDULED))
	t.test("a pending schedule reads its present-as-null members as absent, not as \"<null>\"")
	t.equal(pending.notification_id, "")
	t.equal(pending.delivered_at, "")
	t.equal(pending.canceled_at, "")
	t.check(not pending.has_notification())
	t.check(pending.is_pending() and not pending.is_delivered() and not pending.is_canceled())
	t.check(pending.uses_template_channels(), "an empty channel list means the template's own")
	t.equal(pending.deliver_at, "2027-09-13T11:25:59.479810", "the time is kept exactly as sent")

	t.test("a cancelled schedule reads as cancelled, with its time")
	var cancelled := FlockScheduledNotification.from_dict(_parse(_CANCELED))
	t.check(cancelled.is_canceled() and not cancelled.is_pending())
	t.equal(cancelled.canceled_at, "2026-09-13T11:26:00.014671")

	t.test("channels and variables survive, numbers keeping their JSON types")
	var row: Dictionary = _parse(_SCHEDULED)
	row["channels"] = ["push", "in_app", 7]
	row["variables"] = {"n": 1.0, "s": "x"}
	var chosen := FlockScheduledNotification.from_dict(row)
	t.equal(Array(chosen.channels), ["push", "in_app"], "a non-string channel is skipped")
	t.check(not chosen.uses_template_channels())
	t.equal(chosen.variables.get("s"), "x")

	t.test("a delivered row without a notification is told apart from one with")
	row = _parse(_SCHEDULED)
	row["status"] = "delivered"
	t.check(FlockScheduledNotification.from_dict(row).is_delivered())
	t.check(not FlockScheduledNotification.from_dict(row).has_notification())
	row["notification_id"] = "n-1"
	t.check(FlockScheduledNotification.from_dict(row).has_notification())

	t.test("an unfamiliar status passes through rather than reading as a known one")
	row["status"] = "paused"
	var unknown := FlockScheduledNotification.from_dict(row)
	t.equal(unknown.status, "paused")
	t.check(not unknown.is_pending() and not unknown.is_delivered() and not unknown.is_canceled())

	t.test("a page counts against its total, not against whether it came back full")
	var page := FlockScheduledNotificationPage.from_dict(_parse(_page(["a", "b"], 4, 1, 2)))
	t.equal(page.items.size(), 2)
	t.check(page.has_more())
	var last := FlockScheduledNotificationPage.from_dict(_parse(_page(["c", "d"], 4, 2, 2)))
	t.check(not last.has_more(), "an exactly-full last page has no more")

	t.test("a device token reads its nullable time both ways")
	var token := FlockDeviceToken.from_dict(_parse(_DEVICE_TOKEN))
	t.check(token.is_active and token.has_last_seen())
	t.equal(token.platform, FlockDeviceToken.PLATFORM_IOS)
	var bare: Dictionary = _parse(_DEVICE_TOKEN)
	bare["last_seen_at"] = null
	bare.erase("is_active")
	var sparse := FlockDeviceToken.from_dict(bare)
	t.check(not sparse.has_last_seen(), "a null time is absent")
	t.check(not sparse.is_active, "a missing flag is not active")

	t.test("an APNs token is hex in whole bytes; an FCM token is not")
	t.check(FlockDeviceToken.is_apple_push_token(IOS_TOKEN))
	t.check(FlockDeviceToken.is_apple_push_token(IOS_TOKEN.to_upper()))
	t.check(not FlockDeviceToken.is_apple_push_token(ANDROID_TOKEN))
	t.check(not FlockDeviceToken.is_apple_push_token("abc"), "an odd length is not whole bytes")
	t.check(not FlockDeviceToken.is_apple_push_token(""))
	t.check(not FlockDeviceToken.is_apple_push_token("zz"))

	t.test("the platform list names exactly the three platform constants")
	# Spelled out as literals so the C# facade can publish it — which is exactly how
	# it could drift from the constants it lists.
	t.equal(FlockDeviceToken.PLATFORMS, [FlockDeviceToken.PLATFORM_ANDROID,
		FlockDeviceToken.PLATFORM_IOS, FlockDeviceToken.PLATFORM_WEB])

	t.test("the headless suite is a desktop build, which has no push platform")
	# The premise the auto-detect refusal below rests on.
	t.equal(FlockDeviceToken.platform_of_this_device(), "")

	t.test("templates are built only from objects")
	var templates := FlockNotificationTemplate.list_from(_parse('[%s, 3, "x"]' % [_TEMPLATE]))
	t.equal(templates.size(), 1)
	t.equal(templates[0].name, "GameplayTest")
	t.equal(templates[0].category, "Test")


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("N2 — guards send nothing")

	var kit := _kit(t, ROOT.path_join("guards"))
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	var refused := {
		"an empty template name": p.get_template_by_name(""),
		"scheduling with no template": p.schedule_at("", "2027-01-31T18:00:00Z"),
		"a delivery time that is not a date": p.schedule_at("GameplayTest", "tomorrow"),
		"a negative delay": p.schedule_in("GameplayTest", -1.0),
		"a delay that is not a number": p.schedule_in("GameplayTest", NAN),
		"page 0": p.get_scheduled(FlockScheduledNotification.STATUS_PENDING, 0),
		"a limit of 0": p.get_scheduled(FlockScheduledNotification.STATUS_PENDING, 1, 0),
		"a limit over the server's ceiling": p.get_scheduled(FlockScheduledNotification.STATUS_PENDING, 1, 101),
		"cancelling no id": p.cancel_scheduled(" "),
		"an empty token": p.register_device_token(""),
		"a platform guessed on a desktop build": p.register_device_token(ANDROID_TOKEN),
		"an unknown platform": p.register_device_token(ANDROID_TOKEN, "windows"),
		"a platform in the wrong case": p.register_device_token(IOS_TOKEN, "IOS"),
		"an FCM token filed under iOS": p.register_device_token(ANDROID_TOKEN, FlockDeviceToken.PLATFORM_IOS),
		"unregistering no token": p.unregister_device_token(""),
		"a token with a trailing newline": p.register_device_token(ANDROID_TOKEN + "\n", "android"),
		"a token with a space inside": p.register_device_token("flockprobe:APA91b not-real", "android"),
		"unregistering a token with whitespace": p.unregister_device_token(" " + ANDROID_TOKEN),
		"variables JSON cannot carry": p.schedule_at("GameplayTest", "2027-01-31T18:00:00Z", {"pos": Vector2(1, 2)}),
		"a variable that is not a finite number": p.schedule_at("GameplayTest", "2027-01-31T18:00:00Z", {"n": INF}),
	}
	for label in refused:
		t.test("%s is refused locally" % [label])
		var result: FlockResult = await t.await_request(refused[label])
		t.check(not result.ok, "accepted")
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT, label)
	t.test("and not one of them spent a request")
	t.equal(http.calls.size(), 0)

	t.test("a valid platform in the right case is accepted, so the refusals above are not blanket")
	http.routes = {REGISTER: [{"text": _enveloped(_DEVICE_TOKEN)}]}
	var ios: FlockResult = await t.await_request(p.register_device_token(IOS_TOKEN, FlockDeviceToken.PLATFORM_IOS))
	t.check(ios.ok, _why(ios))

	var signed_out := _kit(t, ROOT.path_join("guards_out"), true, "")
	var q: FlockNotificationProvider = signed_out["provider"]
	var needs_player := {
		"scheduling": q.schedule_at("GameplayTest", "2027-01-31T18:00:00Z"),
		"listing schedules": q.get_scheduled(),
		"cancelling": q.cancel_scheduled("s-1"),
		"cancelling everything": q.cancel_all_scheduled(),
		"registering a token": q.register_device_token(IOS_TOKEN, "ios"),
		"unregistering a token": q.unregister_device_token(IOS_TOKEN),
	}
	for label in needs_player:
		t.test("%s signed out is refused as not signed in" % [label])
		var result: FlockResult = await t.await_request(needs_player[label])
		t.equal(result.error_code(), FlockError.NOT_SIGNED_IN, label)
	t.test("signed out, nothing was sent either")
	t.equal(signed_out["http"].calls.size(), 0)


# ── Templates ────────────────────────────────────────────────────────────────

func _templates(t) -> void:
	t.section("N2 — templates")

	var root := ROOT.path_join("templates")
	var kit := _kit(t, root, true, "")
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	http.routes = {
		BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		TEMPLATES: [{"text": _enveloped(_TEMPLATE_LIST)}],
	}

	t.test("the catalogue reads signed out")
	var listed: FlockResult = await t.await_request(p.get_templates())
	t.check(listed.ok, _why(listed))
	t.equal((listed.value as Array).size(), 2)

	t.test("and is kept for the launch")
	await t.await_request(p.get_templates())
	t.equal(http.count(TEMPLATES), 1)

	t.test("a name is looked up by query, with no locale unless one is given")
	var found: FlockResult = await t.await_request(p.get_template_by_name("GameplayTest"))
	t.check(found.ok, _why(found))
	t.equal((found.value as FlockNotificationTemplate).id, TPL_ID)
	t.check(http.last_url.contains("name=GameplayTest"), http.last_url)
	t.check(not http.last_url.contains("locale"), http.last_url)
	await t.await_request(p.get_template_by_name("GameplayTest", "fr"))
	t.check(http.last_url.contains("locale=fr"), http.last_url)

	t.test("a name read once is not read again, but another locale is another question")
	t.equal(http.count(BY_NAME), 2)
	await t.await_request(p.get_template_by_name("GameplayTest"))
	t.equal(http.count(BY_NAME), 2)

	t.test("two callers on one frame share one lookup")
	var first := p.get_template_by_name("SelfTestReminder")
	var second := p.get_template_by_name("SelfTestReminder")
	await t.await_request(first)
	await t.await_request(second)
	t.equal(http.count(BY_NAME), 3)

	t.test("an unknown name carries the server's own code")
	http.routes = {BY_NAME: [{"status": 404, "text": _TEMPLATE_NOT_FOUND}]}
	var missing: FlockResult = await t.await_request(p.get_template_by_name("NoSuchTemplate"))
	t.equal(missing.error_code(), "notification_template.not_found")

	t.test("different names never share a snapshot key, and no key carries a path separator")
	var a := FlockNotificationProvider._template_key("a/b", "")
	var b := FlockNotificationProvider._template_key("a_b", "")
	t.check(a != b)
	t.check(not a.contains("/") and not b.contains("/"))
	t.check(FlockNotificationProvider._template_key("x", "fr") != FlockNotificationProvider._template_key("x", ""))

	t.test("a later launch is served the snapshot only while unreachable")
	var relaunch := _kit(t, root, true, "")
	relaunch["state"]["offline"] = true
	relaunch["http"].routes = {"/v1/": [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var offline: FlockResult = await t.await_request(relaunch["provider"].get_template_by_name("GameplayTest"))
	t.check(offline.ok, "the snapshot was not served: " + _why(offline))

	t.test("an offline answer is not kept, so the first read after reconnecting asks the server")
	relaunch["state"]["offline"] = false
	relaunch["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE_RECREATED)}]}
	var reconnected: FlockResult = await t.await_request(relaunch["provider"].get_template_by_name("GameplayTest"))
	t.equal((reconnected.value as FlockNotificationTemplate).id, TPL_ID_RECREATED, "the offline copy was kept for the launch")
	var list_relaunch := _kit(t, root, true, "")
	list_relaunch["state"]["offline"] = true
	list_relaunch["http"].routes = {"/v1/": [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	t.check((await t.await_request(list_relaunch["provider"].get_templates())).ok, "the catalogue snapshot was not served")
	list_relaunch["state"]["offline"] = false
	list_relaunch["http"].routes = {TEMPLATES: [{"text": _enveloped("[" + _TEMPLATE_RECREATED + "]")}]}
	var relisted: FlockResult = await t.await_request(list_relaunch["provider"].get_templates())
	t.equal((relisted.value as Array).size(), 1, "the offline catalogue was kept for the launch")
	var online := _kit(t, root, true, "")
	online["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE_RECREATED)}]}
	var fresh: FlockResult = await t.await_request(online["provider"].get_template_by_name("GameplayTest"))
	t.equal((fresh.value as FlockNotificationTemplate).id, TPL_ID_RECREATED, "online, the snapshot answered instead of the server")

	t.test("an answer without an id is refused and not left on disk")
	var blank_root := ROOT.path_join("templates_blank")
	var blank := _kit(t, blank_root, true, "")
	blank["http"].routes = {BY_NAME: [{"text": _enveloped('{"name":"GameplayTest","category":"Test"}')}]}
	var refused: FlockResult = await t.await_request(blank["provider"].get_template_by_name("GameplayTest"))
	t.equal(refused.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(_files_under(blank_root), 0)


# ── Scheduling ───────────────────────────────────────────────────────────────

func _scheduling(t) -> void:
	t.section("N2 — scheduling")

	var kit := _kit(t, ROOT.path_join("scheduling"))
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	http.routes = _schedule_routes()

	t.test("the name is resolved and the id is what gets sent")
	var scheduled: FlockResult = await t.await_request(p.schedule_at("GameplayTest", " 2027-01-31T18:00:00Z "))
	t.check(scheduled.ok, _why(scheduled))
	t.check(scheduled.value is FlockScheduledNotification)
	var body: Dictionary = _parse(http.bodies[SCHEDULE])
	t.equal(body.get("template_id"), TPL_ID)
	t.equal(body.get("deliver_at"), "2027-01-31T18:00:00Z", "the time is sent trimmed, otherwise as given")

	t.test("nothing optional is sent empty")
	t.check(not body.has("variables") and not body.has("channels"), str(body))

	t.test("variables and channels go as given, with whole numbers sent as integers")
	await t.await_request(p.schedule_at("GameplayTest", "2027-01-31T18:00:00Z", {"n": 5.0, "f": 2.5},
		PackedStringArray([FlockScheduledNotification.CHANNEL_PUSH])))
	var sent: String = http.bodies[SCHEDULE]
	t.check(sent.contains('"n":5') and not sent.contains('"n":5.0'), sent)
	t.check(sent.contains('"f":2.5'), "a genuine fraction must survive: " + sent)
	t.check(sent.contains('"channels":["push"]'), sent)

	t.test("a name read once is not read again for the next schedule")
	t.equal(http.count(BY_NAME), 1)
	t.equal(http.count(SCHEDULE), 2)

	t.test("schedule_in sends now plus the delay, in UTC")
	var before := Time.get_unix_time_from_system()
	await t.await_request(p.schedule_in("GameplayTest", 3600.0))
	var due: String = _parse(http.bodies[SCHEDULE]).get("deliver_at")
	t.check(due.ends_with("Z"), due)
	var seconds := FlockNotificationWatermark.timestamp_key(due) / 1000000.0
	t.check(absf(seconds - (before + 3600.0)) < 5.0, "sent %s, expected about %f" % [due, before + 3600.0])

	t.test("an unknown name fails with the server's code and schedules nothing")
	var unknown := _kit(t, ROOT.path_join("scheduling_unknown"))
	unknown["http"].routes = {BY_NAME: [{"status": 404, "text": _TEMPLATE_NOT_FOUND}],
		SCHEDULE: [{"text": _enveloped(_SCHEDULED)}]}
	var refused: FlockResult = await t.await_request(unknown["provider"].schedule_at("Nope", "2027-01-31T18:00:00Z"))
	t.equal(refused.error_code(), "notification_template.not_found")
	t.equal(unknown["http"].count(SCHEDULE), 0)

	t.test("a transient failure on the write is reported, not re-sent")
	var flaky := _kit(t, ROOT.path_join("scheduling_flaky"))
	flaky["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		SCHEDULE: [{"status": 500, "text": _SERVER_ERROR}]}
	var failed: FlockResult = await t.await_request(flaky["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.check(not failed.ok)
	t.equal(flaky["http"].count(SCHEDULE), 1, "a second send would be a second reminder")

	t.test("a player at the pending limit is told flock.rate_limited, with a hint, once")
	var capped := _kit(t, ROOT.path_join("scheduling_capped"))
	capped["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		SCHEDULE: [{"status": 429, "text": _PENDING_CAP}]}
	var full: FlockResult = await t.await_request(capped["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.equal(full.error_code(), FlockError.RATE_LIMITED)
	t.check(not full.ok and not full.error.hint().is_empty(), "the pending limit carries no hint")
	t.equal(capped["http"].count(SCHEDULE), 1, "a 429 on a schedule was re-sent")

	t.test("a template recreated since it was resolved is looked up again, once")
	var stale := _kit(t, ROOT.path_join("scheduling_stale"))
	stale["http"].routes = {
		BY_NAME: [{"text": _enveloped(_TEMPLATE)}, {"text": _enveloped(_TEMPLATE_RECREATED)}],
		SCHEDULE: [{"status": 404, "text": _TEMPLATE_GONE}, {"text": _enveloped(_SCHEDULED)}],
	}
	var healed: FlockResult = await t.await_request(stale["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.check(healed.ok, _why(healed))
	t.equal(stale["http"].count(BY_NAME), 2)
	t.equal(stale["http"].count(SCHEDULE), 2)
	t.equal(_parse(stale["http"].bodies[SCHEDULE]).get("template_id"), TPL_ID_RECREATED)

	t.test("when the name still resolves to the refused id, it fails without looping")
	var same := _kit(t, ROOT.path_join("scheduling_same"))
	same["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		SCHEDULE: [{"status": 404, "text": _TEMPLATE_GONE}]}
	var gone: FlockResult = await t.await_request(same["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.equal(gone.error_code(), "request.not_found")
	t.equal(same["http"].count(SCHEDULE), 1)

	t.test("and a second refusal after a fresh lookup is final")
	var twice := _kit(t, ROOT.path_join("scheduling_twice"))
	twice["http"].routes = {
		BY_NAME: [{"text": _enveloped(_TEMPLATE)}, {"text": _enveloped(_TEMPLATE_RECREATED)}],
		SCHEDULE: [{"status": 404, "text": _TEMPLATE_GONE}],
	}
	var final: FlockResult = await t.await_request(twice["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.equal(final.error_code(), "request.not_found")
	t.equal(twice["http"].count(SCHEDULE), 2)

	t.test("a success whose body carries no id is refused")
	var blank := _kit(t, ROOT.path_join("scheduling_blank"))
	blank["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		SCHEDULE: [{"text": _enveloped('{"status":"pending"}')}]}
	var unreadable: FlockResult = await t.await_request(blank["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.equal(unreadable.error_code(), FlockError.INVALID_RESPONSE)

	t.test("a player who leaves while the name resolves schedules nothing as the next one")
	var switch := _kit(t, ROOT.path_join("scheduling_switch"))
	switch["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE), "held": true}],
		SCHEDULE: [{"text": _enveloped(_SCHEDULED)}]}
	var pending: FlockRequest = switch["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z")
	await t.settle()
	_sign_in(switch, OTHER_PLAYER)
	switch["http"].release()
	var abandoned: FlockResult = await t.await_request(pending)
	t.equal(abandoned.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(switch["http"].count(SCHEDULE), 0)

	t.test("unreachable, a schedule fails and is never replayed")
	var offline := _kit(t, ROOT.path_join("scheduling_offline"))
	offline["http"].routes = {BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		SCHEDULE: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var lost: FlockResult = await t.await_request(offline["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	t.check(not lost.ok)
	var sends: int = offline["http"].count(SCHEDULE)
	offline["http"].routes = _schedule_routes()
	offline["events"]._raise(offline["events"].offline_changed, [false])
	_sign_in(offline, PLAYER)
	await t.settle()
	await t.settle()
	t.equal(offline["http"].count(SCHEDULE), sends, "a schedule was replayed after coming back online")


# ── Listing ──────────────────────────────────────────────────────────────────

func _listing(t) -> void:
	t.section("N2 — listing schedules")

	var root := ROOT.path_join("listing")
	var kit := _kit(t, root)
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	http.routes = {LIST: [{"text": _page(["s-1", "s-2"], 2, 1, 100)}]}

	t.test("the page is read at the root; with no status the server's own default applies")
	var listed: FlockResult = await t.await_request(p.get_scheduled())
	t.check(listed.ok, _why(listed))
	t.equal((listed.value as FlockScheduledNotificationPage).items.size(), 2)
	t.check(not http.last_url.contains("status="), http.last_url)
	t.check(http.last_url.contains("page=1") and http.last_url.contains("limit=100"), http.last_url)

	t.test("a status is sent exactly as given")
	await t.await_request(p.get_scheduled(FlockScheduledNotification.STATUS_DELIVERED, 2, 10))
	t.check(http.last_url.contains("status=delivered"), http.last_url)
	t.check(http.last_url.contains("page=2") and http.last_url.contains("limit=10"), http.last_url)

	t.test("a page without its items or its total is refused rather than read as empty")
	http.routes = {LIST: [{"text": '{"total":2,"page":1,"limit":100}'}]}
	t.equal((await t.await_request(p.get_scheduled("delivered"))).error_code(), FlockError.INVALID_RESPONSE)
	http.routes = {LIST: [{"text": '{"items":[],"page":1,"limit":100}'}]}
	t.equal((await t.await_request(p.get_scheduled("canceled"))).error_code(), FlockError.INVALID_RESPONSE)

	t.test("schedules are never cached: unreachable, a listing fails and nothing reached disk")
	http.routes = {LIST: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	kit["state"]["offline"] = true
	var offline: FlockResult = await t.await_request(p.get_scheduled())
	t.check(not offline.ok, "a listing was served while unreachable")
	t.equal(_files_under(root), 0)
	kit["state"]["offline"] = false

	t.test("two listings on one frame share one exchange")
	http.routes = {LIST: [{"text": _page(["s-1"], 1, 1, 100)}]}
	http.calls.clear()
	var one := p.get_scheduled()
	var two := p.get_scheduled()
	await t.await_request(one)
	await t.await_request(two)
	t.equal(http.count(LIST), 1)

	t.test("a listing asked for after a schedule lands never joins one the schedule overtook")
	var overtaken := _kit(t, ROOT.path_join("listing_overtaken"))
	var oh = overtaken["http"]
	oh.routes = _schedule_routes()
	oh.routes[LIST] = [{"text": _page([], 0, 1, 100), "held": true}]
	var before: FlockRequest = overtaken["provider"].get_scheduled()
	await t.settle()
	oh.routes[LIST] = [{"text": _page(["s-new"], 1, 1, 100)}]
	await t.await_request(overtaken["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z"))
	var after: FlockRequest = overtaken["provider"].get_scheduled()
	oh.release()
	await t.await_request(before)
	var fresh: FlockResult = await t.await_request(after)
	t.equal(oh.count(LIST), 2, "the second listing joined the first")
	t.equal((fresh.value as FlockScheduledNotificationPage).items.size(), 1)


# ── Cancelling one ───────────────────────────────────────────────────────────

func _cancelling(t) -> void:
	t.section("N2 — cancelling a schedule")

	var kit := _kit(t, ROOT.path_join("cancel"))
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	http.routes = {CANCEL: [{"text": _enveloped(_CANCELED)}]}

	t.test("the id travels in the path and the cancelled row comes back")
	var done: FlockResult = await t.await_request(p.cancel_scheduled("01M2D88NV6PNCTDVN8AFRJZDKM"))
	t.check(done.ok, _why(done))
	t.check(http.last_url.ends_with("/v1/notification/schedule/01M2D88NV6PNCTDVN8AFRJZDKM"), http.last_url)
	t.check((done.value as FlockScheduledNotification).is_canceled())

	t.test("no longer pending is the server's conflict, passed through with a hint")
	http.routes = {CANCEL: [{"status": 409, "text": _CONFLICT}]}
	var conflict: FlockResult = await t.await_request(p.cancel_scheduled("01ZZZZZZZZZZZZZZZZZZZZZZZZ"))
	t.equal(conflict.error_code(), "request.conflict")
	t.check(not conflict.error.hint().is_empty())

	t.test("a success whose body carries no id is refused")
	http.routes = {CANCEL: [{"text": _enveloped('{"status":"canceled"}')}]}
	t.equal((await t.await_request(p.cancel_scheduled("s-1"))).error_code(), FlockError.INVALID_RESPONSE)


# ── Cancelling everything ────────────────────────────────────────────────────

func _cancel_all(t) -> void:
	t.section("N2 — cancel all")

	t.test("every pending schedule is cancelled, from one read when that read held them all")
	var kit := _kit(t, ROOT.path_join("cancel_all"))
	kit["http"].routes = {LIST: [{"text": _page(["s-1", "s-2", "s-3"], 3, 1, 100)}],
		CANCEL: [{"text": _enveloped(_CANCELED)}]}
	var all: FlockResult = await t.await_request(kit["provider"].cancel_all_scheduled())
	t.equal(all.value, 3, _why(all))
	t.equal(kit["http"].count(LIST), 1)
	t.equal(kit["http"].count(CANCEL), 3)

	t.test("nothing pending is a success with none cancelled")
	var empty := _kit(t, ROOT.path_join("cancel_all_empty"))
	empty["http"].routes = {LIST: [{"text": _page([], 0, 1, 100)}], CANCEL: [{"text": _enveloped(_CANCELED)}]}
	var none: FlockResult = await t.await_request(empty["provider"].cancel_all_scheduled())
	t.check(none.ok and none.value == 0, _why(none))
	t.equal(empty["http"].count(CANCEL), 0)

	t.test("one no longer pending is skipped, and the rest still go")
	var mixed := _kit(t, ROOT.path_join("cancel_all_mixed"))
	mixed["http"].routes = {
		LIST: [{"text": _page(["s-1", "s-2", "s-3"], 3, 1, 100)}],
		CANCEL + "s-2": [{"status": 409, "text": _CONFLICT}],
		CANCEL: [{"text": _enveloped(_CANCELED)}],
	}
	var partly: FlockResult = await t.await_request(mixed["provider"].cancel_all_scheduled())
	t.check(partly.ok, _why(partly))
	t.equal(partly.value, 2)
	t.equal(mixed["http"].count(CANCEL + "s-2") + mixed["http"].count(CANCEL), 3)

	t.test("a failure the server did not decide stops the walk")
	var broken := _kit(t, ROOT.path_join("cancel_all_broken"))
	broken["http"].routes = {
		LIST: [{"text": _page(["s-1", "s-2", "s-3"], 3, 1, 100)}],
		CANCEL + "s-2": [{"status": 500, "text": _SERVER_ERROR}],
		CANCEL + "s-3": [{"text": _enveloped(_CANCELED)}],
		CANCEL: [{"text": _enveloped(_CANCELED)}],
	}
	var stopped: FlockResult = await t.await_request(broken["provider"].cancel_all_scheduled())
	t.check(not stopped.ok, "a transient failure was swallowed")
	t.equal(broken["http"].count(CANCEL + "s-3"), 0, "the walk carried on past a failure")

	t.test("more than one read's worth is cancelled whole")
	var hundred: Array = []
	for i in 100:
		hundred.append("s-%d" % [i])
	var big := _kit(t, ROOT.path_join("cancel_all_big"))
	big["http"].routes = {
		LIST: [{"text": _page(hundred, 101, 1, 100)}, {"text": _page(["s-last"], 1, 1, 100)}],
		CANCEL: [{"text": _enveloped(_CANCELED)}],
	}
	var whole: FlockResult = await t.await_request(big["provider"].cancel_all_scheduled())
	t.equal(whole.value, 101, _why(whole))
	t.equal(big["http"].count(LIST), 2)

	t.test("a round that cancels nothing ends the walk rather than reading forever")
	var stuck := _kit(t, ROOT.path_join("cancel_all_stuck"))
	stuck["http"].routes = {LIST: [{"text": _page(["s-1", "s-2"], 5, 1, 100)}],
		CANCEL: [{"status": 409, "text": _CONFLICT}]}
	var ended: FlockResult = await t.await_request(stuck["provider"].cancel_all_scheduled())
	t.check(ended.ok and ended.value == 0, _why(ended))
	t.equal(stuck["http"].count(LIST), 1)

	t.test("a player switch mid-walk stops it before anything is cancelled as the next player")
	var walk := _kit(t, ROOT.path_join("cancel_all_switch"))
	walk["http"].routes = {
		LIST: [{"text": _page(["s-1", "s-2"], 2, 1, 100)}],
		CANCEL + "s-1": [{"text": _enveloped(_CANCELED), "held": true}],
		CANCEL: [{"text": _enveloped(_CANCELED)}],
	}
	var walking: FlockRequest = walk["provider"].cancel_all_scheduled()
	for i in 4:
		await t.settle()
	_sign_in(walk, OTHER_PLAYER)
	walk["http"].release()
	var interrupted: FlockResult = await t.await_request(walking)
	t.equal(interrupted.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(walk["http"].count(CANCEL), 0, "a cancel went out as the next player")

	t.test("an unreadable list cancels nothing")
	var unreadable := _kit(t, ROOT.path_join("cancel_all_unreadable"))
	unreadable["http"].routes = {LIST: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}],
		CANCEL: [{"text": _enveloped(_CANCELED)}]}
	var no_list: FlockResult = await t.await_request(unreadable["provider"].cancel_all_scheduled())
	t.check(not no_list.ok)
	t.equal(unreadable["http"].count(CANCEL), 0)


# ── Push tokens ──────────────────────────────────────────────────────────────

func _device_tokens(t) -> void:
	t.section("N2 — push tokens")

	var kit := _kit(t, ROOT.path_join("tokens"))
	var http = kit["http"]
	var p: FlockNotificationProvider = kit["provider"]
	http.routes = {REGISTER: [{"text": _enveloped(_DEVICE_TOKEN)}], UNREGISTER: [{"text": _enveloped(_DEACTIVATED)}]}

	t.test("register sends the platform and the token verbatim")
	var stored: FlockResult = await t.await_request(p.register_device_token(IOS_TOKEN, "ios"))
	t.check(stored.ok, _why(stored))
	var body: Dictionary = _parse(http.bodies[REGISTER])
	t.equal(body, {"platform": "ios", "token": IOS_TOKEN})
	t.check(stored.value is FlockDeviceToken)

	t.test("and the token is remembered for the player who registered it")
	t.equal(p._tokens_of(PLAYER), [IOS_TOKEN])

	t.test("unregister answers whether it retired anything, and forgets the token")
	var retired: FlockResult = await t.await_request(p.unregister_device_token(IOS_TOKEN))
	t.check(retired.ok and retired.value == true, _why(retired))
	t.equal(p._tokens_of(PLAYER), [])
	http.routes = {UNREGISTER: [{"text": _enveloped(_NOT_DEACTIVATED)}]}
	var again: FlockResult = await t.await_request(p.unregister_device_token(IOS_TOKEN))
	t.check(again.ok and again.value == false, "a replay retires nothing and is still a success")

	t.test("a register the server accepted is remembered even when its body is unreadable")
	http.routes = {REGISTER: [{"text": _enveloped('{"platform":"android"}')}]}
	var odd: FlockResult = await t.await_request(p.register_device_token(ANDROID_TOKEN, "android"))
	t.equal(odd.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(p._tokens_of(PLAYER), [ANDROID_TOKEN], "the status proved the server holds it")

	t.test("an unregister the server accepted forgets the token even when its body is unreadable")
	http.routes = {UNREGISTER: [{"text": _enveloped("{}")}]}
	var odd_out: FlockResult = await t.await_request(p.unregister_device_token(ANDROID_TOKEN))
	t.equal(odd_out.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(p._tokens_of(PLAYER), [])


# ── Cancelled writes ─────────────────────────────────────────────────────────

## A write the game cancelled is never sent again: not after its player's token was
## renewed, nor once the template it needs or a walk's next step comes back.
func _cancelled_writes(t) -> void:
	t.section("N2 — a write the game cancelled is not sent")

	var writes := [
		{"label": "a schedule", "route": SCHEDULE, "answer": _enveloped(_SCHEDULED),
			"run": func(p: FlockNotificationProvider) -> FlockRequest:
				return p.schedule_at("GameplayTest", "2027-01-31T18:00:00Z")},
		{"label": "a cancel", "route": CANCEL, "answer": _enveloped(_CANCELED),
			"run": func(p: FlockNotificationProvider) -> FlockRequest:
				return p.cancel_scheduled("01M2D88NV6PNCTDVN8AFRJZDKM")},
		{"label": "a cancel of every schedule", "route": CANCEL, "answer": _enveloped(_CANCELED),
			"run": func(p: FlockNotificationProvider) -> FlockRequest: return p.cancel_all_scheduled()},
		{"label": "a token registration", "route": REGISTER, "answer": _enveloped(_DEVICE_TOKEN),
			"run": func(p: FlockNotificationProvider) -> FlockRequest:
				return p.register_device_token(IOS_TOKEN, "ios")},
		{"label": "a token unregistration", "route": UNREGISTER, "answer": _enveloped(_DEACTIVATED),
			"run": func(p: FlockNotificationProvider) -> FlockRequest:
				return p.unregister_device_token(IOS_TOKEN)},
	]
	for index in writes.size():
		var write: Dictionary = writes[index]
		for cancelled in [true, false]:
			t.test("%s %s while its renewal is held is %s" % [write["label"],
				["not cancelled", "cancelled"][int(cancelled)],
				["sent again once", "not sent again"][int(cancelled)]])
			var kit := _kit(t, ROOT.path_join("renewal_%d_%s" % [index, cancelled]))
			var http = kit["http"]
			http.routes = _schedule_routes()
			http.routes.merge(_token_routes())
			http.routes[LIST] = [{"text": _page(["01M2D88NV6PNCTDVN8AFRJZDKM"], 1, 1, 100)}]
			http.routes[write["route"]] = [{"status": 401, "text": _EXPIRED}, {"text": write["answer"]}]
			http.routes[REFRESH] = [{"held": true, "text": _RENEWED}]
			var sending: FlockRequest = write["run"].call(kit["provider"])
			for _frame in 20:
				if http.count(REFRESH) > 0:
					break
				await t.settle()
			t.equal(http.count(REFRESH), 1, "the precondition: the renewal is on its way")
			if cancelled:
				sending.cancel()
			http.release()
			var answered: FlockResult = await t.await_request(sending)
			for _frame in 3:
				await t.settle()
			t.equal(http.count(write["route"]), 1 if cancelled else 2,
				"nothing is sent for a call the game was told was cancelled")
			t.check(answered.ok != cancelled, _why(answered))

	for cancelled in [true, false]:
		t.test("a schedule %s while its template is read is %s" % [
			["not cancelled", "cancelled"][int(cancelled)], ["sent", "not sent"][int(cancelled)]])
		var reading := _kit(t, ROOT.path_join("template_read_%s" % [cancelled]))
		reading["http"].routes = _schedule_routes()
		reading["http"].routes[BY_NAME] = [{"text": _enveloped(_TEMPLATE), "held": true}]
		var scheduling: FlockRequest = reading["provider"].schedule_at("GameplayTest", "2027-01-31T18:00:00Z")
		for _frame in 20:
			if reading["http"].count(BY_NAME) > 0:
				break
			await t.settle()
		if cancelled:
			scheduling.cancel()
		reading["http"].release()
		await t.await_request(scheduling)
		for _frame in 3:
			await t.settle()
		t.equal(reading["http"].count(SCHEDULE), 0 if cancelled else 1)

	for cancelled in [true, false]:
		t.test("a cancel of every schedule %s between two cancels %s" % [
			["not cancelled", "cancelled"][int(cancelled)],
			["sends both", "sends no more"][int(cancelled)]])
		var walking := _kit(t, ROOT.path_join("walk_cancelled_%s" % [cancelled]))
		walking["http"].routes = _schedule_routes()
		walking["http"].routes[LIST] = [{"text": _page(["s-1", "s-2"], 2, 1, 100)}]
		walking["http"].routes[CANCEL] = [{"text": _enveloped(_CANCELED), "held": true}]
		var cancelling_all: FlockRequest = walking["provider"].cancel_all_scheduled()
		for _frame in 20:
			if walking["http"].count(CANCEL) > 0:
				break
			await t.settle()
		if cancelled:
			cancelling_all.cancel()
		walking["http"].release()
		for _frame in 5:
			await t.settle()
		walking["http"].release()
		await t.await_request(cancelling_all)
		for _frame in 3:
			await t.settle()
		t.equal(walking["http"].count(CANCEL), 1 if cancelled else 2)


# ── Sign-out ─────────────────────────────────────────────────────────────────

func _sign_out_release(t) -> void:
	t.section("N2 — signing out releases the player's push tokens")

	t.test("the unregister goes out before the revoke, while the session can still prove who asks")
	var kit := _kit(t, ROOT.path_join("release"))
	var http = kit["http"]
	http.routes = _token_routes()
	await t.await_request(kit["provider"].register_device_token(IOS_TOKEN, "ios"))
	http.routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	http.calls.clear()
	var signed_out := [0]
	kit["events"].signed_out.connect(func() -> void: signed_out[0] += 1)
	var signing_out: FlockRequest = kit["auth"].sign_out()
	await t.settle()
	t.equal(http.count(UNREGISTER), 1)
	t.equal(http.count(REVOKE), 0, "the token was revoked before its push tokens were released")
	t.check(kit["session"].is_signed_in() and http.has_bearer(), "the unregister went out without the player's bearer")

	t.test("a second sign-out while the first is under way joins it")
	var joined: FlockRequest = kit["auth"].sign_out()
	t.check(joined != signing_out, "each caller has a handle of its own")
	joined.cancel()
	t.check(kit["auth"].sign_out() != null, "a third call after one cancelled still joins")
	http.release()
	await t.await_request(signing_out)
	await t.settle()
	t.equal(http.calls, [UNREGISTER, REVOKE] as Array[String])
	t.check(not kit["session"].is_signed_in())
	t.equal(signed_out[0], 1, "signed_out raised more than once")

	t.test("a released token is forgotten, so the next sign-out sends nothing for it")
	_sign_in(kit, PLAYER)
	http.calls.clear()
	await t.await_request(kit["auth"].sign_out())
	t.equal(http.count(UNREGISTER), 0)
	t.equal(http.count(REVOKE), 1)

	t.test("a failed unregister does not veto the sign-out, and the token is kept for next time")
	var failing := _kit(t, ROOT.path_join("release_failing"))
	failing["http"].routes = _token_routes()
	await t.await_request(failing["provider"].register_device_token(IOS_TOKEN, "ios"))
	failing["http"].routes[UNREGISTER] = [{"status": 500, "text": _SERVER_ERROR}]
	await t.await_request(failing["auth"].sign_out())
	t.check(not failing["session"].is_signed_in(), "the sign-out was blocked")
	t.equal(failing["provider"]._tokens_of(PLAYER), [IOS_TOKEN])
	_sign_in(failing, PLAYER)
	failing["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED)}]
	failing["http"].calls.clear()
	await t.await_request(failing["auth"].sign_out())
	t.equal(failing["http"].count(UNREGISTER), 1, "the kept token was not retried")

	t.test("a player who signs in over another releases the earlier player's tokens, not their own")
	var taken_over := _kit(t, ROOT.path_join("release_switch"))
	taken_over["http"].routes = _token_routes()
	await t.await_request(taken_over["provider"].register_device_token(IOS_TOKEN, "ios"))
	taken_over["http"].calls.clear()
	taken_over["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	_sign_in(taken_over, OTHER_PLAYER)
	await t.settle()
	t.equal(taken_over["http"].count(UNREGISTER), 1)
	# The same phone, so the same token: it waits, or the release could switch it off again.
	var registering_again: FlockRequest = taken_over["provider"].register_device_token(IOS_TOKEN, "ios")
	await t.settle()
	t.equal(taken_over["http"].count(REGISTER), 0, "registered while its release was on the wire")
	taken_over["http"].release()
	t.check((await t.await_request(registering_again)).ok)
	t.equal(taken_over["http"].calls, [UNREGISTER, REGISTER] as Array[String])
	t.equal(taken_over["provider"]._tokens_of(OTHER_PLAYER), [IOS_TOKEN])

	t.test("a registration answered after someone else signed in is released as well")
	var answered_late := _kit(t, ROOT.path_join("release_late"))
	answered_late["http"].routes = _token_routes()
	answered_late["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}]
	answered_late["provider"].register_device_token(IOS_TOKEN, "ios")
	await t.settle()
	_sign_in(answered_late, OTHER_PLAYER)
	await t.settle()
	t.equal(answered_late["http"].count(UNREGISTER), 0, "nothing is remembered yet")
	answered_late["http"].release()
	await t.settle()
	await t.settle()
	t.equal(answered_late["http"].count(UNREGISTER), 1)
	t.equal(answered_late["provider"]._tokens_of(PLAYER), [])

	t.test("the counter-case: the same player signing in again releases nothing")
	taken_over["http"].calls.clear()
	_sign_in(taken_over, OTHER_PLAYER)
	await t.settle()
	t.equal(taken_over["http"].count(UNREGISTER), 0)

	t.test("a token another player registered since is never retired by the first one's sign-out")
	var shared := _kit(t, ROOT.path_join("release_shared"))
	shared["http"].routes = _token_routes()
	await t.await_request(shared["provider"].register_device_token(ANDROID_TOKEN, "android"))
	_sign_in(shared, OTHER_PLAYER)
	await t.await_request(shared["provider"].register_device_token(ANDROID_TOKEN, "android"))
	# Without the sign-in event, as signing the first player in again would release it.
	shared["session"].adopt({"player_id": PLAYER, "access_token": "a", "refresh_token": "r"}, "email")
	shared["http"].calls.clear()
	await t.await_request(shared["auth"].sign_out())
	t.equal(shared["http"].count(UNREGISTER), 0, "the first player's sign-out retired the second player's token")
	t.equal(shared["provider"]._tokens_of(OTHER_PLAYER), [ANDROID_TOKEN])

	t.test("a registration still in flight is waited for, then released")
	var racing := _kit(t, ROOT.path_join("release_racing"))
	racing["http"].routes = _token_routes()
	racing["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}]
	racing["provider"].register_device_token(IOS_TOKEN, "ios")
	await t.settle()
	var out: FlockRequest = racing["auth"].sign_out()
	await t.settle()
	t.equal(racing["http"].count(REVOKE), 0, "sign-out did not wait for the registration")
	racing["http"].release()
	await t.await_request(out)
	t.equal(racing["http"].calls, [REGISTER, UNREGISTER, REVOKE] as Array[String])

	t.test("an unregister landing after the same token was registered again does not forget it")
	var crossing := _kit(t, ROOT.path_join("release_crossing"))
	var ch = crossing["http"]
	ch.routes = _token_routes()
	await t.await_request(crossing["provider"].register_device_token(IOS_TOKEN, "ios"))
	ch.routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	var leaving: FlockRequest = crossing["provider"].unregister_device_token(IOS_TOKEN)
	await t.settle()
	await t.await_request(crossing["provider"].register_device_token(IOS_TOKEN, "ios"))
	ch.release()
	await t.await_request(leaving)
	t.equal(crossing["provider"]._tokens_of(PLAYER), [IOS_TOKEN])

	t.test("remembered tokens survive a relaunch into a build with a new game version")
	var root := ROOT.path_join("release_relaunch")
	var first := _kit(t, root)
	first["http"].routes = _token_routes()
	await t.await_request(first["provider"].register_device_token(IOS_TOKEN, "ios"))
	FlockSnapshotStore.new(root).prune_other_versions("gv-2")
	var next_build := _kit(t, root, true, PLAYER, "gv-2")
	next_build["http"].routes = _token_routes()
	await t.await_request(next_build["auth"].sign_out())
	t.equal(next_build["http"].count(UNREGISTER), 1, "the version bump lost the remembered token")

	t.test("with the offline cache off the token is still released within the launch")
	var memory := _kit(t, ROOT.path_join("release_memory"), false)
	memory["http"].routes = _token_routes()
	await t.await_request(memory["provider"].register_device_token(IOS_TOKEN, "ios"))
	await t.await_request(memory["auth"].sign_out())
	t.equal(memory["http"].count(UNREGISTER), 1)

	t.test("signing out with no tokens sends only the revoke")
	var plain := _kit(t, ROOT.path_join("release_plain"))
	plain["http"].routes = _token_routes()
	await t.await_request(plain["auth"].sign_out())
	t.equal(plain["http"].calls, [REVOKE] as Array[String])

	t.test("a step that fails never stops the sign-out — auth owns that, not the step")
	# The release step never fails on its own, so this is the only way to reach auth's
	# half of the rule; without it a break there would come back green.
	var vetoing := _kit(t, ROOT.path_join("release_veto"))
	vetoing["http"].routes = _token_routes()
	vetoing["auth"]._add_sign_out_step(func() -> FlockRequest:
		return FlockRequest._failed("flock.test_step", "a step that fails"))
	await t.await_request(vetoing["auth"].sign_out())
	t.check(not vetoing["session"].is_signed_in(), "a failed step kept the player signed in")
	t.equal(vetoing["http"].count(REVOKE), 1, "a failed step stopped the revoke")

	t.test("a registration the game cancelled is still waited for, then released")
	var cancelled_kit := _kit(t, ROOT.path_join("release_cancelled"))
	cancelled_kit["http"].routes = _token_routes()
	cancelled_kit["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}]
	var cancelled_registration: FlockRequest = cancelled_kit["provider"].register_device_token(IOS_TOKEN, "ios")
	await t.settle()
	cancelled_registration.cancel()
	var signing_out_after_cancel: FlockRequest = cancelled_kit["auth"].sign_out()
	await t.settle()
	t.equal(cancelled_kit["http"].count(REVOKE), 0, "sign-out did not wait for the registration the server is still answering")
	cancelled_kit["http"].release()
	await t.await_request(signing_out_after_cancel)
	t.equal(cancelled_kit["http"].calls, [REGISTER, UNREGISTER, REVOKE] as Array[String],
		"the token the server registered is released")

	t.test("every registration in flight is waited for, not only the latest")
	# The FIRST registration's reply is the one held, so it lands after the second —
	# which is what waiting on only the latest would miss.
	var pair := _kit(t, ROOT.path_join("release_pair"))
	pair["http"].routes = _token_routes()
	pair["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}, {"text": _enveloped(_DEVICE_TOKEN)}]
	pair["provider"].register_device_token(ANDROID_TOKEN, "android")
	await t.await_request(pair["provider"].register_device_token(IOS_TOKEN, "ios"))
	var pair_out: FlockRequest = pair["auth"].sign_out()
	await t.settle()
	pair["http"].release()
	await t.await_request(pair_out)
	await t.settle()
	t.equal(pair["http"].count(UNREGISTER), 2, "a registration that landed after the latest one was never released")
	t.equal(pair["provider"]._tokens_of(PLAYER), [], "a token is still remembered for the departed player")

	t.test("registering while that player's sign-out is releasing tokens is refused")
	var late := _kit(t, ROOT.path_join("release_late"))
	late["http"].routes = _token_routes()
	await t.await_request(late["provider"].register_device_token(IOS_TOKEN, "ios"))
	late["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	var late_out: FlockRequest = late["auth"].sign_out()
	await t.settle()
	var too_late: FlockResult = await t.await_request(late["provider"].register_device_token(ANDROID_TOKEN, "android"))
	t.equal(too_late.error_code(), FlockError.NOT_SIGNED_IN)
	late["http"].release()
	await t.await_request(late_out)
	t.equal(late["http"].count(REGISTER), 1, "a registration went out during the sign-out")
	_sign_in(late, PLAYER)
	late["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED)}]
	var after_sign_in: FlockResult = await t.await_request(late["provider"].register_device_token(ANDROID_TOKEN, "android"))
	t.check(after_sign_in.ok, "signing in again did not lift the refusal: " + _why(after_sign_in))

	t.test("a registration landing after a player switch is remembered for the player who registered")
	var switched := _kit(t, ROOT.path_join("release_switched"))
	switched["http"].routes = _token_routes()
	switched["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}]
	var registering: FlockRequest = switched["provider"].register_device_token(IOS_TOKEN, "ios")
	await t.settle()
	_sign_in(switched, OTHER_PLAYER)
	switched["http"].release()
	# A release that fails keeps the token, so it shows whose it was filed as.
	switched["http"].routes[UNREGISTER] = [{"status": 500, "text": _SERVER_ERROR}]
	await t.await_request(registering)
	t.equal(switched["provider"]._tokens_of(PLAYER), [IOS_TOKEN])
	t.equal(switched["provider"]._tokens_of(OTHER_PLAYER), [], "the token was filed under the player signed in when it landed")

	t.test("one player's tokens never push another player's out of memory")
	var crowded := _kit(t, ROOT.path_join("release_crowded"), true, OTHER_PLAYER)
	crowded["http"].routes = _token_routes()
	var limit := FlockNotificationProvider.MAX_TOKENS_PER_PLAYER
	for i in limit:
		await t.await_request(crowded["provider"].register_device_token("flockprobe:other-%d" % [i], "android"))
	crowded["session"].adopt({"player_id": PLAYER, "access_token": "a", "refresh_token": "r"}, "email")
	# As though already run for this sign-in: it would release the other player's tokens.
	crowded["provider"]._released_for_sign_in = crowded["session"]._sign_in_number()
	for i in limit + 1:
		await t.await_request(crowded["provider"].register_device_token("flockprobe:mine-%d" % [i], "android"))
	t.equal(crowded["provider"]._tokens_of(OTHER_PLAYER).size(), limit, "another player's token was evicted")
	t.equal(crowded["provider"]._tokens_of(PLAYER).size(), limit, "a player's own oldest was not the one dropped")

	t.test("tokens are remembered per backend, so another environment's are never sent to this one")
	var env_root := ROOT.path_join("release_env")
	var production := _kit(t, env_root)
	production["http"].routes = _token_routes()
	await t.await_request(production["provider"].register_device_token(IOS_TOKEN, "ios"))
	var staging := _kit(t, env_root, true, PLAYER, "gv-1", "staging-key")
	staging["http"].routes = _token_routes()
	await t.await_request(staging["auth"].sign_out())
	t.equal(staging["http"].count(UNREGISTER), 0, "a token registered against another backend was sent to this one")
	var home := _kit(t, env_root)
	home["http"].routes = _token_routes()
	await t.await_request(home["auth"].sign_out())
	t.equal(home["http"].count(UNREGISTER), 1, "the original backend lost its token")

	t.test("a session that expires during the sign-out still reports signed_out")
	var expiring := _kit(t, ROOT.path_join("release_expiring"))
	expiring["http"].routes = _token_routes()
	await t.await_request(expiring["provider"].register_device_token(IOS_TOKEN, "ios"))
	expiring["http"].routes = {
		UNREGISTER: [{"status": 401, "text": _EXPIRED}],
		REFRESH: [{"status": 401, "text": _REFRESH_REJECTED}],
		REVOKE: [{"text": "{}"}],
	}
	var heard := [0]
	expiring["events"].signed_out.connect(func() -> void: heard[0] += 1)
	var expired_out: FlockResult = await t.await_request(expiring["auth"].sign_out())
	await t.settle()
	t.check(expired_out.ok, _why(expired_out))
	t.check(not expiring["session"].is_signed_in())
	t.equal(heard[0], 1, "the player signed out and signed_out never fired")

	t.test("a player who signs in while the sign-out releases tokens stays signed in, and nothing is revoked")
	for someone_signs_in in [true, false]:
		var moved := _kit(t, ROOT.path_join("release_moved_%s" % [someone_signs_in]))
		moved["http"].routes = _token_routes()
		await t.await_request(moved["provider"].register_device_token(IOS_TOKEN, "ios"))
		moved["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
		var moved_heard := [0]
		moved["events"].signed_out.connect(func() -> void: moved_heard[0] += 1)
		var moved_out: FlockRequest = moved["auth"].sign_out()
		await t.settle()
		if someone_signs_in:
			_sign_in(moved, OTHER_PLAYER)
		moved["http"].release()
		var moved_result: FlockResult = await t.await_request(moved_out)
		await t.settle()
		t.check(moved_result.ok, _why(moved_result))
		if someone_signs_in:
			t.equal(moved["http"].count(REVOKE), 0, "the player signed in since had their token revoked")
			t.equal(moved["session"].player_id(), OTHER_PLAYER, "the player signed in since was signed out")
			t.check(not moved["session"].store().read_tokens().is_empty(), "their saved sign-in was deleted")
			t.equal(moved_heard[0], 0, "signed_out was raised for a sign-out that did not happen")
		else:
			# The counter-case: nobody signed in, so the player who asked is signed out.
			t.equal(moved["http"].count(REVOKE), 1, "the revoke was not sent")
			t.check(not moved["session"].is_signed_in(), "the player who asked is still signed in")
			t.check(moved["session"].store().read_tokens().is_empty(), "their saved sign-in was kept")
			t.equal(moved_heard[0], 1)

	t.test("a sign-out asked for the player who signed in meanwhile is not joined to the earlier one")
	var rejoin := _kit(t, ROOT.path_join("release_rejoin"))
	rejoin["http"].routes = _token_routes()
	await t.await_request(rejoin["provider"].register_device_token(IOS_TOKEN, "ios"))
	rejoin["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	var earlier: FlockRequest = rejoin["auth"].sign_out()
	await t.settle()
	_sign_in(rejoin, OTHER_PLAYER)
	var for_other: FlockRequest = rejoin["auth"].sign_out()
	await t.settle()
	rejoin["http"].release()
	t.check((await t.await_request(for_other)).ok)
	t.check((await t.await_request(earlier)).ok)
	await t.settle()
	t.equal(rejoin["http"].count(REVOKE), 1, "the second sign-out waited on the first and revoked nothing")
	t.check(not rejoin["session"].is_signed_in(), "the player who asked second is still signed in")

	t.test("a sign-out's release stops once another player signs in, whose own sign-in releases the rest")
	for someone_signs_in in [true, false]:
		var halted := _kit(t, ROOT.path_join("release_halted_%s" % [someone_signs_in]))
		halted["http"].routes = _token_routes()
		await t.await_request(halted["provider"].register_device_token(ANDROID_TOKEN, "android"))
		await t.await_request(halted["provider"].register_device_token(IOS_TOKEN, "ios"))
		halted["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true},
			{"text": _enveloped(_DEACTIVATED)}]
		var halted_out: FlockRequest = halted["auth"].sign_out()
		await t.settle()
		if someone_signs_in:
			_sign_in(halted, OTHER_PLAYER)
		halted["http"].release()
		await t.await_request(halted_out)
		await t.settle()
		if someone_signs_in:
			# One held by the sign-out, then one each from the next player's sign-in.
			t.equal(halted["http"].count(UNREGISTER), 3)
			t.equal(halted["provider"]._tokens_of(PLAYER), [], "the earlier player's pushes would still arrive")
		else:
			# The counter-case: nobody signed in, so every token is released.
			t.equal(halted["http"].count(UNREGISTER), 2)
			t.equal(halted["provider"]._tokens_of(PLAYER), [])

	t.test("a sign-out under way when Flock is initialized again leaves the new client's sign-in alone")
	var rebuilt := _kit(t, ROOT.path_join("release_rebuilt"))
	rebuilt["http"].routes = _token_routes()
	await t.await_request(rebuilt["provider"].register_device_token(IOS_TOKEN, "ios"))
	rebuilt["http"].routes[UNREGISTER] = [{"text": _enveloped(_DEACTIVATED), "held": true}]
	var rebuilt_heard := [0]
	rebuilt["events"].signed_out.connect(func() -> void: rebuilt_heard[0] += 1)
	var abandoned: FlockRequest = rebuilt["auth"].sign_out()
	await t.settle()
	# What initialize() does: the old session lets go, and a new one shares the transport,
	# the saved sign-in and the event hub.
	rebuilt["session"].forget_tokens_in_memory(true)
	var next_session := FlockSession.new(rebuilt["http"], rebuilt["events"], rebuilt["session"].store())
	next_session.adopt({"player_id": OTHER_PLAYER, "access_token": "access-" + OTHER_PLAYER,
		"refresh_token": "refresh-" + OTHER_PLAYER}, "email")
	rebuilt["http"].release()
	var abandoned_result: FlockResult = await t.await_request(abandoned)
	await t.settle()
	t.equal(abandoned_result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(abandoned_result.error.fix if abandoned_result.error != null else "", FlockSession.EARLIER_CLIENT_FIX)
	t.equal(rebuilt["http"].count(REVOKE), 0, "the new client's player had their token revoked")
	t.equal(str(next_session.store().read_tokens().get(FlockTokenStore.KEY_PLAYER_ID, "")), OTHER_PLAYER,
		"the new client's saved sign-in was deleted")
	t.equal(rebuilt_heard[0], 0, "signed_out was raised on the event hub the new client shares")

	t.test("a registration answered after Flock moved to another backend is remembered for the one it was sent to")
	for moves in [true, false]:
		var backend_root := ROOT.path_join("release_moved_backend_%s" % [moves])
		var moving := _kit(t, backend_root)
		var p: FlockNotificationProvider = moving["provider"]
		moving["http"].routes = _token_routes()
		moving["http"].routes[REGISTER] = [{"text": _enveloped(_DEVICE_TOKEN), "held": true}]
		var sent_to := p._device_state_scope()
		var registering_token: FlockRequest = p.register_device_token(IOS_TOKEN, "ios")
		await t.settle()
		if moves:
			# initialize() configures the shared transport for the new backend.
			moving["http"].configure("https://api.example.test", "another-key", "gv-1")
		var now_scope := p._device_state_scope()
		moving["http"].release()
		await t.await_request(registering_token)
		var store: FlockSnapshotStore = moving["cache"].store()
		var kept := store.read(sent_to, FlockNotificationProvider._KEY_DEVICE_TOKENS)
		t.check(kept.found and (kept.data as Dictionary).has(IOS_TOKEN), "the token is remembered where it was sent")
		if moves:
			t.check(not store.read(now_scope, FlockNotificationProvider._KEY_DEVICE_TOKENS).found,
				"the old backend's token was written into the new backend's list")


# ── Wiring ───────────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("N2 — FlockClient wires the sign-out release")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	config.offline_cache_enabled = false
	t.check(client.initialize(config).ok)

	t.test("initialize hands auth the notification provider's release step")
	t.check(_has_release_step(client.auth, client.notifications))

	t.test("a token-store swap rebuilds auth, and the step comes with it")
	client.set_token_store(FlockTokenStore.new())
	t.check(_has_release_step(client.auth, client.notifications), "a rebuilt auth lost the release step")
	t.equal(client.auth._sign_out_steps.filter(func(step: Callable) -> bool:
		return step.get_object() == client.notifications).size(), 1, "the step was added more than once")

	client.free()


func _has_release_step(auth: FlockAuthProvider, notifications: FlockNotificationProvider) -> bool:
	for step in auth._sign_out_steps:
		if (step as Callable).get_object() == notifications and (step as Callable).get_method() == &"_release_device_tokens":
			return true
	return false


func _hints(t) -> void:
	t.section("N2 — error hints")
	for code in ["notification_template.not_found", "request.conflict", FlockError.RATE_LIMITED]:
		t.test("%s has a hint naming this SDK's surface" % [code])
		var hint := FlockErrorHints.for_code(code)
		t.check(hint.contains("Flock.notifications"), hint)
		for foreign in ["Unity", "Unreal", "Blueprint", "UPROPERTY"]:
			t.check(not hint.contains(foreign), code + " mentions " + foreign)


## One owner for the float normalization. Two providers carried identical copies; a
## copy creeping back is how one of three surfaces ends up fixed and the others not.
func _shared_normalize(t) -> void:
	t.section("N2 — one integral-float normalizer")
	t.test("it is defined in the provider base and nowhere else")
	t.check(_source("res://addons/flock/core/provider_base.gd").contains("static func _normalize("))
	for path in ["res://addons/flock/providers/commands.gd", "res://addons/flock/providers/analytics.gd",
			"res://addons/flock/providers/notifications.gd"]:
		t.check(not _source(path).contains("func _normalize("), path + " carries its own copy")


# ── Helpers ──────────────────────────────────────────────────────────────────

func _schedule_routes() -> Dictionary:
	return {
		BY_NAME: [{"text": _enveloped(_TEMPLATE)}],
		LIST: [{"text": _page([], 0, 1, 100)}],
		CANCEL: [{"text": _enveloped(_CANCELED)}],
		SCHEDULE: [{"text": _enveloped(_SCHEDULED)}],
	}


func _token_routes() -> Dictionary:
	return {
		REGISTER: [{"text": _enveloped(_DEVICE_TOKEN)}],
		UNREGISTER: [{"text": _enveloped(_DEACTIVATED)}],
		REVOKE: [{"text": "{}"}],
	}


## A root-level page of pending rows with the given ids.
func _page(ids: Array, total: int, page: int, limit: int) -> String:
	var rows: Array = []
	for id in ids:
		var row: Dictionary = _parse(_SCHEDULED)
		row["id"] = id
		rows.append(JSON.stringify(row))
	return '{"items":[%s],"total":%d,"page":%d,"limit":%d}' % [",".join(rows), total, page, limit]


func _enveloped(payload: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":' + payload + "}"


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


func _why(result: FlockResult) -> String:
	return "ok" if result != null and result.ok else (result.error_code() if result != null else "no result")


func _source(path: String) -> String:
	return FileAccess.get_file_as_string(path)


func _sign_in(kit: Dictionary, player: String) -> void:
	kit["session"].adopt({
		"player_id": player, "access_token": "access-" + player, "refresh_token": "refresh-" + player,
	}, "email")
	kit["events"]._raise(kit["events"].signed_in, [FlockAuthInfo.make(player, "email")])


func _kit(t, root: String, caching: bool = true, player: String = PLAYER, version: String = "gv-1",
		api_key: String = "key-123") -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", api_key, version)
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var state := {"offline": false}
	var cache := FlockCache.new(
		FlockSnapshotStore.new(root) if caching else null,
		func() -> bool: return state["offline"])
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	var provider := FlockNotificationProvider.new(http, session, events, cache)
	var auth := FlockAuthProvider.new(http, session, events, cache)
	auth._add_sign_out_step(provider._release_device_tokens)
	var kit := {"http": http, "events": events, "cache": cache, "session": session,
		"provider": provider, "auth": auth, "state": state}
	if not player.is_empty():
		_sign_in(kit, player)
	return kit


func _files_under(root: String) -> int:
	return _count_files(ProjectSettings.globalize_path(root))


func _count_files(path: String) -> int:
	var dir := DirAccess.open(path)
	if dir == null:
		return 0
	var count := 0
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if dir.current_is_dir():
			count += _count_files(path.path_join(entry))
		else:
			count += 1
		entry = dir.get_next()
	dir.list_dir_end()
	return count


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		var child := path.path_join(entry)
		if dir.current_is_dir():
			_delete_tree(child)
		else:
			DirAccess.remove_absolute(child)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)
