extends RefCounted

## C2/C3 — analytics: the seven routes, the disk spool, sessions and crash recovery.
##
## [b]Every fixture here is copied off the running backend[/b] (2026-09-09), and
## for this feature that mattered more than usual: the spec declares no 200
## schema for six of the seven routes, and all six answer with a real body. A
## fixture invented from the document would have been an empty object and would
## have agreed with an SDK that read nothing.
##
## The failures worth fearing on this surface, each with its own section:
##
## - [b]A spool in the version tree.[/b] It would be deleted by the next build's
##   prune — silently, with no error, exactly as the write queue was until
##   0.10.0. Asserted structurally rather than by behaviour, because the bug only
##   shows up across two launches of different builds.
## - [b]A heartbeat that quietly becomes a poll.[/b] The claim is that an idle
##   game with an empty spool issues no request at all. On another engine that
##   claim was guarded by `Requests.Num() >= CallsBefore`, which cannot fail.
##   Here it is exact equality.
## - [b]"Reported once" tested against a fresh directory.[/b] The same engine's
##   termination test built its second fixture over a new temp dir, so it passed
##   whether or not the marker was ever cleared. Here the second and third
##   trackers reuse the same files.
## - [b]Session accounting that reads right and counts wrong.[/b] Duration
##   accruing while paused, an inverted bounce comparison, a minimum seeded to
##   zero — each shipped somewhere, each is one assertion here.

const AuthSuite := preload("res://tests/test_auth.gd")

const ROOT := "user://flock_test/analytics"

## The game every fixture here runs as unless a test names another.
const API_URL := "https://api.example.test"
const API_KEY := "key-123"

## A second game on the same install: same backend, another API key.
const OTHER_API_KEY := "key-456"

## [method FlockConfig.game_key_of] for [constant API_URL] and [constant API_KEY],
## worked out outside the engine (SHA-256 of the UTF-8 text, first 16 hex
## characters). The component tests below build their stores for this game.
const GAME_KEY := "d97e45133d7fe50f"

## A launch folder of GAME_KEY's, for the tests of the spool on its own.
const SPOOL_SCOPE := "_state/analytics/" + GAME_KEY + "/launches/20260101-000000-0badf00d"

const EVENTS_BATCH := "/v1/analytics/events"
const EVENTS_SINGLE := "/v1/analytics/events/single"
const SESSIONS := "/v1/analytics/sessions"
const TRANSACTIONS := "/v1/analytics/transactions"
const LOGS_BATCH := "/v1/log_event"
const LOGS_SINGLE := "/v1/log_event/single"

## The seven, with what the table must say about each.
const EXPECTED := {
	"start_session": ["POST", "/v1/analytics/sessions", "ROOT"],
	"end_session": ["PATCH", "/v1/analytics/sessions/{session_id}", "ROOT"],
	"track_event": ["POST", "/v1/analytics/events/single", "ROOT"],
	"track_events": ["POST", "/v1/analytics/events", "ROOT"],
	"record_transaction": ["POST", "/v1/analytics/transactions", "ROOT"],
	"create_log_event": ["POST", "/v1/log_event/single", "ROOT"],
	"create_log_events": ["POST", "/v1/log_event", "ROOT"],
}


class AnalyticsFake extends AuthSuite.RouteFake:
	## true/false forces the verdict; null defers to the real latch. Forced, so a
	## failed exchange arming the real 30-second window cannot turn a later
	## assertion into a measurement of the latch.
	var offline_override: Variant = false

	func is_likely_offline() -> bool:
		return super() if offline_override == null else bool(offline_override)

	## Every body sent, in order, beside its route: [member bodies] keeps only the last.
	var sent: Array[Dictionary] = []

	func _dispatch(state: Dictionary) -> void:
		sent.append({"route": _match(str(state["url"])), "body": str(state["body"]), "url": str(state["url"])})
		super(state)


func run(t) -> void:
	t.section("C2/C3 — analytics")
	_endpoint_table(t)
	_surface_classification(t)
	await _session_events(t)
	_docs_agree(t)
	_shape_census(t)
	_ack_model(t)
	_spooled_entries(t)
	await _spool_on_disk(t)
	_session_accounting(t)
	_pump(t)
	await _consent(t)
	await _termination(t)
	await _consent_and_quit_settings(t)
	await _session_start_races(t)
	await _session_ownership(t)
	await _heartbeat_makes_no_call(t)
	await _sending_waiting_events(t)
	await _queue_correctness(t)
	await _flush_stops(t)
	await _lost_sessions_and_failed_starts(t)
	await _numbers(t)
	await _client_wiring(t)
	_game_key(t)
	await _kept_per_game(t)
	await _analytics_parity(t)
	if FlockExceptionCapture.is_available():
		_errors_heard_before(t)
	_cleanup()


# ── The table ────────────────────────────────────────────────────────────────

func _endpoint_table(t) -> void:
	t.test("C2 — the seven analytics routes")
	for key in EXPECTED:
		var spec: Array = EXPECTED[key]
		var ep: Dictionary = FlockEndpoints.ALL.get(key, {})
		t.check(not ep.is_empty(), "endpoint '%s' is missing from the table" % [key])
		if ep.is_empty():
			continue
		t.equal(ep["method"], spec[0], "%s method" % [key])
		t.equal(ep["path"], spec[1], "%s path" % [key])
		t.equal(ep["shape"], spec[2], "%s shape" % [key])
		# Measured: none of the seven declares an Authorization header, and all
		# seven answer 200 without one. A bearer requirement invented here would
		# make every pre-sign-in log entry fail for a reason the server does not
		# have.
		t.equal(ep["bearer"], false, "%s must not require a bearer" % [key])

	t.test("C2 — no analytics route is addressed anywhere but under /v1")
	# The spec also carries 33 studio/backoffice analytics and log_event routes
	# (dau, ltv, retention, /log_event/stats …). None of them belongs to a game
	# client, and adding one is how a dead read surface gets shipped — which is
	# exactly what an id-addressed leaderboard read did on two other engines.
	var stray := 0
	for key in FlockEndpoints.ALL:
		var path := str(FlockEndpoints.ALL[key]["path"])
		if (path.contains("analytics") or path.contains("log_event")) \
				and not path.begins_with("/v1/"):
			stray += 1
	t.equal(stray, 0, "a non-/v1 analytics route reached the endpoint table")

	t.test("C2 — every analytics route but record_transaction and start_session is retryable")
	# Re-sending a batch the server already took records the events twice, but the
	# failure being defended against is the opposite one — dropping telemetry nobody
	# can recover. A transaction is the exception: every row counts as revenue, so a
	# lost reply sent again would count the money twice. So is a session start: each
	# one the server takes is one more play on the dashboard.
	for key in EXPECTED:
		t.equal(FlockEndpoints.ALL[key]["retryable"], key != "record_transaction" and key != "start_session",
			"%s retryable" % [key])


## The header's shape census has to match the table it describes.
##
## [b]Added because a real change went unnoticed.[/b] Moving the six analytics
## routes from EMPTY to ROOT took the EMPTY count from 6 to 0, and the whole
## suite stayed green: the census lives in a doc comment and nothing read it. A
## number in prose that nothing checks is a number that drifts, and this one is
## the first thing a person reads about the table.
func _shape_census(t) -> void:
	t.test("C2 — the header's shape census matches the table")
	var counted := {}
	for key in FlockEndpoints.ALL:
		var shape := str(FlockEndpoints.ALL[key]["shape"])
		counted[shape] = int(counted.get(shape, 0)) + 1

	var source := FileAccess.get_file_as_string("res://addons/flock/core/endpoints.gd")
	t.check(not source.is_empty(), "could not read endpoints.gd to check its census")

	# Found by shape rather than by surrounding prose: the census line is the one
	# whose every comma-separated part reads "SHAPE <number>". Matching on a
	# sentence instead makes this stop finding the line the moment the wording is
	# edited — a check that quietly disables itself.
	var claimed := {}
	for line in source.split("
"):
		if not line.begins_with("## ") or not line.contains(","):
			continue
		var candidate := {}
		var usable := true
		for part in line.substr(3).split(","):
			var bits := part.strip_edges().trim_suffix(".").split(" ")
			if bits.size() == 2 and bits[1].is_valid_int() 					and FlockEndpoints.ALL_SHAPES.has(bits[0]):
				candidate[bits[0]] = int(bits[1])
			else:
				usable = false
				break
		if usable and not candidate.is_empty():
			claimed = candidate
			break

	t.check(not claimed.is_empty(), "no census line found in the endpoints header")
	for shape in claimed:
		t.equal(int(claimed[shape]), int(counted.get(shape, 0)),
			"the header claims %s %s; the table has %d" % [claimed[shape], shape, counted.get(shape, 0)])

	t.test("C2 — SHAPE_EMPTY is currently unused, deliberately")
	# Every route that used to carry it was an analytics one, and all six now
	# read their body. The constant and its decoder branch stay, because a route
	# that genuinely declares no schema is still something the API can add — this
	# asserts the next one is added on purpose rather than drifting back in.
	t.equal(int(counted.get(FlockEndpoints.SHAPE_EMPTY, 0)), 0,
		"a route uses SHAPE_EMPTY again; if that is intended, update this assertion and the census")
	t.check(FlockEnvelope.decode(null, 200, FlockEndpoints.SHAPE_EMPTY).ok,
		"the EMPTY branch must keep working even with no route using it")


# ── The ack ──────────────────────────────────────────────────────────────────

func _ack_model(t) -> void:
	t.test("C2 — the ack reads what the server actually sends")
	# Copied off the wire, 2026-09-09.
	var events := FlockAnalyticsAck.from_wire({"ok": true, "count": 1})
	t.equal(events.count, 1, "count")
	t.check(events.has_count(), "has_count")
	t.check(not events.has_transaction_id(), "an events ack carries no transaction id")

	var txn := FlockAnalyticsAck.from_wire(
		{"ok": true, "transaction_id": "01M22VTYAA7RV5HCTH852TRM56"})
	t.equal(txn.transaction_id, "01M22VTYAA7RV5HCTH852TRM56", "transaction id")
	t.check(txn.has_transaction_id(), "has_transaction_id")
	t.check(not txn.has_count(), "a transaction ack reports no count")

	t.test("C2 — an absent body is still a success")
	# The spec's position, which reading the body must not quietly overturn.
	for empty in [null, {}, [], "", 0]:
		var ack := FlockAnalyticsAck.from_wire(empty)
		t.check(not ack.has_count(), "nothing to count in a %s body" % [type_string(typeof(empty))])
		t.equal(ack.count, null)
		t.check(not ack.has_transaction_id(), "nothing to reconcile in an empty body")

	t.test("C2 — count 0 and count-not-reported are different answers")
	t.equal(FlockAnalyticsAck.from_wire({"ok": true, "count": 0}).count, 0, "an explicit zero")
	t.check(FlockAnalyticsAck.from_wire({"ok": true, "count": 0}).has_count(),
		"an explicit zero IS a reported count")
	t.check(not FlockAnalyticsAck.from_wire({"ok": true}).has_count(),
		"an absent count is not a zero")

	t.test("C2 — a present-but-null member is absent, not a value")
	# The P1 trap: Dictionary.get(key, default) hands back a stored null, and
	# int(null)/str(null) then produce 0 and "<null>". Pinned in both directions
	# so a naive get() cannot pass.
	var nulled := FlockAnalyticsAck.from_wire(
		{"ok": null, "count": null, "transaction_id": null})
	t.check(not nulled.has_count(), "a null count is not a count of zero")
	t.equal(nulled.count, null, "a null count stays null, not a made-up number")
	t.check(not "ok" in nulled, "the ack has no ok of its own: the result's ok is the one answer")
	t.equal(nulled.transaction_id, "", "a null transaction id is empty, never \"<null>\"")
	t.check(not nulled.has_transaction_id(), "a null transaction id is absent")

	t.test("C2 — the wire count arrives as a float and is read as an int")
	# Godot parses every JSON number as a float, so this is what a real 200 gives.
	var floated := FlockAnalyticsAck.from_wire({"ok": true, "count": 3.0})
	t.equal(floated.count, 3, "3.0 must read as 3")
	t.check(typeof(floated.count) == TYPE_INT, "count must be an int")


# ── Spooled entries ──────────────────────────────────────────────────────────

func _spooled_entries(t) -> void:
	t.test("C2 — an entry survives a disk round trip")
	var entry := FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"event_name": "x"})
	var back := FlockSpooledEvent.from_dict(entry.to_dict())
	t.check(back != null, "round trip")
	t.equal(back.kind, FlockSpooledEvent.KIND_EVENT, "kind survives")
	t.equal(str(back.body.get("event_name")), "x", "body survives")

	t.test("C2 — an unusable entry is dropped rather than guessed at")
	# A corrupt file costs the entries it damaged, never the whole spool: losing
	# one event is a rounding error, losing the spool is the feature.
	t.check(FlockSpooledEvent.from_dict({}) == null, "no kind")
	t.check(FlockSpooledEvent.from_dict({"kind": "nonsense", "body": {}}) == null,
		"an unrecognised kind cannot be routed and must not be guessed")
	t.check(FlockSpooledEvent.from_dict({"kind": "event"}) == null, "no body")
	t.check(FlockSpooledEvent.from_dict({"kind": "event", "body": "text"}) == null,
		"a non-object body")

	t.test("C2 — only an event can be waiting for a player")
	# LogEventRequest carries no player_id at all — measured against the spec —
	# so a log entry is complete when recorded and must never be held back.
	var untagged := FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"player_id": ""})
	t.check(untagged.needs_player(), "an event with no player is unattributed")
	var absent := FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {})
	t.check(absent.needs_player(), "an absent player_id is unattributed too")
	var nulled := FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"player_id": null})
	t.check(nulled.needs_player(), "a null player_id is unattributed, not the string <null>")
	var log_entry := FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG, {"message": "m"})
	t.check(not log_entry.needs_player(),
		"a log entry never waits for a player — the route has no field for one")

	t.test("C2 — attributing fills an unattributed event and leaves a tagged one alone")
	untagged.attribute_to("p-99")
	t.equal(str(untagged.body["player_id"]), "p-99", "attributed")
	t.check(not untagged.needs_player(), "no longer waiting")
	var tagged := FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"player_id": "p-1"})
	tagged.attribute_to("p-99")
	t.equal(str(tagged.body["player_id"]), "p-1",
		"an already-attributed event must not be reassigned to whoever signs in next")


# ── The spool on disk ────────────────────────────────────────────────────────

func _spool_on_disk(t) -> void:
	_cleanup()

	t.test("C3 — the spool is STATE, not cache: it is never version-scoped")
	# The whole X11 failure in one assertion. A spool under {version}/ is deleted
	# by the next build's prune, with no error and no log — the player simply
	# loses what they recorded. Structural rather than behavioural because the
	# bug lives in the gap between two launches of different builds.
	var cache := _cache()
	var spool := FlockEventSpool.new(cache, SPOOL_SCOPE, 5)
	t.check(spool.scope().begins_with(FlockSnapshotStore.STATE_SCOPE + "/"),
		"the spool scope must start with the reserved state segment, got '%s'" % [spool.scope()])
	t.check(not spool.scope().contains("gv-"), "the spool must not be scoped by game version")

	spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"event_name": "survives"}))
	t.equal(spool.count(), 1, "spooled")
	# The pruner deletes every top-level directory that is not the live version.
	cache.store().prune_other_versions("gv-2")
	var after := FlockEventSpool.new(cache, SPOOL_SCOPE, 5)
	t.equal(after.count(), 1,
		"a version bump deleted the spool — this is the X11 data-loss bug")

	_cleanup()
	t.test("C2 — the cap evicts the OLDEST, and the count is not the cap")
	var capped := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 3)
	for i in 5:
		capped.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"n": i}))
	t.equal(capped.count(), 3, "held at the cap")
	t.equal(capped.dropped_to_cap, 2, "two were dropped")
	var kept := capped.take(FlockSpooledEvent.KIND_EVENT, 10)
	t.equal(int(kept[0].body["n"]), 2, "the oldest survivor is the third recorded")
	t.equal(int(kept[2].body["n"]), 4,
		"the newest must survive — a cap that discarded new entries would make the spool useless")
	t.check(capped.is_full(), "at the cap")

	_cleanup()
	t.test("C2 — a cap of zero turns spooling off entirely")
	var off := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 0)
	t.check(not off.is_enabled(), "disabled")
	t.check(not off.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {})), "refuses")
	t.equal(off.count(), 0, "holds nothing")

	_cleanup()
	t.test("C2 — take does not remove; only drop does")
	# An entry must not leave the spool until the server has answered for it, or
	# a failed send loses exactly the batch it was trying to deliver.
	var s := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	for i in 3:
		s.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"n": i}))
	t.equal(s.take(FlockSpooledEvent.KIND_EVENT, 2).size(), 2, "took two")
	t.equal(s.count(), 3, "taking must not remove")
	s.drop(FlockSpooledEvent.KIND_EVENT, 2)
	t.equal(s.count(), 1, "dropping removes")
	t.equal(int(s.take(FlockSpooledEvent.KIND_EVENT, 1)[0].body["n"]), 2, "oldest dropped first")

	_cleanup()
	t.test("C2 — the two streams are independent")
	var mixed := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	mixed.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"n": 1}))
	mixed.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG, {"message": "m"}))
	t.equal(mixed.count(FlockSpooledEvent.KIND_EVENT), 1, "one event")
	t.equal(mixed.count(FlockSpooledEvent.KIND_LOG), 1, "one log")
	t.equal(mixed.count(), 2, "two in total")
	mixed.drop(FlockSpooledEvent.KIND_EVENT, 1)
	t.equal(mixed.count(FlockSpooledEvent.KIND_LOG), 1,
		"draining one stream must not touch the other")

	_cleanup()
	t.test("C2 — an entry from before the launch counts whichever way its time is written")
	# The launch's time is written with a space; a session end recovered from an earlier
	# launch carries `T` and `Z`. Compared as written, `T` sorts after the space, so an end
	# from earlier the same day never counted as waiting from before.
	var dated := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	dated.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"timestamp": "2026-12-10T08:00:00Z"}))
	dated.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"timestamp": "2026-12-10 08:30:00"}))
	dated.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"timestamp": "2026-12-10T10:00:00Z"}))
	var waiting := dated.waiting_from_before("2026-12-10 09:00:00")
	t.equal(waiting["events"], 2, "the recovered end at 08:00 and the event at 08:30, not the one at 10:00")
	t.equal(waiting["oldest_at"], "2026-12-10T08:00:00Z", "and the oldest is the recovered end, as it was written")

	_cleanup()
	t.test("C2 — the spool survives a fresh instance over the same files")
	var written := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	written.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"event_name": "persisted"}))
	var reread := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	t.equal(reread.count(), 1, "read back off disk")
	t.equal(str(reread.take(FlockSpooledEvent.KIND_EVENT, 1)[0].body["event_name"]), "persisted",
		"body survived")

	_cleanup()
	t.test("a spooled entry reads back off disk with its whole numbers whole")
	# Plain JSON has one kind of number: a whole number comes back as a decimal, and
	# an event sent on a later launch would say 1310.0 where the same one sent at
	# once said 1310.
	var whole := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	whole.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"session_number": 1310,
		"nested": {"level": 7}, "list": [1, 2.5], "ratio": 2.5}))
	whole.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG, {"message": "m",
		"data": {"extra_data": {"attempt": 3}}}))
	var whole_back := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	var event_back: Dictionary = whole_back.take(FlockSpooledEvent.KIND_EVENT, 1)[0].body
	t.equal(typeof(event_back["session_number"]), TYPE_INT, "a whole number reads back whole")
	t.equal(JSON.stringify(event_back["session_number"]), "1310", "so it is sent as 1310")
	t.equal(typeof(event_back["nested"]["level"]), TYPE_INT, "inside a dictionary too")
	t.equal(typeof(event_back["list"][0]), TYPE_INT, "and inside a list")
	t.equal(event_back["ratio"], 2.5, "the counter-case: 2.5 stays 2.5")
	t.equal(event_back["list"][1], 2.5, "in a list too")
	var log_back: Dictionary = whole_back.take(FlockSpooledEvent.KIND_LOG, 1)[0].body
	t.equal(typeof(log_back["data"]["extra_data"]["attempt"]), TYPE_INT, "and in a log entry's data")

	t.test("the spool file is a plain JSON array")
	# Opened with FileAccess, not read back through the spool, which would be its own witness.
	var file_text := FileAccess.get_file_as_string(
		_cache().store().path_for(SPOOL_SCOPE, FlockAnalyticsState.SPOOLED_EVENTS_KEY))
	var file_value: Variant = JSON.parse_string(file_text)
	t.equal(typeof(file_value.get("data") if typeof(file_value) == TYPE_DICTIONARY else null), TYPE_ARRAY,
		"rows, not a wrapper around them")

	_cleanup()
	t.test("a plain spool file holding 1310.0 is repaired as it is read")
	var plain_cache := _cache()
	plain_cache.store().write(SPOOL_SCOPE, FlockAnalyticsState.SPOOLED_EVENTS_KEY, [{"kind": "event",
		"body": {"event_name": "plain", "session_number": 1310.0, "ratio": 2.5}, "attempts": 0.0}])
	var plain := FlockEventSpool.new(plain_cache, SPOOL_SCOPE, 10)
	t.equal(plain.count(), 1, "the plain file's entry is held")
	var plain_body: Dictionary = plain.take(FlockSpooledEvent.KIND_EVENT, 1)[0].body
	t.equal(typeof(plain_body["session_number"]), TYPE_INT, "1310.0 reads back as 1310")
	t.equal(plain_body["ratio"], 2.5, "the counter-case: 2.5 stays 2.5")

	t.test("the counter-case: a spool file that is not an array holds nothing")
	t.equal(FlockEventSpool.rows_from_saved({"rows": [{"kind": "event"}]}).size(), 0)
	t.equal(FlockEventSpool.rows_from_saved("text").size(), 0)

	_cleanup()
	t.test("C2 — orphans are attributed, tagged entries are not reassigned")
	var orphans := FlockEventSpool.new(_cache(), SPOOL_SCOPE, 10)
	orphans.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"player_id": ""}))
	orphans.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"player_id": "p-old"}))
	orphans.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG, {"message": "m"}))
	t.equal(orphans.attribute_orphans("p-new"), 1, "exactly one orphan was waiting")
	var all := orphans.take(FlockSpooledEvent.KIND_EVENT, 10)
	t.equal(str(all[0].body["player_id"]), "p-new", "the orphan was attributed")
	t.equal(str(all[1].body["player_id"]), "p-old",
		"an event already attributed to another player must keep its attribution")
	t.equal(orphans.attribute_orphans(""), 0, "an empty player id attributes nothing")

	await t.settle()
	_cleanup()


# ── Session accounting ───────────────────────────────────────────────────────

func _session_accounting(t) -> void:
	t.test("C3 — nothing accrues while paused")
	# The single most valuable number on this surface. Counting background time
	# inflates every session by however long the player left it sitting.
	var s := FlockAnalyticsSession.begin(1, "2026-09-09T00:00:00Z")
	s.advance(5.0)
	s.pause()
	s.advance(100.0)
	t.equal(s.duration_seconds, 5.0, "background time must not accrue")
	s.resume()
	s.advance(2.0)
	t.equal(s.duration_seconds, 7.0, "foreground time resumes accruing")

	t.test("C3 — a pause is counted once per backgrounding")
	t.equal(s.pause_count, 1, "one pause so far")
	s.pause()
	s.pause()
	t.equal(s.pause_count, 2,
		"repeated background notifications for one backgrounding must count once")
	s.resume()
	s.pause()
	t.equal(s.pause_count, 3, "a genuine second backgrounding counts")

	t.test("C3 — a non-positive or non-finite delta is ignored")
	var d := FlockAnalyticsSession.begin(1, "")
	d.advance(10.0)
	d.advance(-5.0)
	d.advance(0.0)
	d.advance(NAN)
	d.advance(INF)
	t.equal(d.duration_seconds, 10.0,
		"a clock stepping backwards must not subtract from the duration")

	t.test("C3 — the screen LIST is capped and the screen COUNT is not")
	# Capping the count alongside the list silently under-reports every long
	# session. Caught as an injected bug on another engine.
	var screens := FlockAnalyticsSession.begin(1, "")
	var total := FlockAnalyticsSession.MAX_SCREEN_NAMES + 25
	for i in total:
		screens.record_screen("screen_%d" % [i])
	t.equal(screens.screens_viewed, total, "every visit is counted")
	t.equal(screens.screen_names.size(), FlockAnalyticsSession.MAX_SCREEN_NAMES,
		"the sample of names is bounded")
	t.equal(screens.screen_names[screens.screen_names.size() - 1], "screen_%d" % [total - 1],
		"the newest name is kept")
	screens.record_screen("")
	t.equal(screens.screens_viewed, total, "an empty screen name is not a visit")

	t.test("C3 — the FPS minimum is seeded from the first sample, not from zero")
	# Seeded at 0.0 and min()'d, every session reports a minimum of zero forever:
	# a metric that is always the same number and looks like real data.
	var fps := FlockAnalyticsSession.begin(1, "")
	t.check(not fps.has_fps_samples(), "no samples yet")
	fps.sample_fps(60.0)
	t.equal(fps.min_fps, 60.0, "the first sample seeds the minimum")
	t.equal(fps.max_fps, 60.0, "and the maximum")
	fps.sample_fps(30.0)
	fps.sample_fps(90.0)
	t.equal(fps.min_fps, 30.0, "minimum tracks down")
	t.equal(fps.max_fps, 90.0, "maximum tracks up")
	t.equal(fps.average_fps(), 60.0, "mean of 60/30/90")
	fps.sample_fps(0.0)
	fps.sample_fps(-1.0)
	t.equal(fps.min_fps, 30.0, "a zero or negative sample is not a reading")

	t.test("C3 — a session shorter than the threshold is a bounce, not longer")
	# Inverted, every substantial session reports as a bounce and every genuine
	# bounce does not — which reads as a catastrophic retention problem.
	var b := FlockAnalyticsSession.begin(1, "")
	b.advance(3.0)
	t.check(b.is_bounce(10.0), "3s against a 10s threshold is a bounce")
	b.advance(20.0)
	t.check(not b.is_bounce(10.0), "23s against a 10s threshold is not")
	t.check(not b.is_bounce(0.0), "a threshold of zero disables the flag")

	t.test("C3 — rotation happens at or past the timeout, not below it")
	# Inverted, a two-second alt-tab starts a new session while an hour away
	# resumes the old one.
	t.check(FlockAnalyticsSession.should_rotate(31.0, 30.0), "past the timeout rotates")
	t.check(FlockAnalyticsSession.should_rotate(30.0, 30.0), "exactly at the timeout rotates")
	t.check(not FlockAnalyticsSession.should_rotate(2.0, 30.0),
		"a brief absence must resume the same session")
	t.check(FlockAnalyticsSession.should_rotate(0.0, 0.0),
		"a timeout of zero rotates on any backgrounding")

	t.test("C3 — quit is once-only")
	# A close request, an explicit quit and tree teardown can all arrive for one
	# shutdown; reporting each triples every session in the dashboard.
	var q := FlockAnalyticsSession.begin(1, "")
	t.check(q.mark_ended(), "the first end reports")
	t.check(not q.mark_ended(), "the second must not")
	t.check(not q.mark_ended(), "nor the third")
	t.check(q.is_ended(), "ended")

	t.test("C3 — the end body is shaped for the wire")
	var e := FlockAnalyticsSession.begin(1, "")
	e.advance(9.6)
	e.record_screen("a")
	var body := e.end_body(10.0, "2026-09-09T00:00:10Z")
	t.equal(body["duration_seconds"], 10,
		"duration is declared an integer and 9.6s must round, not truncate to 9")
	t.check(typeof(body["duration_seconds"]) == TYPE_INT, "sent as an int")
	t.equal(body["screens_viewed"], 1, "screens")
	t.check(body["is_bounce"], "9.6s against a 10s threshold is a bounce")

	t.test("C3 — the session number starts at one and never below")
	t.equal(FlockAnalyticsSession.begin(0, "").session_number, 1, "zero clamps to one")
	t.equal(FlockAnalyticsSession.begin(-4, "").session_number, 1, "negative clamps to one")
	t.equal(FlockAnalyticsSession.begin(7, "").session_number, 7, "a real number is kept")


# ── The pump ─────────────────────────────────────────────────────────────────

func _pump(t) -> void:
	t.test("C3 — the pump does not tick while backgrounded")
	var pump := FlockLifecyclePump.new()
	var ticks := [0]
	pump.ticked.connect(func(_d): ticks[0] += 1)
	pump._process(0.5)
	t.equal(ticks[0], 1, "a foreground frame ticks")
	pump.simulate_background()
	pump._process(0.5)
	pump._process(0.5)
	t.equal(ticks[0], 1, "a backgrounded frame must not tick")
	pump.simulate_foreground()
	pump._process(0.5)
	t.equal(ticks[0], 2, "returning resumes ticking")
	# None of these pumps is in the tree, so nothing frees them but the test.
	# Freeing one raises PREDELETE -> quitting, so it goes after the last assertion.
	pump.free()

	t.test("C3 — the pump has a repeat-state guard")
	# This engine delivers more than one background-ish notification for a single
	# backgrounding (a focus-out and an application-paused can both arrive).
	var pauses := [0]
	var resumes := [0]
	var p2 := FlockLifecyclePump.new()
	p2.paused.connect(func(): pauses[0] += 1)
	p2.resumed.connect(func(_a): resumes[0] += 1)
	p2.simulate_background()
	p2.simulate_background()
	p2.simulate_background()
	t.equal(pauses[0], 1, "three background notifications are one backgrounding")
	p2.simulate_foreground()
	p2.simulate_foreground()
	t.equal(resumes[0], 1, "and one return")
	t.check(not p2.is_backgrounded(), "state tracks correctly")
	p2.free()

	t.test("C3 — the pump reports quitting at most once")
	var quits := [0]
	var p3 := FlockLifecyclePump.new()
	# In the tree, as a close request only ever reaches a node there.
	t.root.add_child(p3)
	p3.quitting.connect(func(): quits[0] += 1)
	p3.simulate_quit()
	p3.simulate_quit()
	p3._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	t.equal(quits[0], 1, "one shutdown is one report")
	p3.free()

	t.test("C3 — a crash is NOT a clean quit")
	# The distinction that decides whether a crashed session is ever reported. A
	# crash routed to `quitting` would disarm the marker at exactly the moment it
	# becomes the only record the session existed.
	var p_crash := FlockLifecyclePump.new()
	var quit_seen := [0]
	var crash_seen := [0]
	p_crash.quitting.connect(func(): quit_seen[0] += 1)
	p_crash.crashed.connect(func(): crash_seen[0] += 1)
	p_crash.simulate_crash()
	t.equal(crash_seen[0], 1, "the crash is reported")
	t.equal(quit_seen[0], 0,
		"a crash must never be reported as a clean quit — that would disarm the marker")
	p_crash.free()

	t.test("C3 — a non-positive frame delta does not tick")
	var p4 := FlockLifecyclePump.new()
	var t4 := [0]
	p4.ticked.connect(func(_d): t4[0] += 1)
	p4._process(0.0)
	p4._process(-1.0)
	t.equal(t4[0], 0, "no tick")
	p4.free()

	t.test("C3 — heartbeat and flush fire on their own intervals")
	var p5 := FlockLifecyclePump.new()
	p5.heartbeat_interval_seconds = 1.0
	p5.flush_interval_seconds = 2.0
	var beats := [0]
	var flushes := [0]
	p5.heartbeat.connect(func(): beats[0] += 1)
	p5.flush_due.connect(func(): flushes[0] += 1)
	for i in 4:
		p5._process(0.5)
	t.equal(beats[0], 2, "two heartbeats in 2s at a 1s interval")
	t.equal(flushes[0], 1, "one flush in 2s at a 2s interval")
	p5.free()

	t.test("C3 — a zero interval disables its timer")
	var p6 := FlockLifecyclePump.new()
	p6.heartbeat_interval_seconds = 0.0
	p6.flush_interval_seconds = 0.0
	var fired := [0]
	p6.heartbeat.connect(func(): fired[0] += 1)
	p6.flush_due.connect(func(): fired[0] += 1)
	for i in 10:
		p6._process(1.0)
	t.equal(fired[0], 0, "nothing fires")
	p6.free()


