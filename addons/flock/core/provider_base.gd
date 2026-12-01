class_name FlockProviderBase
extends RefCounted

## What every feature provider inherits.
##
## Its one job is the seam that makes an expired access token invisible to
## callers: send, and if the server says the token is no longer good, refresh
## once and send again. A provider method therefore never has to think about
## token lifetime — it calls [method _send] and gets a result.
##
## [b]Refresh is reactive, not scheduled.[/b] The login response carries no
## expiry, and a token can also stop working for reasons a clock cannot predict —
## revoked, rotated, invalidated server-side. A 401 is the only signal that is
## true in all of those cases, so it is the one the SDK acts on. The `exp` claim
## is read in exactly one place ([FlockAuthProvider.restore_session]) where
## spending a refresh up front beats starting a session that is already dead.

var _http: FlockHttpClient
var _session: FlockSession
var _events: FlockEvents
var _cache: FlockCache


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents, cache: FlockCache = null) -> void:
	_http = http
	_session = session
	_events = events
	_cache = cache
	if _http != null:
		_http.offline_changed.connect(_on_transport_offline_changed)


## Sends a request, refreshing and retrying once if the server rejects the token.
##
## [param attempts] caps the transport's tries for this call (0: the configured
## [member FlockHttpClient.max_attempts]); a renewal's resend keeps the same cap.
##
## [param authenticated] marks calls that carry a bearer. A route that does not
## take one — sign-in, register, refresh itself — passes false, otherwise a 401
## from a wrong password would trigger a pointless refresh and report the wrong
## error.
func _send(
	endpoint_key: String,
	body: Variant = null,
	path_params: Dictionary = {},
	query: Dictionary = {},
	authenticated: bool = true,
	attempts: int = 0
) -> FlockRequest:
	var out := FlockRequest.new()
	_attempt(out, endpoint_key, body, path_params, query, authenticated, attempts)
	return out


func _attempt(
	out: FlockRequest,
	endpoint_key: String,
	body: Variant,
	path_params: Dictionary,
	query: Dictionary,
	may_refresh: bool,
	attempts: int = 0
) -> void:
	# Both captured before the call. The token count tells a token replaced while
	# this request was in flight from one that was already stale when it started;
	# the sign-in number tells whether the player it is being made for is still
	# the one signed in by the time the answer comes back.
	var token_change_count := _session._token_change_count()
	var sign_in_number := _session._sign_in_number()
	var inner := _http.send(endpoint_key, body, path_params, query, attempts)

	if inner.is_done() and inner.result != null:
		_on_attempt_done(out, endpoint_key, body, path_params, query, may_refresh,
			token_change_count, sign_in_number, inner.result, attempts)
		return

	inner.completed.connect(
		func(result: FlockResult) -> void:
			_on_attempt_done(out, endpoint_key, body, path_params, query, may_refresh,
				token_change_count, sign_in_number, result, attempts),
		CONNECT_ONE_SHOT)


func _on_attempt_done(
	out: FlockRequest,
	endpoint_key: String,
	body: Variant,
	path_params: Dictionary,
	query: Dictionary,
	may_refresh: bool,
	token_change_count: int,
	sign_in_number: int,
	result: FlockResult,
	attempts: int = 0
) -> void:
	if result.ok or not may_refresh or not _is_token_rejection(result) or not _session.is_signed_in():
		out.complete(result)
		return

	# Another player is signed in now. This rejection belongs to the player who
	# was signed in when the call went out, and sending it again would send it as
	# whoever is here now — reading or writing their data under a call the game
	# made for somebody else. The caller is told what it was actually answered.
	if _session._sign_in_number() != sign_in_number:
		out.complete(result)
		return

	# The token this request was sent with has already been replaced. Sending it
	# again is enough; renewing again would spend a second exchange and, worse,
	# could rotate a refresh token another call in flight still holds.
	if _session._token_change_count() != token_change_count:
		_attempt(out, endpoint_key, body, path_params, query, false, attempts)
		return

	# Renewed for this sign-in and no other, so a player change between the
	# rejection and the renewal cannot spend it on the wrong player.
	var refreshing := _session._refresh_for_sign_in(sign_in_number)
	var on_refreshed := func(refresh_result: FlockResult) -> void:
		if not refresh_result.ok:
			# Report the original rejection, not the renewal's failure — the caller
			# asked for the first one. If the server refused the token, that already
			# raised `auth_expired`; a renewal that failed any other way left the
			# session alone on purpose.
			out.complete(result)
			return
		_attempt(out, endpoint_key, body, path_params, query, false, attempts)

	if refreshing.is_done() and refreshing.result != null:
		on_refreshed.call(refreshing.result)
		return
	refreshing.completed.connect(on_refreshed, CONNECT_ONE_SHOT)


