class_name FlockLiveUpdates
extends Node

## How the SDK hears that a party, a search or a session changed on the server:
## one call to `GET /v1/live/updates` that the server holds until something
## changes, sent again as soon as it answers. [b]For the SDK's own use[/b] — the
## party, session and search objects listen here and raise their own signals.
##
## [b]One loop for all three, and only while someone listens.[/b] A listener is
## added by whatever holds a party, a search or a session, and removed when it
## lets go; with none left nothing is sent. A listener whose object is gone (one
## the game let go of without leaving) is dropped before the next hold.
##
## [b]Its own [HTTPRequest], not the shared transport.[/b] A held call would take
## one of the transport's slots for 20 seconds, be retried, time out at the game's
## request timeout (as low as 1 second) and mark the game offline when it did.
## Here it waits [constant WAIT_SECONDS] with a timeout above that, is never
## retried by the transport, and a hold that ends without news is normal: it never
## marks the game offline. A new [HTTPRequest] per hold, freed when it answers or
## is stopped, so an answer can never land on a later hold.
##
## [b]What an answer says.[/b] Each update names what changed, never what it now
## looks like, so a listener reads it again through its own route. `resync: true`
## means updates may have been missed (the first call, a cursor the server no
## longer keeps): every listener reads everything again.
##
## [b]Pauses, and reading at intervals during them.[/b] Whenever the loop is not
## holding it is paused, and while paused each listener is read again once its own
## interval has passed since the last answer. 503 `live_updates.disabled` and 429
## pause until `Retry-After`; any other failure pauses for 1 second, doubling, at
## most [constant MOST_SECONDS_BETWEEN_TRIES]; an answer with nothing new that came
## back in under [constant SHORTEST_EMPTY_HOLD_SECONDS] waits out the rest, so a
## server that stops holding cannot set the loop sending as fast as it answers.
## Pauses after a failure are spread by a quarter either way, so clients cut off
## together do not all come back on the same second.
##
## [b]What stops it.[/b] A sign-out, another player signing in, the sign-in
## expiring, [method FlockClient.initialize], a token store swapped in and the
## client's teardown. Each drops every listener and the cursor, which belong to the
## player who was signed in, and an answer to a hold sent before is dropped
## without a word.

## How long the server is asked to hold each call (its own limit is 20 seconds
## by default, 25 at most).
const WAIT_SECONDS := 20
## Above [constant WAIT_SECONDS]: measured on 4.7.1, a timeout equal to the wait
## times out every hold a few milliseconds early.
const TIMEOUT_SECONDS := 28.0
## The longest pause between two tries after a failure.
const MOST_SECONDS_BETWEEN_TRIES := 30.0
## `Retry-After` when an answer leaves it out: the server's own default for 503.
const SECONDS_OFF_WHEN_DISABLED := 300.0
## `Retry-After` for a 429 that leaves it out: the server counts by the minute.
const SECONDS_OFF_WHEN_RATE_LIMITED := 60.0
## The longest `Retry-After` taken; a larger one (only a proxy would send it) is cut to this.
const MOST_SECONDS_OFF := 3600.0
## An answer with nothing new faster than this waits out the rest before holding again.
const SHORTEST_EMPTY_HOLD_SECONDS := 1.0

const _ENDPOINT := "wait_for_updates"

var _http: FlockHttpClient
var _session: FlockSession
var verbose_logging: bool = false

## Listener id -> {on_update, on_read_again, read_again_every_seconds, next_read_again_milliseconds}.
var _listeners: Dictionary = {}
var _next_listener_id: int = 1

## The cursor to send next. Empty until the first answer for this sign-in.
var _cursor: String = ""
## The sign-in the cursor and the listeners belong to.
var _sign_in_number: int = -1

## Moved on by every stop and every new hold: an answer, a renewal or a pause's
## timer belonging to an older number is dropped.
var _hold_number: int = 0
## The request on the wire now, or null.
var _request: HTTPRequest
## A held call, the reading of its answer, or the renewal it needs is under way.
var _holding: bool = false
var _hold_started_milliseconds: int = 0
## Failures in a row, for the growing pause.
var _failures_in_a_row: int = 0
## While in the future, the loop does not hold.
var _paused_until_milliseconds: int = 0
## The hold number the pause's ticking belongs to; another number means it stopped.
var _ticking_for_hold: int = -1


func _init(http: FlockHttpClient = null, session: FlockSession = null, events: FlockEvents = null) -> void:
	name = "FlockLiveUpdates"
	# Holds keep going while the game pauses its tree, like the transport's requests.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_http = http
	_session = session
	if events != null:
		events.signed_in.connect(_on_sign_in_changed.unbind(1))
		events.signed_out.connect(_on_sign_in_changed)
		events.sign_in_expired.connect(_on_sign_in_changed)


