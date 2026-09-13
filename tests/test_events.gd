extends RefCounted

## F3 — the events hub.
##
## Hubs are built standalone with `FlockEvents.new()` rather than reached through
## the real `Flock` singleton, so nothing here depends on suite order or leaves
## latched state behind for another suite to trip over. The client-wiring section
## instantiates the autoload's script the same way the F2 suite does.
##
## [b]This suite deliberately prints warnings and one error.[/b] The inert-signal
## section exercises `check_inert_subscribers`, whose whole job is to warn, and
## the robustness section proves a misdirected `raise()` is rejected loudly. Those
## lines in the output are the assertions passing, not the suite failing — the
## harness reports failures as `FAIL`.

## Signals that something in the SDK actually emits today.
##
## The five auth signals joined this list in A1, and their `PENDING_EMITTERS`
## entries were deleted in the same change — a stale entry warns about a signal
## that works, which is worse than not warning at all.
##
## `account_linked` / `account_unlinked` joined in A5. **A4 shipped the linking
## surface without raising them**, which left `PENDING_EMITTERS` telling games
## those signals were waiting on a feature that already existed — exactly the
## stale-entry failure the rule above exists to prevent, and this assertion did
## not catch it because a *missing* emitter keeps the two lists balanced.
##
## The five analytics signals joined in 0.16.0 — [b]three releases after the
## analytics provider began raising them[/b], found while wiring the two
## notification signals. Same failure, same blind spot: the sum below balances
## whether or not a pending entry is still genuinely pending. The public-scan
## assertion in `_inert` is what now covers it behaviourally.
const WIRED := [
	"initialized", "initialization_failed", "offline_changed",
	"authenticated", "token_refreshed", "auth_expired", "logged_out",
	"session_restored", "account_linked", "account_unlinked",
	"session_started", "session_ended", "session_paused", "session_resumed",
	"consent_changed",
	"unread_count_changed", "notification_received",
]

## The full declared surface. Listed here so a rename or an accidental deletion
## fails the build rather than silently removing a signal a game connects to.
const DECLARED := [
	"initialized", "initialization_failed", "offline_changed",
	"authenticated", "token_refreshed", "auth_expired", "logged_out",
	"session_restored", "account_linked", "account_unlinked",
	"session_started", "session_ended", "session_paused", "session_resumed",
	"consent_changed",
	"unread_count_changed", "notification_received",
]


func run(t) -> void:
	_surface(t)
	await _deferral(t)
	await _replay(t)
	await _client_wiring(t)
	_inert(t)
	await _robustness(t)


# ── The declared surface ─────────────────────────────────────────────────────

func _surface(t) -> void:
	t.section("FlockEvents (surface)")

	var hub := FlockEvents.new()

	t.test("every declared signal exists")
	for signal_name in DECLARED:
		t.check(hub.has_signal(signal_name), "missing signal: " + signal_name)

	t.test("every PENDING_EMITTERS entry names a real signal")
	for signal_name in FlockEvents.PENDING_EMITTERS:
		t.check(hub.has_signal(signal_name), "PENDING_EMITTERS names a non-signal: " + signal_name)

	t.test("no wired signal is listed as pending")
	# A stale entry warns about a signal that works, which is worse than not
	# warning at all -- so the entry must go in the same change as its emitter.
	for signal_name in WIRED:
		t.check(not FlockEvents.PENDING_EMITTERS.has(signal_name),
			signal_name + " has an emitter and must not still be listed as pending")

	t.test("wired and pending together account for the whole surface")
	t.equal(WIRED.size() + FlockEvents.PENDING_EMITTERS.size(), DECLARED.size())


# ── Deferral ─────────────────────────────────────────────────────────────────

