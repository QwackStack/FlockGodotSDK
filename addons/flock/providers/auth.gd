class_name FlockAuthProvider
extends FlockProviderBase

## Signing in, registering, and how long a sign-in lasts — reached as `Flock.auth`.
##
## [codeblock]
## var result: FlockResult = await Flock.auth.sign_in_with_device().completed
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


## For a local player only: answers the session already signed in on this machine
## as a given player id, or null. Empty for the main player.
var _session_signed_in_as: Callable = Callable()

## For the main player only: ends the local players signed in as a given player
## id, once the main player has signed in as them. Empty for a local player.
var _end_local_players_signed_in_as: Callable = Callable()

## Given the tokens of a sign-in nobody here keeps, for the session or the saved sign-in
## of the same player: the server has just replaced the pair they hold.
var _keep_tokens_for_the_same_player: Callable = Callable()

## The failure every sign-in answered from now on gets, once this local player is being
## removed: the sign-out under way would not end the new one. Null until then.
var _refuse_sign_ins_with: FlockResult = null

# ── Email ────────────────────────────────────────────────────────────────────

## Signs in with an email address and password.
##
## The generic `/v1/player/login` route is used rather than a dedicated one
## because that is what the API provides for email: a `login_type` discriminator
## selects which of its optional credential fields apply.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func sign_in_with_email(email: String, password: String) -> FlockRequest:
	if email.is_empty() or password.is_empty():
		return FlockRequest._failed(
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
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func register_with_email(email: String, password: String, display_name: String = "") -> FlockRequest:
	if email.is_empty() or password.is_empty():
		return FlockRequest._failed(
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
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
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
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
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
##
## [b]Not asked at all on the Web:[/b] there `OS.get_unique_id()` prints an engine
## error on every call (measured, 4.7.1), so the answer is "" without asking.
static func this_device_id() -> String:
	return _device_id_on(OS.has_feature("web"))


## The Web branch apart, because the unit suite never runs on the Web.
static func _device_id_on(web: bool) -> String:
	return "" if web else OS.get_unique_id()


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
# [b]All six routes require the `X-Game-Version-ID` header[/b], although the API
# declares it optional (measured against a live server for every provider). The
# SDK always sends it, as `initialize()` refuses a config without
# [member FlockConfig.game_version_id], so `player.game_version_id_required` means
# something between the game and the server dropped the header.


## Signs in with a Google ID token.
##
## [param id_token] is the OpenID Connect ID token from the game's own Google
## sign-in flow — not an OAuth access token, which this route rejects.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func sign_in_with_google(id_token: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_google_route", "id_token", id_token,
		FlockAuthInfo.METHOD_GOOGLE, "Google ID token")


## Creates an account from a Google ID token, and signs in as it.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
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
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func sign_in_with_apple(identity_token: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_apple_route", "identity_token", identity_token,
		FlockAuthInfo.METHOD_APPLE, "Apple identity token")


## Creates an account from an Apple identity token, and signs in as it.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func register_with_apple(identity_token: String, display_name: String = "") -> FlockRequest:
	return _oauth_register(
		"register_player_with_apple_route", "identity_token", identity_token, display_name,
		FlockAuthInfo.METHOD_APPLE, "Apple identity token")


## Signs in with a Steam session ticket.
##
## [param session_ticket] is the hex-encoded encrypted app ticket the game
## obtains from Steam. Tickets are short-lived and single-use — request a fresh
## one per sign-in rather than caching one.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func sign_in_with_steam(session_ticket: String) -> FlockRequest:
	return _oauth_sign_in(
		"login_player_with_steam_route", "session_ticket", session_ticket,
		FlockAuthInfo.METHOD_STEAM, "Steam session ticket")


## Creates an account from a Steam session ticket, and signs in as it.
##
## Completes with a [FlockAuthInfo]: who signed in, and how. The tokens stay in the SDK.
func register_with_steam(session_ticket: String, display_name: String = "") -> FlockRequest:
	return _oauth_register(
		"register_player_with_steam_route", "session_ticket", session_ticket, display_name,
		FlockAuthInfo.METHOD_STEAM, "Steam session ticket")


# ── Account linking ──────────────────────────────────────────────────────────
#
# [b]Linking attaches another credential to the player who is already signed
# in.[/b] The usual shape is a player who started anonymously on a device id and
# later wants their progress to survive a new phone, so they add an email or a
# Google account — same player, same id, one more way in. Every call here needs a
# session, because "which account" is answered by the bearer and by nothing else.
#
# [b]All five routes answer with the player's whole credential list[/b], so a
# link or an unlink doubles as a re-read and there is never a follow-up call to
# find out what the account now looks like. Each completes with an
# `Array[FlockLinkedAccount]`.
#
# [b]The OAuth link body is a bare `token`, and it is the one thing on this
# surface most likely to be got wrong.[/b] Signing in with Google sends
# `id_token`, with Apple `identity_token`, with Steam `session_ticket` — but
# [i]linking[/i] any of them sends `token`, on a route one path segment away from
# the sign-in one. Two body shapes for the same credential on adjacent routes is
# exactly the mistake a test fixture cannot catch, because a fixture is written
# to match whatever the SDK already sends. [method link_oauth] therefore names
# its parameter after the wire field rather than after the provider's own term,
# and the unit suite asserts per provider that no sign-in field name leaks in.


## Attaches this device's identifier to the signed-in player.
##
## The anonymous-play credential, added the other way round: a player who signed
## in with an email can add a device so the next launch on this machine needs no
## password. [param device_id] defaults to the platform's own — see
## [method this_device_id] for where that is unavailable.
func link_device(device_id: String = "") -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Linking a device")

	var id := device_id if not device_id.is_empty() else this_device_id()
	if id.is_empty():
		return _no_device_id()

	var out := FlockRequest.new()
	return _accounts_from(
		_send("player_link_device", {
			"device_type": device_type(),
			"device_id": id,
		}, {}, {}, true, 0, out),
		_events.account_linked, FlockAuthInfo.METHOD_DEVICE, out)


## Attaches an email address and password to the signed-in player.
##
## This is how an anonymous player gets a way back in. The password is set by
## this call — it is a new credential on an existing account, not a check of one
## the player already had.
func link_email(email: String, password: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Linking an email address")
	if email.is_empty() or password.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT, "Email and password are both required.")

	var out := FlockRequest.new()
	return _accounts_from(
		_send("player_link_email", {"email": email, "password": password}, {}, {}, true, 0, out),
		_events.account_linked, FlockAuthInfo.METHOD_EMAIL, out)


## Attaches a provider account — Google, Apple, Steam — to the signed-in player.
##
## [param provider] is the API's `LoginType` vocabulary:
## `device_id`, `email`, `google`, `apple`, `facebook`, `steam`, `discord`.
## [constant FlockAuthInfo.METHOD_GOOGLE] and its siblings carry the five that
## also have sign-in routes. [b]The SDK does not check the value against a fixed
## list[/b], deliberately — a provider the server learns about later then works
## without waiting for an SDK release.
##
## [param token] is the provider credential, and [b]it travels under the wire
## name `token` whichever provider it came from[/b]. That is not the field name
## the matching sign-in route uses: `sign_in_with_google` sends `id_token`,
## `sign_in_with_apple` sends `identity_token`, `sign_in_with_steam` sends
## `session_ticket`. Pass the same value you would pass to the sign-in call; only
## the name on the wire differs, and the SDK handles that.
##
## [codeblock]
## await Flock.auth.link_oauth(FlockAuthInfo.METHOD_GOOGLE, id_token).completed
## [/codeblock]
func link_oauth(provider: String, token: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Linking a provider account")
	if provider.is_empty():
		return _no_provider("link")
	if token.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT,
			"A provider token is required. Obtain it from the platform's own sign-in flow — the "
			+ "SDK sends the credential to Flock but does not acquire it.")

	var problem := _credential_problem(token, provider)
	if not problem.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, problem)

	var out := FlockRequest.new()
	return _accounts_from(
		_send("player_link_oauth", {"token": token}, {"provider": provider}, {}, true, 0, out),
		_events.account_linked, provider, out)


