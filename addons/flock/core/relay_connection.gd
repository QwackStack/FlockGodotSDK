class_name FlockRelayConnection
extends RefCounted

## One address on Flock's relay, reached by one way in (UDP, TCP or TLS, over IPv4
## or IPv6) and kept alive on a thread of its own: the relay is asked every
## [member Timing.ask_every_seconds], the address renewed at half its lifetime,
## openings and channels renewed before they lapse. A relay that has answered an
## ask and then answers nothing for [member Timing.lost_when_silent_seconds], that
## closes the connection, or that lets the address lapse unrenewed is lost, and
## [signal lost] is emitted once; a renewal it refuses is tried again until then.
## (TURN's terms: the relay names a realm and hands out a nonce, a one-time number
## each signed request carries.)
##
## The thread owns the sockets from [method start] to its end; the game's threads
## reach it through [method allow], [method send_to] and [method take_arrivals],
## which only hand things over under a lock. [signal opened] and [signal lost] are
## emitted on the main thread. Whoever starts a connection closes it: the thread
## keeps it alive until then.

## Emitted on the main thread once the address is reserved (the result's value is
## this connection), or once it cannot be (a [FlockError]).
signal opened(result: FlockResult)

## Emitted on the main thread, once, when an open connection stopped working by
## itself ([constant FlockError.RELAY_LOST]); never after [method close].
signal lost(error: FlockError)

## The most packets kept for [method take_arrivals]; more are dropped.
const MOST_ARRIVALS_KEPT := 1024
## The most packets held for one peer while its channel is being bound.
const MOST_HELD_PER_PEER := 64
## The most packets and openings waiting for the relay thread; more are dropped.
const MOST_HANDED_OVER := 4096
## The most bytes waiting to go out over TCP or TLS; a relay that stops taking them is lost.
const MOST_BYTES_WAITING := 262144
## The largest packet a channel carries: its length is written in two bytes.
const LARGEST_PACKET := 65535
## The address's lifetime asked for; the relay may give less, and says so.
const RESERVATION_SECONDS_ASKED := 600
## How long a channel number let go waits before it is used again: a relay keeps a
## channel ten minutes after its last renewal, and its number five more.
const CHANNEL_NUMBER_REUSED_AFTER_MILLISECONDS := 15 * 60 * 1000

## How long the relay's steps may take and how often it is renewed; a test shortens them.
class Timing:
	extends RefCounted
	var name_lookup_seconds := 5.0
	var answer_seconds := 5.0
	var connect_seconds := 5.0
	## A relay server may answer only some of a device's ports, so the first contact
	## goes out from this many sockets at once, a round at a time, and the first
	## socket answered is kept (measured on Cloudflare's relay: about one port in three).
	var sockets_tried_at_once := 8
	var rounds_of_sockets := 3
	var socket_round_seconds := 1.0
	## The relay is asked this often whatever else goes: the game's packets need no
	## answer, so they say nothing of whether the relay still hears this device, and
	## the ask keeps the way through a router open too.
	var ask_every_seconds := 15.0
	var lost_when_silent_seconds := 45.0
	var longest_between_renewals_seconds := 240.0
	var renew_openings_every_seconds := 240.0
	var renew_channels_every_seconds := 480.0
	var retry_renewal_seconds := 15.0
	var release_answer_seconds := 1.0
	## How long one way in has to open before the next starts, and before another port
	## of the same transport and family starts (see [FlockRelayWays]).
	var next_way_after_seconds := 2.0
	var next_port_after_seconds := 0.5
	## How long the thread rests between passes: on the main loop a packet would wait
	## a frame at each hop (the multiplayer spike measured 50 ms against 16.7 ms a round trip).
	var rest_microseconds := 500

const _OPENING := 0
const _OPEN := 1
const _CLOSED := 2

## The way in, as `FlockRelayWire.logins_in` gives it. Read-only once started.
var login: Dictionary
var timing: Timing

## Every connection whose thread still runs; the main thread's alone.
static var _running: Array[FlockRelayConnection] = []

var _thread: Thread
# Holds this connection until its thread is joined: a deferred call keeps no object alive.
var _keep_alive: FlockRelayConnection
var _mutex := Mutex.new()
# Under _mutex.
var _state := _OPENING
var _stopping := false
var _outbox: Array = []
var _arrivals: Array = []
var _refusals := {}
var _relayed_address := ""
var _relayed_port := 0