func _deferral(t) -> void:
	t.section("FlockEvents (deferral)")

	var hub := FlockEvents.new()
	var seen := {"count": 0}
	hub.initialized.connect(func() -> void: seen["count"] += 1)

	t.test("raise() does not emit synchronously")
	# An autoload's _ready() runs before every other node's, so a synchronous
	# emit at init time is missed by every script in the project.
	hub.raise(hub.initialized)
	t.equal(seen["count"], 0)

	t.test("the emission lands on a later frame")
	await t.settle()
	t.equal(seen["count"], 1)

	t.test("arguments survive the deferral intact")
	var hub2 := FlockEvents.new()
	var got := {"offline": null}
	hub2.offline_changed.connect(func(v: bool) -> void: got["offline"] = v)
	hub2.raise(hub2.offline_changed, [true])
	await t.settle()
	t.equal(got["offline"], true)


# ── Replay ───────────────────────────────────────────────────────────────────

func _replay(t) -> void:
	t.section("FlockEvents (replay)")

	t.test("when_initialized replays to a subscriber that arrives late")
	var hub := FlockEvents.new()
	hub.raise(hub.initialized)
	await t.settle()
	t.check(hub.is_initialized())
	var late := {"count": 0}
	hub.when_initialized(func() -> void: late["count"] += 1)
	t.equal(late["count"], 0)
	await t.settle()
	t.equal(late["count"], 1)

	t.test("a replayed callable is still invoked deferred, never inline")
	# One behaviour whether the state was already latched or not -- the same
	# reason FlockRequest never completes synchronously.
	t.check(true, "proven by the count being 0 before settle() above")

	t.test("when_initialized fires forward when init has not happened yet")
	var hub2 := FlockEvents.new()
	var fwd := {"count": 0}
	hub2.when_initialized(func() -> void: fwd["count"] += 1)
	await t.settle()
	t.equal(fwd["count"], 0)
	hub2.raise(hub2.initialized)
	await t.settle()
	t.equal(fwd["count"], 1)

	t.test("when_initialized is one-shot across a re-initialize")
	hub2.raise(hub2.initialized)
	await t.settle()
	t.equal(fwd["count"], 1)

	t.test("a when_initialized landing between raise and emission fires exactly once")
	# The latch is written at emission time rather than at raise time. Were it
	# written when the raise was queued, this call would both replay immediately
	# AND receive the queued emission.
	var hub3 := FlockEvents.new()
	var once := {"count": 0}
	hub3.raise(hub3.initialized)
	hub3.when_initialized(func() -> void: once["count"] += 1)
	await t.settle()
	t.equal(once["count"], 1)

	t.test("plain connect() never replays")
	# Replay must be opt-in. A caller that used ordinary Godot semantics has to
	# get ordinary Godot semantics, or the two behaviours become impossible to
	# tell apart at a call site.
	var hub4 := FlockEvents.new()
	hub4.raise(hub4.initialized)
	await t.settle()
	var plain := {"count": 0}
	hub4.initialized.connect(func() -> void: plain["count"] += 1)
	await t.settle()
	t.equal(plain["count"], 0)

	t.test("when_initialization_failed replays the recorded error")
	var hub5 := FlockEvents.new()
	var err := FlockError.make(FlockError.NOT_INITIALIZED, "api_key is not set.")
	hub5.raise(hub5.initialization_failed, [err])
	await t.settle()
	var caught := {"error": null}
	hub5.when_initialization_failed(func(e) -> void: caught["error"] = e)
	await t.settle()
	t.check(caught["error"] == err, "should replay the same error object, not a copy")
	t.equal(hub5.initialization_error().code, FlockError.NOT_INITIALIZED)

	t.test("a failed init does not clear an earlier successful one")
	# The hub mirrors the client, which leaves a working configuration standing
	# when a later initialize() is rejected.
	var hub6 := FlockEvents.new()
	hub6.raise(hub6.initialized)
	await t.settle()
	hub6.raise(hub6.initialization_failed, [err])
	await t.settle()
	t.check(hub6.is_initialized(), "an earlier success should still stand")
	t.check(hub6.initialization_error() != null)

	t.test("a successful init clears a recorded failure")
	hub6.raise(hub6.initialized)
	await t.settle()
	t.check(hub6.initialization_error() == null)
	var after := {"count": 0}
	hub6.when_initialization_failed(func(_e) -> void: after["count"] += 1)
	await t.settle()
	t.equal(after["count"], 0)


