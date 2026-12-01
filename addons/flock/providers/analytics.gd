class_name FlockAnalyticsProvider
extends FlockProviderBase

## Sessions, events, transactions and diagnostics — [code]Flock.analytics[/code].
##
## [codeblock]
## Flock.analytics.track_event("level_complete", {"level": 3, "seconds": 41.2})
## Flock.analytics.record_screen("shop")
## var result: FlockResult = await Flock.analytics.record_transaction(4.99).completed
## if result.ok and result.value.has_transaction_id():
##     reconcile(result.value.transaction_id)
## [/codeblock]
##
## [b]This object carries TWO SEPARATE SURFACES, and they are not tiers of one
## another.[/b] They travel over different routes, are read by different people
## and land on different dashboards. A crash is not a funnel step.
##
## [b]1. Analytics — what players did.[/b] Sessions, screens, custom events and
## transactions, over [code]/v1/analytics/*[/code]. Read on
## [b]Dashboards -> Game Metrics[/b]. Methods: [method start_session],
## [method end_session], [method record_screen], [method track_event],
## [method record_transaction].
##
## [b]2. Log events — what went wrong.[/b] Developer diagnostics in exactly three
## categories, over [code]/v1/log_event[/code]. Methods: [method log_debug]
## (read on [b]Diagnostics -> Events[/b]), plus [method log_exception] and
## [method log_logic_error] (read on [b]Diagnostics -> Errors[/b]).
##
## [b]Why both live on one object.[/b] They share the collection gate, the
## on-disk spool, the flush schedule and the session they were recorded during —
## splitting the provider would split that state or share it between two owners,
## and neither is worth the tidier name. The separation that matters is already
## structural: the spool tags every entry with a kind, and the two kinds drain to
## two different endpoints. Each method below says which surface it belongs to.
##
## [b]Recording is local; sending is a separate thing on its own schedule.[/b]
## [method track_event] and the log calls write to [FlockEventSpool] and return
## immediately — they never touch the network, never fail because the server is
## down, and are safe to call before anyone has signed in. Draining is
## [method flush]'s job, triggered on an interval, on reconnect, on
## authentication and when the game is backgrounded or loses focus. Anything else would make a game's frame
## rate depend on its backend.
##
## [b]So these methods do not return a [FlockRequest], and that is deliberate.[/b]
## A handle promises an exchange, and there is none — the honest return is
## whether the entry reached disk. The methods that genuinely do reach the server
## ([method start_session], [method end_session], [method record_transaction],
## [method flush]) return handles like everything else in this SDK.
##
## [b]Nothing is collected without consent, and "nothing" includes disk.[/b] With
## [member FlockConfig.analytics_require_explicit_consent] on, every recording
## path is a no-op until the player agrees. Withdrawing stops collection; what
## was already spooled stays until [method clear_local_data] erases it. The gate
## is checked in [method is_collecting], which is one function so it cannot be
## half-applied.
##
## [b]A session that ends in a crash is still reported.[/b] [FlockTerminationTracker]
## leaves a marker on disk while a session is live; the next launch of the same
## game that finds one knows the previous process never reached its quit path,
## and reports that session from the marker before starting a new one. That is
## the only way this data survives at all — the end never sent, because there was
## nothing left to send it.
##
## [b]The quit path is local-only, on purpose.[/b] It marks the session ended,
## spools its `session_end` event and leaves the end in the marker, flagged
## clean, for the next launch to deliver; it does not try to hold the process
## open for a send. A request started on the way out has no guarantee of
## finishing — measured on this engine, a process can exit before an un-awaited
## call completes — so a quit that appeared to send would be a quit that
## sometimes silently did not. Spooling is guaranteed, and the next launch drains
## it.

## Event name recorded on each heartbeat.
const EVENT_HEARTBEAT := "sdk_heartbeat"

## Event name recorded by [method record_screen].
const EVENT_SCREEN_VIEW := "screen_view"

## Event name recorded when a session ends, on every path that ends one.
##
## [b]The session route carries four fields and this carries the rest.[/b] The
## end reason, the pause count, the frame-rate range and the session number are
## all accounted for during play and have nowhere on `SessionEndRequest` to go.
const EVENT_SESSION_END := "session_end"

## Event name recorded on the launch AFTER a session that never ended cleanly.
##
## [b]The classification is the whole point.[/b] Without this the SDK computes
## whether the last run crashed, was reclaimed by the OS, or quit properly — and
## then has nowhere to put the answer, so a game ships with no crash rate.
const EVENT_APP_TERMINATION := "app_termination"

## Categories the auto-fired events are grouped under on the dashboard.
##
## [b]Fixed by the SDK, not by the game.[/b] An event a game did not ask for
## should be filterable away as a group, which a category is and a name prefix
## is not.
const CATEGORY_SYSTEM := "system"
const CATEGORY_SESSION := "session"
const CATEGORY_NAVIGATION := "navigation"

## Log entry kinds, mirroring the API's own `LogEventType` vocabulary.
##
## [b]String constants over a closed-looking set.[/b] The spec declares exactly
## these three today, and the same reasoning as every other open set here applies:
## a value the server learns to accept later passes through rather than being
## rejected by an enum that predates it.
const LOG_EXCEPTION := "exception"
const LOG_LOGIC_ERROR := "logic_error"
const LOG_DEBUG := "debug"

## The transaction vocabulary a purchase reports itself under.
##
## [b]The API declares no enum for either field — both are free strings with
## lowercase defaults — so these exist to stop the SDKs disagreeing.[/b] A
## dashboard grouping purchases by status gets two buckets for one concept the
## moment one engine writes `Purchased` and another writes `purchased`, and
## nothing surfaces that as an error. Measured against the live server: it
## accepts either spelling, which is exactly why the convention has to be held
## by the clients.
##
## [b]These values are fixed by what dashboards already hold, not chosen here.[/b]
## The shop path sends `Purchase`/`Started`/`Purchased` while the public
## convenience overload defaults to lowercase `purchase`/`completed`. That split
## is inconsistent and is kept anyway, because the PascalCase values are what is
## already in
## the dashboard and a unilateral fix would fragment the data further, not less.
## Filed as a cross-SDK finding instead.
const TRANSACTION_PURCHASE := "Purchase"
const STATUS_STARTED := "Started"
const STATUS_FAILED := "Failed"
const STATUS_PURCHASED := "Purchased"

