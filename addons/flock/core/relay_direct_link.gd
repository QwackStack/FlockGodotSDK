class_name FlockRelayDirectLink
extends RefCounted

## Tries to reach one relayed peer directly, from a UDP socket of its own (on a host, one every player's link shares):
## learns the address a STUN server Flock lists (or the relay server, reached
## over UDP) sees that socket at, offers it and this device's LAN addresses through the relay, sends
## probes at the peer's addresses while the peer sends at its own, and once a
## probe is answered carries the game's packets directly. Stays on the relay for
## good when no answer comes (and tells the peer), and goes back to it when the
## direct path goes quiet.
##
## Runs on the relay connection's thread, inside [FlockRelayBridge]'s pass: no
## thread of its own, so nothing here needs a lock. The relay thread checks its
## sockets each pass rather than sleeping on them, so a host's links share one
## socket: one check a pass however many players went direct.
##
## The messages two links send each other start with the byte 0xFA and "LNK",
## then a version and a kind. A bridge keeps every such message from Godot's
## networking whatever its version; an earlier bridge hands them to ENet, which
## drops them without a word (measured on Godot 4.7.1, 2026-12-11), so an end on
## an earlier SDK simply stays on the relay.

## How often the link does what; a test shortens them.
class Timing:
	extends RefCounted
	var ask_address_every_seconds := 0.5
	var address_asks := 3
	var offer_every_seconds := 1.0
	var offer_for_seconds := 20.0
	var probe_every_seconds := 0.2
	var probe_for_seconds := 6.0
	var keep_alive_every_seconds := 1.0
	var quiet_for_seconds := 4.0

## The UDP socket links send from and hear on. A link's own, or on a host one
## every player's link shares: then [method hear] reads it once a pass and hands
## each packet to its link, a game packet by the address it came from (one that
## sent a message naming both keys), a message by the key it names first.
class LinkSocket:
	extends RefCounted
	var udp := PacketPeerUDP.new()
	var _shared := false
	var _destination := ""
	var _links := {}  # each link's key, as hex -> the link
	var _links_by_address := {}  # port -> [[address, link], ...]: every address a link took game packets from

	## A socket bound on this device; null when none could be. Dual-stack where the
	## platform allows: a phone on mobile data was measured hearing STUN answers only on one.
	static func open(shared: bool) -> LinkSocket:
		var socket := LinkSocket.new()
		if socket.udp.bind(0) != OK and socket.udp.bind(0, "0.0.0.0") != OK:
			return null
		socket._shared = shared
		return socket

	func send(bytes: PackedByteArray, to: String) -> bool:
		if to != _destination:
			var colon := to.rfind(":")
			if udp.set_dest_address(to.left(colon), int(to.substr(colon + 1))) != OK:
				return false
			_destination = to
		return udp.put_packet(bytes) == OK

	func _add_link(link: FlockRelayDirectLink) -> void:
		if _shared:
			_links[link._our_key.hex_encode()] = link

	func _prove(link: FlockRelayDirectLink, from: String) -> void:
		if not _shared:
			return
		var colon := from.rfind(":")
		var port := int(from.substr(colon + 1))
		var at_port: Array = _links_by_address.get_or_add(port, [])
		for known: Array in at_port:
			if known[0] == from.left(colon):
				known[1] = link
				return
		at_port.append([from.left(colon), link])

	# The link stopped: a socket of its own is closed, a shared one forgets it.
	func _let_go(link: FlockRelayDirectLink) -> void:
		if not _shared:
			udp.close()
			return
		if _links.get(link._our_key.hex_encode()) == link:
			_links.erase(link._our_key.hex_encode())
		for port: int in _links_by_address.keys():
			var at_port: Array = _links_by_address[port].filter(func(known: Array) -> bool: return known[1] != link)
			if at_port.is_empty():
				_links_by_address.erase(port)
			else:
				_links_by_address[port] = at_port

	## Hands what reached a shared socket to its links: once each pass of the relay thread.
	func hear() -> void:
		var waiting := udp.get_available_packet_count()
		for _read in mini(waiting, FlockRelayDirectLink._MOST_READ_A_PASS) if waiting > 0 else 0:
			var packet := udp.get_packet()
			var port := udp.get_packet_port()
			var address := udp.get_packet_ip()
			if not FlockRelayDirectLink.is_message(packet):
				var link := _link_proven_at(address, port)
				if link != null:
					link._heard_game(packet, address, port)
					continue
				# A STUN answer: each link still learning its address checks the transaction is its own.
				var from := "%s:%d" % [address, port]
				for learning: FlockRelayDirectLink in _links.values():
					if learning._stage == FlockRelayDirectLink._LEARNING_ITS_ADDRESS:
						learning._heard(packet, from)
				continue
			if packet.size() >= FlockRelayDirectLink._HEADER_LENGTH + FlockRelayDirectLink.KEY_LENGTH:
				var named: FlockRelayDirectLink = _links.get(packet.slice(FlockRelayDirectLink._HEADER_LENGTH,
					FlockRelayDirectLink._HEADER_LENGTH + FlockRelayDirectLink.KEY_LENGTH).hex_encode())
				if named != null:
					named._heard(packet, "%s:%d" % [address, port])

	func _link_proven_at(address: String, port: int) -> FlockRelayDirectLink:
		for known: Array in _links_by_address.get(port, []):
			if known[0] == address:
				return known[1]
		return null

	## Closes the socket; its links are closed by their owner first.
	func close() -> void:
		_links.clear()
		_links_by_address.clear()
		udp.close()