# ── The autoload's wiring ────────────────────────────────────────────────────

func _client_wiring(t) -> void:
	t.section("FlockClient -> FlockEvents")

	t.test("the hub exists before initialize() is ever called")
	# Built at declaration, not by initialize(): a game connects in its own
	# _ready(), which runs after the autoload's, so a hub created by
	# initialization would be null for any project that initializes by hand.
	var client := _fresh_client()
	var hub: FlockEvents = client.events
	t.check(hub != null)
	t.check(not hub.is_initialized())

	var seen := {"init": 0, "failed": []}
	hub.initialized.connect(func() -> void: seen["init"] += 1)
	hub.initialization_failed.connect(func(e) -> void: seen["failed"].append(e))

	t.test("a successful initialize() raises initialized")
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "gv-1"
	client.initialize(config)
	await t.settle()
	t.equal(seen["init"], 1)
	t.check(hub.is_initialized())

	t.test("initialize(null) raises initialization_failed carrying the caller's error")
	var null_result: FlockResult = client.initialize(null)
	await t.settle()
	t.equal(seen["failed"].size(), 1)
	t.equal(seen["failed"][0].code, FlockError.INVALID_ARGUMENT)
	t.check(seen["failed"][0] == null_result.error,
		"a handler and a direct caller must see one error, not two descriptions of it")

	t.test("an invalid config raises initialization_failed")
	client.initialize(FlockConfig.new())
	await t.settle()
	t.equal(seen["failed"].size(), 2)
	t.equal(seen["failed"][1].code, FlockError.NOT_INITIALIZED)

	t.test("re-initializing raises initialized again")
	client.initialize(config)
	await t.settle()
	t.equal(seen["init"], 2)

	t.test("verbose_logging reaches the hub")
	config.verbose_logging = true
	client.initialize(config)
	await t.settle()
	t.check(hub.verbose_logging)
	config.verbose_logging = false
	client.initialize(config)
	await t.settle()
	t.check(not hub.verbose_logging)

	t.test("the transport's offline latch republishes through the hub")
	# The transport is internal -- without this a game has no supported way to
	# hear that the server went away.
	var offline_seen := []
	hub.offline_changed.connect(func(v: bool) -> void: offline_seen.append(v))
	var http: FlockHttpClient = client.http()
	http._arm_offline()
	t.check(offline_seen.is_empty(), "the transport emits inline; the hub must not")
	await t.settle()
	t.equal(offline_seen, [true])

	t.test("recovering republishes too")
	http._clear_offline()
	await t.settle()
	t.equal(offline_seen, [true, false])

	t.test("re-initializing does not stack duplicate republishers")
	# The republisher is connected when the transport is built, not per
	# initialize(), so an environment switch cannot double every transition.
	client.initialize(config)
	await t.settle()
	http._arm_offline()
	await t.settle()
	t.equal(offline_seen.size(), 3)

	# Not in the scene tree, so nothing frees it automatically. The hub is
	# reference-held rather than a child, so it goes with the client.
	client.free()


# ── Inert-signal diagnostics ─────────────────────────────────────────────────

