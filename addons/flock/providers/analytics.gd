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

## The heartbeat's event name up to 1.0. Since 1.1 the heartbeat records no event
## (it only keeps the crash marker current); a game may record this name itself.
const EVENT_HEARTBEAT := "sdk_heartbeat"

## Event name recorded by [method record_screen].
const EVENT_SCREEN_VIEW := "screen_view"

## Event name recorded when a session ends, on every path that ends one.
##
## [b]The session route carries four fields and this carries the rest.[/b] The
## end reason, the pause count, the frame-rate range and the session number are
## all accounted for during play and have nowhere on `SessionEndRequest` to go.
const EVENT_SESSION_END := "session_end"

## Message of the debug log entry (read on [b]Diagnostics[/b]) recorded on the launch
## AFTER a session that crashed or was ended by the OS: never after a clean quit.
##
## [b]The classification is the whole point.[/b] Without this the SDK computes
## whether the last run crashed or was reclaimed by the OS — and then has nowhere
## to put the answer, so a game ships with no crash rate.
const EVENT_APP_TERMINATION := "app_termination"

## Event names recorded once per launch: every start ([code]app_open[/code]), the
## first start of this game on the device, and the first start after the game's
## version (`application/config/version`) changed, carrying `previous_app_version`.
## Message of the debug log entry (read on [b]Diagnostics[/b]) sent once per build
## when the engine cannot report the game's errors on its own (before Godot 4.5).
const LOG_CAPTURE_LIMITED := "exception_capture_limited"

const EVENT_APP_OPEN := "app_open"
const EVENT_FIRST_LAUNCH := "first_launch"
const EVENT_APP_UPDATE := "app_update"

## Event name recorded when a payment in Google Play ends without being paid. A paid one is the server's to record.
const EVENT_STORE_PURCHASE := "store_purchase"

## Event names of the tracking plan's calls ([method record_level_start] and the rest).
const EVENT_LEVEL_START := "level_start"
const EVENT_LEVEL_COMPLETE := "level_complete"
const EVENT_LEVEL_FAIL := "level_fail"
const EVENT_CHECKPOINT := "checkpoint_start"
const EVENT_TUTORIAL_STEP := "tutorial_step"
const EVENT_SETTINGS_CHANGE := "settings_change"
const EVENT_MATCH_START := "match_start"
const EVENT_MATCH_COMPLETE := "match_complete"

## Results for [method record_match_complete]. The server takes any word, so a game
## may send its own; these are the ones dashboards group by.
const MATCH_RESULT_WIN := "win"
const MATCH_RESULT_LOSS := "loss"
const MATCH_RESULT_DRAW := "draw"

## Categories the auto-fired events are grouped under on the dashboard.
##
## [b]Fixed by the SDK, not by the game.[/b] An event a game did not ask for
## should be filterable away as a group, which a category is and a name prefix
## is not.
const CATEGORY_SYSTEM := "system"
const CATEGORY_SESSION := "session"
const CATEGORY_SCREEN := "screen"
const CATEGORY_APP := "app"
const CATEGORY_STORE := "store"
const CATEGORY_GAMEPLAY := "gameplay"
const CATEGORY_UI := "ui"
## Kept so code written for 1.0 still compiles; `screen_view` is now sent under [constant CATEGORY_SCREEN].
const CATEGORY_NAVIGATION := "screen"

## Names [method record_event] refuses, because the SDK or the server records them
## itself: a game's own event under one of them would be counted as the SDK's.
## Exact letter case. Refused even with
## [member FlockConfig.analytics_send_default_events] off.
const RESERVED_EVENT_NAMES: Array[String] = [
	"session_started", EVENT_SESSION_END, EVENT_APP_OPEN, EVENT_FIRST_LAUNCH, EVENT_APP_UPDATE,
	EVENT_STORE_PURCHASE, EVENT_SCREEN_VIEW,
	"performance_window", "level_loaded",
]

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
## Session id -> the end of a session of this launch whose first answer has not come and
## which waits in the marker, not yet among the lost ones below.
var _ends_on_their_way: Dictionary = {}
## Counts `clear_local_data()` and withdrawals: an end sent before one is never
## sent again after it.
var _erasures: int = 0
## Given as its caller to every request but a transaction the game records itself
## (consent does not gate those), and cancelled by the same two: a request still waiting for a retry or a
## connection then is never sent.
var _sending: FlockRequest = FlockRequest.new()
## Session id -> the end of a session already over that the server has not taken or
## refused: an earlier launch's, or one of this launch's that the marker no longer
## holds. Kept on disk too, so a launch that cannot send one leaves
## it to the next. Sent one at a time, when the server is reachable again and on the
## periodic send.
var _lost_session_ends: Dictionary = {}
## Whether one of the ends above is being sent now; the next waits for its answer.
var _lost_session_end_on_its_way: bool = false
## The provider a re-initialize of the same game made, which took over the ends
## above, and its erasure count then: the answer to one still on its way is its.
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
# The `flock_` parameters that do not change during a launch, worked out once.
var _device_parameters: Dictionary = {}
# Whether app_open, first_launch and app_update were recorded for this launch.
var _launch_events_recorded: bool = false
# Whether the device had played this game before this launch: read when the
# provider is made, since granting consent or starting a session saves the very
# facts that mark it.
var _played_before_this_launch: bool = false
# When this provider started: what was recorded before it is what an earlier
# launch, or the provider a re-initialize replaced, left unsent.
var _launch_started_at: String = _now_iso()
# Hears the game's script and engine errors (Godot 4.5+), with
# FlockConfig.analytics_capture_exceptions on; null otherwise.
var _exception_capture: FlockExceptionCapture = null

