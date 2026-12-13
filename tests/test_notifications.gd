extends RefCounted

## N1 — the notification inbox: list, unread count, summary, mark read, mark all
## read, the seen-watermark and the two events.
##
## [b]Every wire fixture is copied off the running backend on 2026-09-12[/b],
## from a real inbox row a `sdk_heartbeat` trigger created for the tester's device
## player. Rows built by [method _row] keep that row's shape and override only the
## id and the timestamps.
##
## Failures worth fearing on this surface, each with a section below:
##
## - [b]Route shadowing.[/b] `/v1/notification` is a strict prefix of all four of
##   its siblings, and `/read` is a prefix of `/read_all`. Proved by registering
##   the fake general-first.
## - [b]A history burst.[/b] A player's first read is silent — but only a read that
##   can see the newest rows may seed. Seeding from an unread-only page, page two
##   or an empty summary leaves no cutoff, and the next full read then announces
##   the player's whole history. Both reference engines seed from any read.
## - [b]The second of two notifications in one second.[/b] The engine's own parser
##   drops the fraction, so a seconds-resolution cutoff swallows it.
## - [b]A watermark lost to a version bump.[/b] It is state; the pruner deletes
##   every version directory but the current one. Proved by pruning.
## - [b]A badge that never updates for the second player.[/b] The count event is
##   edge-triggered, and an edge that is not per player suppresses a second
##   player whose count equals the first's.
##
## The store is real (a throwaway directory under `user://`); the network is not.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/notifications"

## The tester's device player, whose inbox the fixtures came from.
const PLAYER := "01M0XFW5PTF9JRHA73ZVGVAWR2"
const OTHER_PLAYER := "01M0XFVSBZDY5NNNRMR5GMQ6RC"

# Route substrings for the fake. ORDER MATTERS — see _route_table(). The bare
# inbox route is a prefix of every sibling, and `/read` is a prefix of `/read_all`.
const SUMMARY := "/v1/notification/summary"
const UNREAD := "/v1/notification/unread_count"
const READ_ALL := "/v1/notification/read_all"
const MARK := "/read"
const INBOX := "/v1/notification"
const REFRESH := "/v1/player/token/refresh"


# ── Fixtures, off the wire ───────────────────────────────────────────────────

## `GET /v1/notification?page=1&limit=50` — the newer of the two rows, verbatim.
## `read_at` and `campaign_id` are present-as-null, which is the P1 trap.
const _ROW_NEW := '{"id":"01M2BHW1SQE4ED8ZNR05A6T88G","studio_id":"01KHZVY9HC6Q3G94EE67XBNXVK",' \
	+ '"game_id":"01KVCSANMD9V0CRW85ADE1WJA1","recipient_type":"player",' \
	+ '"recipient_id":"01M0XFW5PTF9JRHA73ZVGVAWR2","type":"Test","severity":"info",' \
	+ '"title":"Hi Test ","body":"Test Body","data":{"trigger_id":"01KZ5VVP5YF2PW5V5Q3A675S52"},' \
	+ '"read_at":null,"campaign_id":null,"created_at":"2026-09-12T19:35:22.679597",' \
	+ '"updated_at":"2026-09-12T19:35:22.679600"}'

## The older row, as `POST /v1/notification/{id}/read` answered it.
const _ROW_OLD_READ := '{"id":"01M2BHRTZYYNY3WRWHB1P4J0CM","studio_id":"01KHZVY9HC6Q3G94EE67XBNXVK",' \
	+ '"game_id":"01KVCSANMD9V0CRW85ADE1WJA1","recipient_type":"player",' \
	+ '"recipient_id":"01M0XFW5PTF9JRHA73ZVGVAWR2","type":"Test","severity":"info",' \
	+ '"title":"Hi Test ","body":"Test Body","data":{"trigger_id":"01KZ5VVP5YF2PW5V5Q3A675S52"},' \
	+ '"read_at":"2026-09-12T19:35:24.674182","campaign_id":null,' \
	+ '"created_at":"2026-09-12T19:33:37.408567","updated_at":"2026-09-12T19:33:37.408576"}'

const _NEW_ID := "01M2BHW1SQE4ED8ZNR05A6T88G"
const _OLD_ID := "01M2BHRTZYYNY3WRWHB1P4J0CM"
const _NEW_AT := "2026-09-12T19:35:22.679597"
const _OLD_AT := "2026-09-12T19:33:37.408567"

## `GET /v1/notification/unread_count`, verbatim.
const _UNREAD_2 := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"count":2}}'

## `POST /v1/notification/read_all`, first and second send.
const _READ_ALL_1 := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"updated":1}}'
const _READ_ALL_0 := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"updated":0}}'

## `POST /v1/notification/{unknown}/read`, verbatim — the generic 404 code.
const _NOT_FOUND := '{"detail":{"code":"request.not_found","message":"Notification not found"}}'


static func _routes() -> Array:
	return [
		{"key": "get_player_notifications", "path": "/v1/notification", "method": "GET",
			"shape": FlockEndpoints.SHAPE_PAGINATED},
		{"key": "get_player_unread_count", "path": "/v1/notification/unread_count", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "get_player_notification_summary", "path": "/v1/notification/summary", "method": "GET",
			"shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "mark_player_notification_read", "path": "/v1/notification/{notification_id}/read",
			"method": "POST", "shape": FlockEndpoints.SHAPE_ENVELOPED},
		{"key": "mark_all_player_notifications_read", "path": "/v1/notification/read_all",
			"method": "POST", "shape": FlockEndpoints.SHAPE_ENVELOPED},
	]


func run(t) -> void:
	_cleanup()
	_endpoint_table(t)
	_notification_model(t)
	_page_and_summary(t)
	_timestamp_key(t)
	_watermark(t)
	_watermark_persistence(t)
	await _guards(t)
	await _routing(t)
	await _shadowing(t)
	await _decoding(t)
	await _count_event(t)
	await _received_event(t)
	await _seeding(t)
	await _bursts(t)
	await _state(t)
	await _caching(t)
	await _write_invalidation(t)
	await _cancelled_while_renewed(t)
	await _live_counts(t)
	await _unreadable_counts(t)
	await _session_end(t)
	await _in_flight(t)
	_hints(t)
	await _client_wiring(t)
	_cleanup()


# ── The table this suite trusts ──────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.section("N1 — endpoint table")

	for r in _routes():
		var key: String = r["key"]
		t.test("%s is in the endpoint table" % [key])
		t.check(FlockEndpoints.has_endpoint(key), "missing endpoint " + key)
		if not FlockEndpoints.has_endpoint(key):
			continue
		var endpoint := FlockEndpoints.get_endpoint(key)

		t.test("%s routes to %s %s" % [key, r["method"], r["path"]])
		t.equal(endpoint["path"], r["path"])
		t.equal(endpoint["method"], r["method"])

		t.test("%s has the response shape the spec declares" % [key])
		# The list is the one route here whose page sits at the ROOT; the other four
		# wrap their model in `result`. Getting it wrong passes every enveloped
		# fixture and parses an empty inbox against the real server.
		t.equal(endpoint["shape"], r["shape"])

		t.test("%s carries the bearer" % [key])
		# Measured: all five answer 401 `player.missing_token` without one.
		t.check(endpoint["bearer"], "an inbox belongs to one player")

		t.test("%s stays retryable" % [key])
		# The two writes too, by measurement rather than assumption: a second mark
		# of a read notification answers 200 with the ORIGINAL `read_at`, and a
		# second mark-all answers `updated: 0` over an identical end state. A second
		# identical send means nothing different to the server.
		t.check(endpoint["retryable"], "a re-send cannot change what the first one did")

	t.test("the provider's methods exist")
	var provider := FlockNotificationProvider.new(null, null, null, null)
	for name in ["get_inbox", "get_unread_count", "get_summary", "mark_read", "mark_all_read",
			"clear_cache"]:
		t.check(provider.has_method(name), "missing " + name)


# ── Models ───────────────────────────────────────────────────────────────────