## Every credential the signed-in player can reach this account through.
##
## Completes with an `Array[FlockLinkedAccount]`, which is the same value the
## link and unlink calls answer with — so this is for reading the state without
## changing it, not for refreshing after a change.
func list_linked_accounts() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Listing linked accounts")
	return _accounts_from(_send("player_list_accounts"))


## Detaches a credential from the signed-in player.
##
## [param provider] is the same `LoginType` vocabulary [method link_oauth] takes,
## and covers `email` and `device_id` as well as the OAuth providers. [b]There is
## no body[/b]: the provider names which credential to drop, and the bearer names
## whose.
##
## [b]The sign-in is unaffected.[/b] Unlinking the very credential this sign-in
## began with does not sign the player out — the access token stays valid
## until it expires or is revoked. What it does change is how they get back in
## next time, so a game removing the last remaining credential is taking away the
## only route to the account.
func unlink(provider: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Unlinking a credential")
	if provider.is_empty():
		return _no_provider("unlink")

	var out := FlockRequest.new()
	return _accounts_from(
		_send("player_unlink", null, {"provider": provider}, {}, true, 0, out),
		_events.account_unlinked, provider, out)


# ── Account recovery ─────────────────────────────────────────────────────────
#
# [b]The way back in when the credential is the thing that is lost.[/b] Linking
# adds a way in while the player is signed in; these four exist for when they are
# not, plus a name check that belongs to registration rather than to recovery.
#
# [b]None of the email routes carry a client-side signed-in guard, deliberately.[/b]
# The bearer rides along whenever there is one and the server decides whether it
# mattered — it answers 401 when called signed out. Adding a guard here would
# invent a rule the API does not have and reject calls the server would have
# accepted. This is the one place on this provider where a missing session is
# [i]not[/i] the SDK's business.


## Asks whether a display name is free before trying to register with it.
##
## Completes with a [bool]. Player names are unique per game, so this is what a
## sign-up form calls to avoid failing a registration on the last step.
##
## [b]An answer is a snapshot, not a reservation.[/b] Nothing holds the name
## between this call and the registration that follows, so handle the conflict on
## register regardless — this only makes it rare.
func is_name_available(name: String) -> FlockRequest:
	if name.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT, "A name is required to check availability.")

	var out := FlockRequest.new()
	var asking := _send("player_name_available", null, {}, {"name": name}, false)

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		var available: Variant = null
		if typeof(result.value) == TYPE_DICTIONARY:
			available = (result.value as Dictionary).get("available")
		if typeof(available) != TYPE_BOOL:
			# The API declares `available` required. Guessing either way is worse
			# than failing: `true` sends the player into a registration that will
			# be rejected, `false` refuses a name that was free.
			out._complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server answered the name check without saying whether the name is available."))
			return
		out._complete(FlockResult.success(available))

	if asking.is_done() and asking.result != null:
		on_done.call(asking.result)
		return out
	asking.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Starts a password reset: the server emails the player a code.
