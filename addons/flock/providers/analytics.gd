class_name FlockAnalyticsProvider
extends FlockProviderBase

## Sessions, events, transactions and diagnostics — [code]Flock.analytics[/code].
##
## [codeblock]
## Flock.analytics.record_event("level_complete", {"level": 3, "seconds": 41.2})
## Flock.analytics.record_screen("shop")
## var result: FlockResult = await Flock.analytics.record_transaction(4.99, "USD").completed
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
## [method end_session], [method record_screen], [method record_event],
## [method record_transaction].
##
## [b]2. Log events — what went wrong.[/b] Developer diagnostics in exactly three
## categories, over [code]/v1/log_event[/code]. Methods: [method log_debug]
## (read on [b]Diagnostics -> Events[/b]), plus [method log_exception] and
## [method log_logic_error] (read on [b]Diagnostics -> Errors[/b]).
##
## [b]Why both live on one object.[/b] They share the collection gate, the
## events kept on disk, the flush schedule and the session they were recorded
## during — splitting the provider would split that state or share it between two
## owners, and neither is worth the tidier name. The separation that matters is
## already structural: every kept entry is tagged with a kind, and the two kinds are
## sent to two different endpoints. Each method below says which surface it belongs to.
##
## [b]Recording is local; sending is a separate thing on its own schedule.[/b]
## [method record_event] and the log calls keep the entry on disk and return
## immediately — they never touch the network, never fail because the server is
## down, and are safe to call before anyone has signed in. Sending is
## [method flush]'s job, triggered on an interval, on reconnect, on sign-in and
## when the game is backgrounded or loses focus. Anything else would make a game's
## frame rate depend on its backend.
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
## was already kept stays until [method clear_local_data] erases it. The gate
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
## keeps its `session_end` event and leaves the end in the marker, flagged
## clean, for the next launch to deliver; it does not try to hold the process
## open for a send. A request started on the way out has no guarantee of
## finishing — measured on this engine, a process can exit before an un-awaited
## call completes — so a quit that appeared to send would be a quit that
## sometimes silently did not. Keeping it on disk is guaranteed, and the next
## launch sends it.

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

## The transaction vocabulary a purchase reports itself under, and what
## [method record_transaction] records when its details do not say.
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
## Changing them would split the data a dashboard already groups.
const TRANSACTION_PURCHASE := "Purchase"
const STATUS_STARTED := "Started"
const STATUS_FAILED := "Failed"
const STATUS_PURCHASED := "Purchased"
## The keys [method record_transaction] reads from its details, each sent under its own name.
const TRANSACTION_TEXT_DETAILS: Array[String] = ["shop_item_id", "payment_provider", "external_transaction_id", "currency_id"]
const TRANSACTION_DETAILS: Array[String] = ["quantity", "transaction_type", "status", "shop_item_id", "payment_provider", "external_transaction_id", "currency_id"]

## How many answered failures a batch of kept events may take before it is dropped.
##
## A backstop rather than a policy, exactly as on the write queue: the classifier
## decides what to drop, and this only bounds how long something it cannot
## classify may hold up everything behind it.
const _MAX_SEND_ATTEMPTS := 50

## The longest event name the server can store. A longer one makes it fail the
## whole batch the event is sent in, so [method record_event] refuses it.
const MAX_EVENT_NAME_LENGTH := 200

## The longest event category the server can store; see [constant MAX_EVENT_NAME_LENGTH].
const MAX_EVENT_CATEGORY_LENGTH := 100

## The longest the periodic flush waits, however long the server has been failing.
const _MAX_FLUSH_WAIT_SECONDS := 900.0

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
## Session id -> the end of a session an earlier launch left, whose send failed.
## Its marker is gone, so this is its only copy: sent again when the server is
## reachable again, and on the periodic send.
var _lost_session_ends: Dictionary = {}
## The provider a re-initialize of the same game made, which took over the ends
## above, and its erasure count then: an end still on its way here that fails is its.
var _lost_session_ends_taken_by: FlockAnalyticsProvider = null
var _erasures_when_taken: int = 0
## Whether a session start failed and no session has gone live since, so it is tried
## again: when the server is reachable again, when the game comes back to the
## foreground, and on the periodic send. Not after the server refused it for good.
var _start_failed: bool = false
## Set once [method FlockClient.initialize] has replaced this provider: it collects
## and sends nothing more, and what it still holds is the new provider's to send.
var _retired: bool = false