func _notification_model(t) -> void:
	t.section("N1 — FlockNotification")

	var unread := FlockNotification.from_dict(_parse(_ROW_NEW))
	var read := FlockNotification.from_dict(_parse(_ROW_OLD_READ))

	t.test("a row decodes")
	t.equal(unread.id, _NEW_ID)
	t.equal(unread.studio_id, "01KHZVY9HC6Q3G94EE67XBNXVK")
	t.equal(unread.game_id, "01KVCSANMD9V0CRW85ADE1WJA1")
	t.equal(unread.recipient_type, "player")
	t.equal(unread.recipient_id, PLAYER)
	t.equal(unread.type, "Test")
	t.equal(unread.severity, "info")
	t.equal(unread.title, "Hi Test ", "kept verbatim — the empty {player} placeholder is the server's")
	t.equal(unread.body, "Test Body")
	t.equal(unread.created_at, _NEW_AT, "no zone, microsecond fraction, kept as sent")
	t.equal(unread.updated_at, "2026-09-12T19:35:22.679600")

	t.test("a null read_at is unread, not \"<null>\"")
	# `get("read_at", "")` hands back the stored null, and `str(null)` is the
	# non-empty "<null>" — which would make every unread notification read.
	t.equal(unread.read_at, "")
	t.check(not unread.is_read())

	t.test("a read_at that IS sent is read — the null handling is not a blanket wipe")
	t.equal(read.read_at, "2026-09-12T19:35:24.674182")
	t.check(read.is_read())

	t.test("a null campaign_id is the documented absent case")
	t.equal(unread.campaign_id, "")
	t.check(not unread.has_campaign())
	var campaign := FlockNotification.from_dict(_row("c-1", _OLD_AT, null, "01KCAMPAIGN0000000000000000"))
	t.check(campaign.has_campaign())
	t.equal(campaign.campaign_id, "01KCAMPAIGN0000000000000000")

	t.test("data keeps its author keys verbatim")
	t.equal(unread.get_data_string("trigger_id"), "01KZ5VVP5YF2PW5V5Q3A675S52")
	t.check(unread.has_data("trigger_id"))
	t.check(not unread.has_data("deep_link"))

	# Constructed: the live row carries only `trigger_id`. Every JSON number reaches
	# this engine as a float, so the payload is parsed from text rather than built
	# from GDScript literals — a literal 7 would be an int and prove nothing.
	var rich := FlockNotification.from_dict(_parse(
		'{"id":"r","data":{"count":7,"ratio":2.5,"text":"7","flag":true,"gone":null,"name":"shop"}}'))

	t.test("a whole JSON number reads as an int, although it arrived as a float")
	t.equal(typeof(rich.data["count"]), TYPE_FLOAT, "the premise: JSON gives a float")
	t.equal(rich.get_data_int("count"), 7)

	t.test("a genuine fraction is NOT truncated into an int")
	t.equal(rich.get_data_int("ratio", -1), -1, "2.5 is not a count of anything")
	t.equal(rich.get_data_float("ratio"), 2.5)

	t.test("a numeric string reads as a number; a number never reads as a string")
	t.equal(rich.get_data_int("text"), 7)
	t.equal(rich.get_data_string("count", "fallback"), "fallback",
		"rendering 7.0 as text would show a value the sender never wrote")
	t.equal(rich.get_data_string("name"), "shop")

	t.test("booleans, nulls and absent keys answer what they should")
	t.check(rich.get_data_bool("flag"))
	t.equal(rich.get_data_bool("count", false), false, "a number is not a boolean")
	t.check(not rich.has_data("gone"), "a stored null is not data")
	t.equal(rich.get_data_int("gone", 9), 9)
	t.equal(rich.get_data_float("missing", 1.5), 1.5)

	t.test("a null data member decodes to an empty dictionary")
	var bare := FlockNotification.from_dict(_parse('{"id":"b","data":null}'))
	t.equal(bare.data, {})


func _page_and_summary(t) -> void:
	t.section("N1 — FlockNotificationPage / FlockNotificationSummary")

	var page := FlockNotificationPage.from_dict(_parse(_inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)))

	t.test("a page decodes from the ROOT, not from an envelope")
	t.equal(page.items.size(), 2)
	t.check(page.items[0] is FlockNotification)
	t.equal(page.total, 2)
	t.equal(page.page, 1)
	t.equal(FlockNotificationPage.new().page, 1, "the first page is 1 when nothing says otherwise")
	t.equal(FlockNotificationPage.from_dict({}).page, 1)
	t.equal(FlockScheduledNotificationPage.from_dict({}).page, 1)
	t.equal(page.limit, 50)
	t.equal(page.items[0].id, _NEW_ID, "newest first, as served")

	t.test("has_more counts against the total, not against how full the page came back")
	t.check(FlockNotificationPage.from_dict(_parse(_inbox([_ROW_NEW], 2, 1, 1))).has_more())
	t.check(not FlockNotificationPage.from_dict(_parse(_inbox([_ROW_OLD_READ], 2, 2, 1))).has_more(),
		"a final page that is exactly full has nothing beyond it")
	t.check(not FlockNotificationPage.from_dict(_parse(_inbox([], 2, 9, 50))).has_more(),
		"a page past the end (measured: 200 with no items) claims nothing more")

	t.test("a summary decodes its count and its rows")
	var summary := FlockNotificationSummary.from_dict(
		_parse('{"unread_count":2,"items":[%s]}' % [_ROW_NEW]))
	t.equal(summary.unread_count, 2)
	t.equal(summary.items.size(), 1)
	t.equal(summary.items[0].id, _NEW_ID)

	t.test("rows that are not objects are skipped, not turned into empty notifications")
	var odd := FlockNotificationSummary.from_dict(_parse('{"unread_count":1,"items":[1,null,%s]}' % [_ROW_NEW]))
	t.equal(odd.items.size(), 1)


# ── The watermark, pure ──────────────────────────────────────────────────────