# The relay thread's own.
var _udp: PacketPeerUDP
var _tcp: StreamPeerTCP
var _stream = null  # StreamPeerTCP or StreamPeerTLS; untyped, as only those two have poll()
var _buffer := PackedByteArray()
var _waiting_to_go_out := PackedByteArray()  # over TCP or TLS, what the socket has not taken yet
var _server_address := ""
var _realm := ""
var _nonce := ""
var _key := PackedByteArray()
var _asks := {}
var _last_answer_milliseconds := 0
var _next_ask_milliseconds := 0
var _reservation_ends_milliseconds := 0
var _next_renewal_milliseconds := 0
var _renewing := false
var _openings: Array[String] = []
# The addresses the owner lets in: an opening neither these nor a channel use is no longer renewed.
var _allowed: Array[String] = []
var _next_openings_renewal_milliseconds := 0
var _channels := {}          # "address:port" -> {number, address, port, bound, held, next_renewal_milliseconds}
# number -> "address:port", kept after its channel is let go until the number is used again.
var _channel_peers := {}
var _next_channel := FlockRelayWire.FIRST_CHANNEL
# [number, free from (milliseconds), "address:port"]: channels let go, reused once the relay has forgotten them.
var _channels_let_go: Array = []
var _lost_because := ""
# Set once the relay answers an ask: a relay that never does is judged by its renewals alone.
var _answers_asks := false
# Carries Godot's networking through this connection, once handed over; arrivals then go to it.
var _bridge: FlockRelayBridge


## Starts reserving an address on the relay by [param way_in]; [signal opened]
## says how it went.
static func start(way_in: Dictionary, timing_to_use: Timing = null) -> FlockRelayConnection:
	var connection := FlockRelayConnection.new()
	connection.login = way_in
	connection.timing = timing_to_use if timing_to_use != null else Timing.new()
	connection._thread = Thread.new()
	connection._keep_alive = connection
	_running.append(connection)
	connection._thread.start(connection._run)
	return connection


## The way in, as a message names it ("turn.example.com:3478 over UDP").
func way() -> String:
	return FlockRelayWire.way_name(login)


## This device's address on the relay, which a host publishes and players send
## to; empty until [signal opened] succeeds.
func relayed_address() -> String:
	_mutex.lock()
	var value := _relayed_address
	_mutex.unlock()
	return value


func relayed_port() -> int:
	_mutex.lock()
	var value := _relayed_port
	_mutex.unlock()
	return value


func is_open() -> bool:
	_mutex.lock()
	var value := _state == _OPEN
	_mutex.unlock()
	return value


## True once closed or failed: nothing more is sent.
func has_stopped() -> bool:
	_mutex.lock()
	var value := _state >= _CLOSED
	_mutex.unlock()
	return value


## Lets packets from [param address] (another device's relay address) in. From any thread.
func allow(address: String) -> void:
	_hand_over(["allow", address])


## Lets packets from [param addresses] in, and no other address once no channel
## uses it: an address no longer listed is not renewed, and lapses. From any thread.
func allow_only(addresses: Array[String]) -> void:
	_hand_over(["allow_only", addresses.duplicate()])


## Sends [param payload] to [param address]:[param port] through the relay; the
## first packet to a peer binds it a channel, and packets wait for that. From any thread.
func send_to(address: String, port: int, payload: PackedByteArray) -> void:
	if payload.size() <= LARGEST_PACKET:
		_hand_over(["send", address, port, payload])


## Carries Godot's networking through this connection from now on: every packet
## that arrives goes to [param bridge] rather than [method take_arrivals]. From any thread.
func carry_through(bridge: FlockRelayBridge) -> void:
	_hand_over(["bridge", bridge])


## Every packet that arrived since the last call, oldest first, each
## `[address, port, payload]`. From any thread.
func take_arrivals() -> Array:
	_mutex.lock()
	var taken := _arrivals
	_arrivals = []
	_mutex.unlock()
	return taken


## The relay's refusal to let [param address] in or to bind it a channel, or null.
func refusal_of(address: String) -> FlockError:
	_mutex.lock()
	var value: FlockError = _refusals.get(address)
	_mutex.unlock()
	return value


## Gives the address back to the relay and stops the thread; returns at once.
## A connection still opening ends with [constant FlockError.CANCELLED].
func close() -> void:
	_mutex.lock()
	_stopping = true
	_mutex.unlock()


## Closes and waits for the thread to end, giving the address back within
## [member Timing.release_answer_seconds]: for a game that is quitting, when a
## deferred call would never run.
func close_and_wait() -> void:
	close()
	if _thread.is_started():
		_thread.wait_to_finish()
	_running.erase(self)
	_keep_alive = null


## Closes every connection still running and waits for each: the game is quitting
## or Flock is being set up again, and no deferred call may run after this.
static func close_all_and_wait() -> void:
	for connection in _running.duplicate():
		connection.close()
	for connection in _running.duplicate():
		connection.close_and_wait()


func _hand_over(item: Array) -> void:
	_mutex.lock()
	if _state <= _OPEN and not _stopping and _outbox.size() < MOST_HANDED_OVER:
		_outbox.append(item)
	_mutex.unlock()