## How many answered failures a spooled batch may take before it is dropped.
##
## A backstop rather than a policy, exactly as on the write queue: the classifier
## decides what to drop, and this only bounds how long something it cannot
## classify may hold up everything behind it.
const MAX_SEND_ATTEMPTS := 50

## The longest event name the server can store. A longer one makes it fail the
## whole batch the event is sent in, so [method track_event] refuses it.
const MAX_EVENT_NAME_LENGTH := 200

## The longest event category the server can store; see [constant MAX_EVENT_NAME_LENGTH].
const MAX_EVENT_CATEGORY_LENGTH := 100

## The longest the periodic flush waits, however long the server has been failing.
const MAX_FLUSH_WAIT_SECONDS := 900.0

var _config: FlockConfig
var _spool: FlockEventSpool
var _consent: FlockConsentStore
var _termination: FlockTerminationTracker
var _pump: FlockLifecyclePump

var _session_state: FlockAnalyticsSession = null
var _flush_in_flight: bool = false
# The drain under way, handed to every flush() asked for while it runs, so each
# caller reads the drain that actually happened.
var _running_flush: FlockRequest = null
var _fps_elapsed: float = 0.0
## Session id -> the end request that failed, kept while its end waits in the marker.
var _unsent_ends: Dictionary = {}
## The session `session_paused` was raised for, so the resume is announced only
## for that same session.
var _paused_session: FlockAnalyticsSession = null
## Counts `clear_local_data()` and withdrawals: an end sent before one is never
## sent again after it.
var _erasures: int = 0

# The periodic flush waits longer each time the server answers a send with a
# failure (a 5xx, a 429), doubling up to MAX_FLUSH_WAIT_SECONDS, so an outage is
# not met with a request every interval from every player, and the attempt
# budget is not spent in minutes. A delivery, or an empty queue, brings it back.
var _flush_wait_seconds: float = 0.0
var _next_interval_flush_at_msec: int = 0
# Whether the drain under way stopped on a failure the server answered.
var _drain_stopped_answered: bool = false


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache, config: FlockConfig, spool: FlockEventSpool,
		consent: FlockConsentStore, termination: FlockTerminationTracker,
		pump: FlockLifecyclePump) -> void:
	super(http, session, events, cache)
	_config = config
	_spool = spool
	_consent = consent
	_termination = termination
	_pump = pump

	if _pump != null:
		_pump.ticked.connect(_on_tick)
		_pump.heartbeat.connect(_on_heartbeat)
		_pump.flush_due.connect(_on_flush_due)
		_pump.paused.connect(_on_paused)
		_pump.resumed.connect(_on_resumed)
		_pump.quitting.connect(shutdown)
		_pump.crashed.connect(_on_crashed)

	if _events != null:
		_events.authenticated.connect(_on_authenticated)
		_events.logged_out.connect(_on_logged_out)
		# An expired sign-in ends it the same way (owner, 2026-12-01, Godot-54).
		_events.auth_expired.connect(_on_logged_out)
		_events.offline_changed.connect(_on_offline_changed)


# ── Consent ──────────────────────────────────────────────────────────────────

## Whether anything is being collected right now.
##
## [b]The single gate.[/b] Both the master switch and the consent decision are
## answered here, so no recording path can accidentally honour one and not the
## other — a check duplicated at ten call sites is a check that is wrong at one
## of them.
func is_collecting() -> bool:
	return _config != null and _config.analytics_enabled and _consent != null \
		and _consent.is_granted()


## Whether this project asks the player before collecting anything.
func requires_consent() -> bool:
	return _consent != null and _consent.requires_explicit_consent()


## Records that the player agreed to collection.
func grant_consent() -> void:
	if _consent == null or not _consent.grant():
		return
	_events.raise(_events.consent_changed, [true])
	# The sign-in's auto-start was skipped while consent was missing.
	if is_collecting() and _session != null and _session.is_signed_in() \
			and _config != null and _config.analytics_auto_start_session and not has_session():
		start_session()


## Whether the player has answered the consent question: granted or withdrawn,
## on this device. Ask the question only while this is false.
func has_consent_answer() -> bool:
	return _consent != null and _consent.has_decision()


## Records that the player declined or withdrew.
##
## [b]Withdrawing stops collection; it does NOT erase what was already
## collected.[/b] Those are two different requests, kept apart deliberately —
## objecting to further processing is not the same
## as demanding erasure, and a player who does want the queued data gone calls
## [method clear_local_data]. Collapsing them also has a practical cost: a
## mis-tap on a consent toggle would silently destroy a session's telemetry with
## no way to undo it.
##
## The live session is dropped without being reported, because sending its end
## would be one more piece of processing after consent was withdrawn.
func withdraw_consent() -> void:
	if _consent == null or not _consent.withdraw():
		return
	_session_state = null
	_unsent_ends.clear()
	_erasures += 1
	if _termination != null:
		_termination.disarm()
	_events.raise(_events.consent_changed, [false])


# ── Session ──────────────────────────────────────────────────────────────────

## The server-issued id of the active session, or empty when there is none.
func current_session_id() -> String:
	return _session_state.session_id if _session_state != null else ""


## Whether a session is live.
func has_session() -> bool:
	return _session_state != null and not _session_state.session_id.is_empty()


## What the live session has accumulated, or an empty dictionary.
##
## Read-only diagnostics — a game showing "you have played for" wants this.
func session_summary() -> Dictionary:
	return _session_state.to_summary() if _session_state != null else {}