func _timestamp_key(t) -> void:
	t.section("N1 — FlockNotificationWatermark.timestamp_key")

	t.test("the engine's own parser drops the fraction — the premise for this key")
	# Measured on 4.7.1. If a later engine keeps the fraction this still passes
	# the key's own assertions below; it only means the premise has changed.
	t.equal(Time.get_unix_time_from_datetime_string("2026-09-12T19:33:37.100000"),
		Time.get_unix_time_from_datetime_string("2026-09-12T19:33:37.900000"))

	t.test("two timestamps in one second still order")
	t.check(FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37.100000")
		< FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37.900000"))
	t.check(FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37.408567")
		< FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37.408568"),
		"one microsecond apart")

	t.test("the server's naive form is UTC, and the usual variants agree with it")
	var naive := FlockNotificationWatermark.timestamp_key(_OLD_AT)
	t.equal(naive, 1789241617 * 1000000 + 408567)
	t.equal(FlockNotificationWatermark.timestamp_key(_OLD_AT + "Z"), naive)
	t.equal(FlockNotificationWatermark.timestamp_key(_OLD_AT + "+00:00"), naive)
	t.equal(FlockNotificationWatermark.timestamp_key("2026-09-12 19:33:37.408567"), naive)
	t.equal(FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37.408567123"), naive,
		"a longer fraction is truncated to microseconds")

	t.test("an offset is applied, not ignored")
	t.equal(FlockNotificationWatermark.timestamp_key("2026-09-12T21:33:37.408567+02:00"), naive)
	t.equal(FlockNotificationWatermark.timestamp_key("2026-09-12T17:33:37.408567-0200"), naive)

	t.test("no fraction is a whole second")
	t.equal(FlockNotificationWatermark.timestamp_key("2026-09-12T19:33:37"), 1789241617 * 1000000)

	t.test("anything that is not a timestamp answers -1")
	for bad in ["", "garbage", "2026-13-12T19:33:37", "2026-09-12", "19:33:37", "2026-09-12T25:00:00"]:
		t.equal(FlockNotificationWatermark.timestamp_key(bad), -1, "'%s'" % [bad])


func _watermark(t) -> void:
	t.section("N1 — FlockNotificationWatermark.observe")

	var old := FlockNotification.from_dict(_parse(_ROW_OLD_READ))
	var new := FlockNotification.from_dict(_parse(_ROW_NEW))

	t.test("the first seedable read is silent, and seeds")
	var mark := FlockNotificationWatermark.new()
	t.equal(_ids(mark.observe([new, old], 50, true)), [])
	t.check(mark.seeded)
	t.check(mark.changed)
	t.equal(mark.newest_created_at, _NEW_AT)
	t.equal(mark._ids_at_newest, [_NEW_ID] as Array[String])

	t.test("the same rows again announce nothing and move nothing")
	t.equal(_ids(mark.observe([new, old], 50, true)), [])
	t.check(not mark.changed)

	t.test("a newer row is announced exactly once")
	var newer := _note("n-3", "2026-09-12T19:40:00.000001")
	t.equal(_ids(mark.observe([newer, new, old], 50, true)), ["n-3"])
	t.equal(_ids(mark.observe([newer, new, old], 50, true)), [])

	t.test("several new rows arrive oldest first, whatever order the page is in")
	var a := _note("a", "2026-09-12T20:00:00.000000")
	var b := _note("b", "2026-09-12T20:00:01.000000")
	var c := _note("c", "2026-09-12T20:00:02.000000")
	t.equal(_ids(mark.observe([c, b, a], 50, true)), ["a", "b", "c"])
	var d := _note("d", "2026-09-12T20:00:03.000000")
	var e := _note("e", "2026-09-12T20:00:04.000000")
	t.equal(_ids(mark.observe([d, e], 50, true)), ["d", "e"], "sorted, not merely reversed")

	t.test("a read that cannot see the newest rows never seeds")
	# The reference engines seed from any read. From an unread-only page of an inbox
	# where everything is read, that leaves no cutoff at all — and the next full
	# read announces the player's entire history.
	var unseeded := FlockNotificationWatermark.new()
	t.equal(_ids(unseeded.observe([], 50, false)), [])
	t.check(not unseeded.seeded, "an empty unread-only page must not seed")
	t.check(not unseeded.changed)
	t.equal(_ids(unseeded.observe([old], 50, false)), [])
	t.check(not unseeded.seeded, "neither may a page past the first")
	t.equal(_ids(unseeded.observe([new, old], 50, true)), [],
		"so the first read that CAN see the newest rows is still silent — no burst")

	t.test("once seeded, a non-seedable read still announces what is new")
	t.equal(_ids(unseeded.observe([_note("u", "2026-09-12T21:00:00.000000")], 50, false)), ["u"])

	t.test("an inbox empty at seed time makes everything later new")
	var empty := FlockNotificationWatermark.new()
	t.equal(_ids(empty.observe([], 50, true)), [])
	t.check(empty.seeded)
	t.equal(_ids(empty.observe([old], 50, true)), [_OLD_ID])

	t.test("a second row stamped at the SAME instant as the newest is not swallowed")
	# A campaign stamps every row it writes in one transaction with one time —
	# measured in the database. A strict `created_at > cutoff` loses the second.
	var tie := FlockNotificationWatermark.new()
	var first := _note("t-1", "2026-09-12T22:00:00.123456")
	var twin := _note("t-2", "2026-09-12T22:00:00.123456")
	tie.observe([first], 50, true)
	t.equal(_ids(tie.observe([twin, first], 50, true)), ["t-2"])
	t.equal(_ids(tie.observe([twin, first], 50, true)), [], "and it is not announced twice")

	t.test("two rows in one second are two rows")
	var second := FlockNotificationWatermark.new()
	second.observe([_note("s-1", "2026-09-12T23:00:00.100000")], 50, true)
	t.equal(_ids(second.observe([_note("s-2", "2026-09-12T23:00:00.900000")], 50, true)), ["s-2"])

	t.test("a row whose created_at cannot be read is skipped, every time")
	var skipped := FlockNotificationWatermark.new()
	skipped.observe([old], 50, true)
	var broken := _note("x", "not a time")
	t.equal(_ids(skipped.observe([broken], 50, true)), [])
	t.equal(_ids(skipped.observe([broken], 50, true)), [], "a duplicate is worse than a miss")

	var x := _note("x", "2026-09-12T22:00:00.123456")
	var twin_y := _note("y", "2026-09-12T22:00:00.123456")
	var older_z := _note("z", "2026-09-12T21:00:00.000000")

	t.test("can_seed_from: a zero limit sees nothing; an empty or short page sees everything")
	t.check(not FlockNotificationWatermark.can_seed_from([], 0))
	t.check(FlockNotificationWatermark.can_seed_from([], 10), "an empty inbox legitimately seeds empty")
	t.check(FlockNotificationWatermark.can_seed_from([x], 10), "a page that came back short is complete")

	t.test("can_seed_from: a full page that is all one instant may cut that instant short")
	# Rows past a full page are no newer than its oldest, so when the oldest shares
	# the newest instant, a twin stamped at that instant may be the very next row.
	t.check(not FlockNotificationWatermark.can_seed_from([x], 1))
	t.check(not FlockNotificationWatermark.can_seed_from([x, twin_y], 2))
	t.check(FlockNotificationWatermark.can_seed_from([x, older_z], 2),
		"the page reaches an older instant, so the newest one is complete")

	t.test("can_seed_from: rows with no readable timestamp cannot anchor a cutoff")
	t.check(not FlockNotificationWatermark.can_seed_from([_note("u", "not a time")], 10))


	t.test("a read filled by new rows announces them without moving past rows it never saw")
	# A burst larger than one read: moving the cutoff to the newest row on the page
	# would put the rest of the burst behind it, never to be announced.
	var burst := FlockNotificationWatermark.new()
	var seed_row := _note("b-0", "2026-09-13T10:00:00.000000")
	burst.observe([seed_row], 50, true)
	var wave: Array = []
	for n in range(8, 0, -1):
		wave.append(_note("b-%d" % [n], "2026-09-13T10:00:0%d.000000" % [n]))
	t.equal(_ids(burst.observe(wave.slice(0, 3), 3, true)), ["b-6", "b-7", "b-8"])
	t.equal(burst.newest_created_at, "2026-09-13T10:00:00.000000", "the cutoff moved past b-1 to b-5")
	t.equal(_ids(burst.observe(wave + [seed_row], 50, true)), ["b-1", "b-2", "b-3", "b-4", "b-5"],
		"the rest of the burst arrives once a read reaches back, and nothing twice")
	t.equal(burst.newest_created_at, "2026-09-13T10:00:08.000000", "and that read moves the cutoff")
	t.equal(_ids(burst.observe(wave + [seed_row], 50, true)), [])
	t.check(burst._announced.is_empty(), "ids announced ahead of the cutoff are dropped once it passes them")

	t.test("a read that is not the newest rows announces, but never moves the cutoff")
	var filtered := FlockNotificationWatermark.new()
	filtered.observe([seed_row], 50, true)
	var unread := _note("f-2", "2026-09-13T11:00:00.000000")
	t.equal(_ids(filtered.observe([unread], 50, false)), ["f-2"])
	t.equal(filtered.newest_created_at, "2026-09-13T10:00:00.000000",
		"an unread-only page or a later page hides rows newer than the cutoff")
	var read_elsewhere := _note("f-1", "2026-09-13T10:30:00.000000")
	t.equal(_ids(filtered.observe([unread, read_elsewhere, seed_row], 50, true)), ["f-1"],
		"a row the filtered read could not show is still announced, and the filtered one is not repeated")

	t.test("a stale read from the cache that reaches the cutoff does not forget what was announced")
	# 15 new arrive; a live summary of 10 announces the newest 10 without reaching the
	# cutoff. Offline, a read served from the cache shows only rows from before the 15.
	# Back online, the same summary must not raise those 10 again.
	var stale := FlockNotificationWatermark.new()
	stale.observe([seed_row], 10, true)
	var arrived: Array = []
	for n in range(15, 0, -1):
		arrived.append(_note("s-%d" % [n], "2026-09-13T13:00:%02d.000000" % [n]))
	var summary := arrived.slice(0, 10)
	t.equal(_ids(stale.observe(summary, 10, true)).size(), 10, "the live summary announces the newest 10")
	t.equal(_ids(stale.observe([seed_row], 10, true)), [], "the cached read holds nothing new")
	t.equal(stale.newest_created_at, "2026-09-13T10:00:00.000000", "and the cutoff did not move")
	t.equal(_ids(stale.observe(summary, 10, true)), [], "back online, the same 10 are not raised again")
	t.equal(_ids(stale.observe(arrived + [seed_row], 50, true)), ["s-1", "s-2", "s-3", "s-4", "s-5"],
		"and a read that reaches back still announces the other 5")

	t.test("ids announced ahead of the cutoff are bounded, oldest dropped first")
	var capped := FlockNotificationWatermark.new()
	capped.observe([seed_row], 50, true)
	var flood: Array = []
	for n in FlockNotificationWatermark.MAX_ANNOUNCED + 5:
		flood.append(_note("c-%d" % [n], "2026-09-13T12:00:00.%06d" % [n]))
	capped.observe(flood, flood.size(), false)
	t.equal(capped._announced.size(), FlockNotificationWatermark.MAX_ANNOUNCED)
	t.equal(capped._announced[0], "c-5", "the oldest announcements are the ones that go")


func _watermark_persistence(t) -> void:
	t.section("N1 — FlockNotificationWatermark persistence")

	var mark := FlockNotificationWatermark.new()
	mark.observe([_note("t-1", "2026-09-12T22:00:00.123456"), _note("t-2", "2026-09-12T22:00:00.123456")], 50, true)

	t.test("a mark round-trips")
	var back := FlockNotificationWatermark.from_dict(_parse(JSON.stringify(mark.to_dict())))
	t.check(back.seeded)
	t.equal(back.newest_created_at, "2026-09-12T22:00:00.123456")
	t.equal(back._ids_at_newest.size(), 2)
	t.equal(_ids(back.observe([_note("t-1", "2026-09-12T22:00:00.123456")], 50, true)), [],
		"the round-tripped ties still count as seen")

	t.test("anything unusable reads as unseeded, never as a seeded mark with no cutoff")
	# Unseeded costs one silent seed. Seeded-with-no-cutoff would announce the
	# whole inbox, which is the failure this whole type exists to prevent.
	t.check(not FlockNotificationWatermark.from_dict(null).seeded)
	t.check(not FlockNotificationWatermark.from_dict("text").seeded)
	t.check(not FlockNotificationWatermark.from_dict({"seeded": true, "newest_created_at": _NEW_AT}).seeded,
		"no version")
	t.check(not FlockNotificationWatermark.from_dict(
		{"v": 99, "seeded": true, "newest_created_at": _NEW_AT}).seeded, "a future version")
	t.check(not FlockNotificationWatermark.from_dict(
		{"v": 1, "seeded": true, "newest_created_at": "garbage"}).seeded, "an unreadable cutoff")

	t.test("a seeded mark over an empty inbox stays seeded")
	# The counter-case to the one above: an empty cutoff is legitimate when the
	# inbox really was empty, and must not be mistaken for a corrupt one.
	t.check(FlockNotificationWatermark.from_dict({"v": 1, "seeded": true, "newest_created_at": ""}).seeded)

	t.test("ids announced ahead of the cutoff survive a round trip")
	var ahead := FlockNotificationWatermark.new()
	ahead.observe([_note("p-0", "2026-09-13T09:00:00.000000")], 50, true)
	ahead.observe([_note("p-1", "2026-09-13T09:30:00.000000")], 1, true)
	var relaunched := FlockNotificationWatermark.from_dict(_parse(JSON.stringify(ahead.to_dict())))
	t.equal(relaunched._announced, ["p-1"] as Array[String])
	t.equal(_ids(relaunched.observe([_note("p-1", "2026-09-13T09:30:00.000000")], 1, true)), [],
		"a relaunch would otherwise announce it again")


# ── Guards ───────────────────────────────────────────────────────────────────

func _guards(t) -> void:
	t.section("N1 — guards")

	var kit := _kit(t)
	var provider: FlockNotificationProvider = kit["provider"]

	t.test("page 0 and an empty page are refused locally")
	# Not style: measured, `page=0` and `limit=-1` answer a 500, and `limit=0`
	# answers an empty page beside a real total — indistinguishable from an empty
	# inbox at a call site.
	for call in [provider.get_inbox(false, 0), provider.get_inbox(false, 1, 0),
			provider.get_inbox(false, -3, 10)]:
		var result: FlockResult = await t.await_request(call)
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a negative summary limit is refused; zero is allowed")
	var negative: FlockResult = await t.await_request(provider.get_summary(-1))
	t.equal(negative.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("an empty or blank notification id is refused")
	for id in ["", "   "]:
		var result: FlockResult = await t.await_request(provider.mark_read(id))
		t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(kit["http"].calls.size(), 0, "nothing should have been sent")

	t.test("every call refuses a signed-out player without spending a request")
	var out := _kit(t, true, false, "")
	var signed_out: FlockNotificationProvider = out["provider"]
	for call in [signed_out.get_inbox(), signed_out.get_unread_count(), signed_out.get_summary(),
			signed_out.mark_read(_NEW_ID), signed_out.mark_all_read()]:
		var result: FlockResult = await t.await_request(call)
		t.equal(result.error_code(), FlockError.NOT_SIGNED_IN)
	t.equal(out["http"].calls.size(), 0, "a guaranteed 401 is not worth a round trip")

	t.test("a zero-row summary reaches the server")
	kit["http"].routes = _route_table()
	var zero: FlockResult = await t.await_request(provider.get_summary(0))
	t.check(zero.ok, zero.error_code())
	t.check(kit["http"].last_url.contains("limit=0"), kit["http"].last_url)


# ── Routing and the wire ─────────────────────────────────────────────────────

func _routing(t) -> void:
	t.section("N1 — routing")

	var kit := _kit(t, false)
	var http = kit["http"]
	http.routes = _route_table()
	var provider: FlockNotificationProvider = kit["provider"]

	t.test("each call reaches its own route")
	await t.await_request(provider.get_inbox())
	t.equal(http.calls[-1], INBOX)
	await t.await_request(provider.get_unread_count())
	t.equal(http.calls[-1], UNREAD)
	await t.await_request(provider.get_summary())
	t.equal(http.calls[-1], SUMMARY)
	await t.await_request(provider.mark_read(_OLD_ID))
	t.equal(http.calls[-1], MARK)
	await t.await_request(provider.mark_all_read())
	t.equal(http.calls[-1], READ_ALL)

	t.test("the inbox names its page size rather than leaving the server's 10")
	await t.await_request(provider.get_inbox())
	t.check(http.last_url.contains("page=1"), http.last_url)
	t.check(http.last_url.contains("limit=%d" % [FlockNotificationProvider.DEFAULT_PAGE_SIZE]), http.last_url)

	t.test("unread_only is omitted unless asked for, and sent as true when it is")
	t.check(not http.last_url.contains("unread_only"), http.last_url)
	await t.await_request(provider.get_inbox(true, 2, 10))
	t.check(http.last_url.contains("unread_only=true"), http.last_url)
	t.check(http.last_url.contains("page=2") and http.last_url.contains("limit=10"), http.last_url)

	t.test("the summary sends its limit")
	await t.await_request(provider.get_summary(3))
	t.check(http.last_url.contains("limit=3"), http.last_url)

	t.test("a notification id is percent-encoded into the path")
	# A malformed id must not address another route. Measured: the server answers
	# an unknown or malformed id with the same 404.
	http.routes = {MARK: [{"text": _enveloped(_ROW_OLD_READ)}]}
	await t.await_request(provider.mark_read("a/b c"))
	t.check(http.last_url.contains("/v1/notification/a%2Fb%20c/read"), http.last_url)

	t.test("both writes send an empty object body")
	t.equal(http.bodies[MARK], "{}")
	http.routes = _route_table()
	await t.await_request(provider.mark_all_read())
	t.equal(http.bodies[READ_ALL], "{}")


func _shadowing(t) -> void:
	t.section("N1 — route shadowing")

	t.test("the inbox route is a prefix of all four siblings")
	var bare: String = FlockEndpoints.get_endpoint("get_player_notifications")["path"]
	for key in ["get_player_unread_count", "get_player_notification_summary",
			"mark_player_notification_read", "mark_all_player_notifications_read"]:
		t.check(FlockEndpoints.get_endpoint(key)["path"].begins_with(bare), key + " no longer extends it")

	t.test("a general-first route table swallows the specific reads")
	# The counter-case for _route_table()'s order: registered first, the bare
	# route matches the summary and answers a page where a summary was asked for.
	var kit := _kit(t, false)
	var http = kit["http"]
	http.routes = {
		INBOX: [{"text": _inbox([_ROW_NEW], 1, 1, 50)}],
		SUMMARY: [{"text": _enveloped('{"unread_count":1,"items":[]}')}],
	}
	await t.await_request(kit["provider"].get_summary())
	t.equal(http.calls[-1], INBOX, "general-first means the summary matched the inbox route")

	t.test("and `/read` swallows `/read_all` the same way")
	http.routes = {
		MARK: [{"text": _enveloped(_ROW_OLD_READ)}],
		READ_ALL: [{"text": _READ_ALL_1}],
	}
	await t.await_request(kit["provider"].mark_all_read())
	t.equal(http.calls[-1], MARK)


func _decoding(t) -> void:
	t.section("N1 — decoding through the transport")

	var kit := _kit(t, false)
	var http = kit["http"]
	http.routes = _route_table()
	var provider: FlockNotificationProvider = kit["provider"]

	t.test("the inbox decodes from the root")
	var inbox: FlockResult = await t.await_request(provider.get_inbox())
	t.check(inbox.ok, inbox.error_code())
	t.check(inbox.value is FlockNotificationPage)
	t.equal(inbox.value.items.size(), 2, "an enveloped reading would parse an EMPTY page")
	t.equal(inbox.value.total, 2)

	t.test("the unread count unwraps to a plain int")
	var count: FlockResult = await t.await_request(provider.get_unread_count())
	t.check(count.ok, count.error_code())
	t.equal(typeof(count.value), TYPE_INT)
	t.equal(count.value, 2)

	t.test("the summary unwraps")
	var summary: FlockResult = await t.await_request(provider.get_summary())
	t.check(summary.ok, summary.error_code())
	t.check(summary.value is FlockNotificationSummary)
	t.equal(summary.value.unread_count, 2)
	t.equal(summary.value.items.size(), 1)

	t.test("marking one read answers the updated row")
	var marked: FlockResult = await t.await_request(provider.mark_read(_OLD_ID))
	t.check(marked.ok, marked.error_code())
	t.check(marked.value is FlockNotification)
	t.check(marked.value.is_read())

	t.test("marking all read answers how many changed, and a replay answers 0")
	http.routes = {READ_ALL: [{"text": _READ_ALL_1}, {"text": _READ_ALL_0}]}
	var first: FlockResult = await t.await_request(provider.mark_all_read())
	var again: FlockResult = await t.await_request(provider.mark_all_read())
	t.equal(first.value, 1)
	t.equal(again.value, 0)
	t.check(again.ok, "zero changed is a success — nothing was unread")

	t.test("an id this player does not own propagates the server's own code")
	http.routes = {MARK: [{"status": 404, "text": _NOT_FOUND}]}
	var missing: FlockResult = await t.await_request(provider.mark_read("01KZZZZZZZZZZZZZZZZZZZZZZZ"))
	t.check(not missing.ok)
	t.equal(missing.error_code(), "request.not_found")

	t.test("a payload that is not an object is reported as an SDK-side misread")
	http.routes = {UNREAD: [{"text": '{"error":{"code":null},"result":[1,2]}'}]}
	var wrong: FlockResult = await t.await_request(provider.get_unread_count())
	t.equal(wrong.error_code(), FlockError.INVALID_RESPONSE)


# ── Events ───────────────────────────────────────────────────────────────────

func _count_event(t) -> void:
	t.section("N1 — unread_count_changed")

	var kit := _kit(t, false)
	var http = kit["http"]
	var provider: FlockNotificationProvider = kit["provider"]
	var seen := _collect(kit["events"])

	t.test("a count the server reports is raised")
	http.routes = {UNREAD: [
		{"text": _unread(3)}, {"text": _unread(3)}, {"text": _unread(5)}]}
	await t.await_request(provider.get_unread_count())
	await t.settle()
	t.equal(seen["counts"], [3])

	t.test("an unchanged count is silent, a changed one is not")
	await t.await_request(provider.get_unread_count())
	await t.await_request(provider.get_unread_count())
	await t.settle()
	t.equal(seen["counts"], [3, 5])

	t.test("mark-all reports 0, once")
	http.routes = {READ_ALL: [{"text": _READ_ALL_1}]}
	await t.await_request(provider.mark_all_read())
	await t.await_request(provider.mark_all_read())
	await t.settle()
	t.equal(seen["counts"], [3, 5, 0])

	t.test("the summary reports its count too")
	http.routes = {SUMMARY: [{"text": _enveloped('{"unread_count":4,"items":[]}')}]}
	await t.await_request(provider.get_summary())
	await t.settle()
	t.equal(seen["counts"], [3, 5, 0, 4])

	t.test("marking one read reports nothing — the server sends no new total")
	http.routes = {MARK: [{"text": _enveloped(_ROW_OLD_READ)}]}
	await t.await_request(provider.mark_read(_OLD_ID))
	await t.settle()
	t.equal(seen["counts"], [3, 5, 0, 4])

	t.test("a second player whose count equals the first's is still told")
	# The edge must be per player. Without that, player B signing in on a shared
	# device with the same 4 unread would see a badge that never updates.
	_sign_in(kit["session"], OTHER_PLAYER)
	kit["events"]._raise(kit["events"].signed_in, [FlockAuthInfo.make(OTHER_PLAYER, "email")])
	await t.settle()
	http.routes = {SUMMARY: [{"text": _enveloped('{"unread_count":4,"items":[]}')}]}
	await t.await_request(provider.get_summary())
	await t.settle()
	t.equal(seen["counts"], [3, 5, 0, 4, 4])

	t.test("a count that lands after the player changed is dropped")
	http.routes = {UNREAD: [{"text": _unread(9)}]}
	var pending := provider.get_unread_count()
	_sign_in(kit["session"], PLAYER)
	await t.await_request(pending)
	await t.settle()
	t.equal(seen["counts"], [3, 5, 0, 4, 4], "a reply for the previous player must not reach this one's badge")


func _received_event(t) -> void:
	t.section("N1 — notification_received")

	var kit := _kit(t)
	var http = kit["http"]
	var provider: FlockNotificationProvider = kit["provider"]
	var seen := _collect(kit["events"])

	var newer := _row("n-3", "2026-09-12T19:40:00.000001")
	var newest := _row("n-4", "2026-09-12T19:41:00.000001")

	t.test("the player's first read is silent")
	http.routes = {INBOX: [
		{"text": _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)},
		{"text": _inbox([_json(newer), _ROW_NEW, _ROW_OLD_READ], 3, 1, 50)},
		{"text": _inbox([_json(newer), _ROW_NEW, _ROW_OLD_READ], 3, 1, 50)},
		{"text": _inbox([_json(_row("n-5", "2026-09-12T19:42:00.000001")), _json(newest),
			_json(newer)], 5, 1, 50)},
	]}
	await t.await_request(provider.get_inbox())
	await t.settle()
	t.equal(seen["received"], [], "an inbox that already holds mail must not arrive as a burst")

	t.test("a new notification is raised once, carrying the model")
	await t.await_request(provider.get_inbox())
	await t.settle()
	t.equal(seen["received"], ["n-3"])
	t.check(seen["models"][0] is FlockNotification)
	await t.await_request(provider.get_inbox())
	await t.settle()
	t.equal(seen["received"], ["n-3"], "the same page again raises nothing")

	t.test("several at once arrive oldest first")
	await t.await_request(provider.get_inbox())
	await t.settle()
	t.equal(seen["received"], ["n-3", "n-4", "n-5"], "the page is newest first; handlers get creation order")

	t.test("the summary surfaces arrivals too")
	http.routes = {SUMMARY: [{"text": _enveloped('{"unread_count":1,"items":[%s]}'
		% [_json(_row("n-6", "2026-09-12T19:43:00.000001"))])}]}
	await t.await_request(provider.get_summary())
	await t.settle()
	t.equal(seen["received"], ["n-3", "n-4", "n-5", "n-6"])

	t.test("the event is raised before the call completes")
	# So a handler repainting a badge sees the same state the caller acts on next.
	http.routes = {INBOX: [{"text": _inbox([_json(_row("n-7", "2026-09-12T19:44:00.000001"))], 1, 1, 50)}]}
	var order: Array = []
	kit["events"].notification_received.connect(func(_n) -> void: order.append("event"), CONNECT_ONE_SHOT)
	var request := provider.get_inbox()
	request.completed.connect(func(_r) -> void: order.append("completed"), CONNECT_ONE_SHOT)
	await t.await_request(request)
	await t.settle()
	t.equal(order, ["event", "completed"])

	t.test("an arrival that lands after the player changed is not announced")
	# Added after a deliberate break came back green: removing the player check
	# from _announce changed no result, because nothing sent a reply across a
	# switch. A reply for the previous player must reach neither the next
	# player's handlers nor a watermark on their behalf.
	http.routes = {INBOX: [{"text": _inbox([_json(_row("n-8", "2026-09-12T19:45:00.000001"))], 1, 1, 50)}]}
	var before_switch: int = seen["received"].size()
	var late := provider.get_inbox()
	_sign_in(kit["session"], "01M0LATEREPLYPLAYER0000000")
	await t.await_request(late)
	await t.settle()
	t.equal(seen["received"].size(), before_switch,
		"the late reply was announced: %s" % [seen["received"].slice(before_switch)])


func _seeding(t) -> void:
	t.section("N1 — only a read that can see the newest rows may seed")

	var history := _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)

	t.test("an empty unread-only page first, then the full inbox: no history burst")
	# The defect both reference engines carry, driven through the provider. A
	# player who has read everything opens an "unread" view first; the SDK seeds
	# there with no cutoff; opening the full inbox then announces every row they
	# have ever had.
	var kit := _kit(t)
	var seen := _collect(kit["events"])
	kit["http"].routes = {INBOX: [{"text": _inbox([], 0, 1, 50)}, {"text": history}]}
	await t.await_request(kit["provider"].get_inbox(true))
	await t.await_request(kit["provider"].get_inbox())
	await t.settle()
	t.equal(seen["received"], [])

	t.test("page two first, then page one: no history burst")
	var paged := _kit(t, true, false, OTHER_PLAYER)
	var paged_seen := _collect(paged["events"])
	paged["http"].routes = {INBOX: [{"text": _inbox([_ROW_OLD_READ], 2, 2, 1)}, {"text": history}]}
	await t.await_request(paged["provider"].get_inbox(false, 2, 1))
	await t.await_request(paged["provider"].get_inbox())
	await t.settle()
	t.equal(paged_seen["received"], [])

	t.test("an empty summary first, then the summary with rows: no history burst")
	var third := _kit(t, false, false, "01M0THIRDPLAYER00000000000")
	var third_seen := _collect(third["events"])
	third["http"].routes = {SUMMARY: [
		{"text": _enveloped('{"unread_count":1,"items":[]}')},
		{"text": _enveloped('{"unread_count":1,"items":[%s]}' % [_ROW_NEW])},
	]}
	await t.await_request(third["provider"].get_summary(0))
	await t.await_request(third["provider"].get_summary())
	await t.settle()
	t.equal(third_seen["received"], [])

	t.test("a one-row summary of a shared instant, then the full inbox: the twin is not announced")
	# A campaign stamps its rows with one time. A first read that shows only one
	# of them cannot know whether more share that instant, so it must not seed —
	# or the next full read announces the twin as new, though it was already waiting.
	var tie := _kit(t, false, false, "01M0TIEPLAYER0000000000000")
	var tie_seen := _collect(tie["events"])
	var stamp := "2026-09-12T22:00:00.123456"
	tie["http"].routes = {
		SUMMARY: [{"text": _enveloped('{"unread_count":2,"items":[%s]}' % [_json(_row("c-1", stamp))])}],
		INBOX: [{"text": _inbox([_json(_row("c-1", stamp)), _json(_row("c-2", stamp))], 2, 1, 50)}],
	}
	await t.await_request(tie["provider"].get_summary(1))
	await t.await_request(tie["provider"].get_inbox())
	await t.settle()
	t.equal(tie_seen["received"], [])