func _inert(t) -> void:
	t.section("FlockEvents (inert-signal diagnostics)")

	# [b]Nothing is genuinely pending any more, so the scan is driven with its own
	# map.[/b] This test used a real pending signal for as long as one existed —
	# `account_linked` until A5, then `consent_changed` — and each time a feature
	# landed the example had to be re-picked or the assertion would start proving
	# the opposite of its name. With every signal wired there is no honest real
	# example left, so the map is passed in, and the public scan is asserted
	# separately to flag nothing at all.
	const PENDING := {"consent_changed": "a test feature", "session_started": "a test feature"}

	var hub := FlockEvents.new()

	t.test("every declared signal has an emitter, so nothing is pending")
	t.check(FlockEvents.PENDING_EMITTERS.is_empty(),
		"still pending: %s" % [FlockEvents.PENDING_EMITTERS.keys()])

	t.test("a signal with no subscribers is not flagged")
	hub._check_inert(PENDING)
	t.check(hub._warned_inert.is_empty(), "nothing connected, so nothing to warn about")

	t.test("connecting to a signal listed as pending is flagged")
	hub.consent_changed.connect(func(_granted) -> void: pass)
	hub._check_inert(PENDING)
	t.check(hub._warned_inert.has("consent_changed"))
	t.equal(hub._warned_inert.size(), 1)

	t.test("re-running does not re-flag the same signal")
	hub._check_inert(PENDING)
	t.equal(hub._warned_inert.size(), 1)

	t.test("a subscriber wired up later is still caught")
	hub.session_started.connect(func(_id) -> void: pass)
	hub._check_inert(PENDING)
	t.equal(hub._warned_inert.size(), 2)

	t.test("a signal not listed as pending is never flagged, however many subscribers it has")
	hub.initialized.connect(func() -> void: pass)
	hub.offline_changed.connect(func(_v) -> void: pass)
	hub._check_inert(PENDING)
	t.equal(hub._warned_inert.size(), 2)

	t.test("the public scan flags nothing, because every signal now has an emitter")
	# The counter-case to the section above, and the one that would have caught
	# the five analytics entries left behind at 0.13.0: subscribers on signals
	# that really fire must produce no warning at all.
	var wired_hub := FlockEvents.new()
	wired_hub.consent_changed.connect(func(_granted) -> void: pass)
	wired_hub.session_started.connect(func(_id) -> void: pass)
	wired_hub.unread_count_changed.connect(func(_count) -> void: pass)
	wired_hub.notification_received.connect(func(_n) -> void: pass)
	wired_hub.check_inert_subscribers()
	t.check(wired_hub._warned_inert.is_empty(),
		"a working signal was reported as inert: %s" % [wired_hub._warned_inert.keys()])


# ── Robustness ───────────────────────────────────────────────────────────────

func _robustness(t) -> void:
	t.section("FlockEvents (robustness)")

	var hub := FlockEvents.new()

	t.test("raise() rejects a signal belonging to another object")
	# Emitting it would fire on the wrong object, where no hub subscriber is
	# listening -- a silent no-op, which is the failure mode the Signal-not-name
	# argument exists to prevent. Prints one expected ERROR line.
	var other := FlockEvents.new()
	var stray := {"count": 0}
	other.initialized.connect(func() -> void: stray["count"] += 1)
	hub.raise(other.initialized)
	await t.settle()
	t.equal(stray["count"], 0)
	t.check(not hub.is_initialized(), "a rejected raise must not latch state either")
	t.check(not other.is_initialized())

	t.test("a freed subscriber does not break later emissions")
	# The SDK ships no cleanup of its own because the engine drops connections
	# when either end is freed. This is that dependency, asserted rather than
	# assumed.
	var live := {"count": 0}
	var doomed := Node.new()
	hub.initialized.connect(Callable(doomed, "set_process").bind(false))
	hub.initialized.connect(func() -> void: live["count"] += 1)
	t.equal(hub.initialized.get_connections().size(), 2)
	doomed.free()
	t.equal(hub.initialized.get_connections().size(), 1)
	hub.raise(hub.initialized)
	await t.settle()
	t.equal(live["count"], 1)


func _fresh_client() -> Node:
	# Same script the `Flock` autoload runs, instantiated standalone so its
	# `_ready()` (and therefore auto-init) never fires.
	return load("res://addons/flock/core/flock_client.gd").new()