## Whether `exception_capture_limited` waits to be sent: capture was asked for and the
## engine cannot give it.
var _capture_notice_pending: bool = false
# The performance window being measured, and when the last tick ran (0: none yet).
var _performance: FlockPerformanceWindow = null
var _last_tick_usec: int = 0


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

	if _config != null and _config.analytics_enabled and _config.analytics_capture_exceptions:
		_exception_capture = FlockExceptionCapture.new(_config.analytics_exception_repeat_window_seconds)
		if not _exception_capture.start():
			print("[Flock] analytics: reporting the game's errors on its own needs Godot 4.5 or later; "
				+ "on this version only Flock.analytics.log_exception() reports them.")
			_exception_capture = null
			# Said on the dashboard too, where an exported game's console is never read.
			_capture_notice_pending = true

	if _events != null:
		_events.signed_in.connect(_on_signed_in)
		_events.signed_out.connect(_on_signed_out)
		# An expired sign-in ends it the same way.
		_events.sign_in_expired.connect(_on_signed_out)
		_events.offline_changed.connect(_on_offline_changed)

	_played_before_this_launch = has_consent_answer()
	if _cache != null and _cache.is_enabled() and _spool != null and not _state_scope().is_empty():
		_played_before_this_launch = (_played_before_this_launch
				or _cache.store().has(_state_scope(), FlockAnalyticsState.SESSION_NUMBER_KEY))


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
	_forget_the_errors_heard()
	_events._raise(_events.consent_changed, [true])
	# Skipped at start-up while consent was missing.
	_record_launch_events()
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
	_forget_the_sessions()
	if _termination != null:
		_termination.disarm()
	_events._raise(_events.consent_changed, [false])


## What was heard without consent, or before an erase, is never reported.
func _forget_the_errors_heard() -> void:
	if _exception_capture != null:
		_exception_capture.forget_what_was_heard()


## Drops the live session, every end that waits, on disk too, and what was heard and
## measured but not recorded yet, and stops the retries of what was already being sent.
func _forget_the_sessions() -> void:
	_forget_the_errors_heard()
	_performance = null
	# The next frame measured starts after this, not at the last tick.
	_last_tick_usec = 0
	_session_state = null
	_unsent_ends.clear()
	_ends_on_their_way.clear()
	_lost_session_ends.clear()
	_save_lost_session_ends()
	_erasures += 1
	_sending.cancel()
	_sending = FlockRequest.new()


