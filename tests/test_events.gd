extends RefCounted

## F3 — the events hub.
##
## Hubs are built standalone with `FlockEvents.new()` rather than reached through
## the real `Flock` singleton, so nothing here depends on suite order or leaves
## latched state behind for another suite to trip over. The client-wiring section
## instantiates the autoload's script the same way the F2 suite does.
##
## [b]This suite deliberately prints one error.[/b] The robustness section proves
## a misdirected `_raise()` is rejected loudly. That line in the output is the
## assertion passing, not the suite failing — the harness reports failures as `FAIL`.

## The full declared surface. Listed here so a rename or an accidental deletion
## fails the build rather than silently removing a signal a game connects to.
const DECLARED := [
	"initialized", "initialization_failed", "offline_changed",
	"signed_in", "sign_in_renewed", "sign_in_expired", "signed_out",
	"sign_in_restored", "account_linked", "account_unlinked",
	"session_started", "session_ended", "session_paused", "session_resumed",
	"consent_changed",
	"unread_count_changed", "notification_received",
	"purchase_completed", "purchase_not_delivered",
]


func run(t) -> void:
	_surface(t)
	await _deferral(t)
	await _replay(t)
	await _client_wiring(t)
	_typed_payloads(t)
	await _robustness(t)


# ── The declared surface ─────────────────────────────────────────────────────

func _surface(t) -> void:
	t.section("FlockEvents (surface)")

	var hub := FlockEvents.new()

	t.test("every declared signal exists")
	for signal_name in DECLARED:
		t.check(hub.has_signal(signal_name), "missing signal: " + signal_name)

	t.test("nothing beyond the declared surface is a signal of the hub's own")
	var own: Array = []
	for entry in hub.get_signal_list():
		if not RefCounted.new().has_signal(entry["name"]):
			own.append(str(entry["name"]))
	own.sort()
	var declared := DECLARED.duplicate()
	declared.sort()
	t.equal(own, declared)


# ── Deferral ─────────────────────────────────────────────────────────────────

func _deferral(t) -> void:
	t.section("FlockEvents (deferral)")

	var hub := FlockEvents.new()
	var seen := {"count": 0}
	hub.initialized.connect(func() -> void: seen["count"] += 1)

	t.test("_raise() does not emit synchronously")
	# An autoload's _ready() runs before every other node's, so a synchronous
	# emit at init time is missed by every script in the project.
	hub._raise(hub.initialized)
	t.equal(seen["count"], 0)

	t.test("the emission lands on a later frame")
	await t.settle()
	t.equal(seen["count"], 1)

	t.test("arguments survive the deferral intact")
	var hub2 := FlockEvents.new()
	var got := {"offline": null}
	hub2.offline_changed.connect(func(v: bool) -> void: got["offline"] = v)
	hub2._raise(hub2.offline_changed, [true])
	await t.settle()
	t.equal(got["offline"], true)


# ── Replay ───────────────────────────────────────────────────────────────────