const VERSION := 1
const OFFER := 1
const PROBE := 2
const ANSWER := 3
const KEEP_ALIVE := 4
const BACK_TO_THE_RELAY := 5
const KEY_LENGTH := 8
const MOST_ADDRESSES_OFFERED := 4
const _MARKER := [0xFA, 0x4C, 0x4E, 0x4B]  # 0xFA, then "LNK"
const _HEADER_LENGTH := 6  # the marker, the version, the kind
const _OFFER_ADDRESSES_AT := _HEADER_LENGTH + 2 * KEY_LENGTH + 1
# The peer's offered addresses and the ones its probes came from.
const _MOST_ADDRESSES_PROBED := MOST_ADDRESSES_OFFERED + 2
# Packets read from the socket in one pass at most, so a flood cannot hold the relay thread.
const _MOST_READ_A_PASS := 256

const _LEARNING_ITS_ADDRESS := 0
const _OFFERING := 1
const _PROBING := 2
const _DIRECT := 3
const _ON_THE_RELAY := 4
const _CLOSED := 5

var timing: Timing
## Drops everything that reaches the socket, as a path that died would. For tests.
var _hears_nothing := false
## Drops the peer's answers to this link's probes, as a path working one way only would. For tests.
var _drops_answers := false
## Drops what comes from an address this link never sent to, as a home router does. For tests.
var _filters_like_a_router := false
## Offered instead of this link's own addresses, as by an end whose router gives each destination its own port. For tests.
var _offers_instead: Array[String] = []
## The game's packets sent directly, and heard directly. Read by tests and the tester.
var sent_directly := 0
var heard_directly := 0

var _stage := _LEARNING_ITS_ADDRESS
var _peer_name := ""
var _send_through_the_relay: Callable
var _hand_to_the_game: Callable
var _socket: LinkSocket
var _our_key: PackedByteArray
var _their_key := PackedByteArray()
var _transaction: PackedByteArray
var _request: PackedByteArray
# "a.b.c.d:port" of each server asked where it sees the socket.
var _servers: Array[String] = []
var _lan: PackedStringArray
var _public_address := ""
var _our_addresses: Array[String] = []
var _their_addresses: Array[String] = []
# Every address a message naming both keys came from: its game packets are taken. A device
# reached at two of its addresses (its LAN and its public one) may send from either.
var _proven := {}
# Where the answer to this link's probe came from: the game's packets go there.
var _direct := ""
var _direct_ip := ""  # _direct in two parts, so a game packet from it is known without building the text
var _direct_port := 0
var _offer_now := false
var _address_asks := 0
var _next_address_ask := 0
var _next_offer := 0
var _offer_until := 0
var _next_probe := 0
var _probe_until := 0
var _next_keep_alive := 0
var _last_heard := 0
var _sent_to := {}
# The timings each pass reads, in milliseconds, worked out once: the relay thread passes hundreds of times a second.
var _quiet_milliseconds := 0
var _keep_alive_milliseconds := 0