## Starts a play session.
##
## Completes with a [String] — the server-issued session id. Needs a signed-in
## player: the
## route takes `player_id` and there is nothing meaningful to attribute a session
## to without one, which is also why auto-start waits for authentication rather
## than firing at initialization.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func start_session() -> FlockRequest:
	if not is_collecting():
		return _collection_off("Starting a session")
	if not _session.is_signed_in():
		return _require_sign_in("Starting an analytics session")
	if has_session():
		return FlockRequest.succeeded(current_session_id())
	# A session with no id yet is a start in flight.
	if _session_state != null:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A session is already being started.")

	var number := _next_session_number()
	_session_state = FlockAnalyticsSession.begin(number, _now_iso())
	_session_state.player_id = _session.player_id()
	# The reply belongs to this session: a withdrawal, a sign-out, a shutdown or
	# a newer start replaces it meanwhile, and the reply must then change nothing.
	var starting := _session_state

	var body := {
		"player_id": _session.player_id(),
		"platform": OS.get_name(),
		"device_type": _device_type(),
		"started_at": _session_state.started_at,
	}
	if _config != null and not _config.game_version_id.is_empty():
		body["game_version_id"] = _config.game_version_id

	var out := FlockRequest.new()
	_when_done(_send("start_session", body, {}, {}, false), func(result: FlockResult) -> void:
		if _session_state != starting:
			# Dropped while the request was in flight. Adopting the id would resurrect a
			# session something has deliberately ended, or overwrite a newer one; the
			# server keeps one open that closes itself as any abandoned session does.
			out.complete(FlockResult.fail(FlockError.CANCELLED,
				"The analytics session was ended or replaced before the server answered its start."))
			return
		var id := ""
		if result.ok and typeof(result.value) == TYPE_DICTIONARY:
			var raw: Variant = (result.value as Dictionary).get("session_id")
			id = "" if raw == null else str(raw)
		if not result.ok:
			_session_state = null
			out.complete(result)
			return
		if id.is_empty():
			_session_state = null
			out.complete(FlockResult.failure(FlockError.make(
				FlockError.INVALID_RESPONSE,
				"The server started a session but did not name it.")))
			return
		_session_state.session_id = id
		_persist_session_number(_session_state.session_number)
		if _termination != null:
			_send_waiting_end_before_it_is_overwritten()
			_termination.arm(_session_state.to_summary())
		_events.raise(_events.session_started, [id])
		out.complete(FlockResult.success(id)))
	return out


## Ends the live session and reports what it accumulated.
##
## Completes with a [FlockAnalyticsAck]. Ending a session that is not live is a
## success carrying [method FlockAnalyticsAck.plain] rather than a failure —
## quitting a game that never started a session is ordinary, not an error.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func end_session(reason: String = FlockAnalyticsSession.REASON_MANUAL) -> FlockRequest:
	if _session_state != null and not has_session():
		# A start still in flight: ending it means it never goes live.
		_session_state = null
	if _session_state == null:
		return FlockRequest.succeeded(FlockAnalyticsAck.plain())
	if not _session_state.mark_ended(reason):
		return FlockRequest.succeeded(FlockAnalyticsAck.plain())

	var state := _session_state
	var summary := state.to_summary()
	var body := state.end_body(_bounce_threshold(), _now_iso())
	# Recorded BEFORE the state is dropped and before the send, for the same
	# reason the marker is: this is spool-only, so it survives a failed PATCH and
	# is delivered by whichever flush comes next.
	_record_event(EVENT_SESSION_END, state.end_event_properties(_bounce_threshold()),
			CATEGORY_SESSION, state.player_id)
	_session_state = null

	# [b]Recorded first, cleared after the server has taken it.[/b] The marker is
	# the only copy of this session's end: clearing it before the send means a
	# transient failure — a lift, a dropped connection, a 500 — loses the session
	# entirely, because nothing is left for the next launch to deliver. This is
	# the rule in one line: spool first, clear after. The first version of this
	# method cleared first and had exactly that hole.
	if _termination != null:
		_termination.mark_ended(summary)

	var out := FlockRequest.new()
	var erasures_at_send := _erasures
	_when_done(_send("end_session", body, {"session_id": state.session_id}, {}, false),
		func(result: FlockResult) -> void:
			_events.raise(_events.session_ended, [summary])
			if not result.ok:
				# Left on disk deliberately. The next launch delivers it, and it is
				# flagged clean so it reports as a late session rather than a crash.
				# Kept here too: a newer session arming over it sends it again first. If
				# the marker no longer holds it (another session armed, or a later end
				# cleared it), it is sent again now; never after the data was erased (Godot-56).
				if _termination != null and _erasures == erasures_at_send:
					if _termination.holds(state.session_id):
						_unsent_ends[state.session_id] = body
					else:
						_send_end_again(state.session_id, body)
				out.complete(result)
				return
			# Only this session's marker: a session started since has armed its own.
			if _termination != null:
				_termination.disarm_for_session(state.session_id)
			out.complete(FlockResult.success(FlockAnalyticsAck.from_wire(result.value))))
	return out


## Records a screen visit against the live session.
##
## Local only. Counts toward the session's screen total and records a
## `screen_view` event.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_screen(screen_name: String) -> void:
	if not is_collecting() or screen_name.is_empty():
		return
	if _session_state != null:
		_session_state.record_screen(screen_name)
	track_event(EVENT_SCREEN_VIEW, {"screen": screen_name}, CATEGORY_NAVIGATION)


# ── Events ───────────────────────────────────────────────────────────────────

## Records one analytics event.
##
## [b]Never touches the network.[/b] The event is spooled and drained later, so
## this is safe on a hot path, safe while offline, and safe before sign-in — an
## event recorded before anyone signs in is attributed to whoever authenticates
## next. Answers whether it reached disk.
##
## A name over [constant MAX_EVENT_NAME_LENGTH] characters or a category over
## [constant MAX_EVENT_CATEGORY_LENGTH] is refused with a warning (false): the
## server cannot store it and would fail every event sent with it.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func track_event(event_name: String, properties: Dictionary = {},
		event_category: String = "") -> bool:
	if not is_collecting() or event_name.is_empty():
		return false
	if event_name.length() > MAX_EVENT_NAME_LENGTH or event_category.length() > MAX_EVENT_CATEGORY_LENGTH:
		push_warning(("[Flock] analytics: event '%s' not recorded: its name has %d characters and its category %d, "
			+ "and the server stores at most %d and %d. Give it a shorter name and category.")
			% [event_name.left(MAX_EVENT_NAME_LENGTH), event_name.length(), event_category.length(),
				MAX_EVENT_NAME_LENGTH, MAX_EVENT_CATEGORY_LENGTH])
		return false
	return _record_event(event_name, properties, event_category,
			_session.player_id() if _session != null else "")


