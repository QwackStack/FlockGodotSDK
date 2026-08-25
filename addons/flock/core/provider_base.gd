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


## Sends a request, refreshing and retrying once if the server rejects the token.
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
	authenticated: bool = true
) -> FlockRequest:
	var out := FlockRequest.new()
	_attempt(out, endpoint_key, body, path_params, query, authenticated)
	return out


func _attempt(
	out: FlockRequest,
	endpoint_key: String,
	body: Variant,
	path_params: Dictionary,
	query: Dictionary,
	may_refresh: bool
) -> void:
	# Captured before the call so a token replaced while this request was in
	# flight can be told apart from one that was already stale when it started.
	var generation := _session.generation()
	var inner := _http.send(endpoint_key, body, path_params, query)

	if inner.is_done() and inner.result != null:
		_on_attempt_done(out, endpoint_key, body, path_params, query, may_refresh, generation, inner.result)
		return

	inner.completed.connect(
		func(result: FlockResult) -> void:
			_on_attempt_done(out, endpoint_key, body, path_params, query, may_refresh, generation, result),
		CONNECT_ONE_SHOT)


func _on_attempt_done(
	out: FlockRequest,
	endpoint_key: String,
	body: Variant,
	path_params: Dictionary,
	query: Dictionary,
	may_refresh: bool,
	generation: int,
	result: FlockResult
) -> void:
	if result.ok or not may_refresh or not _is_token_rejection(result) or not _session.is_signed_in():
		out.complete(result)
		return

	# Someone else's refresh already replaced the token this request was sent
	# with. Retrying is enough; refreshing again would spend a second exchange
	# and, worse, could rotate a refresh token another in-flight call still holds.
	if _session.generation() != generation:
		_attempt(out, endpoint_key, body, path_params, query, false)
		return

	var refreshing := _session.refresh()
	var on_refreshed := func(refresh_result: FlockResult) -> void:
		if not refresh_result.ok:
			# Report the original rejection, not the refresh failure — the caller
			# asked for the first one, and `auth_expired` has already been raised.
			out.complete(result)
			return
		_attempt(out, endpoint_key, body, path_params, query, false)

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
	return result.error.status == 401 or result.error.code == FlockError.UNAUTHORIZED


## Fails a call that needs a signed-in player when there is none, without
## spending a request the server would only reject.
func _require_sign_in(action: String) -> FlockRequest:
	return FlockRequest.failed(
		FlockError.NOT_SIGNED_IN,
		"%s needs a signed-in player. Sign in first." % [action])