# ── State ────────────────────────────────────────────────────────────────────

func _bursts(t) -> void:
	t.section("N1 — a burst larger than one read is announced whole")

	var kit := _kit(t, false)
	var provider: FlockNotificationProvider = kit["provider"]
	var seen := _collect(kit["events"])
	var r0 := _json(_row("r-0", "2026-09-13T13:00:00.000000"))
	var r1 := _json(_row("r-1", "2026-09-13T13:00:01.000000"))
	var r2 := _json(_row("r-2", "2026-09-13T13:00:02.000000"))
	var r3 := _json(_row("r-3", "2026-09-13T13:00:03.000000"))
	kit["http"].routes = {
		SUMMARY: [
			{"text": _enveloped('{"unread_count":1,"items":[%s]}' % [r0])},
			{"text": _enveloped('{"unread_count":4,"items":[%s,%s]}' % [r3, r2])},
		],
		INBOX: [{"text": _inbox([r3, r2, r1, r0], 4, 1, 50)}],
	}

	t.test("a summary smaller than the burst announces what it shows")
	await t.await_request(provider.get_summary())
	await t.await_request(provider.get_summary(2))
	await t.settle()
	t.equal(seen["received"], ["r-2", "r-3"])

	t.test("and the inbox read that reaches back announces the rest, and nothing twice")
	await t.await_request(provider.get_inbox())
	await t.settle()
	t.equal(seen["received"], ["r-2", "r-3", "r-1"])