## Whether the server refused the request because of the token specifically.
##
## Only 401. A 403 means the token was understood and the player is not allowed
## to do this — refreshing would not change that, and retrying would hide a
## permissions bug behind a second identical failure.
static func _is_token_rejection(result: FlockResult) -> bool:
	if result.ok or result.error == null:
		return false
	# The game's own API key, not the player's token: the backend answers 401 for
	# that before any handler runs. Renewing cannot help with it, and the
	# renewal's own 401 was in turn read as the player's sign-in being over — so
	# one wrong key signed out every player on the device and deleted their save.
	if result.error.code in FlockSession.CODES_THAT_ARE_THE_GAMES_OWN_SETUP:
		return false
	return result.error.status == 401 or result.error.code == FlockError.UNAUTHORIZED


## Fails a call that needs a signed-in player when there is none, without
## spending a request the server would only reject.
func _require_sign_in(action: String) -> FlockRequest:
	# Two ways to arrive here with no player, and they need opposite advice. A
	# game holding a provider from before the client was built again is told to
	# sign in, signs in, and fails in exactly the same way, because the player it
	# just signed in is on the client that replaced this one.
	if _session != null and _session.was_replaced_by_a_new_client():
		return FlockRequest.completed_with(FlockSession.belongs_to_an_earlier_client(action))
	# A connection its owner ended (a removed local player) says so, and how to
	# carry on, rather than telling the game to sign in on it.
	if _http != null and _http.is_closed():
		return FlockRequest.completed_with(_http.closed_failure())
	var error := FlockError.make(FlockError.NOT_SIGNED_IN,
		"%s needs a signed-in player. Sign in first." % [action])
	if _session != null and not _session.not_signed_in_fix.is_empty():
		error.fix = _session.not_signed_in_fix
	return FlockRequest.completed_with(FlockResult.failure(error))


# ── Coalescing and finishing reads ───────────────────────────────────────────
# Shared rather than copied: six providers carried byte-identical versions of
# these, so a fix to one had to be remembered in every other.

## Reads in flight, keyed by the signed-in player and the question each one asks,
## so two callers asking the same thing on one frame share one exchange.
##
## An in-memory answer cannot do this on its own: it is written when a read
## [i]completes[/i], so two callers starting on the same frame both miss and both
## send — a loading screen resolving several things at once is exactly that
## shape. Same single-flight reasoning as [member FlockSession._refresh_in_flight].
##
## Reach it through [method _joining], [method _share] and
## [method _forget_in_flight], never by key: they are what put the player in it.
var _in_flight: Dictionary = {}


## The read already in flight for [param key], for the signed-in player, or null.
func _joining(key: String) -> FlockRequest:
	return _in_flight.get(_flight_key(key))


## Registers [param request] as the one in flight for [param key], releasing it
## when it settles.
##
## A handle already done is never registered — there is nothing left to join,
## and it would hand out a stale answer while it sat there.
##
## [b]Only the request that settled is released.[/b] A clear followed by a new
## call registers a newer request under the same key, and an older reply landing
## afterwards must not remove it — the next caller would send again.
func _share(key: String, request: FlockRequest) -> FlockRequest:
	if request.is_done():
		return request
	var scoped := _flight_key(key)
	_in_flight[scoped] = request
	request.completed.connect(func(_result: FlockResult) -> void:
		var registered: FlockRequest = _in_flight.get(scoped)
		if registered == null or registered.is_done():
			_in_flight.erase(scoped), CONNECT_ONE_SHOT)
	return request