func _is_stopping() -> bool:
	_mutex.lock()
	var value := _stopping
	_mutex.unlock()
	return value


# ── The relay thread ─────────────────────────────────────────────────────────

func _run() -> void:
	var failure := _open_on_thread()
	if failure == null:
		_mutex.lock()
		_state = _OPEN
		_mutex.unlock()
		_end_opening.call_deferred(null)
		_keep_open()
		_release()
	_close_sockets()
	if _bridge != null:
		_bridge._close()
	# The asks' callbacks point back at this connection; dropped so nothing keeps it once the owner lets go.
	_asks.clear()
	_mutex.lock()
	_state = _CLOSED
	_outbox.clear()
	_mutex.unlock()
	if failure != null:
		_end_opening.call_deferred(failure)
	_thread_ended.call_deferred()


func _open_on_thread() -> FlockError:
	var host: String = login["host"]
	_server_address = host if host.is_valid_ip_address() else _look_up(host)
	if _is_stopping():
		return _cancelled()
	if _server_address.is_empty():
		return _unreachable("the relay's name %s could not be looked up%s" % [host, " for IPv6" if login.get("ipv6", false) else ""])
	var why := _connect()
	if not why.is_empty():
		return _cancelled() if _is_stopping() else _unreachable(why)
	var answer := _ask_and_wait(FlockRelayWire.ALLOCATE,
		FlockRelayWire.attribute(FlockRelayWire.REQUESTED_TRANSPORT, PackedByteArray([FlockRelayWire.UDP_TRANSPORT, 0, 0, 0]))
		+ FlockRelayWire.attribute(FlockRelayWire.LIFETIME, FlockRelayWire.four_bytes(RESERVATION_SECONDS_ASKED)))
	if answer["code"] == -1 and not _nonce.is_empty() and not (_stream != null and _stream_closed()):
		# The signed request may have reserved an address whose answer came too late or was lost: given back,
		# since nobody will hold it. (A connection the relay closed cannot; the address lapses there unrenewed.)
		_release()
	if answer["code"] != 0 and _is_stopping():
		return _cancelled()
	if answer["code"] == -1 and _stream != null and _stream_closed():
		return _unreachable("the relay closed the connection before it reserved an address")
	if answer["code"] == -1:
		return _unreachable("the relay did not answer the request for an address within %s s" % timing.answer_seconds)
	if answer["code"] != 0:
		return _refusal_to_reserve(answer["code"], answer["words"])
	var attributes: Dictionary = answer["message"]["attributes"]
	var relayed := FlockRelayWire.read_xor_address(attributes.get(FlockRelayWire.XOR_RELAYED_ADDRESS, PackedByteArray()),
		answer["message"]["transaction"])
	if relayed.is_empty():
		_release()
		return FlockError.make(FlockError.RELAY_REFUSED, "The relay at %s reserved an address but did not say which." % way()).with_fix(
			"Open the relay again; if it keeps happening, the relay server is not one Flock supports.")
	if _is_stopping():
		# Closed while the relay reserved it: given back, since nobody will hold it.
		_release()
		return _cancelled()
	_mutex.lock()
	_relayed_address = relayed["address"]
	_relayed_port = relayed["port"]
	_mutex.unlock()
	var now := Time.get_ticks_msec()
	_reserved_for(_lifetime_in(attributes), now)
	_next_ask_milliseconds = now + int(timing.ask_every_seconds * 1000)
	_next_openings_renewal_milliseconds = now + int(timing.renew_openings_every_seconds * 1000)
	return null


func _look_up(host: String) -> String:
	var item := IP.resolve_hostname_queue_item(host, IP.TYPE_IPV6 if login.get("ipv6", false) else IP.TYPE_IPV4)
	var until := Time.get_ticks_msec() + int(timing.name_lookup_seconds * 1000)
	while IP.get_resolve_item_status(item) == IP.RESOLVER_STATUS_WAITING and Time.get_ticks_msec() < until and not _is_stopping():
		OS.delay_msec(2)
	var address := IP.get_resolve_item_address(item) if IP.get_resolve_item_status(item) == IP.RESOLVER_STATUS_DONE else ""
	IP.erase_resolve_item(item)
	return address