## Spools one event for [param player_id].
func _record_event(event_name: String, properties: Dictionary, event_category: String,
		player_id: String) -> bool:
	if not is_collecting() or event_name.is_empty():
		return false
	var body := {
		"player_id": player_id,
		"event_name": event_name,
		"timestamp": _now_iso(),
		# Godot parses every JSON number as a float, so an authored `{"level": 3}`
		# would otherwise reach the server as 3.0 and change the column's type.
		"properties": FlockProviderBase._normalize(properties),
	}
	if not event_category.is_empty():
		body["event_category"] = event_category
	if has_session():
		body["session_id"] = current_session_id()
	return _spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, body))


## Records a caught exception, with its stack trace.
##
## [b]The trace is captured here rather than left to the caller[/b], because a
## trace a caller has to remember to pass is a trace that arrives empty — which
## is exactly what shipped on another engine, where every automatically captured
## entry carried a blank callstack and only hand-written ones looked right.
##
## [b]The spool's cap is checked before the trace is walked.[/b] Symbol
## resolution is the expensive part of capture, so an error storm must not pay
## for entries that will be evicted on arrival.
## [b]Surface:[/b] log_event — read on [b]Diagnostics -> Errors[/b].
func log_exception(message: String, error_message: String = "",
		error_code: String = "", error_data: Dictionary = {},
		extra_data: Dictionary = {}, stack_trace: String = "") -> bool:
	if not is_collecting():
		return false

	# [b]`error_data` and `extra_data` are two fields on the wire, not one.[/b]
	# The schema declares both, and they mean different things: what the failure
	# carried, versus what the game wants attached to it. Folding them together
	# would put a game's own context into the column a dashboard reads as fault
	# detail.
	var data := {"type": LOG_EXCEPTION}
	if not error_message.is_empty():
		data["error_message"] = error_message
	if not error_code.is_empty():
		data["error_code"] = error_code
	if not error_data.is_empty():
		data["error_data"] = FlockProviderBase._normalize(error_data)
	if not extra_data.is_empty():
		data["extra_data"] = FlockProviderBase._normalize(extra_data)

	# A caller-supplied trace wins: whoever caught the failure was there, and
	# capturing here would describe this method's own call site instead. The cap
	# is checked before walking, because symbol work is the expensive part and an
	# error storm must not pay for entries that will be evicted on arrival.
	if not stack_trace.is_empty():
		data["error_traceback"] = stack_trace
		data["error_traceback_lines"] = stack_trace.split("\n", false)
	elif not _spool.is_full():
		var trace := _capture_stack()
		if not trace.is_empty():
			data["error_traceback_lines"] = trace
			data["error_traceback"] = "\n".join(trace)
	return _log(message, data)


## Records a logic error — something wrong that did not raise.
## [b]Surface:[/b] log_event — read on [b]Diagnostics -> Errors[/b].
func log_logic_error(message: String, logical_expression: String = "",
		error_code: String = "", error_message: String = "",
		error_data: Dictionary = {}, extra_data: Dictionary = {}) -> bool:
	if not is_collecting():
		return false
	var data := {"type": LOG_LOGIC_ERROR}
	if not logical_expression.is_empty():
		data["logical_expression"] = logical_expression
	if not error_code.is_empty():
		data["error_code"] = error_code
	if not error_message.is_empty():
		data["error_message"] = error_message
	if not error_data.is_empty():
		data["error_data"] = FlockProviderBase._normalize(error_data)
	if not extra_data.is_empty():
		data["extra_data"] = FlockProviderBase._normalize(extra_data)
	return _log(message, data)


## Records a debug entry.
## [b]Surface:[/b] log_event — read on [b]Diagnostics -> Events[/b].
func log_debug(message: String, extra_data: Dictionary = {}) -> bool:
	if not is_collecting():
		return false
	var data := {"type": LOG_DEBUG}
	if not extra_data.is_empty():
		data["extra_data"] = FlockProviderBase._normalize(extra_data)
	return _log(message, data)


# ── Transactions ─────────────────────────────────────────────────────────────

## Records a real-money or in-game transaction.
##
## Completes with a [FlockAnalyticsAck] carrying the server-issued
## [member FlockAnalyticsAck.transaction_id].
##
## [b]Sent rather than spooled.[/b] Transactions are rare, and the id only exists
## on the response — spooling would mean a purchase whose id arrives minutes
## later or not at all, which is the one value a game may need promptly to
## reconcile against a store receipt.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_transaction(amount: float, currency_code: String = "USD",
		shop_item_id: String = "", quantity: int = 1,
		transaction_type: String = "purchase", status: String = "completed",
		payment_provider: String = "", external_transaction_id: String = "",
		currency_id: String = "") -> FlockRequest:
	# [b]Deliberately NOT gated on consent, only on the master switch.[/b] A
	# transaction record is kept under a different basis from analytics consent —
	# it is part of the commercial record of a purchase, not behavioural
	# telemetry. Gating it would
	# mean a player who opted out of analytics silently stops generating the
	# financial records a refund or a dispute is resolved from.
	if _config != null and not _config.analytics_enabled:
		return _collection_off("Recording a transaction")
	if not _session.is_signed_in():
		return _require_sign_in("Recording a transaction")
	if amount < 0.0:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT,
			"A transaction amount cannot be negative, got %s." % [amount])

	var body := {
		"player_id": _session.player_id(),
		"amount": amount,
		"currency_code": currency_code,
		"quantity": quantity,
		"transaction_type": transaction_type,
		"status": status,
		"created_at": _now_iso(),
	}
	if not shop_item_id.is_empty():
		body["shop_item_id"] = shop_item_id
	if not payment_provider.is_empty():
		body["payment_provider"] = payment_provider
	if not external_transaction_id.is_empty():
		body["external_transaction_id"] = external_transaction_id
	if not currency_id.is_empty():
		body["currency_id"] = currency_id
	if has_session():
		body["session_id"] = current_session_id()

	var out := FlockRequest.new()
	_when_done(_send("record_transaction", body, {}, {}, false), func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		out.complete(FlockResult.success(FlockAnalyticsAck.from_wire(result.value))))
	return out


# ── Draining ─────────────────────────────────────────────────────────────────

## How many entries are spooled, of every kind.
func spooled_count() -> int:
	return _spool.count() if _spool != null else 0


## How many entries the spool has dropped to stay under its cap this run.
func dropped_count() -> int:
	return _spool.dropped_to_cap if _spool != null else 0