static func _consent_withdrawn_or_data_erased() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.CANCELLED,
		"The session's end was not sent, or not sent again: the player withdrew consent, or their local analytics data was erased."
		).with_fix("Nothing needs fixing."))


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
		_forget_the_errors_heard()
		_events._raise(_events.consent_changed, [true])
		_record_launch_events()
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
		"sdk_version": FlockVersion.SDK_VERSION,
	}
	var pending := _pending_records()
	if not pending.is_empty():
		body["pending"] = pending
	if _config != null and not _config.game_version_id.is_empty():
		body["game_version_id"] = _config.game_version_id

	var out := FlockRequest.new()
	_when_done(_send("start_session", body, {}, {}, false, 0, _sending), func(result: FlockResult) -> void:
		if _session_state != starting:
			# Dropped while the request was in flight. Adopting the id would resurrect a
			# session something has deliberately ended, or overwrite a newer one; the
			# server keeps that one open, as it does any abandoned session.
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
			# makes the next try wait longer, as a failed send of events does, and so do
			# an answer that cannot be read and one that never came in time, either of
			# which may have opened a session all the same.
			_start_failed = not (result.error != null and result.error.is_permanently_refused())
			if _counts_against_the_wait(result.error) or (result.error != null
					and result.error.code in [FlockError.INVALID_RESPONSE, FlockError.TIMEOUT]):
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
func end_session(reason: String = FlockAnalyticsSession.REASON_ENDED_BY_THE_GAME) -> FlockRequest:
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
	_record_default_event(EVENT_SESSION_END, state.end_event_properties(_bounce_threshold()),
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
		_ends_on_their_way[state.session_id] = body

	var out := FlockRequest.new()
	var erasures_at_send := _erasures
	var sending := _sending
	_when_done(_send("end_session", body, {"session_id": state.session_id}, {}, false, 0, sending),
		func(answer: FlockResult) -> void:
			var result := _as_servers_answer(answer)
			# One Flock ended while it was on its way keeps its own reason: the server may have taken it.
			if sending.was_cancelled() and result.error_code() == FlockError.CANCELLED and not result.error.outcome_unknown:
				result = _consent_withdrawn_or_data_erased()
			var in_marker_only := _ends_on_their_way.erase(state.session_id)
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
					elif in_marker_only:
						_send_end_again(state.session_id, body)
					else:
						_send_lost_session_ends()
				out._complete(result)
				return
			# Only this session's marker: a session started since has armed its own.
			if _termination != null:
				_termination.disarm_for_session(state.session_id)
			if _lost_session_ends.erase(state.session_id):
				_save_lost_session_ends()
			out._complete(FlockResult.success(FlockAnalyticsAck.from_wire(result.value))))
	return out


## Records a screen visit against the live session.
##
## Local only. Counts toward the session's screen total and records a
## `screen_view` event.
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_screen(screen_name: String) -> void:
	if not is_collecting():
		return
	if screen_name.strip_edges().is_empty():
		push_warning("[Flock] analytics: record_screen() needs a screen name; nothing was recorded.")
		return
	if _session_state != null:
		_session_state.record_screen(screen_name)
	_record_default_event(EVENT_SCREEN_VIEW, {"screen_name": screen_name}, CATEGORY_SCREEN,
			_session.player_id() if _session != null else "")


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
## server cannot store it and would fail every event sent with it. So is a name in
## [constant RESERVED_EVENT_NAMES], which the SDK or the server records itself.
##
## Every event carries the `flock_` parameters (see [method _default_parameters]);
## a key the game sets itself wins. [param properties] is copied, never changed.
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
	if RESERVED_EVENT_NAMES.has(event_name):
		push_warning(("[Flock] analytics: event '%s' not recorded: the SDK or the server records it itself. "
			+ "Give the game's own event another name.") % [event_name])
		return false
	return _record_event_for(event_name, properties, event_category,
			_session.player_id() if _session != null else "")


## Keeps one of the SDK's own events, unless
## [member FlockConfig.analytics_send_default_events] is off.
func _record_default_event(event_name: String, properties: Dictionary, event_category: String,
		player_id: String, parameters: Dictionary = {}, session_id: String = "", at: String = "") -> bool:
	if _config != null and not _config.analytics_send_default_events:
		return false
	return _record_event_for(event_name, properties, event_category, player_id, parameters, session_id, at)


## Keeps one event on disk for [param player_id], with the `flock_` parameters;
## [param parameters] replaces some of them (a recovered session's are the versions
## its own launch ran). Credited to [param session_id], or to the live session.
func _record_event_for(event_name: String, properties: Dictionary, event_category: String,
		player_id: String, parameters: Dictionary = {}, session_id: String = "", at: String = "") -> bool:
	if not is_collecting() or event_name.is_empty():
		return false
	var with_parameters := properties.duplicate()
	var defaults := _default_parameters()
	defaults.merge(parameters, true)
	with_parameters.merge(defaults)
	var body := {
		"player_id": player_id,
		"event_name": event_name,
		"timestamp": at if not at.is_empty() else _now_iso(),
		# Godot parses every JSON number as a float, so an authored `{"level": 3}`
		# would otherwise reach the server as 3.0 and change the column's type.
		"properties": FlockProviderBase._normalize(with_parameters),
	}
	if not event_category.is_empty():
		body["event_category"] = event_category
	if not session_id.is_empty():
		body["session_id"] = session_id
	elif has_session():
		body["session_id"] = current_session_id()
	return _spool.add(FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, body))


# ── Tracking plan events ─────────────────────────────────────────────────────
#
# The events a game's tracking plan suggests, under the names and properties its
# dashboards read. Every argument is optional: one left null is not sent (0 and ""
# are values). [param extra_properties] is copied, never changed, and a named
# argument wins over the same key in it. Each is a [method record_event]: the same
# consent, queue and `flock_` parameters, and it answers whether the event reached
# disk. [member FlockConfig.analytics_send_default_events] does not turn them off.

## A level started. [param level] an [int], [param difficulty] a [String].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_level_start(level: Variant = null, difficulty: Variant = null,
		extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_LEVEL_START, CATEGORY_GAMEPLAY, extra_properties,
			{"level": level, "difficulty": difficulty})


## A level completed. Each argument an [int].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_level_complete(level: Variant = null, score: Variant = null,
		duration_seconds: Variant = null, stars: Variant = null, extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_LEVEL_COMPLETE, CATEGORY_GAMEPLAY, extra_properties,
			{"level": level, "score": score, "duration_seconds": duration_seconds, "stars": stars})


