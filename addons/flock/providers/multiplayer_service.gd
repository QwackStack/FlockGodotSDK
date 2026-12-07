class_name FlockMultiplayerProvider
extends FlockProviderBase

## Parties, sessions and matchmaking — reached as `Flock.multiplayer_service`.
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
## [codeblock]
## var result: FlockResult = await Flock.multiplayer_service.join_party("k7q2xm").completed
## if result.ok:
##     var party: FlockParty = result.value
##     print(party.members.size(), " players, led by ", party.leader_player_id)
## [/codeblock]

## A reading overtaken this many times in a row means the party is changing
## faster than it can be read.
const _MOST_READS_WHILE_THE_PARTY_CHANGES := 5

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


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache, live_updates: FlockLiveUpdates, read_again_every_seconds: float = 10.0) -> void:
	super(http, session, events, cache)
	_live_updates = live_updates
	_read_again_every_seconds = read_again_every_seconds
	if events != null:
		events.signed_in.connect(_end_party_of_an_ended_sign_in.unbind(1))
		events.signed_out.connect(_end_party_of_an_ended_sign_in)
		events.sign_in_expired.connect(_end_party_of_an_ended_sign_in)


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
		if not _names_a_party(result.value):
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


## Joins the party whose invite code is [param invite_code], in any letter case.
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
	_when_done(_send("join_party", {"invite_code": invite_code}, {}, {}, true, 0, out), func(result: FlockResult) -> void:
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
		_settle_reads_sent_so_far(party._sign_in_number)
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
				_settle_reads_sent_so_far(party._sign_in_number)
				_end_party(party, _ending_of(party))
			_forget_ending_of(party.id)
			out._complete(result)
			return
		_forget_ending_of(party.id)
		_settle_reads_sent_so_far(party._sign_in_number)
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
				_settle_reads_sent_so_far(party._sign_in_number)
				_end_party(party, _ending_of(party))
			out._complete(result)
			return
		# Read again only for the sign-in that made the change: never as the next player.
		if _is_over(party._session, party._sign_in_number):
			out._complete(FlockResult.success(party))
			return
		_settle_reads_sent_so_far(party._sign_in_number)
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
			_on_update, _read_party_again, _read_again_every_seconds)
	return _party


## An update from the background loop. Only the held party's are read; one that
## says the party ended gives the reason the reading that follows ends it with.
func _on_update(update: Dictionary) -> void:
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
			if attempt >= _MOST_READS_WHILE_THE_PARTY_CHANGES:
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
		if result.ok and result.value != null and not _names_a_party(result.value):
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
	if _heard_end_party_id == party.id:
		_heard_end_party_id = ""
		_heard_end_reason = ""
	party._end(reason)


## A party from a sign-in that ended is over: on a sign-out, another player
## signing in, the sign-in expiring, and a token store swapped in.
func _end_party_of_an_ended_sign_in() -> void:
	if _party != null and _party.end_reason() == FlockParty.END_SIGNED_OUT:
		_end_party(_party, FlockParty.END_SIGNED_OUT)


## [method FlockClient.initialize] is building a new provider: the party held here
## ends as signed out, and stops listening before the loop it listens on is freed.
func _stop() -> void:
	if _party != null:
		_end_party(_party, FlockParty.END_SIGNED_OUT)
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
## a sign-in that ended settles nothing.
func _settle_reads_sent_so_far(sign_in_number: int) -> void:
	if sign_in_number == _session._sign_in_number():
		_reads_settled_through = _reads_sent


func _is_over(session: FlockSession, sign_in_number: int) -> bool:
	return _stopped or session != _session or session._sign_in_number() != sign_in_number


func _refuse_if_ended(party: FlockParty) -> FlockRequest:
	if not party.has_ended():
		return null
	return _refuse("This party has ended (%s)." % party.end_reason(),
		"Read the player's party with get_my_party(), or create or join another.")


static func _names_a_party(value: Variant) -> bool:
	return value is Dictionary and not str((value as Dictionary).get("id", "")).is_empty()


static func _refuse(message: String, fix: String) -> FlockRequest:
	var error := FlockError.make(FlockError.INVALID_ARGUMENT, message)
	error.fix = fix
	return FlockRequest._completed_with(FlockResult.failure(error))


## Settings JSON cannot carry (a Vector2, a Node, a number that is not finite) would
## reach the server as text: refused instead.
static func _refuse_settings_not_json(call: String) -> FlockRequest:
	return _refuse("%s was given settings JSON cannot carry." % call,
		"Use strings, finite numbers, booleans and null, in arrays and string-keyed dictionaries: "
		+ "a Vector2 as {\"x\": 1, \"y\": 2}, for example.")


static func _misread() -> FlockResult:
	return FlockResult.failure(FlockError.make(FlockError.INVALID_RESPONSE,
		"The server's party answer is missing the party it is about."))


func _ended_while_on_its_way(action: String) -> FlockResult:
	if _stopped or _session.was_replaced_by_a_new_client():
		return FlockSession.belongs_to_an_earlier_client(action)
	var error := FlockError.make(FlockError.NOT_SIGNED_IN,
		"The player signed out or another player signed in while %s was on its way." % action)
	error.fix = "Call get_my_party() once the player who made the call is signed in: it finds their party."
	return FlockResult.failure(error)