##
## Completes with a [bool] — the server's `success` flag. [b]Expect `true` even
## for an address that has no account.[/b] Answering otherwise would turn this
## route into a way to discover which emails are registered, so a game must not
## use the result to tell the player whether their address was recognised.
func forgot_password(email: String) -> FlockRequest:
	if email.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT, "An email address is required to start a password reset.")
	return _auth_action(_send("player_password_forgot", {"email": email}, {}, {}, false))


## Completes a password reset with the code from the email.
##
## [b]Every existing sign-in for that player stops working.[/b] The server clears
## the stored refresh token, so any other device stays signed in only until its
## access token lapses and then cannot refresh. That is the intended behaviour of
## a reset — someone who lost control of the account gets everyone else out — but
## it means the player may need to sign in again on devices they still hold.
##
## Completes with a [bool] reporting whether the server accepted the reset.
func reset_password(email: String, code: String, new_password: String) -> FlockRequest:
	if email.is_empty() or code.is_empty() or new_password.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT,
			"Email, the emailed code, and a new password are all required.")

	return _auth_action(_send("player_password_reset", {
		"email": email,
		"code": code,
		"new_password": new_password,
	}, {}, {}, false))


## Asks the server to email the signed-in player a verification code.
##
## Completes with a [bool]. [b]No signed-in guard[/b] — see the section note; the
## server answers 401 when there is no bearer to identify the player.
func send_email_verification() -> FlockRequest:
	var out := FlockRequest.new()
	return _auth_action(_send("player_send_email_verification", null, {}, {}, true, 0, out), out)


