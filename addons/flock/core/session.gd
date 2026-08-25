class_name FlockSession
extends RefCounted

## The signed-in player's tokens, and the one place they are refreshed.
##
## Owned by the [FlockClient] rather than by the auth provider, because three
## different things need it: the auth provider drives sign-in, the transport
## carries the bearer, and [FlockProviderBase] refreshes on a 401 for calls that
## have nothing to do with auth.
##
## [b]Tokens are never logged.[/b] The transport already refuses to log request
## bodies for exactly this reason — sign-in carries a password and refresh
## carries a credential that is as good as one.

## Emitted nowhere here — the hub is raised through, so subscribers get the same
## deferred delivery as every other SDK event.
var _events: FlockEvents
var _http: FlockHttpClient
var _store: FlockTokenStore

var _player_id: String = ""
var _access_token: String = ""
var _refresh_token: String = ""
var _auth_method: String = ""

## Bumped every time the access token is replaced.
##
## [b]Not a thread guard.[/b] Canonical needs one because a semaphore lets a
## second caller wake up after another thread already refreshed; GDScript is
## single-threaded, so that race cannot happen and [method refresh] collapses to
## a null check. This counter answers a different question that does still
## arise: a request already in flight with the [i]old[/i] token can come back 401
## after a refresh has completed, and must retry with the new token rather than
## refreshing a second time.
var _generation: int = 0

## The refresh currently in flight, or null. A second caller attaches to this
## handle instead of starting another exchange.
var _refresh_in_flight: FlockRequest = null


func _init(http: FlockHttpClient, events: FlockEvents, store: FlockTokenStore) -> void:
	_http = http
	_events = events
	_store = store


# ── State ────────────────────────────────────────────────────────────────────

func is_signed_in() -> bool:
	return not _access_token.is_empty()


func player_id() -> String:
	return _player_id


func auth_method() -> String:
	return _auth_method


func generation() -> int:
	return _generation


func store() -> FlockTokenStore:
	return _store


## True when the access token's own `exp` claim says it has passed.
##
## An unreadable expiry reports false — see [method FlockJwt.is_expired] for why
## that is the cheaper mistake.
func is_access_token_expired() -> bool:
	return FlockJwt.is_expired(_access_token)


# ── Transitions ──────────────────────────────────────────────────────────────

## Adopts the tokens from a successful login, register, or refresh response, and
## persists them.
##
## Returns false when the response did not carry what a session needs, so a
## caller reports a failure rather than a half-signed-in state.
func adopt(response: Variant, method: String = "") -> bool:
	if typeof(response) != TYPE_DICTIONARY:
		return false

	var access := str(response.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return false

	_player_id = str(response.get(FlockTokenStore.KEY_PLAYER_ID, _player_id))
	_access_token = access
	_refresh_token = str(response.get(FlockTokenStore.KEY_REFRESH_TOKEN, _refresh_token))
	if not method.is_empty():
		_auth_method = method

	_generation += 1
	_http.set_bearer(_access_token)
	_persist()
	return true


## Drops the session locally. Does not call the server — [method revoke] is the
## caller's job when the server should be told.
func clear() -> void:
	_player_id = ""
	_access_token = ""
	_refresh_token = ""
	_auth_method = ""
	_generation += 1
	_http.clear_bearer()
	_store.clear_tokens()


## Loads a persisted session into memory without validating it.
##
## Returns false when there is nothing usable stored. A restored access token may
## already be expired — that is [FlockAuthProvider]'s problem to resolve, not
## this method's, which is why nothing here calls the network.
func restore_from_store() -> bool:
	var stored := _store.read_tokens()
	if stored.is_empty():
		return false

	var access := str(stored.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return false

	_player_id = str(stored.get(FlockTokenStore.KEY_PLAYER_ID, ""))
	_access_token = access
	_refresh_token = str(stored.get(FlockTokenStore.KEY_REFRESH_TOKEN, ""))
	_auth_method = str(stored.get(FlockTokenStore.KEY_AUTH_METHOD, ""))
	_generation += 1
	_http.set_bearer(_access_token)
	return true


# ── Refresh ──────────────────────────────────────────────────────────────────

## Exchanges the refresh token for a new access token.
##
## [b]Single-flight.[/b] Concurrent callers share one exchange: the second one
## finds the in-flight handle and attaches to it. No lock is involved because
## GDScript cannot interleave two callers between the check and the assignment.
##
## On failure the session is cleared and [signal FlockEvents.auth_expired] is
## raised — a refresh token the server rejects will not start working again, and
## leaving the tokens in place would make every later call fail one at a time
## instead of telling the game once that the player must sign in again.
func refresh() -> FlockRequest:
	if _refresh_token.is_empty() or _player_id.is_empty():
		return FlockRequest.failed(
			FlockError.NOT_SIGNED_IN,
			"There is no refresh token to use. Sign in before refreshing.")

	if _refresh_in_flight != null:
		return _attach_to_in_flight()

	var out := FlockRequest.new()
	_refresh_in_flight = out

	var inner := _http.send("refresh_player_token", {
		FlockTokenStore.KEY_PLAYER_ID: _player_id,
		FlockTokenStore.KEY_REFRESH_TOKEN: _refresh_token,
	})
	_settle_refresh(out, inner)
	return out


func _settle_refresh(out: FlockRequest, inner: FlockRequest) -> void:
	if inner.is_done() and inner.result != null:
		_finish_refresh(out, inner.result)
		return
	inner.completed.connect(
		func(result: FlockResult) -> void: _finish_refresh(out, result),
		CONNECT_ONE_SHOT)


func _finish_refresh(out: FlockRequest, result: FlockResult) -> void:
	_refresh_in_flight = null

	if result.ok and adopt(result.value):
		_events.raise(_events.token_refreshed)
		out.complete(FlockResult.success())
		return

	# A transport failure is not proof the session is dead — the request may
	# never have arrived. Only an answer from the server retires the tokens.
	if result.error != null and result.error.reached_server():
		clear()
		_events.raise(_events.auth_expired)

	out.complete(result if not result.ok else FlockResult.fail(
		FlockError.INVALID_RESPONSE, "Refresh response carried no access token"))


## A handle that completes with whatever the in-flight refresh reports.
func _attach_to_in_flight() -> FlockRequest:
	var out := FlockRequest.new()
	var shared := _refresh_in_flight
	if shared.is_done() and shared.result != null:
		out.complete(shared.result)
		return out
	shared.completed.connect(
		func(result: FlockResult) -> void: out.complete(result),
		CONNECT_ONE_SHOT)
	return out


func _persist() -> void:
	_store.write_tokens({
		FlockTokenStore.KEY_PLAYER_ID: _player_id,
		FlockTokenStore.KEY_ACCESS_TOKEN: _access_token,
		FlockTokenStore.KEY_REFRESH_TOKEN: _refresh_token,
		FlockTokenStore.KEY_AUTH_METHOD: _auth_method,
	})