## A link toward the peer named [param peer_name] in its lines, starting at once:
## asks [param servers] ({host, port} each, the host an IPv4 address) for its socket's address, then offers
## that and [param lan] through [param send_through_the_relay] (a message in);
## [param hand_to_the_game] takes each game packet heard directly. Null when no
## socket could be opened on this device (the peer stays on the relay). With
## [param shared], it sends and hears on that socket, which its owner reads.
static func start(servers: Array, lan: PackedStringArray, peer_name: String, send_through_the_relay: Callable,
		hand_to_the_game: Callable, timing_to_use: Timing = null, shared: LinkSocket = null) -> FlockRelayDirectLink:
	var link := FlockRelayDirectLink.new()
	link._socket = shared if shared != null else LinkSocket.open(false)
	if link._socket == null:
		print("[Flock] %s could not be reached directly (this device opened no UDP socket for it: check the device lets the game open network connections), so packets to it keep going through Flock's relay; the game plays on." % (peer_name.left(1).to_upper() + peer_name.substr(1)))
		return null
	link.timing = timing_to_use if timing_to_use != null else Timing.new()
	link._quiet_milliseconds = _milliseconds(link.timing.quiet_for_seconds)
	link._keep_alive_milliseconds = _milliseconds(link.timing.keep_alive_every_seconds)
	link._peer_name = peer_name
	link._send_through_the_relay = send_through_the_relay
	link._hand_to_the_game = hand_to_the_game
	link._lan = lan
	var random := Crypto.new()
	link._our_key = random.generate_random_bytes(KEY_LENGTH)
	link._transaction = random.generate_random_bytes(12)
	link._request = FlockDirectAddresses.stun_request(link._transaction)
	for server: Dictionary in servers:
		link._servers.append("%s:%d" % [server["host"], server["port"]])
	link._socket._add_link(link)
	return link


## True for a message of the links' own, of any version: it never reaches Godot's networking.
static func is_message(packet: PackedByteArray) -> bool:
	return packet.size() >= _HEADER_LENGTH and packet[0] == _MARKER[0] and packet[1] == _MARKER[1] \
		and packet[2] == _MARKER[2] and packet[3] == _MARKER[3]


## An offer: the sender's key, the receiver's key as the sender holds it (zeros
## before it heard one) and up to [constant MOST_ADDRESSES_OFFERED] "a.b.c.d:port".
static func write_offer(senders_key: PackedByteArray, receivers_key: PackedByteArray, addresses: Array[String]) -> PackedByteArray:
	var count := mini(addresses.size(), MOST_ADDRESSES_OFFERED)
	var message := _header(OFFER) + senders_key
	message.append_array(receivers_key if receivers_key.size() == KEY_LENGTH else _zeros())
	message.append(count)
	for at in count:
		var colon := addresses[at].rfind(":")
		for part in addresses[at].left(colon).split("."):
			message.append(int(part))
		var port := int(addresses[at].substr(colon + 1))
		message.append_array(FlockRelayWire.two_bytes(port))
	return message