# The periodic flush waits longer each time the server answers a send, a session
# start or a lost session's end with a failure (a 5xx, a 429), or a start with no
# session id, doubling up to _MAX_FLUSH_WAIT_SECONDS, so an outage is not met with a
# request every interval from every player, and the attempt budget is not spent in
# minutes. A delivery, or an empty queue with nothing to try again, brings it back.
var _flush_wait_seconds: float = 0.0
var _next_interval_flush_at_msec: int = 0
# Whether the drain under way stopped on a failure the server answered.
var _send_stopped_on_an_answer: bool = false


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
		_pump.quitting.connect(_shutdown)
		_pump.crashed.connect(_on_crashed)

	if _events != null:
		_events.signed_in.connect(_on_signed_in)
		_events.signed_out.connect(_on_signed_out)
		# An expired sign-in ends it the same way.
		_events.sign_in_expired.connect(_on_signed_out)
		_events.offline_changed.connect(_on_offline_changed)


# ── Consent ──────────────────────────────────────────────────────────────────

## Whether anything is being collected right now.
##
## [b]The single gate.[/b] Both the master switch and the consent decision are
## answered here, so no recording path can accidentally honour one and not the
## other — a check duplicated at ten call sites is a check that is wrong at one
## of them.
func is_collecting() -> bool:
	# A provider a later initialize() replaced collects nothing more.
	return not _retired and _config != null and _config.analytics_enabled and _consent != null \
		and _consent.is_granted()


## Whether this project asks the player before collecting anything.
func requires_consent() -> bool:
	return _consent != null and _consent.requires_explicit_consent()


## Records that the player agreed to collection.
func grant_consent() -> void:
	if _consent == null or not _consent.grant():
		return
	_events._raise(_events.consent_changed, [true])
	# The sign-in's auto-start was skipped while consent was missing.
	_start_session_if_auto_start_would()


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
	_drop_what_a_withdrawal_drops()


func _drop_what_a_withdrawal_drops() -> void:
	_session_state = null
	_unsent_ends.clear()
	_lost_session_ends.clear()
	_erasures += 1
	if _termination != null:
		_termination.disarm()
	_events._raise(_events.consent_changed, [false])


## Reads the player's decision again: another copy of the game running beside this
## one may have answered since, and an answer there is one here too.
func _read_consent_again() -> void:
	if _consent == null:
		return
	var was_collecting := is_collecting()
	_consent.read_again()
	if was_collecting and not is_collecting():
		_drop_what_a_withdrawal_drops()
	elif not was_collecting and is_collecting():
		_events._raise(_events.consent_changed, [true])
		_start_session_if_auto_start_would()


# ── Session ──────────────────────────────────────────────────────────────────

## The server-issued id of the active session, or empty when there is none.
func current_session_id() -> String:
	return _session_state.session_id if _session_state != null else ""


## Whether a session is live.
func has_session() -> bool:
	return _session_state != null and not _session_state.session_id.is_empty()


## What the live session has accumulated, or null when there is no session.
##
## A game showing "you have played for" wants this.
func session_summary() -> FlockSessionSummary:
	return FlockSessionSummary.from_dict(_session_state.to_summary()) if _session_state != null else null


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
		return FlockRequest._succeeded(current_session_id())
	# A session with no id yet is a start in flight.
	if _session_state != null:
		return FlockRequest._failed(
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
			out._complete(FlockResult.fail(FlockError.CANCELLED,
				"The analytics session was ended or replaced before the server answered its start."))
			return
		var id := ""
		if result.ok and typeof(result.value) == TYPE_DICTIONARY:
			var raw: Variant = (result.value as Dictionary).get("session_id")
			id = "" if raw == null else str(raw)
		if not result.ok:
			_session_state = null
			# Tried again later unless the server refused it for good; one it answered
			# makes the next try wait longer, as a failed send of events does, and so does
			# an answer that cannot be read, which may have opened a session all the same.
			_start_failed = not (result.error != null and result.error.is_permanently_refused())
			if _counts_against_the_wait(result.error) \
					or (result.error != null and result.error.code == FlockError.INVALID_RESPONSE):
				_wait_longer_before_the_next_send()
			out._complete(result)
			return
		if id.is_empty():
			_session_state = null
			_start_failed = true
			# The server may have opened one: tried again at once, every interval would open another.
			_wait_longer_before_the_next_send()
			out._complete(FlockResult.failure(FlockError.make(
				FlockError.INVALID_RESPONSE,
				"The server started a session but did not name it.")))
			return
		_start_failed = false
		_session_state.session_id = id
		_persist_session_number(_session_state.session_number)
		if _termination != null:
			_send_waiting_end_before_it_is_overwritten()
			_termination.arm(_session_state.to_summary())
		_events._raise(_events.session_started, [id])
		out._complete(FlockResult.success(id)))
	return out