## Confirms an email address with the code the server sent.
##
## Completes with a [bool]. On success the matching entry in
## [method list_linked_accounts] reports `email_verified` — read it there rather
## than assuming, since that is the field the server actually set.
func verify_email(code: String) -> FlockRequest:
	if code.is_empty():
		return FlockRequest._failed(
			FlockError.INVALID_ARGUMENT, "The verification code from the email is required.")
	var out := FlockRequest.new()
	return _auth_action(_send("player_verify_email", {"code": code}, {}, {}, true, 0, out), out)


# ── Sign-in lifetime ─────────────────────────────────────────────────────────

## Restores the sign-in a previous launch saved.
##
## Completes with `true` when a usable sign-in was restored and `false` when
## there was none — [b]both are successes[/b]. "No saved sign-in" is the normal
## state of a first launch, not a failure, so a game branches on the value rather
## than on `ok`.
##
## A saved access token that has already expired is renewed before the sign-in
## is reported as restored. This is the one place the SDK reads the token's `exp`
## claim: everywhere else an expired token is discovered by the server saying so.
## Only the server refusing the renewal answers `false`. Offline, on a timeout or a
## server failure the player is restored all the same, plays offline, and the token
## is renewed by the first call the server answers.
##
## [b]Only under the same [member FlockConfig.api_key].[/b] A sign-in saved under
## another key, or by an earlier version, completes with `false` and a warning, as
## another key may be another game's; rotating a game's key signs its players in once
## more. A new [member FlockConfig.api_url] with the same key restores it.
##
## Completes with a [bool]: true when a saved sign-in was restored.
func restore_sign_in() -> FlockRequest:
	# Said plainly rather than answered "nothing was saved": there may well be a
	# saved sign-in, and this piece of the SDK is simply no longer the one that
	# can pick it up. Restoring here would also put the earlier environment's
	# token on the transport the replacing session is using.
	if _session.was_replaced_by_a_new_client():
		return FlockRequest._completed_with(
			FlockSession.belongs_to_an_earlier_client("Restoring the saved sign-in"))

	var out := FlockRequest.new()

	if not _session.restore_from_store():
		_finish_restore(out, false)
		return out

	if not _session.is_access_token_expired():
		_announce(FlockAuthInfo.METHOD_SIGN_IN_RESTORE)
		_finish_restore(out, true)
		return out

	var restored_sign_in := _session._sign_in_number()
	var refreshing := _session.refresh()
	var on_done := func(result: FlockResult) -> void:
		var still_held := _session.is_signed_in() and _session._sign_in_number() == restored_sign_in
		# refresh() ends the sign-in only when the server refused the token (and raises
		# sign_in_expired); a sign-out or another sign-in on the way ends it too. Offline,
		# a timeout or a server failure keeps it: the player plays on, and the token is
		# renewed by a later call.
		if result.ok or (still_held and result.error_code() != FlockError.NOT_SIGNED_IN):
			_announce(FlockAuthInfo.METHOD_SIGN_IN_RESTORE)
			_finish_restore(out, true)
			return
		# Still held only when there was no refresh token to send: such a sign-in can never
		# be renewed, so it is not left on the transport.
		if still_held:
			_session.forget_tokens_in_memory()
		_finish_restore(out, false)

	if refreshing.is_done() and refreshing.result != null:
		on_done.call(refreshing.result)
		return out
	refreshing.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Renews the sign-in now: the player's access token is replaced with a new one.