# ── Consent ──────────────────────────────────────────────────────────────────

func _consent(t) -> void:
	_cleanup()

	t.test("C2 — with consent not required, collection is on by default")
	var open := FlockConsentStore.new(_cache(), false)
	t.check(open.is_granted(), "granted by default")
	t.check(not open.requires_explicit_consent(), "does not require consent")

	t.test("C2 — but an explicit withdrawal still stops collection")
	# A game may offer an opt-out toggle without running a GDPR-style gate, and a
	# player who uses it must actually stop being collected. Found by the live
	# sweep: a two-state store compared false against false, reported that nothing
	# changed, and silently did nothing at all.
	t.check(open.withdraw(), "withdrawing is a real change even here")
	t.check(not open.is_granted(), "and collection stops")
	t.check(open.grant(), "granting again is a change")
	t.check(open.is_granted(), "and collection resumes")

	t.test("C2 — a decision persists under either policy")
	FlockConsentStore.new(_cache(), false).withdraw()
	t.check(not FlockConsentStore.new(_cache(), false).is_granted(),
		"an opt-out must survive a relaunch, or the player has to make it every launch")
	FlockConsentStore.new(_cache(), false).grant()

	# A fresh directory: the tests above deliberately leave a decision on disk,
	# and one section's leftovers must not become the next one's premise.
	_cleanup()
	t.test("C2 — withdrawing consent does NOT erase what was already collected")
	# Two different requests: objecting to further processing is not the same as
	# demanding erasure, and the canonical SDK separates them for that reason. It
	# also matters practically — a mis-tap on a toggle must not silently destroy a
	# session's telemetry with no way back. Erasure is clear_local_data().
	var keep_kit := _kit(t)
	keep_kit["provider"].record_event("collected_while_permitted")
	t.equal(keep_kit["provider"].waiting_event_count(), 1, "one spooled")
	keep_kit["provider"].withdraw_consent()
	t.check(not keep_kit["provider"].is_collecting(), "collection stopped")
	t.equal(keep_kit["provider"].waiting_event_count(), 1,
		"withdrawing consent must not delete what was already collected")
	t.check(not keep_kit["provider"].record_event("after_withdrawal"),
		"but nothing further is collected")
	keep_kit["provider"].clear_local_data()
	t.equal(keep_kit["provider"].waiting_event_count(), 0,
		"erasure is a separate, explicit request")
	_teardown(keep_kit)
	_cleanup()

	t.test("C2 — with consent required, nothing is collected until it is given")
	var gated := FlockConsentStore.new(_cache(), true)
	t.check(not gated.is_granted(), "withheld until granted")
	t.check(gated.grant(), "granting is a change")
	t.check(gated.is_granted(), "granted")
	t.check(not gated.grant(), "granting again is not a change")
	t.check(gated.withdraw(), "withdrawing is a change")
	t.check(not gated.is_granted(), "withdrawn")

	t.test("C2 — the decision survives a fresh store over the same files")
	FlockConsentStore.new(_cache(), true).grant()
	t.check(FlockConsentStore.new(_cache(), true).is_granted(),
		"a player who opted in must not be asked again every launch")

	t.test("C2 — the decision is state and survives a version bump")
	var cache := _cache()
	cache.store().prune_other_versions("gv-99")
	t.check(FlockConsentStore.new(cache, true).is_granted(),
		"a game update must not silently reset the player's consent")

	t.test("C2 — an unreadable decision reads as withheld")
	# The pessimistic default. Guessing the permissive answer because the disk
	# was unreadable is the one mistake this class must not make.
	var store := FlockSnapshotStore.new(ROOT)
	store.write(FlockAnalyticsState.install_scope(), "consent", {"granted": null})
	t.check(not FlockConsentStore.new(_cache(), true).is_granted(),
		"a null decision is not a grant")
	t.check(FlockConsentStore.new(_cache(), false).is_granted(),
		"and under an opt-out policy a null decision is still the project default")

	await t.settle()
	_cleanup()


# ── The settings that decide what a quit and a consent answer do ─────────────

func _consent_and_quit_settings(t) -> void:
	_cleanup()

	t.test("Godot-50 — with auto end on quit off, a quit leaves no crash for the next launch")
	for auto_end in [false, true]:
		var kit := _kit(t, ROOT + "/quit-%s" % [auto_end])
		kit["config"].analytics_auto_end_on_quit = auto_end
		kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-quit"}'}]}
		var started: FlockResult = await t.await_request(kit["provider"].start_session())
		t.check(started.ok, "session started")
		var spooled_before: int = kit["provider"].waiting_event_count()
		kit["provider"]._shut_down_as_the_process_ends()
		var left := _next_launch_marker_after_kit(kit, 5151)
		if auto_end:
			t.check(FlockTerminationTracker.ended_cleanly(left),
				"the control: on, the quit leaves a clean end for the next launch")
		else:
			t.check(left.is_empty(),
				"off, nothing is ended and nothing is left: the next launch must not report a crash")
			t.equal(kit["provider"].waiting_event_count(), spooled_before, "and the quit records nothing")
		_teardown(kit)

	t.test("Godot-50 — with auto end on quit off, a declined close request ends nothing")
	var declined := _kit(t, ROOT + "/quit-declined")
	declined["config"].analytics_auto_end_on_quit = false
	declined["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-stays"}'}]}
	await t.await_request(declined["provider"].start_session())
	declined["provider"]._shutdown()   # the pump's quit signal: the game may still be running
	t.check(declined["provider"].has_session(), "the session goes on")
	var crashed_after := _next_launch_marker_after_kit(declined, 5252)
	t.check(not crashed_after.is_empty() and not FlockTerminationTracker.ended_cleanly(crashed_after),
		"the counter-case: a crash after it is still reported")
	_teardown(declined)

	t.test("a close request or a back press ends the session only when the engine quits on it")
	# The pump and the client each hear the close request; the pump alone the back press.
	for case in [["pump", Node.NOTIFICATION_WM_CLOSE_REQUEST, "auto_accept_quit"],
			["client", Node.NOTIFICATION_WM_CLOSE_REQUEST, "auto_accept_quit"],
			["pump", Node.NOTIFICATION_WM_GO_BACK_REQUEST, "quit_on_go_back"]]:
		for engine_quits in [false, true]:
			var label := "%s, %s %s" % [case[0], case[2], engine_quits]
			var hearing: Node
			var provider: FlockAnalyticsProvider
			var client: Node = null
			var kit := {}
			if case[0] == "client":
				client = _client_with_fake_transport(t)
				_start_game(client, API_KEY, ROOT + "/close-client-%s" % [engine_quits])
				client._http.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-close"}'}]}
				hearing = client
				provider = client.analytics
			else:
				kit = _kit(t, ROOT + "/close-%s-%s" % [case[2], engine_quits])
				kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-close"}'}]}
				hearing = kit["pump"]
				provider = kit["provider"]
			await t.await_request(provider.start_session())
			var tree := hearing.get_tree()
			var setting: bool = tree.get(case[2])
			tree.set(case[2], engine_quits)
			hearing.notification(case[1])
			tree.set(case[2], setting)
			if engine_quits:
				t.check(not provider.has_session(), "%s: the engine quits, so the session ends" % [label])
			else:
				t.check(provider.has_session(), "%s: the game may decline, so the session goes on" % [label])
			if client != null:
				await _free_client(t, client)
			else:
				_teardown(kit)

	t.test("clearing local data during a session starts a new one for the signed-in player")
	for signed_in in [true, false]:
		var cleared := _kit(t, ROOT + "/clear-%s" % [signed_in])
		cleared["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-erased"}'},
			{"status": 200, "text": '{"session_id":"s-fresh"}'}]}
		await t.await_request(cleared["provider"].start_session())
		if not signed_in:
			cleared["session"].clear()
		cleared["provider"].clear_local_data()
		await t.settle()
		if signed_in:
			t.equal(cleared["http"].count(SESSIONS), 2, "a new start goes out")
			t.equal(cleared["provider"].current_session_id(), "s-fresh", "and the new session is live")
		else:
			t.equal(cleared["http"].count(SESSIONS), 1, "the counter-case: signed out, nothing starts")
			t.check(not cleared["provider"].has_session(), "and no session is live")
		_teardown(cleared)

	t.test("Godot-48 — agreeing while signed in starts the session the sign-in skipped")
	for auto_start in [true, false]:
		var gated := _kit(t, ROOT + "/consent-%s" % [auto_start], true)
		gated["config"].analytics_auto_start_session = auto_start
		gated["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-consent"}'}]}
		t.check(not gated["provider"].is_collecting(), "nothing is collected before the answer")
		gated["provider"].grant_consent()
		await t.settle()
		if auto_start:
			t.equal(gated["http"].count(SESSIONS), 1, "agreeing starts the session")
			t.check(gated["provider"].has_session(), "and it is live")
		else:
			t.equal(gated["http"].count(SESSIONS), 0,
				"the control: with auto start off, agreeing starts nothing")
		_teardown(gated)

	t.test("Godot-49 — has_consent_answer() tells an answer from no answer")
	var asked := _kit(t, ROOT + "/answer", true)
	t.check(not asked["provider"].has_consent_answer(), "never asked: no answer")
	asked["provider"].withdraw_consent()
	t.check(asked["provider"].has_consent_answer(), "declining is an answer")
	t.check(FlockConsentStore.new(asked["cache"], true).has_decision(),
		"and it is kept for the next launch")
	asked["provider"].grant_consent()
	await t.settle()
	t.check(asked["provider"].has_consent_answer(), "agreeing is an answer too")
	_teardown(asked)
	var open := _kit(t, ROOT + "/answer-open", false)
	t.check(open["provider"].is_collecting() and not open["provider"].has_consent_answer(),
		"the counter-case: collecting by the project's default is not an answer")
	_teardown(open)

	t.test("G18 — analytics_persist_session off keeps no marker, so a quit reports nothing")
	for persist in [false, true]:
		var directory := ROOT + "/persist-%s" % [persist]
		var client := _client_with_fake_transport(t)
		var config := _start_game(client, API_KEY, directory, false, persist)
		client._http.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-persist"}'}]}
		var live: FlockResult = await t.await_request(client.analytics.start_session())
		t.check(live.ok, "session started through the client")
		await _free_client(t, client)
		var marker := _next_launch_marker(_cache_at(directory), 6161, config.game_key())
		if persist:
			t.check(FlockTerminationTracker.ended_cleanly(marker),
				"the control: on, the quit's end waits for the next launch")
		else:
			t.check(marker.is_empty(), "off, no marker is kept: the session stays open on the server")

	t.test("G18 — with analytics_persist_session off, an earlier launch's crash is not reported")
	for persist in [false, true]:
		var earlier_dir := ROOT + "/persist-earlier-%s" % [persist]
		var game := FlockConfig.game_key_of(API_URL, API_KEY)
		var crashed := _launch(_cache_at(earlier_dir), 7171, game)
		crashed["tracker"].arm({"session_id": "s-earlier", "duration_seconds": 5.0})
		_crash(crashed)
		var later := _client_with_fake_transport(t)
		_start_game(later, API_KEY, earlier_dir, false, persist)
		var reported: int = _waiting_apart_from_launch_events(later.analytics)
		await _free_client(t, later)
		if persist:
			t.check(reported > 0, "the control: on, the next launch reports the crash")
		else:
			t.equal(reported, 0, "off, nothing is reported for it")

	await t.settle()
	_cleanup()


# ── A session start's reply belongs to the session it was sent for ───────────

func _session_start_races(t) -> void:
	_cleanup()

	t.test("Godot-51 — withdrawing and agreeing while a start is in flight ends with one live session")
	var regrant := _kit(t, ROOT + "/race-regrant")
	# Both answers held, the withdrawn one released first: the order that writes a
	# stale id into the newer session when the reply checks anything but its own.
	regrant["http"].routes = {SESSIONS: [
		{"status": 200, "held": true, "text": '{"session_id":"s-first"}'},
		{"status": 200, "held": true, "text": '{"session_id":"s-second"}'}]}
	var first: FlockRequest = regrant["provider"].start_session()
	await t.settle()
	regrant["provider"].withdraw_consent()
	regrant["provider"].grant_consent()
	await t.settle()
	t.equal(regrant["http"].count(SESSIONS), 2, "agreeing again sends a start of its own")
	regrant["http"].release_oldest()
	await t.settle()
	t.check(not regrant["provider"].has_session(), "the withdrawn start's answer makes nothing live")
	t.equal(first.result.error_code(), FlockError.CANCELLED, "and its caller is told it was dropped")
	regrant["http"].release_oldest()
	await t.settle()
	t.equal(regrant["provider"].current_session_id(), "s-second",
		"the session started after the answer is the live one")
	_teardown(regrant)

	t.test("a session's summary is a model, and its end carries the same one")
	var summed := _kit(t, ROOT + "/summary")
	summed["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-sum"}'},
		{"status": 200, "text": '{"ok":true}'}]}
	t.equal(summed["provider"].session_summary(), null, "no session, no summary")
	await t.await_request(summed["provider"].start_session())
	summed["provider"].record_screen("menu")
	var live_summary: FlockSessionSummary = summed["provider"].session_summary()
	t.check(live_summary != null, "a live session has a summary")
	t.equal(live_summary.session_id, "s-sum")
	t.equal(live_summary.player_id, "p-1")
	t.equal(live_summary.screen_names, PackedStringArray(["menu"]))
	t.equal(live_summary.end_reason, "", "still live")
	var carried := []
	summed["events"].session_ended.connect(func(summary: FlockSessionSummary) -> void: carried.append(summary))
	await t.await_request(summed["provider"].end_session())
	await t.settle()
	t.equal(carried.size(), 1)
	if carried.size() == 1:
		t.check(carried[0] is FlockSessionSummary)
		t.equal((carried[0] as FlockSessionSummary).session_id, "s-sum")
		t.equal((carried[0] as FlockSessionSummary).end_reason, FlockAnalyticsSession.REASON_MANUAL)
	t.equal(summed["provider"].session_summary(), null, "ended, so none any more")
	_teardown(summed)

	t.test("Godot-52 — the late answer to one session's end leaves the next session's marker")
	var ends := _kit(t, ROOT + "/race-end")
	ends["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 200, "held": true, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-b"}'}]}
	await t.await_request(ends["provider"].start_session())
	ends["provider"].end_session()
	await t.settle()
	await t.await_request(ends["provider"].start_session())
	ends["http"].release_oldest()
	await t.settle()
	var crash := _next_launch_marker_after_kit(ends, 8181)
	t.equal(str(crash.get("session_id", "")), "s-b", "the live session's marker is still there")
	t.check(not FlockTerminationTracker.ended_cleanly(crash), "so a crash during it is still reported")
	_teardown(ends)

	t.test("Godot-53 — signing out while a start is in flight leaves no session")
	var ghost := _kit(t, ROOT + "/race-sign-out")
	ghost["http"].routes = {SESSIONS: [{"status": 200, "held": true, "text": '{"session_id":"s-ghost"}'}]}
	ghost["provider"].start_session()
	await t.settle()
	ghost["session"].clear()
	ghost["events"]._raise(ghost["events"].signed_out)
	await t.settle()
	ghost["http"].release_oldest()
	await t.settle()
	t.check(not ghost["provider"].has_session(), "the late reply makes no session for nobody")
	t.check(_next_launch_marker_after_kit(ghost, 8282).is_empty(), "and arms no marker")
	_teardown(ghost)

	t.test("Godot-53 — the next player signing in before the late reply gets a session of their own")
	var next := _kit(t, ROOT + "/race-next-player")
	next["http"].routes = {SESSIONS: [
		{"status": 200, "held": true, "text": '{"session_id":"s-p1"}'},
		{"status": 200, "text": '{"session_id":"s-p2"}'}]}
	next["provider"].start_session()
	await t.settle()
	next["session"].clear()
	next["events"]._raise(next["events"].signed_out)
	await t.settle()
	next["session"].adopt({"player_id": "p-2", "access_token": "access-2", "refresh_token": "refresh-2"}, "email")
	next["events"]._raise(next["events"].signed_in, [FlockAuthInfo.make("p-2", "email")])
	await t.settle()
	next["http"].release_oldest()
	await t.settle()
	t.equal(next["provider"].current_session_id(), "s-p2", "the first player's late session is not theirs")
	_teardown(next)

	t.test("A quit while a start is in flight keeps an earlier session's undelivered end")
	var quit := _kit(t, ROOT + "/race-quit")
	quit["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 200, "held": true, "text": '{"ok":true}'},
		{"status": 200, "held": true, "text": '{"session_id":"s-b"}'}]}
	await t.await_request(quit["provider"].start_session())
	quit["provider"].end_session()
	quit["provider"].start_session()
	await t.settle()
	quit["provider"]._shut_down_as_the_process_ends()
	var left := _next_launch_marker_after_kit(quit, 8383)
	t.equal(str(left.get("session_id", "")), "s-a", "the next launch still delivers s-a's end")
	_teardown(quit)

	await t.settle()
	_cleanup()


# ── Who a session belongs to, and what happens to its end ─────────────────────

func _session_ownership(t) -> void:
	_cleanup()

	t.test("Godot-54 — an expired sign-in ends the session, as a sign-out does")
	for signal_name in ["sign_in_expired", "signed_in"]:
		var kit := _kit(t, ROOT + "/expired-%s" % [signal_name])
		kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-expiring"}'}]}
		await t.await_request(kit["provider"].start_session())
		kit["session"].clear()
		if signal_name == "sign_in_expired":
			kit["events"]._raise(kit["events"].sign_in_expired)
		await t.settle()
		if signal_name == "sign_in_expired":
			t.check(not kit["provider"].has_session(), "the session ends with the sign-in")
		else:
			t.check(kit["provider"].has_session(), "the control: nothing raised, the session is still live")
		_teardown(kit)

	t.test("Godot-55 — a sign-out's session_end is the signed-out player's, not the next one's")
	var leaving := _kit(t, ROOT + "/end-player")
	leaving["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-p1"}'}]}
	await t.await_request(leaving["provider"].start_session())
	leaving["session"].clear()
	leaving["events"]._raise(leaving["events"].signed_out)
	await t.settle()
	var ended := _spooled_event(leaving["cache"], leaving["config"], "session_end")
	t.equal(str(ended.get("player_id", "")), "p-1", "the end is recorded for the player whose session it was")
	t.equal(str(ended.get("session_id", "")), "s-p1", "and for that session")
	_teardown(leaving)

	t.test("Godot-56 — a failed end is sent again when a newer session would overwrite it")
	var failed := _kit(t, ROOT + "/end-failed")
	failed["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 503, "text": '{"detail":{"code":"request.failed","message":"busy"}}'},
		{"status": 200, "text": '{"session_id":"s-b"}'},
		{"status": 200, "text": '{"ok":true}'}]}
	failed["http"].retry_base_delay_seconds = 0.0
	failed["http"].max_attempts = 1
	await t.await_request(failed["provider"].start_session())
	await t.await_request(failed["provider"].end_session())
	var ends_before: int = _patches_for(failed["http"], "s-a")
	await t.await_request(failed["provider"].start_session())
	await t.settle()
	t.check(_patches_for(failed["http"], "s-a") > ends_before,
		"s-a's end is sent again before s-b's marker takes its place")

	t.test("Godot-56 — the end sent again is the same request, with the time the session really ended")
	var again_bodies := _patch_bodies_for(failed["http"], "s-a")
	t.check(again_bodies.size() >= 2 and again_bodies[-1] == again_bodies[0], "the same ended_at and duration")
	t.equal(_spooled_termination(failed["cache"], failed["config"]), {},
		"and no app_termination is recorded mid-run")

	t.test("Godot-56 — an end that fails after a newer session armed is sent again then")
	var late := _kit(t, ROOT + "/end-fails-late")
	late["http"].max_attempts = 1
	late["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 503, "held": true, "text": '{"detail":{"code":"request.failed","message":"busy"}}'},
		{"status": 200, "text": '{"session_id":"s-b"}'},
		{"status": 200, "text": '{"ok":true}'}]}
	await t.await_request(late["provider"].start_session())
	late["provider"].end_session()
	await t.settle()
	await t.await_request(late["provider"].start_session())
	late["http"].release_oldest()
	await t.settle()
	t.equal(_patches_for(late["http"], "s-a"), 2, "the failed end is sent once more")
	_teardown(late)

	t.test("Godot-56 — an end erased by clear_local_data is not sent again")
	var erased := _kit(t, ROOT + "/end-erased")
	erased["http"].max_attempts = 1
	erased["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 503, "held": true, "text": '{"detail":{"code":"request.failed","message":"busy"}}'},
		{"status": 200, "text": '{"ok":true}'}]}
	await t.await_request(erased["provider"].start_session())
	erased["provider"].end_session()
	await t.settle()
	erased["provider"].clear_local_data()
	erased["http"].release_oldest()
	await t.settle()
	t.equal(_patches_for(erased["http"], "s-a"), 1, "the counter-case: nothing is sent for erased data")
	_teardown(erased)

	t.test("Godot-54 — the expired sign-in's end is sent, with reason sign_out")
	var expiring := _kit(t, ROOT + "/expired-end")
	expiring["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-exp"}'}, {"status": 200, "text": '{"ok":true}'}]}
	await t.await_request(expiring["provider"].start_session())
	expiring["session"].clear()
	expiring["events"]._raise(expiring["events"].sign_in_expired)
	await t.settle()
	t.equal(_patches_for(expiring["http"], "s-exp"), 1, "the end goes to the server")
	var expired_end := _spooled_event(expiring["cache"], expiring["config"], "session_end")
	t.equal(str((expired_end.get("properties", {}) as Dictionary).get("reason", "")), "sign_out", "as a sign-out's")
	_teardown(expiring)

	t.test("Godot-56 — an end that fails after a later end cleared the marker is sent again")
	var cleared := _kit(t, ROOT + "/end-fails-after-clear")
	cleared["http"].max_attempts = 1
	cleared["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 503, "held": true, "text": '{"detail":{"code":"request.failed","message":"busy"}}'},
		{"status": 200, "text": '{"session_id":"s-b"}'},
		{"status": 200, "text": '{"ok":true}'},
		{"status": 200, "text": '{"ok":true}'}]}
	await t.await_request(cleared["provider"].start_session())
	cleared["provider"].end_session()
	await t.settle()
	await t.await_request(cleared["provider"].start_session())
	await t.await_request(cleared["provider"].end_session())
	cleared["http"].release_oldest()
	await t.settle()
	t.equal(_patches_for(cleared["http"], "s-a"), 2, "s-a's end is not lost with the marker")
	_teardown(cleared)

	t.test("Godot-57 — a pause announced for one session is not resumed for the next")
	var swapped := _kit(t, ROOT + "/pause-swap")
	swapped["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-1"}'}, {"status": 200, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-2"}'}]}
	var pairs := [0, 0]
	swapped["events"].session_paused.connect(func() -> void: pairs[0] += 1)
	swapped["events"].session_resumed.connect(func() -> void: pairs[1] += 1)
	await t.await_request(swapped["provider"].start_session())
	swapped["provider"]._on_paused()
	await t.await_request(swapped["provider"].end_session())
	await t.await_request(swapped["provider"].start_session())
	swapped["provider"]._on_resumed(1.0)
	await t.settle()
	t.equal(pairs, [1, 0], "s-2 was never paused, so no resume is announced for it")
	_teardown(swapped)

	t.test("Godot-55 — a re-initialize's session_end is the session's player's")
	var reinit_dir := ROOT + "/reinit-player"
	var client := _client_with_fake_transport(t)
	var reinit_config := _start_game(client, API_KEY, reinit_dir)
	client._http.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-re"}'}]}
	await t.await_request(client.analytics.start_session())
	client.initialize(reinit_config)
	await t.settle()
	var reinit_end := _spooled_event(_cache_at(reinit_dir), reinit_config, "session_end")
	t.equal(str(reinit_end.get("player_id", "")), "p-1", "not left for whoever signs in next")
	t.equal(str((reinit_end.get("properties", {}) as Dictionary).get("reason", "")),
		FlockAnalyticsSession.REASON_RESTARTED, "and it ended as restarted, not as a quit")
	await _free_client(t, client)

	t.test("the counter-case: a game that really quits ends its session as quit")
	var quit_dir := ROOT + "/quit-reason"
	var quitting := _client_with_fake_transport(t)
	var quit_config := _start_game(quitting, API_KEY, quit_dir)
	quitting._http.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-quits"}'}]}
	await t.await_request(quitting.analytics.start_session())
	await _free_client(t, quitting)
	var quit_end := _spooled_event(_cache_at(quit_dir), quit_config, "session_end")
	t.equal(str((quit_end.get("properties", {}) as Dictionary).get("reason", "")),
		FlockAnalyticsSession.REASON_QUIT)

	t.test("Godot-57 — pause and resume are announced as a pair, and counted during a start")
	var paired := _kit(t, ROOT + "/pause-pair")
	paired["http"].routes = {SESSIONS: [{"status": 200, "held": true, "text": '{"session_id":"s-pp"}'}]}
	var announced := [0, 0]
	paired["events"].session_paused.connect(func() -> void: announced[0] += 1)
	paired["events"].session_resumed.connect(func() -> void: announced[1] += 1)
	paired["provider"].start_session()
	await t.settle()
	paired["provider"]._on_paused()
	paired["http"].release_oldest()
	await t.settle()
	paired["provider"]._on_resumed(1.0)
	await t.settle()
	t.equal(announced, [0, 0], "a pause begun during the start is not announced, nor its resume")
	t.equal(paired["provider"].session_summary().pause_count, 1, "but it is counted")
	paired["provider"]._on_paused()
	paired["provider"]._on_resumed(1.0)
	await t.settle()
	t.equal(announced, [1, 1], "the control: a live session's pause and resume are both announced")
	_teardown(paired)

	t.test("Godot-57 — a crash during a start records no crash note")
	var crashing := _kit(t, ROOT + "/crash-in-flight")
	crashing["http"].routes = {SESSIONS: [{"status": 200, "held": true, "text": '{"session_id":"s-c"}'}]}
	crashing["provider"].start_session()
	await t.settle()
	var before_crash: int = crashing["provider"].waiting_event_count()
	crashing["provider"]._on_crashed()
	t.equal(crashing["provider"].waiting_event_count(), before_crash, "nothing for a session not yet live")
	crashing["http"].release_oldest()
	await t.settle()
	_teardown(crashing)

	t.test("A player signing in over another ends the previous player's session")
	var switch := _kit(t, ROOT + "/player-switch")
	switch["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-p1"}'}, {"status": 200, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-p2"}'}]}
	await t.await_request(switch["provider"].start_session())
	switch["session"].adopt({"player_id": "p-2", "access_token": "a-2", "refresh_token": "r-2"}, "email")
	switch["events"]._raise(switch["events"].signed_in, [FlockAuthInfo.make("p-2", "email")])
	await t.settle()
	t.equal(_patches_for(switch["http"], "s-p1"), 1, "p-1's session is ended")
	t.equal(switch["provider"].current_session_id(), "s-p2", "and p-2 gets one of their own")
	switch["session"].adopt({"player_id": "p-2", "access_token": "a-3", "refresh_token": "r-3"}, "email")
	switch["events"]._raise(switch["events"].signed_in, [FlockAuthInfo.make("p-2", "email")])
	await t.settle()
	t.equal(switch["provider"].current_session_id(), "s-p2", "the control: the same player again ends nothing")
	_teardown(switch)

	_teardown(failed)

	t.test("Godot-56 — an end still being sent is not sent twice")
	var pending := _kit(t, ROOT + "/end-pending")
	pending["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 200, "held": true, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-b"}'}]}
	await t.await_request(pending["provider"].start_session())
	pending["provider"].end_session()
	await t.settle()
	await t.await_request(pending["provider"].start_session())
	await t.settle()
	t.equal(_patches_for(pending["http"], "s-a"), 1, "the counter-case: one end for s-a while its answer is pending")
	pending["http"].release_oldest()
	await t.settle()
	_teardown(pending)

	t.test("Godot-57 — ending a session whose start is in flight means it never goes live")
	var stopped := _kit(t, ROOT + "/end-in-flight")
	stopped["http"].routes = {SESSIONS: [{"status": 200, "held": true, "text": '{"session_id":"s-late"}'}]}
	stopped["provider"].start_session()
	await t.settle()
	await t.await_request(stopped["provider"].end_session())
	stopped["http"].release_oldest()
	await t.settle()
	t.check(not stopped["provider"].has_session(), "the late start makes nothing live")
	_teardown(stopped)

	t.test("Godot-57 — a heartbeat during a start writes no crash marker")
	var beat := _kit(t, ROOT + "/beat-in-flight")
	beat["http"].routes = {SESSIONS: [{"status": 200, "held": true, "text": '{"session_id":"s-slow"}'}]}
	beat["provider"].start_session()
	await t.settle()
	var tracker: FlockTerminationTracker = beat["provider"]._termination
	var written_before: Dictionary = tracker._last_written
	beat["pump"].heartbeat.emit()
	t.check(is_same(tracker._last_written, written_before), "no marker without a live session")
	beat["http"].release_oldest()
	await t.settle()
	written_before = tracker._last_written
	beat["pump"].heartbeat.emit()
	t.check(not is_same(tracker._last_written, written_before), "the control: once live, the heartbeat refreshes it")
	_teardown(beat)

	t.test("Godot-57 — coming back after a long absence during a start starts afresh")
	var away := _kit(t, ROOT + "/away-in-flight")
	away["config"].analytics_session_timeout_seconds = 30.0
	away["http"].routes = {SESSIONS: [
		{"status": 200, "held": true, "text": '{"session_id":"s-stale"}'},
		{"status": 200, "text": '{"session_id":"s-fresh"}'}]}
	away["provider"].start_session()
	await t.settle()
	away["provider"]._on_resumed(3600.0)
	await t.settle()
	away["http"].release_oldest()
	await t.settle()
	t.equal(away["provider"].current_session_id(), "s-fresh", "the start from before the absence is not adopted")
	_teardown(away)

	await t.settle()
	_cleanup()