## Starts listening for the sign-in [param sign_in_number] (the session's
## [method FlockSession._sign_in_number] when the listener's object was made):
## [param on_update] gets each update (the server's own dictionary: `type`,
## `reason`, `party_id`, `ticket_id`, `session_id`, ...), and [param on_read_again]
## is called when the listener must read its party, search or session again —
## after a resync, and while the loop is paused, once
## [param read_again_every_seconds] (at least 1) have passed since the last
## answer; 0 or less never reads at intervals. Returns the id
## [method _stop_listening] takes, or 0 when that sign-in is no longer the one in
## force: an object made for a player who signed out never hears the next one's
## updates. Called from inside another listener's call, the new listener hears
## from the next answer on.
func _listen(sign_in_number: int, on_update: Callable, on_read_again: Callable,
		read_again_every_seconds: float) -> int:
	_on_sign_in_changed()
	if sign_in_number != _sign_in_number or not _still_for_this_sign_in():
		return 0
	var every := maxf(1.0, read_again_every_seconds) if read_again_every_seconds > 0.0 else 0.0
	var id := _next_listener_id
	_next_listener_id += 1
	_listeners[id] = {
		"on_update": on_update,
		"on_read_again": on_read_again,
		"read_again_every_seconds": every,
		"next_read_again_milliseconds": Time.get_ticks_msec() + int(every * 1000.0),
	}
	_hold_when_ready()
	return id


## Stops listening with the id [method _listen] gave. The last one out stops the loop.
func _stop_listening(listener_id: int) -> void:
	_listeners.erase(listener_id)
	if _listeners.is_empty():
		_stop_holding()


## How many are listening. For tests and the tester.
func _listener_count() -> int:
	return _listeners.size()


## Whether a held call is on the wire, being read or being renewed.
func _is_holding() -> bool:
	return _holding


## Stops everything: drops every listener and the cursor, cancels the hold on the
## wire, and reads no answer to it. Called on re-initialize and teardown.
func _stop() -> void:
	_listeners.clear()
	_cursor = ""
	_failures_in_a_row = 0
	_paused_until_milliseconds = 0
	_stop_holding()


func _exit_tree() -> void:
	_stop()


func _on_sign_in_changed() -> void:
	if _session != null and _session._sign_in_number() != _sign_in_number:
		_stop()
		_sign_in_number = _session._sign_in_number()


func _stop_holding() -> void:
	_hold_number += 1
	_holding = false
	if _request != null:
		_request.cancel_request()
		_request.queue_free()
		_request = null


# ── Holding ──────────────────────────────────────────────────────────────────

## Holds now, unless one is under way, nobody is signed in, or the loop is
## paused (then the pause's ticking is made sure of). Listeners whose object is
## gone are dropped first; with none left the loop stops.
func _hold_when_ready() -> void:
	if _holding or not _still_for_this_sign_in():
		return
	for id in _listeners.keys():
		if not (_listeners[id]["on_update"] as Callable).is_valid():
			_listeners.erase(id)
	if _listeners.is_empty():
		_stop_holding()
		return
	if Time.get_ticks_msec() < _paused_until_milliseconds:
		if _ticking_for_hold != _hold_number:
			_tick_later()
		return
	_hold()


func _still_for_this_sign_in() -> bool:
	return _session != null and _session.is_signed_in() and _session._sign_in_number() == _sign_in_number


func _hold() -> void:
	_hold_number += 1
	_holding = true
	_hold_started_milliseconds = Time.get_ticks_msec()
	var query := {"wait": WAIT_SECONDS}
	if not _cursor.is_empty():
		query["after"] = _cursor
	var endpoint: Dictionary = FlockEndpoints.ALL[_ENDPOINT]
	var url: String = _http.api_url + str(endpoint["path"]) + _http._query_string(query)
	var headers := _http._build_headers(false)
	headers.append("Authorization: Bearer " + _session._access_token)
	_log("holding for updates after %s" % [_cursor if not _cursor.is_empty() else "(none: first call)"])
	_send_hold(url, headers, _hold_number, _session._token_change_count())