##
## Rarely needed — the SDK renews automatically when the server rejects an
## expired token. Exposed for a game that wants a fresh token before a burst of
## calls.
##
## Completes with nothing — the new token is applied for you.
func renew_sign_in() -> FlockRequest:
	return _session.refresh()


## Signs out: deletes the saved sign-in, releases what the player holds server-side,
## revokes the token, then drops it locally.
##
## [b]The saved sign-in goes first[/b], so a game that quits while the sign-out is
## still under way does not restore the player on its next launch.
##
## [b]Push tokens registered through the SDK for this player are unregistered
## first[/b], while the session can still prove who is asking — so the next player
## on a shared device is not sent this one's pushes. See
## [method FlockNotificationProvider.register_device_token].
##
## [b]The local session is cleared even when those calls or the revoke fail.[/b] A
## player who pressed sign out must end up signed out on this device; a server that
## could not be reached does not get to veto that. The result reports what the
## revoke said, so a game can surface "signed out locally, token may still be live"
## if it cares. A second call while one is under way joins it.
##
## [b]It signs out the player signed in when it was called, and nobody else.[/b] If
## another player signs in before the revoke is sent, it completes with nothing
## revoked, cleared or announced, and that player stays signed in.
##
## Completes with nothing; the local session is cleared either way.
func sign_out() -> FlockRequest:
	if _signing_out != null and not _signing_out.is_done() \
			and _signing_out_sign_in == _session._sign_in_number():
		return FlockRequest._following(_signing_out)
	# Answering "already signed out" here would tell the game the player is out
	# while they are signed in perfectly well on the client that replaced this
	# one, and the game would show them a sign-in screen they do not need.
	if _session.was_replaced_by_a_new_client():
		return FlockRequest._completed_with(
			FlockSession.belongs_to_an_earlier_client("Signing out"))
	if not _session.is_signed_in():
		return FlockRequest._succeeded()

	# First, so a game that quits straight after this call starts signed out next
	# launch. The tokens stay in memory for the steps and the revoke.
	_session.delete_saved_sign_in()
	# Each caller gets a handle of its own: one cancelling must not end the sign-out
	# the others wait on, nor let the next call run the sign-out a second time.
	_signing_out = FlockRequest.new()
	_signing_out_sign_in = _session._sign_in_number()
	_run_sign_out_steps(0, _signing_out, _signing_out_sign_in)
	return FlockRequest._following(_signing_out)


## Asks the server who it thinks is calling: a check of the sign-in end to end,
## rather than trusting this device's own view of it.
##
## Completes with a [String]: the player id the server sees.
func check_sign_in_with_server() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Checking the sign-in with the server")
	var out := FlockRequest.new()
	_when_done(_send("player_auth_test"), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		var seen: Variant = (result.value as Dictionary).get("sub") \
			if typeof(result.value) == TYPE_DICTIONARY else null
		if typeof(seen) != TYPE_STRING or (seen as String).is_empty():
			out._complete(FlockResult.fail(FlockError.INVALID_RESPONSE,
				"The server answered the sign-in check without naming the player it sees."))
			return
		out._complete(FlockResult.success(seen)))
	return out


# ── State ────────────────────────────────────────────────────────────────────

func is_signed_in() -> bool:
	return _session.is_signed_in()


func player_id() -> String:
	return _session.player_id()


# ── Internals ────────────────────────────────────────────────────────────────

