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

## The fix a call needing a signed-in player gives when there is none. Empty
## means the general advice; a local player's session names its own sign-in.
var not_signed_in_fix: String = ""

## What a caller is told when the player it asked for is no longer signed in.
##
## [b]It must not say "sign in again".[/b] On a player change or a restored
## session somebody [i]is[/i] signed in, and the generic advice for this code
## suggests calling [method FlockAuthProvider.restore_sign_in] — which is one
## of the things that ends a sign-in this way in the first place.
const SIGN_IN_ENDED_MESSAGE := \
	"That player's sign-in ended before their token renewal was answered, so the answer was not used."
const EARLIER_CLIENT_FIX := (
	"Read the provider off Flock again rather than keeping hold of the one you had — Flock.auth, "
	+ "Flock.notifications and the rest all answer for the client in use now. The player's saved "
	+ "sign-in was left alone, so Flock.auth.restore_sign_in() picks them straight back up."
)
const SIGN_IN_ENDED_FIX := \
	"Nothing needs doing: whoever is signed in now is unaffected, and their own tokens are untouched. " + \
	"If you asked for this renewal yourself and still want one, ask again and it will renew the player signed in now."

## How many times the access token has been replaced, whatever replaced it.
##
## [b]Not a thread guard.[/b] Nothing here can interleave two callers between the
## check and the assignment, so [method refresh] collapses to a null check. This
## counter answers a different question that does still arise: a request already
## in flight with the [i]old[/i] token can come back 401 after a renewal has
## completed, and must be sent again with the new token rather than renewing a
## second time.
var _times_token_changed: int = 0

## Set once the client was built again and this session let go. Never set by a
## sign-out, which is the other way a session ends with no tokens.
var _was_replaced_by_a_new_client: bool = false

## How many times a player has signed in on this session.
##
## [b]A renewal does not move it[/b] — that is the whole difference from
## [member _times_token_changed], and the reason both are kept. That one answers
## "has the token changed since I sent this"; this one answers "is the player I
## sent it for still the one signed in". A sign-in, a sign-out, a restored session
## that is somebody else's, and this session being replaced each move it on.
## [b]Never the same in two sessions of one process[/b]: a party made under one
## session must not pass for a sign-in of the session a token store swap or a
## re-initialize put in its place.
var _times_signed_in: int = _next_sign_in_number()

static var _sign_ins_in_this_process: int = 0


static func _next_sign_in_number() -> int:
	_sign_ins_in_this_process += 1
	return _sign_ins_in_this_process

## The renewal currently in flight, or null. A second caller attaches to this
## handle instead of starting another exchange.
## Every refresh token this process has sent and not yet had answered, each with
## the exchange that sent it.
##
## [b]Shared on purpose, and the only thing here that is.[/b]
## [member _refresh_in_flight] cannot cover this: calling
## [method FlockClient.initialize] again builds a new session over the same saved
## file, so the new one reads the pair the old one is at that moment renewing and
## sends the same refresh token a second time. The server rotates on the first
## answer and refuses the second, and that refusal ended a sign-in nothing was
## wrong with — after the first leg had already written a working pair to disk,
## which the refusal then deleted. A session that finds its own token here waits
## for that answer and takes the pair it saved instead of sending it again.
static var _renewals_on_their_way: Dictionary = {}

var _refresh_in_flight: FlockRequest = null

## The sign-in [member _refresh_in_flight] was sent for. Read only while that
## handle is set, and the two are written and cleared together.
var _refresh_in_flight_sign_in: int = 0

## The hash of the API key the transport carried when this session was built. The
## transport is shared with whatever session replaces this one, so its key can
## change under a session that is still waiting for an answer.
var _api_key_hash_when_built: String = ""


func _init(http: FlockHttpClient, events: FlockEvents, store: FlockTokenStore) -> void:
	_http = http
	_events = events
	_store = store
	_api_key_hash_when_built = _api_key_hash()


# ── State ────────────────────────────────────────────────────────────────────

func is_signed_in() -> bool:
	return not _access_token.is_empty()