## Starts the session auto-start would have, when none is live or being started.
func _start_session_if_auto_start_would() -> void:
	if _session_state == null and is_collecting() and _session != null and _session.is_signed_in() \
			and _config != null and _config.analytics_auto_start_session:
		start_session()


## Ends the live session and reports what it accumulated.
##
## Completes with a [FlockAnalyticsAck]. Ending a session that is not live is a
## success carrying [method FlockAnalyticsAck.plain] rather than a failure —
## quitting a game that never started a session is ordinary, not an error.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func end_session(reason: String = FlockAnalyticsSession.REASON_MANUAL) -> FlockRequest:
	if _retired:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("Ending a session"))
	if _session_state != null and not has_session():
		# A start still in flight: ending it means it never goes live.
		_session_state = null
	if _session_state == null:
		return FlockRequest._succeeded(FlockAnalyticsAck.plain())
	if not _session_state.mark_ended(reason):
		return FlockRequest._succeeded(FlockAnalyticsAck.plain())

	var state := _session_state
	var summary := state.to_summary()
	var body := state.end_body(_bounce_threshold(), _now_iso())
	# Recorded BEFORE the state is dropped and before the send, for the same
	# reason the marker is: this is kept on disk only, so it survives a failed PATCH
	# and is delivered by whichever flush comes next.
	_record_event_for(EVENT_SESSION_END, state.end_event_properties(_bounce_threshold()),
			CATEGORY_SESSION, state.player_id)
	_session_state = null

	# [b]Recorded first, cleared after the server has taken it.[/b] The marker is
	# the only copy of this session's end: clearing it before the send means a
	# transient failure — a lift, a dropped connection, a 500 — loses the session
	# entirely, because nothing is left for the next launch to deliver. This is
	# the rule in one line: spool first, clear after. The first version of this
	# method cleared first and had exactly that hole.
	if _termination != null:
		_termination.mark_ended(summary, str(body["ended_at"]))

	var out := FlockRequest.new()
	var erasures_at_send := _erasures
	_when_done(_send("end_session", body, {"session_id": state.session_id}, {}, false),
		func(result: FlockResult) -> void:
			_events._raise(_events.session_ended, [FlockSessionSummary.from_dict(summary)])
			if not result.ok:
				# Left on disk deliberately. The next launch delivers it, and it is
				# flagged clean so it reports as a late session rather than a crash.
				# Kept here too: a newer session arming over it sends it again first. If
				# the marker no longer holds it (another session armed, or a later end
				# cleared it), it is sent again now; never after the data was erased.
				if _termination != null and _erasures == erasures_at_send:
					if _termination.holds(state.session_id):
						_unsent_ends[state.session_id] = body
					else:
						_send_end_again(state.session_id, body)
				out._complete(result)
				return
			# Only this session's marker: a session started since has armed its own.
			if _termination != null:
				_termination.disarm_for_session(state.session_id)
			out._complete(FlockResult.success(FlockAnalyticsAck.from_wire(result.value))))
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
	record_event(EVENT_SCREEN_VIEW, {"screen": screen_name}, CATEGORY_NAVIGATION)


# ── Events ───────────────────────────────────────────────────────────────────

## Records one analytics event.
##
## [b]Never touches the network.[/b] The event is kept on disk and sent later, so
## this is safe on a hot path, safe while offline, and safe before sign-in — an
## event recorded before anyone signs in is attributed to whoever signs in next.
## Answers whether it reached disk.
##
## A name over [constant MAX_EVENT_NAME_LENGTH] characters or a category over
## [constant MAX_EVENT_CATEGORY_LENGTH] is refused with a warning (false): the
## server cannot store it and would fail every event sent with it.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_event(event_name: String, properties: Dictionary = {},
		event_category: String = "") -> bool:
	if not is_collecting() or event_name.is_empty():
		return false
	if event_name.length() > MAX_EVENT_NAME_LENGTH or event_category.length() > MAX_EVENT_CATEGORY_LENGTH:
		push_warning(("[Flock] analytics: event '%s' not recorded: its name has %d characters and its category %d, "
			+ "and the server stores at most %d and %d. Give it a shorter name and category.")
			% [event_name.left(MAX_EVENT_NAME_LENGTH), event_name.length(), event_category.length(),
				MAX_EVENT_NAME_LENGTH, MAX_EVENT_CATEGORY_LENGTH])
		return false
	return _record_event_for(event_name, properties, event_category,
			_session.player_id() if _session != null else "")