## Work that has to happen while the player is still signed in, run in order and each
## awaited before the token is revoked. Wired by the client — a provider that releases
## something server-side on the player's behalf needs their bearer to do it. A step's
## failure never stops the sign-out.
var _sign_out_steps: Array[Callable] = []

## The sign-out under way, so a second call joins it rather than revoking twice and
## raising `signed_out` twice.
var _signing_out: FlockRequest = null

## The sign-in [member _signing_out] is ending.
var _signing_out_sign_in: int = 0


## Adds a step to [member _sign_out_steps]. A step answers a [FlockRequest], or
## nothing when it has nothing to wait for. Adding the same step twice is a no-op.
func _add_sign_out_step(step: Callable) -> void:
	if not _sign_out_steps.has(step):
		_sign_out_steps.append(step)


func _run_sign_out_steps(index: int, out: FlockRequest, signing_out_sign_in: int) -> void:
	if _session._sign_in_number() != signing_out_sign_in:
		_finish_sign_out_of_an_ended_sign_in(out)
		return
	if index >= _sign_out_steps.size():
		_revoke(out, signing_out_sign_in)
		return
	var step := _sign_out_steps[index]
	var running: Variant = step.call() if step.is_valid() else null
	if running is FlockRequest:
		_when_done(running, func(_result: FlockResult) -> void:
			_run_sign_out_steps(index + 1, out, signing_out_sign_in))
		return
	_run_sign_out_steps(index + 1, out, signing_out_sign_in)


## The sign-in being signed out ended before its revoke was sent. Nothing is revoked or
## cleared: the session, the bearer and any sign-in saved since belong to whoever came next.
func _finish_sign_out_of_an_ended_sign_in(out: FlockRequest) -> void:
	if _session.was_replaced_by_a_new_client():
		# The saved sign-in and the event hub are the new client's now, and that
		# client may well have the player signed in.
		out._complete(FlockSession.belongs_to_an_earlier_client("Signing out"))
		return
	if not _session.is_signed_in():
		# The session expired while the steps ran, which raised `sign_in_expired`. The player
		# still asked to sign out, and a game listening for `signed_out` must hear that
		# it happened.
		_events._raise(_events.signed_out)
	out._complete(FlockResult.success())


## Revokes the sign-in on the server. An expired access token is renewed and the
## revoke sent once more: the server refuses an expired token, and the refresh token
## would otherwise stay usable on the server after the player signed out.
func _revoke(out: FlockRequest, signing_out_sign_in: int) -> void:
	_when_done(_send("revoke_player_token"), func(result: FlockResult) -> void:
		# Someone signed in while the revoke was on its way: that sign-in is not the
		# one being ended, so it is left alone and nobody is told of a sign-out.
		if _session._sign_in_number() == signing_out_sign_in:
			_session.clear()
			_events._raise(_events.signed_out)
		elif not _session.is_signed_in() and not _session.was_replaced_by_a_new_client():
			# The renewal was refused, which ended the sign-in and raised `sign_in_expired`.
			# The player still asked to sign out, and is out.
			_events._raise(_events.signed_out)
		out._complete(result))