## Sends everything spooled.
##
## Completes with a [FlockFlushResult]: how many queued entries the server took,
## and how many were dropped because it refused them for good, with why the first
## went. Entries the server refuses for what they hold (400, 409, 413, 422) are
## sent again one at a time, so only the entry it cannot take is dropped; one
## player's events are never sent with another's. Asked while a flush is already
## running, it completes with that flush's result.
##
## Sends nothing while [method is_collecting] is false: what was collected before
## consent was withdrawn stays queued, unsent, until it is given again or
## [method clear_local_data] erases it.
##
## Never fails for a network reason — an undeliverable spool is a spool that stays on disk, which is the
## whole point of it.
func flush() -> FlockRequest:
	if _running_flush != null:
		return _running_flush
	if _spool == null or not is_collecting():
		return FlockRequest.succeeded(FlockFlushResult.new())
	_flush_in_flight = true
	_drain_stopped_answered = false
	# Held in a local: a drain with nothing to send finishes, and clears
	# _running_flush, before this returns.
	var out := FlockRequest.new()
	_running_flush = out
	_drain(FlockSpooledEvent.KIND_EVENT, out, FlockFlushResult.new())
	return out


## Deletes everything held locally: the spool and the crash marker of every game
## this install has run, and the live session. Does not touch consent, which is
## the player's decision rather than cached data.
##
## [b]Every game's, not only this one's.[/b] Analytics state is kept per game (by
## the API URL and the API key), and a player asking for their data to be erased
## means all of it, whichever backend the game was pointed at when it was
## recorded.
func clear_local_data() -> void:
	if _spool != null:
		_spool.clear()
	if _termination != null:
		_termination.disarm()
	if _cache != null and _cache.is_enabled():
		FlockAnalyticsState.erase_every_game(_cache.store())
	_session_state = null
	_unsent_ends.clear()
	_erasures += 1


# ── Internals: draining ──────────────────────────────────────────────────────

## Drains one kind, then the other, then finishes. [param alone] holds the
## entries of a batch refused for what it holds, each sent on its own before the
## drain goes on; one erased meanwhile ([method clear_local_data], a new spool) is
## skipped, never sent.
func _drain(kind: String, out: FlockRequest, flushed: FlockFlushResult,
		alone: Array[FlockSpooledEvent] = []) -> void:
	var batch: Array[FlockSpooledEvent] = []
	while not alone.is_empty() and batch.is_empty():
		var entry: FlockSpooledEvent = alone.pop_front()
		if _spool != null and _spool.holds(entry):
			batch.append(entry)
	if batch.is_empty():
		batch = _next_batch(kind)
	if batch.is_empty():
		if kind == FlockSpooledEvent.KIND_EVENT:
			_drain(FlockSpooledEvent.KIND_LOG, out, flushed)
		else:
			_finish_flush(out, flushed)
		return

	_send_batch(kind, batch, func(outcome: String, why: String) -> void:
		match outcome:
			_SENT:
				flushed.sent += batch.size()
			_DROPPED:
				flushed.refused += batch.size()
				if flushed.first_refusal.is_empty():
					flushed.first_refusal = why
			_REFUSED_FOR_ITS_CONTENT:
				alone = batch.duplicate()
			_:
				_finish_flush(out, flushed)
				return
		_drain(kind, out, flushed, alone))


## The next batch to send: oldest first, and for gameplay events only one
## player's. The server refuses a whole batch for one event it cannot take (a
## deleted player's answers 404), so one player's refusal must never cost
## another's events. The whole queue is looked through, so entries the batch
## skips never hold back the ones behind them.
##
## An event still waiting for a player is left out: the route answers 404
## `analytics.player_not_found` for an empty player_id, which the classifier reads
## as a permanent refusal, so the event a player recorded before signing in would
## be thrown away by the drain meant to deliver it. Held until `authenticated`
## attributes it (measured on the live sweep, seven times in one run).
func _next_batch(kind: String) -> Array[FlockSpooledEvent]:
	var batch: Array[FlockSpooledEvent] = []
	if _spool == null:
		return batch
	var player := ""
	for entry in _spool.take(kind, _spool.count()):
		if entry.needs_player():
			continue
		# Log entries carry no player, so they all read as one.
		var entry_player := str(entry.body.get("player_id", ""))
		if batch.is_empty():
			player = entry_player
		elif entry_player != player:
			continue
		batch.append(entry)
		if batch.size() >= _batch_size():
			break
	return batch


const _SENT := "sent"
const _DROPPED := "dropped"
const _REFUSED_FOR_ITS_CONTENT := "refused for its content"
const _KEPT := "kept"


## Sends one batch and settles it: removed when sent or dropped, kept otherwise.
## Hands [param done] the outcome and, for a drop, why.
func _send_batch(kind: String, batch: Array[FlockSpooledEvent], done: Callable) -> void:
	var bodies: Array = []
	for entry in batch:
		bodies.append(entry.body)
	var endpoint := "track_events" if kind == FlockSpooledEvent.KIND_EVENT else "create_log_events"

	_when_done(_send(endpoint, {"events": bodies}, {}, {}, false), func(result: FlockResult) -> void:
		if result.ok:
			_spool.remove(batch)
			done.call(_SENT, "")
			return

		var error := result.error
		var status := error.status if error != null else 0
		var code := error.code if error != null else ""
		# A refusal of the game's setup (its key or version, an address the server does
		# not have) is not permanent: is_permanently_refused() keeps those entries.
		var refused := error != null and error.is_permanently_refused()
		# One entry can make the server refuse the whole body; sent apart, only that entry goes.
		if refused and batch.size() > 1 and status in [400, 409, 413, 422]:
			push_warning("[Flock] analytics: %d %s entries refused for what they hold (HTTP %d, %s), sent again one at a time: %s"
				% [batch.size(), kind, status, code, error.describe()])
			done.call(_REFUSED_FOR_ITS_CONTENT, "")
			return

		# Only a failure the server answered counts against the budget and the wait.
		# A 401 or a bare 403 is about the key or the sign-in, and a 2xx that cannot
		# be read is not the server's answer (a captive portal's page).
		var counts := not refused and status != 0 and status != 401 \
			and code != FlockError.INVALID_RESPONSE and code != FlockError.FORBIDDEN
		if counts:
			_spool.charge_attempt(batch)
		var exhausted := counts and batch[0].attempts >= MAX_SEND_ATTEMPTS

		if not refused and not exhausted:
			# Kept, and the drain stops, so the order the events happened in survives.
			_drain_stopped_answered = counts
			done.call(_KEPT, "")
			return

		var why: String
		if refused:
			why = "refused by the server (HTTP %d, %s): %s" % [status, code, error.describe()]
		else:
			why = "given up after %d failed sends (last HTTP %d, %s): %s" % [batch[0].attempts, status, code, error.describe()]
		push_warning("[Flock] analytics: dropping %d %s entr%s, %s"
			% [batch.size(), kind, "y" if batch.size() == 1 else "ies", why])
		_spool.remove(batch)
		done.call(_DROPPED, why))