func player_id() -> String:
	return _player_id


func auth_method() -> String:
	return _auth_method


## How many times the access token has been replaced. [b]For the SDK's own use[/b]
## — [FlockProviderBase] reads it before a call and again after a rejection, to
## tell a token that was already stale when the call went out from one replaced
## while the call was in flight.
func _token_change_count() -> int:
	return _times_token_changed


## The sign-in this session is on. [b]For the SDK's own use[/b]: it exists so a
## renewal, and a call being sent a second time, can tell whether the player they
## were made for is still the one signed in. Not a number a game has any use for.
func _sign_in_number() -> int:
	return _times_signed_in


func store() -> FlockTokenStore:
	return _store


## True when the access token's own `exp` claim says it has passed.
##
## An unreadable expiry reports false — see [method FlockJwt.is_expired] for why
## that is the cheaper mistake.
func is_access_token_expired() -> bool:
	return FlockJwt.is_expired(_access_token)


# ── Transitions ──────────────────────────────────────────────────────────────

## Adopts the tokens from a successful login or register response, and persists
## them. [b]This starts a new sign-in[/b] and moves [member _sign_in_number] on.
##
## A renewal takes its tokens through [method _take_tokens] instead, because the
## player stays signed in across one.
##
## Returns false when the response did not carry what a session needs, so a
## caller reports a failure rather than a half-signed-in state.
func adopt(response: Variant, method: String = "") -> bool:
	if _was_replaced_by_a_new_client:
		return false
	if not _take_tokens(response, method, "", _pair_in_force()):
		return false
	_times_signed_in = _next_sign_in_number()
	return true


## Takes the tokens another sign-in of the same player was just given, keeping
## this sign-in going: the server keeps one sign-in per player, so the pair this
## session held has just stopped working. Not a new sign-in, so a renewal already
## on its way for this one still belongs to it.
func take_handed_over_tokens(response: Variant) -> bool:
	if _was_replaced_by_a_new_client:
		return false
	return _take_tokens(response, "", _player_id, _pair_in_force())


## The pair this session held before another sign-in of the same player replaced it.
## Two sign-ins whose answers arrive out of order leave the older pair in force, which
## the server refuses, while this is the one it still takes: a refused renewal tries it
## once. Saved with the sign-in, as the next renewal is often a later launch's. Emptied by
## every other change of tokens.
var _pair_held_before: Dictionary = {}


func _pair_in_force() -> Dictionary:
	if _refresh_token.is_empty():
		return {}
	return {FlockTokenStore.KEY_PLAYER_ID: _player_id, FlockTokenStore.KEY_ACCESS_TOKEN: _access_token,
		FlockTokenStore.KEY_REFRESH_TOKEN: _refresh_token}


## Saves the tokens another sign-in was just given over the saved ones, when those are
## the same player's and that sign-in was made with the API key in force. For a sign-in
## nobody here keeps (its local player was removed, or Flock was initialized again): the
## server has just replaced the saved pair, and restoring it would sign the player out.
func _save_over_the_same_players_tokens(response: Dictionary, api_key_hash: String) -> void:
	if api_key_hash != _api_key_hash():
		return
	var saved := _store.read_tokens()
	if saved.is_empty() or str(saved.get(FlockTokenStore.KEY_API_KEY_HASH, "")) != api_key_hash \
			or saved.get(FlockTokenStore.KEY_PLAYER_ID) != response.get(FlockTokenStore.KEY_PLAYER_ID):
		return
	var held := {FlockTokenStore.KEY_PLAYER_ID: saved[FlockTokenStore.KEY_PLAYER_ID]}
	for key in [FlockTokenStore.KEY_ACCESS_TOKEN, FlockTokenStore.KEY_REFRESH_TOKEN]:
		if str(response.get(key, "")).is_empty():
			return
		held[key] = saved.get(key, "")
		saved[key] = response[key]
	saved[FlockTokenStore.KEY_HELD_BEFORE] = held
	_store.write_tokens(saved)