## Turns a sign-in or register answer into a sign-in, or passes the failure through.
func _authenticate(request: FlockRequest, method: String) -> FlockRequest:
	var out := FlockRequest.new()

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			# The code means something else for each way in (register this device, a wrong password).
			if result.error_code() == FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS and result.error.fix.is_empty():
				result.error.fix = FlockErrorHints.for_sign_in(method)
			out._complete(result)
			return
		# The server keeps one sign-in per player, and this answer has just replaced
		# it. A player already signed in here is handed the new tokens, so that
		# sign-in keeps renewing, and this one is refused. Checked before the closed
		# connection below: a removed player's late answer has replaced the server's
		# token all the same.
		if _session_signed_in_as.is_valid() and typeof(result.value) == TYPE_DICTIONARY:
			var answered_for := str((result.value as Dictionary).get(FlockTokenStore.KEY_PLAYER_ID, ""))
			var holder: FlockSession = _session_signed_in_as.call(answered_for) if not answered_for.is_empty() else null
			if holder != null:
				holder.take_handed_over_tokens(result.value)
				if _http.is_closed():
					out._complete(_http.closed_failure())
					return
				out._complete(FlockResult.failure(FlockError.make(FlockError.PLAYER_ALREADY_SIGNED_IN,
					"Player %s is already signed in on this machine, so this local player was not signed in."
					% [answered_for])))
				return
		# A sign-in answered after its connection was closed (a removed local
		# player) must not sign that player back in.
		if _http.is_closed() or _refuse_sign_ins_with != null:
			_keep_for_the_same_player(result.value)
			out._complete(_http.closed_failure() if _http.is_closed() else _refuse_sign_ins_with)
			return
		if not _session.adopt(result.value, method):
			# Flock was initialized again while this sign-in was on its way; the answer
			# itself was fine.
			if _session.was_replaced_by_a_new_client():
				_keep_for_the_same_player(result.value)
				out._complete(FlockSession.belongs_to_an_earlier_client("Signing in"))
				return
			out._complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"Sign-in succeeded but the response carried no access token."))
			return
		if _end_local_players_signed_in_as.is_valid():
			_end_local_players_signed_in_as.call(_session.player_id())
		out._complete(FlockResult.success(_announce(method)))

	if request.is_done() and request.result != null:
		on_done.call(request.result)
		return out
	request.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


func _keep_for_the_same_player(response: Variant) -> void:
	if _keep_tokens_for_the_same_player.is_valid() and typeof(response) == TYPE_DICTIONARY:
		_keep_tokens_for_the_same_player.call(response)


## Raises [signal FlockEvents.signed_in] and answers what it carries.
func _announce(method: String) -> FlockAuthInfo:
	var info := FlockAuthInfo.make(_session.player_id(), method)
	_events._raise(_events.signed_in, [info])
	return info


func _finish_restore(out: FlockRequest, restored: bool) -> void:
	_events._raise(_events.sign_in_restored, [restored])
	out._complete(FlockResult.success(restored))


## Turns a `PlayerAccountsResponse` into the typed list, or passes the failure
## through — the linking counterpart to [method _authenticate].
##
## [b]An absent or non-array `accounts` member is a failure, not an empty
## list.[/b] The API declares it required, so its absence means the SDK misread
## the response — and reporting that as an empty list would show a game an
## account with no way into it, which is the one thing this surface must never
## get wrong. An `accounts` array that is genuinely empty is a different matter
## and passes through as the empty list it is.
## [param changed] is raised with [param provider] once the response has been
## read, and only on success — a link that failed must not tell a game the
## account changed. [method list_linked_accounts] passes no signal, because
## reading the list is not a change.
## [param out] is the handle a link or unlink hands the game, made first so its
## send can stop once the game cancels it: see [method _send].
func _accounts_from(
	request: FlockRequest, changed: Signal = Signal(), provider: String = "",
	out: FlockRequest = null
) -> FlockRequest:
	if out == null:
		out = FlockRequest.new()

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return

		var accounts: Variant = null
		if typeof(result.value) == TYPE_DICTIONARY:
			accounts = (result.value as Dictionary).get("accounts")
		if typeof(accounts) != TYPE_ARRAY:
			out._complete(FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"The server accepted the call but its response carried no account list."))
			return

		if not changed.is_null():
			_events._raise(changed, [provider])
		out._complete(FlockResult.success(FlockLinkedAccount.list_from(accounts)))

	if request.is_done() and request.result != null:
		on_done.call(request.result)
		return out
	request.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Reduces a `PlayerAuthActionResponse` to the `success` flag it carries.