func _replay(t) -> void:
	t.section("FlockEvents (replay)")

	t.test("when_initialized replays to a subscriber that arrives late")
	var hub := FlockEvents.new()
	hub._raise(hub.initialized)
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
	hub2._raise(hub2.initialized)
	await t.settle()
	t.equal(fwd["count"], 1)

	t.test("when_initialized is one-shot across a re-initialize")
	hub2._raise(hub2.initialized)
	await t.settle()
	t.equal(fwd["count"], 1)

	t.test("a when_initialized landing between raise and emission fires exactly once")
	# The latch is written at emission time rather than at raise time. Were it
	# written when the raise was queued, this call would both replay immediately
	# AND receive the queued emission.
	var hub3 := FlockEvents.new()
	var once := {"count": 0}
	hub3._raise(hub3.initialized)
	hub3.when_initialized(func() -> void: once["count"] += 1)
	await t.settle()
	t.equal(once["count"], 1)

	t.test("plain connect() never replays")
	# Replay must be opt-in. A caller that used ordinary Godot semantics has to
	# get ordinary Godot semantics, or the two behaviours become impossible to
	# tell apart at a call site.
	var hub4 := FlockEvents.new()
	hub4._raise(hub4.initialized)
	await t.settle()
	var plain := {"count": 0}
	hub4.initialized.connect(func() -> void: plain["count"] += 1)
	await t.settle()
	t.equal(plain["count"], 0)

	t.test("when_initialization_failed replays the recorded error")
	var hub5 := FlockEvents.new()
	var err := FlockError.make(FlockError.NOT_INITIALIZED, "api_key is not set.")
	hub5._raise(hub5.initialization_failed, [err])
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
	hub6._raise(hub6.initialized)
	await t.settle()
	hub6._raise(hub6.initialization_failed, [err])
	await t.settle()
	t.check(hub6.is_initialized(), "an earlier success should still stand")
	t.check(hub6.initialization_error() != null)

	t.test("a successful init clears a recorded failure")
	hub6._raise(hub6.initialized)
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
	var config: FlockConfig = t.client_config()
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
	var http: FlockHttpClient = client._http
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


# ── Typed payloads ───────────────────────────────────────────────────────────

## A hub-shaped object with an untyped payload: what the check below must refuse.
class UntypedHub extends RefCounted:
	signal answered(value)


## The type every payload of [param object]'s signal [param signal_name] declares:
## a class name, or the Variant type's name, or "untyped".
static func _payload_types(object: Object, signal_name: String) -> Array:
	for entry in object.get_signal_list():
		if entry["name"] == signal_name:
			var types: Array = []
			for argument in entry["args"]:
				if not str(argument["class_name"]).is_empty():
					types.append(str(argument["class_name"]))
				elif int(argument["type"]) == TYPE_NIL:
					types.append("untyped")
				else:
					types.append(type_string(int(argument["type"])))
			return types
	return []


func _typed_payloads(t) -> void:
	t.section("FlockEvents (typed payloads)")

	var hub := FlockEvents.new()

	t.test("every payload of every signal declares its type")
	for signal_name in DECLARED:
		t.check(not _payload_types(hub, signal_name).has("untyped"),
			"%s carries an untyped payload" % [signal_name])

	t.test("the models each signal carries")
	t.equal(_payload_types(hub, "signed_in"), ["FlockAuthInfo"])
	t.equal(_payload_types(hub, "session_ended"), ["FlockSessionSummary"])
	t.equal(_payload_types(hub, "notification_received"), ["FlockNotification"])
	t.equal(_payload_types(hub, "purchase_completed"), ["FlockShopItem", "FlockPurchaseResult"])
	t.equal(_payload_types(hub, "purchase_not_delivered"), ["FlockUndeliveredPurchase"])
	t.equal(_payload_types(hub, "account_linked"), ["String"])
	t.equal(_payload_types(hub, "account_unlinked"), ["String"])

	t.test("the counter-case: an untyped payload is seen as untyped")
	t.equal(_payload_types(UntypedHub.new(), "answered"), ["untyped"])


# ── Robustness ───────────────────────────────────────────────────────────────

func _robustness(t) -> void:
	t.section("FlockEvents (robustness)")

	var hub := FlockEvents.new()

	t.test("_raise() rejects a signal belonging to another object")
	# Emitting it would fire on the wrong object, where no hub subscriber is
	# listening -- a silent no-op, which is the failure mode the Signal-not-name
	# argument exists to prevent. Prints one expected ERROR line.
	var other := FlockEvents.new()
	var stray := {"count": 0}
	other.initialized.connect(func() -> void: stray["count"] += 1)
	hub._raise(other.initialized)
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
	hub._raise(hub.initialized)
	await t.settle()
	t.equal(live["count"], 1)


func _fresh_client() -> Node:
	# Same script the `Flock` autoload runs, instantiated standalone so its
	# `_ready()` (and therefore auto-init) never fires.
	return load("res://addons/flock/core/flock_client.gd").new()
