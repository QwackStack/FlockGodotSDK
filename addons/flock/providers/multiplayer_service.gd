class_name FlockMultiplayerProvider
extends FlockProviderBase

## Parties, sessions, matchmaking and connecting players directly — reached as `Flock.multiplayer_service`.
##
## [b]Named [code]multiplayer_service[/code] because [code]multiplayer[/code] is
## taken:[/b] the `Flock` autoload is a [Node], and every node already has the
## engine's own [member Node.multiplayer].
##
## The party, session and search a player holds hear their changes in the
## background, through one held call to the server shared by all three, and only
## while the player holds one of them.
##
## [b]Parties.[/b] A player is in one party at a time per game:
## [method create_party] makes one and leads it, [method join_party] joins one by
## its invite code, and [method get_my_party] finds the player's party after a
## restart. Each hands back the same [FlockParty] for as long as it is the
## player's; its own calls leave, remove players, hand over leadership, update
## and disband it.
##
## [b]Sessions.[/b] A player holds one seat at a time per game:
## [method host_session] opens one with 2 to 16 seats, [method join_session]
## takes a seat by its join code, and [method get_my_session] finds the seat
## after a restart. Each hands back the same [FlockMultiplayerSession] for as long
## as the seat is the player's; the SDK keeps the seat with heartbeats at the
## interval the server sets. [b]Sessions are private[/b] unless the host makes them
## public ([FlockSessionSettings]): only the host reads a private session's join
## code, and hands it out. A public one is listed by [method browse_sessions] and
## joined with [method join_session_by_id]; [method quick_join] seats the player
## in one, or hosts one.
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.join_session("k7q2xm").completed
## if result.ok:
##     var session: FlockMultiplayerSession = result.value
##     print(session.players.size(), " players, hosted by ", session.host_player_id)
## [/codeblock]
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.join_party("k7q2xm").completed
## if result.ok:
##     var party: FlockParty = result.value
##     print(party.members.size(), " players, led by ", party.leader_player_id)
## [/codeblock]

## A reading overtaken this many times in a row means the party or session is changing
## faster than it can be read.
const _MOST_READS_WHILE_IT_CHANGES := 5
## The most players a session seats.
const _MOST_SEATS := 16

## The background updates the party, session and search objects listen to.
var _live_updates: FlockLiveUpdates
## [member FlockConfig.multiplayer_read_again_seconds].
var _read_again_every_seconds: float = 10.0

## The player's party, or null. The one owner of it: at most one per sign-in.
var _party: FlockParty
## Readings are numbered as they are sent: the number, not the order answers
## arrive in, says which is newer. Readings numbered at or below
## [member _reads_settled_through] change nothing when they land.
var _reads_sent: int = 0
var _reads_settled_through: int = 0
## A leave or disband on its way, and the party it is for: a reading that finds
## the player out of that party is its doing, not a removal.
var _ending_party_id: String = ""
var _ending_reason: String = ""
## Why the server said the held party ended (an update), and for which party.
var _heard_end_party_id: String = ""
var _heard_end_reason: String = ""
## One reading of the party in flight at a time; another asked for meanwhile is
## sent once it lands.
var _reading_again: bool = false
var _read_again_wanted: bool = false
## [method FlockClient.initialize] built a new provider: nothing more is held here.
var _stopped: bool = false

## The session the player holds a seat in, or null. The one owner of it: at most
## one per sign-in. Its readings are numbered as the party's are.
var _multiplayer_session: FlockMultiplayerSession
var _session_reads_sent: int = 0
var _session_reads_settled_through: int = 0
## A leave on its way, and the session it is for: a reading that finds the player
## out of that session is its doing.
var _leaving_session_id: String = ""
## The session held when the server said it seated the player elsewhere (their
## party's leader hosted), until the player's session is read: a reading that
## finds it over meanwhile ends it as moved.
var _seated_elsewhere_from_id: String = ""
## The held session found given up without a leave, while a party is held: the
## player's own session is read once before it ends, to learn whether they moved.
var _seat_looked_for_from_id: String = ""
## One reading of the session in flight at a time; another asked for meanwhile is
## sent once it lands.
var _session_reading_again: bool = false
var _session_read_again_wanted: bool = false
## A heartbeat failed and none has worked since: warned once.
var _heartbeat_failing: bool = false

## The search the player holds, or null. The one owner of it: at most one per
## sign-in. Its readings are numbered as the party's are.
var _search: FlockMatchSearch
var _search_reads_sent: int = 0
var _search_reads_settled_through: int = 0
## One reading of the search in flight at a time; another asked for meanwhile is
## sent once it lands.
var _search_reading_again: bool = false
var _search_read_again_wanted: bool = false
## The matched search whose session is being read: readings meanwhile change nothing.
var _seating_search: FlockMatchSearch
## The find_match() call whose search is being made, so a second is refused meanwhile.
var _search_starting: FlockRequest
## How long the cancel sent as the game closes may hold the close up.
const _MOST_MILLISECONDS_TO_CANCEL_AS_THE_GAME_CLOSES := 1000
## Sends [method _cancel_search_and_wait_briefly]'s request; replaced in tests.
var _send_waiting_briefly: Callable = _send_and_wait_briefly

## The STUN servers Flock lists, read once; null until a read works.
var _stun_servers: Variant = null
## The device's public address could not be found: warned once.
var _told_public_address_unknown: bool = false
## This device's addresses, as its network adapters give them; replaced in tests.
var _local_addresses: Callable = IP.get_local_addresses
## A web build opens no UDP connection; replaced in tests.
var _on_the_web: bool = OS.has_feature("web")
## Milliseconds a player's connection may take before it fails; 0 leaves it to
## ENet (about 30 seconds). Set by tests, which cannot wait that long.
var _connect_timeout_milliseconds: int = 0
## A little past ENet's own ~30 s, for a peer nothing polls.
var _connect_give_up_milliseconds: int = 40000
## How long Godot holds a joining player in authentication, and how long the host
## waits for Flock's check of a join token; shortened by tests.
var _join_hold_seconds: float = FlockJoinChecks.HOLD_SECONDS
var _join_check_seconds: float = FlockJoinChecks.CHECK_SECONDS

## The relay timing start_multiplayer() opens with; a test or a measurement sets it.
var _relay_timing: FlockRelayConnection.Timing = null

# The one relay failure a host hosting directly does not warn of: the studio chose it.
const _RELAY_SWITCHED_OFF := "Flock lists no relay for this game: it is switched off in the Flock dashboard, or none is set up."


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache, live_updates: FlockLiveUpdates, read_again_every_seconds: float = 10.0) -> void:
	super(http, session, events, cache)
	_live_updates = live_updates
	_read_again_every_seconds = read_again_every_seconds
	if events != null:
		events.signed_in.connect(_end_what_an_ended_sign_in_held.unbind(1))
		events.signed_out.connect(_end_what_an_ended_sign_in_held)
		events.sign_in_expired.connect(_end_what_an_ended_sign_in_held)


## A party, session or search from a sign-in that ended is over.
func _end_what_an_ended_sign_in_held() -> void:
	_end_search_of_an_ended_sign_in()
	_end_party_of_an_ended_sign_in()
	_end_session_of_an_ended_sign_in()


# ── Parties ──────────────────────────────────────────────────────────────────