##
## [b]An absent `success` is a success, and that is a real difference from the
## account list.[/b] The API declares `accounts` required, so its absence means a
## misread — but `success` is optional with a documented default of `true`, so a
## 200 that omits it is the server saying the action was performed. Treating the
## two the same way would invent a failure the API does not describe.
## [param out] is as [method _accounts_from] takes it.
func _auth_action(request: FlockRequest, out: FlockRequest = null) -> FlockRequest:
	if out == null:
		out = FlockRequest.new()

	var on_done := func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		var success: Variant = true
		if typeof(result.value) == TYPE_DICTIONARY:
			var reported: Variant = (result.value as Dictionary).get("success")
			if typeof(reported) == TYPE_BOOL:
				success = reported
		out._complete(FlockResult.success(success))

	if request.is_done() and request.result != null:
		on_done.call(request.result)
		return out
	request.completed.connect(on_done, CONNECT_ONE_SHOT)
	return out


## Whether a provider's credential is a JWT the SDK can read before sending.
##
## [b]Only the two that are.[/b] Google and Apple both send signed JWTs, so a
## malformed or already-expired one can be caught locally. A Steam session ticket
## is opaque hex and carries no claims — and a provider the server learns about
## later is unknown by construction, which is why this asks for membership rather
## than excluding Steam by name.
static func _expects_jwt(provider: String) -> bool:
	return provider == FlockAuthInfo.METHOD_GOOGLE or provider == FlockAuthInfo.METHOD_APPLE


## Why a credential cannot be worth sending, or "" when it is.
##
## [b]Checked locally because the server cannot tell you.[/b] Every reason a
## provider credential is refused collapses into one `player.oauth_failed`, so a
## token that was merely stale costs a round trip and returns a message that
## names nothing. The two failures the SDK [i]can[/i] identify without a key are
## worth naming here instead.
##
## [b]Unreadable is not invalid.[/b] [method FlockJwt.is_expired] reports "not
## expired" when it cannot read a claim, and that asymmetry is kept deliberately:
## refusing a token the SDK merely failed to parse would block a sign-in the
## server would have accepted, which is far worse than spending one request.
static func _credential_problem(credential: String, provider: String) -> String:
	if not _expects_jwt(provider):
		return ""
	if credential.split(".").size() != 3:
		return ("This does not look like a %s ID token — a JWT has three dot-separated segments. "
			+ "An OAuth *access* token is the usual mix-up; this route needs the ID token.") % [provider]
	if FlockJwt.is_expired(credential):
		return ("This %s token has already expired. Provider tokens are short-lived — "
			+ "request a fresh one at sign-in rather than caching one.") % [provider]
	return ""


## The provider segment is part of the path, so an empty one would silently
## address a different route rather than being rejected as a bad argument.
func _no_provider(action: String) -> FlockRequest:
	return FlockRequest._failed(
		FlockError.INVALID_ARGUMENT,
		"A provider is required to %s an account — one of the API's login types, " % [action]
		+ "e.g. FlockAuthInfo.METHOD_GOOGLE or FlockAuthInfo.METHOD_EMAIL.")


func _no_device_id() -> FlockRequest:
	return FlockRequest._failed(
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

	var problem := _credential_problem(credential, method)
	if not problem.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, problem)

	return _authenticate(_send(route, {field: credential}, {}, {}, false), method)


func _oauth_register(
	route: String, field: String, credential: String, display_name: String,
	method: String, label: String
) -> FlockRequest:
	if credential.is_empty():
		return _no_credential(label)

	var problem := _credential_problem(credential, method)
	if not problem.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, problem)

	var body := {field: credential}
	if not display_name.is_empty():
		body["name"] = display_name

	return _authenticate(_send(route, body, {}, {}, false), method)


func _no_credential(label: String) -> FlockRequest:
	return FlockRequest._failed(
		FlockError.INVALID_ARGUMENT,
		"A %s is required. Obtain it from the platform's own sign-in flow — the SDK sends the " % label
		+ "credential to Flock but does not acquire it.")