func _state(t) -> void:
	t.section("N1 — the seen-watermark is state")

	var history := _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)
	var arrival := _row("arrived", "2026-09-12T19:50:00.000000")
	var with_arrival := _inbox([_json(arrival), _ROW_NEW, _ROW_OLD_READ], 3, 1, 50)

	var kit := _kit(t)
	var provider: FlockNotificationProvider = kit["provider"]
	kit["http"].routes = {INBOX: [{"text": history}]}
	await t.await_request(provider.get_inbox())
	var store := FlockSnapshotStore.new(ROOT)

	t.test("it is written under the state scope, per player")
	t.check(store.read(provider._state_scope(PLAYER), "seen_watermark").found)
	t.check(provider._state_scope(PLAYER).begins_with(FlockSnapshotStore.STATE_SCOPE + "/"))
	t.check(provider._state_scope(PLAYER).ends_with("/" + PLAYER))

	t.test("clear_cache leaves it alone")
	provider.clear_cache()
	t.check(store.read(provider._state_scope(PLAYER), "seen_watermark").found)

	t.test("it survives a build shipping a new game version")
	# The X11 class, notification half. Both reference engines keep this under the
	# version, where the pruner deletes it — and the next launch re-seeds silently,
	# swallowing whatever arrived in between. Proved with the real pruner.
	store.prune_other_versions("gv-2")
	t.check(not store.read(provider._cache_scope(PLAYER), "inbox:p1:l50:u0").found,
		"the control: the old version's CACHE really was pruned")
	var next := _kit(t, true, false, PLAYER, "gv-2")
	var next_seen := _collect(next["events"])
	next["http"].routes = {INBOX: [{"text": with_arrival}]}
	await t.await_request(next["provider"].get_inbox())
	await t.settle()
	t.equal(next_seen["received"], ["arrived"],
		"a re-seed would announce nothing here; a lost cutoff would announce all three")

	t.test("a fresh provider — a relaunch — does not re-announce what was surfaced")
	var relaunch := _kit(t, true, false, PLAYER, "gv-2")
	var relaunch_seen := _collect(relaunch["events"])
	relaunch["http"].routes = {INBOX: [{"text": with_arrival}]}
	await t.await_request(relaunch["provider"].get_inbox())
	await t.settle()
	t.equal(relaunch_seen["received"], [])

	t.test("one player's cutoff is never applied to another's inbox")
	# Player B's first read seeds B, silently — A's watermark neither suppresses
	# B's mail nor makes it a burst.
	#
	# A player id used by no other section, on purpose: the store root is shared,
	# and OTHER_PLAYER's own watermark is already on disk from the seeding section.
	# Reusing it made this read against B's real cutoff and pass or fail for a
	# reason unrelated to what it claims.
	_sign_in(relaunch["session"], "01M0STATEPLAYERB0000000000")
	relaunch["http"].routes = {INBOX: [
		{"text": _inbox([_json(_row("b-1", "2026-09-12T18:00:00.000000"))], 1, 1, 50)},
		{"text": _inbox([_json(_row("b-2", "2026-09-12T18:30:00.000000")),
			_json(_row("b-1", "2026-09-12T18:00:00.000000"))], 2, 1, 50)},
	]}
	await t.await_request(relaunch["provider"].get_inbox())
	await t.await_request(relaunch["provider"].get_inbox())
	await t.settle()
	t.equal(relaunch_seen["received"], ["b-2"],
		"b-2 is older than A's cutoff and must still be announced for B")