## Makes a party the signed-in player leads and is the only member of, holding
## [param max_size] players (2 to 64) and carrying [param settings], the game's
## own data. Completes with a [FlockParty]; share its
## [member FlockParty.invite_code] for others to join with. A player already in
## a party is refused with `party.already_in_party`.
func create_party(max_size: int = 4, settings: Dictionary = {}) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Creating a party")
	if max_size < 2 or max_size > 64:
		return _refuse("A party holds 2 to 64 players; max_size was %d." % max_size,
			"Pass a max_size from 2 to 64 to create_party().")
	if not _json_safe(settings):
		return _refuse_settings_not_json("create_party()")
	var body := {"max_size": max_size}
	if not settings.is_empty():
		body["settings"] = _normalize(settings)
	var session := _session
	var sign_in_number := _session._sign_in_number()
	var out := FlockRequest.new()
	_when_done(_send("create_party", body, {}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		if _is_over(session, sign_in_number):
			out._complete(_ended_while_on_its_way("create_party()"))
			return
		if not _has_an_id(result.value):
			out._complete(_misread())
			return
		# Newer than every reading on its way; its only member is the player who made it.
		_settle_reads_sent_so_far(sign_in_number)
		# A reading that landed first already holds it, with newer members.
		if _party != null and _party.id == str((result.value as Dictionary)["id"]):
			out._complete(FlockResult.success(_party))
			return
		var created: Dictionary = (result.value as Dictionary).duplicate()
		created["members"] = [{"player_id": created.get("leader_player_id", "")}]
		out._complete(FlockResult.success(_hold(created))))
	return out


## Joins the party whose invite code is [param invite_code], in any letter case
## (spaces and line breaks around it are dropped).
## Completes with a [FlockParty], read with its members. Joining the party the
## player is already in answers it again; another party is refused with
## `party.already_in_party`, a full one with `party.full`, and a code no open
## party has with `party.invalid_invite_code`.
func join_party(invite_code: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Joining a party")
	if invite_code.strip_edges().is_empty():
		return _refuse("join_party() was given no invite code.",
			"Pass the code the party's leader shared (FlockParty.invite_code).")
	var session := _session
	var sign_in_number := _session._sign_in_number()
	var out := FlockRequest.new()
	_when_done(_send("join_party", {"invite_code": invite_code.strip_edges()}, {}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		if _is_over(session, sign_in_number):
			out._complete(_ended_while_on_its_way("join_party()"))
			return
		_settle_reads_sent_so_far(sign_in_number)
		# The join's answer carries no members, so the party is read before it is handed over.
		var reading := _read_until_newest(session, sign_in_number)
		_when_done(reading, func(read: FlockResult) -> void:
			if read.ok and read.value == null:
				var error := FlockError.make(FlockError.PARTY_NOT_FOUND,
					"The party ended, or the player was removed from it, as they joined.")
				error.fix = "Ask the party's leader for a new invite code, or create a party."
				out._complete(FlockResult.failure(error))
				return
			if not read.ok:
				read.error.fix = "The player is in the party: call get_my_party() to read it. " + read.error.fix
			out._complete(read)))
	return out


## The signed-in player's party, read now. Completes with a [FlockParty], or
## null when the player is in none. After a restart, this is how the game finds the party the
## player was in. The same object as long as the party is the player's.
func get_my_party() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading the player's party")
	return _read_until_newest(_session, _session._sign_in_number())


# ── The party's own calls (FlockParty forwards here) ─────────────────────────

func _party_leave(party: FlockParty) -> FlockRequest:
	var refused := _refuse_if_ended(party)
	if refused != null:
		return refused
	_mark_ending(party, FlockParty.END_LEFT)
	var out := FlockRequest.new()
	_when_done(_send("leave_party", {}, {"party_id": party.id}, {}, true, 0, out), func(result: FlockResult) -> void:
		_forget_ending_of(party.id)
		# Out of the party already is what leaving asks for; a resent leave whose
		# first answer was lost lands here too.
		if not result.ok and result.error_code() != FlockError.PARTY_NOT_A_MEMBER \
				and result.error_code() != FlockError.PARTY_NOT_FOUND:
			out._complete(result)
			return
		_settle_reads_sent_so_far(party._sign_in_number, party)
		_end_party(party, FlockParty.END_LEFT)
		out._complete(FlockResult.success(party)))
	return out


func _party_kick(party: FlockParty, player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return _refuse("kick() was given no player id.", "Pass the player_id of a member in FlockParty.members.")
	return _change(party, "kick_party_member", {"player_id": player_id})


func _party_make_leader(party: FlockParty, player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return _refuse("make_leader() was given no player id.", "Pass the player_id of a member in FlockParty.members.")
	return _change(party, "transfer_party_leadership", {"player_id": player_id})


func _party_update(party: FlockParty, max_size: int, settings: Variant) -> FlockRequest:
	if max_size == 0 and settings == null:
		return _refuse("update() was given nothing to change.", "Pass a max_size, settings or both.")
	if max_size != 0 and (max_size < 2 or max_size > 64):
		return _refuse("A party holds 2 to 64 players; max_size was %d." % max_size,
			"Pass a max_size from 2 to 64, or 0 to keep the current size.")
	if settings != null and not settings is Dictionary:
		return _refuse("update() was given settings that are not a Dictionary.",
			"Pass the settings as a Dictionary, or null to keep the current ones.")
	if settings != null and not _json_safe(settings):
		return _refuse_settings_not_json("update()")
	var body := {}
	if max_size != 0:
		body["max_size"] = max_size
	if settings != null:
		body["settings"] = _normalize(settings)
	return _change(party, "update_party", body)


func _party_disband(party: FlockParty) -> FlockRequest:
	var refused := _refuse_if_ended(party)
	if refused != null:
		return refused
	_mark_ending(party, FlockParty.END_DISBANDED)
	var out := FlockRequest.new()
	_when_done(_send("disband_party", null, {"party_id": party.id}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			if result.error_code() == FlockError.PARTY_NOT_FOUND:
				_settle_reads_sent_so_far(party._sign_in_number, party)
				_end_party(party, _ending_of(party))
			_forget_ending_of(party.id)
			out._complete(result)
			return
		_forget_ending_of(party.id)
		_settle_reads_sent_so_far(party._sign_in_number, party)
		_end_party(party, FlockParty.END_DISBANDED)
		out._complete(FlockResult.success(party)))
	return out


## A change keeps the party: once the server has it, the party is read again, so
## its signals come from the same place whether this game or another player
## changed it. A party the server no longer has for the player ends here too.
func _change(party: FlockParty, endpoint: String, body: Dictionary) -> FlockRequest:
	var refused := _refuse_if_ended(party)
	if refused != null:
		return refused
	var out := FlockRequest.new()
	_when_done(_send(endpoint, body, {"party_id": party.id}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			if result.error_code() == FlockError.PARTY_NOT_FOUND:
				_settle_reads_sent_so_far(party._sign_in_number, party)
				_end_party(party, _ending_of(party))
			out._complete(result)
			return
		# Read again only for the sign-in that made the change: never as the next player.
		if _is_over(party._session, party._sign_in_number):
			out._complete(FlockResult.success(party))
			return
		_settle_reads_sent_so_far(party._sign_in_number, party)
		_read_numbered(func(number: int, read: FlockResult) -> void:
			if read.ok and not _is_over(party._session, party._sign_in_number):
				_take(number, read.value, false)
			elif not read.ok:
				push_warning("[Flock] The party changed, but reading it afterwards failed: %s. It is read again with the next change it hears." % read.error.message)
			out._complete(FlockResult.success(party))))
	return out


# ── Holding, reading and ending ──────────────────────────────────────────────

## Holds a party just made, joined or found, ending any other one held, and
## starts hearing its changes.
func _hold(data: Dictionary) -> FlockParty:
	if _party != null:
		_end_party(_party, _ending_of(_party))
	_party = FlockParty._from_answer(self, _session, data)
	if is_instance_valid(_live_updates):
		_party._listener_id = _live_updates._listen(_party._sign_in_number,
			_on_update, _read_party_and_search_again, _read_again_every_seconds)
	_look_for_party_search()
	return _party


## An update from the background loop. Only the held party's are read; one that
## says the party ended gives the reason the reading that follows ends it with.
func _on_update(update: Dictionary) -> void:
	# The leader's search reaches a member as a change to the member's own ticket.
	if str(update.get("type", "")) == "ticket.changed" and _search == null:
		_look_for_party_search()
		return
	# The session's own listener hears it while a session is held.
	if str(update.get("type", "")) == "session.seated" and _multiplayer_session == null:
		_hold_the_seat_given()
		return
	if _party == null or str(update.get("party_id", "")) != _party.id:
		return
	if str(update.get("type", "")) == "party.ended":
		_heard_end_party_id = _party.id
		match str(update.get("reason", "")):
			"kicked":
				_heard_end_reason = FlockParty.END_KICKED
			"disbanded":
				_heard_end_reason = FlockParty.END_DISBANDED
			_:
				_heard_end_reason = FlockParty.END_REMOVED
	_read_party_again()


## A resync, or an interval while the loop is paused: the party, and the
## party's search when none is held.
func _read_party_and_search_again() -> void:
	_read_party_again()
	_look_for_party_search()
	if _party != null and _multiplayer_session == null:
		_hold_the_seat_given()


## Reads the held party again: after an update, a resync, and at intervals while
## the loop is paused. One reading at a time; another asked for meanwhile is sent
## when it lands, so a change made while it was out is not missed.
func _read_party_again() -> void:
	_end_party_of_an_ended_sign_in()
	if _party == null or _stopped:
		return
	if _reading_again:
		_read_again_wanted = true
		return
	_reading_again = true
	var party := _party
	_read_numbered(func(number: int, read: FlockResult) -> void:
		_reading_again = false
		if _is_over(party._session, party._sign_in_number):
			pass
		elif read.ok:
			_take(number, read.value, false)
		elif _http != null and _http.verbose_logging:
			print("[Flock] reading the party again failed: %s" % read.error.message)
		# Asked for meanwhile, maybe by the next player's party: sent whatever this one found.
		if _read_again_wanted:
			_read_again_wanted = false
			_read_party_again())


## Reads the player's party until the reading is newer than every change this
## game finished meanwhile, then holds what it found.
func _read_until_newest(session: FlockSession, sign_in_number: int, attempt: int = 1,
		out: FlockRequest = null) -> FlockRequest:
	if out == null:
		out = FlockRequest.new()
	_read_numbered(func(number: int, read: FlockResult) -> void:
		if not read.ok:
			out._complete(read)
			return
		if _is_over(session, sign_in_number):
			out._complete(_ended_while_on_its_way("Reading the party"))
			return
		if number <= _reads_settled_through:
			if attempt >= _MOST_READS_WHILE_IT_CHANGES:
				var error := FlockError.make(FlockError.UNKNOWN, "The party kept changing while it was being read.")
				error.fix = "Read it again in a moment with get_my_party(): it changes while players join and leave and while leadership moves."
				out._complete(FlockResult.failure(error))
			else:
				_read_until_newest(session, sign_in_number, attempt + 1, out)
			return
		out._complete(FlockResult.success(_take(number, read.value, true))))
	return out


## Sends one numbered reading of `GET /v1/party/me` and hands [param done] its
## number and result: a [Dictionary] party, or null for none. An answer that is
## neither fails the reading.
func _read_numbered(done: Callable) -> void:
	_reads_sent += 1
	var number := _reads_sent
	_when_done(_send("get_my_party"), func(result: FlockResult) -> void:
		if result.ok and result.value != null and not _has_an_id(result.value):
			result = _misread()
		done.call(number, result))


## The one place a reading changes what is held. A reading of the held party
## updates it; finding the player in no party, or in another, ends the held one,
## and [param hold] holds the other. Returns the party held afterwards, or null.
func _take(number: int, value: Variant, hold: bool) -> FlockParty:
	_end_party_of_an_ended_sign_in()
	if number <= _reads_settled_through:
		return _party
	_reads_settled_through = number
	var found: Dictionary = value if value is Dictionary else {}
	if _party != null and not found.is_empty() and str(found["id"]) == _party.id:
		_party._take(found)
		return _party
	if _party != null:
		_end_party(_party, _ending_of(_party))
	if found.is_empty() or not hold:
		return null
	return _hold(found)


## Ends [param party] with [param reason], letting go of it and of its listener
## when it is the one held. Everything is settled before its signal goes out.
func _end_party(party: FlockParty, reason: String) -> void:
	if party == _party:
		_party = null
		_read_again_wanted = false
		if party._listener_id != 0 and is_instance_valid(_live_updates):
			_live_updates._stop_listening(party._listener_id)
	party._listener_id = 0
	# The server stops a party's search whenever the party changes; here it stops at once.
	if _search != null and _search.party_id == party.id:
		_end_search(_search, FlockMatchSearch.END_PARTY_CHANGED)
	if _heard_end_party_id == party.id:
		_heard_end_party_id = ""
		_heard_end_reason = ""
	party._end(reason)


## A party from a sign-in that ended is over: on a sign-out, another player
## signing in, the sign-in expiring, and a token store swapped in.
func _end_party_of_an_ended_sign_in() -> void:
	if _party != null and _party.end_reason() == FlockParty.END_SIGNED_OUT:
		_end_party(_party, FlockParty.END_SIGNED_OUT)


## [method FlockClient.initialize] is building a new provider: the party,
## session and search held here end as signed out, and stop listening before the loop they
## listen on is freed.
func _stop() -> void:
	if _search != null:
		_end_search(_search, FlockMatchSearch.END_SIGNED_OUT)
	if _party != null:
		_end_party(_party, FlockParty.END_SIGNED_OUT)
	if _multiplayer_session != null:
		_end_session(_multiplayer_session, FlockMultiplayerSession.END_SIGNED_OUT)
	FlockRelayPlay.stop_all()
	FlockRelayConnection.close_all_and_wait()
	_stopped = true


func _mark_ending(party: FlockParty, reason: String) -> void:
	_ending_party_id = party.id
	_ending_reason = reason


## Only a party's own answer forgets its mark, so an earlier call answered late
## leaves a newer one in place.
func _forget_ending_of(party_id: String) -> void:
	if _ending_party_id == party_id:
		_ending_party_id = ""
		_ending_reason = ""


## Why a party the player is found out of ended: this game's own leave or
## disband, what an update said, or else a removal.
func _ending_of(party: FlockParty) -> String:
	if _ending_party_id == party.id:
		return _ending_reason
	if _heard_end_party_id == party.id:
		return _heard_end_reason
	return FlockParty.END_REMOVED


## A finished write is newer than every reading sent before it; one answered for
## a sign-in that ended, or [param about] a party no longer held, settles nothing.
func _settle_reads_sent_so_far(sign_in_number: int, about: FlockParty = null) -> void:
	if sign_in_number == _session._sign_in_number() and (about == null or about == _party):
		_reads_settled_through = _reads_sent


func _is_over(session: FlockSession, sign_in_number: int) -> bool:
	return _stopped or session != _session or session._sign_in_number() != sign_in_number


func _refuse_if_ended(party: FlockParty) -> FlockRequest:
	if not party.has_ended():
		return null
	return _refuse("This party has ended (%s)." % party.end_reason(),
		"Read the player's party with get_my_party(), or create or join another.")


static func _has_an_id(value: Variant) -> bool:
	return value is Dictionary and not str((value as Dictionary).get("id", "")).is_empty()


static func _refuse(message: String, fix: String) -> FlockRequest:
	var error := FlockError.make(FlockError.INVALID_ARGUMENT, message)
	error.fix = fix
	return FlockRequest._completed_with(FlockResult.failure(error))


## Settings JSON cannot carry (a Vector2, a Node, a number that is not finite) would
## reach the server as text: refused instead.
static func _refuse_settings_not_json(call: String, what: String = "settings") -> FlockRequest:
	return _refuse("%s was given %s JSON cannot carry." % [call, what],
		"Use strings, finite numbers, booleans and null, in arrays and string-keyed dictionaries: "
		+ "a Vector2 as {\"x\": 1, \"y\": 2}, for example.")


static func _misread() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
		"The server's party answer is missing the party it is about."))


func _ended_while_on_its_way(action: String, finder: String = "get_my_party()") -> FlockResult:
	if _stopped or _session.was_replaced_by_a_new_client():
		return FlockSession.belongs_to_an_earlier_client(action)
	var error := FlockError.make(FlockError.NOT_SIGNED_IN,
		"The player signed out or another player signed in while %s was on its way." % action)
	error.fix = "Call %s once the player who made the call is signed in: it finds what they hold." % finder
	return FlockResult.failure(error)


# ── Sessions ─────────────────────────────────────────────────────────────────

## Hosts a session the signed-in player is the only one seated in, with
## [param max_players] seats (2 to 16; 0 takes the game's default from its
## multiplayer settings in the Flock dashboard) and [param data], the game's own
## (comfortably under 4 KB as JSON). With [param same_version_only], players on another game
## version cannot join. [param settings] sets the rest (whether the session is
## public, open to new players, its two labels); a member it sets wins over the
## argument. Completes with a [FlockMultiplayerSession].
## [b]Sessions are private[/b] unless [param settings] makes them public: other
## players join with its [member FlockMultiplayerSession.join_code], which only
## the host reads. Hosting while seated in another session gives that seat up.
func host_session(max_players: int = 0, data: Dictionary = {}, same_version_only: bool = true,
		settings: FlockSessionSettings = null) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Hosting a session")
	var body: Variant = _hosting_body(max_players, data, same_version_only, settings, "host_session()")
	if body is FlockRequest:
		return body
	return _hold_answer_of("create_multiplayer_session", body, "host_session()")


## Seats the signed-in player in the fullest public session open to new players
## whose labels match [param settings]'s [member FlockSessionSettings.mode] and
## [member FlockSessionSettings.map] (those it sets) and that this game version
## may join; when none has a free seat, hosts a public one with [param settings].
## Completes with a [FlockMultiplayerSession]; [method FlockMultiplayerSession.is_host]
## is true when the player hosts it (a new one, or the public one it already hosted
## and that matched). For one player: a party hosts with [method FlockParty.host_session].
## Settings that make the session private or closed are refused: quick_join()
## always hosts a public, open one. Taking a seat gives up any other the player held.
func quick_join(settings: FlockSessionSettings = null) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Joining a session")
	var refused := _refuse_bad_settings(settings, "quick_join()")
	if refused != null:
		return refused
	if settings != null and ((settings.public is bool and not settings.public)
			or (settings.open_to_new_players is bool and not settings.open_to_new_players)):
		return _refuse("quick_join() was given settings that make the session private or closed; it always hosts a public session open to new players.",
			"Leave settings.public and settings.open_to_new_players null, or host a private or closed session with host_session().")
	var body := {}
	_put_settings(body, settings, false)
	body.erase("visibility")
	body.erase("joinable")
	return _hold_answer_of("quick_join_multiplayer_session", body, "quick_join()")


## Takes a seat in the public session whose id is [param session_id], as
## [method browse_sessions] listed it ([member FlockSessionListing.id]), or comes
## back to a private one the player held a seat in and lost. Completes with a
## [FlockMultiplayerSession]. Joining the session the player already sits in
## answers it again; joining another gives up the seat the player held. Refused
## with `multiplayer.session_not_found` (gone, ended, or private),
## `multiplayer.session_full`, `multiplayer.session_closed`,
## `multiplayer.version_mismatch` and `multiplayer.kicked`.
func join_session_by_id(session_id: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Joining a session")
	if session_id.strip_edges().is_empty():
		return _refuse("join_session_by_id() was given no session id.",
			"Pass the id browse_sessions() listed (FlockSessionListing.id), or the id of a private session the player held a seat in.")
	return _hold_answer_of("join_multiplayer_session_by_id", null, "join_session_by_id()",
		{"session_id": session_id.strip_edges()})


## The public sessions a player could join now, newest first: open to new players,
## with a free seat, on a game version this player may join, and with the labels
## [param mode] and [param map] when given (exactly, letter case included; spaces
## around them are dropped; empty lists every one). [param page] counts from 1, and
## [param limit] is 1 to 50 sessions a page. Completes with a [FlockSessionListPage];
## join one with [method join_session_by_id]. A player may list sessions 30 times a
## minute by default, so refresh the list when the player asks, not every frame:
## past that it is refused with `request.rate_limited`.
func browse_sessions(mode: String = "", map: String = "", page: int = 1, limit: int = 20) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Listing sessions")
	if page < 1:
		return _refuse("browse_sessions() was given page %d; pages count from 1." % page, "Pass a page of 1 or more.")
	if limit < 1 or limit > 50:
		return _refuse("browse_sessions() lists 1 to 50 sessions a page; limit was %d." % limit, "Pass a limit from 1 to 50.")
	mode = mode.strip_edges()
	map = map.strip_edges()
	var refused := _refuse_long_label(mode, "mode", "browse_sessions()")
	if refused == null:
		refused = _refuse_long_label(map, "map", "browse_sessions()")
	if refused != null:
		return refused
	var query := {"page": page, "limit": limit}
	if not mode.is_empty():
		query["mode"] = mode
	if not map.is_empty():
		query["map"] = map
	return _finish_read(_send("browse_multiplayer_sessions", null, {}, query), TYPE_DICTIONARY,
		func(body: Dictionary) -> Variant: return FlockSessionListPage.from_dict(body))


# ── Session settings ─────────────────────────────────────────────────────────

## The body of a host: the arguments, then what [param settings] sets, which wins.
## A refusal ([FlockRequest]) when one of them is wrong.
func _hosting_body(max_players: int, data: Dictionary, same_version_only: bool,
		settings: FlockSessionSettings, call: String) -> Variant:
	if max_players != 0 and (max_players < 2 or max_players > 16):
		return _refuse("A session seats 2 to 16 players; max_players was %d." % max_players,
			"Pass a max_players from 2 to 16 to %s, or 0 for the game's default." % call)
	if not _json_safe(data):
		return _refuse_settings_not_json(call, "data")
	var refused := _refuse_bad_settings(settings, call)
	if refused != null:
		return refused
	var body := {}
	if max_players != 0:
		body["max_players"] = max_players
	if not data.is_empty():
		body["data"] = _normalize(data)
	if not same_version_only:
		body["same_version_only"] = false
	_put_settings(body, settings, false)
	return body


## Refuses [param settings] holding a value of the wrong type or out of range; null when they are fine.
static func _refuse_bad_settings(settings: FlockSessionSettings, call: String) -> FlockRequest:
	if settings == null:
		return null
	for member in ["public", "open_to_new_players"]:
		if settings.get(member) != null and not settings.get(member) is bool:
			return _refuse("%s was given a settings.%s that is not true, false or null." % [call, member],
				"Set settings.%s to true or false, or leave it null." % member)
	for member in ["mode", "map"]:
		var label: Variant = settings.get(member)
		if label != null and not label is String:
			return _refuse("%s was given a settings.%s that is not a String." % [call, member],
				"Set settings.%s to a String, or leave it null." % member)
		if label is String:
			var refused := _refuse_long_label((label as String).strip_edges(), member, call)
			if refused != null:
				return refused
	var seats: Variant = settings.max_players
	if seats != null and (not seats is int or seats < 2 or seats > 16):
		return _refuse("A session seats 2 to 16 players; %s was given settings.max_players %s." % [call, seats],
			"Set settings.max_players to a whole number from 2 to 16, or leave it null.")
	if settings.data != null and not settings.data is Dictionary:
		return _refuse("%s was given a settings.data that is not a Dictionary." % call,
			"Set settings.data to a Dictionary, or leave it null.")
	if settings.data != null and not _json_safe(settings.data):
		return _refuse_settings_not_json(call, "settings.data")
	return null


## A session's mode holds up to 32 characters and its map up to 64.
static func _refuse_long_label(label: String, member: String, call: String) -> FlockRequest:
	var most := 32 if member == "mode" else 64
	if label.length() <= most:
		return null
	return _refuse("%s was given a %s of %d characters; a session's %s holds up to %d." % [call, member, label.length(), member, most],
		"Pass a shorter %s: a short label such as \"duel\" or \"dunes\", with anything longer in the session's data." % member)


## Writes what [param settings] sets into [param body], as the server names it.
## An empty mode or map clears the label in an update ([param clearing]) and is
## left out otherwise, as is empty data.
static func _put_settings(body: Dictionary, settings: FlockSessionSettings, clearing: bool) -> void:
	if settings == null:
		return
	if settings.public != null:
		body["visibility"] = "public" if settings.public else "private"
	if settings.open_to_new_players != null:
		body["joinable"] = settings.open_to_new_players
	for member in ["mode", "map"]:
		var label: Variant = settings.get(member)
		if label != null and (clearing or not str(label).strip_edges().is_empty()):
			body[member] = str(label).strip_edges()
	if settings.max_players != null:
		body["max_players"] = settings.max_players
	if settings.data != null:
		if clearing or not (settings.data as Dictionary).is_empty():
			body["data"] = _normalize(settings.data)
		else:
			body.erase("data")


## Takes a seat in the session whose join code is [param join_code], in any
## letter case (spaces and line breaks around it are dropped); the host shares it. Completes with a
## [FlockMultiplayerSession]. Joining while seated in another session gives that
## seat up. Refused with `multiplayer.invalid_join_code` (no live session has the
## code), `multiplayer.session_full`, `multiplayer.version_mismatch` (the session
## keeps to the host's game version), `multiplayer.session_closed` and
## `multiplayer.kicked` (the host removed this player before).
func join_session(join_code: String) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Joining a session")
	if join_code.strip_edges().is_empty():
		return _refuse("join_session() was given no join code.",
			"Pass the code the session's host shared (FlockMultiplayerSession.join_code, which only the host reads).")
	return _hold_answer_of("join_multiplayer_session", {"join_code": join_code.strip_edges()}, "join_session()")


## The session the signed-in player holds a seat in, read now. Completes with a
## [FlockMultiplayerSession], or null when the player is seated nowhere. After a
## restart, this is how the game finds the seat again (the server keeps it until
## the game's timeout, 90 seconds by default). The same object as long as the
## seat is the player's.
func get_my_session() -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Reading the player's session")
	return _read_session_until_newest(_session, _session._sign_in_number())


# ── The session's own calls (FlockMultiplayerSession forwards here) ──────────

func _session_leave(held: FlockMultiplayerSession) -> FlockRequest:
	var refused := _refuse_if_session_ended(held)
	if refused != null:
		return refused
	_leaving_session_id = held.id
	var out := FlockRequest.new()
	_when_done(_send("leave_multiplayer_session", null, {"session_id": held.id}, {}, true, 0, out), func(result: FlockResult) -> void:
		if _leaving_session_id == held.id:
			_leaving_session_id = ""
		# Out of the session already is what leaving asks for; a resent leave whose
		# first answer was lost lands here too.
		if not result.ok and not _is_out_of_the_session(result):
			out._complete(result)
			return
		if held == _multiplayer_session:
			_settle_session_reads_sent_so_far(held._sign_in_number)
		_end_session(held, FlockMultiplayerSession.END_LEFT)
		out._complete(FlockResult.success(held)))
	return out


func _session_end(held: FlockMultiplayerSession) -> FlockRequest:
	return _change_session(held, "end_multiplayer_session", null)


func _session_make_host(held: FlockMultiplayerSession, player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return _refuse("make_host() was given no player id.",
			"Pass the player_id of a player in FlockMultiplayerSession.players.")
	return _change_session(held, "transfer_session_host", {"player_id": player_id})


## Sends only what [param settings] sets: the server keeps every member left out.
func _session_update(held: FlockMultiplayerSession, settings: FlockSessionSettings) -> FlockRequest:
	if settings == null:
		return _refuse("update() was given no settings.",
			"Pass a FlockSessionSettings with the members to change set; members left null stay as they are.")
	var refused := _refuse_bad_settings(settings, "update()")
	if refused != null:
		return refused
	var body := {}
	_put_settings(body, settings, true)
	if body.is_empty():
		return _refuse("update() was given settings with nothing set.",
			"Set at least one member of the FlockSessionSettings; members left null stay as they are.")
	return _change_session(held, "update_multiplayer_session", body)


func _session_kick(held: FlockMultiplayerSession, player_id: String) -> FlockRequest:
	if player_id.is_empty():
		return _refuse("kick() was given no player id.",
			"Pass the player_id of a player in FlockMultiplayerSession.players other than the host.")
	var out := _change_session(held, "kick_multiplayer_session_player", {"player_id": player_id})
	# Out of the seat and out of the host's game at once: the kicked player's own game may not stop playing.
	_when_done(out, func(result: FlockResult) -> void:
		if result.ok:
			FlockJoinChecks.disconnect_player(held, player_id))
	return out


func _session_new_join_code(held: FlockMultiplayerSession) -> FlockRequest:
	return _change_session(held, "new_multiplayer_session_join_code", null)


## No body for the queue's own search timeout.
func _session_find_replacement_players(held: FlockMultiplayerSession, time_limit_seconds: int) -> FlockRequest:
	if time_limit_seconds != 0 and (time_limit_seconds < 15 or time_limit_seconds > 3600):
		return _refuse("find_replacement_players() was given %d seconds; a search for replacement players runs 15 to 3600 seconds." % time_limit_seconds,
			"Pass a time limit from 15 to 3600 seconds, or 0 for the queue's search timeout.")
	return _change_session(held, "find_session_replacement_players",
		{"time_limit_seconds": time_limit_seconds} if time_limit_seconds != 0 else null)


## A search that already ended is what stopping asks for: counted as stopped.
func _session_stop_finding_replacement_players(held: FlockMultiplayerSession) -> FlockRequest:
	return _change_session(held, "stop_finding_session_replacement_players", null,
		FlockError.MULTIPLAYER_BACKFILL_NOT_FOUND)


## The party's leader hosts, and the server seats every member.
func _party_host_session(party: FlockParty, max_players: int, data: Dictionary, same_version_only: bool,
		settings: FlockSessionSettings) -> FlockRequest:
	var refused := _refuse_if_ended(party)
	if refused != null:
		return refused
	var body: Variant = _hosting_body(max_players, data, same_version_only, settings, "FlockParty.host_session()")
	if body is FlockRequest:
		return body
	body["party_id"] = party.id
	var out := _hold_answer_of("create_multiplayer_session", body, "FlockParty.host_session()")
	# The server no longer has the party for the player: it ends here, as for any party change.
	_when_done(out, func(result: FlockResult) -> void:
		if result.ok and party == _party:
			party._raise(party.session_hosted, [result.value])
		if not result.ok and result.error_code() == FlockError.PARTY_NOT_FOUND and party == _party:
			_settle_reads_sent_so_far(party._sign_in_number, party)
			_end_party(party, _ending_of(party)))
	return out


## A change answers the session as it now is: newer than every reading sent
## before it. A seat the server no longer has ends the session, read once to
## learn why. A refusal with [param already_done] (the server has nothing left to
## change) completes with the session, read again so it is up to date.
func _change_session(held: FlockMultiplayerSession, endpoint: String, body: Variant,
		already_done: String = "") -> FlockRequest:
	var refused := _refuse_if_session_ended(held)
	if refused != null:
		return refused
	var out := FlockRequest.new()
	_when_done(_send(endpoint, body, {"session_id": held.id}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok and not already_done.is_empty() and result.error_code() == already_done:
			_send_numbered_session_reading("get_multiplayer_session", held.id, func(number: int, read: FlockResult) -> void:
				if read.ok and _has_an_id(read.value) and held == _multiplayer_session \
						and not _is_over(held._session, held._sign_in_number):
					_take_session(number, read.value, false)
				elif not read.ok and _is_out_of_the_session(read):
					_learn_why_the_session_ended(held, read)
				out._complete(FlockResult.success(held)))
			return
		if not result.ok:
			if _is_out_of_the_session(result):
				_learn_why_the_session_ended(held, result)
			out._complete(result)
			return
		if not _has_an_id(result.value):
			out._complete(_session_misread())
			return
		# An answer about a session no longer held settles nothing of the one that is.
		if held == _multiplayer_session and not _is_over(held._session, held._sign_in_number):
			_take_session(_number_answer_of_change(held._sign_in_number), result.value, false)
		out._complete(FlockResult.success(held)))
	return out


# ── Holding, reading, heartbeats and ending ──────────────────────────────────

## Sends a host or join and holds the session it answers.
func _hold_answer_of(endpoint: String, body: Variant, call: String, path: Dictionary = {}) -> FlockRequest:
	var session := _session
	var sign_in_number := _session._sign_in_number()
	var out := FlockRequest.new()
	_when_done(_send(endpoint, body, path, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			out._complete(result)
			return
		if _is_over(session, sign_in_number):
			out._complete(_ended_while_on_its_way(call, "get_my_session()"))
			return
		if not _has_an_id(result.value):
			out._complete(_session_misread())
			return
		var held := _take_session(_number_answer_of_change(sign_in_number), result.value, true)
		if held == null:
			var error := FlockError.make(FlockError.MULTIPLAYER_SESSION_NOT_FOUND,
				"The session ended, or the player lost the seat, as %s was answered." % call)
			error.fix = "Host a session, or ask the host for the join code of a live one."
			out._complete(FlockResult.failure(error))
			return
		out._complete(FlockResult.success(held)))
	return out


## Holds a session just hosted, joined or found, ending any other one held as
## moved, and starts its heartbeats and hearing its changes.
func _hold_session(answer: Dictionary) -> FlockMultiplayerSession:
	if _multiplayer_session != null:
		_end_session(_multiplayer_session, FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION)
	var held := FlockMultiplayerSession._from_answer(self, _session, answer)
	_multiplayer_session = held
	if is_instance_valid(_live_updates):
		held._listener_id = _live_updates._listen(held._sign_in_number,
			_on_session_update, _read_session_again, _read_again_every_seconds)
	_heartbeat_failing = false
	_heartbeat(held)
	return held


## Heartbeats keep the seat; a reading does not. The first goes out as soon as a
## session is held (after a restart little of the timeout may be left), then one
## every interval the latest reading gives, counted from when the last one was
## sent, so a slow answer never holds the next one back. Each is sent once: the
## next heartbeat replaces a retry. A heartbeat's answer is a reading like any
## other. A seat the server no longer has ends the session; any other failure
## warns once per run of failures and the heartbeats carry on. They stop once
## [param held] is not the session held any more.
func _heartbeat(held: FlockMultiplayerSession) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		tree.create_timer(held._heartbeat_seconds, true, false, true).timeout.connect(func() -> void:
			if held == _multiplayer_session and not held.has_ended() and not _stopped:
				_heartbeat(held))
	_send_numbered_session_reading("heartbeat_multiplayer_session", held.id, func(number: int, result: FlockResult) -> void:
		if held != _multiplayer_session or _is_over(held._session, held._sign_in_number):
			return
		if result.ok and _has_an_id(result.value):
			if _heartbeat_failing:
				_heartbeat_failing = false
				print("[Flock] The session's heartbeats reach the server again; the seat is kept.")
			_take_session(number, result.value, false)
		elif not result.ok and _is_out_of_the_session(result):
			_learn_why_the_session_ended(held, result)
		elif not _heartbeat_failing:
			_heartbeat_failing = true
			var reason := result.error.message if not result.ok else "the answer had no session in it"
			push_warning("[Flock] A session heartbeat failed: %s. Heartbeats carry on every %d s; if none reaches the server for the game's timeout (90 s by default), the server gives the seat up." % [reason, int(held._heartbeat_seconds)]), 1)


## Numbers a reading of the session as it goes out, so an answer older than one
## already taken changes nothing.
func _send_numbered_session_reading(endpoint: String, session_id: String, done: Callable, attempts: int = 0) -> void:
	_session_reads_sent += 1
	var number := _session_reads_sent
	var path := {"session_id": session_id} if not session_id.is_empty() else {}
	_when_done(_send(endpoint, null, path, {}, true, attempts), func(result: FlockResult) -> void: done.call(number, result))


## An update from the background loop: the held session's are read again, and a
## seat given in another session (a party's leader hosted for the party) is held.
func _on_session_update(update: Dictionary) -> void:
	if _multiplayer_session == null:
		return
	if str(update.get("session_id", "")) == _multiplayer_session.id:
		_read_session_again()
	elif str(update.get("type", "")) == "session.seated":
		_hold_the_seat_given()


## The server seated the player in a session they did not ask for here (their
## party's leader hosted it): the player's session is read and held, ending any
## other held as moved.
## The held session's own ending, heard meanwhile, ends it as moved; the reading
## decides (an update older than a join the player made since changes nothing).
## A reading that fails is tried again later, up to three times.
func _hold_the_seat_given(attempt: int = 1) -> void:
	if _stopped or not is_instance_valid(_http) or not _session.is_signed_in():
		return
	var moving_from := _multiplayer_session.id if _multiplayer_session != null else ""
	_seated_elsewhere_from_id = moving_from
	_when_done(_read_session_until_newest(_session, _session._sign_in_number()), func(read: FlockResult) -> void:
		if _seated_elsewhere_from_id == moving_from:
			_seated_elsewhere_from_id = ""
		var party := _party
		var found: FlockMultiplayerSession = read.value if read.ok and read.value is FlockMultiplayerSession else null
		# A session the leader hosts that no match made, newly held: the leader hosted it for the party.
		if found != null and found.id != moving_from and party != null and not party.has_ended() \
				and found.host_player_id == party.leader_player_id and found._match_id.is_empty():
			party._raise(party.session_hosted, [found])
		var tree := Engine.get_main_loop() as SceneTree
		if read.ok or attempt >= 3 or tree == null:
			return
		tree.create_timer(_search_read_again_seconds(), true, false, true).timeout.connect(func() -> void:
			var held_id := _multiplayer_session.id if _multiplayer_session != null else ""
			if held_id == moving_from and not _stopped:
				_hold_the_seat_given(attempt + 1)))


## Reads the held session again by its id: after an update, a resync, and at
## intervals while the loop is paused. One reading at a time; another asked for
## meanwhile is sent when it lands. A seat the server no longer has ends it.
func _read_session_again() -> void:
	_end_session_of_an_ended_sign_in()
	var held := _multiplayer_session
	if held == null or _stopped:
		return
	if _session_reading_again:
		_session_read_again_wanted = true
		return
	_session_reading_again = true
	_send_numbered_session_reading("get_multiplayer_session", held.id, func(number: int, read: FlockResult) -> void:
		_session_reading_again = false
		if _is_over(held._session, held._sign_in_number):
			pass
		elif read.ok and _has_an_id(read.value):
			_take_session(number, read.value, false)
		elif not read.ok and _is_out_of_the_session(read):
			# Not even readable: the seat was given up without a word.
			if held == _multiplayer_session:
				_end_session(held, _session_ending_of(held, FlockMultiplayerSession.END_DROPPED))
		elif _http != null and _http.verbose_logging:
			print("[Flock] reading the session again failed: %s" % (read.error.message if not read.ok else "no session in the answer"))
		if _session_read_again_wanted:
			_session_read_again_wanted = false
			_read_session_again())


## A call found the seat gone: the session is read once by its id to learn why,
## and ends with that reason ([constant FlockMultiplayerSession.END_KICKED] for a
## removed player, [constant FlockMultiplayerSession.END_DROPPED] when it cannot
## be read either).
func _learn_why_the_session_ended(held: FlockMultiplayerSession, refusal: FlockResult) -> void:
	if held != _multiplayer_session:
		return
	var otherwise := FlockMultiplayerSession.END_KICKED \
		if refusal.error_code() == FlockError.MULTIPLAYER_KICKED else FlockMultiplayerSession.END_DROPPED
	_send_numbered_session_reading("get_multiplayer_session", held.id, func(number: int, read: FlockResult) -> void:
		if held != _multiplayer_session or _is_over(held._session, held._sign_in_number):
			return
		var readable := read.ok and _has_an_id(read.value)
		if readable:
			_take_session(number, read.value, false)
		# A reading that still seats the player, or one a newer answer overtook, keeps the session.
		if held == _multiplayer_session and not readable:
			_end_session(held, _session_ending_of(held, otherwise)))


## Reads the player's session until the reading is newer than every change this
## game finished meanwhile, then holds what it found.
func _read_session_until_newest(session: FlockSession, sign_in_number: int, attempt: int = 1,
		out: FlockRequest = null) -> FlockRequest:
	if out == null:
		out = FlockRequest.new()
	_send_numbered_session_reading("get_current_multiplayer_session", "", func(number: int, read: FlockResult) -> void:
		# Seated nowhere is an answer here, not a failure.
		if not read.ok and read.error_code() == FlockError.MULTIPLAYER_SESSION_NOT_FOUND:
			read = FlockResult.success(null)
		if read.ok and read.value != null and not _has_an_id(read.value):
			read = _session_misread()
		if not read.ok:
			out._complete(read)
			return
		if _is_over(session, sign_in_number):
			out._complete(_ended_while_on_its_way("Reading the session", "get_my_session()"))
			return
		if number <= _session_reads_settled_through:
			if attempt >= _MOST_READS_WHILE_IT_CHANGES:
				var error := FlockError.make(FlockError.UNKNOWN, "The session kept changing while it was being read.")
				error.fix = "Read it again in a moment with get_my_session(): it changes while players join and leave and while hosting moves."
				out._complete(FlockResult.failure(error))
			else:
				_read_session_until_newest(session, sign_in_number, attempt + 1, out)
			return
		if read.value == null:
			_session_reads_settled_through = number
			_seated_elsewhere_from_id = ""
			# Seated nowhere: the session held until now is over, and a reading of it says why.
			if _multiplayer_session != null:
				_learn_why_the_session_ended(_multiplayer_session, read)
			out._complete(FlockResult.success(null))
			return
		out._complete(FlockResult.success(_take_session(number, read.value, true))))
	return out


## The one place a reading changes what is held. A reading of the held session
## updates it or ends it; a reading of another session the player is seated in
## holds that one with [param hold], which ends the held one as moved. Returns the
## session held afterwards, or null. A reading numbered below the last one taken
## changes nothing.
func _take_session(number: int, answer: Dictionary, hold: bool) -> FlockMultiplayerSession:
	_end_session_of_an_ended_sign_in()
	if number <= _session_reads_settled_through:
		return _multiplayer_session
	_session_reads_settled_through = number
	var held := _multiplayer_session
	var ending := _session_ending_in(answer, _session.player_id())
	if held != null and str(answer["id"]) == held.id:
		if held._is_older(answer):
			return held
		# Given up without a leave while a party is held: where the player is seated now
		# is read first, which ends this one as moved when the leader seated them elsewhere.
		if ending == FlockMultiplayerSession.END_LEFT and _party != null and str(answer.get("status", "")) != "ended" \
				and _leaving_session_id != held.id and _seat_looked_for_from_id != held.id:
			_seat_looked_for_from_id = held.id
			_hold_the_seat_given()
			return held
		# The reading that ends it raises nothing but ended.
		held._take(answer, ending.is_empty())
		if not ending.is_empty():
			_end_session(held, _session_ending_of(held, ending))
			return null
		return held
	if not hold or not ending.is_empty():
		return null
	return _hold_session(answer)


## Why [param answer] says the session is no longer [param player_id]'s, or
## empty while they hold a seat in it. The player's own seat speaks first when it
## says removed or dropped; then a session that is over gives its own reason
## (closing marks every seat left at once, so a left seat cannot say who left first).
static func _session_ending_in(answer: Dictionary, player_id: String) -> String:
	var seat_status := ""
	if answer.get("participants") is Array:
		for seat in answer["participants"]:
			if seat is Dictionary and str(seat.get("player_id", "")) == player_id:
				seat_status = str(seat.get("status", ""))
	if seat_status == "kicked":
		return FlockMultiplayerSession.END_KICKED
	if seat_status == "dropped":
		return FlockMultiplayerSession.END_DROPPED
	if str(answer.get("status", "")) == "ended":
		var reason: Variant = answer.get("ended_reason")
		return str(reason) if reason is String and not str(reason).is_empty() else FlockMultiplayerSession.END_LEFT
	# An answer without its seats says nothing about the player's.
	if seat_status == "joined" or not answer.get("participants") is Array:
		return ""
	return FlockMultiplayerSession.END_LEFT


## Why a session the player is found out of ended: this game's own leave of it,
## else what was found.
func _session_ending_of(held: FlockMultiplayerSession, found: String) -> String:
	if _leaving_session_id == held.id:
		return FlockMultiplayerSession.END_LEFT
	if _seated_elsewhere_from_id == held.id and found != FlockMultiplayerSession.END_KICKED:
		return FlockMultiplayerSession.END_MOVED_TO_ANOTHER_SESSION
	return found


## Ends [param held] with [param reason], letting go of it, its heartbeats and
## its listener when it is the one held. Everything is settled before its signal
## goes out.
func _end_session(held: FlockMultiplayerSession, reason: String) -> void:
	if held == _multiplayer_session:
		_multiplayer_session = null
		_session_read_again_wanted = false
		if held._listener_id != 0 and is_instance_valid(_live_updates):
			_live_updates._stop_listening(held._listener_id)
	held._listener_id = 0
	held._end(reason)
	# A host start still under way lets its listening port go now, so the game can host again on it at once;
	# the rest it gives back when it resumes.
	var starting: FlockRequest = held._multiplayer_start.get_ref() if held._multiplayer_start != null else null
	var listening: ENetMultiplayerPeer = held._multiplayer_start_peer.get_ref() if held._multiplayer_start_peer != null else null
	if starting != null and not starting.is_done() and listening != null:
		listening.close()


func _end_session_of_an_ended_sign_in() -> void:
	if _multiplayer_session != null and _multiplayer_session.end_reason() == FlockMultiplayerSession.END_SIGNED_OUT:
		_end_session(_multiplayer_session, FlockMultiplayerSession.END_SIGNED_OUT)


## A finished write is newer than every reading sent before it; one answered for
## a sign-in that ended settles nothing.
func _settle_session_reads_sent_so_far(sign_in_number: int) -> void:
	if sign_in_number == _session._sign_in_number():
		_session_reads_settled_through = _session_reads_sent


## A write's answer is newer than every reading sent before it: those are
## settled, and the answer gets the next number, so it is taken.
func _number_answer_of_change(sign_in_number: int) -> int:
	_settle_session_reads_sent_so_far(sign_in_number)
	_session_reads_sent += 1
	return _session_reads_sent


## The server no longer seats the player: the session is gone or over, the seat
## was given up, or the host removed them.
static func _is_out_of_the_session(result: FlockResult) -> bool:
	var code := result.error_code()
	return code == FlockError.MULTIPLAYER_SESSION_NOT_FOUND or code == FlockError.MULTIPLAYER_NOT_A_PARTICIPANT \
		or code == FlockError.MULTIPLAYER_KICKED


func _refuse_if_session_ended(held: FlockMultiplayerSession) -> FlockRequest:
	if not held.has_ended():
		return null
	return _refuse("This session has ended (%s)." % held.end_reason(),
		"Read the player's session with get_my_session(), or host or join another.")


static func _session_misread() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
		"The server's session answer is missing the session it is about."))


# ── Connecting players (FlockMultiplayerSession forwards here) ──────────────

func _session_publish_connection(held: FlockMultiplayerSession, values: Dictionary) -> FlockRequest:
	var mode: Variant = values.get("mode")
	if not mode is String or (mode as String).strip_edges().is_empty() or (mode as String).length() > 32:
		return _refuse("publish_connection() needs a \"mode\" of up to 32 characters, naming the game's way to connect.",
			"Pass the values with a mode, such as {\"mode\": \"steam\", \"lobby\": lobby_id}.")
	if not _json_safe(values):
		return _refuse_settings_not_json("publish_connection()", "values")
	return _change_session(held, "publish_multiplayer_session_connection", {"connection_info": _normalize(values)})


## The game set an auth_callback of its own, before or while start_multiplayer() started.
static func _refuse_games_own_auth_callback() -> FlockRequest:
	return _refuse("start_multiplayer() found an auth_callback of the game's own on this SceneMultiplayer; Flock checks who joins with it.",
		"Remove it (multiplayer.auth_callback = Callable()) and give the game's own check to the session's approve_joining_player instead.")


## The host asks Flock whose [param token] a joining player showed.
func _session_verify_join_token(held: FlockMultiplayerSession, token: String) -> FlockRequest:
	return _send("verify_join_token", {"token": token}, {"session_id": held.id})


func _session_start_multiplayer(held: FlockMultiplayerSession, port: int, api: MultiplayerAPI,
		wait_for_host_seconds: float) -> FlockRequest:
	var refused := _refuse_if_session_ended(held)
	if refused != null:
		return refused
	if _on_the_web:
		return FlockRequest._completed_with(_could_not_start(
			"A web build cannot open the UDP connection a direct connection needs.",
			"Host from a desktop or phone build, or connect with the game's own networking (such as a "
			+ "WebSocketMultiplayerPeer to a server the game runs) and share it with publish_connection()."))
	if port < 1 or port > 65535:
		return _refuse("start_multiplayer() needs a port from 1 to 65535, not %d." % port,
			"Pass the UDP port the host listens on, such as 7777.")
	if wait_for_host_seconds <= 0.0:
		return _refuse("start_multiplayer() needs a wait_for_host_seconds above 0, not %s." % wait_for_host_seconds,
			"Pass how long a player waits for the host to publish, such as 60.")
	if not held.use_relay in [FlockMultiplayerSession.RELAY_WHEN_NEEDED, FlockMultiplayerSession.RELAY_ALWAYS,
			FlockMultiplayerSession.RELAY_NEVER]:
		return _refuse("start_multiplayer() found use_relay \"%s\", which is none of the session's RELAY_ constants." % held.use_relay,
			"Set use_relay to RELAY_WHEN_NEEDED, RELAY_ALWAYS or RELAY_NEVER.")
	var tree := Engine.get_main_loop() as SceneTree
	if api == null and tree != null:
		api = tree.get_multiplayer()
	if api == null:
		return _refuse("start_multiplayer() found no MultiplayerAPI to start.",
			"Call it from a running game, or pass the MultiplayerAPI the scene tree polls.")
	if not api is SceneMultiplayer:
		return _refuse("start_multiplayer() needs a SceneMultiplayer, whose authentication step lets only the session's players in; this MultiplayerAPI is a %s." % api.get_class(),
			"Pass a SceneMultiplayer, or leave multiplayer_api empty to use the scene tree's.")
	if (api as SceneMultiplayer).auth_callback.is_valid() and not FlockJoinChecks.is_ours(api):
		return _refuse_games_own_auth_callback()
	var starting: FlockRequest = held._multiplayer_start.get_ref() if held._multiplayer_start != null else null
	if starting != null and not starting.is_done() and held._multiplayer_start_host_epoch == held._host_epoch:
		return _refuse("start_multiplayer() is already starting this session's networking.",
			"Wait for the first call's result; call it again only once that one failed.")
	var running := api.multiplayer_peer
	if running != null and not running is OfflineMultiplayerPeer \
			and running.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
		return _refuse("start_multiplayer() found a peer already running on this MultiplayerAPI.",
			"Close it first (multiplayer.multiplayer_peer.close()), then call start_multiplayer() again.")
	if starting != null and not starting.is_done():
		# Hosting moved since that start began: the game's start after host_changed replaces it. A host's
		# listening port is let go now (its peer may not be on the API yet); the rest it gives back when it resumes.
		var listening: ENetMultiplayerPeer = held._multiplayer_start_peer.get_ref() if held._multiplayer_start_peer != null else null
		_start_stopped(held, starting, listening, api, held._multiplayer_start_host_epoch, false,
			FlockError.COULD_NOT_START if held._multiplayer_start_as_host else FlockError.COULD_NOT_CONNECT)
	var out := FlockRequest.new()
	held._multiplayer_start = weakref(out)
	held._multiplayer_start_host_epoch = held._host_epoch
	held._multiplayer_start_as_host = held.is_host()
	held._multiplayer_start_peer = null
	if held.is_host():
		_listen_as_host(held, port, api, out)
	else:
		_connect_to_host(held, api, wait_for_host_seconds, out)
	return out


## The host listens, sets its peer, then publishes its addresses: its direct
## ones, its relay address, or both, as [member FlockMultiplayerSession.use_relay] says.
func _listen_as_host(held: FlockMultiplayerSession, port: int, api: MultiplayerAPI, out: FlockRequest) -> void:
	var _keep_alive := self  # a coroutine does not keep its object alive across an await
	var host_epoch := held._host_epoch
	var choice := held.use_relay
	var peer := ENetMultiplayerPeer.new()
	if choice == FlockMultiplayerSession.RELAY_ALWAYS:
		# Reached through the relay alone: nobody else on any network gets to the port.
		peer.set_bind_ip("127.0.0.1")
	# Room for the most players a session seats, so update(max_players) needs no restart; the join checks
	# let in only the seated.
	var made := peer.create_server(port, maxi(_MOST_SEATS - 1, held.max_players - 1))
	if made != OK:
		out._complete(_could_not_start(
			"Godot's networking could not listen on port %d (%s): another program, or another copy of the game, may listen on it." % [port, error_string(made)],
			"Pass start_multiplayer() another port, or close what listens on %d." % port))
		return
	held._multiplayer_start_peer = weakref(peer)
	var opening: FlockRequest = _open_relay(held, _relay_timing) if choice != FlockMultiplayerSession.RELAY_NEVER else null
	if opening != null:
		# A start cancelled while the relay opens stops it opening, so the port is let go at once.
		out.completed.connect(func(_result: FlockResult) -> void:
			if not opening.is_done():
				opening.cancel(), CONNECT_ONE_SHOT)
	var values := {}
	if choice != FlockMultiplayerSession.RELAY_ALWAYS:
		var found: Dictionary = await _find_my_addresses(choice)
		if _start_stopped(held, out, peer, api, host_epoch, false, FlockError.COULD_NOT_START):
			_give_back(opening)
			return
		values = FlockDirectAddresses.direct_values(found["lan"], found["public"], port)
	var relay: FlockRelayConnection = null
	if opening != null:
		var opened: FlockResult = await _relay_opened(opening)
		if opened.ok:
			relay = opened.value
		if _start_stopped(held, out, peer, api, host_epoch, false, FlockError.COULD_NOT_START):
			if relay != null:
				relay.close()
			return
		if not opened.ok and choice == FlockMultiplayerSession.RELAY_ALWAYS:
			peer.close()
			out._complete(opened)
			return
		if not opened.ok and opened.error.message != _RELAY_SWITCHED_OFF:
			push_warning("[Flock] The session is hosted without Flock's relay, so only players who reach this device directly can join: %s" % opened.error.describe())
	if values.is_empty() and relay == null:
		peer.close()
		out._complete(_could_not_start("This device has no network address to publish.",
			"Connect the device to a network, then call start_multiplayer() again."))
		return
	if FlockJoinChecks.install(api, peer, held, true, "", _join_hold_seconds, _join_check_seconds) == null:
		peer.close()
		if relay != null:
			relay.close()
		out._complete(_refuse_games_own_auth_callback().result)
		return
	api.multiplayer_peer = peer
	if relay != null:
		values = FlockRelayPlay.host_values(values, relay)
		var bridge := FlockRelayBridge.for_host(port)
		relay.carry_through(bridge)
		# Lets the seats' relay addresses and the relay's own IP in (FlockMultiplayerSession._let_relayed_players_in).
		FlockRelayPlay.keep(held, relay, bridge, peer, api, host_epoch)
		if choice == FlockMultiplayerSession.RELAY_WHEN_NEEDED:
			_go_direct(bridge)
	var publishing := _session_publish_connection(held, values)
	# A start replaced meanwhile sends these addresses no more (no retry after the newer start's publish).
	out.completed.connect(func(_result: FlockResult) -> void: publishing.cancel(), CONNECT_ONE_SHOT)
	var published: FlockResult = await _result_of(publishing)
	if _start_stopped(held, out, peer, api, host_epoch, true, FlockError.COULD_NOT_START):
		return
	if not published.ok:
		_close_started_peer(peer, api)
		out._complete(published)
		return
	out._complete(FlockResult.success(peer))


## Closes the relay [param opening] opened, or stops it opening.
static func _give_back(opening: FlockRequest) -> void:
	if opening == null:
		return
	if opening.is_done() and opening.result != null and opening.result.ok:
		(opening.result.value as FlockRelayConnection).close()
	opening.cancel()


## [param opening]'s result, with a relay that stopped as it opened told as lost.
static func _relay_opened(opening: FlockRequest) -> FlockResult:
	var opened: FlockResult = await _result_of(opening)
	if opened.ok and (opened.value as FlockRelayConnection).has_stopped():
		return _relay_stopped(opened.value, "as soon as it opened")
	return opened


static func _relay_stopped(relay: FlockRelayConnection, when: String) -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.RELAY_LOST,
		"Flock's relay at %s stopped %s." % [relay.way(), when]).with_fix(
		"Call start_multiplayer() again, which opens the relay afresh."))


## A player waits for the host's connection, picks its way (a direct address,
## Flock's relay, or the host's LAN address before the relay), connects and waits
## until the connection is up or has failed.
func _connect_to_host(held: FlockMultiplayerSession, api: MultiplayerAPI, wait_for_host_seconds: float,
		out: FlockRequest) -> void:
	var _keep_alive := self  # a coroutine does not keep its object alive across an await
	var tree := Engine.get_main_loop() as SceneTree
	var until := Time.get_ticks_msec() + int(wait_for_host_seconds * 1000.0)
	while held.connection.is_empty():
		if out.is_done():
			return
		if held.has_ended() or held.is_host() or Time.get_ticks_msec() >= until:
			out._complete(_host_never_published(held, wait_for_host_seconds))
			return
		await tree.process_frame
	var connection := held.connection
	var host_epoch := held._host_epoch
	var choice := held.use_relay
	# A relay connection carries the host's direct addresses too, unless it hosts through the relay alone.
	if not str(connection.get("mode", "")) in [FlockDirectAddresses.MODE_DIRECT, FlockRelayPlay.MODE_RELAY]:
		out._complete(_could_not_connect(
			"The host published a connection of the game's own (mode \"%s\"), not a direct one." % str(connection.get("mode", "")),
			"Read FlockMultiplayerSession.connection and connect with the game's own networking."))
		return
	var host_relay := FlockRelayPlay.host_relay_address(connection) if choice != FlockMultiplayerSession.RELAY_NEVER else {}
	if choice == FlockMultiplayerSession.RELAY_ALWAYS and host_relay.is_empty():
		out._complete(FlockResult.failure(FlockError.make(FlockError.RELAY_NOT_OFFERED,
			"This player connects through Flock's relay only (use_relay is RELAY_ALWAYS), and the host published no relay address.").with_fix(
			"Set use_relay to RELAY_WHEN_NEEDED on this player, or let the host's game reach Flock's relay (use_relay not RELAY_NEVER, the relay on in the Flock dashboard), then call start_multiplayer() again.")))
		return
	var target := {}
	var my_public := ""
	if choice != FlockMultiplayerSession.RELAY_ALWAYS:
		if FlockDirectAddresses.needs_public_address(connection):
			my_public = (await _find_my_addresses())["public"]
		if _start_stopped(held, out, null, api, host_epoch):
			return
		target = FlockDirectAddresses.choose(connection, my_public,
			FlockDirectAddresses.lan_addresses(_local_addresses.call()))
	if target.is_empty() and host_relay.is_empty():
		if choice == FlockMultiplayerSession.RELAY_NEVER and not FlockRelayPlay.host_relay_address(connection).is_empty():
			out._complete(_could_not_connect(
				"The host is reached through Flock's relay alone (it hosts with use_relay RELAY_ALWAYS), and this player never uses the relay (use_relay is RELAY_NEVER).",
				"Set use_relay to RELAY_WHEN_NEEDED on this player, then call start_multiplayer() again."))
			return
		out._complete(_could_not_connect("The host's published connection holds no IPv4 address and port.",
			"The host's game calls start_multiplayer() again, which publishes both."))
		return
	# Off the host's network, a host with a relay address is reached through it; on it (the same public
	# address: a host that published none may be anywhere), the LAN goes first.
	var on_hosts_network: bool = not target.is_empty() and target["is_lan"] and not my_public.is_empty() \
		and my_public == str(connection.get(FlockDirectAddresses.PUBLIC_ADDRESS, ""))
	var tried_directly := not target.is_empty() and (host_relay.is_empty() or on_hosts_network)
	if tried_directly:
		var give_up := _connect_give_up_milliseconds if host_relay.is_empty() else int(FlockRelayPlay.LAN_TRY_SECONDS * 1000)
		if not await _connect_and_wait(held, api, out, connection, host_epoch, target["address"], target["port"], give_up):
			return
		if host_relay.is_empty():
			_tell_no_answer(out, connection, target)
			return
	var opening := _open_relay(held, _relay_timing, str(connection.get(FlockRelayPlay.RELAY_SERVER, "")))
	# A start replaced or cancelled while the relay opens stops it opening.
	out.completed.connect(func(_result: FlockResult) -> void: opening.cancel(), CONNECT_ONE_SHOT)
	var opened: FlockResult = await _relay_opened(opening)
	if _start_stopped(held, out, null, api, host_epoch):
		if opened.ok:
			(opened.value as FlockRelayConnection).close()
		return
	if not opened.ok:
		# Owner, 2026-12-10: a player whose own relay cannot open tries the host's direct address before failing.
		if choice == FlockMultiplayerSession.RELAY_WHEN_NEEDED and not target.is_empty() and not tried_directly:
			if not await _connect_and_wait(held, api, out, connection, host_epoch, target["address"], target["port"],
					_connect_give_up_milliseconds):
				return
			opened.error.message += " The host's %s address %s:%d did not answer either." % [
				"LAN" if target["is_lan"] else "public", target["address"], target["port"]]
		out._complete(opened)
		return
	var relay: FlockRelayConnection = opened.value
	# The host lets this player's relay address in once it reads it on the seat.
	var seating := _change_session(held, "publish_seat_connection_info", {"connection_info": FlockRelayPlay.seat_values(relay)})
	# A start replaced meanwhile sends this relay address no more (no retry after the newer start's publish).
	out.completed.connect(func(_result: FlockResult) -> void: seating.cancel(), CONNECT_ONE_SHOT)
	var seated: FlockResult = await _result_of(seating)
	if _start_stopped(held, out, null, api, host_epoch) or not seated.ok:
		relay.close()
		if not out.is_done():
			out._complete(seated)
		return
	if relay.has_stopped():
		out._complete(_relay_stopped(relay, "before the host answered"))
		return
	var bridge := FlockRelayBridge.for_player(host_relay["address"], host_relay["port"])
	if bridge == null:
		relay.close()
		out._complete(_could_not_start("No socket could be opened on this device to carry Godot's networking through Flock's relay.",
			"Check the device allows the game to open network connections, then call start_multiplayer() again."))
		return
	var never_answered := await _connect_and_wait(held, api, out, connection, host_epoch, "127.0.0.1", bridge.local_port(),
		_connect_give_up_milliseconds, relay, bridge)
	# Once the player is let in, FlockRelayPlay.keep gives the relay back when the peer stops; a start that failed, here.
	if held._relay != relay:
		relay.close()
	elif choice == FlockMultiplayerSession.RELAY_WHEN_NEEDED:
		_go_direct(bridge)
	if never_answered:
		out._complete(_could_not_connect("No answer from the host through Flock's relay at %s (its relay address %s)." % [
			relay.way(), connection[FlockRelayPlay.RELAY_ADDRESS]],
			"Check the host's game still runs, then call start_multiplayer() again; if it keeps happening, the host calls start_multiplayer() again, which opens its relay afresh."))


## Has [param bridge] try a direct path to each relayed peer the game lets in
## (RELAY_ALWAYS never does: it keeps both ends' addresses hidden). The STUN
## servers' names are looked up here, once, not by every link on the relay thread.
func _go_direct(bridge: FlockRelayBridge) -> void:
	var _keep_alive := self  # a coroutine does not keep its object alive across an await
	var servers: Array = await FlockDirectAddresses.servers_looked_up(_stun_servers if _stun_servers != null else [])
	bridge.go_direct(servers, FlockDirectAddresses.lan_addresses(_local_addresses.call()))


## Connects Godot's networking to [param address]:[param port] with a fresh join
## token and waits up to [param give_up_milliseconds] for the host to answer, then
## as long as any start for its join check. Answers [param out] (let in, turned
## away, the relay lost, or the start stopped) and returns false; or returns true,
## the peer closed, when the host never let it in. With [param relay], the
## connection runs through [param bridge] on it, and the relay is kept once the
## player is let in (lost before then, the start fails instead).
func _connect_and_wait(held: FlockMultiplayerSession, api: MultiplayerAPI, out: FlockRequest, connection: Dictionary,
		host_epoch: int, address: String, port: int, give_up_milliseconds: int,
		relay: FlockRelayConnection = null, bridge: FlockRelayBridge = null) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	var minted: FlockResult = await _result_of(_send("mint_join_token", null, {"session_id": held.id}))
	if _start_stopped(held, out, null, api, host_epoch):
		return false
	if not minted.ok:
		out._complete(minted)
		return false
	var token: Variant = minted.value.get("token") if minted.value is Dictionary else null
	if not token is String or (token as String).is_empty():
		out._complete(FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
			"The server's join token answer is missing the token.")))
		return false
	var peer := ENetMultiplayerPeer.new()
	var made := peer.create_client(address, port)
	if made != OK:
		out._complete(_could_not_start("Godot's networking could not start a connection (%s)." % error_string(made),
			"Check the device has a network connection, then call start_multiplayer() again."))
		return false
	if _connect_timeout_milliseconds > 0:
		peer.get_peer(1).set_timeout(1, _connect_timeout_milliseconds, _connect_timeout_milliseconds)
	var checks := FlockJoinChecks.install(api, peer, held, false, token, _join_hold_seconds)
	if checks == null:
		peer.close()
		out._complete(_refuse_games_own_auth_callback().result)
		return false
	api.multiplayer_peer = peer
	if relay != null:
		# The game's own ENet socket, and no other program on this device, reaches the host. Its port is
		# known once it has sent: the first poll sends the connect.
		peer.poll()
		bridge.set_game_port(peer.host.get_local_port())
		relay.carry_through(bridge)
	# ENet itself gives up on a host that never answers, after about 30 seconds; the
	# SDK gives up a little later, for a peer nothing polls. Once connected, the
	# host holds the player until it lets it in or refuses it.
	var started_at := Time.get_ticks_msec()
	var give_up_at := started_at + give_up_milliseconds
	while not checks._let_in and not checks._turned_away and Time.get_ticks_msec() < give_up_at:
		if peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
			break
		if relay != null and relay.has_stopped():
			break
		if peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
			# The host answered: a short try (the LAN before the relay) waits for its join check as long as any.
			give_up_at = maxi(give_up_at, started_at + _connect_give_up_milliseconds)
		await tree.process_frame
		if _start_stopped(held, out, peer, api, host_epoch, true):
			return false
		if held.connection != connection:
			_close_started_peer(peer, api)
			out._complete(_could_not_connect("The host published a new way to reach it while this player connected.",
				"Call start_multiplayer() again, which connects the new way."))
			return false
	var relay_lost := relay != null and relay.has_stopped()
	if checks._let_in and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED and not relay_lost:
		if relay != null:
			FlockRelayPlay.keep(held, relay, bridge, peer, api, host_epoch)
		out._complete(FlockResult.success(peer))
		return false
	_close_started_peer(peer, api)
	checks.remove()
	# The host holds a player no longer than its auth_timeout, so a player it held is turned away before this gives up.
	if checks._turned_away:
		out._complete(FlockResult.failure(checks.refusal_error(_join_hold_seconds)))
		return false
	if relay_lost:
		# Told by the start alone, not as a host that never answered: the session's signal is for a relay kept once let in.
		out._complete(_relay_stopped(relay, "before the host answered"))
		return false
	return true


static func _tell_no_answer(out: FlockRequest, connection: Dictionary, target: Dictionary) -> void:
	var lan_only := not connection.has(FlockDirectAddresses.PUBLIC_ADDRESS)
	var fix := ("Allow the game through the host's firewall on UDP port %d." % target["port"]) if target["is_lan"] \
		else ("A player on another network reaches the host only when the host's router forwards UDP port %d to it, and its firewall lets the game in." % target["port"])
	if lan_only:
		fix = "Play on the host's network, or let the host's game reach the internet, then the host calls start_multiplayer() again so it publishes its public address. " + fix
	out._complete(_could_not_connect("No answer from the host at %s:%d (its %s address%s)." % [
		target["address"], target["port"], "LAN" if target["is_lan"] else "public",
		"; it published no public address, so only players on its network reach it" if lan_only else ""], fix))


## True, with [param peer] closed and [param out] answered, once the start no
## longer matters: the game cancelled it, the session ended, hosting moved since
## [param host_epoch], or (once [param peer] is set on [param api]) another peer
## took its place there.
func _start_stopped(held: FlockMultiplayerSession, out: FlockRequest, peer: ENetMultiplayerPeer, api: MultiplayerAPI,
		host_epoch: int, peer_is_set: bool = false, code: String = FlockError.COULD_NOT_CONNECT) -> bool:
	var message := ""
	var fix := "Call start_multiplayer() again: it listens when this player hosts, and connects to the host otherwise."
	if held.has_ended():
		message = "The session ended (%s) while its networking started." % held.end_reason()
		fix = "Host or join another session, then call start_multiplayer() on it."
	elif held._host_epoch != host_epoch:
		message = "Hosting moved while the session's networking started."
	elif peer_is_set and api.multiplayer_peer != peer:
		message = "Another peer was set on the MultiplayerAPI while start_multiplayer() started."
		fix = "Let one peer own the MultiplayerAPI: wait for start_multiplayer()'s result before setting another."
	elif not out.is_done():
		return false
	if peer != null:
		_close_started_peer(peer, api)
	if not out.is_done():
		var error := FlockError.make(code, message)
		error.fix = fix
		out._complete(FlockResult.failure(error))
	return true


## Closes [param peer], and when it is still the one set on [param api] puts
## Godot's offline peer back (a null peer logs an error on every multiplayer call).
static func _close_started_peer(peer: ENetMultiplayerPeer, api: MultiplayerAPI) -> void:
	if api.multiplayer_peer == peer:
		api.multiplayer_peer = OfflineMultiplayerPeer.new()
	peer.close()


## This device's LAN addresses and its public address (empty when no STUN server
## answers). The STUN servers are read from Flock once. A host (its
## [param host_use_relay] given; empty for a player) whose public address stays
## unknown is told once.
func _find_my_addresses(host_use_relay: String = "") -> Dictionary:
	var _keep_alive := self  # a coroutine does not keep its object alive across an await
	var why := "no STUN server answered"
	if _stun_servers == null:
		var read: FlockResult = await _result_of(_send("mint_relay_credentials"))
		if read.ok:
			_stun_servers = FlockDirectAddresses.stun_servers_in(read.value)
		else:
			why = "the STUN servers could not be read from Flock: %s" % read.error.message
	var servers: Array = _stun_servers if _stun_servers != null else []
	var public_address: String = await FlockDirectAddresses.find_public_address(servers)
	if public_address.is_empty() and not host_use_relay.is_empty() and not _told_public_address_unknown:
		_told_public_address_unknown = true
		push_warning(_public_address_unknown_warning(why, host_use_relay))
	return {"lan": FlockDirectAddresses.lan_addresses(_local_addresses.call()), "public": public_address}


## What a host whose public address could not be found ([param why]) is told,
## as its [param use_relay] lets players on other networks in or not.
static func _public_address_unknown_warning(why: String, use_relay: String) -> String:
	var told := "[Flock] This device's public address could not be found (%s), so it publishes no public address: " % why
	if use_relay == FlockMultiplayerSession.RELAY_NEVER:
		return told + "only players on its own network can join, as it hosts without Flock's relay (use_relay is RELAY_NEVER). Set use_relay to RELAY_WHEN_NEEDED to let players on other networks join through the relay."
	return told + "players on other networks join only through Flock's relay, and cannot join while the relay is switched off for the game in the Flock dashboard."


## Opens this player's address on Flock's relay for [param held]: mints the relay
## logins for its seat, then opens the first way in that works
## ([FlockRelayWays]). Completes with a [FlockRelayConnection], which the caller
## closes; cancelling the request closes every way still opening. With
## [param server] ("name:port", the host's relay_server), only on that relay server, by any way in.
func _open_relay(held: FlockMultiplayerSession, timing: FlockRelayConnection.Timing = null, server: String = "") -> FlockRequest:
	var refused := _refuse_if_session_ended(held)
	if refused != null:
		return refused
	if _on_the_web:
		return FlockRequest._completed_with(_could_not_start(
			"A web build cannot open the UDP or TCP connections Flock's relay needs.",
			"Host from a desktop or phone build, or connect with the game's own networking (such as a "
			+ "WebSocketMultiplayerPeer to a server the game runs) and share it with publish_connection()."))
	var out := FlockRequest.new()
	_when_done(_send("mint_relay_credentials", {"session_id": held.id}, {}, {}, true, 0, out), func(read: FlockResult) -> void:
		if out.is_done():
			return
		if not read.ok:
			out._complete(read)
			return
		if held.has_ended():
			out._complete(_refuse_if_session_ended(held).result)
			return
		if _stun_servers == null:  # the same answer lists them: a relayed player asks them for its direct path
			_stun_servers = FlockDirectAddresses.stun_servers_in(read.value)
		var logins := FlockRelayWire.logins_in(read.value)
		if logins.is_empty():
			var paused: bool = read.value is Dictionary and read.value.get("relay_paused") == true
			if not paused and not FlockRelayWire.lists_no_login(read.value):
				out._complete(FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
					"Flock's answer naming its relay servers could not be read: it holds no list of servers, or relay logins in no form this version of the Flock SDK uses.").with_fix(
					"Update the Flock SDK to its newest version, which reads Flock's newest answer; meanwhile players connect directly.")))
				return
			out._complete(FlockResult.failure(FlockError.make(FlockError.RELAY_NOT_OFFERED,
				"The studio's relay is paused until its bill is paid." if paused else _RELAY_SWITCHED_OFF).with_fix(
				"Settle the studio's bill in the Flock dashboard; meanwhile players connect directly." if paused
				else "Turn the relay on for the game in the Flock dashboard, or connect players directly.")))
			return
		if not server.is_empty():
			# Only the host's relay server holds addresses that reach the host's (by any way in to it).
			var server_name := server.rsplit(":", true, 1)[0].to_lower()
			logins = logins.filter(func(login: Dictionary) -> bool: return str(login["host"]).to_lower() == server_name)
			if logins.is_empty():
				out._complete(FlockResult.failure(FlockError.make(FlockError.RELAY_NOT_OFFERED,
					"Flock lists no login for this player on the relay server the host is on (%s)." % server).with_fix(
					"The host calls start_multiplayer() again, which opens a relay server Flock lists for every player.")))
				return
		var opening := FlockRelayWays.open_first(logins, timing)
		out.completed.connect(func(_result: FlockResult) -> void:
			if not opening.is_done():
				opening.cancel(), CONNECT_ONE_SHOT)
		opening.completed.connect(func(result: FlockResult) -> void:
			# A session that ended while the relay opened holds no seat for it: the address is given back.
			if result.ok and (held.has_ended() or out.is_done()):
				(result.value as FlockRelayConnection).close()
			if not out.is_done():
				out._complete(result if not held.has_ended() else _refuse_if_session_ended(held).result), CONNECT_ONE_SHOT))
	return out


static func _result_of(request: FlockRequest) -> FlockResult:
	if request.is_done() and request.result != null:
		return request.result
	return await request.completed


static func _host_never_published(held: FlockMultiplayerSession, waited: float) -> FlockResult:
	var error := FlockError.make(FlockError.HOST_NEVER_PUBLISHED, "")
	if held.has_ended():
		error.message = "The session ended (%s) before its host published how to reach it." % held.end_reason()
		error.fix = "Host or join another session, then call start_multiplayer() on it."
	elif held.is_host():
		error.message = "Hosting moved to this player while it waited for the host to publish."
		error.fix = "Call start_multiplayer() again: this player hosts now, so it listens and publishes."
	else:
		error.message = "The host published no way to reach it within %s seconds." % waited
		error.fix = "Make sure the host's game calls start_multiplayer() and runs, then call it again; pass a longer wait_for_host_seconds when the host starts slowly."
	return FlockResult.failure(error)


static func _could_not_start(message: String, fix: String) -> FlockResult:
	var error := FlockError.make(FlockError.COULD_NOT_START, message)
	error.fix = fix
	return FlockResult.failure(error)


static func _could_not_connect(message: String, fix: String) -> FlockResult:
	var error := FlockError.make(FlockError.COULD_NOT_CONNECT, message)
	error.fix = fix
	return FlockResult.failure(error)


# ── Matchmaking ──────────────────────────────────────────────────────────────

## Searches for a match alone, in the queue named [param queue_name] (as it is
## named in the Flock dashboard, letter case included; spaces around it are
## dropped), carrying [param attributes], the game's own data, which the server
## keeps with the search and never reads. Completes with a [FlockMatchSearch]
## once the server has queued it: its [signal FlockMatchSearch.matched] hands
## over the session the match seats the player in. A player searches once at a
## time per game: a search left from an earlier launch is cancelled and this one
## made in its place; another running search is refused with
## `matchmaking.already_queued`. To search with a party, its leader calls
## [method FlockParty.find_match]. [param rules] carries what a queue that matches
## by region or skill needs ([FlockMatchRules]); a queue without such rules needs none.
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.find_match("duel").completed
## if result.ok:
##     var search: FlockMatchSearch = result.value
##     search.matched.connect(_start_game)
## [/codeblock]
func find_match(queue_name: String, attributes: Dictionary = {}, rules: FlockMatchRules = null) -> FlockRequest:
	return _find_match(queue_name, attributes, null, "find_match()", rules)


func _party_find_match(party: FlockParty, queue_name: String, attributes: Dictionary,
		rules: FlockMatchRules) -> FlockRequest:
	var refused := _refuse_if_ended(party)
	if refused != null:
		return refused
	return _find_match(queue_name, attributes, party, "FlockParty.find_match()", rules)


## Looks the queue up by its name, then makes the search. One search is made at
## a time: another find_match() while one is on its way is refused.
func _find_match(queue_name: String, attributes: Dictionary, party: FlockParty, call: String,
		rules: FlockMatchRules = null) -> FlockRequest:
	if not _session.is_signed_in():
		return _require_sign_in("Searching for a match")
	var name := queue_name.strip_edges()
	if name.is_empty():
		return _refuse("%s was given no queue name." % call,
			"Pass the queue's name as it is in the Flock dashboard, letter case included.")
	if not _json_safe(attributes):
		return _refuse_settings_not_json(call, "attributes")
	var refused := _refuse_bad_rules(rules, call, party != null)
	if refused != null:
		return refused
	# Written now, as checked: a change to the rules while the queue is looked up is not sent.
	var rule_values := _rules_body(rules)
	if _search_starting != null and not _search_starting.is_done():
		return _refuse("%s was called while another search was still being made." % call,
			"Wait for the first call's answer, or cancel that request, before searching again.")
	if _search != null and not _search.has_ended():
		# Refused here, not left to the server: one matched a moment ago is no longer queued
		# there, so the server would make a second search beside the match's seat.
		var error := FlockError.make(FlockError.MATCHMAKING_ALREADY_QUEUED,
			"%s was called while search %s still runs." % [call, _search.id])
		error.fix = "Wait for that search's ended signal, or cancel it with FlockMatchSearch.cancel(), then search again."
		return FlockRequest._completed_with(FlockResult.failure(error))
	var session := _session
	var sign_in_number := _session._sign_in_number()
	var out := FlockRequest.new()
	_search_starting = out
	_when_done(_send("get_queue_by_name", null, {"name": name}, {}, true, 0, out), func(found: FlockResult) -> void:
		if not found.ok:
			out._complete(found)
			return
		if not _has_an_id(found.value):
			out._complete(_search_misread())
			return
		if _is_over(session, sign_in_number):
			out._complete(_search_ended_while_on_its_way(call))
			return
		var body := {"queue_id": str((found.value as Dictionary)["id"])}
		if not attributes.is_empty():
			body["attributes"] = _normalize(attributes)
		if party != null:
			body["party_id"] = party.id
		body.merge(rule_values)
		_make_search(body, party, session, sign_in_number, call, out, true))
	return out


## Refuses [param rules] holding a value the server would refuse; null when they are
## fine. Set for other players only on a party's search ([param for_party]).
static func _refuse_bad_rules(rules: FlockMatchRules, call: String, for_party: bool) -> FlockRequest:
	if rules == null:
		return null
	if not rules._members.is_empty() and not for_party:
		return _refuse("%s was given rules set for other players (set_for_member()), which only a party's search carries." % call,
			"Leave set_for_member() out of a search alone, or search with the party through FlockParty.find_match().")
	if rules._members.size() > 16:
		return _refuse("%s was given rules for %d members; a party's search carries rules for up to 16." % [call, rules._members.size()],
			"Call set_for_member() only for the party's own members.")
	var refused := _refuse_bad_rule_values(rules, call, "rules")
	if refused != null:
		return refused
	for player_id in rules._members:
		var own: FlockMatchRules = rules._members[player_id]
		if not own._members.is_empty():
			return _refuse("%s was given rules for member %s that set rules for other members themselves." % [call, player_id],
				"Call set_for_member() on the rules passed to %s only, never on a member's own rules." % call)
		refused = _refuse_bad_rule_values(own, call, "member %s's rules" % player_id)
		if refused != null:
			return refused
	return null


## Refuses a region, skill or ping out of the server's range; [param whose] names the rules.
static func _refuse_bad_rule_values(rules: FlockMatchRules, call: String, whose: String) -> FlockRequest:
	var region := rules.region.strip_edges()
	if region.length() > 32:
		return _refuse("%s was given %s with a region of %d characters; a region holds up to 32." % [call, whose, region.length()],
			"Name the region in 32 characters or fewer, such as \"eu-west\", the same for every player who should match together.")
	var skill: Variant = rules.skill
	if skill != null and (not (skill is int or skill is float) or not is_finite(float(skill)) or absf(float(skill)) > 1000000000.0):
		return _refuse("%s was given %s with a skill of %s; a skill is a number from -1,000,000,000 to 1,000,000,000." % [call, whose, str(skill)],
			"Set skill to the player's rating on the game's own scale (an int or a float), or leave it null to send none.")
	if rules.pings.size() > 32:
		return _refuse("%s was given %s with %d pings; a search carries up to 32." % [call, whose, rules.pings.size()],
			"Send the pings of up to 32 regions the game matches in.")
	var regions_seen := {}
	for label in rules.pings:
		if not label is String or (label as String).strip_edges().is_empty() or (label as String).strip_edges().length() > 32:
			return _refuse("%s was given %s with a ping for the region \"%s\"; a region name is 1 to 32 characters." % [call, whose, str(label)],
				"Key pings by the region names the game uses for region, such as {\"eu-west\": 32}.")
		if regions_seen.has((label as String).strip_edges()):
			return _refuse("%s was given %s with two pings for the region \"%s\" once the spaces around the names are dropped." % [call, whose, (label as String).strip_edges()],
				"Give each region one ping, keyed by its name without spaces around it.")
		regions_seen[(label as String).strip_edges()] = true
		var ping: Variant = rules.pings[label]
		if not (ping is int or ping is float) or not is_finite(float(ping)) or float(ping) != floorf(float(ping)) \
				or float(ping) < 0.0 or float(ping) > 60000.0:
			return _refuse("%s was given %s with a ping of %s to \"%s\"; a ping is a whole number of milliseconds from 0 to 60,000." % [call, whose, str(ping), label],
				"Pass the round trip the game measured to the region, rounded to whole milliseconds, from 0 to 60000.")
	return null


## What [param rules] sets, as a search's body names it: the leader's (or the lone
## player's) at the top, each member's own under `members`, and nothing for a value
## left unset.
static func _rules_body(rules: FlockMatchRules) -> Dictionary:
	if rules == null:
		return {}
	var body := _rule_values(rules)
	var members := {}
	for player_id in rules._members:
		var own := _rule_values(rules._members[player_id])
		if not own.is_empty():
			members[player_id] = own
	if not members.is_empty():
		body["members"] = members
	return body


static func _rule_values(rules: FlockMatchRules) -> Dictionary:
	var values := {}
	if not rules.region.strip_edges().is_empty():
		values["region"] = rules.region.strip_edges()
	if rules.skill != null:
		values["skill"] = _normalize(rules.skill)
	if not rules.pings.is_empty():
		var pings := {}
		for label in rules.pings:
			pings[(label as String).strip_edges()] = int(rules.pings[label])
		values["pings"] = pings
	return values


## Sends the search; [param may_replace] allows one replacement of a search left
## from before (a lost answer's search, re-sent, is refused and replaced so too).
func _make_search(body: Dictionary, party: FlockParty, session: FlockSession, sign_in_number: int,
		call: String, out: FlockRequest, may_replace: bool) -> void:
	var player_id := session.player_id()
	_when_done(_send("create_ticket", body, {}, {}, true, 0, out), func(result: FlockResult) -> void:
		if not result.ok:
			if may_replace and result.error_code() == FlockError.MATCHMAKING_ALREADY_QUEUED \
					and not out.is_done() and not _is_over(session, sign_in_number):
				_replace_an_earlier_search(body, party, session, sign_in_number, call, out, result)
			else:
				out._complete(result)
			return
		var own := _own_ticket(result.value, player_id)
		if own.is_empty():
			out._complete(_search_misread())
			return
		if _is_over(session, sign_in_number):
			out._complete(_search_ended_while_on_its_way(call))
			return
		if out.was_cancelled():
			# The game gave up while it was being made: nothing is left searching.
			if _search != null and _search.id == str(own["id"]):
				_search_cancel(_search)
			else:
				_cancel_or_give_up(str(own["id"]), func(_cancelled: FlockResult, _ending: String) -> void: pass)
			return
		_settle_search_reads_sent_so_far()
		# A reading that landed first already holds it.
		if _search != null and _search.id == str(own["id"]):
			out._complete(FlockResult.success(_search))
			return
		out._complete(FlockResult.success(_hold_search(own, party))))


## [param refusal] said the player already searches: a search left from an earlier
## launch (one this game holds is refused before sending), alone or this party's, is cancelled and
## this one made in its place; any other is the refusal's to report.
func _replace_an_earlier_search(body: Dictionary, party: FlockParty, session: FlockSession, sign_in_number: int,
		call: String, out: FlockRequest, refusal: FlockResult) -> void:
	_when_done(_send("get_current_ticket", null, {}, {}, true, 1), func(read: FlockResult) -> void:
		var earlier: Dictionary = read.value if read.ok and read.value is Dictionary else {}
		var earlier_party := str(earlier["party_id"]) if earlier.get("party_id") is String else ""
		var replaceable := str(earlier.get("status", "")) == "queued" \
			and (earlier_party.is_empty() or (party != null and earlier_party == party.id))
		if not replaceable or out.is_done() or _is_over(session, sign_in_number):
			out._complete(refusal)
			return
		_cancel_or_give_up(str(earlier["id"]), func(_cancelled: FlockResult, _ending: String) -> void:
			if out.is_done() or _is_over(session, sign_in_number):
				out._complete(refusal)
				return
			print("[Flock] A search left from before was cancelled; this one takes its place.")
			_make_search(body, party, session, sign_in_number, call, out, false)))


## The calling player's own ticket among those a search answers (a party's
## answers every member's), or empty.
static func _own_ticket(tickets: Variant, player_id: String) -> Dictionary:
	if tickets is Array:
		for ticket in tickets:
			if ticket is Dictionary and str(ticket.get("player_id", "")) == player_id and _has_an_id(ticket):
				return ticket
	return {}


# ── Cancelling ───────────────────────────────────────────────────────────────

## Cancels [param search] on the server; [method FlockMatchSearch.cancel]
## forwards here. A failed cancel keeps the search, and it is read again, so a
## change dropped while the cancel was out is not lost.
func _search_cancel(search: FlockMatchSearch) -> FlockRequest:
	if search.has_ended():
		return _refuse("This search has ended (%s)." % search.end_reason(),
			"Search again with find_match(), or FlockParty.find_match() as a party's leader.")
	search._cancelling = true
	var out := FlockRequest.new()
	_cancel_or_give_up(search.id, func(result: FlockResult, ending: String) -> void:
		if not result.ok:
			search._cancelling = false
			if search == _search:
				_read_search_again()
			out._complete(result)
			return
		if search == _search:
			_settle_search_reads_sent_so_far()
		_end_search(search, ending)
		out._complete(FlockResult.success(search)))
	return out


## Cancels the ticket [param ticket_id]. One the server matched a moment before
## gives up the seat the match gave, so a player who cancelled is not left in a
## game. Calls [param done] with the cancel's result and the reason the search
## ended with: [constant FlockMatchSearch.END_CANCELLED], or what ended it first.
func _cancel_or_give_up(ticket_id: String, done: Callable) -> void:
	_when_done(_send("cancel_ticket", null, {"ticket_id": ticket_id}), func(result: FlockResult) -> void:
		if result.ok or result.error_code() == FlockError.MATCHMAKING_TICKET_NOT_FOUND:
			done.call(FlockResult.success(null), FlockMatchSearch.END_CANCELLED)
		elif result.error_code() == FlockError.MATCHMAKING_TICKET_NOT_CANCELABLE:
			_give_up_what_the_ticket_became(ticket_id, done)
		else:
			done.call(result, ""))


## The ticket was no longer queued when its cancel arrived: it is read to learn
## why, and a match's seat is given up.
func _give_up_what_the_ticket_became(ticket_id: String, done: Callable) -> void:
	_when_done(_send("get_ticket", null, {"ticket_id": ticket_id}), func(read: FlockResult) -> void:
		if not read.ok or not _has_an_id(read.value):
			done.call(read if not read.ok else _search_misread(), "")
			return
		var ending := FlockMatchSearch._ending_in(read.value)
		var seat_id := _session_id_of(read.value)
		if ending != FlockMatchSearch.END_MATCHED or seat_id.is_empty():
			var other := ending != FlockMatchSearch.END_MATCHED and not ending.is_empty()
			done.call(FlockResult.success(null), ending if other else FlockMatchSearch.END_CANCELLED)
			return
		var leaving: FlockRequest
		if _multiplayer_session != null and _multiplayer_session.id == seat_id:
			leaving = _session_leave(_multiplayer_session)
		else:
			leaving = _send("leave_multiplayer_session", null, {"session_id": seat_id})
		_when_done(leaving, func(left: FlockResult) -> void:
			if not left.ok and not _is_out_of_the_session(left):
				push_warning("[Flock] The search was matched as it was cancelled, and giving up the seat failed: %s. The server gives the seat up once the game's timeout passes (90 s by default)." % left.error.message)
			done.call(FlockResult.success(null), FlockMatchSearch.END_CANCELLED)))


# ── Holding, reading and ending the search ───────────────────────────────────

## Holds a search just made or found, ending any other one held (the server had
## it no longer queued), and starts hearing its changes. A party's search is
## announced on the party.
func _hold_search(ticket: Dictionary, party: FlockParty) -> FlockMatchSearch:
	if _search != null:
		_end_search(_search, FlockMatchSearch.END_CANCELLED)
	var search := FlockMatchSearch._from_ticket(self, _session, ticket)
	_search = search
	if is_instance_valid(_live_updates):
		search._listener_id = _live_updates._listen(search._sign_in_number,
			_on_search_update, _read_search_again, _read_again_every_seconds)
	if party != null and party == _party and search.party_id == party.id and not party.has_ended():
		party._raise(party.search_started, [search])
	return search


## An update from the background loop: the held search's are read again.
func _on_search_update(update: Dictionary) -> void:
	if _search != null and str(update.get("type", "")) == "ticket.changed" \
			and str(update.get("ticket_id", "")) == _search.id:
		_read_search_again()


## Reads the held search again: after an update, a resync, and at intervals
## while the loop is paused. One reading at a time; another asked for meanwhile
## is sent when it lands. A failed reading is sent again later: the server
## announces a search's ending once, so nothing else would read it.
func _read_search_again() -> void:
	_end_search_of_an_ended_sign_in()
	var search := _search
	if search == null or _stopped:
		return
	if _search_reading_again:
		_search_read_again_wanted = true
		return
	_search_reading_again = true
	_send_numbered_search_reading("get_ticket", search.id, func(number: int, read: FlockResult) -> void:
		_search_reading_again = false
		if _is_over(search._sign_in, search._sign_in_number):
			pass
		elif read.ok and _has_an_id(read.value):
			_take_search(number, read.value)
		else:
			if _http != null and _http.verbose_logging:
				print("[Flock] reading the search again failed: %s" % (read.error.message if not read.ok else "no search in the answer"))
			_read_search_again_later(search)
		# Asked for meanwhile, maybe by the next player's search: sent whatever this one found.
		if _search_read_again_wanted:
			_search_read_again_wanted = false
			_read_search_again())


## Reads [param search] again after an interval (10 s when the game turned the
## interval readings off), while it is still the one held.
## How long a failed reading of the search waits: the interval, at least 1 s, or 10 s
## when the game reads nothing at intervals (a search's ending is announced once).
func _search_read_again_seconds() -> float:
	return maxf(1.0, _read_again_every_seconds) if _read_again_every_seconds > 0.0 else 10.0


func _read_search_again_later(search: FlockMatchSearch) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var seconds := _search_read_again_seconds()
	tree.create_timer(seconds, true, false, true).timeout.connect(func() -> void:
		if search == _search and not search.has_ended() and not _stopped:
			_read_search_again())


## A party member's game follows the leader's search: the player's own ticket is
## read, and one of the held party's is followed. Read when the party is held,
## heard of, read again, and when its last search ended.
func _look_for_party_search() -> void:
	var party := _party
	if party == null or _stopped or _search != null or party.has_ended():
		return
	_send_numbered_search_reading("get_current_ticket", "", func(number: int, read: FlockResult) -> void:
		if not read.ok or not _has_an_id(read.value) or number <= _search_reads_settled_through:
			return
		if party != _party or party.has_ended() or _is_over(party._session, party._sign_in_number):
			return
		var ticket: Dictionary = read.value
		if str(ticket.get("party_id", "")) != party.id:
			return
		if _search != null:
			# The update this reading was sent for may carry the held search's ending.
			if _search.id == str(ticket["id"]):
				_take_search(number, ticket)
			return
		var status := str(ticket.get("status", ""))
		if status == "queued" or status == "matched":
			_search_reads_settled_through = number
			if status == "queued":
				_hold_search(ticket, party)
			else:
				_follow_a_party_match(party, ticket), 1)


## The party's search matched before this member's game read it: it is followed
## once the match's session is read and still open with the player seated, so
## the player is seated like the others. An old match (the session over, the
## player's seat in it given up, or held here already) is left alone: the server
## answers the last search until the next one.
func _follow_a_party_match(party: FlockParty, ticket: Dictionary) -> void:
	var seat_id := _session_id_of(ticket)
	if seat_id.is_empty() or (_multiplayer_session != null and _multiplayer_session.id == seat_id):
		return
	_send_numbered_session_reading("get_multiplayer_session", seat_id, func(number: int, read: FlockResult) -> void:
		if not read.ok or not _has_an_id(read.value) or not (str(read.value.get("status", "")) in ["open", "active"]) \
				or not _session_ending_in(read.value, _session.player_id()).is_empty():
			return
		if party != _party or party.has_ended() or _search != null or _is_over(party._session, party._sign_in_number):
			return
		var search := _hold_search(ticket, party)
		_end_search(search, FlockMatchSearch.END_MATCHED, _hold_the_match_session(number, read.value, search._sign_in_number)))


## Numbers a reading of the search as it goes out, so an answer older than one
## already taken changes nothing.
func _send_numbered_search_reading(endpoint: String, ticket_id: String, done: Callable, attempts: int = 0) -> void:
	_search_reads_sent += 1
	var number := _search_reads_sent
	var path := {"ticket_id": ticket_id} if not ticket_id.is_empty() else {}
	_when_done(_send(endpoint, null, path, {}, true, attempts), func(result: FlockResult) -> void: done.call(number, result))


## The one place a reading ends the held search. A matched one is seated first.
func _take_search(number: int, ticket: Dictionary) -> void:
	if number <= _search_reads_settled_through:
		return
	_search_reads_settled_through = number
	var search := _search
	if search == null or search._cancelling or search == _seating_search or str(ticket["id"]) != search.id:
		return
	var ending := FlockMatchSearch._ending_in(ticket)
	if ending == FlockMatchSearch.END_MATCHED:
		_seat_the_match(search, ticket)
	elif not ending.is_empty():
		_end_search(search, ending)


## The match seated the player in a session: it is read and held (ending any
## other session held as moved), then the search ends matched with it. A seat
## already lost ends the search matched with no session; a failed reading is
## sent again later, the search running meanwhile.
func _seat_the_match(search: FlockMatchSearch, ticket: Dictionary) -> void:
	var seat_id := _session_id_of(ticket)
	if seat_id.is_empty():
		_end_search(search, FlockMatchSearch.END_MATCHED)
		return
	_seating_search = search
	_send_numbered_session_reading("get_multiplayer_session", seat_id, func(number: int, read: FlockResult) -> void:
		if _seating_search == search:
			_seating_search = null
		if search != _search or search._cancelling or _is_over(search._sign_in, search._sign_in_number):
			return
		if read.ok and _has_an_id(read.value):
			_end_search(search, FlockMatchSearch.END_MATCHED, _hold_the_match_session(number, read.value, search._sign_in_number))
		elif not read.ok and _is_out_of_the_session(read):
			_end_search(search, FlockMatchSearch.END_MATCHED)
		else:
			push_warning("[Flock] The search was matched, but reading its session failed: %s. It is read again in %d s." % [read.error.message if not read.ok else "no session in the answer", int(_search_read_again_seconds())])
			_read_search_again_later(search))


## Holds the session a match seated the player in. A reading of another session
## that landed first does not hide it: the answer is then taken as the newest.
func _hold_the_match_session(number: int, answer: Dictionary, sign_in_number: int) -> FlockMultiplayerSession:
	var held := _take_session(number, answer, true)
	if held == null or held.id != str(answer["id"]):
		held = _take_session(_number_answer_of_change(sign_in_number), answer, true)
	return held


## The session a matched ticket seated its player in, or empty. The server
## writes it on the ticket whenever the match made or filled a session.
static func _session_id_of(ticket: Dictionary) -> String:
	return str(ticket["session_id"]) if ticket.get("session_id") is String else ""


## Ends [param search] with [param reason], letting go of it and of its listener
## when it is the one held. A party's search that ended unmatched looks for the
## party's next one: its leader may search again at once.
func _end_search(search: FlockMatchSearch, reason: String, seated_in: FlockMultiplayerSession = null) -> void:
	if search == _search:
		_search = null
		_search_read_again_wanted = false
		if search._listener_id != 0 and is_instance_valid(_live_updates):
			_live_updates._stop_listening(search._listener_id)
	search._listener_id = 0
	search._end(reason, seated_in)
	if not search.party_id.is_empty() and search.end_reason() != FlockMatchSearch.END_MATCHED \
			and search.end_reason() != FlockMatchSearch.END_SIGNED_OUT:
		_look_for_party_search()


func _end_search_of_an_ended_sign_in() -> void:
	if _search != null and _search.end_reason() == FlockMatchSearch.END_SIGNED_OUT:
		_end_search(_search, FlockMatchSearch.END_SIGNED_OUT)


## A finished write is newer than every reading of the search sent before it.
func _settle_search_reads_sent_so_far() -> void:
	_search_reads_settled_through = _search_reads_sent


## Run before a sign-out revokes the bearer: the search is cancelled on the
## server, sent once, so the player is not matched after they have gone. A
## search still being made is waited for first. It ends here as signed out with
## the sign-in.
func _cancel_search_before_signing_out() -> Variant:
	if _search_starting != null and not _search_starting.is_done():
		var out := FlockRequest.new()
		_when_done(_search_starting, func(_made: FlockResult) -> void:
			var cancelling: Variant = _cancel_held_search_once()
			if cancelling == null:
				out._complete(FlockResult.success(null))
			else:
				_when_done(cancelling, func(result: FlockResult) -> void: out._complete(result)))
		return out
	return _cancel_held_search_once()


func _cancel_held_search_once() -> Variant:
	if _search == null or _search.has_ended() or _search._cancelling:
		return null
	_search._cancelling = true
	return _send("cancel_ticket", null, {"ticket_id": _search.id}, {}, true, 1)


## Run as the game closes (the client's [method Node._exit_tree]) and before
## [method FlockClient.initialize] replaces the transport: an ordinary request
## would never finish, so a search still running is cancelled with one request
## the SDK waits for, at most a second. Nothing is sent from a Web export, which
## cannot wait.
# shortcut: a search still being made as the game closes is not cancelled (its id is not known yet); the server lets it run out. Upgrade if quits mid-search show up as matched players who never arrive.
func _cancel_search_and_wait_briefly() -> void:
	if _search == null or _search.has_ended() or _search._cancelling or _http == null or OS.has_feature("web"):
		return
	_search._cancelling = true
	var path: String = FlockEndpoints.get_endpoint("cancel_ticket")["path"]
	_send_waiting_briefly.call(_http.api_url + FlockEndpoints.build_path(path, {"ticket_id": _search.id}),
		_http._headers_for({"body": "", "bearer": _http._bearer}))


## Sends a cancel and waits for its answer, at most
## [constant _MOST_MILLISECONDS_TO_CANCEL_AS_THE_GAME_CLOSES], without the scene
## tree, which may be going away. [HTTPClient] reads the scheme off the address
## and picks TLS and the default port itself.
static func _send_and_wait_briefly(url: String, headers: PackedStringArray) -> void:
	var until := Time.get_ticks_msec() + _MOST_MILLISECONDS_TO_CANCEL_AS_THE_GAME_CLOSES
	var scheme_end := url.find("://") + 3
	var slash := url.find("/", scheme_end)
	var address := url.substr(0, slash)
	var port := -1
	var colon := address.rfind(":")
	if colon >= scheme_end and not address.ends_with("]"):
		port = int(address.substr(colon + 1))
		address = address.substr(0, colon)
	var client := HTTPClient.new()
	if client.connect_to_host(address.replace("[", "").replace("]", ""), port) != OK:
		return
	var sent := false
	while Time.get_ticks_msec() < until:
		client.poll()
		var status := client.get_status()
		if not sent and status == HTTPClient.STATUS_CONNECTED:
			sent = client.request(HTTPClient.METHOD_DELETE, url.substr(slash), headers) == OK
			if not sent:
				break
		elif sent and status != HTTPClient.STATUS_REQUESTING:
			# The answer has begun (or the connection failed): the server has the cancel.
			break
		elif not sent and status != HTTPClient.STATUS_RESOLVING and status != HTTPClient.STATUS_CONNECTING:
			break
		OS.delay_msec(2)
	client.close()


func _search_ended_while_on_its_way(call: String) -> FlockResult:
	var failed := _ended_while_on_its_way(call)
	if failed.error_code() == FlockError.NOT_SIGNED_IN:
		failed.error.fix = "Search again once the player is signed in."
	return failed


static func _search_misread() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
		"The server's matchmaking answer is missing the queue or search it is about."))