## Drops [param key] from the reads in flight for [b]every[/b] player, so the next
## caller starts a fresh exchange — for a write that makes an answer on its way
## wrong, whoever asked for it.
func _forget_in_flight(key: String) -> void:
	var suffix := "|" + key
	for scoped in _in_flight.keys():
		if str(scoped).ends_with(suffix):
			_in_flight.erase(scoped)


## [param key] under the signed-in player.
##
## [b]Every in-flight read is scoped by player, here and only here.[/b] Without it
## a call made straight after a player switch joins the previous player's request
## and is answered as them — and a provider that has to remember to add the
## player to each key is a provider that eventually forgets one.
func _flight_key(key: String) -> String:
	return _flight_key_for(_session.player_id() if _session != null else "", key)


static func _flight_key_for(player: String, key: String) -> String:
	return "%s|%s" % [player, key]


## Bumped by a provider's `clear_cache()`, so a read that was out across a clear is
## not kept: see [method _cached_read].
var _clears: int = 0

## True while memory holds an answer the snapshot served. See [method _cached_read].
var _holds_offline_answer: bool = false


## [param fetch] through the offline cache, recording in [param answered]`["live"]`
## whether the server answered [i]now[/i] — false when the snapshot stood in, either
## because the transport believed it was offline or because the call never arrived.
##
## The fetch is wrapped because only the fetch knows it was made. The flag is set
## before the cache settles: this callback connects to the fetch first.
func _read_through(scope: String, key: String, fetch: Callable, answered: Dictionary) -> FlockRequest:
	var tracked := func() -> FlockRequest:
		var request: FlockRequest = fetch.call()
		_when_done(request, func(result: FlockResult) -> void: answered["live"] = result.ok)
		return request
	return _cache.read_through(scope, key, tracked) if _cache != null else tracked.call()


## A game-wide read: the offline cache, coalesced while in flight, then [param build]
## turns the payload into models and remembers them in memory.
##
## [b]An answer the snapshot served is kept only while offline.[/b] It stays in memory
## so that, offline, a lookup can still use a list read earlier (an asset's bytes by
## its id, a shop item from its shop). The moment the transport reports the server
## reachable again, [method _forget_in_memory] drops it, so the first call after
## reconnecting asks the server instead of answering the offline copy for the rest of
## the launch. When a clear happened while the read was out, its caller still gets
## the answer, but neither memory nor the snapshot keeps it.
func _cached_read(scope: String, key: String, expected: int, fetch: Callable, build: Callable) -> FlockRequest:
	var joined := _joining(key)
	if joined != null:
		return joined
	var clears_at_start := _clears
	var answered := {"live": false}
	var reading := _read_through(scope, key, fetch, answered)
	var out := _finish_read(reading, expected, func(payload: Variant) -> Variant:
		var built: Variant = build.call(payload)
		if _clears != clears_at_start:
			_forget_in_memory()
			if _cache != null and _cache.is_enabled():
				_cache.store().delete(scope, key)
		elif not answered["live"]:
			# A reply completes a frame later, so the transport may already have said
			# the server is back: then nothing will announce it again, and this is dropped now.
			if _http != null and _http.is_likely_offline():
				_holds_offline_answer = true
			else:
				_forget_in_memory()
		return built)
	# The server answered and the read refused it (the wrong shape): the cache already
	# wrote it to disk, where every offline read would serve it and fail the same way.
	_when_done(out, func(result: FlockResult) -> void:
		if not result.ok and answered["live"] and _cache != null and _cache.is_enabled():
			_cache.store().delete(scope, key))
	return _share(key, out)


## Drops what [method _cached_read]'s builds remember in memory. Every provider that
## calls [method _cached_read] overrides it.
func _forget_in_memory() -> void:
	pass