## Ends the drain: sets the wait before the next interval flush from what it met,
## then hands every caller the result.
##
## The wait doubles after a failure the server answered and ends after a delivery
## or once the queue is empty, whichever flush met it; it is unchanged after a
## failure nobody answered (nothing was spent on the server) or a drain that sent
## nothing (it learnt nothing).
func _finish_flush(out: FlockRequest, flushed: FlockFlushResult) -> void:
	var interval := maxf(0.0, _config.analytics_event_buffer_flush_interval_seconds) if _config != null else 10.0
	if _spool == null or _spool.count() == 0 or (flushed.sent + flushed.refused > 0 and not _drain_stopped_answered):
		_flush_wait_seconds = 0.0
	elif _drain_stopped_answered:
		_flush_wait_seconds = minf(maxf(_flush_wait_seconds, interval) * 2.0, maxf(MAX_FLUSH_WAIT_SECONDS, interval))
	_next_interval_flush_at_msec = Time.get_ticks_msec() + int(_flush_wait_seconds * 1000.0)
	_flush_in_flight = false
	_running_flush = null
	out.complete(FlockResult.success(flushed))


# ── Internals: lifecycle ─────────────────────────────────────────────────────

func _on_tick(delta: float) -> void:
	if _session_state == null:
		return
	_session_state.advance(delta)

	if _config == null or not _config.analytics_track_fps:
		return
	_fps_elapsed += delta
	if _fps_elapsed >= maxf(0.1, _config.analytics_fps_sample_interval_seconds):
		_fps_elapsed = 0.0
		_session_state.sample_fps(Engine.get_frames_per_second())


## The heartbeat: samples, refreshes the crash marker, records a local event.
##
## [b]No request is issued here.[/b] Everything this does is memory or disk, and
## draining is [signal FlockLifecyclePump.flush_due]'s job. The claim worth
## keeping falsifiable is that an idle game with an empty spool makes no network
## call at all on a heartbeat.
func _on_heartbeat() -> void:
	if not is_collecting() or not has_session():
		return
	var summary := _session_state.to_summary()
	if _termination != null:
		_termination.refresh(summary)
	var properties := {
		"duration_seconds": int(round(_session_state.duration_seconds)),
		"screens_viewed": _session_state.screens_viewed,
	}
	if _session_state.has_fps_samples():
		properties["average_fps"] = _session_state.average_fps()
	track_event(EVENT_HEARTBEAT, properties, CATEGORY_SYSTEM)


func _on_flush_due() -> void:
	if not is_collecting() or _spool == null or _flush_in_flight:
		return
	if _spool.count() == 0:
		_flush_wait_seconds = 0.0
		_next_interval_flush_at_msec = 0
		return
	if Time.get_ticks_msec() < _next_interval_flush_at_msec:
		return
	flush()


func _on_paused() -> void:
	# [b]Draining here is the point, not a bonus.[/b] A backgrounded mobile game
	# may never be given another frame — the OS can kill it outright — so the
	# moment it goes to the background is the last reliable chance to deliver what
	# it has recorded. Waiting for the next interval tick means losing the whole
	# session's telemetry on a platform that reclaims memory aggressively.
	if is_collecting() and _spool != null and _spool.count() > 0:
		flush()
	if _termination != null:
		_termination.note_backgrounded(true)
	if _session_state == null:
		return
	_session_state.pause()
	_paused_session = _session_state if has_session() else null
	if _paused_session != null:
		_events.raise(_events.session_paused)


func _on_resumed(away_seconds: float) -> void:
	if _termination != null:
		_termination.note_backgrounded(false)
	if _session_state == null:
		return
	if not has_session():
		# A start in flight after a long absence: start afresh rather than adopt it.
		if FlockAnalyticsSession.should_rotate(away_seconds, _session_timeout()):
			_session_state = null
			if _config != null and _config.analytics_auto_start_session:
				start_session()
		else:
			_session_state.resume()
		return
	_session_state.resume()
	if _paused_session == _session_state:
		_events.raise(_events.session_resumed)
	_paused_session = null
	if FlockAnalyticsSession.should_rotate(away_seconds, _session_timeout()):
		_rotate_session()


## Ends the old session and starts a new one, after a long enough absence.
func _rotate_session() -> void:
	_when_done(end_session(FlockAnalyticsSession.REASON_TIMEOUT), func(_result: FlockResult) -> void:
		if _config != null and _config.analytics_auto_start_session:
			start_session())


## The way out. Local only — see the class note.
##
## [b]Public, and called from two places on purpose.[/b] The pump raises it from
## `_exit_tree`, and [FlockClient] calls it directly from its own. Belt and
## braces because the two are not equally reliable: this provider is a
## [RefCounted] the client holds, and this engine drops a signal connection the
## moment either end is freed — so if the provider is released before the pump
## reaches its own teardown, the pump's signal is delivered to nobody and the
## crash marker is left armed. Measured, not feared: every sweep run was
## reporting a crash that had not happened, because the previous run exited with
## a live session still marked.
##
## Idempotent, so being called twice costs nothing — [method
## FlockAnalyticsSession.mark_ended] is what makes the second call a no-op.
##
## With [member FlockConfig.analytics_auto_end_on_quit] off, a quit ends nothing
## (owner, 2026-12-01): a close request the game may decline, or a re-initialize,
## leaves the session as it is, and only [method _shut_down_as_the_process_ends]
## clears a live session's marker, so the next launch does not report the quit
## as a crash. A crash before that is still reported.
func shutdown() -> void:
	_shut_down(false)