## Keeps one event on disk for [param player_id].
func _record_event_for(event_name: String, properties: Dictionary, event_category: String,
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
## trace a caller has to remember to pass is a trace that arrives empty.
##
## [b]The cap on kept events is checked before the trace is walked.[/b] Symbol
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
##
## Takes the same leading parameters as [method log_exception]: the message, then
## the error's own message and code.
func log_logic_error(message: String, error_message: String = "",
		error_code: String = "", logical_expression: String = "",
		error_data: Dictionary = {}, extra_data: Dictionary = {}) -> bool:
	if not is_collecting():
		return false
	var data := {"type": LOG_LOGIC_ERROR}
	if not error_message.is_empty():
		data["error_message"] = error_message
	if not error_code.is_empty():
		data["error_code"] = error_code
	if not logical_expression.is_empty():
		data["logical_expression"] = logical_expression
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
## [param currency_code] is the currency [param amount] is in, such as
## [code]"USD"[/code] or a game currency's name. Every other field is optional and
## goes in [param details] under its wire name:
## [code]shop_item_id[/code], [code]quantity[/code] (1 when left out),
## [code]transaction_type[/code] ([constant TRANSACTION_PURCHASE] when left out),
## [code]status[/code] ([constant STATUS_PURCHASED] when left out),
## [code]payment_provider[/code], [code]external_transaction_id[/code] and
## [code]currency_id[/code]. Any other key fails with
## [constant FlockError.INVALID_ARGUMENT], naming it.
##
## [codeblock]
## Flock.analytics.record_transaction(4.99, "USD", {"payment_provider": "steam"})
## [/codeblock]
##
## Completes with a [FlockAnalyticsAck] carrying the server-issued
## [member FlockAnalyticsAck.transaction_id].
##
## [b]Sent at once rather than kept for later.[/b] Transactions are rare, and the
## id only exists on the response — keeping it would mean a purchase whose id
## arrives minutes later or not at all, which is the one value a game may need
## promptly to reconcile against a store receipt.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_transaction(amount: float, currency_code: String, details: Dictionary = {}) -> FlockRequest:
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
	return _record_transaction_for(_session.player_id(), current_session_id(), amount, currency_code, details)


## Records a transaction for [param player_id] and [param session_id], whoever is
## signed in: a purchase's records go to its buyer and the buyer's session, taken
## when the purchase started. An empty [param session_id] sends none.
func _record_transaction_for(player_id: String, session_id: String, amount: float,
		currency_code: String, details: Dictionary) -> FlockRequest:
	if _config != null and not _config.analytics_enabled:
		return _collection_off("Recording a transaction")
	if amount < 0.0:
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT,
			"A transaction amount cannot be negative, got %s." % [amount])
	if currency_code.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT,
			"A transaction needs the currency its amount is in, such as \"USD\".")
	for key in details:
		if not TRANSACTION_DETAILS.has(key):
			return FlockRequest._completed_with(FlockResult.failure(FlockError.make(
				FlockError.INVALID_ARGUMENT,
				"A transaction has no detail named \"%s\"; it would not be recorded." % [key]
				).with_fix("Use only these keys in details: %s." % [", ".join(TRANSACTION_DETAILS)])))

	var body := {
		"player_id": player_id,
		"amount": amount,
		"currency_code": currency_code,
		"quantity": int(details.get("quantity", 1)),
		"transaction_type": str(details.get("transaction_type", TRANSACTION_PURCHASE)),
		"status": str(details.get("status", STATUS_PURCHASED)),
		"created_at": _now_iso(),
	}
	for key in TRANSACTION_TEXT_DETAILS:
		if not str(details.get(key, "")).is_empty():
			body[key] = str(details[key])
	if not session_id.is_empty():
		body["session_id"] = session_id

	var out := FlockRequest.new()
	_when_done(_send("record_transaction", body, {}, {}, false), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		out._complete(FlockResult.success(FlockAnalyticsAck.from_wire(result.value))))
	return out


## The session id a purchase's records go to: the live session's when it is
## [param buyer]'s, otherwise none.
func _session_of(buyer: String) -> String:
	return current_session_id() if has_session() and _session_state.player_id == buyer else ""


# ── Draining ─────────────────────────────────────────────────────────────────

## How many events and log entries are kept on disk, waiting to be sent.
func waiting_event_count() -> int:
	return _spool.count() if _spool != null else 0


## How many waiting entries were dropped this run to stay under
## [member FlockConfig.analytics_max_cached_events].
func dropped_count() -> int:
	return _spool.dropped_to_cap if _spool != null else 0