## What every `clear_cache()` of a provider reading through [method _cached_read] does
## first: a read still out is not kept, memory and the reads in flight are dropped, and
## so is [param scope] on disk.
func _clear_cached_content(scope: String) -> void:
	_clears += 1
	_holds_offline_answer = false
	_forget_in_memory()
	_in_flight.clear()
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(scope)


## The transport reports this before it completes the request that proved the server
## reachable, so an answer that request brings is remembered after the drop, not lost.
## It also reports the offline window running out with no request at all.
func _on_transport_offline_changed(is_offline: bool) -> void:
	if is_offline or not _holds_offline_answer:
		return
	_holds_offline_answer = false
	_forget_in_memory()


## Completes with [param build] applied to [param reading]'s value — or with the
## reading's own failure, or with `flock.invalid_response` when the value is not
## of Variant type [param expected].
##
## A value of the wrong type means the SDK misread the response rather than the
## server answering oddly: each route's shape is declared in the endpoint table,
## and the decoder has already unwrapped it.
##
## [param build] may refuse what it was handed by answering a failed
## [FlockResult] — a payload of the right type that lacks what the read exists
## for. Defaulting that member instead would report a made-up value as the
## server's.
func _finish_read(reading: FlockRequest, expected: int, build: Callable) -> FlockRequest:
	var out := FlockRequest.new()
	_when_done(reading, func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if typeof(result.value) != expected:
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server's answer did not carry the expected %s."
					% ["list" if expected == TYPE_ARRAY else "object"]))
			return
		var built: Variant = build.call(result.value)
		out.complete(built if built is FlockResult else FlockResult.success(built)))
	return out


## Runs [param callback] with [param request]'s result, finished or not.
##
## The synchronous branch matters: a guard failure or an in-memory hit completes
## before anything can connect, and connecting to a signal that has already fired
## would wait forever.
func _when_done(request: FlockRequest, callback: Callable) -> void:
	if request.is_done() and request.result != null:
		callback.call(request.result)
		return
	request.completed.connect(callback, CONNECT_ONE_SHOT)


# ── Request bodies ───────────────────────────────────────────────────────────

## Rewrites integral floats as integers, throughout.
##
## [b]Godot parses every JSON number as a float[/b], so a value read back and sent
## again would carry `1.0` where the author wrote `1` — and the server stores, or
## renders, what it is given. Measured on the command surface: writing `Stage: 1.0`
## answers 200 and the row then reads `1.0`.
##
## Going the other way is harmless: a field declared float accepts a whole number.
## So the only value that survives this unchanged is one that was already right.
##
## Shared because three surfaces send author-supplied data — player rows, analytics
## properties and notification variables — and two of them had carried identical
## copies.
static func _normalize(value: Variant) -> Variant:
	match typeof(value):
		TYPE_FLOAT:
			var number: float = value
			return int(number) if number == floor(number) and is_finite(number) else number
		TYPE_DICTIONARY:
			var out := {}
			for key in (value as Dictionary):
				out[key] = _normalize((value as Dictionary)[key])
			return out
		TYPE_ARRAY:
			var list := []
			for item in (value as Array):
				list.append(_normalize(item))
			return list
	return value


## Whether [param value] is something a JSON body can carry as it is: a string, a
## finite number, a bool, null, or an array or string-keyed dictionary of those.
##
## Anything else is not refused by the encoder — it is written out as a string, so a
## vector or an object reaches the server as text nobody asked for. Checking first is
## what turns that into an error at the call.
static func _json_safe(value: Variant) -> bool:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
			return true
		TYPE_FLOAT:
			return is_finite(value)
		TYPE_ARRAY:
			for item in (value as Array):
				if not _json_safe(item):
					return false
			return true
		TYPE_DICTIONARY:
			for key in (value as Dictionary):
				if typeof(key) != TYPE_STRING and typeof(key) != TYPE_STRING_NAME:
					return false
				if not _json_safe((value as Dictionary)[key]):
					return false
			return true
	return false