## An offer read: {senders_key, receivers_key (empty for zeros), addresses}; empty
## for anything else, a malformed or later-version offer among them.
static func read_offer(packet: PackedByteArray) -> Dictionary:
	if not is_message(packet) or packet[4] != VERSION or packet[5] != OFFER or packet.size() < _OFFER_ADDRESSES_AT:
		return {}
	var offered: int = packet[_OFFER_ADDRESSES_AT - 1]
	if offered < 1 or offered > MOST_ADDRESSES_OFFERED or packet.size() < _OFFER_ADDRESSES_AT + offered * 6:
		return {}
	var receivers_key := packet.slice(_HEADER_LENGTH + KEY_LENGTH, _HEADER_LENGTH + 2 * KEY_LENGTH)
	var addresses: Array[String] = []
	for index in offered:
		var at := _OFFER_ADDRESSES_AT + index * 6
		var port := FlockRelayWire.read_two_bytes(packet, at + 4)
		if port == 0:
			return {}
		addresses.append("%d.%d.%d.%d:%d" % [packet[at], packet[at + 1], packet[at + 2], packet[at + 3], port])
	return {"senders_key": packet.slice(_HEADER_LENGTH, _HEADER_LENGTH + KEY_LENGTH),
		"receivers_key": PackedByteArray() if receivers_key == _zeros() else receivers_key, "addresses": addresses}


## A probe, answer, keep-alive or back-to-the-relay message: the receiver's key, then the sender's.
static func write_between(kind: int, receivers_key: PackedByteArray, senders_key: PackedByteArray) -> PackedByteArray:
	return _header(kind) + receivers_key + senders_key


## True when [param packet] is such a message naming both keys of this pair, [param receivers_key] first.
static func is_between(packet: PackedByteArray, receivers_key: PackedByteArray, senders_key: PackedByteArray) -> bool:
	return is_message(packet) and packet[4] == VERSION and packet.size() >= _HEADER_LENGTH + 2 * KEY_LENGTH \
		and receivers_key.size() == KEY_LENGTH and senders_key.size() == KEY_LENGTH \
		and packet.slice(_HEADER_LENGTH, _HEADER_LENGTH + KEY_LENGTH) == receivers_key \
		and packet.slice(_HEADER_LENGTH + KEY_LENGTH, _HEADER_LENGTH + 2 * KEY_LENGTH) == senders_key


static func _header(kind: int) -> PackedByteArray:
	return PackedByteArray([_MARKER[0], _MARKER[1], _MARKER[2], _MARKER[3], VERSION, kind])


static func _zeros() -> PackedByteArray:
	var zeros := PackedByteArray()
	zeros.resize(KEY_LENGTH)
	return zeros


## True while the game's packets to the peer go directly.
func is_direct() -> bool:
	return _stage == _DIRECT


## True once the link gave up, went back to the relay or was closed: nothing more goes directly.
func has_stopped() -> bool:
	return _stage >= _ON_THE_RELAY


## One of the links' messages the peer sent through the relay: an offer, or word that it went back to the relay.
func heard_through_the_relay(packet: PackedByteArray) -> void:
	if has_stopped():
		return
	if is_between(packet, _our_key, _their_key) and packet[5] == BACK_TO_THE_RELAY:
		if _stage == _DIRECT:
			_stop(_ON_THE_RELAY)
			print("[Flock] %s went back to Flock's relay, so packets to it do too." % _peer_name_first_up())
		else:
			_give_up("it could not reach this device directly", false)
		return
	var offer := read_offer(packet)
	if offer.is_empty():
		return
	if _their_key.is_empty():
		_their_key = offer["senders_key"]
		_their_addresses = offer["addresses"]
		if _stage == _OFFERING:
			_start_probing(Time.get_ticks_msec())
	elif offer["senders_key"] != _their_key:
		return
	# Answered only while the peer lacks this link's key, so two ends never bounce offers at each other.
	_offer_now = _stage != _LEARNING_ITS_ADDRESS and offer["receivers_key"] != _our_key


## Sends one of the game's packets directly; false when the link is not direct (or
## the send failed), so it goes through the relay.
func try_send(packet: PackedByteArray) -> bool:
	if _stage != _DIRECT:
		return false
	if not _send(packet, _direct):
		return false
	sent_directly += 1
	return true