## A level failed. [param level] and [param duration_seconds] an [int], [param reason] a [String].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_level_fail(level: Variant = null, reason: Variant = null,
		duration_seconds: Variant = null, extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_LEVEL_FAIL, CATEGORY_GAMEPLAY, extra_properties,
			{"level": level, "reason": reason, "duration_seconds": duration_seconds})


## A checkpoint reached, sent as `checkpoint_start`. [param level] an [int], [param checkpoint] a [String].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_checkpoint(level: Variant = null, checkpoint: Variant = null,
		extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_CHECKPOINT, CATEGORY_GAMEPLAY, extra_properties,
			{"level": level, "checkpoint": checkpoint})


## A tutorial step done. [param step] an [int], [param step_name] a [String].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_tutorial_step(step: Variant = null, step_name: Variant = null,
		extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_TUTORIAL_STEP, CATEGORY_UI, extra_properties,
			{"step": step, "step_name": step_name})


## A setting changed. Both a [String].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_settings_change(setting: Variant = null, value: Variant = null,
		extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_SETTINGS_CHANGE, CATEGORY_UI, extra_properties,
			{"setting": setting, "value": value})


## A match started. [param mode] and [param map] a [String], [param team_size] an [int].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_match_start(mode: Variant = null, map: Variant = null, team_size: Variant = null,
		extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_MATCH_START, CATEGORY_GAMEPLAY, extra_properties,
			{"mode": mode, "map": map, "team_size": team_size})


## A match finished. [param mode] and [param result] a [String] ([constant MATCH_RESULT_WIN],
## [constant MATCH_RESULT_LOSS], [constant MATCH_RESULT_DRAW] or the game's own word);
## [param score], [param duration_seconds] and [param kills] an [int].
## [b]Surface:[/b] analytics — read on [b]Dashboards -> Game Metrics[/b].
func record_match_complete(mode: Variant = null, result: Variant = null, score: Variant = null,
		duration_seconds: Variant = null, kills: Variant = null, extra_properties: Dictionary = {}) -> bool:
	return _record_plan_event(EVENT_MATCH_COMPLETE, CATEGORY_GAMEPLAY, extra_properties,
			{"mode": mode, "result": result, "score": score, "duration_seconds": duration_seconds, "kills": kills})


func _record_plan_event(event_name: String, event_category: String, extra_properties: Dictionary,
		named: Dictionary) -> bool:
	var properties := extra_properties.duplicate()
	for key in named:
		if named[key] != null:
			properties[key] = named[key]
	return _record_event_for(event_name, properties, event_category,
			_session.player_id() if _session != null else "")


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
	return _record_exception(message, error_message, error_code, error_data, extra_data, stack_trace, true)


