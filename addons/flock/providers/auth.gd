class_name FlockAuthProvider
extends FlockProviderBase

## Sign-in, registration, and session lifetime — reached as `Flock.auth`.
##
## [codeblock]
## var result := await Flock.auth.sign_in_with_device().completed
## if result.ok:
##     print("signed in as ", Flock.auth.player_id())
## [/codeblock]
##
## [b]Every method returns a [FlockRequest][/b], including the ones that fail
## without sending anything. A guard failure and a network failure reach the
## caller by the same route, so there is one code path rather than two.
##
## [b]Tokens are handled by [FlockSession], not here.[/b] This provider decides
## what a successful response means; the session owns the tokens, the bearer, and
## refreshing. That split is what lets a call in some unrelated provider recover
## from an expired token without going through auth at all.


# ── Email ────────────────────────────────────────────────────────────────────

## Signs in with an email address and password.
##
## The generic `/v1/player/login` route is used rather than a dedicated one
## because that is what the API provides for email: a `login_type` discriminator
## selects which of its optional credential fields apply.
func sign_in_with_email(email: String, password: String) -> FlockRequest:
	if email.is_empty() or password.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "Email and password are both required.")

	return _authenticate(
		_send("login_player_with_email_password", {
			"login_type": FlockAuthInfo.METHOD_EMAIL,
			"email": email,
			"password": password,
		}, {}, {}, false),
		FlockAuthInfo.METHOD_EMAIL)


## Creates an account from an email address and password, and signs in as it.
##
## [param display_name] is optional; omitted rather than sent empty when blank,
## which is the SDK's rule for every optional member.
func register_with_email(email: String, password: String, display_name: String = "") -> FlockRequest:
	if email.is_empty() or password.is_empty():
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "Email and password are both required.")

	var body := {"email": email, "password": password}
	if not display_name.is_empty():
		body["name"] = display_name

	return _authenticate(
		_send("register_player_with_email_password", body, {}, {}, false),
		FlockAuthInfo.METHOD_EMAIL)


# ── Device ───────────────────────────────────────────────────────────────────

## Signs in with this device's identifier — the anonymous-play path.
##
## [param device_id] defaults to the platform's own id. See
## [method this_device_id] for the platforms where that is unavailable and what
## happens there.
func sign_in_with_device(device_id: String = "") -> FlockRequest:
	var id := device_id if not device_id.is_empty() else this_device_id()
	if id.is_empty():
		return _no_device_id()

	return _authenticate(
		_send("login_player_with_device_id", {
			"device_type": device_type(),
			"device_id": id,
		}, {}, {}, false),
		FlockAuthInfo.METHOD_DEVICE)


## Creates an account bound to this device, and signs in as it.
func register_with_device(device_id: String = "", display_name: String = "") -> FlockRequest:
	var id := device_id if not device_id.is_empty() else this_device_id()
	if id.is_empty():
		return _no_device_id()

	var body := {"device_type": device_type(), "device_id": id}
	if not display_name.is_empty():
		body["name"] = display_name

	return _authenticate(
		_send("register_player_with_device_id", body, {}, {}, false),
		FlockAuthInfo.METHOD_DEVICE)


## This device's identifier, or an empty String where the platform has none.
##
## [b]Empty is a real answer on some platforms.[/b] Godot documents
## `OS.get_unique_id()` as unsupported on web and iOS, where it returns "".
## Device sign-in fails loudly there rather than sending a blank id, because a
## blank id would either collide every player onto one account or be rejected
## with an error that says nothing about the real cause.
static func this_device_id() -> String:
	return OS.get_unique_id()


## What the SDK reports as `device_type` — the OS name, e.g. `"Windows"`.
static func device_type() -> String:
	return OS.get_name()