# ── Caching ──────────────────────────────────────────────────────────────────

func _caching(t) -> void:
	t.section("N1 — reads cache per player, writes never do")

	var history := _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)
	var kit := _kit(t)
	var provider: FlockNotificationProvider = kit["provider"]
	kit["http"].routes = _route_table()
	await t.await_request(provider.get_inbox())
	await t.await_request(provider.get_unread_count())
	await t.await_request(provider.get_summary())
	var store := FlockSnapshotStore.new(ROOT)
	var scope := provider._cache_scope(PLAYER)

	t.test("the cache scope names the version and the player")
	t.equal(scope, "gv-1/notification/" + PLAYER)
	t.check(store.read(scope, "inbox:p1:l50:u0").found)
	t.check(store.read(scope, "unread_count").found)
	t.check(store.read(scope, "summary:l10").found)

	t.test("while unreachable, a fresh provider serves this player's inbox without calling")
	var offline := _kit(t, true, true, PLAYER)
	var served: FlockResult = await t.await_request(offline["provider"].get_inbox())
	t.check(served.ok, "a notifications screen should show the last-known list on a plane")
	t.equal(served.value.items.size(), 2)
	t.equal(offline["http"].calls.size(), 0)

	t.test("and never serves one player's inbox to another")
	var stranger := _kit(t, true, true, OTHER_PLAYER)
	var refused: FlockResult = await t.await_request(stranger["provider"].get_inbox())
	t.check(not refused.ok, "another player's cached mail must not be served")

	t.test("writes are never served from cache or queued: they reach the transport and fail")
	var writes := _kit(t, true, true, PLAYER)
	writes["http"].routes = {MARK: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}],
		READ_ALL: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var mark: FlockResult = await t.await_request(writes["provider"].mark_read(_OLD_ID))
	t.equal(mark.error_code(), FlockError.NETWORK_UNREACHABLE)
	var all: FlockResult = await t.await_request(writes["provider"].mark_all_read())
	t.equal(all.error_code(), FlockError.NETWORK_UNREACHABLE)
	t.check(writes["http"].calls.size() >= 2, "both writes were attempted rather than answered locally")

	t.test("and nothing replays them when the connection or the player comes back")
	# Attempting a write before queueing it would pass the check above; replaying
	# it later is what a queue does, and it is triggered by exactly these two.
	writes["http"].routes = {MARK: [{"text": _enveloped(_ROW_OLD_READ)}], READ_ALL: [{"text": _READ_ALL_0}]}
	var attempts: int = writes["http"].calls.size()
	writes["events"]._raise(writes["events"].offline_changed, [false])
	writes["events"]._raise(writes["events"].signed_in, [FlockAuthInfo.make(PLAYER, "email")])
	await t.settle()
	await t.wait(0.2)
	t.equal(writes["http"].calls.size(), attempts,
		"a read receipt was replayed — it would mark mail the player never saw")

	t.test("clear_cache drops only the signed-in player's cache")
	var other := _kit(t, true, false, OTHER_PLAYER)
	other["http"].routes = {INBOX: [{"text": history}]}
	await t.await_request(other["provider"].get_inbox())
	var other_scope: String = other["provider"]._cache_scope(OTHER_PLAYER)
	t.check(store.read(other_scope, "inbox:p1:l50:u0").found, "the other player's cache exists first")
	provider.clear_cache()
	t.check(not store.read(scope, "inbox:p1:l50:u0").found, "this player's cache is gone")
	t.check(store.read(other_scope, "inbox:p1:l50:u0").found, "another player's is untouched")
	t.check(store.read(provider._state_scope(PLAYER), "seen_watermark").found, "and the watermark stays")

	t.test("signed out, clear_cache touches nothing")
	var nobody := _kit(t, true, false, "")
	nobody["provider"].clear_cache()
	t.check(store.read(other_scope, "inbox:p1:l50:u0").found)

	t.test("signing out drops the departing player's cache, and keeps the watermark")
	# `signed_out` is delivered after the session is cleared, so the player to
	# clear for has to be remembered rather than read — which is what this proves.
	await t.await_request(provider.get_inbox())
	t.check(store.read(scope, "inbox:p1:l50:u0").found, "cached again before signing out")
	kit["session"].clear()
	kit["events"]._raise(kit["events"].signed_out)
	await t.settle()
	t.check(not store.read(scope, "inbox:p1:l50:u0").found, "the departing player's inbox is gone")
	t.check(store.read(other_scope, "inbox:p1:l50:u0").found, "no one else's")
	t.check(store.read(provider._state_scope(PLAYER), "seen_watermark").found, "the watermark stays")


## A mark the game cancelled while its player's token was renewed is not sent again.
func _cancelled_while_renewed(t) -> void:
	t.section("N1 — a mark cancelled while its token is renewed is not sent again")

	const EXPIRED := '{"detail":{"code":"player.expired_token","message":"Token expired"}}'
	var marks := [
		{"label": "marking one read", "route": MARK, "answer": _enveloped(_ROW_OLD_READ),
			"run": func(p: FlockNotificationProvider) -> FlockRequest: return p.mark_read(_OLD_ID)},
		{"label": "marking every one read", "route": READ_ALL, "answer": _READ_ALL_1,
			"run": func(p: FlockNotificationProvider) -> FlockRequest: return p.mark_all_read()},
	]
	for mark in marks:
		for cancelled in [true, false]:
			t.test("%s %s while its renewal is held is %s" % [mark["label"],
				["not cancelled", "cancelled"][int(cancelled)],
				["sent again once", "not sent again"][int(cancelled)]])
			var kit := _kit(t, false)
			var http = kit["http"]
			http.routes = _route_table()
			http.routes[mark["route"]] = [{"status": 401, "text": EXPIRED}, {"text": mark["answer"]}]
			http.routes[REFRESH] = [{"held": true,
				"text": '{"player_id":"%s","access_token":"access-2","refresh_token":"refresh-2"}' % [PLAYER]}]
			var marking: FlockRequest = mark["run"].call(kit["provider"])
			for _frame in 20:
				if http.count(REFRESH) > 0:
					break
				await t.settle()
			t.equal(http.count(REFRESH), 1, "the precondition: the renewal is on its way")
			if cancelled:
				marking.cancel()
			http.release()
			var answered: FlockResult = await t.await_request(marking)
			for _frame in 3:
				await t.settle()
			t.equal(http.count(mark["route"]), 1 if cancelled else 2,
				"nothing is sent for a call the game was told was cancelled")
			t.check(answered.ok != cancelled, answered.error_code() if not answered.ok else "ok")