## Takes the tokens from a response without starting a new sign-in.
##
## Everything a sign-in does to the session except moving the sign-in number: the
## player id, the pair, the bearer, the stored copy and
## [member _times_token_changed], which moves on every token change, a renewal
## included.
func _take_tokens(response: Variant, method: String, only_for_player: String = "",
		held_before: Dictionary = {}) -> bool:
	if typeof(response) != TYPE_DICTIONARY:
		return false

	var access := str(response.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return false

	var answered_for := str(response.get(FlockTokenStore.KEY_PLAYER_ID, _player_id))
	# A renewal names the player it was sent for, and an answer naming another one
	# is not this session's to take — whatever crossed them, a shared proxy or the
	# server. Taking it would change who the session is with no sign-in raised,
	# and write that player's pair into this one's save.
	if not only_for_player.is_empty() and answered_for != only_for_player:
		return false

	_pair_held_before = held_before if held_before.get(FlockTokenStore.KEY_PLAYER_ID) == answered_for else {}
	_player_id = answered_for
	_access_token = access
	_refresh_token = str(response.get(FlockTokenStore.KEY_REFRESH_TOKEN, _refresh_token))
	if not method.is_empty():
		_auth_method = method

	_times_token_changed += 1
	_http.set_bearer(_access_token)
	# A renewal while this sign-in signs out must not write back the save it deleted.
	if only_for_player.is_empty() or _times_signed_in != _sign_in_not_saved:
		_persist()
	return true


## Drops the session locally [b]and deletes the saved one[/b]. Does not call the
## server — [method revoke] is the caller's job when the server should be told.
func clear() -> void:
	forget_tokens_in_memory()
	_store.clear_tokens()


## The sign-in whose save [method delete_saved_sign_in] deleted, or 0.
var _sign_in_not_saved: int = 0


## Deletes the saved sign-in and keeps the tokens in memory, for a sign-out that still
## needs them to release what the player holds and to revoke the token. A renewal of
## this sign-in is not saved again, so a game that quits before the sign-out ends does
## not restore the player on its next launch.
func delete_saved_sign_in() -> void:
	_sign_in_not_saved = _times_signed_in
	_store.clear_tokens()


## Ends the sign-in in memory and leaves the saved one where it is.
##
## Used when the client replaces this session — a new initialization, or a token
## store swapped in. The sign-in is over as far as this object is concerned, so a
## renewal still on its way is discarded when it answers instead of writing its
## tokens onto the session that replaced this one, through the transport and the
## store they share. The saved sign-in is deliberately kept: restoring it is how
## the session that replaces this one picks the player back up.
## Pass [code]true[/code] for [param replaced_by_a_new_client] when the client
## itself was built again, so a provider the game kept from before that call can
## be told what really happened rather than being told to sign in.
func forget_tokens_in_memory(replaced_by_a_new_client: bool = false) -> void:
	if replaced_by_a_new_client:
		_was_replaced_by_a_new_client = true
	_pair_held_before = {}
	_player_id = ""
	_access_token = ""
	_refresh_token = ""
	_auth_method = ""
	_times_token_changed += 1
	_times_signed_in = _next_sign_in_number()
	_http.clear_bearer()


## True when this session was let go because the client was built again, rather
## than because the player signed out.
##
## The two are identical from the outside — no tokens, no player — and a game
## that kept hold of a provider from before that call is holding a piece of the
## client that has been replaced. Every call it makes refuses for want of a
## sign-in, while the player is signed in perfectly well on the client that
## replaced it, so "sign in first" would send the developer somewhere that cannot
## help. This is what lets the refusal say which of the two it is.
func was_replaced_by_a_new_client() -> bool:
	return _was_replaced_by_a_new_client


## Loads a persisted session into memory without validating it.
##
## Returns false when there is nothing usable stored. A restored access token may
## already be expired — that is [FlockAuthProvider]'s problem to resolve, not
## this method's, which is why nothing here calls the network.
func restore_from_store() -> bool:
	# A session the client replaced shares the transport with the one that
	# replaced it. Restoring here would put the earlier environment's token on
	# that transport under whoever is signed in now, so every later call would go
	# out as the earlier player while the SDK reported the current one.
	if _was_replaced_by_a_new_client:
		return false
	var stored := _store.read_tokens()
	if stored.is_empty():
		return false

	var access := str(stored.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return false

	# Only under the API key it was made with: another key may be another game's, whose
	# player every call would then go out as. (A game can hold several keys, so rotating
	# keys signs its players in once more.) The default store is encrypted with the key
	# and already cannot read another key's file; this holds for every store a game can
	# hand in. The address is not part of it: a backend moved to a new address keeps its
	# players.
	var saved_key_hash := str(stored.get(FlockTokenStore.KEY_API_KEY_HASH, ""))
	if saved_key_hash.is_empty():
		push_warning("[Flock] The saved sign-in carries no API key hash, so it was not restored: it was "
			+ "saved by an earlier version, or the game's FlockTokenStore did not keep every member it was given. "
			+ "Fix: save the dictionary write_tokens() receives whole, then sign the player in again.")
		return false
	if saved_key_hash != _api_key_hash():
		push_warning("[Flock] The saved sign-in was made with another FlockConfig.api_key, so it was not "
			+ "restored. Fix: sign the player in again under this key.")
		return false

	var restored_player := str(stored.get(FlockTokenStore.KEY_PLAYER_ID, ""))
	var restored_refresh := str(stored.get(FlockTokenStore.KEY_REFRESH_TOKEN, ""))

	# Restoring the pair this session is already on is not a new sign-in, and
	# calling it one would do real harm: a renewal already on its way would stop
	# being this sign-in's, so the next caller would send the same refresh token a
	# second time. The server answers one of the two and refuses the other, and
	# that refusal would end a sign-in nothing was wrong with. Restoring anyone
	# else's pair is a sign-in of its own and does move the number.
	var same_sign_in := not _player_id.is_empty() \
		and restored_player == _player_id \
		and restored_refresh == _refresh_token

	var held_before: Variant = stored.get(FlockTokenStore.KEY_HELD_BEFORE)
	_pair_held_before = held_before if typeof(held_before) == TYPE_DICTIONARY \
		and held_before.get(FlockTokenStore.KEY_PLAYER_ID) == restored_player \
		and not str(held_before.get(FlockTokenStore.KEY_REFRESH_TOKEN, "")).is_empty() else {}
	_player_id = restored_player
	_access_token = access
	_refresh_token = restored_refresh
	_auth_method = str(stored.get(FlockTokenStore.KEY_AUTH_METHOD, ""))
	_times_token_changed += 1
	if not same_sign_in:
		_times_signed_in = _next_sign_in_number()
	_http.set_bearer(_access_token)
	return true


# ── Refresh ──────────────────────────────────────────────────────────────────

## Exchanges the refresh token for a new access token.
##
## [b]One renewal at a time.[/b] Callers that ask at once share one exchange: the
## second finds the one in flight and attaches to it. No lock is involved, because
## nothing here can interleave two callers between the check and the assignment.
##
## [b]Scoped to one sign-in.[/b] The renewal remembers which sign-in it was sent
## for, and an answer that lands after that player signed out, was swapped for
## another or was replaced by a restored session is discarded: it takes no tokens,
## clears nothing and raises nothing. Without that, one player's renewal would
## sign them back in over the player who is here now, and a refusal of their token
## would sign the player who is here now out.
##
## [b]Only the server refusing the token ends the sign-in[/b] — its refusal code,
## or a 401 carrying none, which means that refresh token will never work again.
## Then, and only then, the session is cleared and
## [signal FlockEvents.sign_in_expired] is raised, because
## leaving dead tokens in place would make every later call fail one at a time
## instead of telling the game once that the player must sign in again. While the
## player is signing out, the sign-out ends the sign-in instead, with no expiry raised. Every
## other failure keeps the session: a request that never arrived, a server that is
## busy or restarting, a rate limit, and anything that answered in the server's
## place all pass, and the call can be made again.
func refresh() -> FlockRequest:
	return _refresh_for_sign_in(_times_signed_in)


## Renews the tokens of sign-in [param for_sign_in_number] and of no other: once
## that sign-in has ended it fails without sending anything.
##
## [b]For the SDK's own use.[/b] A caller that read the sign-in number before it
## sent a request passes that number back here, so a renewal it asks for after a
## 401 cannot be spent on whoever signed in meanwhile.
func _refresh_for_sign_in(for_sign_in_number: int,
		may_take_a_newer_saved_sign_in: bool = true) -> FlockRequest:
	if _was_replaced_by_a_new_client:
		return FlockRequest._completed_with(belongs_to_an_earlier_client("Renewing a token"))
	if for_sign_in_number != _times_signed_in:
		return FlockRequest._completed_with(_sign_in_ended())

	if _refresh_token.is_empty() or _player_id.is_empty():
		return FlockRequest._failed(
			FlockError.NOT_SIGNED_IN,
			"There is no refresh token to use. Sign in before refreshing.")

	# Only a renewal for the player signed in now may be shared. One still in
	# flight for a sign-in that has ended will be discarded when it answers, so a
	# caller attaching to it would be handed a failure for someone else's player.
	if _refresh_in_flight != null and _refresh_in_flight_sign_in == for_sign_in_number:
		return FlockRequest._following(_refresh_in_flight)

	# Another session of this process already sent this exact refresh token and is
	# waiting for the answer. Sending it a second time gets one leg refused, and
	# that refusal would end a sign-in that is perfectly healthy.
	var already_sent: FlockRequest = _renewals_on_their_way.get(_refresh_token, null)
	if already_sent != null and may_take_a_newer_saved_sign_in:
		return _carry_on_once_the_token_is_answered(
			already_sent, for_sign_in_number, _refresh_token)

	var shared := FlockRequest.new()
	var sent_refresh_token := _refresh_token
	_refresh_in_flight = shared
	_refresh_in_flight_sign_in = for_sign_in_number
	_renewals_on_their_way[sent_refresh_token] = shared

	var inner := _http.send("refresh_player_token", {
		FlockTokenStore.KEY_PLAYER_ID: _player_id,
		FlockTokenStore.KEY_REFRESH_TOKEN: sent_refresh_token,
	})
	_settle_refresh(shared, inner, for_sign_in_number, sent_refresh_token, _player_id)

	# Even the caller that started it gets a handle of its own. The exchange's own
	# handle is never handed out, because a game that cancels the renewal it asked
	# for would otherwise complete the exchange every other caller is waiting on,
	# and they would each read their renewal as cancelled.
	return FlockRequest._following(shared)


## Waits for the answer to a refresh token another session already sent, then
## carries on with the pair that answer saved.
##
## Falls through to sending after all when there is no newer saved pair to take:
## the token this session holds is then the only one it has, and the server's
## answer is what says whether the sign-in is really over.
func _carry_on_once_the_token_is_answered(already_sent: FlockRequest,
		for_sign_in_number: int, sent_refresh_token: String) -> FlockRequest:
	var out := FlockRequest.new()
	var settle := func(_answer: FlockResult) -> void:
		if for_sign_in_number != _times_signed_in:
			out._complete(_sign_in_ended())
			return
		if _take_a_newer_saved_sign_in(sent_refresh_token):
			_events._raise(_events.sign_in_renewed)
			out._complete(FlockResult.success())
			return
		var sending := _refresh_for_sign_in(for_sign_in_number, false)
		_when_sending_is_done(sending, out)
	if already_sent.is_done() and already_sent.result != null:
		settle.call(already_sent.result)
		return out
	already_sent.completed.connect(settle, CONNECT_ONE_SHOT)
	return out


func _when_sending_is_done(sending: FlockRequest, out: FlockRequest) -> void:
	if sending.is_done() and sending.result != null:
		out._complete(sending.result)
		return
	sending.completed.connect(
		func(result: FlockResult) -> void: out._complete(result), CONNECT_ONE_SHOT)


## Takes the saved pair when it is this player's and is not the pair that was just
## sent — so another session, or another run of the game, renewed this sign-in
## while this one was asking. The sign-in carries on; it was never in trouble.
func _take_a_newer_saved_sign_in(sent_refresh_token: String) -> bool:
	var saved := _store.read_tokens()
	if saved.is_empty():
		return false
	var saved_refresh := str(saved.get(FlockTokenStore.KEY_REFRESH_TOKEN, ""))
	if saved_refresh.is_empty() or saved_refresh == sent_refresh_token:
		return false
	if str(saved.get(FlockTokenStore.KEY_PLAYER_ID, "")) != _player_id:
		return false
	if str(saved.get(FlockTokenStore.KEY_API_KEY_HASH, "")) != _api_key_hash():
		return false
	var access := str(saved.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return false
	_pair_held_before = {}
	_access_token = access
	_refresh_token = saved_refresh
	_times_token_changed += 1
	_http.set_bearer(_access_token)
	# Deliberately not persisted: this pair came off the save, so writing it back
	# could only overwrite something newer that arrived in between.
	return true


func _settle_refresh(out: FlockRequest, inner: FlockRequest, for_sign_in_number: int,
		sent_refresh_token: String, sent_for_player: String) -> void:
	if inner.is_done() and inner.result != null:
		_finish_refresh(out, inner.result, for_sign_in_number, sent_refresh_token, sent_for_player)
		return
	inner.completed.connect(
		func(result: FlockResult) -> void:
			_finish_refresh(out, result, for_sign_in_number, sent_refresh_token, sent_for_player),
		CONNECT_ONE_SHOT)


func _finish_refresh(out: FlockRequest, result: FlockResult, for_sign_in_number: int,
		sent_refresh_token: String, sent_for_player: String) -> void:
	# Released by the renewal that registered it, and only that one. A late answer
	# must not release the handle a newer renewal put here, or the next caller
	# would start a second exchange while that one is still on its way.
	if _refresh_in_flight == out:
		_refresh_in_flight = null
		_refresh_in_flight_sign_in = 0
	# Released by the exchange that registered it, and before anything is
	# announced: a session waiting on this token is answered on a later frame, so
	# whatever this one saves is already on disk by the time it looks.
	if _renewals_on_their_way.get(sent_refresh_token, null) == out:
		_renewals_on_their_way.erase(sent_refresh_token)

	# The player this was sent for is gone — signed out, swapped for another,
	# replaced by somebody else's restored session, or this whole session replaced
	# by a new initialization. Taking these tokens would sign that player back in
	# over whoever is here now, and clearing on a refusal would sign the player who
	# is here now out over a token that was never theirs. So nothing is taken,
	# nothing is cleared and no event is raised — but the pair that came back is
	# live, and the one that was sent is already dead on the server, so it is
	# written wherever that dead one is still saved.
	if for_sign_in_number != _times_signed_in:
		_save_renewed_pair_where_the_sent_one_is_saved(result, sent_refresh_token)
		# Only a renewal that was actually answered ended with nothing to do. One
		# that timed out, 500ed or never left the device is reported as what it
		# was: "the sign-in ended, nothing needs doing" would name a cause that is
		# not the cause, and hide an outage the caller may need to see. A refusal
		# is answered too: the sign-out reached the server first and retired the
		# token, so it is the same ended sign-in, not a fault to act on.
		var answered := result.ok or (result.error != null and _is_token_refused(result.error))
		out._complete(_sign_in_ended() if answered else result)
		return

	# Tokens handed over while this renewal was on its way are the newer pair the
	# server gave this player; the renewal's answer must not overwrite them.
	if result.ok and _refresh_token != sent_refresh_token:
		out._complete(FlockResult.success())
		return

	if result.ok and _take_tokens(result.value, "", sent_for_player):
		_events._raise(_events.sign_in_renewed)
		out._complete(FlockResult.success())
		return

	# Only the server refusing the token ends the sign-in. A request that never
	# arrived is no proof the session is dead, and neither is the server being
	# busy, restarting or rate limiting, nor a gateway or a captive portal
	# answering in its place.
	if result.error != null and _is_token_refused(result.error):
		# The save may already hold the pair another session's renewal rotated
		# this very token to. Clearing would then delete a working sign-in, and
		# the player did nothing wrong — so they carry on with it instead.
		if _take_a_newer_saved_sign_in(sent_refresh_token):
			_events._raise(_events.sign_in_renewed)
			out._complete(FlockResult.success())
			return
		if not _pair_held_before.is_empty():
			_take_tokens(_pair_held_before, "", sent_for_player)
			_when_sending_is_done(_refresh_for_sign_in(for_sign_in_number), out)
			return
		if for_sign_in_number == _sign_in_not_saved:
			# The player is signing out, which ends the sign-in and says so itself. The dead
			# token goes, so the calls the sign-out still makes ask for no other renewal.
			_refresh_token = ""
			out._complete(_sign_in_ended())
			return
		clear()
		_events._raise(_events.sign_in_expired)

	out._complete(result if not result.ok else FlockResult.fail(
		FlockError.INVALID_RESPONSE, "Refresh response carried no access token"))


## The refusal every call on a session the client replaced is given.
##
## Shared with [FlockProviderBase] so a game meets one answer whichever way it
## reaches a piece of a client that has been rebuilt — a provider it kept, a
## renewal, a restore or a sign-out.
static func belongs_to_an_earlier_client(action: String) -> FlockResult:
	return FlockResult.failure(FlockError.make(
		FlockError.NOT_SIGNED_IN,
		("%s needs a signed-in player, and this part of the SDK belongs to an earlier client: "
			+ "Flock was initialized again, which ended that client's sign-in.") % [action]
		).with_fix(EARLIER_CLIENT_FIX))


## Empties [member _renewals_on_their_way]. For tests only: it is static, so one
## test's leftover token would otherwise make the next test wait for an answer
## that is never coming.
static func _forget_every_renewal_on_its_way() -> void:
	_renewals_on_their_way.clear()


## The failure a caller is given when the player it asked to renew is no longer
## the one signed in. It carries its own fix, so the generic advice for this code
## — which tells the game to sign in or restore a session — is never what the
## developer reads here.
static func _sign_in_ended() -> FlockResult:
	var error := FlockError.make(FlockError.NOT_SIGNED_IN, SIGN_IN_ENDED_MESSAGE)
	error.fix = SIGN_IN_ENDED_FIX
	return FlockResult.failure(error)


## The one code `/v1/player/token/refresh` answers when it refuses the token. Read
## off the backend on 2026-11-15: three raise paths, every one of them this.
const REFRESH_TOKEN_REFUSED_CODE := FlockError.PLAYER_INVALID_REFRESH_TOKEN

## Every code that means this refresh token will never work again.
##
## An inclusion list on purpose: a code that is not here keeps the sign-in, so a
## cause nobody has met yet errs towards leaving a working token alone. The first
## is the route's own; `request.unauthorized` is the framework's code for a 401 it
## raised without one; the last is what this SDK falls back to when a 401 carried no
## code at all. No 403 is here: the route never answers one, so a 403 came from
## something in front of the server, and the token is kept and renewed later.
const CODES_THAT_RETIRE_A_REFRESH_TOKEN := [
	REFRESH_TOKEN_REFUSED_CODE,
	FlockError.REQUEST_UNAUTHORIZED,
	FlockError.UNAUTHORIZED,
]

## The 401s the backend raises before any handler runs — about the game's own API
## key, with the player's token never read. A renewal cannot help with either, and
## neither says anything about the player's sign-in.
const CODES_THAT_ARE_THE_GAMES_OWN_SETUP := [FlockError.GAME_MISSING_API_KEY, FlockError.GAME_INVALID_API_KEY]


## True when the server itself refused the refresh token — the one answer that
## means the token will never work again.
##
## [b]Matched on the code, not the status.[/b] Every client route passes the
## backend's API-key check before its own handler, and a missing or wrong key is a
## 401 of its own with the player's token never read. Keying on the status alone
## therefore signed out every player on the device and deleted their saved sign-in
## because a build shipped with a stale key — and fixing the key could not bring
## them back, because the save was gone. A 401 carrying no code at all is still read
## as a refusal: there is nothing to tell it apart by.
##
## [b]Deliberately narrow.[/b] Everything else leaves the token alone, because
## throwing away a refresh token that is still good signs a player out over an
## outage that would have passed. A backend restart answering 503, a rate limit
## answering 429, a gateway answering 502 and a captive portal answering a login
## page with a 200 would otherwise each end every lapsed player's sign-in at once.
static func _is_token_refused(error: FlockError) -> bool:
	if error.code in CODES_THAT_RETIRE_A_REFRESH_TOKEN:
		return true
	# A 401 carrying no code at all: there is nothing to tell it apart by, so it is
	# read as a refusal.
	return error.code.is_empty() and error.status == 401


## Writes the renewed pair into the saved sign-in, when that save still holds the
## exact pair this renewal was sent with.
##
## The server rotates both tokens as it answers, so the pair that was sent stops
## working the moment the answer exists. Usually that does not matter, because the
## thing that ended the sign-in also cleared the save (a sign-out) or replaced it
## (another player signing in). The case that does matter is a sign-in ended with
## the save left behind — this session replaced by a new initialization, say:
## there the save still names that player and still holds the now-dead token, so
## the next launch would restore it, be refused, and sign the player out. Writing
## the live pair there costs nothing and keeps that launch working.
##
## The save having the exact token that was sent is the whole condition: anything
## else means somebody has written over it since, and theirs is the pair to keep.
func _save_renewed_pair_where_the_sent_one_is_saved(
		result: FlockResult, sent_refresh_token: String) -> void:
	if not result.ok or sent_refresh_token.is_empty():
		return
	if typeof(result.value) != TYPE_DICTIONARY:
		return

	var renewed: Dictionary = result.value
	var access := str(renewed.get(FlockTokenStore.KEY_ACCESS_TOKEN, ""))
	if access.is_empty():
		return

	# Flock was initialized again with another API key, so the save may now be that
	# key's player. Not even read: the default store cannot decrypt another key's file
	# and deletes it, which would sign that player out.
	if _api_key_hash() != _api_key_hash_when_built:
		return

	var saved := _store.read_tokens()
	if saved.is_empty():
		return
	if str(saved.get(FlockTokenStore.KEY_REFRESH_TOKEN, "")) != sent_refresh_token:
		return

	_store.write_tokens({
		FlockTokenStore.KEY_PLAYER_ID: str(saved.get(FlockTokenStore.KEY_PLAYER_ID, "")),
		FlockTokenStore.KEY_ACCESS_TOKEN: access,
		FlockTokenStore.KEY_REFRESH_TOKEN: str(
			renewed.get(FlockTokenStore.KEY_REFRESH_TOKEN, sent_refresh_token)),
		FlockTokenStore.KEY_AUTH_METHOD: str(saved.get(FlockTokenStore.KEY_AUTH_METHOD, "")),
		FlockTokenStore.KEY_API_KEY_HASH: str(saved.get(FlockTokenStore.KEY_API_KEY_HASH, "")),
	})


func _persist() -> void:
	var tokens := {
		FlockTokenStore.KEY_PLAYER_ID: _player_id,
		FlockTokenStore.KEY_ACCESS_TOKEN: _access_token,
		FlockTokenStore.KEY_REFRESH_TOKEN: _refresh_token,
		FlockTokenStore.KEY_AUTH_METHOD: _auth_method,
		FlockTokenStore.KEY_API_KEY_HASH: _api_key_hash(),
	}
	if not _pair_held_before.is_empty():
		tokens[FlockTokenStore.KEY_HELD_BEFORE] = _pair_held_before
	_store.write_tokens(tokens)


## The API key this session's sign-ins are made with, as the hash saved beside them.
func _api_key_hash() -> String:
	return _http.api_key.strip_edges().sha256_text().substr(0, 16)