## Sends one held call. Overridden by the tests, which answer through [method _on_hold_answered].
func _send_hold(url: String, headers: PackedStringArray, hold_number: int, token_change_count: int) -> void:
	var request := HTTPRequest.new()
	request.max_redirects = 0  # it carries the player's token and the API key
	request.timeout = TIMEOUT_SECONDS
	add_child(request)
	_request = request
	request.request_completed.connect(
		func(result_code: int, status: int, response_headers: PackedStringArray, raw: PackedByteArray) -> void:
			if _request == request:
				_request = null
			request.queue_free()
			_on_hold_answered(hold_number, token_change_count, result_code, status, response_headers,
				FlockHttpClient._answer_as_text(status, raw)),
		CONNECT_ONE_SHOT)
	if request.request(url, headers, HTTPClient.METHOD_GET) != OK:
		_request = null
		request.queue_free()
		_on_hold_answered(hold_number, token_change_count, HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), "")


## Reads the answer to hold [param hold_number]. Anything but the newest hold for
## the sign-in still in force is dropped here, before it can raise anything.
func _on_hold_answered(hold_number: int, token_change_count: int, result_code: int, status: int,
		headers: PackedStringArray, text: String) -> void:
	if hold_number != _hold_number or not _holding:
		return
	if not _still_for_this_sign_in():
		_stop()
		return

	if result_code != HTTPRequest.RESULT_SUCCESS:
		_log("no answer from the server: " + FlockError.describe_transport(result_code))
		_pause_after_a_failure()
		return

	var parsed: Variant = null
	if not text.is_empty():
		var json := JSON.new()
		if json.parse(text) == OK:
			parsed = json.data
	var result := FlockEnvelope.decode(parsed, status, FlockEndpoints.ALL[_ENDPOINT]["shape"])
	if result.ok:
		_take_answer(result.value)
		return

	var code := result.error.code
	if code == FlockError.LIVE_UPDATES_DISABLED or status == 429:
		var default_seconds := SECONDS_OFF_WHEN_DISABLED if status == 503 else SECONDS_OFF_WHEN_RATE_LIMITED
		var seconds := _retry_after_seconds(headers, default_seconds)
		_log("the server cannot hold (%s): reading again at intervals for %d s" % [code, int(seconds)])
		# Never before the server said: spread only later.
		_pause(seconds * randf_range(1.0, 1.25))
	elif FlockProviderBase._is_token_rejection(result):
		_renew_then_hold(token_change_count)
	elif code == FlockError.REQUEST_VALIDATION_FAILED:
		# Only `after` can be wrong, and only if the server changed its form: start
		# over without one, which answers a resync.
		_cursor = ""
		_pause_after_a_failure()
	else:
		_log("held call refused: %s (%s)" % [code, result.error.message])
		_pause_after_a_failure()


## A 200: hands each update to every listener, oldest first, then has them all
## read again on a resync. An answer missing what it exists for is a failure.
## The hold stays under way while listeners are called, so one that starts
## listening from its own call does not start a second hold.
func _take_answer(value: Variant) -> void:
	if typeof(value) != TYPE_DICTIONARY or typeof(value.get("events")) != TYPE_ARRAY \
			or str(value.get("cursor", "")).is_empty():
		_log("held call answered without its updates or cursor")
		_pause_after_a_failure()
		return
	_failures_in_a_row = 0
	_cursor = str(value["cursor"])
	var updates: Array = value["events"]
	var resync := bool(value.get("resync", false))
	var hold_number := _hold_number
	# Every listener is up to date as of this answer.
	var next_read := Time.get_ticks_msec()
	for id in _listeners:
		_listeners[id]["next_read_again_milliseconds"] = \
			next_read + int(float(_listeners[id]["read_again_every_seconds"]) * 1000.0)
	for update in updates:
		if typeof(update) == TYPE_DICTIONARY and hold_number == _hold_number:
			_call_every_listener("on_update", [update])
	if resync and hold_number == _hold_number:
		_call_every_listener("on_read_again")
	if hold_number != _hold_number:
		return
	_holding = false
	var held_seconds := (Time.get_ticks_msec() - _hold_started_milliseconds) / 1000.0
	if updates.is_empty() and held_seconds < SHORTEST_EMPTY_HOLD_SECONDS:
		_pause(SHORTEST_EMPTY_HOLD_SECONDS - held_seconds)
	else:
		_hold_when_ready()


## Calls [param which] on every listener, stopping as soon as one stops the loop.
## A listener whose object is gone is removed instead.
func _call_every_listener(which: String, arguments: Array = []) -> void:
	var hold_number := _hold_number
	for id in _listeners.keys():
		if hold_number != _hold_number:
			return
		if not _listeners.has(id):
			continue
		var callable: Callable = _listeners[id][which]
		if not callable.is_valid():
			_stop_listening(id)
			continue
		callable.callv(arguments)