## The client's own teardown: the one call that means the process is going.
func _shut_down_as_the_process_ends() -> void:
	_shut_down(true)


func _shut_down(process_ending: bool) -> void:
	if _config != null and not _config.analytics_auto_end_on_quit:
		# Only a live session's marker: an earlier session's undelivered end stays.
		if process_ending and _termination != null and _termination.is_armed():
			_termination.disarm()
		return
	if _session_state != null and not has_session():
		# A start still in flight has nothing to end, and an empty-id end would
		# overwrite an earlier session's undelivered one.
		_session_state = null
		return
	if _session_state == null or not _session_state.mark_ended(FlockAnalyticsSession.REASON_QUIT):
		return
	# Left in the crash marker rather than sent: a request started on the way out
	# may not finish, and an end that sometimes silently did not send is worse
	# than one that always lands on the next launch.
	#
	# [b]The marker, not the spool.[/b] The first version of this spooled a
	# stand-in event — which was wrong twice over: it carried the session id in
	# the `player_id` field (so the server refused every one with a 404, six times
	# per sweep), and an event cannot close a session on the dashboard even when
	# it is well-formed. The marker already has a delivery path that sends the
	# right PATCH to the right route, and reusing it means the quit path adds no
	# mechanism at all. Flagged clean, so the next launch reports a late session
	# rather than announcing a crash that did not happen.
	var summary := _session_state.to_summary()
	# Spooled, not sent — the quit path deliberately issues no request, and this
	# is the one record of WHY the session ended. The next launch drains it.
	_record_event(EVENT_SESSION_END, _session_state.end_event_properties(_bounce_threshold()),
			CATEGORY_SESSION, _session_state.player_id)
	if _termination != null:
		_termination.mark_ended(summary)
	_events.raise(_events.session_ended, [summary])
	_session_state = null


## A crash leaves the marker armed on purpose, so the next launch reports the
## session. The only thing done here is a best-effort note of why it ended —
## nothing that could itself fail is attempted, because this runs on the way
## down and a handler that raises makes the crash worse than it already is.
func _on_crashed() -> void:
	if not is_collecting() or not has_session():
		return
	log_logic_error("The game crashed.", "engine reported NOTIFICATION_CRASH", "", "", {
		"session_id": _session_state.session_id,
		"duration_seconds": int(round(_session_state.duration_seconds)),
	})


## Sends again the failed end that is waiting in the marker, before the next
## session arms over it (Godot-56). An end still being sent is not in the map:
## its own answer sends it again if it fails.
## shortcut: one more send, then the end is lost if that fails too; a queue of ended
## sessions on disk would keep every one until delivered, if offline ends matter.
func _send_waiting_end_before_it_is_overwritten() -> void:
	for session_id in _unsent_ends.keys():
		if _termination.holds(session_id):
			_send_end_again(session_id, _unsent_ends[session_id])
	_unsent_ends.clear()


## The same end request again, with the time the session really ended.
func _send_end_again(session_id: String, body: Dictionary) -> void:
	_unsent_ends.erase(session_id)
	if is_collecting():
		_send("end_session", body, {"session_id": session_id}, {}, false)


## Signing out ends the session, because it stops being that player's session.
##
## [b]Left running, it would attribute the next player's play to the previous
## one[/b] — the same cross-player hazard the write queue is scoped against, which
## is why signing out ends the session with reason `logout`. The
## end is delivered if it can be; if not, the marker keeps it for the next launch
## like any other undelivered end.
func _on_logged_out() -> void:
	if _session_state == null:
		return
	if not has_session():
		# A start still in flight: its reply must not make a session for nobody.
		_session_state = null
		return
	end_session(FlockAnalyticsSession.REASON_LOGOUT)


func _on_authenticated(_info) -> void:
	if not is_collecting():
		return
	if _spool != null:
		var tagged := _spool.attribute_orphans(_session.player_id())
		if tagged > 0:
			print("[Flock] analytics: attributed %d event(s) recorded before sign-in." % [tagged])
	if _session_state != null and _session_state.player_id != _session.player_id():
		# Another player signed in without a sign-out: the session was the last one's.
		_on_logged_out()
	if _config != null and _config.analytics_auto_start_session and not has_session():
		start_session()
	flush()


func _on_offline_changed(is_offline: bool) -> void:
	if not is_offline and is_collecting():
		flush()


# ── Internals: startup recovery ──────────────────────────────────────────────

## Reports every session that launches which have ended never got to end — one
## per ended launch, oldest first.
##
## Called by [FlockClient] once, before anything arms a new marker. With
## collection off the sessions are dropped unreported: their markers already left
## the disk when they were taken over, so nothing is read again every launch.
func report_lost_session() -> void:
	if _termination == null:
		return
	while true:
		var lost := _termination.take_unreported()
		if lost.is_empty():
			return
		if is_collecting():
			_report_one_lost_session(lost)


func _report_one_lost_session(lost: Dictionary) -> void:
	var id := str(lost.get("session_id", ""))
	if id.is_empty():
		return
	var was_clean := FlockTerminationTracker.ended_cleanly(lost)
	var duration: Variant = lost.get("duration_seconds")
	var screens: Variant = lost.get("screens_viewed")
	var body := {
		"duration_seconds": int(round(float(duration if duration != null else 0.0))),
		"screens_viewed": int(screens if screens != null else 0),
		"is_bounce": false,
		"ended_at": _now_iso(),
	}
	if was_clean:
		body["is_bounce"] = float(duration if duration != null else 0.0) < _bounce_threshold() \
			and _bounce_threshold() > 0.0
	match FlockTerminationTracker.classify(lost):
		FlockTerminationTracker.CLASS_CLEAN:
			# Ordinary: a clean quit cannot reliably send, so this is simply the
			# delivery. Not a warning — telling a developer their game crashed when
			# it quit properly is its own bug.
			print("[Flock] analytics: delivering the end of a session an earlier launch quit.")
		FlockTerminationTracker.CLASS_BACKGROUND_KILL:
			# Also not a crash. Mobile platforms reclaim backgrounded processes as
			# routine memory management, and counting that as a fault inflates a
			# crash rate with events nobody can act on.
			print("[Flock] analytics: a session an earlier launch left was ended by the OS while backgrounded; reporting it now.")
		_:
			push_warning("[Flock] analytics: a session an earlier launch left ended abnormally while in the foreground; reporting it now.")
	# [b]The classification is reported, not merely printed.[/b] Until this event
	# existed the SDK worked out whether the previous run crashed, was reclaimed
	# by the OS while backgrounded, or quit cleanly — and then wrote the answer to
	# the console and discarded it, so a game had no crash rate anywhere. The PATCH
	# below is byte-identical in all three cases; only this carries the difference.
	#
	# `last_alive_at` is DERIVED rather than stored: the marker is refreshed on
	# every heartbeat, so its duration is the session's age as of the last moment
	# the process was known to be running. Adding it to `started_at` is that
	# moment. An approximation, and named as one.
	_record_event(EVENT_APP_TERMINATION, {
		"previous_session_id": id,
		"classification": FlockTerminationTracker.classify(lost),
		"last_alive_at": _last_alive_at(lost),
		"session_number": int(lost.get("session_number", 0)),
		"sdk_version": FlockVersion.SDK_VERSION,
	}, CATEGORY_SESSION, str(lost.get("player_id", "")))
	_send("end_session", body, {"session_id": id}, {}, false)