## Sends every waiting event and log entry.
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
## Never fails for a network reason — what cannot be delivered stays on disk,
## which is the whole point of keeping it.
func flush() -> FlockRequest:
	if _retired:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("Sending waiting events"))
	if _running_flush != null:
		return FlockRequest._following(_running_flush)
	_read_consent_again()
	if _spool == null or not is_collecting():
		return FlockRequest._succeeded(FlockFlushResult.new())
	_flush_in_flight = true
	_send_stopped_on_an_answer = false
	# Held in a local: a drain with nothing to send finishes, and clears
	# _running_flush, before this returns.
	var out := FlockRequest.new()
	_running_flush = out
	_send_waiting(FlockSpooledEvent.KIND_EVENT, out, FlockFlushResult.new())
	# A handle of the caller's own: cancelling it must not end the send for others.
	return FlockRequest._following(out)


## Deletes everything held locally: the waiting events and the crash marker of every game
## this install has run, and the live session. Does not touch consent, which is
## the player's decision rather than cached data.
##
## [b]Every game's, not only this one's.[/b] Analytics state is kept per game (by
## the API URL and the API key), and a player asking for their data to be erased
## means all of it, whichever backend the game was pointed at when it was
## recorded.
##
## The live session is erased with the rest and is not ended on the server, so it
## stays open there. With a player signed in, collection on and
## [member FlockConfig.analytics_auto_start_session] on, a new session starts.
func clear_local_data() -> void:
	if _spool != null:
		_spool.clear()
	if _termination != null:
		_termination.disarm()
	if _cache != null and _cache.is_enabled():
		FlockAnalyticsState.erase_every_game(_cache.store())
	_session_state = null
	_unsent_ends.clear()
	_lost_session_ends.clear()
	_erasures += 1
	_start_session_if_auto_start_would()


# ── Internals: draining ──────────────────────────────────────────────────────

## Drains one kind, then the other, then finishes. [param alone] holds the
## entries of a batch refused for what it holds, each sent on its own before the
## drain goes on; one erased meanwhile ([method clear_local_data], a new spool) is
## skipped, never sent.
func _send_waiting(kind: String, out: FlockRequest, flushed: FlockFlushResult,
		alone: Array[FlockSpooledEvent] = []) -> void:
	# A withdrawal, or an initialize() that replaced this provider, stops a flush
	# already under way: what is left stays queued.
	if not is_collecting():
		_finish_flush(out, flushed)
		return
	var batch: Array[FlockSpooledEvent] = []
	while not alone.is_empty() and batch.is_empty():
		var entry: FlockSpooledEvent = alone.pop_front()
		if _spool != null and _spool.holds(entry):
			batch.append(entry)
	if batch.is_empty():
		batch = _next_batch(kind)
	if batch.is_empty():
		if kind == FlockSpooledEvent.KIND_EVENT:
			_send_waiting(FlockSpooledEvent.KIND_LOG, out, flushed)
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
		_send_waiting(kind, out, flushed, alone))


## The next batch to send: oldest first, and for gameplay events only one
## player's. The server refuses a whole batch for one event it cannot take (a
## deleted player's answers 404), so one player's refusal must never cost
## another's events. The whole queue is looked through, so entries the batch
## skips never hold back the ones behind them.
##
## An event still waiting for a player is left out: the route answers 404
## `analytics.player_not_found` for an empty player_id, which the classifier reads
## as a permanent refusal, so the event a player recorded before signing in would
## be thrown away by the drain meant to deliver it. Held until `signed_in`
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

		var counts := _counts_against_the_wait(error)
		if counts:
			_spool.count_failed_send(batch)
		var exhausted := counts and batch[0].attempts >= _MAX_SEND_ATTEMPTS

		if not refused and not exhausted:
			# Kept, and the drain stops, so the order the events happened in survives.
			_send_stopped_on_an_answer = counts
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
	if _spool == null or _spool.count() == 0 or (flushed.sent + flushed.refused > 0 and not _send_stopped_on_an_answer):
		_flush_wait_seconds = 0.0
	elif _send_stopped_on_an_answer:
		_wait_longer_before_the_next_send()
	_next_interval_flush_at_msec = Time.get_ticks_msec() + int(_flush_wait_seconds * 1000.0)
	_flush_in_flight = false
	_running_flush = null
	out._complete(FlockResult.success(flushed))