## Opens the socket or stream to the relay server; "" or why it could not.
func _connect() -> String:
	var port: int = login["port"]
	if login["way"] == FlockRelayWire.WAY_UDP:
		return _choose_udp_socket(port)
	_tcp = StreamPeerTCP.new()
	if _tcp.connect_to_host(_server_address, port) != OK:
		return "a TCP connection to %s could not be started on this device" % way()
	var until := Time.get_ticks_msec() + int(timing.connect_seconds * 1000)
	_tcp.poll()
	while _tcp.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < until and not _is_stopping():
		OS.delay_msec(2)
		_tcp.poll()
	if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return "%s refused or did not answer the TCP connection within %s s" % [way(), timing.connect_seconds]
	_tcp.set_no_delay(true)
	_stream = _tcp
	if login["way"] != FlockRelayWire.WAY_TLS:
		return ""
	var tls := StreamPeerTLS.new()
	if tls.connect_to_stream(_tcp, login["host"], TLSOptions.client()) != OK:
		return "the TLS handshake with %s could not be started" % way()
	until = Time.get_ticks_msec() + int(timing.connect_seconds * 1000)
	tls.poll()
	while tls.get_status() == StreamPeerTLS.STATUS_HANDSHAKING and Time.get_ticks_msec() < until and not _is_stopping():
		OS.delay_msec(2)
		tls.poll()
	if tls.get_status() == StreamPeerTLS.STATUS_ERROR_HOSTNAME_MISMATCH:
		return "%s presented a certificate for another name" % way()
	if tls.get_status() != StreamPeerTLS.STATUS_CONNECTED:
		return "the TLS handshake with %s failed (its certificate was not trusted, or it did not answer within %s s)" % [way(), timing.connect_seconds]
	_stream = tls
	return ""


## Sends a first STUN request from several sockets at once, a round at a time, and
## keeps the first the relay answered.
func _choose_udp_socket(port: int) -> String:
	for _round in timing.rounds_of_sockets:
		var sockets: Array[PacketPeerUDP] = []
		var transactions: Array[PackedByteArray] = []
		for _i in timing.sockets_tried_at_once:
			var socket := PacketPeerUDP.new()
			# Dual-stack where the platform allows: a phone on mobile data heard the relay only from those.
			if socket.bind(0, "*") != OK and socket.bind(0, "0.0.0.0") != OK:
				continue
			socket.set_dest_address(_server_address, port)
			var transaction := Crypto.new().generate_random_bytes(12)
			socket.put_packet(FlockRelayWire.message(FlockRelayWire.BINDING, transaction, PackedByteArray()))
			sockets.append(socket)
			transactions.append(transaction)
		if sockets.is_empty():
			return "no UDP socket could be opened on this device"
		var until := Time.get_ticks_msec() + int(timing.socket_round_seconds * 1000)
		while Time.get_ticks_msec() < until and not _is_stopping():
			for i in sockets.size():
				while sockets[i].get_available_packet_count() > 0:
					var answer := FlockRelayWire.read(sockets[i].get_packet())
					if not answer.is_empty() and answer["transaction"] == transactions[i]:
						_udp = sockets[i]
						_answers_asks = true
						for other in sockets:
							if other != _udp:
								other.close()
						return ""
			OS.delay_msec(2)
		for socket in sockets:
			socket.close()
		if _is_stopping():
			return "stopped"
	return "%s did not answer from any of %d ports in %d rounds" % [way(), timing.sockets_tried_at_once * timing.rounds_of_sockets, timing.rounds_of_sockets]


## Keeps the address until the owner closes it or the relay is lost.
func _keep_open() -> void:
	while not _is_stopping():
		_read_everything()
		_send_what_was_handed_over()
		if _bridge != null:
			_bridge._carry(self)
		_keep_up(Time.get_ticks_msec())
		if not _lost_because.is_empty():
			return
		OS.delay_usec(timing.rest_microseconds)


func _keep_up(now: int) -> void:
	if _lost_because.is_empty() and _stream != null and _stream_closed():
		_lost_because = "the relay closed the connection"
	if not _lost_because.is_empty():
		return
	if _answers_asks and now - _last_answer_milliseconds >= int(timing.lost_when_silent_seconds * 1000):
		_lost_because = ("the relay has answered nothing for %s s, so this device no longer reaches it (the network or a router between them changed, or the relay stopped)" % timing.lost_when_silent_seconds)
		return
	if now >= _next_ask_milliseconds:
		_next_ask_milliseconds = now + int(timing.ask_every_seconds * 1000)
		_ask(FlockRelayWire.BINDING, PackedByteArray(), func(answer: Dictionary) -> void:
			if answer["code"] == 0:
				_answers_asks = true, false)
	if now >= _next_renewal_milliseconds and not _renewing:
		_renewing = true
		_ask(FlockRelayWire.REFRESH, PackedByteArray(), _renewed)
	if now >= _next_openings_renewal_milliseconds and not _openings.is_empty():
		_next_openings_renewal_milliseconds = now + int(timing.renew_openings_every_seconds * 1000)
		for address in _openings.duplicate():
			if address in _allowed or _channels.values().any(func(channel: Dictionary) -> bool: return channel["address"] == address):
				_ask_opening(address, true)
			else:
				_openings.erase(address)  # no seat and no channel use it any more: it lapses on the relay
	for key: String in _channels:
		var channel: Dictionary = _channels[key]
		if not channel["refused"] and not channel["asking"] and now >= channel["next_renewal_milliseconds"]:
			_bind(channel)