func _write_invalidation(t) -> void:
	t.section("N1 — marking read drops the counts it made wrong")

	var player := "01M0WRITEPLAYER00000000000"
	var kit := _kit(t, true, false, player)
	var provider: FlockNotificationProvider = kit["provider"]
	var store := FlockSnapshotStore.new(ROOT)
	var scope := provider._cache_scope(player)
	kit["http"].routes = {
		SUMMARY: [{"text": _enveloped('{"unread_count":5,"items":[%s]}' % [_ROW_NEW])}],
		UNREAD: [{"text": _unread(5)}],
		READ_ALL: [{"text": _READ_ALL_1}],
		MARK: [{"text": _enveloped(_ROW_OLD_READ)}],
		INBOX: [{"text": _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)}],
	}

	t.test("marking one read drops the cached count and summary, and keeps the pages")
	await t.await_request(provider.get_inbox())
	await t.await_request(provider.get_unread_count())
	await t.await_request(provider.get_summary())
	await t.await_request(provider.mark_read(_OLD_ID))
	t.check(not store.read(scope, "unread_count").found, "a cached 5 now overstates what is unread")
	t.check(not store.read(scope, "summary:l10").found, "and so does the summary's")
	t.check(store.read(scope, "inbox:p1:l50:u0").found, "a page with a stale read flag is kept")

	t.test("marking everything read caches a count of 0")
	await t.await_request(provider.get_unread_count())
	await t.await_request(provider.get_summary())
	await t.await_request(provider.mark_all_read())
	var cached := store.read(scope, "unread_count")
	t.check(cached.found, "the one count mark-all knows for certain is kept")
	t.equal(int((cached.data as Dictionary).get("count", -1)) if cached.found else -1, 0)
	t.check(not store.read(scope, "summary:l10").found)

	t.test("so an offline read afterwards answers 0, and raises nothing")
	# The defect this fixes: the old snapshot said 5, and an edge moving from 0 to 5
	# would have repainted a badge the server had already cleared.
	var offline := _kit(t, true, true, player)
	var offline_seen := _collect(offline["events"])
	var count: FlockResult = await t.await_request(offline["provider"].get_unread_count())
	await t.settle()
	t.check(count.ok, count.error_code())
	t.equal(count.value, 0)
	t.equal(offline_seen["counts"], [])
	var summary: FlockResult = await t.await_request(offline["provider"].get_summary())
	t.check(not summary.ok, "a dropped summary is honestly unavailable offline, rather than stale")


	t.test("a count read a write overtakes is answered, but neither raised nor cached")
	# Sent before mark_all_read and answered after it, its 5 predates the write.
	# Raising it would repaint a badge the player just cleared; caching it would
	# serve that 5 offline; joining it would hand the 5 to a call made afterwards.
	var racer := "01M0RACEPLAYER000000000000"
	var race := _kit(t, true, false, racer)
	var race_seen := _collect(race["events"])
	var race_scope: String = race["provider"]._cache_scope(racer)
	race["http"].routes = {
		UNREAD: [{"text": _unread(5), "held": true}, {"text": _unread(0)}],
		READ_ALL: [{"text": _READ_ALL_1}],
	}
	var overtaken: FlockRequest = race["provider"].get_unread_count()
	await t.settle()
	await t.await_request(race["provider"].mark_all_read())
	var after: FlockRequest = race["provider"].get_unread_count()
	race["http"].release()
	var stale: FlockResult = await t.await_request(overtaken)
	var current: FlockResult = await t.await_request(after)
	await t.settle()
	t.equal(stale.value if stale.ok else -1, 5, "the caller still gets the answer it asked for")
	t.equal(current.value if current.ok else -1, 0, "a call made after the write joined the read it overtook")
	t.equal(race_seen["counts"], [0], "the overtaken 5 was raised over the write's 0")
	var left := store.read(race_scope, "unread_count")
	t.check(not left.found or int((left.data as Dictionary).get("count", -1)) != 5,
		"the overtaken 5 was cached, so an offline read would serve it")


func _live_counts(t) -> void:
	t.section("N1 — a count from the offline cache is returned, not raised")

	var player := "01M0LIVEPLAYER000000000000"
	var online := _kit(t, true, false, player)
	online["http"].routes = {
		SUMMARY: [{"text": _enveloped('{"unread_count":7,"items":[]}')}],
		UNREAD: [{"text": _unread(7)}],
	}
	await t.await_request(online["provider"].get_unread_count())
	await t.await_request(online["provider"].get_summary())

	t.test("a relaunch while unreachable answers the cached count without raising it")
	var offline := _kit(t, true, true, player)
	var seen := _collect(offline["events"])
	var count: FlockResult = await t.await_request(offline["provider"].get_unread_count())
	var summary: FlockResult = await t.await_request(offline["provider"].get_summary())
	await t.settle()
	t.check(count.ok and summary.ok, "both are still answered from the cache")
	t.equal(count.value, 7)
	t.equal(summary.value.unread_count if summary.ok else -1, 7)
	t.equal(seen["counts"], [], "an old count must not repaint a badge as if the server had just sent it")

	t.test("the same read answered by the server is raised — the counter-case")
	var fresh := _kit(t, true, false, player)
	var fresh_seen := _collect(fresh["events"])
	fresh["http"].routes = {UNREAD: [{"text": _unread(7)}]}
	await t.await_request(fresh["provider"].get_unread_count())
	await t.settle()
	t.equal(fresh_seen["counts"], [7])

	t.test("a failed attempt that falls back to the cache is not raised either")
	var fallback := _kit(t, true, false, player)
	var fallback_seen := _collect(fallback["events"])
	fallback["http"].routes = {UNREAD: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}
	var fell: FlockResult = await t.await_request(fallback["provider"].get_unread_count())
	await t.settle()
	t.check(fell.ok, "served from the cache after the attempt failed")
	t.equal(fallback_seen["counts"], [])