## Hears a socket of its own and keeps the timers: once each pass of the relay thread.
func tick() -> void:
	if _stage >= _ON_THE_RELAY:  # has_stopped(), without the call: this runs each pass
		return
	var udp := _socket.udp
	var waiting := udp.get_available_packet_count()
	for _read in mini(waiting, _MOST_READ_A_PASS) if waiting > 0 else 0:
		var packet := udp.get_packet()
		var port := udp.get_packet_port()
		if port == _direct_port and udp.get_packet_ip() == _direct_ip and not is_message(packet):
			_heard_game(packet, _direct_ip, port)  # from the direct path's own address: proven, as _heard would find
		else:
			_heard(packet, "%s:%d" % [udp.get_packet_ip(), port])
		if has_stopped():
			return
	keep_time(Time.get_ticks_msec())


## Keeps the timers alone, [param now] in milliseconds: a link on a shared socket,
## whose owner reads the socket each pass and calls this every few milliseconds.
func keep_time(now: int) -> void:
	match _stage:
		_LEARNING_ITS_ADDRESS:
			_learn_its_address(now)
		_OFFERING:
			_offer_when_due(now)
			if now >= _offer_until:
				_give_up("it never offered its addresses: its relay_mode may be RelayMode.ALWAYS, run an earlier version of the Flock SDK, or have no network open to it")
		_PROBING:
			_offer_when_due(now)
			if now >= _next_probe:
				_next_probe = now + _milliseconds(timing.probe_every_seconds)
				var probe := write_between(PROBE, _their_key, _our_key)
				for address in _their_addresses:
					_send(probe, address)
			if now >= _probe_until:
				_give_up("no test message got through: a firewall or router between the two devices may stop them")
		_DIRECT:
			if now - _last_heard >= _quiet_milliseconds:
				_stop(_ON_THE_RELAY)
				_send_through_the_relay.call(write_between(BACK_TO_THE_RELAY, _their_key, _our_key))
				print("[Flock] The direct path to %s went quiet, so packets to it go through Flock's relay again; the game plays on. If it keeps happening, check the firewall or router of either device." % _peer_name)
			elif now >= _next_keep_alive:
				_next_keep_alive = now + _keep_alive_milliseconds
				_send(write_between(KEEP_ALIVE, _their_key, _our_key), _direct)


## Nothing more goes directly; the socket is let go, and the callables (which hold its owner) with it.
func close() -> void:
	_stop(_CLOSED)
	_send_through_the_relay = Callable()
	_hand_to_the_game = Callable()


func _heard(packet: PackedByteArray, from: String) -> void:
	if _stage >= _ON_THE_RELAY or _hears_nothing or (_filters_like_a_router and not _sent_to.has(from)):
		return
	if is_message(packet):
		_heard_message(packet, from)
		return
	if _stage == _LEARNING_ITS_ADDRESS and from in _servers:
		var seen_at := FlockDirectAddresses.public_endpoint_in_stun_answer(packet, _transaction)
		if not seen_at.is_empty():
			_public_address = seen_at
			_addresses_known(Time.get_ticks_msec())
		return
	if _proven.has(from):
		_hand_on(packet)


# A game packet from an address this link took them from before.
func _heard_game(packet: PackedByteArray, address: String, port: int) -> void:
	if _hears_nothing or (_filters_like_a_router and not _sent_to.has("%s:%d" % [address, port])):
		return
	_hand_on(packet)


func _hand_on(packet: PackedByteArray) -> void:
	_last_heard = Time.get_ticks_msec()
	heard_directly += 1
	_hand_to_the_game.call(packet)