## The bodies of the end requests the fake received for [param session_id], in order.
func _patch_bodies_for(http, session_id: String) -> Array:
	var bodies := []
	for sent in http.sent:
		if str(sent.get("url", "")).ends_with("/sessions/" + session_id):
			bodies.append(str(sent["body"]))
	return bodies


## How many end requests the fake received for [param session_id].
func _patches_for(http, session_id: String) -> int:
	var count := 0
	for sent in http.sent:
		if str(sent.get("url", "")).ends_with("/sessions/" + session_id):
			count += 1
	return count


# ── Termination ──────────────────────────────────────────────────────────────

func _termination(t) -> void:
	_cleanup()

	# Each launch is a real one: a folder of its own under the SAME files, its
	# lock held until it ends. Building the next launch over a fresh directory is
	# how this test goes wrong, and did on another engine — it would then be
	# asserting that an empty store is empty.
	const RUN_ONE := 1001
	const RUN_TWO := 1002

	t.test("C3 — a clean exit leaves nothing to report")
	var cache := _cache()
	var clean := _launch(cache, RUN_ONE)
	clean["tracker"].arm({"session_id": "s-1", "duration_seconds": 12.0})
	clean["tracker"].disarm()
	_crash(clean)
	t.check(_next_launch_marker(cache, RUN_TWO).is_empty(),
		"a disarmed marker must leave nothing behind")

	t.test("C3 — a crash leaves the session to be reported next launch")
	var crashed := _launch(cache, RUN_ONE)
	crashed["tracker"].arm({"session_id": "s-2", "duration_seconds": 34.0, "screens_viewed": 5})
	_crash(crashed)
	var relaunch := _launch(cache, RUN_TWO)
	var lost: Dictionary = relaunch["tracker"].take_unreported()
	t.check(not lost.is_empty(), "the crashed session must be found")
	t.equal(str(lost.get("session_id")), "s-2", "and named")
	t.equal(float(lost.get("duration_seconds", 0.0)), 34.0, "with what it had accumulated")
	t.check(not lost.has("_flock_run"),
		"the bookkeeping stamp must not be handed to the caller as session data")
	t.check(relaunch["tracker"].take_unreported().is_empty(),
		"and that launch is handed it once, not again")
	relaunch["launches"].release()

	t.test("C3 — a crashed session is reported exactly once")
	# The half that fails when the marker is answered but never erased.
	t.check(_next_launch_marker(cache, RUN_TWO).is_empty(),
		"reporting must erase the marker, or every launch reports the same crash forever")

	t.test("C3 — a second copy of the game never reports a running copy's session")
	# The defect launch folders exist for: two copies on one machine, the second
	# reading the first's live marker as a crash.
	var running := _launch(cache, RUN_ONE)
	running["tracker"].arm({"session_id": "s-running", "duration_seconds": 3.0})
	t.check(_next_launch_marker(cache, RUN_TWO).is_empty(),
		"a copy still running must not be reported as crashed by the copy beside it")
	_crash(running)
	t.equal(str(_next_launch_marker(cache, RUN_TWO).get("session_id", "")), "s-running",
		"the control: once it has ended, the next launch does report it")

	t.test("C3 — a marker written by THIS process is delivered as a clean end, never a crash")
	# Re-initializing the SDK lets go of the launch and starts another in the same
	# process. Without the run stamp the old launch's marker looked identical to a
	# crash, and the live sweep duly reported one that never happened. Skipping it
	# instead left that session open on the server for good: the shutdown before a
	# re-initialize sends nothing, it leaves the end for the next launch.
	var before_reinit := _launch(cache, RUN_ONE)
	before_reinit["tracker"].arm({"session_id": "s-live", "duration_seconds": 3.0})
	before_reinit["tracker"].mark_ended({"session_id": "s-live", "duration_seconds": 4.0})
	before_reinit["launches"].release()
	var same_process := _next_launch_marker(cache, RUN_ONE)
	t.equal(str(same_process.get("session_id", "")), "s-live",
		"the session a re-initialize ended is delivered by the launch after it")
	var armed_reinit := _launch(cache, RUN_ONE)
	armed_reinit["tracker"].arm({"session_id": "s-armed", "duration_seconds": 3.0})
	armed_reinit["launches"].release()
	var still_armed := _next_launch_marker(cache, RUN_ONE)
	t.check(FlockTerminationTracker.ended_cleanly(still_armed),
		"even one still armed (ending on quit turned off) is a clean end, not a crash")
	var other_process := _launch(cache, RUN_ONE)
	other_process["tracker"].arm({"session_id": "s-other", "duration_seconds": 3.0})
	other_process["launches"].release()
	var from_elsewhere := _next_launch_marker(cache, RUN_TWO)
	t.equal(str(from_elsewhere.get("session_id", "")), "s-other",
		"the control: the same marker from another process is reported")
	t.check(not FlockTerminationTracker.ended_cleanly(from_elsewhere),
		"and as the crash it is")

	t.test("C3 — with collection off, an ended launch's lost session is dropped, not kept to read every launch")
	var quiet := _launch(cache, RUN_ONE, FlockConfig.game_key_of(API_URL, API_KEY))
	quiet["tracker"].arm({"session_id": "s-quiet", "duration_seconds": 3.0})
	_crash(quiet)
	var off_kit := _kit(t, ROOT)
	off_kit["config"].analytics_enabled = false
	off_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	off_kit["provider"]._report_lost_session()
	await t.settle()
	t.equal(off_kit["http"].count(SESSIONS), 0, "nothing is reported while collection is off")
	t.check(_next_launch_marker_after_kit(off_kit, RUN_TWO).is_empty(),
		"and the session is not left for a later launch to read again")
	_teardown(off_kit)

	t.test("C3 — the heartbeat refreshes an armed marker, so a crash loses at most one interval")
	var live := _launch(cache, RUN_ONE)
	live["tracker"].arm({"session_id": "s-3", "duration_seconds": 1.0})
	live["tracker"].refresh({"session_id": "s-3", "duration_seconds": 61.0})
	_crash(live)
	t.equal(float(_next_launch_marker(cache, RUN_TWO).get("duration_seconds", 0.0)), 61.0,
		"the refreshed value is what survives")

	t.test("C3 — refreshing without arming invents nothing")
	# A marker written by a refresh that never armed would manufacture a crash
	# report for a session that is ending cleanly.
	var unarmed := _launch(cache, RUN_ONE)
	t.check(not unarmed["tracker"].refresh({"session_id": "s-4"}), "refusing to refresh")
	_crash(unarmed)
	t.check(_next_launch_marker(cache, RUN_TWO).is_empty(), "nothing was written")

	t.test("C3 — a process never reports its OWN armed marker")
	var mine := _launch(cache, RUN_ONE)
	mine["tracker"].arm({"session_id": "s-5"})
	t.check(mine["tracker"].take_unreported().is_empty(),
		"a marker found after arming belongs to this run, and reporting it invents a crash")
	mine["tracker"].disarm()
	_crash(mine)

	t.test("C3 — the crash marker is state and survives a version bump")
	var bumped := _launch(cache, RUN_ONE)
	bumped["tracker"].arm({"session_id": "s-6", "duration_seconds": 5.0})
	_crash(bumped)
	cache.store().prune_other_versions("gv-77")
	t.check(not _next_launch_marker(cache, RUN_TWO).is_empty(),
		"a build that crashed and then shipped an update must still report the lost session")

	await t.settle()
	_cleanup()


# ── The heartbeat makes no network call ──────────────────────────────────────