# ── Internals: helpers ───────────────────────────────────────────────────────

## The failure every recording path gives when collection is off, said once so
## every one of them says it the same way.
func _collection_off(action: String) -> FlockRequest:
	if _config != null and not _config.analytics_enabled:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT,
			"%s needs analytics enabled. Set FlockConfig.analytics_enabled." % [action])
	return FlockRequest.failed(
		FlockError.INVALID_ARGUMENT,
		"%s needs the player's consent. Call Flock.analytics.grant_consent() first." % [action])


func _log(message: String, data: Dictionary) -> bool:
	if message.is_empty():
		return false
	return _spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_LOG, {
		"message": message,
		"data": data,
		"timestamp": _now_iso(),
	}))


## The current GDScript call stack, newest frame first.
##
## [b]`get_stack()` is the API, measured rather than assumed.[/b] The first
## version of this called `Engine.get_script_backtraces()`, which does not exist
## on this engine — and the editor's import check did not flag it, because a
## missing method on a built-in is a runtime failure rather than a parse error.
## So the trace would have been empty in exactly the way this method exists to
## prevent, and only running it said so.
##
## [b]The SDK's own frames are dropped[/b], so the newest frame a report carries
## is the game's call site rather than three levels of this file. A trace whose
## top is always the logger is a trace nobody can act on.
##
## [b]Empty in a release export unless the game turns on call-stack tracking.[/b]
## A release build keeps no call stack, so it reports the message and the error
## data with no frames. With `debug/settings/gdscript/always_track_call_stacks`
## on (Godot 4.5+), `get_stack()` returns the frames there too (measured on 4.7.1,
## 2026-11-30). docs/diagnostics.md tells the game.
func _capture_stack() -> Array[String]:
	var lines: Array[String] = []
	for frame in get_stack():
		if typeof(frame) != TYPE_DICTIONARY:
			continue
		var source := str((frame as Dictionary).get("source", ""))
		if source.contains("addons/flock/"):
			continue
		lines.append("%s:%d in %s()" % [
			source,
			int((frame as Dictionary).get("line", 0)),
			str((frame as Dictionary).get("function", "?"))])
	return lines


func _batch_size() -> int:
	return maxi(1, _config.analytics_cache_flush_batch_size) if _config != null else 50


func _bounce_threshold() -> float:
	return _config.analytics_bounce_threshold_seconds if _config != null else 0.0


func _session_timeout() -> float:
	return _config.analytics_session_timeout_seconds if _config != null else 30.0


## The last moment the previous run was known to be alive, as an ISO stamp.
##
## Derived from the marker rather than stored on it: the marker carries the
## session summary refreshed at every heartbeat, so `started_at` plus the
## duration recorded there IS the last observed moment. Answers the start time
## when the duration cannot be read, and "" when even that is missing — an
## absent stamp is honest, a fabricated one is not.
func _last_alive_at(marker: Dictionary) -> String:
	var started := str(marker.get("started_at", ""))
	if started.is_empty():
		return ""
	var duration: Variant = marker.get("duration_seconds")
	if duration == null:
		return started
	var start_unix := Time.get_unix_time_from_datetime_string(started)
	if start_unix <= 0.0:
		return started
	# `use_space` false is what produces the ISO `T` separator; true gives a space,
	# which is not a timestamp any consumer of this field would parse.
	return Time.get_datetime_string_from_unix_time(
			int(start_unix + float(duration)), false) + "Z"


## Which session number this is for this game on this device.
##
## Persisted, so it survives a relaunch and a crash — a counter reset each launch
## would report every session as the first, which is a metric that looks real and
## is not. Kept per game, beside the spool: another game's sessions are not this
## game's.
func _next_session_number() -> int:
	if _cache == null or not _cache.is_enabled() or _config == null \
			or not _config.analytics_persist_session or _spool == null \
			or _state_scope().is_empty():
		return 1
	var hit := _cache.store().read(_state_scope(), FlockAnalyticsState.SESSION_NUMBER_KEY)
	var previous := 0
	if hit.found and typeof(hit.data) == TYPE_DICTIONARY:
		var raw: Variant = (hit.data as Dictionary).get("value")
		if raw != null:
			previous = int(raw)
	return maxi(1, previous + 1)


func _persist_session_number(number: int) -> void:
	if _cache == null or not _cache.is_enabled() or _config == null \
			or not _config.analytics_persist_session or _spool == null \
			or _state_scope().is_empty():
		return
	_cache.store().write(_state_scope(), FlockAnalyticsState.SESSION_NUMBER_KEY, {"value": number})


## This game's analytics state — where its session number is kept — taken from
## the spool rather than worked out again from the config: the config is a
## resource the game can still edit, and the session number must stay with the
## game the spool was built for. The spool is in a launch folder under that game;
## the number is the game's, shared by every launch.
func _state_scope() -> String:
	return FlockAnalyticsLaunches.game_scope_of(_spool.scope())


static func _device_type() -> String:
	if OS.has_feature("mobile"):
		return "Mobile"
	if OS.has_feature("web"):
		return "Web"
	return "Desktop"


static func _now_iso() -> String:
	return Time.get_datetime_string_from_system(true, true)