# ── OAuth providers ──────────────────────────────────────────────────────────
#
# [b]The SDK carries a provider credential; it does not acquire one.[/b] Godot
# ships no Google, Apple or Steam sign-in, so the game obtains the credential
# from whichever platform integration it already uses and passes it here. That
# boundary is deliberate: acquisition means a native plugin per platform, and
# this SDK ships no binaries.
#
# [b]Each provider names its credential differently on the wire[/b] — Google
# sends `id_token`, Apple `identity_token`, Steam `session_ticket` — and the
# parameter names below mirror what each platform hands the caller, so there is
# nothing to translate at the call site. Sending the right token under the wrong
# field is rejected by the server, not by the SDK, which is why the field names
# are asserted in the unit suite rather than left to a live run.
#
# [b]All six routes require a configured `game_version_id`[/b], and they are the
# only ones that do. The API declares `X-Game-Version-ID` optional everywhere, so
# email and device sign-in work without it and these fail — with
# `player.game_version_id_required`, which at least names the cause. Set
# [member FlockConfig.game_version_id] before offering OAuth. Measured against a
# live server for every provider, not read off the spec, because the spec says
# the header is optional here.


## Signs in with a Google ID token.
##
## [param id_token] is the OpenID Connect ID token from the game's own Google
## sign-in flow — not an OAuth access token, which this route rejects.
func sign_in_with_google(id_token: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_google_route", "id_token", id_token,
		FlockAuthInfo.METHOD_GOOGLE, "Google ID token")


## Creates an account from a Google ID token, and signs in as it.
func register_with_google(id_token: String, display_name: String = "") -> FlockRequest:
	return _oauth_register(
		"register_player_with_google_route", "id_token", id_token, display_name,
		FlockAuthInfo.METHOD_GOOGLE, "Google ID token")


## Signs in with an Apple identity token.
##
## [param identity_token] is the JWT from Sign in with Apple. Apple returns the
## player's name only on the very first authorization, so a game that wants one
## must capture it then and pass it to [method register_with_apple] — it cannot
## be recovered from a later sign-in.
func sign_in_with_apple(identity_token: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_apple_route", "identity_token", identity_token,
		FlockAuthInfo.METHOD_APPLE, "Apple identity token")


## Creates an account from an Apple identity token, and signs in as it.
func register_with_apple(identity_token: String, display_name: String = "") -> FlockRequest:
	return _oauth_register(
		"register_player_with_apple_route", "identity_token", identity_token, display_name,
		FlockAuthInfo.METHOD_APPLE, "Apple identity token")


## Signs in with a Steam session ticket.
##
## [param session_ticket] is the hex-encoded encrypted app ticket the game
## obtains from Steam. Tickets are short-lived and single-use — request a fresh
## one per sign-in rather than caching one.
func sign_in_with_steam(session_ticket: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_steam_route", "session_ticket", session_ticket,
		FlockAuthInfo.METHOD_STEAM, "Steam session ticket")


## Creates an account from a Steam session ticket, and signs in as it.
func register_with_steam(session_ticket: String, display_name: String = "") -> FlockRequest:
	return _oauth_register(
		"register_player_with_steam_route", "session_ticket", session_ticket, display_name,
		FlockAuthInfo.METHOD_STEAM, "Steam session ticket")


# ── Session lifetime ─────────────────────────────────────────────────────────

## Restores a session persisted by a previous launch.
##
## Completes with `true` when a usable session was restored and `false` when
## there was none — [b]both are successes[/b]. "No stored session" is the normal
## state of a first launch, not a failure, so a game branches on the value rather
## than on `ok`.
##
## A stored access token that has already expired is refreshed before the session
## is reported as restored. This is the one place the SDK reads the token's `exp`
## claim: everywhere else an expired token is discovered by the server saying so.
func restore_session() -> FlockRequest:
	var out := FlockRequest.new()

	if not _session.restore_from_store():
		_finish_restore(out, false)
		return out

	if not _session.is_access_token_expired():
		_announce(FlockAuthInfo.METHOD_SESSION_RESTORE)
		_finish_restore(out, true)
		return out

	var refreshing := _session.refresh()
	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			# refresh() has already cleared the session and raised auth_expired
			# if the server rejected it. Nothing usable was restored either way.
			_finish_restore(out, false)
			return
		_announce(FlockAuthInfo.METHOD_SESSION_RESTORE)
		_finish_restore(out, true)

	if refreshing.is_done() and refreshing.result != null:
		on_done.call(refreshing.result)
		return out
	refreshing.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Renews the access token explicitly.