## Doubles the wait before the next periodic send, up to
## [constant _MAX_FLUSH_WAIT_SECONDS], after a failure the server answered.
func _wait_longer_before_the_next_send() -> void:
	var interval := maxf(0.0, _config.analytics_event_buffer_flush_interval_seconds) if _config != null else 10.0
	_flush_wait_seconds = minf(maxf(_flush_wait_seconds, interval) * 2.0, maxf(_MAX_FLUSH_WAIT_SECONDS, interval))
	_next_interval_flush_at_msec = Time.get_ticks_msec() + int(_flush_wait_seconds * 1000.0)


## Whether [param error] is a failure the server answered, which counts against a
## batch's send budget and the wait. Not one refused for good, nor one nobody
## answered; a 401 or a bare 403 is about the key or the sign-in, and a 2xx that
## cannot be read is not the server's answer (a captive portal's page).
static func _counts_against_the_wait(error: FlockError) -> bool:
	return error != null and not error.is_permanently_refused() and error.status != 0 \
		and error.status != 401 and error.code != FlockError.INVALID_RESPONSE \
		and error.code != FlockError.FORBIDDEN


# ── Internals: lifecycle ─────────────────────────────────────────────────────

func _on_tick(delta: float) -> void:
	if _session_state == null:
		return
	var was_a_bounce := _session_state.is_bounce(_bounce_threshold())
	_session_state.advance(delta)
	# The marker is refreshed on the heartbeat, and here once, the moment the session
	# stops being a bounce: a crash before the first heartbeat is then not reported
	# as one.
	if was_a_bounce and not _session_state.is_bounce(_bounce_threshold()) and has_session() \
			and _termination != null:
		_termination.refresh(_session_state.to_summary())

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
		"pause_count": _session_state.pause_count,
	}
	if _session_state.has_fps_samples():
		properties["average_fps"] = _session_state.average_fps()
	record_event(EVENT_HEARTBEAT, properties, CATEGORY_SYSTEM)


func _on_flush_due() -> void:
	# Another copy of the game may have answered the consent question meanwhile.
	_read_consent_again()
	if not is_collecting() or _spool == null or _flush_in_flight:
		return
	if _spool.count() == 0 and not _start_failed and _lost_session_ends.is_empty():
		_flush_wait_seconds = 0.0
		_next_interval_flush_at_msec = 0
		return
	if Time.get_ticks_msec() < _next_interval_flush_at_msec:
		return
	# A start or a lost session's end the server turned away for a passing reason (a
	# 503, a 429) is tried again here, behind the same wait, so a game that never
	# leaves the foreground still gets its session and delivers the end.
	if _start_failed:
		_start_session_if_auto_start_would()
	_send_lost_session_ends_again()
	if _spool.count() > 0:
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
	# What was played so far: an OS that kills the game in the background leaves no
	# heartbeat to have recorded it.
	if has_session() and _termination != null:
		_termination.refresh(_session_state.to_summary())
	_paused_session = _session_state if has_session() else null
	if _paused_session != null:
		_events._raise(_events.session_paused)


func _on_resumed(away_seconds: float) -> void:
	if _termination != null:
		_termination.note_backgrounded(false)
	if _session_state == null:
		if _start_failed:
			_start_session_if_auto_start_would()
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
		_events._raise(_events.session_resumed)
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
## [b]Called from two places on purpose.[/b] The pump raises it from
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
## A close request or an Android back press reaches it only when the engine quits
## on it ([member SceneTree.auto_accept_quit], [member SceneTree.quit_on_go_back]):
## one the game declines leaves the session running.
##
## With [member FlockConfig.analytics_auto_end_on_quit] off, a quit ends nothing:
## this call leaves the session as it is, and only
## [method _shut_down_as_the_process_ends] clears a live session's marker, so the
## next launch does not report the quit as a crash. A crash before that is still
## reported. A re-initialize does not end it either, but the provider it builds
## finds the session's marker at start-up and ends it on the server, with no
## `session_end` event and an end time worked out from what the marker last
## recorded (at the last heartbeat or backgrounding); with
## [member FlockConfig.analytics_persist_session] off there is no marker, and the
## session stays open on the server.
func _shutdown() -> void:
	_shut_down(false)


## The client's own teardown: the one call that means the process is going.
func _shut_down_as_the_process_ends() -> void:
	_shut_down(true)