func _heartbeat_makes_no_call(t) -> void:
	_cleanup()

	t.test("C3 — a heartbeat with an empty spool issues no request")
	# On another engine this claim was guarded by `Requests.Num() >= CallsBefore`,
	# which can never fail because the array only grows. Exact equality is the
	# only form that can see the bug.
	var kit := _kit(t)
	var provider = kit["provider"]
	kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-1"}'}]}
	var started = await t.await_request(provider.start_session())
	t.check(started.ok, "session started")
	await t.settle()

	var before: int = kit["http"].calls.size()
	kit["pump"].heartbeat.emit()
	await t.settle()
	var after: int = kit["http"].calls.size()
	t.equal(after, before,
		"a heartbeat issued %d request(s); it must issue none" % [after - before])

	t.test("C3 — shutting down disarms the marker, so the next launch reports no crash")
	# The bug this exists for: every sweep run was reporting a crash that had not
	# happened, because the previous run exited with a live session still marked.
	# A clean shutdown has to leave nothing behind.
	provider._shutdown()
	var left := _next_launch_marker_after_kit(kit, 4242)
	t.check(not left.is_empty(),
		"a clean quit cannot reliably send, so the end is left for the next launch")
	t.check(FlockTerminationTracker.ended_cleanly(left),
		"and is flagged CLEAN — reporting it as a crash would be a bug of its own")

	t.test("C3 — a crash and a clean quit are told apart")
	# Both leave a marker; only one of them is a crash. Collapsing the two would
	# tell a developer their game crashed every time it quit properly.
	var crash_cache := FlockCache.new(FlockSnapshotStore.new(ROOT + "/crash"),
		func() -> bool: return false)
	var died := _launch(crash_cache, 7001)
	died["tracker"].arm({"session_id": "s-crash"})
	_crash(died)
	var found_crash := _next_launch_marker(crash_cache, 7002)
	t.check(not found_crash.is_empty(), "the crashed session is found")
	t.check(not FlockTerminationTracker.ended_cleanly(found_crash),
		"and is NOT flagged clean")

	t.test("C3 — shutting down twice reports one session end")
	# Reachable in normal operation: the pump raises it from _exit_tree and the
	# client calls it directly, deliberately.
	# Settled BEFORE connecting: the hub emits deferred, so the first shutdown's
	# session_ended is still in flight here and would be counted as the second
	# one's — the test would then pass for a broken implementation and fail for a
	# correct one, which is how it first behaved.
	await t.settle()
	var ends := [0]
	kit["events"].session_ended.connect(func(_s): ends[0] += 1)
	provider._shutdown()
	await t.settle()
	t.equal(ends[0], 0, "a second shutdown must not report the session again")

	t.test("C3 — a session end that FAILS is kept for the next launch")
	# The canonical SDK states this rule in its own source: spool first, clear
	# after, because clearing first loses the session when the send fails. The
	# first version of end_session() here cleared first and had exactly that hole
	# — a transient failure and the session end existed nowhere.
	var fail_kit := _kit(t)
	fail_kit["http"].routes = {
		SESSIONS: [{"status": 200, "text": '{"session_id":"s-keep"}'},
			{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}],
	}
	var opened = await t.await_request(fail_kit["provider"].start_session())
	t.check(opened.ok, "a session to end")
	var lost_end = await t.await_request(fail_kit["provider"].end_session())
	t.check(not lost_end.ok, "the end could not be delivered")
	var kept_marker := _next_launch_marker_after_kit(fail_kit, 5150)
	t.check(not kept_marker.is_empty(),
		"an undeliverable session end must survive for the next launch, not vanish")
	t.equal(str(kept_marker.get("session_id")), "s-keep", "and name the session it belongs to")
	t.check(FlockTerminationTracker.ended_cleanly(kept_marker),
		"flagged clean, so it reports as a late session rather than a crash")
	_teardown(fail_kit)
	_cleanup()

	t.test("C3 — a session end that SUCCEEDS clears the marker")
	var ok_kit := _kit(t)
	ok_kit["http"].routes = {
		SESSIONS: [{"status": 200, "text": '{"session_id":"s-done"}'},
			{"status": 200, "text": '{"ok":true}'}],
	}
	await t.await_request(ok_kit["provider"].start_session())
	var delivered_end = await t.await_request(ok_kit["provider"].end_session())
	t.check(delivered_end.ok, "the end was delivered")
	t.check(_next_launch_marker_after_kit(ok_kit, 5151).is_empty(),
		"and nothing is left for the next launch to re-report")
	_teardown(ok_kit)
	_cleanup()

	t.test("C3 — a session end answered by an empty 200 keeps the marker")
	# A proxy or a captive portal can answer for the server; the server itself always
	# sends {"ok": true}, so an empty success says nothing about whether the end arrived.
	var empty_kit := _kit(t)
	empty_kit["http"].routes = {
		SESSIONS: [{"status": 200, "text": '{"session_id":"s-empty"}'},
			{"status": 200, "text": ""}],
	}
	await t.await_request(empty_kit["provider"].start_session())
	var empty_end = await t.await_request(empty_kit["provider"].end_session())
	t.equal(empty_end.error_code(), FlockError.INVALID_RESPONSE, "the end is not reported as delivered")
	t.equal(str(_next_launch_marker_after_kit(empty_kit, 5152).get("session_id")), "s-empty",
		"and it is left for the next launch to deliver")
	_teardown(empty_kit)
	_cleanup()

	t.test("C3 — backgrounding drains the spool")
	# The last reliable chance on a platform that can kill a backgrounded app
	# without giving it another frame.
	var pause_kit := _kit(t)
	pause_kit["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	pause_kit["provider"].record_event("before_background")
	t.equal(pause_kit["provider"].waiting_event_count(), 1, "one spooled")
	pause_kit["pump"].simulate_background()
	await t.settle()
	await t.settle()
	t.equal(pause_kit["provider"].waiting_event_count(), 0,
		"going to the background must drain, not wait for the next interval tick")
	_teardown(pause_kit)
	_cleanup()

	t.test("C3 — signing out ends the session")
	# Left running it would attribute the next player's play to the previous one —
	# the same cross-player hazard the write queue is scoped against.
	var out_kit := _kit(t)
	out_kit["http"].routes = {
		SESSIONS: [{"status": 200, "text": '{"session_id":"s-out"}'},
			{"status": 200, "text": '{"ok":true}'}],
	}
	await t.await_request(out_kit["provider"].start_session())
	t.check(out_kit["provider"].has_session(), "a session to lose")
	out_kit["events"]._raise(out_kit["events"].signed_out)
	await t.settle()
	await t.settle()
	t.check(not out_kit["provider"].has_session(),
		"a signed-out player's session must not stay open")
	_teardown(out_kit)
	_cleanup()

	t.test("C3 — an end carries WHY it ended")
	var reasons := FlockAnalyticsSession.begin(1, "")
	t.equal(reasons.end_reason, "", "running sessions have no reason yet")
	t.check(reasons.mark_ended(FlockAnalyticsSession.REASON_TIMEOUT), "ended")
	t.equal(reasons.end_reason, FlockAnalyticsSession.REASON_TIMEOUT, "the reason is kept")
	t.equal(str(reasons.to_summary()["end_reason"]), FlockAnalyticsSession.REASON_TIMEOUT,
		"and reaches the summary a game receives")
	t.check(not reasons.mark_ended(FlockAnalyticsSession.REASON_QUIT),
		"a second end is still refused")
	t.equal(reasons.end_reason, FlockAnalyticsSession.REASON_TIMEOUT,
		"and must not overwrite the reason the session actually ended for")

	t.test("C3 — an OS kill while backgrounded is not a crash")
	# Mobile platforms reclaim backgrounded processes as routine memory
	# management. Counting that as a fault inflates a crash rate with events
	# nobody can act on, which is why the two are classified apart.
	var kill_cache := FlockCache.new(FlockSnapshotStore.new(ROOT + "/kill"),
		func() -> bool: return false)
	var backgrounded := _launch(kill_cache, 8001)
	backgrounded["tracker"].arm({"session_id": "s-bg"})
	backgrounded["tracker"].note_backgrounded(true)
	_crash(backgrounded)
	var bg_marker := _next_launch_marker(kill_cache, 8002)
	t.equal(FlockTerminationTracker.classify(bg_marker),
		FlockTerminationTracker.CLASS_BACKGROUND_KILL, "killed while backgrounded")

	var fg_cache := FlockCache.new(FlockSnapshotStore.new(ROOT + "/fg"),
		func() -> bool: return false)
	var foreground := _launch(fg_cache, 8003)
	foreground["tracker"].arm({"session_id": "s-fg"})
	_crash(foreground)
	var fg_marker := _next_launch_marker(fg_cache, 8004)
	t.equal(FlockTerminationTracker.classify(fg_marker),
		FlockTerminationTracker.CLASS_ABNORMAL,
		"a session that died in the foreground IS a crash")

	var clean_cache := FlockCache.new(FlockSnapshotStore.new(ROOT + "/cl"),
		func() -> bool: return false)
	var tidy := _launch(clean_cache, 8005)
	tidy["tracker"].arm({"session_id": "s-cl"})
	tidy["tracker"].note_quit()
	tidy["tracker"].mark_ended({"session_id": "s-cl"})
	tidy["launches"].release()
	t.equal(FlockTerminationTracker.classify(_next_launch_marker(clean_cache, 8006)),
		FlockTerminationTracker.CLASS_CLEAN, "and a clean end is neither")

	t.test("C3 — but the heartbeat does record locally")
	t.check(provider.waiting_event_count() > 0, "a heartbeat event was spooled")

	t.test("C3 — a flush with an empty spool also issues no request")
	provider.clear_local_data()
	var quiet: int = kit["http"].calls.size()
	kit["pump"].flush_due.emit()
	await t.settle()
	t.equal(kit["http"].calls.size(), quiet, "nothing to drain, nothing to send")

	_teardown(kit)
	await t.settle()
	_cleanup()


# ── Draining ─────────────────────────────────────────────────────────────────

func _sending_waiting_events(t) -> void:
	_cleanup()

	t.test("C2 — a successful drain sends a batch and empties the spool")
	var kit := _kit(t)
	var provider = kit["provider"]
	kit["http"].routes = {
		EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":2}'}],
		LOGS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}],
	}
	provider.record_event("a")
	provider.record_event("b")
	provider.log_debug("note")
	t.equal(provider.waiting_event_count(), 3, "three spooled")
	var delivered = await t.await_request(provider.flush())
	t.check(delivered.ok, "flush succeeded")
	t.equal(delivered.value.sent, 3, "three delivered")
	t.equal(provider.waiting_event_count(), 0, "spool emptied")
	t.check(kit["http"].calls.has(EVENTS_BATCH), "the batch route was used, not the single one")
	t.check(not kit["http"].calls.has(EVENTS_SINGLE),
		"a batch must not be sent one event at a time")

	t.test("a flush joined while one is running is the caller's own, and cancelling it ends nothing else")
	var joined_kit := _kit(t)
	var joining = joined_kit["provider"]
	joined_kit["http"].routes = {EVENTS_BATCH: [{"status": 200, "held": true, "text": '{"ok":true,"count":1}'}]}
	joining.record_event("a")
	var first: FlockRequest = joining.flush()
	var second: FlockRequest = joining.flush()
	t.check(first != second, "each caller has a handle of its own")
	second.cancel()
	var third: FlockRequest = joining.flush()
	await t.settle()
	joined_kit["http"].release()
	var first_result: FlockResult = await t.await_request(first)
	var third_result: FlockResult = await t.await_request(third)
	t.check(first_result.ok, "the running flush is not cancelled by another caller")
	t.check(third_result.ok and third_result.value.sent == 1,
		"a flush after one caller cancelled still joins the running one")
	t.equal(joined_kit["http"].count(EVENTS_BATCH), 1, "and one batch went out")

	t.test("C2 — an event still waiting for a player is NOT sent")
	# The route answers 404 for an empty player_id, which the classifier reads as
	# a permanent refusal and drops — so the event a player recorded before
	# signing in would be destroyed by the drain meant to deliver it once they
	# did. Measured on the live sweep, seven times in one run.
	var pre := _kit(t)
	pre["session"].clear()
	pre["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	pre["provider"].record_event("recorded_before_sign_in")
	t.equal(pre["provider"].waiting_event_count(), 1, "spooled while signed out")
	var held = await t.await_request(pre["provider"].flush())
	t.check(held.ok, "the flush completes")
	t.equal(held.value.sent, 0, "nothing was sent")
	t.equal(pre["provider"].waiting_event_count(), 1,
		"an unattributed event must be HELD, never sent and dropped")
	t.check(not pre["http"].calls.has(EVENTS_BATCH),
		"and no request was spent on something the server would refuse")
	_teardown(pre)
	_cleanup()

	t.test("C2 — a transaction is not gated on analytics consent")
	# A transaction record is part of the commercial record of a purchase, not
	# behavioural telemetry, and is kept under a different basis. Gating it means
	# a player who opted out of analytics silently stops generating the records a
	# refund or a dispute is resolved from. The canonical SDK states the same
	# exemption; the master switch still applies.
	var txn_kit := _kit(t)
	txn_kit["http"].routes = {TRANSACTIONS: [
		{"status": 200, "text": '{"ok":true,"transaction_id":"01TXN"}'}]}
	txn_kit["provider"].withdraw_consent()
	t.check(not txn_kit["provider"].is_collecting(), "consent withdrawn")
	var still = await t.await_request(txn_kit["provider"].record_transaction(4.99, "USD"))
	t.check(still.ok, "a transaction is still recorded (%s)" % [still.error_code()])
	t.check(not txn_kit["provider"].record_event("gated"),
		"while ordinary telemetry is refused, in the same breath")

	t.test("C2 — but the master switch stops even a transaction")
	txn_kit["config"].analytics_enabled = false
	var blocked = await t.await_request(txn_kit["provider"].record_transaction(1.0, "USD"))
	t.check(not blocked.ok, "analytics disabled entirely refuses it")
	txn_kit["config"].analytics_enabled = true

	t.test("C2 — a negative transaction amount is refused locally")
	var negative = await t.await_request(txn_kit["provider"].record_transaction(-1.0, "USD"))
	t.check(not negative.ok, "refused")
	t.equal(negative.error_code(), FlockError.INVALID_ARGUMENT, "with the argument code")

	t.test("a transaction detail with an unknown name is refused, naming it and the allowed ones")
	var count_before: int = txn_kit["http"].count(TRANSACTIONS)
	var misspelled = await t.await_request(txn_kit["provider"].record_transaction(1.0, "USD", {"shop_item": "si-1"}))
	t.equal(misspelled.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(misspelled.error.message.contains("shop_item"), "names the key: " + misspelled.error.message)
	t.check(misspelled.error.hint().contains("shop_item_id"), "lists the allowed keys: " + misspelled.error.hint())
	t.equal(txn_kit["http"].count(TRANSACTIONS), count_before, "and nothing was sent")
	t.test("the counter-case: every allowed key is sent")
	var every := {"quantity": 2, "transaction_type": "Refund", "status": "Purchased", "shop_item_id": "si-1",
		"payment_provider": "steam", "external_transaction_id": "x-1", "currency_id": "c-1"}
	var all_keys = await t.await_request(txn_kit["provider"].record_transaction(1.0, "USD", every))
	t.check(all_keys.ok, "accepted (%s)" % [all_keys.error_code()])
	var sent_keys: Dictionary = JSON.parse_string(txn_kit["http"].bodies[TRANSACTIONS])
	t.equal(int(sent_keys.get("quantity", 0)), 2, "quantity is sent")
	for key in every:
		if key != "quantity":
			t.equal(str(sent_keys.get(key)), str(every[key]), "%s is sent" % [key])

	t.test("C2 — a transaction needs its currency")
	var sent_before: int = txn_kit["http"].count(TRANSACTIONS)
	var no_currency = await t.await_request(txn_kit["provider"].record_transaction(1.0, ""))
	t.equal(no_currency.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(txn_kit["http"].count(TRANSACTIONS), sent_before, "and nothing was sent")

	t.test("C2 — a transaction's type and status default to a purchase that went through")
	await t.await_request(txn_kit["provider"].record_transaction(2.5, "USD"))
	var plain: Dictionary = JSON.parse_string(txn_kit["http"].bodies[TRANSACTIONS])
	t.equal(plain["transaction_type"], FlockAnalyticsProvider.TRANSACTION_PURCHASE)
	t.equal(plain["status"], FlockAnalyticsProvider.STATUS_PURCHASED)
	t.equal(int(plain["quantity"]), 1)
	t.equal(plain["currency_code"], "USD")
	for absent in ["shop_item_id", "payment_provider", "external_transaction_id", "currency_id"]:
		t.check(not plain.has(absent), "%s is left out when not given" % [absent])

	t.test("C2 — every other field of a transaction goes in its details, under its wire name")
	var details := {"shop_item_id": "si-1", "quantity": 3, "transaction_type": "refund",
		"status": "Refunded", "payment_provider": "steam", "external_transaction_id": "ext-1",
		"currency_id": "cur-1"}
	await t.await_request(txn_kit["provider"].record_transaction(2.5, "USD", details))
	var detailed: Dictionary = JSON.parse_string(txn_kit["http"].bodies[TRANSACTIONS])
	for key in details:
		t.equal(str(FlockProviderBase._normalize(detailed.get(key))), str(details[key]), key)
	_teardown(txn_kit)
	_cleanup()

	t.test("C2 — a caller-supplied stack trace wins over a captured one")
	# Whoever caught the failure was there; capturing here would describe this
	# method's own call site instead.
	var trace_kit := _kit(t)
	t.check(trace_kit["provider"].log_exception(
		"caught", "boom", "E_BOOM", {"where": "combat"}, {"build": "42"},
		"game.gd:10 in fire()"), "spooled")
	var logged: FlockSpooledEvent = trace_kit["provider"]._spool.take(
		FlockSpooledEvent.KIND_LOG, 1)[0]
	var log_data: Dictionary = logged.body["data"]
	t.equal(str(log_data["error_traceback"]), "game.gd:10 in fire()",
		"the caller's trace is what is sent")
	t.equal(str(log_data["error_code"]), "E_BOOM", "error_code carried")
	t.check(log_data.has("error_data") and log_data.has("extra_data"),
		"error_data and extra_data are two fields, not one")
	t.equal(str((log_data["error_data"] as Dictionary)["where"]), "combat", "fault detail")
	t.equal(str((log_data["extra_data"] as Dictionary)["build"]), "42", "game context")
	_teardown(trace_kit)
	_cleanup()

	t.test("C2 — a logic error takes the message, the error's message and its code first, as an exception does")
	var logic_kit := _kit(t)
	t.check(logic_kit["provider"].log_logic_error("wrong turn", "went left", "E_LEFT", "x > 0"), "kept")
	var logic: FlockSpooledEvent = logic_kit["provider"]._spool.take(FlockSpooledEvent.KIND_LOG, 1)[0]
	var logic_data: Dictionary = logic.body["data"]
	t.equal(str(logic_data["error_message"]), "went left")
	t.equal(str(logic_data["error_code"]), "E_LEFT")
	t.equal(str(logic_data["logical_expression"]), "x > 0")
	_teardown(logic_kit)
	_cleanup()

	t.test("C2 — a failed drain keeps everything")
	# The rule that makes the spool worth having: a send that fails must not be
	# the thing that loses the data.
	_teardown(kit)
	_cleanup()
	var kit2 := _kit(t)
	kit2["http"].routes = {EVENTS_BATCH: [
		{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]}
	kit2["provider"].record_event("kept")
	var failed = await t.await_request(kit2["provider"].flush())
	t.check(failed.ok, "a flush that could not deliver is not itself a failure")
	t.equal(failed.value.sent, 0, "nothing delivered")
	t.check(failed.value.nothing_lost(), "and nothing dropped: it is kept for a later flush")
	t.equal(kit2["provider"].waiting_event_count(), 1,
		"an undeliverable event must stay on disk, not be dropped")

	t.test("C2 — an unanswered failure does not spend the attempt budget")
	# The offline latch lapses every 30 seconds, so an idle game retries twice a
	# minute. A budget counting those would discard a player's events in under
	# half an hour on a plane.
	var entry: FlockSpooledEvent = kit2["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 1)[0]
	t.equal(entry.attempts, 0, "a failure that never reached the server costs nothing")

	t.test("C2 — a refused batch IS dropped")
	_teardown(kit2)
	_cleanup()
	var kit3 := _kit(t)
	# Copied off the live backend: this is what a malformed batch really answers.
	kit3["http"].routes = {EVENTS_BATCH: [{"status": 422, "text":
		'{"detail":{"code":"request.validation_failed","message":"body.events.0.player_id: Input should be a valid string"}}'}]}
	kit3["provider"].record_event("malformed")
	var refused = await t.await_request(kit3["provider"].flush())
	t.check(refused.ok, "the flush completes")
	t.equal(refused.value.sent, 0, "nothing was delivered")
	t.equal(refused.value.refused, 1, "the flush reports the entry it dropped")
	t.check(refused.value.first_refusal.contains("422"), "and why: %s" % [refused.value.first_refusal])
	t.equal(kit3["provider"].waiting_event_count(), 0,
		"an entry the server refuses can never succeed and must not wedge the spool")

	t.test("C2 — a 401 is not a refusal and the entry is kept")
	_teardown(kit3)
	_cleanup()
	var kit4 := _kit(t)
	kit4["http"].routes = {EVENTS_BATCH: [{"status": 401, "text": '{"detail":"Missing token."}'}]}
	kit4["provider"].record_event("retry-me")
	await t.await_request(kit4["provider"].flush())
	t.equal(kit4["provider"].waiting_event_count(), 1,
		"a 401 clears on the next sign-in; dropping the entry throws away recoverable data")

	_teardown(kit4)
	await t.settle()
	_cleanup()


# ── The queue keeps what the server would take ───────────────────────────────

func _queue_correctness(t) -> void:
	_cleanup()

	t.test("G3 — a batch refused for what it holds is sent again one entry at a time")
	# One entry can make the server refuse the whole body (422 for one malformed
	# event). Dropping the batch threw away the entries it would have taken.
	var kit := _kit(t)
	kit["http"].routes = {EVENTS_BATCH: [
		{"status": 422, "text": '{"detail":{"code":"request.validation_failed","message":"body.events.1: bad"}}'},
		{"status": 200, "text": '{"ok":true,"count":1}'},
		{"status": 422, "text": '{"detail":{"code":"request.validation_failed","message":"body.events.0: bad"}}'},
		{"status": 200, "text": '{"ok":true,"count":1}'},
	]}
	kit["provider"].record_event("first")
	kit["provider"].record_event("the_bad_one")
	kit["provider"].record_event("third")
	var flushed: FlockResult = await t.await_request(kit["provider"].flush())
	var report: FlockFlushResult = flushed.value
	t.equal(report.sent, 2, "the two entries the server takes alone are delivered")
	t.equal(report.refused, 1, "only the entry refused alone is dropped")
	t.check(report.first_refusal.contains("422") and report.first_refusal.contains("request.validation_failed"), "and the report says why, with the code: %s" % [report.first_refusal])
	t.check(not report.nothing_lost(), "nothing_lost() reads the drop")
	t.equal(kit["provider"].waiting_event_count(), 0, "nothing is left queued")
	t.equal(kit["http"].count(EVENTS_BATCH), 4, "one batch send, then one send per entry")
	t.check(kit["http"].sent[2]["body"].contains("the_bad_one") and not kit["http"].sent[2]["body"].contains("third"),
		"the entry refused alone was sent alone")
	_teardown(kit)
	_cleanup()

	t.test("G3 — a refusal that is not about the content is not split (the counter-case)")
	# 404 analytics.player_not_found is about the batch's player, whom every entry
	# shares, so sending them apart would only repeat the refusal.
	var whole := _kit(t)
	whole["http"].routes = {EVENTS_BATCH: [{"status": 404, "text":
		'{"detail":{"code":"analytics.player_not_found","message":"Player not found"}}'}]}
	whole["provider"].record_event("a")
	whole["provider"].record_event("b")
	var whole_report: FlockFlushResult = (await t.await_request(whole["provider"].flush())).value
	t.equal(whole["http"].count(EVENTS_BATCH), 1, "one send")
	t.equal(whole_report.refused, 2, "and both dropped, reported")
	_teardown(whole)
	_cleanup()

	t.test("G3 — a failure while sending one at a time keeps the rest")
	var stops := _kit(t)
	stops["http"].max_attempts = 1
	stops["http"].routes = {EVENTS_BATCH: [
		{"status": 400, "text": '{"detail":{"code":"request.bad","message":"bad"}}'},
		{"status": 200, "text": '{"ok":true,"count":1}'},
		{"status": 503, "text": '{"detail":"down"}'},
	]}
	stops["provider"].record_event("one")
	stops["provider"].record_event("two")
	stops["provider"].record_event("three")
	var stop_report: FlockFlushResult = (await t.await_request(stops["provider"].flush())).value
	t.equal(stop_report.sent, 1, "the first went alone")
	t.equal(stop_report.refused, 0, "a server failure drops nothing")
	t.equal(stops["provider"].waiting_event_count(), 2, "the entry that met it and the one after it are kept")
	t.equal(stops["http"].count(EVENTS_BATCH), 3, "and nothing is sent after the failure")
	_teardown(stops)
	_cleanup()

	t.test("G3 — one player's events are never sent with another's")
	# The server checks every event's player and refuses the whole batch for one it
	# cannot find, so a deleted player's events cost everyone else's.
	var mixed := _kit(t)
	mixed["http"].routes = {EVENTS_BATCH: [
		{"status": 200, "text": '{"ok":true,"count":2}'},
		{"status": 404, "text": '{"detail":{"code":"analytics.player_not_found","message":"Player not found"}}'},
	]}
	mixed["provider"].record_event("p1_first")
	mixed["provider"]._spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT,
		{"player_id": "p-deleted", "event_name": "deleted_players", "timestamp": "2026-01-01T00:00:00Z", "properties": {}}))
	mixed["provider"].record_event("p1_second")
	var mixed_report: FlockFlushResult = (await t.await_request(mixed["provider"].flush())).value
	t.equal(mixed["http"].count(EVENTS_BATCH), 2, "two batches, one per player")
	var first_body: String = mixed["http"].sent[0]["body"]
	t.check(first_body.contains("p1_first") and first_body.contains("p1_second") and not first_body.contains("p-deleted"),
		"the first batch holds the first player's events only: " + first_body)
	t.equal(mixed_report.sent, 2, "the first player's events are delivered")
	t.equal(mixed_report.refused, 1, "only the deleted player's is dropped")
	_teardown(mixed)
	_cleanup()

	t.test("G3 — a batch given up after its answered failures is reported")
	var spent := _kit(t)
	spent["http"].max_attempts = 1
	spent["http"].routes = {EVENTS_BATCH: [{"status": 503, "text": '{"detail":"down"}'}]}
	spent["provider"].record_event("worn_out")
	spent["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 1)[0].attempts = FlockAnalyticsProvider._MAX_SEND_ATTEMPTS - 1
	var spent_report: FlockFlushResult = (await t.await_request(spent["provider"].flush())).value
	t.equal(spent_report.refused, 1, "dropped at the budget, and counted")
	t.check(spent_report.first_refusal.contains("given up"), "with why: " + spent_report.first_refusal)
	_teardown(spent)
	_cleanup()

	t.test("G3 — a 401 spends no attempt")
	var key := _kit(t)
	key["http"].routes = {EVENTS_BATCH: [{"status": 401, "text": '{"detail":{"code":"game.invalid_api_key","message":"bad key"}}'}]}
	key["provider"].record_event("kept")
	await t.await_request(key["provider"].flush())
	t.equal(key["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 1)[0].attempts, 0,
		"a 401 is about the key or the sign-in, not the server failing")
	_teardown(key)
	_cleanup()

	t.test("G3 — a 200 or a 204 with an empty body keeps the batch")
	# A proxy or a captive portal answering for the server: nothing says the events arrived.
	var empty := _kit(t)
	empty["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": ""}, {"status": 204, "text": ""},
		{"status": 200, "text": '{"ok":true,"count":1}'}]}
	empty["provider"].record_event("kept_through_an_empty_answer")
	var empty_report: FlockFlushResult = (await t.await_request(empty["provider"].flush())).value
	t.equal(empty_report.sent, 0, "an empty 200 is not a delivery")
	t.equal(empty["provider"].waiting_event_count(), 1, "and the event is still waiting")
	await t.await_request(empty["provider"].flush())
	t.equal(empty["provider"].waiting_event_count(), 1, "an empty 204 keeps it too")
	var real_report: FlockFlushResult = (await t.await_request(empty["provider"].flush())).value
	t.equal(real_report.sent, 1, "the server's own answer delivers it")
	t.equal(empty["provider"].waiting_event_count(), 0)
	_teardown(empty)
	_cleanup()

	t.test("G3 — the periodic flush waits longer after each failure the server answered")
	var wait := _kit(t)
	wait["config"].analytics_event_buffer_flush_interval_seconds = 10.0
	wait["http"].max_attempts = 1
	wait["http"].routes = {EVENTS_BATCH: [{"status": 503, "text": '{"detail":"down"}'}]}
	var provider = wait["provider"]
	provider.record_event("during_an_outage")
	await _periodic_flush(t, provider)
	t.equal(provider._flush_wait_seconds, 20.0, "doubled from the interval")
	var sends: int = wait["http"].count(EVENTS_BATCH)
	provider._on_flush_due()
	await t.settle()
	t.equal(wait["http"].count(EVENTS_BATCH), sends, "and the next interval inside the wait sends nothing")
	provider._next_interval_flush_at_msec = 0
	await _periodic_flush(t, provider)
	t.equal(provider._flush_wait_seconds, 40.0, "doubled again")
	provider._flush_wait_seconds = 800.0
	provider._next_interval_flush_at_msec = 0
	await _periodic_flush(t, provider)
	t.equal(provider._flush_wait_seconds, FlockAnalyticsProvider._MAX_FLUSH_WAIT_SECONDS, "never past the most")

	t.test("G3 — a failure nobody answered leaves the wait, a delivery ends it")
	wait["http"].routes = {EVENTS_BATCH: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]}
	provider._flush_wait_seconds = 40.0
	provider._next_interval_flush_at_msec = 0
	await _periodic_flush(t, provider)
	t.equal(provider._flush_wait_seconds, 40.0, "offline spent nothing on the server: unchanged")
	# Delivered by a flush that is not the interval's (a pause, a sign-in, the
	# game's own): the wait and its deadline end there too.
	wait["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	provider._next_interval_flush_at_msec = Time.get_ticks_msec() + 900000
	var delivered: FlockFlushResult = (await t.await_request(provider.flush())).value
	t.equal(delivered.sent, 1, "the game's own flush delivered it")
	t.equal(provider._flush_wait_seconds, 0.0, "delivered: back to every interval")
	t.check(provider._next_interval_flush_at_msec <= Time.get_ticks_msec(), "and the deadline ended with it")
	provider.record_event("after_the_outage")
	var before_tick: int = wait["http"].count(EVENTS_BATCH)
	await _periodic_flush(t, provider)
	t.equal(wait["http"].count(EVENTS_BATCH), before_tick + 1, "so the next interval sends at once")

	t.test("G3 — an empty queue ends the wait's deadline")
	provider._flush_wait_seconds = 900.0
	provider._next_interval_flush_at_msec = Time.get_ticks_msec() + 900000
	provider._on_flush_due()
	t.equal(provider._next_interval_flush_at_msec, 0, "nothing queued: no deadline left over")
	_teardown(wait)
	_cleanup()

	t.test("G3 — a 401, a bare 403 and an unreadable 2xx neither spend a send nor stretch the wait")
	for canned in [
			{"status": 401, "text": '{"detail":{"code":"game.invalid_api_key","message":"bad key"}}'},
			{"status": 403, "text": ''},
			{"status": 200, "text": '<html>sign in to the hotel wifi</html>'}]:
		var gentle := _kit(t)
		gentle["config"].analytics_event_buffer_flush_interval_seconds = 10.0
		gentle["http"].max_attempts = 1
		gentle["http"].routes = {EVENTS_BATCH: [canned]}
		gentle["provider"].record_event("kept")
		await _periodic_flush(t, gentle["provider"])
		t.equal(gentle["provider"].waiting_event_count(), 1, "HTTP %d: kept" % [canned["status"]])
		t.equal(gentle["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 1)[0].attempts, 0,
			"HTTP %d: no send spent" % [canned["status"]])
		t.equal(gentle["provider"]._flush_wait_seconds, 0.0, "HTTP %d: the wait unchanged" % [canned["status"]])
		_teardown(gentle)
		_cleanup()

	t.test("G3 — a refusal of the request, not its entries, keeps the queue")
	# A version id of another game (404 game_version.game_version_not_found) or an
	# address the server does not have would refuse every batch alike: dropping
	# would empty the queue for a setup mistake.
	# The version refusal spends no try; the address one does, so an address never
	# fixed cannot hold them forever. Both make the next send wait longer.
	for canned in [
			{"status": 404, "tries": 0, "text": '{"detail":{"code":"game_version.game_version_not_found","message":"no such version"}}'},
			{"status": 404, "tries": 1, "text": ''}]:
		var setup := _kit(t)
		setup["config"].analytics_event_buffer_flush_interval_seconds = 10.0
		setup["http"].routes = {EVENTS_BATCH: [canned]}
		setup["provider"].record_event("a")
		setup["provider"].record_event("b")
		var setup_report: FlockFlushResult = (await t.await_request(setup["provider"].flush())).value
		t.equal(setup_report.refused, 0, "nothing dropped (%s)" % [canned["text"]])
		t.equal(setup["provider"].waiting_event_count(), 2, "both kept")
		var first: Array = setup["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 1)
		t.check(first.size() == 1 and first[0].attempts == canned["tries"], "tries spent (%s)" % [canned["text"]])
		t.check(setup["provider"]._flush_wait_seconds > 0.0, "the next send waits longer (%s)" % [canned["text"]])
		if canned["tries"] == 0:
			for entry in setup["provider"]._spool.take(FlockSpooledEvent.KIND_EVENT, 2):
				entry.attempts = FlockAnalyticsProvider._MAX_SEND_ATTEMPTS
			await t.await_request(setup["provider"].flush())
			t.equal(setup["provider"].waiting_event_count(), 2, "never given up on, however many tries were spent before")
		_teardown(setup)
		_cleanup()

	t.test("G3 — a 409 for one entry is split like a 422")
	var clash := _kit(t)
	clash["http"].routes = {EVENTS_BATCH: [
		{"status": 409, "text": '{"detail":{"code":"request.integrity_error","message":"session_id"}}'},
		{"status": 200, "text": '{"ok":true,"count":1}'},
		{"status": 409, "text": '{"detail":{"code":"request.integrity_error","message":"session_id"}}'},
	]}
	clash["provider"].record_event("fine")
	clash["provider"].record_event("clashing")
	var clash_report: FlockFlushResult = (await t.await_request(clash["provider"].flush())).value
	t.equal(clash_report.sent, 1, "the entry the server takes is delivered")
	t.equal(clash_report.refused, 1, "the one it refuses alone is dropped")
	_teardown(clash)
	_cleanup()

	t.test("G3 — a flush asked while one runs reads that flush's result")
	var second := _kit(t)
	second["http"].routes = {EVENTS_BATCH: [{"status": 404, "held": true, "text":
		'{"detail":{"code":"analytics.player_not_found","message":"Player not found"}}'}]}
	second["provider"].record_event("refused_later")
	var first_handle: FlockRequest = second["provider"].flush()
	var second_handle: FlockRequest = second["provider"].flush()
	second["http"].release()
	var first_report: FlockFlushResult = (await t.await_request(first_handle)).value
	var second_report: FlockFlushResult = (await t.await_request(second_handle)).value
	t.check(second_report == first_report, "the second caller's handle completes with the running flush's result")
	t.equal(second["http"].count(EVENTS_BATCH), 1, "and only one send goes out")
	t.equal(second_report.refused, 1, "and reads the drop it made, not an empty answer")
	_teardown(second)
	_cleanup()

	t.test("G3 — entries erased while sent one at a time are never sent")
	var erased := _kit(t)
	erased["http"].routes = {EVENTS_BATCH: [
		{"status": 422, "text": '{"detail":{"code":"request.validation_failed","message":"bad"}}'},
		{"status": 200, "held": true, "text": '{"ok":true,"count":1}'},
	]}
	erased["provider"].record_event("one")
	erased["provider"].record_event("two")
	erased["provider"].record_event("three")
	var erasing: FlockRequest = erased["provider"].flush()
	for i in 50:
		if not erased["http"].held.is_empty():
			break
		await t.settle()
	erased["provider"].clear_local_data()
	erased["http"].release()
	await t.await_request(erasing)
	t.equal(erased["http"].count(EVENTS_BATCH), 2, "the batch, the entry already on its way, and nothing after the erase")
	_teardown(erased)
	_cleanup()

	t.test("G3 — nothing is sent while consent is withdrawn, and nothing is erased")
	var withdrawn := _kit(t)
	withdrawn["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	withdrawn["provider"].record_event("collected_before")
	withdrawn["provider"].withdraw_consent()
	var unsent: FlockFlushResult = (await t.await_request(withdrawn["provider"].flush())).value
	t.equal(withdrawn["http"].count(EVENTS_BATCH), 0, "no request")
	t.equal(unsent.sent, 0, "nothing sent")
	t.equal(withdrawn["provider"].waiting_event_count(), 1, "and the entry stays queued")
	withdrawn["provider"].grant_consent()
	var resent: FlockFlushResult = (await t.await_request(withdrawn["provider"].flush())).value
	t.equal(resent.sent, 3,
		"sent once consent is given again, with the launch's app_open and first_launch that waited for it (the counter-case)")
	_teardown(withdrawn)
	_cleanup()

	t.test("G3 — entries waiting for a player never hold back the ones behind them")
	var behind := _kit(t)
	behind["config"].analytics_cache_flush_batch_size = 1
	behind["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	for i in 3:
		behind["provider"]._spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT,
			{"player_id": "", "event_name": "held_%d" % [i], "timestamp": "2026-01-01T00:00:00Z", "properties": {}}))
	behind["provider"].record_event("deliverable")
	var behind_report: FlockFlushResult = (await t.await_request(behind["provider"].flush())).value
	t.equal(behind_report.sent, 1, "the attributed event behind three held ones is delivered")
	t.equal(behind["provider"].waiting_event_count(), 3, "and the held ones wait for a player")
	_teardown(behind)
	_cleanup()

	t.test("G3 — an event name or category the server cannot store is refused")
	var names := _kit(t)
	var before: int = names["provider"].waiting_event_count()
	t.check(not names["provider"].record_event("n".repeat(FlockAnalyticsProvider.MAX_EVENT_NAME_LENGTH + 1)),
		"a name one over the limit is refused")
	t.check(not names["provider"].record_event("ok", {}, "c".repeat(FlockAnalyticsProvider.MAX_EVENT_CATEGORY_LENGTH + 1)),
		"a category one over the limit is refused")
	t.equal(names["provider"].waiting_event_count(), before, "and neither is queued")
	t.check(names["provider"].record_event("n".repeat(FlockAnalyticsProvider.MAX_EVENT_NAME_LENGTH), {},
		"c".repeat(FlockAnalyticsProvider.MAX_EVENT_CATEGORY_LENGTH)), "exactly at the limits is recorded (the counter-case)")
	_teardown(names)
	await t.settle()
	_cleanup()


## Runs one periodic flush, as the pump's interval would, and waits for it to end.
func _periodic_flush(t, provider) -> void:
	provider._on_flush_due()
	for i in 200:
		if not provider._flush_in_flight:
			break
		await t.settle()


## Waits until the fake holds an answer back.
func _until_held(t, http) -> void:
	for i in 50:
		if not http.held.is_empty():
			return
		await t.settle()


# ── What stops a flush ───────────────────────────────────────────────────────

func _flush_stops(t) -> void:
	_cleanup()

	t.test("a withdrawal stops a flush already under way")
	for withdraw in [true, false]:
		var kit := _kit(t, ROOT + "/stop-%s" % [withdraw])
		kit["config"].analytics_cache_flush_batch_size = 1
		kit["http"].routes = {EVENTS_BATCH: [
			{"status": 200, "held": true, "text": '{"ok":true,"count":1}'},
			{"status": 200, "text": '{"ok":true,"count":1}'}]}
		for i in 3:
			kit["provider"].record_event("event_%d" % [i])
		var running: FlockRequest = kit["provider"].flush()
		await _until_held(t, kit["http"])
		if withdraw:
			kit["provider"].withdraw_consent()
		kit["http"].release()
		await t.await_request(running)
		if withdraw:
			t.equal(kit["http"].count(EVENTS_BATCH), 1, "the batch already on its way, and nothing after the withdrawal")
			t.equal(kit["provider"].waiting_event_count(), 2, "what is left stays queued")
		else:
			t.equal(kit["http"].count(EVENTS_BATCH), 3, "the counter-case: without a withdrawal, all three go")
		_teardown(kit)

	t.test("an initialize() that replaces the provider stops the old one's flush under way")
	for reinitialize in [true, false]:
		var client := _client_with_fake_transport(t)
		var config := _start_game(client, API_KEY, ROOT + "/replaced-%s" % [reinitialize])
		config.analytics_cache_flush_batch_size = 1
		var fake = client._http
		fake.routes = {EVENTS_BATCH: [
			{"status": 200, "held": true, "text": '{"ok":true,"count":1}'},
			{"status": 200, "text": '{"ok":true,"count":1}'}]}
		var old = client.analytics
		for i in 3:
			old.record_event("event_%d" % [i])
		var running: FlockRequest = old.flush()
		await _until_held(t, fake)
		if reinitialize:
			client.initialize(config)
		fake.release()
		await t.await_request(running)
		await t.settle()
		if reinitialize:
			t.equal(fake.count(EVENTS_BATCH), 1, "no batch is sent after the re-initialize")
			t.check(not old.is_collecting(), "and the old provider collects nothing more")
		else:
			t.equal(fake.count(EVENTS_BATCH), 3, "the counter-case: left alone, the flush sends all three")
		await _free_client(t, client)

	t.test("a withdrawal in one copy of the game stops the next flush in another")
	for withdraw in [true, false]:
		var root := ROOT + "/two-copies-%s" % [withdraw]
		var first := _kit(t, root)
		var second := _kit(t, root)
		second["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}],
			SESSIONS: [{"status": 200, "text": '{"session_id":"s-second-copy"}'}]}
		await t.await_request(second["provider"].start_session())
		t.check(second["provider"].record_event("recorded_in_the_second_copy"), "the second copy is collecting")
		if withdraw:
			first["provider"].withdraw_consent()
		var report: FlockFlushResult = (await t.await_request(second["provider"].flush())).value
		if withdraw:
			t.equal(second["http"].count(EVENTS_BATCH), 0, "the second copy sends nothing")
			t.equal(second["provider"].waiting_event_count(), 1, "and keeps what it holds")
			t.check(not second["provider"].has_session(), "and drops its session, as a withdrawal there does")
			await t.await_request(second["provider"].end_session())
			t.equal(_patches_for(second["http"], "s-second-copy"), 0, "so no end is sent for it")
		else:
			t.equal(report.sent, 1, "the counter-case: without a withdrawal, the second copy sends")
			t.check(second["provider"].has_session(), "and keeps its session")
		_teardown(first)
		_teardown(second)

	t.test("agreeing in one copy of the game starts collecting in another at its next flush")
	for grant in [true, false]:
		var root := ROOT + "/grant-elsewhere-%s" % [grant]
		var here := _kit(t, root, true)
		var there := _kit(t, root, true)
		here["provider"].withdraw_consent()
		var changed := []
		here["events"].consent_changed.connect(func(granted: bool) -> void: changed.append(granted))
		here["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-here"}'}]}
		if grant:
			there["provider"].grant_consent()
		await t.await_request(here["provider"].flush())
		await t.settle()
		if grant:
			t.equal(changed, [true], "consent_changed is raised here too")
			t.check(here["provider"].has_session(), "and the session auto-start skipped starts")
		else:
			t.equal(changed, [], "the counter-case: with no answer there, nothing changes here")
			t.equal(here["http"].count(SESSIONS), 0, "and nothing starts")
		_teardown(here)
		_teardown(there)

	t.test("a reconnect after a withdrawal in another copy sends nothing")
	for withdraw in [true, false]:
		var root := ROOT + "/reconnect-withdrawn-%s" % [withdraw]
		var here := _kit(t, root)
		var there := _kit(t, root)
		here["http"].max_attempts = 1
		here["http"].routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0},
			{"status": 200, "text": '{"session_id":"s-here"}'}]}
		await t.await_request(here["provider"].start_session())
		if withdraw:
			there["provider"].withdraw_consent()
		here["events"]._raise(here["events"].offline_changed, [false])
		await t.settle()
		await t.settle()
		if withdraw:
			t.equal(here["http"].count(SESSIONS), 1, "the failed start is not tried again after the withdrawal there")
			t.check(not here["provider"].is_collecting(), "and this copy stops collecting")
		else:
			t.equal(here["http"].count(SESSIONS), 2, "the counter-case: without it, the failed start is tried again")
		_teardown(here)
		_teardown(there)

	t.test("a withdrawal in another copy is read before the periodic send or a sign-in sends a start")
	for path in ["periodic send", "sign-in"]:
		for withdraw in [true, false]:
			var root := ROOT + "/start-after-withdrawal-%s-%s" % [path.replace(" ", "-"), withdraw]
			var here := _kit(t, root)
			var there := _kit(t, root)
			here["http"].max_attempts = 1
			if path == "periodic send":
				# A start that failed, which the periodic send tries again.
				here["http"].routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0},
					{"status": 200, "text": '{"session_id":"s-here"}'}]}
				await t.await_request(here["provider"].start_session())
			else:
				here["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-here"}'}]}
			var starts_before: int = here["http"].count(SESSIONS)
			# Read here first, so only reading it again can see the answer given there.
			t.check(here["provider"].is_collecting(), "%s: this copy is collecting" % [path])
			if withdraw:
				there["provider"].withdraw_consent()
			if path == "periodic send":
				here["provider"]._on_flush_due()
			else:
				here["events"]._raise(here["events"].signed_in, [FlockAuthInfo.make("p-1", "email")])
			await t.settle()
			await t.settle()
			if withdraw:
				t.equal(here["http"].count(SESSIONS), starts_before,
					"%s: no start goes out after the withdrawal there" % [path])
				t.check(not here["provider"].is_collecting(), "%s: and this copy stops collecting" % [path])
			else:
				t.equal(here["http"].count(SESSIONS), starts_before + 1,
					"the counter-case, %s: without it, a start goes out" % [path])
			_teardown(here)
			_teardown(there)

	t.test("agreeing in one copy of the game starts collecting in another at its periodic send")
	for grant in [true, false]:
		var root := ROOT + "/grant-periodic-%s" % [grant]
		var here := _kit(t, root, true)
		var there := _kit(t, root, true)
		here["provider"].withdraw_consent()
		var changed := []
		here["events"].consent_changed.connect(func(granted: bool) -> void: changed.append(granted))
		here["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-here"}'}]}
		if grant:
			there["provider"].grant_consent()
		here["provider"]._on_flush_due()
		await t.settle()
		await t.settle()
		if grant:
			t.equal(changed, [true], "consent_changed is raised here")
			t.check(here["provider"].is_collecting(), "this copy collects")
			t.equal(here["provider"].current_session_id(), "s-here", "and the session auto-start skipped starts")
		else:
			t.equal(changed, [], "the counter-case: with no answer there, nothing changes here")
			t.equal(here["http"].count(SESSIONS), 0, "and nothing starts")
		_teardown(here)
		_teardown(there)

	t.test("a provider kept across a re-initialize says so when asked to start a session")
	var kept_client := _client_with_fake_transport(t)
	var kept_config := _start_game(kept_client, API_KEY, ROOT + "/kept")
	kept_config.analytics_auto_start_session = false
	var kept: FlockAnalyticsProvider = kept_client.analytics
	kept_client.initialize(kept_config)
	kept_client._session.adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
	var refused: FlockResult = await t.await_request(kept.start_session())
	t.equal(refused.error.code, FlockError.NOT_SIGNED_IN, "the code every other kept piece of a replaced client gives")
	t.equal(refused.error.hint(), FlockSession.EARLIER_CLIENT_FIX, "with the fix: read it off Flock again")
	t.check(not refused.error.message.contains("consent"), "not that consent is missing: " + refused.error.message)

	t.test("and when asked to send waiting events or end a session")
	var kept_flush: FlockResult = await t.await_request(kept.flush())
	t.equal(kept_flush.error_code(), FlockError.NOT_SIGNED_IN, "flush: " + str(kept_flush.error_code()))
	t.equal(kept_flush.error.hint(), FlockSession.EARLIER_CLIENT_FIX)
	var kept_end: FlockResult = await t.await_request(kept.end_session())
	t.equal(kept_end.error_code(), FlockError.NOT_SIGNED_IN, "end_session: " + str(kept_end.error_code()))
	t.equal(kept_end.error.hint(), FlockSession.EARLIER_CLIENT_FIX)
	t.test("the counter-case: the new client's provider flushes and ends")
	var live_flush: FlockResult = await t.await_request(kept_client.analytics.flush())
	t.check(live_flush.ok, "flush (%s)" % [live_flush.error_code()])
	var live_end: FlockResult = await t.await_request(kept_client.analytics.end_session())
	t.check(live_end.ok, "end_session (%s)" % [live_end.error_code()])
	await _free_client(t, kept_client)
	var unasked := _kit(t, ROOT + "/kept-counter", true)
	var no_consent: FlockResult = await t.await_request(unasked["provider"].start_session())
	t.equal(no_consent.error.code, FlockError.INVALID_ARGUMENT, "the counter-case: a live provider without consent")
	t.equal(no_consent.error.hint(), "Call Flock.analytics.grant_consent() once the player agrees.",
		"says how to get it")
	_teardown(unasked)

	await t.settle()
	_cleanup()


# ── Lost sessions and failed starts ──────────────────────────────────────────