func _renewed(answer: Dictionary) -> void:
	_renewing = false
	var now := Time.get_ticks_msec()
	if answer["code"] == 0:
		_reserved_for(_lifetime_in(answer["message"]["attributes"]), now)
		return
	if answer["code"] == 437 or now >= _reservation_ends_milliseconds:
		_lost_because = ("the relay let the address go (%s)" % ("it no longer knows it" if answer["code"] == 437
			else "no renewal was answered before it lapsed" if answer["code"] == -1
			else "its renewal was refused: %d %s" % [answer["code"], answer["words"]]))
		return
	_next_renewal_milliseconds = now + int(timing.retry_renewal_seconds * 1000)


func _reserved_for(lifetime_seconds: int, now: int) -> void:
	_reservation_ends_milliseconds = now + lifetime_seconds * 1000
	_next_renewal_milliseconds = now + int(min(lifetime_seconds / 2.0, timing.longest_between_renewals_seconds) * 1000)


static func _lifetime_in(attributes: Dictionary) -> int:
	var value: PackedByteArray = attributes.get(FlockRelayWire.LIFETIME, PackedByteArray())
	return FlockRelayWire.read_four_bytes(value, 0) if value.size() >= 4 else 600


func _send_what_was_handed_over() -> void:
	_mutex.lock()
	var items := _outbox
	_outbox = []
	_mutex.unlock()
	for item: Array in items:
		if item[0] == "allow":
			_open_to(item[1])
		elif item[0] == "allow_only":
			_allowed = []
			for address: String in item[1]:
				_open_to(address)
		elif item[0] == "bridge":
			_bridge = item[1]
		else:
			_send_to_peer(item[1], item[2], item[3])


func _open_to(address: String) -> void:
	if not address in _allowed:
		_allowed.append(address)
	if address in _openings or not FlockDirectAddresses.is_ipv4(address):
		return
	_openings.append(address)
	_ask_opening(address, false)


## Asks the relay to let [param address] in, or to keep doing so. A refusal is kept
## for the owner; no answer is asked again soon.
func _ask_opening(address: String, renewing: bool) -> void:
	_ask(FlockRelayWire.CREATE_PERMISSION, FlockRelayWire.attribute(FlockRelayWire.XOR_PEER_ADDRESS, FlockRelayWire.xor_address(address, 0)),
		func(answer: Dictionary) -> void:
			if answer["code"] > 0:
				_openings.erase(address)
				_refuse(address, "The relay refused to %s packets in from %s (%d %s)." % ["keep letting" if renewing else "let",
					address, answer["code"], answer["words"]],
					"That address cannot come in through this relay: the player connects directly, or joins the session again.")
			elif answer["code"] == -1:
				_next_openings_renewal_milliseconds = mini(_next_openings_renewal_milliseconds,
					Time.get_ticks_msec() + int(timing.retry_renewal_seconds * 1000)))


# shortcut: peers are IPv4 relay addresses, as every relay Flock lists gives; an IPv6 peer needs read_xor_address's family 2 written too.
func _send_to_peer(address: String, port: int, payload: PackedByteArray) -> void:
	var key := "%s:%d" % [address, port]
	var channel: Dictionary = _channels.get(key, {})
	if channel.is_empty():
		var number := _channel_number(key) if FlockDirectAddresses.is_ipv4(address) else -1
		if number < 0:
			_refuse(address, "No channel to %s could be had: %s." % [key, "this relay connection reaches IPv4 relay addresses only"
				if not FlockDirectAddresses.is_ipv4(address) else "every channel this connection may have is taken"],
				"Connect that player directly, or open the relay again.")
			return
		# A channel lets its peer in for five minutes only; as an opening, that is renewed every four.
		if not address in _openings:
			_openings.append(address)
		channel = {"number": number, "address": address, "port": port, "bound": false, "refused": false,
			"held": [], "asking": false, "next_renewal_milliseconds": 0}
		_channels[key] = channel
		_channel_peers[channel["number"]] = key
		_bind(channel)
	if channel["refused"]:
		return
	if not channel["bound"]:
		if channel["held"].size() < MOST_HELD_PER_PEER:
			channel["held"].append(payload)
		return
	_send_bytes(FlockRelayWire.channel_frame(channel["number"], payload, _stream != null))