## Ends the live session with reason `restarted`, as [method _shutdown] ends it with
## `quit`, then stops this provider for good once [code]initialize()[/code] has
## replaced it. The new provider takes over this launch's spool from
## disk, so anything this one still sent would reach the server twice, or reach the
## previous backend. It stops a flush under way, sends nothing more, and stops
## hearing the lifecycle and the sign-in.
func _retire() -> void:
	if _retired:
		return
	_shut_down(false, FlockAnalyticsSession.REASON_RESTARTED)
	_retired = true
	if _pump != null:
		_pump.ticked.disconnect(_on_tick)
		_pump.heartbeat.disconnect(_on_heartbeat)
		_pump.flush_due.disconnect(_on_flush_due)
		_pump.paused.disconnect(_on_paused)
		_pump.resumed.disconnect(_on_resumed)
		_pump.quitting.disconnect(_shutdown)
		_pump.crashed.disconnect(_on_crashed)
	if _events != null:
		_events.signed_in.disconnect(_on_signed_in)
		_events.signed_out.disconnect(_on_signed_out)
		_events.sign_in_expired.disconnect(_on_signed_out)
		_events.offline_changed.disconnect(_on_offline_changed)


func _shut_down(process_ending: bool, reason: String = FlockAnalyticsSession.REASON_QUIT) -> void:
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
	if _session_state == null or not _session_state.mark_ended(reason):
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
	_record_event_for(EVENT_SESSION_END, _session_state.end_event_properties(_bounce_threshold()),
			CATEGORY_SESSION, _session_state.player_id)
	if _termination != null:
		_termination.mark_ended(summary, _now_iso())
	_events._raise(_events.session_ended, [FlockSessionSummary.from_dict(summary)])
	_session_state = null


## A crash leaves the marker armed on purpose, so the next launch reports the
## session. The only thing done here is a best-effort note of why it ended —
## nothing that could itself fail is attempted, because this runs on the way
## down and a handler that raises makes the crash worse than it already is.
func _on_crashed() -> void:
	if not is_collecting() or not has_session():
		return
	log_logic_error("The game crashed.", "", "", "engine reported NOTIFICATION_CRASH", {
		"session_id": _session_state.session_id,
		"duration_seconds": int(round(_session_state.duration_seconds)),
	})


## Sends again the failed end that is waiting in the marker, before the next
## session arms over it. An end still being sent is not in the map:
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
	# Replaced by a re-initialize: sending now would race the new provider, so it keeps it.
	if _retired:
		_keep_lost_session_end(session_id, body, _erasures, false)
		return
	if is_collecting():
		_send("end_session", body, {"session_id": session_id}, {}, false)


## Signing out ends the session, because it stops being that player's session.
##
## [b]Left running, it would attribute the next player's play to the previous
## one[/b] — the same cross-player hazard the write queue is scoped against, which
## is why signing out ends the session with reason `logout`. The
## end is delivered if it can be; if not, the marker keeps it for the next launch
## like any other undelivered end.
func _on_signed_out() -> void:
	if _session_state == null:
		return
	if not has_session():
		# A start still in flight: its reply must not make a session for nobody.
		_session_state = null
		return
	end_session(FlockAnalyticsSession.REASON_LOGOUT)


func _on_signed_in(_info) -> void:
	# Another copy of the game may have answered the consent question meanwhile.
	_read_consent_again()
	if not is_collecting():
		return
	if _spool != null:
		var tagged := _spool.attribute_orphans(_session.player_id())
		if tagged > 0:
			print("[Flock] analytics: attributed %d event(s) recorded before sign-in." % [tagged])
	if _session_state != null and _session_state.player_id != _session.player_id():
		# Another player signed in without a sign-out: the session was the last one's.
		_on_signed_out()
	if _config != null and _config.analytics_auto_start_session and not has_session():
		start_session()
	flush()


func _on_offline_changed(is_offline: bool) -> void:
	if is_offline:
		return
	# Another copy of the game may have answered the consent question meanwhile.
	_read_consent_again()
	if not is_collecting():
		return
	if _start_failed:
		_start_session_if_auto_start_would()
	_send_lost_session_ends_again()
	flush()


# ── Internals: startup recovery ──────────────────────────────────────────────