func _lost_sessions_and_failed_starts(t) -> void:
	_cleanup()

	t.test("a session start that failed is tried again")
	for case in ["reconnect", "resume", "withdrawn"]:
		var kit := _kit(t, ROOT + "/start-again-" + case)
		kit["http"].max_attempts = 1
		kit["http"].routes = {SESSIONS: [
			{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0},
			{"status": 200, "text": '{"session_id":"s-again"}'}]}
		var failed: FlockResult = await t.await_request(kit["provider"].start_session())
		t.check(not failed.ok, "%s: the start failed" % [case])
		if case == "withdrawn":
			kit["provider"].withdraw_consent()
		if case == "resume":
			kit["provider"]._on_resumed(1.0)
		else:
			kit["events"]._raise(kit["events"].offline_changed, [false])
		await t.settle()
		await t.settle()
		if case == "withdrawn":
			t.equal(kit["http"].count(SESSIONS), 1, "the counter-case: with consent withdrawn, nothing is sent")
		else:
			t.equal(kit["http"].count(SESSIONS), 2, "%s: a second start goes out" % [case])
			t.equal(kit["provider"].current_session_id(), "s-again", "%s: and goes live" % [case])
		_teardown(kit)
	var untried := _kit(t, ROOT + "/start-not-failed")
	untried["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-never"}'}]}
	untried["events"]._raise(untried["events"].offline_changed, [false])
	untried["provider"]._on_resumed(1.0)
	await t.settle()
	t.equal(untried["http"].count(SESSIONS), 0, "the counter-case: with no failed start, nothing is started")
	_teardown(untried)

	t.test("a start the server turned away for a passing reason is tried again while the game stays in front")
	for status in [503, 429]:
		var kit := _kit(t, ROOT + "/start-passing-%d" % [status])
		kit["config"].analytics_event_buffer_flush_interval_seconds = 10.0
		kit["http"].max_attempts = 1
		var busy := {"status": status, "text": '{"detail":{"code":"request.failed","message":"busy"}}'}
		kit["http"].routes = {SESSIONS: [busy, busy, {"status": 200, "text": '{"session_id":"s-later"}'}]}
		var provider = kit["provider"]
		var failed: FlockResult = await t.await_request(provider.start_session())
		t.check(not failed.ok, "HTTP %d: the start failed" % [status])
		t.equal(provider._flush_wait_seconds, 20.0, "HTTP %d: and the wait grew, as a failed send's does" % [status])
		provider._on_flush_due()
		await t.settle()
		t.equal(kit["http"].count(SESSIONS), 1, "HTTP %d: nothing is sent inside the wait" % [status])
		provider._next_interval_flush_at_msec = 0
		provider._on_flush_due()
		await t.settle()
		await t.settle()
		t.equal(kit["http"].count(SESSIONS), 2, "HTTP %d: tried again on the periodic send once it passed" % [status])
		t.equal(provider._flush_wait_seconds, 40.0, "HTTP %d: failing again, the wait doubles" % [status])
		provider._next_interval_flush_at_msec = 0
		provider._on_flush_due()
		await t.settle()
		await t.settle()
		t.equal(provider.current_session_id(), "s-later", "HTTP %d: and the session goes live" % [status])
		_teardown(kit)
	var refused_for_good := _kit(t, ROOT + "/start-refused-for-good")
	refused_for_good["http"].max_attempts = 1
	refused_for_good["http"].routes = {SESSIONS: [
		{"status": 404, "text": '{"detail":{"code":"analytics.player_not_found","message":"no such player"}}'},
		{"status": 200, "text": '{"session_id":"s-never"}'}]}
	await t.await_request(refused_for_good["provider"].start_session())
	refused_for_good["provider"]._on_flush_due()
	refused_for_good["provider"]._on_resumed(1.0)
	refused_for_good["events"]._raise(refused_for_good["events"].offline_changed, [false])
	await t.settle()
	await t.settle()
	t.equal(refused_for_good["http"].count(SESSIONS), 1,
		"the counter-case: refused for good, it is not sent again on the periodic send, a resume or a reconnect")
	_teardown(refused_for_good)

	t.test("a start answered with no session id waits longer before it is tried again")
	# The server may have opened a session for it, so trying again every interval could open one each time.
	for case in [["no session id", 201, '{"ok":true}'], ["an unreadable answer", 200, "<html>hotspot sign-in</html>"]]:
		var kit := _kit(t, ROOT + "/start-no-id-%d" % [int(case[1])])
		kit["config"].analytics_event_buffer_flush_interval_seconds = 10.0
		kit["http"].max_attempts = 1
		kit["http"].routes = {SESSIONS: [{"status": case[1], "text": case[2]}]}
		var provider = kit["provider"]
		var failed: FlockResult = await t.await_request(provider.start_session())
		t.equal(failed.error_code(), FlockError.INVALID_RESPONSE, "%s: the start failed" % [case[0]])
		t.equal(provider._flush_wait_seconds, 20.0, "%s: and the wait grew" % [case[0]])
		for i in 10:
			provider._on_flush_due()
			await t.settle()
			await t.settle()
		t.equal(kit["http"].count(SESSIONS), 1, "%s: ten periodic sends inside the wait start nothing more" % [case[0]])
		provider._next_interval_flush_at_msec = 0
		provider._on_flush_due()
		await t.settle()
		await t.settle()
		t.equal(kit["http"].count(SESSIONS), 2, "%s: tried again once the wait passed" % [case[0]])
		t.equal(provider._flush_wait_seconds, 40.0, "%s: and answered the same, the wait doubles" % [case[0]])
		_teardown(kit)
	var unanswered := _kit(t, ROOT + "/start-unanswered")
	unanswered["config"].analytics_event_buffer_flush_interval_seconds = 10.0
	unanswered["http"].max_attempts = 1
	unanswered["http"].routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0},
		{"status": 200, "text": '{"session_id":"s-reached"}'}]}
	await t.await_request(unanswered["provider"].start_session())
	t.equal(unanswered["provider"]._flush_wait_seconds, 0.0,
		"the counter-case: a start nobody answered does not lengthen the wait")
	unanswered["provider"]._on_flush_due()
	await t.settle()
	await t.settle()
	t.equal(unanswered["provider"].current_session_id(), "s-reached", "and is tried again on the next periodic send")
	_teardown(unanswered)
	var timed_out := _kit(t, ROOT + "/start-timed-out")
	timed_out["config"].analytics_event_buffer_flush_interval_seconds = 10.0
	timed_out["http"].max_attempts = 1
	timed_out["http"].routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_TIMEOUT, "status": 0}]}
	var late: FlockResult = await t.await_request(timed_out["provider"].start_session())
	t.equal(late.error_code(), FlockError.TIMEOUT, "a start whose answer never came in time")
	t.equal(timed_out["provider"]._flush_wait_seconds, 20.0,
		"waits longer, as the server may have opened a session for it")
	_teardown(timed_out)

	t.test("a session's end is kept in its marker with the time it ended")
	var ending := _kit(t, ROOT + "/end-time")
	ending["http"].max_attempts = 1
	ending["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-timed"}'},
		{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]}
	await t.await_request(ending["provider"].start_session())
	await t.await_request(ending["provider"].end_session())
	var end_body: Dictionary = JSON.parse_string(_patch_bodies_for(ending["http"], "s-timed")[0])
	var left := _next_launch_marker_after_kit(ending, 9201)
	t.equal(FlockTerminationTracker.ended_at_of(left), str(end_body["ended_at"]),
		"the marker holds the end request's own time")
	_teardown(ending)

	t.test("a session an earlier launch left is reported with the time it ended")
	for case in [["ended", "2026-09-12T10:05:00Z"], ["crashed", "2026-09-12T10:01:30Z"]]:
		var root := ROOT + "/report-time-" + str(case[0])
		var earlier := _launch(_cache_at(root), 9301)
		var summary := {"session_id": "s-earlier", "started_at": "2026-09-12T10:00:00Z", "duration_seconds": 90.0}
		earlier["tracker"].arm(summary)
		if case[0] == "ended":
			earlier["tracker"].mark_ended(summary, "2026-09-12T10:05:00Z")
		_crash(earlier)
		var kit := _kit(t, root)
		kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		kit["provider"]._report_lost_session()
		await t.settle()
		var sent: Dictionary = JSON.parse_string(_patch_bodies_for(kit["http"], "s-earlier")[0])
		t.equal(str(sent.get("ended_at", "")), str(case[1]),
			"%s: the time it %s, not the time it was reported" % [case[0],
				"ended" if case[0] == "ended" else "was last known alive"])
		_teardown(kit)

	t.test("a lost session's end that fails is sent again once the server is reachable again")
	for delivered_first in [false, true]:
		var root := ROOT + "/lost-again-%s" % [delivered_first]
		var crashed := _launch(_cache_at(root), 9401)
		crashed["tracker"].arm({"session_id": "s-lost", "duration_seconds": 5.0})
		_crash(crashed)
		var kit := _kit(t, root)
		kit["http"].max_attempts = 1
		var first_answer: Dictionary = {"status": 200, "text": '{"ok":true}'} if delivered_first \
			else {"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}
		kit["http"].routes = {SESSIONS: [first_answer, {"status": 200, "text": '{"ok":true}'}]}
		kit["provider"]._report_lost_session()
		await t.settle()
		kit["events"]._raise(kit["events"].offline_changed, [false])
		await t.settle()
		await t.settle()
		if delivered_first:
			t.equal(_patches_for(kit["http"], "s-lost"), 1, "the counter-case: a delivered end is not sent again")
		else:
			t.equal(_patches_for(kit["http"], "s-lost"), 2, "the failed end is sent again")
			kit["events"]._raise(kit["events"].offline_changed, [false])
			await t.settle()
			await t.settle()
			t.equal(_patches_for(kit["http"], "s-lost"), 2, "and once delivered, not again")
		_teardown(kit)

	var no_connection := {"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}
	var taken := {"status": 200, "text": '{"ok":true}'}
	var gone := {"status": 404, "text": '{"detail":{"code":"analytics.session_not_found","message":"no such session"}}'}

	t.test("a session's end no launch could send is kept on disk for the next, until the server answers for it")
	for settled_by in [taken, gone]:
		var root := ROOT + "/kept-on-disk-%d" % [settled_by["status"]]
		_leave_a_crashed_session(root, "s-lost")
		for launch in 2:
			var offline := await _launch_reporting(t, root, [no_connection])
			t.equal(_patches_for(offline["http"], "s-lost"), 1, "offline launch %d tries it" % [launch + 1])
			_end_kit(offline)
		var online := await _launch_reporting(t, root, [settled_by])
		var sent := _patch_bodies_for(online["http"], "s-lost")
		t.equal(sent.size(), 1, "the launch the server answers sends it")
		if sent.size() == 1:
			t.check('"duration_seconds":5' in sent[0] and not '"duration_seconds":5.0' in sent[0]
				and "ended_at" in sent[0], "the same end, whole numbers included: " + str(sent[0]))
		_end_kit(online)
		var after := await _launch_reporting(t, root, [taken])
		t.equal(_patches_for(after["http"], "s-lost"), 0, "and the next does not (HTTP %d)" % [settled_by["status"]])
		_end_kit(after)

	t.test("the ends that wait are sent one at a time")
	var many_root := ROOT + "/one-at-a-time"
	var earlier_launch := _launch(_cache_at(many_root), 9401)
	earlier_launch["tracker"].save_unsent_session_ends({"s-one": {}, "s-two": {}, "s-three": {}})
	_crash(earlier_launch)
	var busy_end := {"status": 503, "text": '{"detail":{"code":"request.failed","message":"busy"}}'}
	var many := await _launch_reporting(t, many_root, [busy_end])
	t.equal(many["http"].count(SESSIONS), 1, "a failure stops the rest, so an outage meets one request")
	many["http"].routes = {SESSIONS: [taken]}
	many["events"]._raise(many["events"].offline_changed, [false])
	for i in 6:
		await t.settle()
	var order: Array = many["http"].sent.map(func(sent: Dictionary) -> String: return str(sent["url"]).get_file())
	order = order.filter(func(id: String) -> bool: return id.begins_with("s-"))
	t.equal(order.size(), 4, "then the failed one again and the two others, once each: %s" % [order])
	for id in ["s-one", "s-two", "s-three"]:
		t.check(id in order.slice(1), id)
	t.check(order.size() > 1 and order[0] != order[1], "the one that failed goes last, so it holds back no other")
	_end_kit(many)

	t.test("erasing the data or withdrawing consent leaves no unsent session end on disk")
	for case in ["cleared", "withdrawn", "kept"]:
		var root := ROOT + "/ends-erased-" + str(case)
		_leave_a_crashed_session(root, "s-lost")
		var offline := await _launch_reporting(t, root, [no_connection])
		if case == "cleared":
			offline["provider"].clear_local_data()
		elif case == "withdrawn":
			offline["provider"].withdraw_consent()
			offline["provider"].grant_consent()
		_end_kit(offline)
		var found := []
		_find_text_in_files(root, ["s-lost"], found)
		# A withdrawal keeps the events that wait, so only the file of ends is looked for.
		found = found.filter(func(path) -> bool: return FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY in str(path))
		t.equal(found.is_empty(), case != "kept", "%s: %s" % [case, found])

	t.test("a request waiting for its retry is not sent once the data is erased or consent withdrawn")
	for what in ["lost end", "own end", "events"]:
		for case in ["cleared", "withdrawn", "kept"]:
			var root := ROOT + "/retry-%s-%s" % [what, case]
			var kit := _kit(t, root)
			var route := EVENTS_BATCH if what == "events" else SESSIONS
			kit["config"].analytics_auto_start_session = false
			kit["http"].retry_base_delay_seconds = 0.6
			kit["http"].retry_use_jitter = false
			kit["http"].max_attempts = 2
			var provider: FlockAnalyticsProvider = kit["provider"]
			var method := "PATCH"
			var own_end: FlockRequest = null
			if what == "lost end":
				kit["http"].routes = {SESSIONS: [busy_end]}
				provider._lost_session_ends = {"s-retry": {}}
				provider._send_lost_session_ends()
			elif what == "own end":
				kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-retry"}'}, busy_end]}
				await t.await_request(provider.start_session())
				own_end = provider.end_session()
			else:
				method = "POST"
				kit["http"].routes = {EVENTS_BATCH: [busy_end]}
				provider.record_event("before")
				provider.flush()
			await t.settle()
			var requests := func() -> int: return kit["http"].sent.filter(func(sent: Dictionary) -> bool:
				return route in str(sent["url"]) and ("s-retry" in str(sent["url"]) or method == "POST")).size()
			t.equal(requests.call(), 1, "%s, %s: the precondition: sent once, its retry due" % [what, case])
			if case == "cleared":
				provider.clear_local_data()
			elif case == "withdrawn":
				provider.withdraw_consent()
			await t.create_timer(0.8).timeout
			await t.settle()
			t.equal(requests.call(), 2 if case == "kept" else 1, "%s, %s" % [what, case])
			if own_end != null:
				var told: FlockResult = await t.await_request(own_end)
				t.equal(told.error.message.contains("withdrew consent"), case != "kept",
					"%s: its caller hears why: %s" % [case, told.error.message])
				if case != "kept":
					t.equal(told.error_code(), FlockError.CANCELLED)
					t.equal(told.error.fix, "Nothing needs fixing.")
			_end_kit(kit)

	t.test("an end on its way when Flock leaves the scene tree keeps that reason, consent withdrawn or not")
	var leaving := _kit(t, ROOT + "/end-leaving")
	leaving["config"].analytics_auto_start_session = false
	leaving["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-leaving"}'},
		{"status": 200, "text": '{"ok":true}', "held": true}]}
	await t.await_request(leaving["provider"].start_session())
	var cut_short: FlockRequest = leaving["provider"].end_session()
	await _until_held(t, leaving["http"])
	leaving["provider"].withdraw_consent()
	t.root.remove_child(leaving["http"])
	var cut_off: FlockResult = await t.await_request(cut_short)
	t.check(cut_off.error.outcome_unknown and cut_off.error.message.contains("scene tree"), cut_off.error.message)
	t.root.add_child(leaving["http"])
	_end_kit(leaving)

	t.test("a transaction is sent again after a 429, which records nothing, and after no other failure")
	var recorded_once := {"status": 200, "text": '{"ok":true,"transaction_id":"01TXN"}'}
	var too_many := {"status": 429, "text": "{}"}
	for case in [
			["a 429", [too_many, recorded_once], "", 2, true],
			["a 429, consent withdrawn meanwhile", [too_many, recorded_once], "withdraw", 2, true],
			["a 429, the shop's own record", [too_many, recorded_once], "shop", 2, true],
			["a 429, the shop's own record, consent withdrawn meanwhile", [too_many, recorded_once], "shop, withdraw", 1, false],
			["a 429, cancelled by the game meanwhile", [too_many, recorded_once], "cancel", 1, false],
			["a 429, then a 503", [too_many, {"status": 503, "text": "{}"}, recorded_once], "", 2, false],
			["a 503", [{"status": 503, "text": "{}"}, recorded_once], "", 1, false],
			["a 408", [{"status": 408, "text": "{}"}, recorded_once], "", 1, false],
			["a timeout", [{"result_code": HTTPRequest.RESULT_TIMEOUT}, recorded_once], "", 1, false]]:
		var paying := _kit(t, ROOT + "/transaction-again-" + str(case[0]).md5_text())
		paying["config"].analytics_auto_start_session = false
		# Long where the test acts before the second try: on a busy computer a short one leaves first.
		var retry_after := 2.0 if not case[2] in ["", "shop"] else 0.3
		paying["http"].retry_base_delay_seconds = retry_after
		paying["http"].retry_use_jitter = false
		paying["http"].routes = {TRANSACTIONS: case[1]}
		var paid: FlockRequest = paying["provider"]._record_transaction_for("p-1", "", 4.99, "USD", {}, true) \
			if "shop" in case[2] else paying["provider"].record_transaction(4.99, "USD")
		await t.settle()
		if "withdraw" in case[2]:
			paying["provider"].withdraw_consent()
		elif case[2] == "cancel":
			paid.cancel()
		await t.create_timer(retry_after + 0.9).timeout
		await t.settle()
		t.equal(paying["http"].sent.filter(func(sent: Dictionary) -> bool: return TRANSACTIONS in str(sent["url"])).size(),
			case[3], "%s: times sent" % [case[0]])
		t.equal((await t.await_request(paid)).ok, case[4], "%s: recorded" % [case[0]])
		_end_kit(paying)

	t.test("a request waiting for a connection is dropped by a withdrawal, except a transaction")
	for withdraws in [true, false]:
		var full := _kit(t, ROOT + "/queued-" + str(withdraws))
		full["config"].analytics_auto_start_session = false
		full["http"].max_concurrent_requests = 1
		full["http"].routes = {
			EVENTS_BATCH: [{"status": 200, "text": '{"ok":true}', "held": true}, taken],
			TRANSACTIONS: [{"status": 200, "text": '{"ok":true,"transaction_id":"01TXN"}'}], SESSIONS: [taken]}
		full["provider"].record_event("fills_the_connection")
		full["provider"].flush()
		await _until_held(t, full["http"])
		full["provider"]._lost_session_ends = {"s-queued": {}}
		full["provider"]._send_lost_session_ends()
		var transaction: FlockRequest = full["provider"].record_transaction(4.99, "USD")
		if withdraws:
			full["provider"].withdraw_consent()
		full["http"].release_oldest()
		var recorded: FlockResult = await t.await_request(transaction)
		t.check(recorded.ok, "the transaction is sent, withdrawn %s: %s" % [withdraws, recorded.error_code()])
		await t.settle()
		t.equal(_patches_for(full["http"], "s-queued"), 0 if withdraws else 1, "the end, withdrawn %s" % [withdraws])
		_end_kit(full)

	t.test("events whose retry a withdrawal stopped stay queued, and are sent after a new yes")
	var again := _kit(t, ROOT + "/events-after-a-new-yes")
	again["config"].analytics_auto_start_session = false
	again["http"].retry_base_delay_seconds = 0.1
	again["http"].max_attempts = 2
	again["http"].routes = {EVENTS_BATCH: [busy_end, taken]}
	again["provider"].record_event("before")
	var stopped_flush: FlockRequest = again["provider"].flush()
	await t.settle()
	again["provider"].withdraw_consent()
	t.check((await t.await_request(stopped_flush)).ok, "the flush is answered")
	t.equal(again["provider"].waiting_event_count(), 1, "the event is kept")
	again["provider"].grant_consent()
	await t.await_request(again["provider"].flush())
	t.equal(again["provider"].waiting_event_count(), 0, "and sent once consent is back")
	_end_kit(again)

	t.test("an end kept after the data was erased is sent once the erased one's request is over")
	var behind := _kit(t, ROOT + "/end-behind-an-erased-one")
	behind["config"].analytics_auto_start_session = false
	behind["http"].retry_base_delay_seconds = 1.0
	behind["http"].max_attempts = 2
	behind["http"].routes = {SESSIONS: [busy_end, taken]}
	behind["provider"]._lost_session_ends = {"s-erased": {}}
	behind["provider"]._send_lost_session_ends()
	await t.settle()
	behind["provider"].clear_local_data()
	behind["provider"]._keep_lost_session_end("s-new", {})
	behind["provider"]._send_lost_session_ends()
	await t.create_timer(1.25).timeout
	await t.settle()
	t.equal(_patches_for(behind["http"], "s-new"), 1)
	t.equal(_patches_for(behind["http"], "s-erased"), 1, "and the erased one never again")
	_end_kit(behind)

	t.test("a provider with no crash marker drops the ends it took over when it may not collect")
	var unmarked := _kit(t, ROOT + "/no-marker", true)
	unmarked["provider"]._termination = null
	unmarked["provider"]._lost_session_ends = {"s-replaced": {}}
	unmarked["provider"]._report_lost_session()
	t.check(unmarked["provider"]._lost_session_ends.is_empty())
	_end_kit(unmarked)

	t.test("a launch that may not collect drops the ends it finds, also for a later yes")
	for collects in [false, true]:
		var root := ROOT + "/ends-no-consent-" + str(collects)
		var earlier := _launch(_cache_at(root), 9401)
		earlier["tracker"].save_unsent_session_ends({"s-lost": {}})
		_crash(earlier)
		var asked := _kit(t, root, not collects)
		asked["config"].analytics_auto_start_session = false
		asked["http"].max_attempts = 1
		asked["http"].routes = {SESSIONS: [no_connection]}
		asked["provider"]._lost_session_ends = {"s-replaced": {}}
		asked["provider"]._report_lost_session()
		asked["provider"].grant_consent()
		asked["events"]._raise(asked["events"].offline_changed, [false])
		await t.settle()
		t.equal(asked["http"].count(SESSIONS) > 0, collects, "sent only when it may collect: " + str(collects))
		var found := []
		_find_text_in_files(root, ["s-lost"], found)
		t.equal(found.is_empty(), not collects, "and on disk only then: %s" % [found])
		_end_kit(asked)

	t.test("a damaged file of ends costs only what is damaged")
	for damaged in [["s-lost"], {"s-bad": 5, "s-lost": {}}]:
		var root := ROOT + "/ends-damaged-%d" % [typeof(damaged)]
		var earlier := _launch(_cache_at(root), 9401)
		_cache_at(root).store().write(earlier["launches"].own_scope(), FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY, damaged)
		_crash(earlier)
		var next := await _launch_reporting(t, root, [taken])
		t.equal(next["http"].count(SESSIONS), 1 if damaged is Dictionary else 0, str(damaged))
		_end_kit(next)

	t.test("the ends an ended launch left stay in its folder until this launch has saved them")
	var order_root := ROOT + "/ends-saved-first"
	var dying := _launch(_cache_at(order_root), 9401)
	dying["tracker"].save_unsent_session_ends({"s-lost": {}})
	_crash(dying)
	FlockAnalyticsLaunches.start(_cache_at(order_root).store(), GAME_KEY)
	var still_there := []
	_find_text_in_files(order_root, ["s-lost"], still_there)
	t.equal(still_there.size(), 1, "a launch that dies before the hand-over loses none")

	t.test("an end still on its way when the next session starts is on disk until its answer")
	for answered in [false, true]:
		var root := ROOT + "/own-end-on-its-way-" + str(answered)
		var switching := _kit(t, root)
		switching["http"].max_attempts = 1
		switching["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-own"}'},
			{"status": 200, "text": '{"ok":true}', "held": true}, {"status": 200, "text": '{"session_id":"s-next"}'}]}
		await t.await_request(switching["provider"].start_session())
		switching["provider"].end_session()
		await _until_held(t, switching["http"])
		await t.await_request(switching["provider"].start_session())
		t.equal(_patches_for(switching["http"], "s-own"), 1, "kept, not sent a second time")
		if answered:
			switching["http"].release_oldest()
			await t.settle()
		_end_kit(switching)
		var after := await _launch_reporting(t, root, [taken])
		t.equal(_patches_for(after["http"], "s-own"), 0 if answered else 1, "the next launch, answered %s" % [answered])
		_end_kit(after)

	t.test("erasing the data removes the ends another ended launch holds")
	var elsewhere := _cache_at(ROOT + "/ends-elsewhere")
	var elsewhere_scope := FlockAnalyticsState.game_scope("other") + "/launches/l-1"
	elsewhere.store().write(elsewhere_scope, FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY, {"s-lost": {}})
	FlockAnalyticsState.erase_every_game(elsewhere.store())
	t.check(not elsewhere.store().has(elsewhere_scope, FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY))

	t.test("a launch that moves to a new folder takes its unsent session ends along")
	var moving := _launch(_cache_at(ROOT + "/ends-move"), 9451)
	moving["tracker"].save_unsent_session_ends({"s-lost": {"duration_seconds": 5}})
	var new_scope := FlockAnalyticsLaunches.launches_scope(GAME_KEY) + "/moved"
	moving["tracker"].move_to(new_scope)
	t.check(_cache_at(ROOT + "/ends-move").store().has(new_scope, FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY))
	moving["launches"].release()

	t.test("this launch's own session end that failed twice is left to the next launch")
	var twice_root := ROOT + "/own-end-twice"
	var twice := _kit(t, twice_root)
	twice["http"].max_attempts = 1
	twice["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-own"}'}, no_connection,
		{"status": 200, "text": '{"session_id":"s-next"}'}, no_connection]}
	await t.await_request(twice["provider"].start_session())
	await t.await_request(twice["provider"].end_session())
	await t.await_request(twice["provider"].start_session())
	await t.settle()
	t.equal(_patches_for(twice["http"], "s-own"), 2, "the precondition: sent twice, failed twice")
	_end_kit(twice)
	var next_launch := await _launch_reporting(t, twice_root, [taken])
	t.equal(_patches_for(next_launch["http"], "s-own"), 1)
	_end_kit(next_launch)

	t.test("a lost session's end waiting to be sent again is erased with the data")
	for case in ["cleared", "withdrawn", "kept"]:
		var root := ROOT + "/lost-erased-" + str(case)
		var crashed := _launch(_cache_at(root), 9411)
		crashed["tracker"].arm({"session_id": "s-lost", "duration_seconds": 5.0})
		_crash(crashed)
		var kit := _kit(t, root)
		kit["config"].analytics_auto_start_session = false
		kit["http"].max_attempts = 1
		kit["http"].routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0},
			{"status": 200, "text": '{"ok":true}'}]}
		kit["provider"]._report_lost_session()
		await t.settle()
		if case == "cleared":
			kit["provider"].clear_local_data()
		elif case == "withdrawn":
			kit["provider"].withdraw_consent()
			# Agreeing again collects again; what the withdrawal dropped stays dropped.
			kit["provider"].grant_consent()
		kit["events"]._raise(kit["events"].offline_changed, [false])
		await t.settle()
		await t.settle()
		if case == "kept":
			t.equal(_patches_for(kit["http"], "s-lost"), 2, "the counter-case: left alone, it is sent again")
		else:
			t.equal(_patches_for(kit["http"], "s-lost"), 1, "%s: it is not sent again" % [case])
		_teardown(kit)

	t.test("a lost session's end waiting to be sent again survives a re-initialize of the same game")
	for same_game in [true, false]:
		var directory := ROOT + "/lost-reinitialize-%s" % [same_game]
		var crashed := _launch(_cache_at(directory), 9421, FlockConfig.game_key_of(API_URL, API_KEY))
		crashed["tracker"].arm({"session_id": "s-lost", "duration_seconds": 50.0,
			"started_at": "2026-12-01T10:00:00Z"})
		_crash(crashed)
		var client := _client_with_fake_transport(t)
		client._http.routes = {SESSIONS: [{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0}]}
		var config := FlockConfig.new()
		config.api_url = API_URL
		config.api_key = API_KEY
		config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
		config.offline_cache_directory = directory
		config.asset_cache_enabled = false
		config.persist_sign_in = false
		config.max_attempts = 1
		config.analytics_heartbeat_interval_seconds = 0.0
		config.analytics_event_buffer_flush_interval_seconds = 0.0
		client.initialize(config)
		await t.settle()
		await t.settle()
		t.equal(_patches_for(client._http, "s-lost"), 1, "the start-up report's end failed")
		if not same_game:
			# The same resource, edited: the provider replaced was still the first game's.
			config.api_key = OTHER_API_KEY
		client.initialize(config)
		await t.settle()
		if same_game:
			t.equal(_patches_for(client._http, "s-lost"), 2, "the new provider tries it at once")
		client._http.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		client.events._raise(client.events.offline_changed, [false])
		await t.settle()
		await t.settle()
		if same_game:
			t.equal(_patches_for(client._http, "s-lost"), 3, "and sends it once the server is back")
		else:
			t.equal(_patches_for(client._http, "s-lost"), 1,
				"the counter-case: another game's provider does not send the first game's end")
		await _free_client(t, client)

	t.test("a lost session's end the server turned away for a passing reason is sent again on the periodic send")
	for delivered_first in [false, true]:
		var root := ROOT + "/lost-periodic-%s" % [delivered_first]
		var crashed := _launch(_cache_at(root), 9431)
		crashed["tracker"].arm({"session_id": "s-lost", "duration_seconds": 5.0})
		_crash(crashed)
		var kit := _kit(t, root)
		kit["config"].analytics_auto_start_session = false
		kit["config"].analytics_event_buffer_flush_interval_seconds = 10.0
		kit["http"].max_attempts = 1
		var busy := {"status": 503, "text": '{"detail":{"code":"request.failed","message":"busy"}}'}
		var delivered := {"status": 200, "text": '{"ok":true}'}
		kit["http"].routes = {SESSIONS: [delivered if delivered_first else busy, delivered]}
		var provider = kit["provider"]
		provider._report_lost_session()
		await t.settle()
		await t.settle()
		provider._on_flush_due()
		await t.settle()
		await t.settle()
		if not delivered_first:
			t.equal(provider._flush_wait_seconds, 20.0, "the failure the server answered lengthens the wait")
			t.equal(_patches_for(kit["http"], "s-lost"), 1, "nothing is sent again inside the wait")
			provider._next_interval_flush_at_msec = 0
			provider._on_flush_due()
			await t.settle()
			await t.settle()
			t.equal(_patches_for(kit["http"], "s-lost"), 2, "sent again on the periodic send once the wait passed")
		for i in 2:
			provider._next_interval_flush_at_msec = 0
			provider._on_flush_due()
			await t.settle()
			await t.settle()
		if delivered_first:
			t.equal(_patches_for(kit["http"], "s-lost"), 1, "the counter-case: a delivered end is not sent again")
		else:
			t.equal(_patches_for(kit["http"], "s-lost"), 2, "and once delivered, not again")
		_teardown(kit)

	t.test("a lost session's end still on its way at a re-initialize is the new provider's when it fails")
	for case in ["same game", "delivered", "another game", "erased after"]:
		var directory: String = ROOT + "/lost-in-flight-" + case.replace(" ", "-")
		var crashed := _launch(_cache_at(directory), 9441, FlockConfig.game_key_of(API_URL, API_KEY))
		crashed["tracker"].arm({"session_id": "s-lost", "duration_seconds": 50.0,
			"started_at": "2026-12-01T10:00:00Z"})
		_crash(crashed)
		var client := _client_with_fake_transport(t)
		client._http.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}', "held": true} if case == "delivered"
			else {"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0, "held": true}]}
		var config := FlockConfig.new()
		config.api_url = API_URL
		config.api_key = API_KEY
		config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
		config.offline_cache_directory = directory
		config.asset_cache_enabled = false
		config.persist_sign_in = false
		config.max_attempts = 1
		config.analytics_heartbeat_interval_seconds = 0.0
		config.analytics_event_buffer_flush_interval_seconds = 0.0
		client.initialize(config)
		await _until_held(t, client._http)
		t.equal(_patches_for(client._http, "s-lost"), 1, "%s: the start-up report's end is on its way" % [case])
		if case == "another game":
			config.api_key = OTHER_API_KEY
		client.initialize(config)
		if case == "erased after":
			client.analytics.clear_local_data()
		client._http.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		# Its answer: no connection, after the re-initialize.
		client._http.release()
		await t.settle()
		await t.settle()
		client.events._raise(client.events.offline_changed, [false])
		await t.settle()
		await t.settle()
		if case == "same game":
			t.equal(_patches_for(client._http, "s-lost"), 2, "the new provider sends it once the server is back")
		else:
			t.equal(_patches_for(client._http, "s-lost"), 1,
				"the counter-case, %s: it is not sent again" % [case])
		await _free_client(t, client)

	t.test("a session's end that fails after a re-initialize of the same game is the new provider's to send")
	for same_game in [true, false]:
		var directory: String = ROOT + "/end-after-retire-" + str(same_game)
		var client := _client_with_fake_transport(t)
		client._http.routes = {SESSIONS: [
			{"status": 200, "text": '{"session_id":"s-1"}'},
			{"result_code": HTTPRequest.RESULT_CANT_CONNECT, "status": 0, "held": true},
			{"status": 200, "text": '{"session_id":"s-2"}'},
			{"status": 200, "text": '{"ok":true}'},
			{"status": 200, "text": '{"ok":true}'},
			{"status": 200, "text": '{"ok":true}'},
		]}
		var config := FlockConfig.new()
		config.api_url = API_URL
		config.api_key = API_KEY
		config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
		config.offline_cache_directory = directory
		config.asset_cache_enabled = false
		config.persist_sign_in = false
		config.max_attempts = 1
		config.analytics_auto_start_session = false
		config.analytics_heartbeat_interval_seconds = 0.0
		config.analytics_event_buffer_flush_interval_seconds = 0.0
		client.initialize(config)
		client._session.adopt({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}, "email")
		await t.await_request(client.analytics.start_session())
		client.analytics.end_session()
		await _until_held(t, client._http)
		# A newer session's marker replaces the ending one's, so its failure is sent again at once.
		await t.await_request(client.analytics.start_session())
		if not same_game:
			config.api_key = OTHER_API_KEY
		client.initialize(config)
		client._http.release()
		await t.settle()
		await t.settle()
		client.events._raise(client.events.offline_changed, [false])
		await t.settle()
		await t.settle()
		if same_game:
			t.equal(_patches_for(client._http, "s-1"), 2, "the new provider sends it once the server is back")
		else:
			t.equal(_patches_for(client._http, "s-1"), 1, "the counter-case, another game: it is not sent again")
		await _free_client(t, client)

	t.test("a lost session's bounce is worked out however it ended")
	for case in [["abnormal", false, 3.0, true], ["background_kill", true, 3.0, true],
			["long", false, 30.0, false]]:
		var root := ROOT + "/bounce-" + str(case[0])
		var crashed := _launch(_cache_at(root), 9501)
		crashed["tracker"].arm({"session_id": "s-short", "duration_seconds": case[2]})
		crashed["tracker"].note_backgrounded(case[1])
		_crash(crashed)
		var kit := _kit(t, root)
		kit["config"].analytics_bounce_threshold_seconds = 10.0
		kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		kit["provider"]._report_lost_session()
		await t.settle()
		var sent: Dictionary = JSON.parse_string(_patch_bodies_for(kit["http"], "s-short")[0])
		if case[3]:
			t.check(bool(sent["is_bounce"]), "%s: %ss against a 10s threshold is a bounce" % [case[0], case[2]])
		else:
			t.check(not bool(sent["is_bounce"]), "the counter-case: %ss is not" % [case[2]])
		_teardown(kit)

	t.test("a crash or a background kill before the first heartbeat reports what was played")
	# The heartbeat is off in every kit: only the marker's other refreshes can say.
	for case in [["a foreground crash past the bounce threshold", 45.0, false],
			["a background kill inside it", 4.0, true],
			["the counter-case: a foreground crash inside it", 3.0, false]]:
		var root := ROOT + "/early-crash-%d" % [int(case[1])]
		var kit := _kit(t, root)
		kit["config"].analytics_bounce_threshold_seconds = 10.0
		# Another process than the launch after it, as a crashed one is.
		kit["provider"]._termination._run_id = 9551
		kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-early"}'}]}
		await t.await_request(kit["provider"].start_session())
		kit["provider"]._on_tick(case[1])
		if case[2]:
			kit["provider"]._on_paused()
		_crash(kit)
		_teardown(kit)
		var next := _kit(t, root)
		next["config"].analytics_bounce_threshold_seconds = 10.0
		next["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		next["provider"]._report_lost_session()
		await t.settle()
		var bodies := _patch_bodies_for(next["http"], "s-early")
		var sent: Dictionary = JSON.parse_string(bodies[0]) if not bodies.is_empty() else {}
		if case[1] > 10.0:
			t.check(not bool(sent.get("is_bounce", true)), "%s: not a bounce: %s" % [case[0], sent])
			t.equal(int(sent.get("duration_seconds", 0)), 45, "%s: with the time played" % [case[0]])
		elif case[2]:
			t.equal(int(sent.get("duration_seconds", 0)), 4, "%s: with the time played: %s" % [case[0], sent])
		else:
			t.check(bool(sent.get("is_bounce", false)), "%s: a bounce: %s" % [case[0], sent])
		_teardown(next)

	t.test("app_termination names the SDK version that ran the session")
	var cache := _cache_at(ROOT + "/version")
	var older := _launch(cache, 9601)
	older["tracker"].arm({"session_id": "s-older", "duration_seconds": 5.0})
	var scope: String = older["launches"].own_scope()
	var written := cache.store().read(scope, FlockAnalyticsState.TERMINATION_MARKER_KEY)
	var marker: Dictionary = written.data
	t.equal(FlockTerminationTracker.sdk_version_of(marker), FlockVersion.SDK_VERSION,
		"the marker is written with the version running the session")
	# As the build before an update wrote it.
	marker["_flock_sdk_version"] = "0.9.0"
	cache.store().write(scope, FlockAnalyticsState.TERMINATION_MARKER_KEY, marker)
	_crash(older)
	var updated := _kit(t, ROOT + "/version")
	updated["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	updated["provider"]._report_lost_session()
	await t.settle()
	var term := _spooled_termination(updated["cache"], updated["config"])
	t.equal(str(term.get("sdk_version", "")), "0.9.0", "the version that crashed, not the one reporting it")
	_teardown(updated)

	t.test("app_termination leaves the SDK version out when the marker does not say")
	var unversioned_cache := _cache_at(ROOT + "/no-version")
	var unversioned := _launch(unversioned_cache, 9602)
	unversioned["tracker"].arm({"session_id": "s-unversioned", "duration_seconds": 5.0})
	var unversioned_scope: String = unversioned["launches"].own_scope()
	var bare: Dictionary = unversioned_cache.store().read(
		unversioned_scope, FlockAnalyticsState.TERMINATION_MARKER_KEY).data
	# As a build that did not keep the version wrote it.
	bare.erase("_flock_sdk_version")
	unversioned_cache.store().write(unversioned_scope, FlockAnalyticsState.TERMINATION_MARKER_KEY, bare)
	_crash(unversioned)
	var reporting := _kit(t, ROOT + "/no-version")
	reporting["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	reporting["provider"]._report_lost_session()
	await t.settle()
	var bare_term := _spooled_termination(reporting["cache"], reporting["config"])
	t.check(not bare_term.is_empty(), "the termination is reported")
	t.check(not bare_term.has("sdk_version"), "with no sdk_version rather than an empty one: %s" % [bare_term])
	_teardown(reporting)

	t.test("the heartbeat records no event, and a game may record sdk_heartbeat itself")
	var beat := _kit(t, ROOT + "/heartbeat-pauses")
	beat["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-beat"}'}]}
	await t.await_request(beat["provider"].start_session())
	var waiting_before: int = beat["provider"].waiting_event_count()
	beat["pump"].heartbeat.emit()
	t.equal(beat["provider"].waiting_event_count(), waiting_before, "nothing recorded on the heartbeat")
	t.check(beat["provider"].record_event("sdk_heartbeat"), "the counter-case: the game's own event of that name")
	_teardown(beat)

	await t.settle()
	_cleanup()


# ── Numbers on the wire ──────────────────────────────────────────────────────

func _numbers(t) -> void:
	_cleanup()

	t.test("C2 — whole numbers reach the server as integers, not floats")
	# Godot parses every JSON number as a float, so an authored {"level": 3} read
	# back off the spool would send 3.0 — and the server stores what it is given,
	# silently changing the column's type. Invisible to a live tester, because
	# Godot parses the response as a float either way; the ENCODED body is the
	# only place this can be seen.
	var kit := _kit(t)
	kit["http"].routes = {EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}]}
	kit["provider"].record_event("level_complete", {"level": 3, "score": 1200, "ratio": 0.5})
	await t.await_request(kit["provider"].flush())
	await t.settle()

	var sent := str(kit["http"].bodies.get(EVENTS_BATCH, ""))
	t.check(sent.contains("\"level\":3"), "level must encode as 3, not 3.0 — sent: %s" % [sent])
	t.check(not sent.contains("\"level\":3.0"), "3.0 would silently change the column type")
	t.check(sent.contains("\"score\":1200"), "score must encode as an integer")
	t.check(sent.contains("\"ratio\":0.5"),
		"a genuine fraction must survive — normalizing must not round it away")

	_teardown(kit)
	await t.settle()
	_cleanup()


# ── Client wiring ────────────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.test("C2 — FlockClient exposes Flock.analytics after initialize()")
	# flock_client.gd carries no class_name — it is the autoload script, reached
	# by path, exactly as the other suites reach it.
	var client := preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	config.offline_cache_enabled = false
	var result: FlockResult = client.initialize(config)
	t.check(result.ok, "initialize succeeded")
	t.check(client.analytics != null, "Flock.analytics exists")
	t.check(client.analytics is FlockAnalyticsProvider, "and is the analytics provider")

	t.test("C2 — the lifecycle pump is parented, not orphaned")
	# A RefCounted provider cannot have _process or _notification, so the pump is
	# a Node the client owns. One that was never added to the tree would silently
	# never tick — the session would accrue no time at all.
	var pump: Node = null
	for child in client.get_children():
		if child is FlockLifecyclePump:
			pump = child
	t.check(pump != null, "the pump is a child of the client")
	t.check(pump.is_inside_tree(), "and is in the tree, or it would never tick")

	t.test("C2 — the pump takes its intervals from config")
	config.analytics_heartbeat_interval_seconds = 42.0
	config.analytics_event_buffer_flush_interval_seconds = 7.0
	client.initialize(config)
	for child in client.get_children():
		if child is FlockLifecyclePump:
			t.equal(child.heartbeat_interval_seconds, 42.0, "heartbeat interval wired")
			t.equal(child.flush_interval_seconds, 7.0, "flush interval wired")

	t.test("C3 — re-initializing does not orphan a live session")
	# Any project that switches environment calls initialize() twice. Replacing
	# the provider without shutting the old one down leaves its crash marker
	# armed forever, and the next launch reports a crash that never happened.
	config.analytics_enabled = true
	client.initialize(config)
	client.initialize(config)
	await t.settle()
	t.check(client.analytics != null, "the provider was rebuilt")
	var orphan_check := _next_launch_marker(_cache_at(ROOT), 9191, config.game_key())
	t.check(orphan_check.is_empty() or FlockTerminationTracker.ended_cleanly(orphan_check),
		"re-initializing left a crash marker armed for a session that never crashed")

	t.test("C2 — the master switch turns collection off")
	config.analytics_enabled = false
	client.initialize(config)
	t.check(not client.analytics.is_collecting(), "collection is off")
	t.check(not client.analytics.record_event("ignored"), "and nothing is recorded")

	t.test("C2 — with consent required, nothing is recorded until it is granted")
	config.analytics_enabled = true
	config.analytics_require_explicit_consent = true
	client.initialize(config)
	t.check(client.analytics.requires_consent(), "consent is required")
	t.check(not client.analytics.is_collecting(), "and withheld")
	t.check(not client.analytics.record_event("too_early"), "so nothing is recorded")
	client.analytics.grant_consent()
	t.check(client.analytics.is_collecting(), "granting opens collection")

	await t.settle()
	client.free()


# ── The game key ─────────────────────────────────────────────────────────────

## Which game a project's state belongs to. Only the API URL and the API key reach
## the server, so they are what names the game — and every engine has to agree on
## the value, or the same install keeps one game's state in two places.
func _game_key(t) -> void:
	t.test("C3 — the game key is the first 16 hex characters of the SHA-256 of the URL and the key")
	var key := FlockConfig.game_key_of(API_URL, API_KEY)
	t.equal(key, GAME_KEY, "the value worked out outside the engine from the same UTF-8 text")
	t.equal(key.length(), 16, "16 characters")
	var hex_only := true
	for i in key.length():
		if not "0123456789abcdef".contains(key[i]):
			hex_only = false
	t.check(hex_only, "lowercase hex only, got '%s'" % [key])

	t.test("C3 — the URL's surrounding whitespace, trailing slashes and letter case do not change the game")
	t.equal(FlockConfig.game_key_of("  " + API_URL + " \t", API_KEY), key, "surrounding whitespace")
	t.equal(FlockConfig.game_key_of(API_URL + "/", API_KEY), key, "a trailing slash")
	t.equal(FlockConfig.game_key_of(API_URL + "///", API_KEY), key, "several trailing slashes")
	t.equal(FlockConfig.game_key_of("HTTPS://API.Example.TEST", API_KEY), key, "letter case")
	t.equal(FlockConfig.game_key_of(" HTTPS://Api.Example.Test/ ", API_KEY), key, "all three at once")
	t.equal(FlockConfig.game_key_of(API_URL, " " + API_KEY + "\n"), key,
		"the key's surrounding whitespace")

	t.test("C3 — a different API key or API URL is a different game")
	t.check(FlockConfig.game_key_of(API_URL, OTHER_API_KEY) != key, "another API key")
	t.check(FlockConfig.game_key_of("https://staging.example.test", API_KEY) != key, "another API URL")
	t.check(FlockConfig.game_key_of(API_URL, API_KEY.to_upper()) != key,
		"the key is only trimmed, never lowercased: the server compares it as it is")

	t.test("C3 — a config answers the game key of its own URL and key")
	var config := FlockConfig.new()
	config.api_url = API_URL + "/"
	config.api_key = API_KEY
	t.equal(config.game_key(), key, "FlockConfig.game_key() is game_key_of(api_url, api_key)")


# ── Kept per game ────────────────────────────────────────────────────────────

## Analytics state is kept per game: a project whose API URL or API key changes
## must not send the first game's records to the second game's backend, which has
## never seen the player, answers `analytics.player_not_found`, and the drain then
## drops them.
##
## [b]Driven through FlockClient.initialize()[/b], the real entry point, with a
## fake transport put in before it — so the wiring that picks each store's place
## and the take-over that runs there are what is tested, not a fixture's copy of
## them. Two API keys over one directory are two games on one install; the same
## key again is the next launch of the same game.
func _kept_per_game(t) -> void:
	_cleanup()
	var dir := ROOT + "/games"
	var game_a := FlockConfig.game_key_of(API_URL, API_KEY)

	t.test("C3 — a game's state is never kept where an earlier build's is taken over from")
	# The store drops an empty path segment, so a game scope built from an empty key
	# would BE the install scope — and the next start would take that game's state
	# over as an earlier build's.
	var layout := FlockSnapshotStore.new(dir)
	t.check(layout.path_for(FlockAnalyticsState.game_scope(""), "spooled_events")
		!= layout.path_for(FlockAnalyticsState.install_scope(), "spooled_events"),
		"an empty game key must not land on _state/analytics itself")
	t.equal(FlockAnalyticsState.game_scope(game_a), "_state/analytics/" + game_a,
		"a game's state is kept at _state/analytics/<game key>")

	t.test("C3 — an event recorded under one game is not sent when another game starts")
	var client := _client_with_fake_transport(t)
	var fake = client._http
	_start_game(client, API_KEY, dir)
	t.check(client.analytics.record_event("recorded_for_game_a"), "recorded under game A")
	t.equal(_launch_scopes_holding(dir, game_a, "spooled_events").size(), 1,
		"game A's spool is kept in a launch folder at _state/analytics/<game key>/launches")
	_start_game(client, OTHER_API_KEY, dir)
	fake.routes = {
		SESSIONS: [{"status": 200, "text": '{"session_id":"s-of-game-b"}'}],
		EVENTS_BATCH: [{"status": 200, "text": '{"ok":true,"count":1}'}],
	}
	t.equal(_waiting_apart_from_launch_events(client.analytics), 0, "game B holds none of game A's entries")
	# The real sign-in path: attributes waiting entries, starts a session and drains.
	client.events._raise(client.events.signed_in, [FlockAuthInfo.make("p-1", "email")])
	await t.settle()
	await t.settle()
	t.equal(fake.count(SESSIONS), 1, "signing in to game B started its session (the control)")
	t.check(not str(fake.bodies.get(EVENTS_BATCH, "")).contains("recorded_for_game_a"),
		"but its drain sent nothing of game A's to game B's backend")
	var sent_to_b: FlockResult = await t.await_request(client.analytics.flush())
	t.equal(sent_to_b.value.sent, 0, "and a flush by hand delivers nothing either")
	t.check(not str(fake.bodies.get(EVENTS_BATCH, "")).contains("recorded_for_game_a"), "and sends none of it")

	t.test("C3 — and is sent when its own game starts again")
	_start_game(client, API_KEY, dir)
	t.equal(_waiting_apart_from_launch_events(client.analytics), 1, "game A's entry waited for game A")
	var sent_to_a: FlockResult = await t.await_request(client.analytics.flush())
	t.equal(sent_to_a.value.sent, 1, "and is delivered once game A starts again")
	t.check(str(fake.bodies.get(EVENTS_BATCH, "")).contains("recorded_for_game_a"),
		"the entry delivered is the one recorded under game A")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — a termination marker is reported only by the game that wrote it")
	# Left by a launch of game A that crashed, in another process.
	var crashed_a := _launch(_cache_at(dir), 3001, game_a)
	crashed_a["tracker"].arm({"session_id": "s-of-game-a", "duration_seconds": 30.0})
	_crash(crashed_a)
	client = _client_with_fake_transport(t)
	fake = client._http
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	_start_game(client, OTHER_API_KEY, dir)
	await t.settle()
	t.equal(fake.count(SESSIONS), 0, "game B must not report game A's lost session")
	t.equal(_waiting_apart_from_launch_events(client.analytics), 0, "nor record an app_termination for it")
	_start_game(client, API_KEY, dir)
	await t.settle()
	t.equal(fake.count(SESSIONS), 1, "game A reports it when it starts")
	t.check(fake.last_url.contains("s-of-game-a"), "naming the session game A lost")
	_start_game(client, API_KEY, dir)
	await t.settle()
	t.equal(fake.count(SESSIONS), 1, "and only once")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — consent given under one game holds under another: it is the install's")
	client = _client_with_fake_transport(t)
	_start_game(client, API_KEY, dir, true)
	t.check(not client.analytics.is_collecting(), "withheld until the player decides")
	client.analytics.grant_consent()
	_start_game(client, OTHER_API_KEY, dir, true)
	t.check(client.analytics.is_collecting(), "a grant made under game A holds under game B")
	client.analytics.withdraw_consent()
	_start_game(client, API_KEY, dir, true)
	t.check(not client.analytics.is_collecting(),
		"and a withdrawal made under game B holds under game A")
	t.check(FlockSnapshotStore.new(dir).has("_state/analytics", "consent"),
		"the decision is kept once, at _state/analytics, beside the per-game folders")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — an earlier build's spool, marker and session number go to the first game that starts")
	var earlier := FlockSnapshotStore.new(dir)
	_leave_earlier_build_state(earlier, "recorded_by_an_earlier_build", "s-earlier", 41)
	earlier.write("_state/analytics", "consent", {"granted": true})
	client = _client_with_fake_transport(t)
	fake = client._http
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-new-a"}'}]}
	var config_a := _start_game(client, API_KEY, dir)
	await t.settle()
	t.check(not _spooled_event(client._cache, config_a, "recorded_by_an_earlier_build").is_empty(),
		"the earlier build's event is now game A's")
	t.equal(fake.count(SESSIONS), 1, "the earlier build's lost session is reported by game A")
	t.check(fake.last_url.contains("s-earlier"), "naming the session the earlier build lost")
	var opened_a: FlockResult = await t.await_request(client.analytics.start_session())
	t.check(opened_a.ok, "a session to number")
	t.equal(client.analytics.session_summary().session_number, 42,
		"game A carries on from the earlier build's session number")
	for key in ["spooled_events", "termination_marker", "session_number"]:
		t.check(not earlier.has("_state/analytics", key),
			"the earlier build's %s is gone from the old place" % [key])
	t.check(earlier.has("_state/analytics", "consent"), "consent stays where it was")

	t.test("C3 — and a second game takes none of it")
	var reported: int = fake.count(SESSIONS)
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-new-b"}'}]}
	_start_game(client, OTHER_API_KEY, dir)
	await t.settle()
	t.equal(fake.count(SESSIONS), reported, "game B reports no lost session")
	t.equal(_waiting_apart_from_launch_events(client.analytics), 0, "and holds no earlier entry")
	var opened_b: FlockResult = await t.await_request(client.analytics.start_session())
	t.check(opened_b.ok, "a session to number")
	t.equal(client.analytics.session_summary().session_number, 1,
		"game B counts its own sessions from 1")

	t.test("C3 — the API key never reaches the disk, only the game key does")
	# Read as plain files: the stores would be their own witnesses.
	var leaked: Array = []
	var visited := _find_text_in_files(ProjectSettings.globalize_path(dir),
		[API_KEY, OTHER_API_KEY], leaked)
	t.check(visited >= 6, "only %d files were read — the scan is looking at nothing" % [visited])
	t.equal(leaked, [], "these files or paths carry an API key in plain text")
	var planted := FileAccess.open(ProjectSettings.globalize_path(dir).path_join("planted.txt"),
		FileAccess.WRITE)
	planted.store_string("X-Flock-API-Key: " + API_KEY)
	planted.close()
	var control: Array = []
	_find_text_in_files(ProjectSettings.globalize_path(dir), [API_KEY], control)
	t.equal(control.size(), 1, "the control: a file that does hold the key is found")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — the take-over never replaces a game's own state, and still leaves nothing behind")
	var own := FlockSnapshotStore.new(dir)
	own.write("_state/analytics/" + game_a, "spooled_events", [FlockSpooledEvent.make(
		FlockSpooledEvent.KIND_EVENT, {"event_name": "game_a_own", "player_id": "p-1"}).to_dict()])
	own.write("_state/analytics/" + game_a, "session_number", {"value": 5})
	_leave_earlier_build_state(own, "left_by_an_earlier_build", "s-earlier", 41)
	client = _client_with_fake_transport(t)
	fake = client._http
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'},
		{"status": 200, "text": '{"session_id":"s-own"}'}]}
	config_a = _start_game(client, API_KEY, dir)
	await t.settle()
	t.check(not _spooled_event(client._cache, config_a, "game_a_own").is_empty(),
		"game A's own entry is kept")
	t.check(_spooled_event(client._cache, config_a, "left_by_an_earlier_build").is_empty(),
		"and is not replaced by the earlier build's")
	var opened_own: FlockResult = await t.await_request(client.analytics.start_session())
	t.check(opened_own.ok, "a session to number")
	t.equal(client.analytics.session_summary().session_number, 6,
		"game A carries on from its own session number, not the earlier build's")
	for key in ["spooled_events", "termination_marker", "session_number"]:
		t.check(not own.has("_state/analytics", key),
			"the earlier build's %s is gone from the old place either way" % [key])
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-other"}'}]}
	_start_game(client, OTHER_API_KEY, dir)
	await t.settle()
	t.equal(_waiting_apart_from_launch_events(client.analytics), 0, "so a second game cannot take what game A kept out")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — editing the config resource after initialize() does not move a game's state")
	# The config is a resource the game keeps and can still change. The session
	# number has to stay beside the spool and the marker built at initialize(),
	# not follow the edited resource to a game nothing was sent to.
	var game_b := FlockConfig.game_key_of(API_URL, OTHER_API_KEY)
	client = _client_with_fake_transport(t)
	fake = client._http
	fake.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-edited"}'}]}
	var edited := _start_game(client, API_KEY, dir)
	edited.api_key = OTHER_API_KEY
	var started_edited: FlockResult = await t.await_request(client.analytics.start_session())
	t.check(started_edited.ok, "a session to number")
	var placed := FlockSnapshotStore.new(dir)
	t.check(placed.has("_state/analytics/" + game_a, "session_number"),
		"the session number is kept with game A's spool and marker")
	t.check(not placed.has("_state/analytics/" + game_b, "session_number"),
		"not under the game the edited resource now names")
	t.equal(_launch_scopes_holding(dir, game_a, "termination_marker").size(), 1,
		"and the marker is in game A's launch folder too")
	t.equal(_launch_scopes_holding(dir, game_b, "termination_marker").size(), 0,
		"not in one of the game the edited resource now names")
	await _free_client(t, client)
	_cleanup()

	t.test("C3 — clearing local data erases every game's spool and marker, not only the running game's")
	client = _client_with_fake_transport(t)
	_start_game(client, API_KEY, dir)
	client.analytics.record_event("recorded_for_game_a")
	var crashed := _launch(_cache_at(dir), 4001, game_a)
	crashed["tracker"].arm({"session_id": "s-of-game-a"})
	_crash(crashed)
	_start_game(client, OTHER_API_KEY, dir)
	client.analytics.record_event("recorded_for_game_b")
	client.analytics.clear_local_data()
	t.equal(client.analytics.waiting_event_count(), 0, "the running game's entries are erased")
	t.equal(_launch_scopes_holding(dir, game_a, "spooled_events").size(), 0,
		"and so are another game's, in every launch folder: the player asked for their data on this install to go")
	t.check(_next_launch_marker(_cache_at(dir), 4002, game_a).is_empty(),
		"and another game's termination marker")
	await _free_client(t, client)
	_cleanup()