## A channel number for [param key] ("address:port"), or -1 when every one is
## taken. Takes it: the number [param key] had before when it was let go (the relay
## may still bind it to that peer, which no other number may then be), else a free one.
func _channel_number(key: String) -> int:
	for at in _channels_let_go.size():
		if _channels_let_go[at][2] == key:
			return _channels_let_go.pop_at(at)[0]
	if not _channels_let_go.is_empty() and Time.get_ticks_msec() >= int(_channels_let_go[0][1]):
		return _channels_let_go.pop_front()[0]
	if _next_channel > FlockRelayWire.LAST_CHANNEL:
		return -1
	_next_channel += 1
	return _next_channel - 1


## Stops keeping the channel to [param address]:[param port] (a player the host
## dropped). A relay keeps a channel ten minutes after its last renewal and its
## number five more, so the number is used again after fifteen; until then, what
## the peer sends on it is still heard. On the relay thread.
func _let_go(address: String, port: int) -> void:
	var key := "%s:%d" % [address, port]
	var channel: Dictionary = _channels.get(key, {})
	if channel.is_empty():
		return
	_channels.erase(key)
	_channels_let_go.append([channel["number"], Time.get_ticks_msec() + CHANNEL_NUMBER_REUSED_AFTER_MILLISECONDS, key])


func _bind(channel: Dictionary) -> void:
	var attributes := FlockRelayWire.attribute(FlockRelayWire.CHANNEL_NUMBER, FlockRelayWire.two_bytes(channel["number"]) + FlockRelayWire.two_bytes(0)) \
		+ FlockRelayWire.attribute(FlockRelayWire.XOR_PEER_ADDRESS, FlockRelayWire.xor_address(channel["address"], channel["port"]))
	channel["asking"] = true
	_ask(FlockRelayWire.CHANNEL_BIND, attributes, func(answer: Dictionary) -> void:
		var now := Time.get_ticks_msec()
		channel["asking"] = false
		if answer["code"] == 0:
			var first: bool = not channel["bound"]
			channel["bound"] = true
			channel["next_renewal_milliseconds"] = now + int(timing.renew_channels_every_seconds * 1000)
			if first:
				for held: PackedByteArray in channel["held"]:
					_send_bytes(FlockRelayWire.channel_frame(channel["number"], held, _stream != null))
				channel["held"] = []
		elif channel["bound"] or answer["code"] == -1:
			channel["next_renewal_milliseconds"] = now + int(timing.retry_renewal_seconds * 1000)
		else:
			channel["refused"] = true
			channel["held"] = []
			_refuse(channel["address"], "The relay refused a channel to %s:%d (%s)." % [channel["address"], channel["port"],
				"%d %s" % [answer["code"], answer["words"]]],
				"That address cannot be reached through this relay: the player connects directly, or joins the session again."))


func _refuse(address: String, message: String, fix: String) -> void:
	_mutex.lock()
	_refusals[address] = FlockError.make(FlockError.RELAY_REFUSED, message).with_fix(fix)
	_mutex.unlock()


## Gives the address back: a release whose nonce went stale is sent again with the new one.
func _release() -> void:
	if _lost_because.is_empty():
		_ask_and_wait(FlockRelayWire.REFRESH, FlockRelayWire.attribute(FlockRelayWire.LIFETIME, FlockRelayWire.four_bytes(0)),
			timing.release_answer_seconds)


# ── Asks and their answers ───────────────────────────────────────────────────

## Sends a request; [param done] gets {code (0, the relay's refusal code, or -1 for
## no answer), words, message}. Signed once the relay has named its realm.
func _ask(method: int, attributes: PackedByteArray, done: Callable, signed: bool = true, wait_seconds: float = -1.0) -> void:
	var now := Time.get_ticks_msec()
	var ask := {"method": method, "attributes": attributes, "done": done, "signed": signed, "nonces_taken": 0,
		"deadline_milliseconds": now + int((wait_seconds if wait_seconds > 0 else timing.answer_seconds) * 1000)}
	_send_ask(ask, now)


func _send_ask(ask: Dictionary, now: int) -> void:
	var transaction := Crypto.new().generate_random_bytes(12)
	var attributes: PackedByteArray = ask["attributes"]
	var key := PackedByteArray()
	if ask["signed"] and not _nonce.is_empty():
		attributes = attributes + FlockRelayWire.attribute(FlockRelayWire.USERNAME, str(login["username"]).to_utf8_buffer()) \
			+ FlockRelayWire.attribute(FlockRelayWire.REALM, _realm.to_utf8_buffer()) \
			+ FlockRelayWire.attribute(FlockRelayWire.NONCE, _nonce.to_utf8_buffer())
		key = _key
	ask["was_signed"] = not key.is_empty()
	ask["bytes"] = FlockRelayWire.message(ask["method"], transaction, attributes, key)
	ask["resend_gap_milliseconds"] = 500
	ask["resend_milliseconds"] = now + 500
	_asks[transaction.hex_encode()] = ask
	_send_bytes(ask["bytes"])