## [param trace_from_here] false for an error caught elsewhere (the engine's), whose
## trace this call site would only misdescribe.
func _record_exception(message: String, error_message: String, error_code: String,
		error_data: Dictionary, extra_data: Dictionary, stack_trace: String, trace_from_here: bool) -> bool:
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
	elif trace_from_here and not _spool.is_full():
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
##
## Sent again only after a 429, which the server answers before recording anything. After
## any other failure it may be recorded already, and a second send would count it twice.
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
## [param waits_for_consent] is for the records the shop makes by itself: a withdrawal or an erase stops them.
func _record_transaction_for(player_id: String, session_id: String, amount: float,
		currency_code: String, details: Dictionary, waits_for_consent: bool = false) -> FlockRequest:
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
	_when_done(_send("record_transaction", body, {}, {}, false, 0, _sending if waits_for_consent else out), func(result: FlockResult) -> void:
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


## Deletes everything held locally: the waiting events, the unsent session ends and the crash
## marker of every game this install has run, and the live session. Does not touch consent, which is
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
	_forget_the_sessions()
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

	_when_done(_send(endpoint, {"events": bodies}, {}, {}, false, 0, _sending), func(answer: FlockResult) -> void:
		var result := _as_servers_answer(answer)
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

		var answered := _counts_against_the_wait(error)
		# A refused version makes the next send wait longer, but spends no try (a refused key is a 401: neither).
		var counts := answered and not error._is_about_the_games_key_or_version()
		if counts:
			_spool.count_failed_send(batch)
		var exhausted := counts and batch[0].attempts >= _MAX_SEND_ATTEMPTS

		if not refused and not exhausted:
			# Kept, and the drain stops, so the order the events happened in survives.
			_send_stopped_on_an_answer = answered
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


## [param result] when it is the server's own answer, `{"ok": true, ...}`; otherwise, for
## a success, an unreadable-response failure. A 2xx with an empty body (a proxy or a
## captive portal answering for the server) says nothing about whether anything arrived,
## so what it answered for is kept and sent again rather than removed.
static func _as_servers_answer(result: FlockResult) -> FlockResult:
	if not result.ok or (result.value is Dictionary and (result.value as Dictionary).get("ok") == true):
		return result
	return FlockResult.fail(FlockError.INVALID_RESPONSE,
		"The server's answer was empty or not the one it sends, so whether it took this is unknown; it is kept and sent again.")


## Whether [param error] is a failure the server answered, which makes the next send
## wait longer. Not one refused for good, nor one nobody answered; a 401 or a bare
## 403 is about the key or the sign-in, and a 2xx that cannot be read is not the
## server's answer (a captive portal's page).
static func _counts_against_the_wait(error: FlockError) -> bool:
	return error != null and not error.is_permanently_refused() and error.status != 0 \
		and error.status != 401 and error.code != FlockError.INVALID_RESPONSE \
		and error.code != FlockError.FORBIDDEN


# ── Internals: lifecycle ─────────────────────────────────────────────────────

func _on_tick(delta: float) -> void:
	_report_captured_errors(false)
	if _capture_notice_pending and is_collecting():
		_send_capture_notice()
	_measure_performance()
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


## Records the errors [FlockExceptionCapture] heard since the last tick as exception
## log entries, and how many it held back past its per-launch limit. With
## [param quitting], every repeat it was still counting is reported now.
func _report_captured_errors(quitting: bool) -> void:
	if _exception_capture == null:
		return
	var now := Time.get_ticks_msec() / 1000.0
	for report in _exception_capture.take_reports(now, quitting):
		if _session_state != null:
			_session_state.unhandled_exception_count += int(report["extra_data"].get("repeat_count", 1))
		_record_exception(str(report["message"]), str(report["error_message"]), "", {},
				report["extra_data"], str(report["stack_trace"]), false)
	var held_back := _exception_capture.take_held_back_count(now, quitting)
	if held_back > 0:
		log_debug("exception_reports_held_back", {"held_back_count": held_back,
			"most_different_faults_per_launch": FlockExceptionCapture.MOST_DIFFERENT_FAULTS_PER_LAUNCH})


## Counts this frame toward the performance window, with
## [member FlockConfig.analytics_track_performance] on, and records `level_loaded`
## and each finished `performance_window`.
##
## [b]The frame time is the real time since the last tick[/b], not the engine's
## delta: that one is smoothed when the project asks for it and capped by the
## physics settings, which would hide the very hitch being measured.
func _measure_performance() -> void:
	if _config == null or not _config.analytics_track_performance or not is_collecting():
		_last_tick_usec = 0
		return
	var now := Time.get_ticks_usec()
	var since := _last_tick_usec
	_last_tick_usec = now
	var tree := Engine.get_main_loop() as SceneTree
	if since == 0 or tree == null:
		return
	if _performance == null:
		_performance = FlockPerformanceWindow.new()
	var player := _session.player_id() if _session != null else ""
	var loaded := _performance.add_frame((now - since) / 1000.0, tree.current_scene)
	if not loaded.is_empty():
		_record_event_for(FlockPerformanceWindow.LEVEL_LOADED_EVENT, loaded, FlockPerformanceWindow.CATEGORY, player)
	if _performance.has_finished_window():
		_performance.hitch_threshold_ms = _config.analytics_hitch_frame_time_ms
		_record_event_for(FlockPerformanceWindow.PERFORMANCE_WINDOW_EVENT, _performance.take_finished_window(
				int(Performance.get_monitor(Performance.MEMORY_STATIC)), OS.get_static_memory_peak_usage()),
				FlockPerformanceWindow.CATEGORY, player)


## Sends `exception_capture_limited` once per build: the engine version, the game's
## and the SDK's. Again only once that build changes, and while nothing is
## collected it waits, as the entry would be dropped and then counted as sent.
## Without the offline cache nothing remembers it, so every launch sends it.
func _send_capture_notice() -> void:
	_capture_notice_pending = false
	var build := "%s|%s|%s" % [Engine.get_version_info().get("string", ""),
			ProjectSettings.get_setting("application/config/version", ""), FlockVersion.SDK_VERSION]
	if _cache != null and _cache.is_enabled() and not _state_scope().is_empty():
		var hit := _cache.store().read(_state_scope(), FlockAnalyticsState.CAPTURE_NOTICE_KEY)
		if hit.found and typeof(hit.data) == TYPE_DICTIONARY and str((hit.data as Dictionary).get("build", "")) == build:
			return
	if not _log_capture_notice():
		_capture_notice_pending = true
		return
	if _cache != null and _cache.is_enabled() and not _state_scope().is_empty():
		_cache.store().write(_state_scope(), FlockAnalyticsState.CAPTURE_NOTICE_KEY, {"build": build})


## What this build reports by itself: script and engine errors are out of reach; a
## crash is still noticed and reported on the next launch.
func _log_capture_notice() -> bool:
	return log_debug(LOG_CAPTURE_LIMITED, {
		"engine_version": str(Engine.get_version_info().get("string", "")),
		"script_errors": "false",
		"engine_errors": "false",
		"crashes": "true",
	})


## The heartbeat: brings the crash marker up to date, so a crash loses at most one
## interval of play. It records no event.
##
## [b]No request is issued here.[/b] Everything this does is memory or disk, and
## draining is [signal FlockLifecyclePump.flush_due]'s job. The claim worth
## keeping falsifiable is that an idle game with an empty spool makes no network
## call at all on a heartbeat.
func _on_heartbeat() -> void:
	if _termination == null:
		return
	if is_collecting() and has_session():
		_termination.refresh(_session_state.to_summary())
	else:
		_termination.refresh_launch()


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
	_send_lost_session_ends()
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
	# The first frame back carries the time away: not a frame anyone played.
	if _performance != null:
		_performance.note_resumed()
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
	# Everything heard so far is recorded, then the listener goes: the engine would
	# otherwise keep calling it for a provider that has ended.
	_report_captured_errors(true)
	# Only the process's own end is a quit: a close request the game declines is not.
	if process_ending and _termination != null:
		_termination.note_quit()
	if _exception_capture != null:
		_exception_capture.stop()
		_exception_capture = null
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
	_record_default_event(EVENT_SESSION_END, _session_state.end_event_properties(_bounce_threshold()),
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
	# The error that led to the crash is still waiting for a tick that will not come.
	_report_captured_errors(true)
	if not is_collecting() or not has_session():
		return
	log_logic_error("The game crashed.", "", "", "engine reported NOTIFICATION_CRASH", {
		"session_id": _session_state.session_id,
		"duration_seconds": int(round(_session_state.duration_seconds)),
	})


## Sends again the failed end that is waiting in the marker, before the next
## session arms over it. An end still being sent is kept, not sent again here: its
## own answer does that if it fails, and the next launch does if that answer never comes.
func _send_waiting_end_before_it_is_overwritten() -> void:
	for session_id in _unsent_ends.keys():
		if _termination.holds(session_id):
			_send_end_again(session_id, _unsent_ends[session_id])
	_unsent_ends.clear()
	for session_id in _ends_on_their_way.keys():
		if _termination.holds(session_id):
			_keep_lost_session_end(session_id, _ends_on_their_way[session_id])
			_ends_on_their_way.erase(session_id)


## The same end request again, with the time the session really ended.
func _send_end_again(session_id: String, body: Dictionary) -> void:
	_unsent_ends.erase(session_id)
	_keep_lost_session_end(session_id, body)
	_send_lost_session_ends()


## Signing out ends the session, because it stops being that player's session.
##
## [b]Left running, it would attribute the next player's play to the previous
## one[/b] — the same cross-player hazard the write queue is scoped against, which
## is why signing out ends the session with reason `sign_out`. The
## end is delivered if it can be; if not, the marker keeps it for the next launch
## like any other undelivered end.
func _on_signed_out() -> void:
	_end_the_players_session(FlockAnalyticsSession.REASON_SIGN_OUT)


func _end_the_players_session(reason: String) -> void:
	if _session_state == null:
		return
	if not has_session():
		# A start still in flight: its reply must not make a session for nobody.
		_session_state = null
		return
	end_session(reason)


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
		_end_the_players_session(FlockAnalyticsSession.REASON_PLAYER_CHANGED)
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
	_send_lost_session_ends()
	flush()


# ── Internals: startup recovery ──────────────────────────────────────────────

## Records `app_open` once per launch, and `first_launch` or `app_update` when they
## apply. Called by [FlockClient] at start-up, and again when consent arrives later
## in the launch; does nothing once done, without consent or with
## [member FlockConfig.analytics_send_default_events] off.
##
## `first_launch` and the last version are remembered per game; with nowhere to
## remember them (the cache off) neither is recorded, rather than every launch
## counting as a first. A device that already played this game before it was
## remembered (a session number or a consent answer saved before this launch) is
## not a first launch.
func _record_launch_events() -> void:
	if (_launch_events_recorded or not is_collecting()
			or (_config != null and not _config.analytics_send_default_events)):
		return
	_launch_events_recorded = true
	var player := _session.player_id() if _session != null else ""
	_record_default_event(EVENT_APP_OPEN, {}, CATEGORY_APP, player)
	if _cache == null or not _cache.is_enabled() or _spool == null or _state_scope().is_empty():
		return
	var store := _cache.store()
	var hit := store.read(_state_scope(), FlockAnalyticsState.LAUNCH_FACTS_KEY)
	var facts: Dictionary = hit.data.duplicate() if hit.found and typeof(hit.data) == TYPE_DICTIONARY else {}
	if not bool(facts.get("first_launch_recorded", false)):
		if _played_before_this_launch or _record_default_event(EVENT_FIRST_LAUNCH, {}, CATEGORY_APP, player):
			facts["first_launch_recorded"] = true
	var app_version := str(device_parameters().get("flock_app_version", ""))
	var previous := str(facts.get("last_app_version", ""))
	if (previous.is_empty() or previous == app_version or app_version.is_empty()
			or _record_default_event(EVENT_APP_UPDATE, {"previous_app_version": previous}, CATEGORY_APP, player)):
		if not app_version.is_empty():
			facts["last_app_version"] = app_version
	store.write(_state_scope(), FlockAnalyticsState.LAUNCH_FACTS_KEY, facts)


## Reports every session that launches which have ended never got to end — one
## per ended launch, oldest first.
##
## Called by [FlockClient] once, before anything arms a new marker. With
## collection off the sessions are dropped unreported: their markers already left
## the disk when they were taken over, so nothing is read again every launch.
func _report_lost_session() -> void:
	if not is_collecting():
		_lost_session_ends.clear()
	if _termination == null:
		return
	if is_collecting():
		_lost_session_ends.merge(_termination.unsent_session_ends())
	while true:
		var lost := _termination.take_unreported()
		if lost.is_empty():
			break
		if is_collecting():
			_report_one_lost_session(lost)
	_save_lost_session_ends()
	_send_lost_session_ends()
	# This launch's own marker, from now until it quits.
	if _config != null and _config.analytics_enabled:
		_termination.begin_launch()


func _report_one_lost_session(lost: Dictionary) -> void:
	var id := str(lost.get("session_id", ""))
	if id.is_empty():
		# A launch that died with no session running: only the death is reported.
		if FlockTerminationTracker.launch_died(lost):
			log_debug(EVENT_APP_TERMINATION, _termination_details(lost, ""))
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
	# [b]The classification is reported, not merely printed[/b], as a debug log entry
	# under Diagnostics, for a crash or an OS kill only: a clean quit is no fault.
	# The PATCH below is byte-identical in all three cases; only this carries the
	# difference.
	#
	# `last_alive_at` is DERIVED rather than stored: the marker is refreshed on
	# every heartbeat and backgrounding, so its duration is the session's age as of
	# the last moment the process was known to be running. Adding it to
	# `started_at` is that moment. An approximation, and named as one.
	var version := FlockTerminationTracker.sdk_version_of(lost)
	var player := str(lost.get("player_id", ""))
	# The parameters of the launch that ran the session, not this one's.
	var parameters := {"flock_session_number": int(lost.get("session_number", 1))}
	if not version.is_empty():
		parameters["flock_sdk_version"] = version
	var app_version := FlockTerminationTracker.app_version_of(lost)
	if not app_version.is_empty():
		parameters["flock_app_version"] = app_version
	# The launch died, whether or not its session had ended first.
	if FlockTerminationTracker.launch_died(lost):
		log_debug(EVENT_APP_TERMINATION, _termination_details(lost, id))
	# A session that ended in play recorded its session_end then; one the process
	# never got to end records it here, so every session has exactly one.
	if not FlockTerminationTracker.ended_cleanly(lost):
		_record_default_event(EVENT_SESSION_END, FlockAnalyticsSession.end_event_properties_of(
				lost, FlockAnalyticsSession.REASON_UNEXPECTED_EXIT, _bounce_threshold()),
				CATEGORY_SESSION, player, parameters, id, str(body["ended_at"]))
	_lost_session_ends[id] = body


## The `extra_data` of the `app_termination` entry for [param lost]; without
## `previous_session_id` when no session was running. The versions are the ones
## that ran it, not this launch's (a crash is the build's that crashed), and are
## left out when the marker does not say.
func _termination_details(lost: Dictionary, session_id: String) -> Dictionary:
	var details := {
		"classification": FlockTerminationTracker.classify(lost),
		"unhandled_exception_count": int(lost.get("unhandled_exception_count", 0)),
	}
	if not session_id.is_empty():
		details["previous_session_id"] = session_id
	var alive_at := _last_alive_at(lost)
	if not alive_at.is_empty():
		details["last_alive_at"] = alive_at
	var version := FlockTerminationTracker.sdk_version_of(lost)
	if not version.is_empty():
		details["sdk_version"] = version
	var app_version := FlockTerminationTracker.app_version_of(lost)
	if not app_version.is_empty():
		details["app_version"] = app_version
	return details


## Sends one end that waits, then the next once the server has answered for it.
## Stops at a failure that may pass, so one that lasts is met with one request at a
## time; the end stays, on disk too, until the server takes it or refuses it for good.
func _send_lost_session_ends() -> void:
	if _lost_session_end_on_its_way or _lost_session_ends.is_empty() or not is_collecting():
		return
	var session_id: String = _lost_session_ends.keys()[0]
	_lost_session_end_on_its_way = true
	_when_done(_send("end_session", _lost_session_ends[session_id], {"session_id": session_id}, {}, false, 0, _sending),
		func(answer: FlockResult) -> void: _on_lost_session_end_answered(session_id, _as_servers_answer(answer)))


func _on_lost_session_end_answered(session_id: String, result: FlockResult) -> void:
	if _lost_session_ends_taken_by != null:
		_lost_session_ends_taken_by._on_lost_session_end_answered(session_id, result)
		return
	_lost_session_end_on_its_way = false
	if result.ok or result.error.is_permanently_refused():
		_lost_session_ends.erase(session_id)
		_save_lost_session_ends()
		_send_lost_session_ends()
		return
	if not _lost_session_ends.has(session_id):
		# Erased meanwhile: its answer says nothing about the ends kept since.
		_send_lost_session_ends()
		return
	# Last in line now, so in this launch an end the server never settles holds back no other.
	var body: Dictionary = _lost_session_ends[session_id]
	_lost_session_ends.erase(session_id)
	_lost_session_ends[session_id] = body
	if _counts_against_the_wait(result.error):
		_wait_longer_before_the_next_send()


## Keeps a session's end for a later send. Once a re-initialize of the same game has
## taken this provider's ends over, it is the new provider's to keep, unless the data
## was erased since.
func _keep_lost_session_end(session_id: String, body: Dictionary) -> void:
	if _lost_session_ends_taken_by != null:
		if _lost_session_ends_taken_by._erasures == _erasures_when_taken:
			_lost_session_ends_taken_by._keep_lost_session_end(session_id, body)
	elif is_collecting():
		_lost_session_ends[session_id] = body
		_save_lost_session_ends()


## Not once replaced: this launch's folder is then a later launch's to read.
func _save_lost_session_ends() -> void:
	if _termination != null and not _retired:
		_termination.save_unsent_session_ends(_lost_session_ends)


## Takes over the ends [param replaced] still waits to send, for the same game, the one
## on its way included: its answer comes here.
func _take_lost_session_ends_from(replaced: FlockAnalyticsProvider) -> void:
	_lost_session_ends.merge(replaced._lost_session_ends)
	_lost_session_end_on_its_way = replaced._lost_session_end_on_its_way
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
		return FlockTerminationTracker.alive_at_of(marker)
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


## What this device still holds from before this launch and has not delivered, for
## the server's tracking health check: events, log entries and session ends, and when
## the oldest was recorded. Empty when nothing waits, so the start leaves it out.
## This launch's own new events and log entries are not counted: they are not late.
func _pending_records() -> Dictionary:
	var none := {"events": 0, "log_events": 0, "oldest_at": ""}
	var out := _spool.waiting_from_before(_launch_started_at) if _spool != null else none
	out["session_ends"] = _unsent_ends.size() + _lost_session_ends.size()
	if out["events"] + out["log_events"] + out["session_ends"] == 0:
		return {}
	if out["oldest_at"].is_empty():
		out.erase("oldest_at")
	return out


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


## The `flock_` parameters every event carries, so every chart can be broken down
## by platform, device, version and language without the game sending them.
##
## The values are the vocabulary every Flock client uses, not the engine's own
## words: `flock_platform` in lower case (`windows`, `macos`, `linux`, `android`,
## `ios`, `web`) and `flock_language` as a language tag (`en-US`), so one dashboard
## groups every game's players the same way. A value the device does not know is
## left out, never sent empty. `flock_session_number` only while a session runs.
func _default_parameters() -> Dictionary:
	if _device_parameters.is_empty():
		_device_parameters = device_parameters()
	var out := _device_parameters.duplicate()
	if _session_state != null:
		out["flock_session_number"] = _session_state.session_number
	return out


## The parameters that do not change during a launch. Static, so a test reads what
## this device reports.
static func device_parameters() -> Dictionary:
	var out := {
		"flock_platform": OS.get_name().to_lower(),
		"flock_os": ("%s %s" % [OS.get_distribution_name(), OS.get_version()]).strip_edges(),
		"flock_sdk_version": FlockVersion.SDK_VERSION,
		"flock_language": OS.get_locale().replace("_", "-"),
	}
	var model := OS.get_model_name()
	# What desktop platforms answer when they cannot say: not a model.
	if model != "GenericDevice":
		out["flock_device_model"] = model
	var app_version := str(ProjectSettings.get_setting("application/config/version", ""))
	if not app_version.is_empty():
		out["flock_app_version"] = app_version
	for key in out.keys():
		if str(out[key]).is_empty():
			out.erase(key)
	return out


static func _device_type() -> String:
	if OS.has_feature("mobile"):
		return "Mobile"
	if OS.has_feature("web"):
		return "Web"
	return "Desktop"


static func _now_iso() -> String:
	return Time.get_datetime_string_from_system(true, true)