# ── Fixtures ─────────────────────────────────────────────────────────────────

## What was heard before consent, or before an erase, is gone: Godot 4.5 and later, where the engine reports errors.
func _errors_heard_before(t) -> void:
	t.section("Analytics — errors heard before consent or an erase")
	t.test("an error heard without consent is never reported, not even by a repeat after it is given")
	var asked := _kit(t, ROOT + "/errors-without-consent", true, true)
	var asking: FlockAnalyticsProvider = asked["provider"]
	push_error("Consent test: heard on an earlier frame")
	asking._on_tick(0.016)
	push_error("Consent test: heard on an earlier frame")
	push_error("Consent test: heard on the same frame")
	asking.grant_consent()
	push_error("Consent test: heard after it was given")
	asking._on_tick(0.016)
	asking._report_captured_errors(true)
	t.equal(_errors_recorded(asking, "Consent test"), ["Consent test: heard after it was given"])
	push_error("Consent test: heard on an earlier frame")
	asking._on_tick(0.016)
	t.equal(_errors_recorded(asking, "Consent test"),
		["Consent test: heard after it was given", "Consent test: heard on an earlier frame"],
		"the counter-case: heard again with consent, it is a new error")
	_teardown(asked)

	t.test("an answer given in another copy of the game drops what was heard before it too")
	var beside := _kit(t, ROOT + "/errors-consent-beside", true, true)
	push_error("Beside test: heard without consent")
	FlockConsentStore.new(beside["cache"], true).grant()
	beside["provider"]._read_consent_again()
	beside["provider"]._report_captured_errors(true)
	t.check(beside["provider"].is_collecting(), "the precondition")
	t.equal(_errors_recorded(beside["provider"], "Beside test"), [])
	_teardown(beside)

	t.test("an error heard before the local data is erased is not reported after it, nor are its repeats")
	var erased := _kit(t, ROOT + "/errors-erased", false, true)
	var erasing: FlockAnalyticsProvider = erased["provider"]
	push_error("Erase test: reported before")
	erasing._on_tick(0.016)
	t.equal(_errors_recorded(erasing, "Erase test").size(), 1, "the precondition: it was recorded")
	push_error("Erase test: reported before")
	push_error("Erase test: still waiting")
	erasing._performance = FlockPerformanceWindow.new()
	erasing.clear_local_data()
	erasing._report_captured_errors(true)
	t.equal(_errors_recorded(erasing, "Erase test"), [])
	t.check(erasing._performance == null, "nor are the frame times measured before it")
	erased["config"].analytics_track_performance = true
	erasing._last_tick_usec = Time.get_ticks_usec() - 8_000_000
	erasing.clear_local_data()
	erasing._on_tick(0.016)
	erasing._on_tick(0.016)
	t.check(erasing._performance != null and erasing._performance._total_ms < 5000.0
		and not erasing._performance.has_finished_window(), "nor the time since the last tick before it")
	erased["config"].analytics_track_performance = false
	push_error("Erase test: heard after")
	erasing._on_tick(0.016)
	t.equal(_errors_recorded(erasing, "Erase test"), ["Erase test: heard after"], "the counter-case")
	_teardown(erased)

	t.test("a first yes on a game that was collecting already loses no error")
	var collecting := _kit(t, ROOT + "/errors-already-collecting", false, true)
	push_error("Yes test: waiting")
	collecting["provider"].grant_consent()
	collecting["provider"]._on_tick(0.016)
	t.equal(_errors_recorded(collecting["provider"], "Yes test"), ["Yes test: waiting"])
	_teardown(collecting)