## The token was refused: renew it for this sign-in and hold again. A 401 in a
## row after a renewal that worked waits the growing pause first, so a refusal
## renewing cannot fix (a proxy dropping the header) never sends at network speed.
func _renew_then_hold(token_change_count: int) -> void:
	_failures_in_a_row += 1
	var hold_number := _hold_number
	var renewing: FlockRequest = FlockRequest._completed_with(FlockResult.success()) \
		if _session._token_change_count() != token_change_count \
		else _session._refresh_for_sign_in(_sign_in_number)
	var carry_on := func(renewed: FlockResult) -> void:
		if hold_number != _hold_number:
			return
		if renewed.ok and _failures_in_a_row <= 1:
			_holding = false
			_hold_when_ready()
		elif _still_for_this_sign_in():
			_pause_after_a_failure(false)
		else:
			# The sign-in ended; its own signal stops the loop.
			_holding = false
	if renewing.is_done() and renewing.result != null:
		carry_on.call(renewing.result)
	else:
		renewing.completed.connect(carry_on, CONNECT_ONE_SHOT)


# ── Pauses ───────────────────────────────────────────────────────────────────

func _pause_after_a_failure(counts: bool = true) -> void:
	if counts:
		_failures_in_a_row += 1
	var seconds := minf(pow(2.0, maxi(0, _failures_in_a_row - 1)), MOST_SECONDS_BETWEEN_TRIES)
	_pause(seconds * randf_range(0.75, 1.25))


## Holds again after [param seconds], reading listeners again meanwhile as their
## intervals come due.
func _pause(seconds: float) -> void:
	_holding = false
	_paused_until_milliseconds = Time.get_ticks_msec() + int(seconds * 1000.0)
	_tick_later()


## Ticks once a second, or sooner at the end of the pause or when a listener is
## due to read again. A timer can end a frame early, so a tick that finds a
## listener not quite due comes back for it rather than skipping it until the
## pause ends. A stop or a new hold moves the hold number, which ends the ticking.
func _tick_later() -> void:
	if not is_inside_tree():
		return
	_ticking_for_hold = _hold_number
	var hold_number := _hold_number
	var now := Time.get_ticks_msec()
	var remaining := (_paused_until_milliseconds - now) / 1000.0
	for listener: Dictionary in _listeners.values():
		if float(listener["read_again_every_seconds"]) > 0.0:
			remaining = minf(remaining, (int(listener["next_read_again_milliseconds"]) - now) / 1000.0)
	# Real time: a game paused with a time scale of 0 keeps hearing its party.
	get_tree().create_timer(clampf(remaining, 0.01, 1.0), true, false, true).timeout.connect(func() -> void:
		if hold_number != _hold_number:
			return
		_ticking_for_hold = -1
		_tick())


func _tick() -> void:
	var now := Time.get_ticks_msec()
	if now >= _paused_until_milliseconds:
		_paused_until_milliseconds = 0
		# Holding again with the old cursor answers what changed meanwhile, or a
		# resync when it is too old.
		_hold_when_ready()
		return
	var hold_number := _hold_number
	for id in _listeners.keys():
		if hold_number != _hold_number:
			return
		if _listeners.has(id) and float(_listeners[id]["read_again_every_seconds"]) > 0.0 \
				and now >= int(_listeners[id]["next_read_again_milliseconds"]):
			_listeners[id]["next_read_again_milliseconds"] = \
				now + int(float(_listeners[id]["read_again_every_seconds"]) * 1000.0)
			_read_again(id)
	if hold_number == _hold_number and not _listeners.is_empty():
		_tick_later()


## Asks listener [param id] to read again, or removes it when its object is gone.
func _read_again(id: int) -> void:
	var callable: Callable = _listeners[id]["on_read_again"]
	if not callable.is_valid():
		_stop_listening(id)
		return
	callable.call()


## Seconds in a `Retry-After` header, from 1 to [constant MOST_SECONDS_OFF], or
## [param default_seconds] when it is missing or not a number of seconds.
static func _retry_after_seconds(headers: PackedStringArray, default_seconds: float) -> float:
	for header in headers:
		var colon := header.find(":")
		if colon > 0 and header.substr(0, colon).strip_edges().to_lower() == "retry-after":
			var value := header.substr(colon + 1).strip_edges()
			# Digits only, and few enough that the number cannot overflow.
			if value.length() <= 9 and value.is_valid_int() and not value.begins_with("-") and not value.begins_with("+"):
				return clampf(float(value.to_int()), 1.0, MOST_SECONDS_OFF)
	return default_seconds


func _log(message: String) -> void:
	if verbose_logging:
		print("[Flock] live updates: " + message)
