class_name FlockMatchSearch
extends RefCounted

## The signed-in player's search for a match: in a queue alone, or with their
## party, until the server matches it or it ends another way.
##
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.find_match("duel").completed
## if result.ok:
##     var search: FlockMatchSearch = result.value
##     search.matched.connect(func(session: FlockMultiplayerSession) -> void: _start_game(session))
##     search.ended.connect(func(reason: String) -> void: print("search over: ", reason))
## [/codeblock]
##
## [b]A match hands back its session.[/b] The server seats the matched players
## in a session (a new one, hosted by the player who waited longest);
## [signal matched] carries it as the [FlockMultiplayerSession] the SDK keeps, the
## same object [method FlockMultiplayerProvider.get_my_session] answers, kept up
## to date and seated from then on. When the game's multiplayer settings create
## no session on a match, or the seat was lost before it could be read,
## [signal ended] with [constant END_MATCHED] comes alone and [member session]
## stays null.
##
## [b]A party searches as one.[/b] Its leader calls [method FlockParty.find_match];
## every member's game, the leader's too, hears the search through
## [signal FlockParty.search_started] and follows it to the same match. Any
## member's [method cancel] stops it for the whole party, and the server stops it
## when the party changes (a player joins, leaves or is removed, or it is
## disbanded).
##
## [b]The SDK keeps it.[/b] A player searches once at a time per game, and the
## search hears its changes in the background. While the server cannot send
## changes (busy, or out of reach) it is read again every
## [member FlockConfig.multiplayer_read_again_seconds].
##
## [b]Quitting cancels it:[/b] as the game closes, the SDK sends the cancel,
## waiting at most a second, so a player who has gone is not matched once it
## gets through (a Web export cannot send it; the server lets the search run out
## instead). Signing out cancels it too.
##
## [b]Signals arrive on a later frame[/b], with the search already up to date.

## Why a search ended: [member end_reason] and [signal ended]. An open set:
## compare with these constants and keep a default.
## The server matched it; [member session] holds the session it seated the player in.
const END_MATCHED := "matched"
## This game or, in a party, another member's game cancelled it.
const END_CANCELLED := "cancelled"
## No match formed within the queue's search timeout, set in the Flock dashboard
## (300 seconds by default).
const END_EXPIRED := "expired"
## The party changed while it searched: a player joined, left or was removed, the
## leader hosted a session for the party, or the party was disbanded or ended here.
## Its leader can search again.
const END_PARTY_CHANGED := "party_changed"
## The sign-in the search belonged to ended: a sign-out, another player signing
## in, the sign-in expiring, or [method FlockClient.initialize] running again.
const END_SIGNED_OUT := "signed_out"

## The server matched the search and seated the player in [param session].
## Raised just before [signal ended] with [constant END_MATCHED].
signal matched(session: FlockMultiplayerSession)
## The search stopped, raised once, with [param reason] one of the `END_`
## constants or a reason the server added. Its calls are refused from then on.
signal ended(reason: String)

## The search's id, one per player (in a party, each member's search has its own).
var id: String:
	get: return _id
	set(_value): _refuse_change("id")
## The queue it searches in.
var queue_id: String:
	get: return _queue_id
	set(_value): _refuse_change("queue_id")
## The party searching together, or empty for a search alone.
var party_id: String:
	get: return _party_id
	set(_value): _refuse_change("party_id")
## The session the match seated the player in, once matched; null until then,
## and when no session was read (see the class description).
var session: FlockMultiplayerSession:
	get: return _session
	set(_value): _refuse_change("session")

var _id: String = ""
var _queue_id: String = ""
var _party_id: String = ""
var _session: FlockMultiplayerSession = null

var _owner: WeakRef
## The signed-in player's sign-in when the search became theirs.
var _sign_in: FlockSession
var _sign_in_number: int = 0
## Set once, when the search ends.
var _end_reason: String = ""
## The loop's id for this search's listener, or 0.
var _listener_id: int = 0
## This game's cancel is on its way: readings change nothing meanwhile.
var _cancelling: bool = false
## Holds this search until its ending's signals have gone out on a later frame.
var _keep_alive_until_raised: FlockMatchSearch


## True once the search is no longer the player's here: its calls are then
## refused and it hears nothing more.
func has_ended() -> bool:
	return not end_reason().is_empty()


## Empty while the search runs; one of the `END_` constants (or a reason the
## server added) once it has ended. A search whose sign-in ended reads
## [constant END_SIGNED_OUT] at once, before [signal ended] reaches the game.
func end_reason() -> String:
	if not _end_reason.is_empty():
		return _end_reason
	if _sign_in == null or _sign_in._sign_in_number() != _sign_in_number \
			or _sign_in.was_replaced_by_a_new_client():
		return END_SIGNED_OUT
	return ""


## Stops searching; in a party, for every member. A match the server formed a
## moment before gives its seat up, so a player who cancelled is never put in a
## game. Completes with this [FlockMatchSearch], ended as [constant END_CANCELLED]
## (or as what ended it first: [constant END_EXPIRED], [constant END_PARTY_CHANGED]).
func cancel() -> FlockRequest:
	var owner: FlockMultiplayerProvider = _owner.get_ref() if _owner != null else null
	if owner == null:
		return FlockRequest._completed_with(FlockSession.belongs_to_an_earlier_client("Cancelling a search"))
	return owner._search_cancel(self)


# ── For the SDK's own use ────────────────────────────────────────────────────

static func _from_ticket(owner: FlockMultiplayerProvider, session: FlockSession, ticket: Dictionary) -> FlockMatchSearch:
	var made := FlockMatchSearch.new()
	made._owner = weakref(owner)
	made._sign_in = session
	made._sign_in_number = session._sign_in_number()
	made._id = str(ticket.get("id", ""))
	made._queue_id = str(ticket.get("queue_id", ""))
	made._party_id = str(ticket["party_id"]) if ticket.get("party_id") is String else ""
	return made


## Why [param ticket] says the search is over, or empty while it is queued.
## A matched ticket is over too; its session is read before the search ends.
static func _ending_in(ticket: Dictionary) -> String:
	match str(ticket.get("status", "")):
		"queued":
			return ""
		"cancelled":
			return END_PARTY_CHANGED if str(ticket.get("cancel_reason", "")) == "party_changed" else END_CANCELLED
		var other:
			return other


## Ends the search once, with [param reason]; a sign-in that ended reads as
## [constant END_SIGNED_OUT] whatever ended it. Raises [signal matched] first
## when it ended matched into a session, then [signal ended], on a later frame.
func _end(reason: String, seated_in: FlockMultiplayerSession = null) -> void:
	if not _end_reason.is_empty():
		return
	var signed_out := end_reason() == END_SIGNED_OUT
	_end_reason = END_SIGNED_OUT if signed_out else reason
	if _end_reason == END_MATCHED and seated_in != null:
		_session = seated_in
	_keep_alive_until_raised = self
	_raise_ending.call_deferred()


## A game that assigns a member the server sets is told it changes nothing.
func _refuse_change(member: String) -> void:
	push_error("[Flock] FlockMatchSearch.%s is read-only: the server sets it and the SDK keeps it up to date. The search changes only with cancel(), or ends on its own." % member)


func _raise_ending() -> void:
	if _end_reason == END_MATCHED and session != null:
		matched.emit(session)
	ended.emit(_end_reason)
	_keep_alive_until_raised = null