func _unreadable_counts(t) -> void:
	t.section("N1 — an answer missing its count is refused, never read as 0")

	var player := "01M0UNREADABLE000000000000"
	var kit := _kit(t, true, false, player)
	var provider: FlockNotificationProvider = kit["provider"]
	var seen := _collect(kit["events"])
	var store := FlockSnapshotStore.new(ROOT)
	var scope := provider._cache_scope(player)
	kit["http"].routes = {
		SUMMARY: [{"text": _enveloped('{"items":[]}')}],
		UNREAD: [{"text": _enveloped('{"total":3}')}],
		READ_ALL: [{"text": _enveloped('{}')}],
	}

	t.test("a count response with no count fails as invalid_response, and raises nothing")
	var count: FlockResult = await t.await_request(provider.get_unread_count())
	await t.settle()
	t.equal(count.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(seen["counts"], [], "a badge would have been cleared by an answer that never said 0")
	t.check(not store.read(scope, "unread_count").found, "and the unreadable answer is not kept for offline use")

	t.test("so does a summary with no unread_count")
	var summary: FlockResult = await t.await_request(provider.get_summary())
	await t.settle()
	t.equal(summary.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(seen["counts"], [])
	t.check(not store.read(scope, "summary:l10").found)

	t.test("a fraction, a negative, a string or a null is not a count")
	t.equal(FlockEnvelope.count_in({"count": 2.5}, "count"), -1)
	t.equal(FlockEnvelope.count_in({"count": -1}, "count"), -1)
	t.equal(FlockEnvelope.count_in({"count": "3"}, "count"), -1)
	t.equal(FlockEnvelope.count_in({"count": null}, "count"), -1)
	t.equal(FlockEnvelope.count_in({"count": 3.0}, "count"), 3, "the control: a JSON integer arrives as a float")
	t.equal(FlockEnvelope.count_in({"count": 0}, "count"), 0, "and 0 is a real count")

	t.test("mark_all_read with no updated count still clears the badge, and reports the answer as unreadable")
	# A success means the server marked everything, whatever the body says, so the 0
	# it proves is still raised; only the number the body failed to carry is refused.
	var marked: FlockResult = await t.await_request(provider.mark_all_read())
	await t.settle()
	t.equal(marked.error_code(), FlockError.INVALID_RESPONSE)
	t.equal(seen["counts"], [0])


func _session_end(t) -> void:
	t.section("N1 — a session that ends takes its player's cache with it")

	var store := FlockSnapshotStore.new(ROOT)

	t.test("a read that lands after sign-out does not put the inbox back")
	# The cache writes a successful read through before the provider sees it, so a
	# read started before sign-out and answered after would restore the departed
	# player's mail to disk. The handler runs here BEFORE the reply lands, which
	# is the order that loses.
	var gone := "01M0LATESIGNOUT00000000000"
	var late := _kit(t, true, false, gone)
	var late_scope: String = late["provider"]._cache_scope(gone)
	late["http"].routes = {INBOX: [{"text": _inbox([_ROW_NEW], 1, 1, 50)}]}
	var pending: FlockRequest = late["provider"].get_inbox()
	late["session"].clear()
	late["provider"]._on_session_ended()
	var answered: FlockResult = await t.await_request(pending)
	t.check(answered.ok, "the caller still gets the answer it asked for")
	t.check(not store.read(late_scope, "inbox:p1:l50:u0").found,
		"the departed player's inbox was written back to disk")

	t.test("an expired session drops the cache exactly as a sign-out does")
	var expiring_player := "01M0EXPIRINGPLAYER00000000"
	var expiring := _kit(t, true, false, expiring_player)
	var expiring_scope: String = expiring["provider"]._cache_scope(expiring_player)
	var seen := _collect(expiring["events"])
	expiring["http"].routes = {
		UNREAD: [{"text": _unread(3)}],
		INBOX: [{"text": _inbox([_ROW_NEW], 1, 1, 50)}],
	}
	await t.await_request(expiring["provider"].get_inbox())
	await t.await_request(expiring["provider"].get_unread_count())
	await t.settle()
	t.check(store.read(expiring_scope, "inbox:p1:l50:u0").found, "cached first")
	expiring["session"].clear()
	expiring["events"]._raise(expiring["events"].sign_in_expired)
	await t.settle()
	t.check(not store.read(expiring_scope, "inbox:p1:l50:u0").found,
		"an expired session raises no signed_out, and must still take the inbox with it")
	t.check(store.read(expiring["provider"]._state_scope(expiring_player), "seen_watermark").found,
		"the watermark stays")

	t.test("and the same player signing straight back in is told their count again")
	_sign_in(expiring["session"], expiring_player)
	await t.await_request(expiring["provider"].get_unread_count())
	await t.settle()
	t.equal(seen["counts"], [3, 3], "a badge the game hid on expiry would otherwise never repaint")


	t.test("a session restored after this provider was built still takes its cache on sign-out")
	# The player is learned from `signed_in` and `sign_in_restored`, never as a
	# side effect of a read, so a restore that raises no `signed_in` must be heard.
	var restoring := "01M0RESTOREDPLAYER00000000"
	var restored := _kit(t, true, false, "")
	var restored_scope: String = restored["provider"]._cache_scope(restoring)
	restored["http"].routes = {INBOX: [{"text": _inbox([_ROW_NEW], 1, 1, 50)}]}
	_sign_in(restored["session"], restoring)
	restored["events"]._raise(restored["events"].sign_in_restored, [true])
	await t.settle()
	await t.await_request(restored["provider"].get_inbox())
	t.check(store.read(restored_scope, "inbox:p1:l50:u0").found, "cached first")
	restored["session"].clear()
	restored["events"]._raise(restored["events"].signed_out)
	await t.settle()
	t.check(not store.read(restored_scope, "inbox:p1:l50:u0").found,
		"a restored player's inbox stayed on disk after they signed out")


func _in_flight(t) -> void:
	t.section("N1 — in-flight coalescing")

	var kit := _kit(t, false)
	var http = kit["http"]
	var provider: FlockNotificationProvider = kit["provider"]
	var seen := _collect(kit["events"])
	http.routes = {INBOX: [
		{"text": _inbox([_ROW_NEW], 1, 1, 50)},
		{"text": _inbox([_json(_row("n-9", "2026-09-12T20:00:00.000000")), _ROW_NEW], 2, 1, 50)},
	]}
	await t.await_request(provider.get_inbox())
	http.calls.clear()

	t.test("two callers on the same frame share one exchange, and one event")
	var first := provider.get_inbox()
	var second := provider.get_inbox()
	await t.await_request(first)
	await t.await_request(second)
	await t.settle()
	t.equal(http.calls.size(), 1, "two callers, one request")
	t.equal(seen["received"], ["n-9"], "the arrival is announced once, not per caller")

	t.test("different pages are different reads")
	http.calls.clear()
	var p1 := provider.get_inbox(false, 1, 10)
	var p2 := provider.get_inbox(false, 2, 10)
	await t.await_request(p1)
	await t.await_request(p2)
	t.equal(http.calls.size(), 2)

	t.test("writes are never coalesced")
	http.routes = {READ_ALL: [{"text": _READ_ALL_0}]}
	http.calls.clear()
	var w1 := provider.mark_all_read()
	var w2 := provider.mark_all_read()
	await t.await_request(w1)
	await t.await_request(w2)
	t.equal(http.calls.size(), 2)


# ── Hints and wiring ─────────────────────────────────────────────────────────

func _hints(t) -> void:
	t.section("N1 — error hints")

	t.test("the generic not-found code has a hint")
	t.check(FlockErrorHints.has_hint("request.not_found"))

	t.test("it names this SDK's surface and no other engine's")
	var hint := FlockErrorHints.for_code("request.not_found")
	t.check(hint.contains("Flock.notifications"), hint)
	for foreign in ["Unity", "Unreal", "MonoBehaviour", "Blueprint", "UPROPERTY"]:
		t.check(not hint.contains(foreign), "hint text mentions " + foreign)


func _client_wiring(t) -> void:
	t.section("N1 — FlockClient -> Flock.notifications")

	var client = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)

	t.test("notifications is null before initialize")
	t.equal(client.notifications, null)

	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	config.persist_sign_in = false
	config.offline_cache_enabled = false
	t.check(client.initialize(config).ok)

	t.test("initialize builds the notification provider")
	t.check(client.notifications is FlockNotificationProvider)

	t.test("it shares the client's transport, session, events and cache")
	t.check(client.notifications._http == client._http)
	t.check(client.notifications._session == client._session)
	t.check(client.notifications._events == client.events)
	t.check(client.notifications._cache == client._cache)

	t.test("it listens for sign-in and sign-out on the client's hub")
	var targets: Array = []
	for connection in client.events.signed_out.get_connections():
		targets.append(connection["callable"].get_object())
	t.check(client.notifications in targets, "sign-out would leave the departing player's inbox on disk")
	var expiry_targets: Array = []
	for connection in client.events.sign_in_expired.get_connections():
		expiry_targets.append(connection["callable"].get_object())
	t.check(client.notifications in expiry_targets, "an expired session would leave the inbox on disk")

	client.free()


# ── Helpers ──────────────────────────────────────────────────────────────────

## Specific routes FIRST: the bare inbox route is a prefix of every sibling, and
## `/read` is a prefix of `/read_all`.
func _route_table() -> Dictionary:
	return {
		SUMMARY: [{"text": _enveloped('{"unread_count":2,"items":[%s]}' % [_ROW_NEW])}],
		UNREAD: [{"text": _UNREAD_2}],
		READ_ALL: [{"text": _READ_ALL_1}],
		MARK: [{"text": _enveloped(_ROW_OLD_READ)}],
		INBOX: [{"text": _inbox([_ROW_NEW, _ROW_OLD_READ], 2, 1, 50)}],
	}


## The live row's shape with a different id and timestamps.
func _row(id: String, created_at: String, read_at: Variant = null, campaign_id: Variant = null) -> Dictionary:
	var row: Dictionary = _parse(_ROW_NEW)
	row["id"] = id
	row["created_at"] = created_at
	row["updated_at"] = created_at
	row["read_at"] = read_at
	row["campaign_id"] = campaign_id
	return row


func _note(id: String, created_at: String) -> FlockNotification:
	return FlockNotification.from_dict(_row(id, created_at))


func _json(row: Dictionary) -> String:
	return JSON.stringify(row)


## The list route's body: the page at the ROOT, exactly as the server sends it.
func _inbox(rows: Array, total: int, page: int, limit: int) -> String:
	return '{"items":[%s],"total":%d,"page":%d,"limit":%d}' % [",".join(rows), total, page, limit]


func _unread(count: int) -> String:
	return _enveloped('{"count":%d}' % [count])


## Wraps a payload the way the enveloped routes really answer — including the
## `"error": {"code": null}` a real 200 carries.
func _enveloped(payload: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":' + payload + "}"


func _parse(json: String) -> Variant:
	var reader := JSON.new()
	reader.parse(json)
	return reader.data


func _ids(notifications: Array) -> Array:
	var out: Array = []
	for n in notifications:
		out.append((n as FlockNotification).id)
	return out


func _collect(events: FlockEvents) -> Dictionary:
	var seen := {"counts": [], "received": [], "models": []}
	events.unread_count_changed.connect(func(count: int) -> void: seen["counts"].append(count))
	events.notification_received.connect(func(n) -> void:
		seen["received"].append((n as FlockNotification).id)
		seen["models"].append(n))
	return seen


func _sign_in(session: FlockSession, player: String) -> void:
	session.adopt({
		"player_id": player,
		"access_token": "access-token",
		"refresh_token": "refresh-token",
	}, "email")


func _kit(t, caching: bool = true, offline: bool = false, player: String = PLAYER,
		version: String = "gv-1") -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", version)
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(
		FlockSnapshotStore.new(ROOT) if caching else null,
		func() -> bool: return offline)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	if not player.is_empty():
		_sign_in(session, player)
	var provider := FlockNotificationProvider.new(http, session, events, cache)
	return {"http": http, "events": events, "cache": cache, "session": session, "provider": provider}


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
		var full := path.path_join(entry)
		if dir.current_is_dir():
			_delete_tree(full)
		else:
			DirAccess.remove_absolute(full)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)