func _ask_and_wait(method: int, attributes: PackedByteArray, wait_seconds: float = -1.0) -> Dictionary:
	var outcome := {}
	_ask(method, attributes, func(answer: Dictionary) -> void: outcome.merge(answer), true, wait_seconds)
	while outcome.is_empty():
		_read_everything()
		# A request is waited for even once closed, so an address reserved meanwhile is still given back.
		if outcome.is_empty() and _stream != null and _stream_closed():
			return {"code": -1, "words": "", "message": {}}
		OS.delay_msec(1)
	return outcome


## Over UDP an unanswered ask is sent again, at 0.5, 1, 2 s...; once its time is up it ends unanswered.
func _expire_asks(now: int) -> void:
	for transaction: String in _asks.keys():
		var ask: Dictionary = _asks[transaction]
		if now >= ask["deadline_milliseconds"]:
			_asks.erase(transaction)
			_finish_ask(ask, {"code": -1, "words": "", "message": {}})
		elif _udp != null and now >= ask["resend_milliseconds"]:
			ask["resend_gap_milliseconds"] *= 2
			ask["resend_milliseconds"] = now + ask["resend_gap_milliseconds"]
			_send_bytes(ask["bytes"])


func _finish_ask(ask: Dictionary, answer: Dictionary) -> void:
	var done: Callable = ask["done"]
	if done.is_valid():
		done.call(answer)


func _read_everything() -> void:
	if _udp != null:
		while _udp.get_available_packet_count() > 0:
			var packet := _udp.get_packet()
			if _udp.get_packet_port() == int(login["port"]) and _is_server(_udp.get_packet_ip()):
				_handle(packet)
	elif _stream != null:
		_stream.poll()
		if _stream_closed():
			return
		_write_what_waits()
		# Over TLS each poll hands over one record, so read until nothing more arrives
		# (bounded, so a flood cannot hold the thread).
		for record in 256:
			var waiting: int = _stream.get_available_bytes()
			if waiting <= 0:
				break
			var got: Array = _stream.get_partial_data(waiting)
			if got[0] != OK:
				break
			_buffer.append_array(got[1])
			_stream.poll()
		while true:
			var size := FlockRelayWire.next_size_on_stream(_buffer)
			if size == 0 or _buffer.size() < size:
				break
			_handle(_buffer.slice(0, size))
			_buffer = _buffer.slice(size)
	_expire_asks(Time.get_ticks_msec())


## True when [param address] is the relay server's, written as IPv4 or as IPv4 inside IPv6.
func _is_server(address: String) -> bool:
	return address == _server_address or address.ends_with(":" + _server_address)


func _handle(packet: PackedByteArray) -> void:
	if FlockRelayWire.is_channel_frame(packet):
		var key: String = _channel_peers.get(FlockRelayWire.read_two_bytes(packet, 0), "")
		if not key.is_empty() and 4 + FlockRelayWire.read_two_bytes(packet, 2) <= packet.size():
			# A channel let go still names its peer, who is then heard again (a dropped player coming back).
			var colon := key.rfind(":")
			_arrived(key.left(colon), int(key.substr(colon + 1)), packet.slice(4, 4 + FlockRelayWire.read_two_bytes(packet, 2)))
		return
	var message := FlockRelayWire.read(packet)
	if message.is_empty():
		return
	var kind: int = message["kind"]
	var attributes: Dictionary = message["attributes"]
	if kind == FlockRelayWire.DATA | FlockRelayWire.INDICATION:
		var peer := FlockRelayWire.read_xor_address(attributes.get(FlockRelayWire.XOR_PEER_ADDRESS, PackedByteArray()), message["transaction"])
		if not peer.is_empty() and attributes.has(FlockRelayWire.DATA_VALUE):
			_arrived(peer["address"], peer["port"], attributes[FlockRelayWire.DATA_VALUE])
		return
	var answer_class := FlockRelayWire.class_of(kind)
	if answer_class != FlockRelayWire.SUCCESS and answer_class != FlockRelayWire.ERROR:
		return
	var ask: Dictionary = _asks.get(message["transaction"].hex_encode(), {})
	if ask.is_empty():
		return
	# Once the relay has a login to sign with, an answer to a signed ask must carry its signature, so nobody else can answer for it.
	var error := FlockRelayWire.error_of(attributes.get(FlockRelayWire.ERROR_CODE, PackedByteArray()))
	var code: int = error["code"] if error["code"] > 0 else 400
	# Only a challenge, a stale nonce or a malformed request may come back unsigned (RFC 8489 §9.2.4).
	if ask["was_signed"] and not FlockRelayWire.signature_holds(message, _key) \
			and (answer_class == FlockRelayWire.SUCCESS or message["integrity_at"] >= 0 or not code in [400, 401, 420, 438]):
		return
	_asks.erase(message["transaction"].hex_encode())
	_last_answer_milliseconds = Time.get_ticks_msec()
	if answer_class == FlockRelayWire.SUCCESS:
		_finish_ask(ask, {"code": 0, "words": "", "message": message})
		return
	# The first answer to an unsigned ask names the realm and nonce to sign with; a stale nonce comes with a new one. Twice at most.
	if ask["signed"] and ((code == 401 and not ask["was_signed"]) or code == 438) and ask["nonces_taken"] < 2 \
			and attributes.has(FlockRelayWire.REALM) and attributes.has(FlockRelayWire.NONCE):
		var realm: String = attributes[FlockRelayWire.REALM].get_string_from_utf8()
		if realm != _realm or _key.is_empty():
			_key = FlockRelayWire.login_key(str(login["username"]), realm, str(login["password"]))
		_realm = realm
		_nonce = attributes[FlockRelayWire.NONCE].get_string_from_utf8()
		ask["nonces_taken"] += 1
		_send_ask(ask, Time.get_ticks_msec())
		return
	_finish_ask(ask, {"code": code, "words": error["words"], "message": message})