##
## Rarely needed — [FlockProviderBase] refreshes automatically when the server
## rejects a token. Exposed for a game that wants to warm a session before a
## burst of calls.
func refresh_token() -> FlockRequest:
	return _session.refresh()


## Signs out: revokes the token server-side, then drops it locally.
##
## [b]The local session is cleared even when the revoke call fails.[/b] A player
## who pressed sign out must end up signed out on this device; a server that
## could not be reached does not get to veto that. The result reports what the
## server said, so a game can surface "signed out locally, token may still be
## live" if it cares.
func sign_out() -> FlockRequest:
	if not _session.is_signed_in():
		return FlockRequest.succeeded()

	var out := FlockRequest.new()
	var revoking := _send("revoke_player_token", null, {}, {}, false)

	var on_done := func(result: FlockResult) -> void:
		_session.clear()
		_events.raise(_events.logged_out)
		out.complete(result)

	if revoking.is_done() and revoking.result != null:
		on_done.call(revoking.result)
		return out
	revoking.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Asks the server who it thinks is calling. Useful for verifying a token end to
## end rather than trusting the client's own view of it.
func auth_test() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Checking authentication")
	return _send("player_auth_test")


# ── State ────────────────────────────────────────────────────────────────────

func is_signed_in() -> bool:
	return _session.is_signed_in()


func player_id() -> String:
	return _session.player_id()


# ── Internals ────────────────────────────────────────────────────────────────

## Turns a login/register response into a session, or passes the failure through.
func _authenticate(request: FlockRequest, method: String) -> FlockRequest:
	var out := FlockRequest.new()

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			out.complete(result)
			return
		if not _session.adopt(result.value, method):
			out.complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"Sign-in succeeded but the response carried no access token."))
			return
		_announce(method)
		out.complete(result)

	if request.is_done() and request.result != null:
		on_done.call(request.result)
		return out
	request.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


func _announce(method: String) -> void:
	_events.raise(_events.authenticated, [FlockAuthInfo.make(_session.player_id(), method)])


func _finish_restore(out: FlockRequest, restored: bool) -> void:
	_events.raise(_events.session_restored, [restored])
	out.complete(FlockResult.success(restored))


func _no_device_id() -> FlockRequest:
	return FlockRequest.failed(
		FlockError.INVALID_ARGUMENT,
		"This platform reports no device id (OS.get_unique_id() is unsupported on web and iOS). "
		+ "Pass a device_id you generate and persist yourself.")


## Every OAuth sign-in is the same exchange under a different credential name, so
## the field name is passed in rather than branched on. It appears exactly once
## per public method, which is what keeps it greppable against the API.
func _oauth_sign_in(
	route: String, field: String, credential: String, method: String, label: String
) -> FlockRequest:
	if credential.is_empty():
		return _no_credential(label)
	return _authenticate(_send(route, {field: credential}, {}, {}, false), method)


func _oauth_register(
	route: String, field: String, credential: String, display_name: String,
	method: String, label: String
) -> FlockRequest:
	if credential.is_empty():
		return _no_credential(label)

	var body := {field: credential}
	if not display_name.is_empty():
		body["name"] = display_name

	return _authenticate(_send(route, body, {}, {}, false), method)


func _no_credential(label: String) -> FlockRequest:
	return FlockRequest.failed(
		FlockError.INVALID_ARGUMENT,
		"A %s is required. Obtain it from the platform's own sign-in flow — the SDK sends the " % label
		+ "credential to Flock but does not acquire it.")