## The messages of the errors waiting to be sent whose message starts with [param start].
func _errors_recorded(provider: FlockAnalyticsProvider, start: String) -> Array:
	var messages := []
	for entry in provider._spool.take(FlockSpooledEvent.KIND_LOG, 100):
		if str(entry.body.get("message")).begins_with(start):
			messages.append(entry.body["message"])
	return messages


## [param capture_exceptions] is off unless a test asks: a listener left on would
## hear every later test's errors.
func _kit(t, root: String = ROOT, require_consent: bool = false,
		capture_exceptions: bool = false, analytics_enabled: bool = true) -> Dictionary:
	var http = AnalyticsFake.new()
	http.configure(API_URL, API_KEY, "gv-1")
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var cache := FlockCache.new(FlockSnapshotStore.new(root), func() -> bool: return false)
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	session.adopt({
		"player_id": "p-1",
		"access_token": "access-token",
		"refresh_token": "refresh-token",
	}, "email")
	var config := FlockConfig.new()
	config.api_url = API_URL
	config.api_key = API_KEY
	config.analytics_heartbeat_interval_seconds = 0.0
	config.analytics_event_buffer_flush_interval_seconds = 0.0
	config.analytics_capture_exceptions = capture_exceptions
	config.analytics_enabled = analytics_enabled
	var pump := FlockLifecyclePump.new()
	t.root.add_child(pump)
	# A launch of its own, as the client gives one, with whatever launches that
	# ended before it left handed over.
	var launches := FlockAnalyticsLaunches.start(cache.store(), config.game_key())
	var spool := FlockEventSpool.new(cache, launches.own_scope(), config.analytics_max_cached_events)
	var tracker := FlockTerminationTracker.new(cache, launches.own_scope())
	launches.hand_over(spool, tracker)
	var provider := FlockAnalyticsProvider.new(
		http, session, events, cache, config, spool,
		FlockConsentStore.new(cache, require_consent), tracker, pump)
	return {
		"http": http, "events": events, "cache": cache, "session": session,
		"config": config, "pump": pump, "provider": provider, "game": config.game_key(),
		"launches": launches,
	}


func _teardown(kit: Dictionary) -> void:
	if kit.has("http") and is_instance_valid(kit["http"]):
		kit["http"].queue_free()
	if kit.has("pump") and is_instance_valid(kit["pump"]):
		kit["pump"].queue_free()


## A FlockClient — the real entry point — with a fake transport put in before
## [code]initialize()[/code], which keeps a transport it already has. Nothing
## reaches a network, and every request is recorded on the fake.
func _client_with_fake_transport(t) -> Node:
	var client: Node = preload("res://addons/flock/core/flock_client.gd").new()
	var fake = AnalyticsFake.new()
	fake.retry_base_delay_seconds = 0.01
	client._http = fake
	client.add_child(fake)
	t.root.add_child(client)
	return client


## The entries waiting apart from app_open, first_launch and app_update, which
## every start of a game records: what a test about something else counts.
static func _waiting_apart_from_launch_events(provider: FlockAnalyticsProvider) -> int:
	var count := 0
	for kind in [FlockSpooledEvent.KIND_EVENT, FlockSpooledEvent.KIND_LOG]:
		for entry in provider._spool.take(kind, 1000000):
			if not [FlockAnalyticsProvider.EVENT_APP_OPEN, FlockAnalyticsProvider.EVENT_FIRST_LAUNCH,
					FlockAnalyticsProvider.EVENT_APP_UPDATE].has(str(entry.body.get("event_name", ""))):
				count += 1
	return count


## One launch of the game at [constant API_URL] with [param api_key], over the
## install at [param directory], with a player signed in. Answers the config.
##
## Signed in with `adopt()`, which raises no `signed_in`, so nothing starts or
## drains on its own; a test that wants the real sign-in path raises it.
func _start_game(client: Node, api_key: String, directory: String,
		require_consent: bool = false, persist_analytics_session: bool = true) -> FlockConfig:
	var config := FlockConfig.new()
	config.api_url = API_URL
	config.api_key = api_key
	config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	config.offline_cache_directory = directory
	config.asset_cache_enabled = false
	config.persist_sign_in = false
	config.analytics_require_explicit_consent = require_consent
	config.analytics_persist_session = persist_analytics_session
	config.analytics_heartbeat_interval_seconds = 0.0
	config.analytics_event_buffer_flush_interval_seconds = 0.0
	client.initialize(config)
	# Where the engine cannot report errors (4.4), the game's own capture notice would be one more entry
	# in every count here; it has its own tests.
	client.analytics._capture_notice_pending = false
	client._session.adopt({
		"player_id": "p-1",
		"access_token": "access-token",
		"refresh_token": "refresh-token",
	}, "email")
	return config


## Lets every deferred answer land, then frees the client. Its own teardown ends
## a live session, as quitting does.
func _free_client(t, client: Node) -> void:
	await t.settle()
	client.free()


## The launch folders of [param game] under [param directory] holding a file for
## [param key], read as the store lays them out.
func _launch_scopes_holding(directory: String, game: String, key: String) -> Array[String]:
	var store := FlockSnapshotStore.new(directory)
	var holding: Array[String] = []
	for scope in store.child_scopes(FlockAnalyticsLaunches.launches_scope(game)):
		if store.has(scope, key):
			holding.append(scope)
	return holding


func _cache_at(directory: String) -> FlockCache:
	return FlockCache.new(FlockSnapshotStore.new(directory), func() -> bool: return false)


## Leaves [param session_id] as a crashed launch would.
func _leave_a_crashed_session(root: String, session_id: String) -> void:
	var crashed := _launch(_cache_at(root), 9401)
	crashed["tracker"].arm({"session_id": session_id, "duration_seconds": 5.0, "started_at": "2026-12-01T10:00:00Z"})
	_crash(crashed)


## A launch that has reported what earlier ones left, its session routes answering [param answers].
func _launch_reporting(t, root: String, answers: Array) -> Dictionary:
	var kit := _kit(t, root)
	kit["config"].analytics_auto_start_session = false
	kit["http"].max_attempts = 1
	kit["http"].routes = {SESSIONS: answers}
	kit["provider"]._report_lost_session()
	for i in 3:
		await t.settle()
	return kit


## Ends [param kit]'s launch, so the next one takes over its folder.
func _end_kit(kit: Dictionary) -> void:
	kit["launches"].release()
	_teardown(kit)


## One launch of [param game]'s analytics over [param cache], as the client makes
## one: a folder of its own, held, with a tracker and a spool in it and whatever
## launches that ended before it left handed over. [param run_id] stands for the
## process.
func _launch(cache: FlockCache, run_id: int, game: String = GAME_KEY) -> Dictionary:
	var launches := FlockAnalyticsLaunches.start(cache.store(), game)
	var tracker := FlockTerminationTracker.new(cache, launches.own_scope(), run_id)
	var spool := FlockEventSpool.new(cache, launches.own_scope(), 100)
	launches.hand_over(spool, tracker)
	return {"launches": launches, "tracker": tracker, "spool": spool}


## Ends [param launch] the way a crash does: nothing written, the lock simply let
## go — what the system does when a process dies.
func _crash(launch: Dictionary) -> void:
	preload("res://tests/test_launch_folders.gd").crash(launch)


## The first lost session the next launch of [param game] is handed, or {}. That
## launch then quits cleanly.
func _next_launch_marker(cache: FlockCache, run_id: int, game: String = GAME_KEY) -> Dictionary:
	var next := _launch(cache, run_id, game)
	var marker: Dictionary = next["tracker"].take_unreported()
	next["launches"].release()
	return marker


## What the next launch is handed once [param kit]'s launch has quit.
func _next_launch_marker_after_kit(kit: Dictionary, run_id: int) -> Dictionary:
	if kit.has("launches"):
		kit["launches"].release()
	return _next_launch_marker(kit["cache"], run_id, kit["game"])


## What a build before 0.17.2 left: one spool, one termination marker (a previous
## process's, with its run record) and one session number, shared by every game,
## at `_state/analytics`. Written with the literal layout that build used, so a
## rename of a key or a scope here cannot follow the code it is checking.
func _leave_earlier_build_state(store: FlockSnapshotStore, event_name: String,
		session_id: String, session_number: int) -> void:
	store.write("_state/analytics", "spooled_events", [FlockSpooledEvent.make(
		FlockSpooledEvent.KIND_EVENT, {"event_name": event_name, "player_id": "p-1"}).to_dict()])
	store.write("_state/analytics", "termination_marker",
		{"session_id": session_id, "duration_seconds": 12.0, "_flock_run": 1})
	store.write("_state/analytics", "session_number", {"value": session_number})


## Every file under [param path] whose path or text holds one of [param texts],
## appended to [param found]. Answers how many files were read.
func _find_text_in_files(path: String, texts: Array, found: Array) -> int:
	var dir := DirAccess.open(path)
	if dir == null:
		return 0
	var read := 0
	for file_name in dir.get_files():
		var file_path := path.path_join(file_name)
		var text := FileAccess.get_file_as_string(file_path)
		read += 1
		for needle in texts:
			if file_path.contains(needle) or text.contains(needle):
				found.append(file_path)
	for directory_name in dir.get_directories():
		read += _find_text_in_files(path.path_join(directory_name), texts, found)
	return read


func _cache() -> FlockCache:
	return FlockCache.new(FlockSnapshotStore.new(ROOT), func() -> bool: return false)


func _cleanup() -> void:
	_delete_tree(ProjectSettings.globalize_path(ROOT))


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if dir.current_is_dir():
			_delete_tree(path.path_join(name))
		else:
			DirAccess.remove_absolute(path.path_join(name))
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


# ── The two surfaces ─────────────────────────────────────────────────────────