## Reports every session that launches which have ended never got to end — one
## per ended launch, oldest first.
##
## Called by [FlockClient] once, before anything arms a new marker. With
## collection off the sessions are dropped unreported: their markers already left
## the disk when they were taken over, so nothing is read again every launch.
func _report_lost_session() -> void:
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
	var duration_value: Variant = lost.get("duration_seconds")
	var duration := float(duration_value if duration_value != null else 0.0)
	var screens: Variant = lost.get("screens_viewed")
	var body := {
		"duration_seconds": int(round(duration)),
		"screens_viewed": int(screens if screens != null else 0),
		# However the session ended: a crashed session is a bounce exactly when the
		# same session ended in play would have been.
		"is_bounce": _bounce_threshold() > 0.0 and duration < _bounce_threshold(),
		"ended_at": _ended_at(lost),
	}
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
	# every heartbeat and backgrounding, so its duration is the session's age as of
	# the last moment the process was known to be running. Adding it to
	# `started_at` is that moment. An approximation, and named as one.
	var termination := {
		"previous_session_id": id,
		"classification": FlockTerminationTracker.classify(lost),
		"last_alive_at": _last_alive_at(lost),
		"session_number": int(lost.get("session_number", 0)),
	}
	# The version that ran the session, not this launch's: a crash is the build's
	# that crashed, not the one the player updated to. Left out when the marker does
	# not say, as one written before the version was kept does not.
	var version := FlockTerminationTracker.sdk_version_of(lost)
	if not version.is_empty():
		termination["sdk_version"] = version
	_record_event_for(EVENT_APP_TERMINATION, termination, CATEGORY_SESSION, str(lost.get("player_id", "")))
	_send_lost_session_end(id, body)


## Sends the end of a session an earlier launch left. Its marker is gone, so a
## failed send is kept and sent again when the server is reachable again and on the
## periodic send; never once the server refused it for good or the data was erased.
func _send_lost_session_end(session_id: String, body: Dictionary) -> void:
	var erasures_at_send := _erasures
	_when_done(_send("end_session", body, {"session_id": session_id}, {}, false),
		func(result: FlockResult) -> void:
			if not result.ok and not (result.error != null and result.error.is_permanently_refused()):
				_keep_lost_session_end(session_id, body, erasures_at_send, _counts_against_the_wait(result.error)))


## Keeps a lost session's end whose send failed, unless the data was erased since
## [param erasures_at_send]; one the server answered makes the next try wait longer.
## Once a re-initialize of the same game has taken this provider's ends over, it is
## the new provider's to keep.
func _keep_lost_session_end(session_id: String, body: Dictionary, erasures_at_send: int,
		answered: bool) -> void:
	if _erasures != erasures_at_send:
		return
	if _lost_session_ends_taken_by != null:
		_lost_session_ends_taken_by._keep_lost_session_end(session_id, body,
				_erasures_when_taken, answered)
		return
	_lost_session_ends[session_id] = body
	if answered:
		_wait_longer_before_the_next_send()


func _send_lost_session_ends_again() -> void:
	var waiting := _lost_session_ends
	_lost_session_ends = {}
	for session_id in waiting:
		_send_lost_session_end(session_id, waiting[session_id])


## Takes over the lost sessions' ends [param replaced] still waits to send, for the
## same game: their markers are gone, so the replaced provider held their only copy.
## One still on its way there is kept here if it fails.
func _take_lost_session_ends_from(replaced: FlockAnalyticsProvider) -> void:
	_lost_session_ends.merge(replaced._lost_session_ends)
	replaced._lost_session_ends = {}
	replaced._lost_session_ends_taken_by = self
	replaced._erasures_when_taken = _erasures


## When the session in [param marker] ended: the time its end recorded, or, for one
## that never ended (a crash), the last moment it was known to be alive. This
## launch's time only when the marker holds neither.
func _ended_at(marker: Dictionary) -> String:
	var ended := FlockTerminationTracker.ended_at_of(marker)
	if ended.is_empty():
		ended = _last_alive_at(marker)
	return ended if not ended.is_empty() else _now_iso()


# ── Internals: helpers ───────────────────────────────────────────────────────

## The failure every recording path gives when collection is off, said once so
## every one of them says it the same way.
func _collection_off(action: String) -> FlockRequest:
	# A provider kept from before a re-initialize gives the answer every other piece
	# of a replaced client gives.
	if _retired:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client(action))
	if _config != null and not _config.analytics_enabled:
		return FlockRequest._completed_with(FlockResult.failure(FlockError.make(
			FlockError.INVALID_ARGUMENT, "%s needs analytics, and FlockConfig.analytics_enabled is off." % [action]
			).with_fix("Turn FlockConfig.analytics_enabled on in the config Flock was initialized with.")))
	return FlockRequest._completed_with(FlockResult.failure(FlockError.make(
		FlockError.INVALID_ARGUMENT, "%s needs the player's consent, and they have not given it." % [action]
		).with_fix("Call Flock.analytics.grant_consent() once the player agrees.")))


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
## 2026-11-30). addons/flock/docs/diagnostics.md tells the game.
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
## session summary refreshed at every heartbeat and backgrounding, so `started_at`
## plus the duration recorded there IS the last observed moment. Answers the start time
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