func _heard_message(packet: PackedByteArray, from: String) -> void:
	if not is_between(packet, _our_key, _their_key):
		return
	var now := Time.get_ticks_msec()
	if not _proven.has(from):
		_proven[from] = true
		_socket._prove(self, from)
	match packet[5]:
		PROBE:
			_send(write_between(ANSWER, _their_key, _our_key), from)
			# A router that gives each destination its own port sends the peer's probes from an address it never offered: that one is probed too.
			if _stage == _PROBING and not from in _their_addresses and _their_addresses.size() < _MOST_ADDRESSES_PROBED:
				_their_addresses.append(from)
				_send(write_between(PROBE, _their_key, _our_key), from)
		ANSWER:
			if _drops_answers or _stage != _PROBING:
				return
			# An answer proves both ways: this link's probe reached the peer, and the peer's answer came back.
			_direct = from
			_direct_ip = from.left(from.rfind(":"))
			_direct_port = int(from.substr(from.rfind(":") + 1))
			_stage = _DIRECT
			_last_heard = now
			_next_keep_alive = now
			print("[Flock] Packets to %s now go directly; Flock's relay stays ready in case the direct path goes quiet." % _peer_name)
		KEEP_ALIVE:
			_last_heard = now


func _learn_its_address(now: int) -> void:
	if now < _next_address_ask:
		return
	if _address_asks >= timing.address_asks or _servers.is_empty():
		# No server said where it sees this socket: the LAN addresses alone are offered.
		_addresses_known(now)
		return
	_address_asks += 1
	_next_address_ask = now + _milliseconds(timing.ask_address_every_seconds)
	for server in _servers:
		_send(_request, server)


# This link's addresses are as known as they will be, so they are offered.
func _addresses_known(now: int) -> void:
	_our_addresses = []
	if not _public_address.is_empty() and not _public_address.begins_with("0.0.0.0:") and not _public_address.ends_with(":0"):
		_our_addresses.append(_public_address)
	for lan in _lan:
		var address := "%s:%d" % [lan, _socket.udp.get_local_port()]
		if not address in _our_addresses and _our_addresses.size() < MOST_ADDRESSES_OFFERED:
			_our_addresses.append(address)
	if not _offers_instead.is_empty():
		_our_addresses = _offers_instead.duplicate()
	if _our_addresses.is_empty():
		_give_up("this device has no IPv4 address to offer: check it is on a network")
		return
	_offer_until = now + _milliseconds(timing.offer_for_seconds)
	_next_offer = now
	_stage = _OFFERING
	if not _their_key.is_empty():
		_start_probing(now)


func _start_probing(now: int) -> void:
	_stage = _PROBING
	_offer_now = true
	_next_probe = now
	_probe_until = now + _milliseconds(timing.probe_for_seconds)


# Offers again while the peer's offer has not come, and at once when the peer asked by offering.
func _offer_when_due(now: int) -> void:
	if not _offer_now and not (_their_key.is_empty() and now >= _next_offer):
		return
	_offer_now = false
	_next_offer = now + _milliseconds(timing.offer_every_seconds)
	_send_through_the_relay.call(write_offer(_our_key, _their_key, _our_addresses))


# Stays on the relay, and unless [param tell] is false tells the peer, which may already be direct.
func _give_up(why: String, tell := true) -> void:
	if tell and not _their_key.is_empty():
		_send_through_the_relay.call(write_between(BACK_TO_THE_RELAY, _their_key, _our_key))
	_stop(_ON_THE_RELAY)
	print("[Flock] %s could not be reached directly (%s), so packets to it keep going through Flock's relay; the game plays on, and nothing needs fixing." % [_peer_name_first_up(), why])


func _stop(stage: int) -> void:
	if _stage == _CLOSED or (_stage >= _ON_THE_RELAY and stage != _CLOSED):
		return
	_stage = stage
	_socket._let_go(self)


func _send(bytes: PackedByteArray, to: String) -> bool:
	if _filters_like_a_router:
		_sent_to[to] = true
	return _socket.send(bytes, to)


func _peer_name_first_up() -> String:
	return _peer_name.left(1).to_upper() + _peer_name.substr(1)


static func _milliseconds(seconds: float) -> int:
	return int(seconds * 1000.0)