## Every recording method must say which SURFACE it belongs to, in its own docs.
##
## [b]This provider carries two families that are read by different people on
## different dashboards[/b] — analytics over `/v1/analytics/*` on Game Metrics,
## log_event over `/v1/log_event` on Diagnostics. The distinction is documentary
## rather than structural (one provider owns both, deliberately), and a
## documentary rule is exactly the kind that rots: the next method added here
## will be classified by whoever writes it, or not at all.
##
## [b]So it is scanned rather than trusted.[/b] The rule is derived from the
## source, not from a list restated here — every public `log_*` method must
## carry the log_event tag, so a `log_warning()` added later fails this until it
## is classified.
##
## [b]The control is that non-recording methods carry NO tag.[/b] A scan that
## matched everything would pass just as happily, and would be proving nothing.
func _surface_classification(t) -> void:
	t.test("C2/C3 — analytics and log_event are two labelled surfaces")
	const ANALYTICS_TAG := "Surface:[/b] analytics"
	const LOG_TAG := "Surface:[/b] log_event"
	# The five analytics recording calls. The log_event side is NOT listed: it is
	# derived below from the `log_` prefix, so a new one cannot slip past.
	const ANALYTICS_METHODS := ["start_session", "end_session", "record_screen",
			"record_event", "record_transaction", "record_level_start", "record_level_complete",
			"record_level_fail", "record_checkpoint", "record_tutorial_step", "record_settings_change",
			"record_match_start", "record_match_complete"]
	# Methods that reach the server or read state but record nothing — the
	# control. These must carry no surface tag at all.
	const UNTAGGED_METHODS := ["is_collecting", "requires_consent", "grant_consent",
			"withdraw_consent", "flush", "clear_local_data", "waiting_event_count"]

	var source := FileAccess.get_file_as_string(
			"res://addons/flock/providers/analytics.gd")
	t.check(not source.is_empty(), "analytics.gd is readable")

	# Map every public method to the doc block directly above it.
	var docs := {}
	var block: Array[String] = []
	for line in source.split("
"):
		if line.begins_with("##"):
			block.append(line)
		elif line.begins_with("func "):
			var name := line.substr(5, line.find("(") - 5)
			docs[name] = "
".join(block)
			block = []
		elif not line.strip_edges().is_empty():
			block = []

	var log_methods: Array[String] = []
	for name in docs:
		if str(name).begins_with("log_"):
			log_methods.append(name)
	t.equal(log_methods.size(), 3,
			"three log_event categories are declared, no more and no fewer")

	for name in log_methods:
		var doc: String = docs[name]
		t.check(doc.contains(LOG_TAG),
				"%s() is tagged as the log_event surface" % [name])
		t.check(not doc.contains(ANALYTICS_TAG),
				"%s() is not ALSO tagged analytics" % [name])
		t.check(doc.contains("Diagnostics ->"),
				"%s() names the Diagnostics dashboard it lands on" % [name])

	for name in ANALYTICS_METHODS:
		t.check(docs.has(name), "%s() exists on the provider" % [name])
		if not docs.has(name):
			continue
		var doc: String = docs[name]
		t.check(doc.contains(ANALYTICS_TAG),
				"%s() is tagged as the analytics surface" % [name])
		t.check(not doc.contains(LOG_TAG),
				"%s() is not ALSO tagged log_event" % [name])
		t.check(doc.contains("Game Metrics"),
				"%s() names the Game Metrics dashboard it lands on" % [name])

	# The control. Without this the scan above would pass on a file that tagged
	# every method, which would classify nothing.
	for name in UNTAGGED_METHODS:
		t.check(docs.has(name), "%s() exists on the provider" % [name])
		if not docs.has(name):
			continue
		var doc: String = docs[name]
		t.check(not doc.contains(ANALYTICS_TAG) and not doc.contains(LOG_TAG),
				"%s() records nothing, so it carries no surface tag" % [name])

	# Exactly as many tags as recording methods — a stray tag fails too.
	t.equal(source.count(ANALYTICS_TAG), ANALYTICS_METHODS.size(),
			"one analytics tag per analytics recording method")
	t.equal(source.count(LOG_TAG), log_methods.size(),
			"one log_event tag per log category")

	# The class doc has to carry the distinction as well: a reader who never
	# scrolls to a method still has to be told these are two different things.
	t.check(source.contains("TWO SEPARATE SURFACES"),
			"the class doc states the two surfaces up front")
	t.check(source.contains("Dashboards -> Game Metrics")
			and source.contains("Diagnostics -> Errors")
			and source.contains("Diagnostics -> Events"),
			"the class doc names all three dashboard destinations")


# ── The two docs pages ───────────────────────────────────────────────────────

## The comparison table is duplicated across both docs pages and must not drift.
##
## [b]`addons/flock/docs/analytics.md` and `diagnostics.md` each open with the same
## table[/b], because a reader arriving at either one needs the whole split
## rather than half of it. Duplication is the right call there — and it is only
## safe while the two copies agree, which nothing checked.
##
## [b]The load-bearing invariant is the COLUMN ORDER.[/b] Analytics is column
## one on both pages, including on the diagnostics page where its own subject
## is column two. That is what makes the shared rows byte-identical and
## therefore comparable at all; flip one page and every row silently means the
## opposite while still reading perfectly.
##
## [b]The dashboard names are pinned against the PROVIDER, not just against each
## other.[/b] Two docs agreeing with one another and disagreeing with the code
## is the same defect wearing a tidier face.
func _docs_agree(t) -> void:
	t.test("C2/C3 — both docs pages tell the same story about the split")
	const ANALYTICS_DOC := "res://addons/flock/docs/analytics.md"
	const DIAGNOSTICS_DOC := "res://addons/flock/docs/diagnostics.md"
	# Rows carried by BOTH tables. `Calls` is analytics.md's alone — the
	# diagnostics page has a fuller per-category table right below it.
	const SHARED_ROWS := ["Answers", "Read by", "Routes", "Dashboard"]
	# Written with an arrow in prose and with `->` in GDScript doc comments.
	const DESTINATIONS := ["Dashboards → Game Metrics",
			"Diagnostics → Events", "Diagnostics → Errors"]

	var analytics := _comparison_table(FileAccess.get_file_as_string(ANALYTICS_DOC))
	var diagnostics := _comparison_table(FileAccess.get_file_as_string(DIAGNOSTICS_DOC))

	# Vacuity guard: a missing or unparsed table must fail here rather than make
	# every comparison below trivially true over two empty dictionaries.
	t.check(analytics.size() >= 5, "the analytics page's table parsed (%d rows)" % [analytics.size()])
	t.check(diagnostics.size() >= 5, "the diagnostics page's table parsed (%d rows)" % [diagnostics.size()])
	if analytics.size() < 5 or diagnostics.size() < 5:
		return

	# Column order, on BOTH pages. Everything below rests on this.
	for page in [["analytics.md", analytics], ["diagnostics.md", diagnostics]]:
		var name: String = page[0]
		var table: Dictionary = page[1]
		var header: PackedStringArray = table["__header__"]
		t.equal(header.size(), 2, "%s: the table compares exactly two surfaces" % [name])
		if header.size() != 2:
			continue
		t.check(header[0].contains("Analytics") and not header[0].contains("Log events"),
				"%s: analytics is column one" % [name])
		t.check(header[1].contains("Log events"),
				"%s: log events is column two" % [name])

	# The shared rows are identical, cell for cell.
	for label in SHARED_ROWS:
		t.check(analytics.has(label), "analytics.md carries the '%s' row" % [label])
		t.check(diagnostics.has(label), "diagnostics.md carries the '%s' row" % [label])
		if not analytics.has(label) or not diagnostics.has(label):
			continue
		t.equal(analytics[label], diagnostics[label],
				"the '%s' row is identical on both pages" % [label])

	# Every destination is named, on both pages and in the provider.
	var provider := FileAccess.get_file_as_string(
			"res://addons/flock/providers/analytics.gd")
	t.check(not provider.is_empty(), "analytics.gd is readable")
	for destination in DESTINATIONS:
		var arrowless: String = destination.replace("→", "->")
		t.check(provider.contains(arrowless),
				"the provider names '%s'" % [arrowless])
		for page in [["analytics.md", analytics], ["diagnostics.md", diagnostics]]:
			var row: PackedStringArray = page[1].get("Dashboard", PackedStringArray())
			t.check("|".join(row).contains(destination),
					"%s names '%s'" % [page[0], destination])

	# The control: a swap that kept both strings present would pass everything
	# above. The analytics column must not name Diagnostics, and vice versa.
	for page in [["analytics.md", analytics], ["diagnostics.md", diagnostics]]:
		var row: PackedStringArray = page[1].get("Dashboard", PackedStringArray())
		if row.size() != 2:
			t.check(false, "%s: the Dashboard row has two cells" % [page[0]])
			continue
		t.check(row[0].contains("Game Metrics") and not row[0].contains("Diagnostics"),
				"%s: the analytics column points ONLY at Game Metrics" % [page[0]])
		t.check(row[1].contains("Diagnostics") and not row[1].contains("Game Metrics"),
				"%s: the log-event column points ONLY at Diagnostics" % [page[0]])


## Pulls a docs page's leading comparison table as {row label: cells}.
##
## The header lands under `__header__`, which cannot collide with a row label
## because a label is whatever sits in the first cell of a `| … |` line.
func _comparison_table(source: String) -> Dictionary:
	var out := {}
	var started := false
	for line in source.split("
"):
		var trimmed := line.strip_edges()
		if not started:
			if trimmed.begins_with("| |"):
				started = true
				# Drop the empty label cell, so the header lines up with a data row.
				out["__header__"] = _cells(trimmed).slice(1)
			continue
		if not trimmed.begins_with("|"):
			break
		if trimmed.begins_with("|---"):
			continue
		var cells := _cells(trimmed)
		if cells.size() >= 1:
			out[cells[0]] = cells.slice(1)
	return out


## The cells of one markdown table row, trimmed, without the outer pipes.
func _cells(row: String) -> PackedStringArray:
	var out := PackedStringArray()
	var parts := row.split("|")
	# The leading and trailing pipes produce an empty first and last part.
	for i in range(1, parts.size() - 1):
		out.append(parts[i].strip_edges())
	return out


# ── The auto-fired session events ────────────────────────────────────────────

## The session ROUTE carries four fields; these events carry the rest.
##
## [b]`SessionEndRequest` declares exactly `duration_seconds`, `ended_at`,
## `is_bounce` and `screens_viewed`.[/b] The end REASON, the pause count, the
## frame-rate range and the session number are accounted for all through play and
## have no field to travel in — so before `session_end` existed they were
## computed and thrown away. Same for the crash classification, which was
## computed and `print()`ed.
##
## [b]What makes these assertable is that they are SPOOLED, not sent.[/b] The
## body is on disk the moment the session ends, so a test reads it back off a
## second spool over the same cache rather than intercepting a request.
func _session_events(t) -> void:
	t.test("C2/C3 — the session events carry what the route cannot")

	# ── the pure builder ──
	var s := FlockAnalyticsSession.new()
	s.session_id = "s-9"
	s.session_number = 3
	s.duration_seconds = 41.4
	s.record_screen("shop")
	s.record_screen("menu")
	s.pause()
	s.resume()
	s.mark_ended(FlockAnalyticsSession.REASON_TIMEOUT)
	var props := s.end_event_properties(10.0)

	t.equal(str(props.get("reason", "")), "timeout",
			"the end reason reaches the event as `reason` — the route has no field for it")
	t.check(not props.has("end_reason"), "under that one name only")
	t.equal(int(props.get("session_number", 0)), 3, "session number travels")
	t.check(not bool(props.get("is_first_session", true)),
			"session 3 is not the player's first")
	t.equal(int(props.get("pause_count", -1)), 1, "pause count travels")
	t.equal(int(props.get("screens_viewed", 0)), 2, "screens viewed travels")
	t.check(not bool(props.get("is_bounce", true)), "41s against a 10s threshold is no bounce")
	t.equal(int(props.get("duration_seconds", 0)), 41, "duration is rounded, not truncated")

	# The control. Without this the builder could simply be to_summary() renamed,
	# which would put a 100-name array on an event the screen_view stream already
	# reports one at a time.
	t.check(not props.has("screen_names"),
			"screen_names is NOT duplicated onto the session event")

	# Absent rather than zero: a reported 0 fps and a session that never sampled
	# are different facts, and averaging the first reads a number no frame produced.
	t.check(not props.has("average_fps"), "no fps keys when nothing was sampled")
	var sampled := FlockAnalyticsSession.new()
	sampled.sample_fps(30.0)
	sampled.sample_fps(90.0)
	var with_fps := sampled.end_event_properties(10.0)
	t.equal(float(with_fps.get("min_fps", 0.0)), 30.0, "min fps travels — the route has no field")
	t.check(not with_fps.has("max_fps"), "the maximum stays on the device: every client sends the average and minimum")
	t.equal(float(with_fps.get("average_fps", 0.0)), 60.0, "average fps travels")

	# A short session IS a bounce, so the predicate is not stuck on one answer.
	var brief := FlockAnalyticsSession.new()
	brief.duration_seconds = 2.0
	t.check(bool(brief.end_event_properties(10.0).get("is_bounce", false)),
			"2s against a 10s threshold IS a bounce")

	# ── fired on a normal end ──
	var kit := _kit(t, ROOT + "/end_logout")
	kit["http"].routes = {SESSIONS: [
		{"status": 200, "text": '{"session_id":"s-1"}'},
		{"status": 200, "text": '{"ok":true}'},
	]}
	var started = await t.await_request(kit["provider"].start_session())
	t.check(started.ok, "the session started (end_session no-ops without one)")
	await t.await_request(kit["provider"].end_session(FlockAnalyticsSession.REASON_LOGOUT))
	var ended := _spooled_event(kit["cache"], kit["config"],
			FlockAnalyticsProvider.EVENT_SESSION_END)
	t.check(not ended.is_empty(), "ending a session spools a session_end event")
	if not ended.is_empty():
		t.equal(str(ended.get("event_category", "")), FlockAnalyticsProvider.CATEGORY_SESSION,
				"session_end is categorised so a game can filter it out as a group")
		var body: Dictionary = ended.get("properties", {})
		t.equal(str(body.get("reason", "")), "sign_out",
				"the reason the caller gave is the reason reported")
	_teardown(kit)

	# ── fired on the QUIT path, which never calls end_session() ──
	var quit_kit := _kit(t, ROOT + "/end_quit")
	quit_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-2"}'}]}
	var quit_started = await t.await_request(quit_kit["provider"].start_session())
	t.check(quit_started.ok, "the session started before the quit path ran")
	quit_kit["provider"]._shutdown()
	var on_quit := _spooled_event(quit_kit["cache"], quit_kit["config"],
			FlockAnalyticsProvider.EVENT_SESSION_END)
	t.check(not on_quit.is_empty(),
			"the quit path spools session_end too — it issues no request, so this is the only record")
	if not on_quit.is_empty():
		t.equal(str(Dictionary(on_quit.get("properties", {})).get("reason", "")),
				FlockAnalyticsSession.REASON_QUIT, "a quit reports as a quit")
	_teardown(quit_kit)

	# ── the crash classification is REPORTED, not printed ──
	for case in [["abnormal", false, FlockTerminationTracker.CLASS_ABNORMAL],
			["background kill", true, FlockTerminationTracker.CLASS_BACKGROUND_KILL]]:
		var label: String = case[0]
		var backgrounded: bool = case[1]
		var expected: String = case[2]
		var foreign := _launch(_cache_at(ROOT + "/term_" + expected), 2001,
				FlockConfig.game_key_of(API_URL, API_KEY))
		foreign["tracker"].arm({
			"session_id": "dead-1", "session_number": 7,
			"started_at": "2026-09-12T10:00:00Z", "duration_seconds": 90.0,
			"screens_viewed": 4,
		})
		foreign["tracker"].note_backgrounded(backgrounded)
		_crash(foreign)
		var crash_kit := _kit(t, ROOT + "/term_" + expected)
		crash_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
		crash_kit["provider"]._report_lost_session()
		t.equal(_spooled_event(crash_kit["cache"], crash_kit["config"],
				FlockAnalyticsProvider.EVENT_APP_TERMINATION), {},
				"%s: app_termination is no analytics event" % [label])
		var p := _spooled_termination(crash_kit["cache"], crash_kit["config"])
		t.check(not p.is_empty(), "%s: an app_termination debug log entry is spooled" % [label])
		if not p.is_empty():
			t.equal(str(p.get("classification", "")), expected,
					"%s: the classification reaches the event, not just the console" % [label])
			t.equal(str(p.get("previous_session_id", "")), "dead-1",
					"%s: names the session that died" % [label])
			t.equal(str(p.get("last_alive_at", "")), "2026-09-12T10:01:30Z",
					"%s: last_alive_at is started_at + the duration the marker last recorded" % [label])
		_teardown(crash_kit)

	# The counter-case: a quit that ended its session cleanly is no fault, so the next
	# launch delivers its end and logs nothing.
	var quitter := _launch(_cache_at(ROOT + "/term_clean"), 2002,
			FlockConfig.game_key_of(API_URL, API_KEY))
	quitter["tracker"].note_quit()
	quitter["tracker"].mark_ended({"session_id": "quit-1", "started_at": "2026-09-12T10:00:00Z",
			"duration_seconds": 30.0})
	_crash(quitter)
	var clean_kit := _kit(t, ROOT + "/term_clean")
	clean_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	clean_kit["provider"]._report_lost_session()
	t.equal(_spooled_termination(clean_kit["cache"], clean_kit["config"]), {},
			"a clean quit: no app_termination log entry")
	_teardown(clean_kit)

	# ── the marker starts with the launch, so a death with no session is reported ──
	var game_key := FlockConfig.game_key_of(API_URL, API_KEY)
	for case in [["before any session", false], ["after its session was delivered", true]]:
		t.test("a launch that dies %s is reported, with no session id" % [case[0]])
		var root: String = ROOT + "/term_no_session_%s" % [case[1]]
		var bare := _launch(_cache_at(root), 2003, game_key)
		t.check(bare["tracker"].begin_launch(), "the marker starts with the launch")
		if case[1]:
			bare["tracker"].arm({"session_id": "s-delivered", "started_at": "2026-09-12T10:00:00Z"})
			bare["tracker"].disarm_for_session("s-delivered")
		_crash(bare)
		var bare_kit := _kit(t, root)
		bare_kit["provider"]._report_lost_session()
		var died := _spooled_termination(bare_kit["cache"], bare_kit["config"])
		t.equal(str(died.get("classification", "")), FlockTerminationTracker.CLASS_ABNORMAL,
				"reported as abnormal: %s" % [died])
		t.check(not died.has("previous_session_id"), "with no previous_session_id")
		t.check(str(died.get("last_alive_at", "")).ends_with("Z"), "with when it was last alive")
		t.equal(str(died.get("sdk_version", "")), FlockVersion.SDK_VERSION, "and the version that ran it")
		t.equal(_spooled_event(bare_kit["cache"], bare_kit["config"], FlockAnalyticsProvider.EVENT_SESSION_END), {},
				"and no session_end: there was no session to end")
		_teardown(bare_kit)

	# Through the provider, as a game runs it: the launch's start begins the marker,
	# the heartbeat keeps it current, the process's own end is the quit.
	for ending in ["dies", "quits"]:
		t.test("a provider whose launch %s before any session" % [ending])
		var root: String = ROOT + "/term_provider_%s" % [ending]
		var first := _kit(t, root)
		# Another process than the launch after it, as an ended one is.
		first["provider"]._termination._run_id = 9561
		first["provider"]._report_lost_session()
		var began: Dictionary = first["provider"]._termination._last_written
		first["provider"]._on_heartbeat()
		t.check(not is_same(first["provider"]._termination._last_written, began),
				"%s: the heartbeat rewrites the marker with no session live" % [ending])
		if ending == "quits":
			first["provider"]._shut_down_as_the_process_ends()
		_crash(first)
		_teardown(first)
		var second := _kit(t, root)
		second["provider"]._report_lost_session()
		var reported := _spooled_terminations(second["cache"], second["config"])
		if ending == "dies":
			t.equal(reported.size(), 1, "dies: one app_termination: %s" % [reported])
		else:
			t.equal(reported, [], "quits: nothing reported")
		_teardown(second)

	t.test("a launch that quits with no session leaves nothing to report")
	var quit_bare := _launch(_cache_at(ROOT + "/term_no_session_quit"), 2004, game_key)
	quit_bare["tracker"].begin_launch()
	quit_bare["tracker"].note_quit()
	quit_bare["launches"].release()
	var quit_bare_kit := _kit(t, ROOT + "/term_no_session_quit")
	quit_bare_kit["provider"]._report_lost_session()
	t.equal(_spooled_termination(quit_bare_kit["cache"], quit_bare_kit["config"]), {},
			"a quit: no app_termination log entry")
	_teardown(quit_bare_kit)

	t.test("a launch that dies after its session ended, the end unsent, reports both")
	var unsent := _launch(_cache_at(ROOT + "/term_ended_unsent"), 2005, game_key)
	unsent["tracker"].begin_launch()
	var ended_session := {"session_id": "s-unsent", "started_at": "2026-09-12T10:00:00Z", "duration_seconds": 20.0}
	unsent["tracker"].arm(ended_session)
	unsent["tracker"].mark_ended(ended_session, "2026-09-12T10:00:20Z")
	_crash(unsent)
	var unsent_kit := _kit(t, ROOT + "/term_ended_unsent")
	unsent_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	unsent_kit["provider"]._report_lost_session()
	await t.settle()
	var after_end := _spooled_termination(unsent_kit["cache"], unsent_kit["config"])
	t.equal(str(after_end.get("classification", "")), FlockTerminationTracker.CLASS_ABNORMAL,
			"the launch died: %s" % [after_end])
	t.equal(str(after_end.get("previous_session_id", "")), "s-unsent", "naming the session it last ran")
	t.check(_patches_for(unsent_kit["http"], "s-unsent") >= 1, "and the session's end is delivered")
	t.equal(_spooled_event(unsent_kit["cache"], unsent_kit["config"], FlockAnalyticsProvider.EVENT_SESSION_END), {},
			"with no second session_end: it recorded its own when it ended")
	_teardown(unsent_kit)

	t.test("a marker from before the launch kept one answers by its session")
	var old_kit := _kit(t, ROOT + "/term_old_marker")
	old_kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"ok":true}'}]}
	var old_markers: Array[Dictionary] = [
		{"session_id": "s-old-quit", "started_at": "2026-09-12T10:00:00Z", "_flock_clean": true},
		{"session_id": "s-old-crash", "started_at": "2026-09-12T10:00:00Z"}]
	old_kit["provider"]._termination.receive_markers(old_markers)
	old_kit["provider"]._report_lost_session()
	await t.settle()
	var old_reports := _spooled_terminations(old_kit["cache"], old_kit["config"])
	t.equal(old_reports.map(func(d): return d.get("previous_session_id")), ["s-old-crash"],
			"the crashed one only, not the quit one: %s" % [old_reports])
	_teardown(old_kit)


## The first spooled ANALYTICS event with this name, or {} — read back off a
## second spool over the same cache, so it is the bytes on disk being asserted
## rather than anything still in memory.
## The `extra_data` of the first spooled `app_termination` debug log entry, or {},
## read off the disk like [method _spooled_event].
func _spooled_termination(cache: FlockCache, config: FlockConfig) -> Dictionary:
	var all := _spooled_terminations(cache, config)
	return all[0] if not all.is_empty() else {}


## The `extra_data` of every spooled `app_termination` debug log entry, oldest first.
func _spooled_terminations(cache: FlockCache, config: FlockConfig) -> Array:
	var found: Array = []
	for scope in cache.store().child_scopes(FlockAnalyticsLaunches.launches_scope(config.game_key())):
		var spool := FlockEventSpool.new(cache, scope, config.analytics_max_cached_events)
		for entry in spool.take(FlockSpooledEvent.KIND_LOG, 100):
			var body: Dictionary = entry.body
			var data: Dictionary = body.get("data", {})
			if str(body.get("message", "")) == FlockAnalyticsProvider.EVENT_APP_TERMINATION:
				assert(str(data.get("type", "")) == FlockAnalyticsProvider.LOG_DEBUG)
				found.append(data.get("extra_data", {}))
	return found


func _spooled_event(cache: FlockCache, config: FlockConfig, event_name: String) -> Dictionary:
	for scope in cache.store().child_scopes(FlockAnalyticsLaunches.launches_scope(config.game_key())):
		var spool := FlockEventSpool.new(cache, scope, config.analytics_max_cached_events)
		for entry in spool.take(FlockSpooledEvent.KIND_EVENT, 100):
			var body: Dictionary = entry.body
			if str(body.get("event_name", "")) == event_name:
				return body
	return {}


# ── The analytics every Flock client sends alike ─────────────────────────────

## The events in [param provider]'s queue named [param event_name], oldest first.
static func _queued(provider: FlockAnalyticsProvider, event_name: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry in provider._spool.take(FlockSpooledEvent.KIND_EVENT, 1000000):
		if str(entry.body.get("event_name", "")) == event_name:
			out.append(entry.body)
	return out


static func _properties_of(body: Dictionary) -> Dictionary:
	return body.get("properties", {}) if body.get("properties") is Dictionary else {}


func _analytics_parity(t) -> void:
	t.section("Analytics parity — the session record, default events and parameters, the tracking plan")

	t.test("the end reasons are the words every client sends, and the 1.0 names still compile")
	t.equal([FlockAnalyticsSession.REASON_QUIT, FlockAnalyticsSession.REASON_TIMEOUT,
			FlockAnalyticsSession.REASON_SIGN_OUT, FlockAnalyticsSession.REASON_PLAYER_CHANGED,
			FlockAnalyticsSession.REASON_RESTARTED, FlockAnalyticsSession.REASON_ENDED_BY_THE_GAME,
			FlockAnalyticsSession.REASON_UNEXPECTED_EXIT],
		["quit", "timeout", "sign_out", "player_changed", "restarted", "ended_by_the_game", "unexpected_exit"])
	t.equal(FlockAnalyticsSession.REASON_MANUAL, "ended_by_the_game", "the old name holds the new word")
	t.equal(FlockAnalyticsSession.REASON_LOGOUT, "sign_out")

	t.test("session_end's properties: rounded, a bounce judged on what was played, fps to one decimal")
	var props := FlockAnalyticsSession.end_event_properties_of(
		{"duration_seconds": 9.5, "session_number": 1, "screens_viewed": 2, "pause_count": 1,
			"average_fps": 59.96, "min_fps": 30.04}, "quit", 10.0)
	t.equal(props, {"reason": "quit", "duration_seconds": 10, "screens_viewed": 2, "is_bounce": true,
		"session_number": 1, "is_first_session": true, "pause_count": 1, "average_fps": 60.0, "min_fps": 30.0},
		"9.5 s rounds to 10 but is judged a bounce on what was played")
	var empty_marker := FlockAnalyticsSession.end_event_properties_of({"session_number": null}, "quit", 0.0)
	t.equal(empty_marker["session_number"], 1, "a marker with nothing in it reads as a first session")
	t.check(not empty_marker["is_bounce"], "the counter-case: a threshold of 0 never marks a bounce")

	# ── the flock_ parameters ──
	t.test("every event carries the flock_ parameters, and the game's own value wins")
	var kit := _kit(t, ROOT + "/parity-parameters")
	kit["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-par"}'}]}
	var provider: FlockAnalyticsProvider = kit["provider"]
	var game_properties := {"flock_platform": "the-game-s-own", "level": 3}
	t.check(provider.record_event("before_a_session", game_properties), "recorded")
	t.equal(game_properties.size(), 2, "the game's dictionary is copied, never changed")
	var before := _properties_of(_queued(provider, "before_a_session")[0])
	t.equal(before.get("flock_platform"), "the-game-s-own", "the game's own key wins")
	t.equal(before.get("flock_sdk_version"), FlockVersion.SDK_VERSION)
	t.check(not before.has("flock_session_number"), "no session number before a session")
	var device := FlockAnalyticsProvider.device_parameters()
	t.equal(device.get("flock_platform"), OS.get_name().to_lower(), "the platform in lower case")
	t.check(not str(device.get("flock_language", "")).contains("_"), "a language tag (en-US), not the engine's en_US")
	for key in device:
		t.check(not str(device[key]).is_empty(), "%s is left out rather than sent empty" % [key])
	await t.await_request(provider.start_session())
	provider.record_event("during_a_session")
	t.equal(_properties_of(_queued(provider, "during_a_session")[0]).get("flock_session_number"),
		provider._session_state.session_number, "the session's number while one runs")
	_teardown(kit)

	# ── reserved names ──
	t.test("record_event refuses the names the SDK or the server records, in that letter case only")
	var reserved := _kit(t, ROOT + "/parity-reserved")
	for name in FlockAnalyticsProvider.RESERVED_EVENT_NAMES:
		t.check(not reserved["provider"].record_event(name), "%s refused" % [name])
	for name in ["session_end", "app_open", "first_launch", "app_update", "screen_view", "store_purchase",
			"session_started", "performance_window", "level_loaded"]:
		t.check(FlockAnalyticsProvider.RESERVED_EVENT_NAMES.has(name), "%s is among them" % [name])
	t.check(reserved["provider"].record_event("Session_End"), "the counter-case: another letter case is the game's own")
	reserved["config"].analytics_send_default_events = false
	t.check(not reserved["provider"].record_event("app_open"), "still refused with the SDK's own events off")
	reserved["config"].analytics_send_default_events = true
	reserved["provider"].record_screen("   ")
	t.equal(_queued(reserved["provider"], "screen_view").size(), 0, "a screen name of only spaces records nothing")
	reserved["provider"].record_screen("shop")
	t.equal(_queued(reserved["provider"], "screen_view").size(), 1, "the counter-case: a real name does")
	_teardown(reserved)

	# ── Send Default Events ──
	t.test("with analytics_send_default_events off, the SDK records none of its own events")
	for on in [true, false]:
		var quiet := _kit(t, ROOT + "/parity-quiet-%s" % [on])
		quiet["config"].analytics_send_default_events = on
		quiet["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-q"}'}, {"status": 200, "text": '{"ok":true}'}]}
		var p: FlockAnalyticsProvider = quiet["provider"]
		p._record_launch_events()
		await t.await_request(p.start_session())
		p.record_screen("shop")
		t.equal(p.session_summary().screens_viewed, 1, "the screen is still counted (%s)" % [on])
		quiet["pump"].heartbeat.emit()
		await t.await_request(p.end_session())
		var recorded := 0
		for name in ["app_open", "screen_view", "session_end"]:
			recorded += _queued(p, name).size()
		if on:
			t.equal(recorded, 3, "the control: on, each is recorded once")
		else:
			t.equal(recorded, 0, "off, none of them")
			t.check(p.record_level_start(1), "and the tracking plan's calls still record")
			t.check(_properties_of(_queued(p, "level_start")[0]).has("flock_platform"), "with the parameters")
		_teardown(quiet)

	t.test("screen_view names the screen as screen_name, under the screen category")
	var screens := _kit(t, ROOT + "/parity-screens")
	screens["provider"].record_screen("shop")
	var viewed := _queued(screens["provider"], "screen_view")[0]
	t.equal(viewed.get("event_category"), "screen")
	t.equal(_properties_of(viewed).get("screen_name"), "shop")
	t.check(not _properties_of(viewed).has("screen"), "under that one name only")
	_teardown(screens)

	# ── reasons on the live paths ──
	t.test("another player signing in without a sign-out ends the session as player_changed")
	var changed := _kit(t, ROOT + "/parity-player-changed")
	changed["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-a"}'},
		{"status": 200, "text": '{"ok":true}'}, {"status": 200, "text": '{"session_id":"s-b"}'}],
		# The sign-in sends what waits; refused, so the end stays to be read here.
		EVENTS_BATCH: [{"status": 503, "text": ""}, {"status": 503, "text": ""}, {"status": 503, "text": ""},
			{"status": 503, "text": ""}, {"status": 503, "text": ""}]}
	await t.await_request(changed["provider"].start_session())
	changed["session"].adopt({"player_id": "p-2", "access_token": "a2", "refresh_token": "r2"}, "email")
	changed["events"]._raise(changed["events"].signed_in, [FlockAuthInfo.make("p-2", "email")])
	await t.settle()
	var ended := _queued(changed["provider"], "session_end")
	t.equal(ended.size(), 1, "one end")
	if ended.size() == 1:
		t.equal(_properties_of(ended[0]).get("reason"), "player_changed")
		t.equal(ended[0].get("player_id"), "p-1", "credited to the player whose session it was")
	_teardown(changed)

	t.test("a session the game ends itself ends as ended_by_the_game")
	var by_game := _kit(t, ROOT + "/parity-by-game")
	by_game["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-g"}'}, {"status": 200, "text": '{"ok":true}'}]}
	await t.await_request(by_game["provider"].start_session())
	await t.await_request(by_game["provider"].end_session())
	t.equal(_properties_of(_queued(by_game["provider"], "session_end")[0]).get("reason"), "ended_by_the_game")
	_teardown(by_game)

	# ── the session start ──
	t.test("the session start carries the SDK version and what earlier launches left unsent")
	var starting := _kit(t, ROOT + "/parity-start")
	starting["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-st"}'}]}
	var spool: FlockEventSpool = starting["provider"]._spool
	spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT,
		{"event_name": "left_by_an_earlier_launch", "player_id": "p-1", "timestamp": "2026-01-02T00:00:00Z"}))
	spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG,
		{"message": "an earlier launch's log", "data": {}, "timestamp": "2026-01-01T00:00:00Z"}))
	starting["provider"].record_event("recorded_this_launch")
	await t.await_request(starting["provider"].start_session())
	var start_body: Dictionary = JSON.parse_string(str(starting["http"].bodies.get(SESSIONS, "{}")))
	t.equal(start_body.get("sdk_version"), FlockVersion.SDK_VERSION)
	t.equal(start_body.get("pending"), {"events": 1.0, "log_events": 1.0, "session_ends": 0.0,
		"oldest_at": "2026-01-01T00:00:00Z"}, "only what earlier launches left, and when the oldest was recorded")
	_teardown(starting)
	var nothing_waiting := _kit(t, ROOT + "/parity-start-empty")
	nothing_waiting["http"].routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-e"}'}]}
	nothing_waiting["provider"].record_event("recorded_this_launch")
	await t.await_request(nothing_waiting["provider"].start_session())
	var empty_body: Dictionary = JSON.parse_string(str(nothing_waiting["http"].bodies.get(SESSIONS, "{}")))
	t.check(not empty_body.has("pending"), "the counter-case: only this launch's own records, and pending is left out")
	_teardown(nothing_waiting)

	t.test("a session start that timed out is not sent again by the transport")
	var lost := _kit(t, ROOT + "/parity-start-lost")
	lost["http"].routes = {SESSIONS: [{"status": 504, "text": ""}, {"status": 200, "text": '{"session_id":"s-l"}'}]}
	await t.await_request(lost["provider"].start_session())
	t.equal(lost["http"].count(SESSIONS), 1, "one start, so a lost reply cannot count one play twice")
	_teardown(lost)

	# ── recovery ──
	t.test("a crashed session gets its session_end as unexpected_exit, with the versions that ran it")
	var crash_dir := ROOT + "/parity-crash"
	var version_before: Variant = ProjectSettings.get_setting("application/config/version", "")
	ProjectSettings.set_setting("application/config/version", "2.0.0")
	var crashed := _launch(_cache_at(crash_dir), 4401, FlockConfig.game_key_of(API_URL, API_KEY))
	crashed["tracker"].arm({"session_id": "s-crashed", "player_id": "p-1", "duration_seconds": 4.0,
		"session_number": 7, "screens_viewed": 2, "pause_count": 1, "started_at": "2026-12-01T10:00:00Z"})
	_crash(crashed)
	ProjectSettings.set_setting("application/config/version", "2.1.0")
	var after_crash := _client_with_fake_transport(t)
	_start_game(after_crash, API_KEY, crash_dir)
	var recovered := _queued(after_crash.analytics, "session_end")
	t.equal(recovered.size(), 1, "one session_end for the crashed session")
	if recovered.size() == 1:
		var recovered_properties := _properties_of(recovered[0])
		t.equal(recovered_properties.get("reason"), "unexpected_exit")
		t.equal(recovered_properties.get("session_number"), 7)
		t.check(recovered_properties.get("is_bounce"), "4 s is a bounce, judged on the marker's length")
		t.equal(recovered_properties.get("flock_app_version"), "2.0.0", "the version that crashed, not the update")
		t.equal(recovered_properties.get("flock_session_number"), 7)
		t.equal(recovered[0].get("session_id"), "s-crashed", "credited to the session that crashed")
		t.equal(recovered[0].get("timestamp"), "2026-12-01T10:00:04Z",
			"dated when the session was last alive, not when this launch found it")
	await _free_client(t, after_crash)
	_cleanup()

	t.test("the counter-case: a session that quit has the one session_end it recorded then")
	var quit_dir := ROOT + "/parity-quit"
	var quitting := _client_with_fake_transport(t)
	_start_game(quitting, API_KEY, quit_dir)
	quitting._http.routes = {SESSIONS: [{"status": 200, "text": '{"session_id":"s-quit"}'}]}
	await t.await_request(quitting.analytics.start_session())
	await _free_client(t, quitting)
	var next := _client_with_fake_transport(t)
	_start_game(next, API_KEY, quit_dir)
	var quit_ends := _queued(next.analytics, "session_end")
	t.equal(quit_ends.size(), 1, "one session_end, not a second at the next launch")
	if quit_ends.size() == 1:
		t.equal(_properties_of(quit_ends[0]).get("reason"), "quit")
	await _free_client(t, next)
	_cleanup()

	# ── launch events ──
	t.test("app_open every start, first_launch once, app_update when the game's version changes")
	var launch_dir := ROOT + "/parity-launches"
	var counts := []
	for version in ["1.0.0", "1.0.0", "1.1.0", "1.1.0"]:
		ProjectSettings.set_setting("application/config/version", version)
		var launched := _client_with_fake_transport(t)
		_start_game(launched, API_KEY, launch_dir)
		counts.append([_queued(launched.analytics, "app_open").size(),
			_queued(launched.analytics, "first_launch").size(), _queued(launched.analytics, "app_update").size()])
		if counts.size() == 3:
			var updated := _queued(launched.analytics, "app_update")
			t.equal(_properties_of(updated[0]).get("previous_app_version") if updated.size() > 0 else null, "1.0.0",
				"app_update names the version before")
		await _free_client(t, launched)
	# Each launch hands what it kept to the next, so the counts add up.
	t.equal(counts, [[1, 1, 0], [2, 1, 0], [3, 1, 1], [4, 1, 1]])
	_cleanup()

	t.test("initialize() again in the same launch records no second app_open")
	var reinit_dir := ROOT + "/parity-reinitialize"
	var reinit := _client_with_fake_transport(t)
	_start_game(reinit, API_KEY, reinit_dir)
	t.equal(_queued(reinit.analytics, "app_open").size(), 1, "the launch's app_open")
	_start_game(reinit, API_KEY, reinit_dir)
	t.equal(_queued(reinit.analytics, "app_open").size(), 1, "still one after initialize() ran again")
	await _free_client(t, reinit)
	var other_game := _client_with_fake_transport(t)
	_start_game(other_game, API_KEY, reinit_dir)
	_start_game(other_game, "another-key", reinit_dir)
	t.equal(_queued(other_game.analytics, "app_open").size(), 1,
		"the counter-case: another game's key opens that game, so it records its own")
	await _free_client(t, other_game)
	_cleanup()

	t.test("a device that already played this game records no first_launch (Owner-48)")
	for played in [true, false]:
		var played_dir := ROOT + "/parity-played-%s" % [played]
		if played:
			_cache_at(played_dir).store().write(FlockAnalyticsState.game_scope(FlockConfig.game_key_of(API_URL, API_KEY)),
				FlockAnalyticsState.SESSION_NUMBER_KEY, {"value": 3})
		var player := _client_with_fake_transport(t)
		_start_game(player, API_KEY, played_dir)
		t.equal(_queued(player.analytics, "first_launch").size(), 0 if played else 1,
			"played before: none" if played else "the counter-case: a new device records it")
		t.equal(_queued(player.analytics, "app_open").size(), 1, "app_open either way")
		await _free_client(t, player)
		if played:
			var again := _client_with_fake_transport(t)
			_start_game(again, API_KEY, played_dir)
			t.equal(_queued(again.analytics, "first_launch").size(), 0, "and remembered, so never later either")
			await _free_client(t, again)
	ProjectSettings.set_setting("application/config/version", version_before)
	_cleanup()

	t.test("launch events wait for consent, and are recorded once it is given")
	var asking := _kit(t, ROOT + "/parity-consent", true)
	asking["provider"]._record_launch_events()
	t.equal(_queued(asking["provider"], "app_open").size(), 0, "nothing before the answer")
	asking["provider"].grant_consent()
	asking["provider"]._record_launch_events()
	t.equal(_queued(asking["provider"], "app_open").size(), 1, "once given, once only")
	t.equal(_queued(asking["provider"], "first_launch").size(), 1,
		"and a new device's first_launch, though the answer it just gave is now saved")
	_teardown(asking)
	var answered := _kit(t, ROOT + "/parity-consent-answered", true)
	answered["provider"]._consent.grant()
	_teardown(answered)
	var answered_before := _kit(t, ROOT + "/parity-consent-answered", true)
	answered_before["provider"]._record_launch_events()
	t.equal(_queued(answered_before["provider"], "first_launch").size(), 0,
		"the counter-case: an answer saved before this launch means the device played before")
	_teardown(answered_before)

	# ── tracking plan ──
	t.test("the tracking plan's calls: names, categories, properties")
	var plan := _kit(t, ROOT + "/parity-plan")
	var p2: FlockAnalyticsProvider = plan["provider"]
	var extra := {"score": 99, "zone": "north"}
	t.check(p2.record_level_complete(3, 0, null, 2, extra), "recorded")
	var complete := _queued(p2, "level_complete")[0]
	var complete_properties := _properties_of(complete)
	t.equal(complete.get("event_category"), "gameplay")
	t.equal(complete_properties.get("level"), 3)
	t.equal(complete_properties.get("score"), 0, "a named argument wins over the extra key, and 0 is a value")
	t.check(not complete_properties.has("duration_seconds"), "one left null is not sent")
	t.equal(complete_properties.get("zone"), "north", "the extra properties travel")
	t.equal(extra, {"score": 99, "zone": "north"}, "and are copied, never changed")
	p2.record_level_start(1, "hard")
	p2.record_level_fail(1, "fell", 30)
	p2.record_checkpoint(1, "bridge")
	p2.record_tutorial_step(2, "jump")
	p2.record_settings_change("volume", "70")
	p2.record_match_start("duel", "arena", 2)
	p2.record_match_complete("duel", FlockAnalyticsProvider.MATCH_RESULT_WIN, 5, 120, 3)
	var expected := {
		"level_start": ["gameplay", {"level": 1, "difficulty": "hard"}],
		"level_fail": ["gameplay", {"level": 1, "reason": "fell", "duration_seconds": 30}],
		"checkpoint_start": ["gameplay", {"level": 1, "checkpoint": "bridge"}],
		"tutorial_step": ["ui", {"step": 2, "step_name": "jump"}],
		"settings_change": ["ui", {"setting": "volume", "value": "70"}],
		"match_start": ["gameplay", {"mode": "duel", "map": "arena", "team_size": 2}],
		"match_complete": ["gameplay", {"mode": "duel", "result": "win", "score": 5, "duration_seconds": 120, "kills": 3}],
	}
	for name in expected:
		var found := _queued(p2, name)
		t.equal(found.size(), 1, "%s recorded" % [name])
		if found.size() != 1:
			continue
		t.equal(found[0].get("event_category"), expected[name][0], "%s category" % [name])
		var own := _properties_of(found[0]).duplicate()
		for key in own.keys():
			if str(key).begins_with("flock_"):
				own.erase(key)
		t.equal(own, expected[name][1], "%s properties" % [name])
	_teardown(plan)
	var refused := _kit(t, ROOT + "/parity-plan-consent", true)
	t.check(not refused["provider"].record_match_start("duel"), "the counter-case: without consent, nothing")
	_teardown(refused)

	# ── performance ──
	t.test("with analytics_track_performance on, a finished window is recorded under playtest")
	for on in [true, false]:
		var measured := _kit(t, ROOT + "/parity-performance-%s" % [on])
		measured["config"].analytics_track_performance = on
		var p3: FlockAnalyticsProvider = measured["provider"]
		p3._on_tick(0.016)
		if on:
			t.check(p3._performance == null, "nothing measured on the first tick: there is no frame before it")
		p3._on_tick(0.016)
		if on and p3._performance != null:
			for i in 626:
				p3._performance.add_frame(16.0, null)
		p3._on_tick(0.016)
		var windows := _queued(p3, "performance_window")
		if on:
			t.equal(windows.size(), 1, "the finished window is recorded")
			if windows.size() == 1:
				t.equal(windows[0].get("event_category"), "playtest")
				t.check(_properties_of(windows[0]).has("frame_time_95th_percentile_ms"))
		else:
			t.check(p3._performance == null and windows.is_empty(), "the counter-case: off, nothing is measured")
		_teardown(measured)

	t.test("a frame is measured in real time, in milliseconds")
	var timed := _kit(t, ROOT + "/parity-performance-time")
	timed["config"].analytics_track_performance = true
	var p5: FlockAnalyticsProvider = timed["provider"]
	p5._last_tick_usec = Time.get_ticks_usec() - 11_000_000
	p5._on_tick(0.016)
	var timed_windows := _queued(p5, "performance_window")
	t.equal(timed_windows.size(), 1, "eleven seconds since the last tick close a window, though the tick says 16 ms")
	if timed_windows.size() == 1:
		var seconds := float(_properties_of(timed_windows[0]).get("window_seconds", 0.0))
		t.check(seconds >= 11.0 and seconds < 12.0, "and the window lasted those eleven seconds: %s" % [seconds])
	_teardown(timed)

	t.test("analytics_hitch_frame_time_ms decides which frames are hitches")
	for threshold in [20.0, 60.0]:
		var hitchy := _kit(t, ROOT + "/parity-hitch-%d" % [int(threshold)])
		hitchy["config"].analytics_track_performance = true
		hitchy["config"].analytics_hitch_frame_time_ms = threshold
		var p6: FlockAnalyticsProvider = hitchy["provider"]
		p6._on_tick(0.016)
		p6._on_tick(0.016)
		for i in 400:
			p6._performance.add_frame(25.0, null)
		p6._on_tick(0.016)
		var hitch_windows := _queued(p6, "performance_window")
		t.equal(hitch_windows.size(), 1, "%d ms: a window" % [int(threshold)])
		if hitch_windows.size() == 1:
			var hitch_props := _properties_of(hitch_windows[0])
			t.equal(float(hitch_props.get("hitch_threshold_ms", 0)), threshold, "%d ms: the threshold sent" % [int(threshold)])
			if threshold == 20.0:
				t.check(int(hitch_props.get("hitches", 0)) >= 400, "20 ms: every 25 ms frame is a hitch")
			else:
				t.equal(int(hitch_props.get("hitches", -1)), 0, "the counter-case, 60 ms: none of them is")
		_teardown(hitchy)

	t.test("frames while the game is paused are counted, as a pause menu still draws them")
	var paused_kit := _kit(t, ROOT + "/parity-performance-paused")
	paused_kit["config"].analytics_track_performance = true
	var p7: FlockAnalyticsProvider = paused_kit["provider"]
	var tree: SceneTree = t.root.get_tree()
	tree.paused = true
	p7._last_tick_usec = Time.get_ticks_usec() - 11_000_000
	p7._on_tick(0.016)
	tree.paused = false
	t.equal(_queued(p7, "performance_window").size(), 1, "eleven paused seconds close a window")
	_teardown(paused_kit)

	t.test("where the engine cannot report the game's errors, exception_capture_limited is sent once per build")
	var limited := _kit(t, ROOT + "/parity-capture-limited")
	var p8: FlockAnalyticsProvider = limited["provider"]
	p8._capture_notice_pending = true
	p8._on_tick(0.016)
	var notices := p8._spool.take(FlockSpooledEvent.KIND_LOG, 100).filter(
		func(entry: FlockSpooledEvent) -> bool: return entry.body.get("message") == FlockAnalyticsProvider.LOG_CAPTURE_LIMITED)
	t.equal(notices.size(), 1, "one debug entry")
	if notices.size() == 1:
		var notice_data: Dictionary = notices[0].body.get("data", {})
		t.equal(notice_data.get("type"), FlockAnalyticsProvider.LOG_DEBUG)
		t.equal(Dictionary(notice_data.get("extra_data", {})).get("script_errors"), "false",
				"saying what is out of reach: %s" % [notice_data])
	_teardown(limited)
	var again := _kit(t, ROOT + "/parity-capture-limited")
	again["provider"]._capture_notice_pending = true
	again["provider"]._on_tick(0.016)
	t.check(again["provider"]._spool.take(FlockSpooledEvent.KIND_LOG, 100).filter(
		func(entry: FlockSpooledEvent) -> bool: return entry.body.get("message") == FlockAnalyticsProvider.LOG_CAPTURE_LIMITED).is_empty(),
		"the counter-case: the next launch of the same build sends none")
	_teardown(again)
	var waiting := _kit(t, ROOT + "/parity-capture-limited-consent", true)
	waiting["provider"]._capture_notice_pending = true
	waiting["provider"]._on_tick(0.016)
	t.check(waiting["provider"]._capture_notice_pending, "without consent it waits, unsent")
	_teardown(waiting)

	# ── the game's own errors ──
	if FlockExceptionCapture.is_available():
		t.test("an error the game raises is recorded as an exception on the next tick, and shutting down stops listening")
		for on in [true, false]:
			var hearing := _kit(t, ROOT + "/parity-errors-%s" % [on], false, on)
			var p4: FlockAnalyticsProvider = hearing["provider"]
			push_error("Analytics parity test: a game error")
			p4._on_tick(0.016)
			var heard := p4._spool.take(FlockSpooledEvent.KIND_LOG, 100).filter(
				func(entry: FlockSpooledEvent) -> bool:
					return entry.body.get("message") == "Analytics parity test: a game error")
			if on:
				t.equal(heard.size(), 1, "recorded once")
				if heard.size() == 1:
					var data: Dictionary = heard[0].body.get("data", {})
					t.equal(data.get("type"), "exception", "as an exception log entry")
					t.check(not str(data.get("error_traceback", "")).contains("providers/analytics.gd"),
						"with the error's own frames, never the tick's: %s" % [data.get("error_traceback", "")])
				p4._shutdown()
				t.check(p4._exception_capture == null, "shutting down lets the listener go")
			else:
				t.check(heard.is_empty() and p4._exception_capture == null,
					"the counter-case: with analytics_capture_exceptions off, nothing listens")
			_teardown(hearing)
		var analytics_off := _kit(t, ROOT + "/parity-errors-analytics-off", false, true, false)
		t.check(analytics_off["provider"]._exception_capture == null,
			"with analytics_enabled off, nothing listens either")
		_teardown(analytics_off)
	_cleanup()