func _arrived(address: String, port: int, payload: PackedByteArray) -> void:
	if _bridge != null:
		_bridge._from_relay(address, port, payload)
		return
	_mutex.lock()
	if _arrivals.size() < MOST_ARRIVALS_KEPT:
		_arrivals.append([address, port, payload])
	_mutex.unlock()


func _send_bytes(bytes: PackedByteArray) -> void:
	if _udp != null:
		_udp.put_packet(bytes)
	elif _stream != null:
		# A write never blocks the thread: what the socket cannot take yet waits, and the thread goes on reading.
		_waiting_to_go_out.append_array(bytes)
		_write_what_waits()


func _write_what_waits() -> void:
	if _waiting_to_go_out.is_empty():
		return
	var written: Array = _stream.put_partial_data(_waiting_to_go_out)
	if written[0] == OK and written[1] > 0:
		_waiting_to_go_out = _waiting_to_go_out.slice(written[1])
	if _waiting_to_go_out.size() > MOST_BYTES_WAITING and _lost_because.is_empty():
		_lost_because = "the relay stopped taking this device's packets (%d bytes waited to go out)" % _waiting_to_go_out.size()
		_waiting_to_go_out.clear()


func _stream_closed() -> bool:
	if _stream is StreamPeerTLS:
		return (_stream as StreamPeerTLS).get_status() != StreamPeerTLS.STATUS_CONNECTED
	_tcp.poll()
	return _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED


func _close_sockets() -> void:
	if _udp != null:
		_udp.close()
	if _stream is StreamPeerTLS:
		(_stream as StreamPeerTLS).disconnect_from_stream()
	if _tcp != null:
		_tcp.disconnect_from_host()


func _unreachable(why: String) -> FlockError:
	return FlockError.make(FlockError.RELAY_UNREACHABLE, "The relay at %s could not be reached: %s." % [way(), why])


func _cancelled() -> FlockError:
	return FlockError.make(FlockError.CANCELLED, "The relay at %s was closed while it opened." % way())


func _refusal_to_reserve(code: int, words: String) -> FlockError:
	var said := "%d%s" % [code, (" " + words) if not words.is_empty() else ""]
	# Some relays (Cloudflare's) answer a signed request carrying a login they do not accept with 400, not 401.
	if code == 401 or code == 441 or (code == 400 and not _key.is_empty()):
		return FlockError.make(FlockError.RELAY_REFUSED, "The relay at %s refused the login Flock minted (%s)." % [way(), said]).with_fix(
			"Open the relay again so Flock mints a fresh login: a login expires, and the studio may have changed its relay since.")
	if code == 486 or code == 508:
		return FlockError.make(FlockError.RELAY_REFUSED, "The relay at %s has no room for another address (%s)." % [way(), said]).with_fix(
			"Try again shortly, or connect players directly.")
	return FlockError.make(FlockError.RELAY_REFUSED, "The relay at %s refused an address (%s)." % [way(), said])


# ── Back on the main thread ──────────────────────────────────────────────────

func _end_opening(failure: FlockError) -> void:
	opened.emit(FlockResult.success(self) if failure == null else FlockResult.failure(failure))


func _thread_ended() -> void:
	if _thread.is_started():
		_thread.wait_to_finish()
	_running.erase(self)
	_keep_alive = null
	if not _lost_because.is_empty() and not _is_stopping():
		lost.emit(FlockError.make(FlockError.RELAY_LOST, "Flock's relay at %s was lost: %s." % [way(), _lost_because]))
