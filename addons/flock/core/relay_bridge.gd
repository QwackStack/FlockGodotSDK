class_name FlockRelayBridge
extends RefCounted

## Puts Flock's relay under Godot's own networking: the game's
## [ENetMultiplayerPeer] talks to sockets on this device (127.0.0.1), and the
## bridge carries their packets through a [FlockRelayConnection], so the game's
## code is the same as for a direct connection.
##
## On the host, each player reaching it through the relay gets a socket of its
## own, which ENet sees as one more peer, so the join checks run for it as for
## anyone; at most [constant MOST_RELAYED_PLAYERS]. On a player, one socket
## stands in for the host, and only the host's relay address is let through it.
##
## The relay connection's thread runs the bridge ([method _carry] each pass,
## [method _from_relay] for each packet); the main thread only creates it and
## says which players the game let in or dropped ([method let_in], [method forget]).
##
## Once told [method go_direct], each relayed peer the game let in (on a player,
## the host) also gets a [FlockRelayDirectLink]: while it is direct, the game's
## packets to that peer go by it, and the relay carries them again once it is not.
## The links' own messages never reach the game, whatever their version.

## The most players one host reaches through the relay at once.
const MOST_RELAYED_PLAYERS := 64
## How long a relay address the game never let in keeps its socket once the bridge is full.
const NEVER_LET_IN_SECONDS := 30.0

const _LOOPBACK := "127.0.0.1"
# How often a host's links keep their timers; they hear their shared socket every pass.
const _LINK_TIMERS_EVERY_MILLISECONDS := 10

var _as_host := false
# The port the game's ENet uses on this device: the host's listening port, or a player's own
# ([method set_game_port]). A player: the host's relay address and port.
var _game_port := 0
var _host_address := ""
var _host_port := 0

var _mutex := Mutex.new()
# Under _mutex, for the next pass: [local port, let in (true) or forgotten (false)], or
# ["direct", STUN servers, LAN addresses].
var _news: Array = []

# The relay thread's own once handed over.
# "address:port" -> {address, port, socket, first_heard_milliseconds, let_in, link}
var _peers := {}
# The connection carrying the bridge, from its first pass until it closes.
var _connection: FlockRelayConnection
# A player's one socket.
var _socket: PacketPeerUDP
# Once told [method go_direct]: the servers a link asks for its address, and this device's LAN addresses.
var _goes_direct := false
var _address_servers: Array = []
var _lan := PackedStringArray()
# A player's link to the host.
var _link: FlockRelayDirectLink
## The links' timing, for tests; null for the real one.
var _link_timing: FlockRelayDirectLink.Timing
# On a host, the socket every player's link shares, so a pass checks one socket however many went direct;
# null on a player, or when none could be opened (each link then opens its own).
var _link_socket: FlockRelayDirectLink.LinkSocket
var _next_link_timers := 0
## The game's packets carried through the relay; a link counts its own. Read by tests and the tester.
var sent_through_the_relay := 0


## A host's bridge toward the game listening on [param game_port].
static func for_host(game_port: int) -> FlockRelayBridge:
	var bridge := FlockRelayBridge.new()
	bridge._as_host = true
	bridge._game_port = game_port
	return bridge


## A player's bridge toward the host at [param host_address]:[param host_port] on
## the relay; null when no socket could be opened on this device.
static func for_player(host_address: String, host_port: int) -> FlockRelayBridge:
	var bridge := FlockRelayBridge.new()
	bridge._host_address = host_address
	bridge._host_port = host_port
	bridge._socket = PacketPeerUDP.new()
	# Port 0: the system picks a free one, so two copies of the game on one device never collide.
	if bridge._socket.bind(0, _LOOPBACK) != OK:
		return null
	return bridge


## The local port the player's game connects to, standing in for the host.
func local_port() -> int:
	return _socket.get_local_port() if _socket != null else 0


## On a player, the port of the game's own ENet socket, read off its peer once
## made: the only sender on this device the bridge carries for. Set before the
## bridge is handed to the relay connection.
func set_game_port(port: int) -> void:
	_game_port = port
	_socket.set_dest_address(_LOOPBACK, port)


## The game let in the player behind [param local_port] (its ENet peer's remote
## port): its socket keeps its place however full the bridge is. Main thread.
func let_in(local_port: int) -> void:
	_mutex.lock()
	_news.append([local_port, true])
	_mutex.unlock()


## The game dropped the player behind [param local_port]: its socket is closed, and
## a later packet from its relay address starts afresh. Main thread.
func forget(local_port: int) -> void:
	_mutex.lock()
	_news.append([local_port, false])
	_mutex.unlock()


## From now on, tries a direct path to each relayed peer the game lets in (on a
## player, to the host), asking [param stun_servers] ({host, port}, each host an
## IPv4 address) and the relay server (when reached over UDP) where a link's
## socket is seen, and offering [param lan] too. Main thread.
func go_direct(stun_servers: Array, lan: PackedStringArray) -> void:
	_mutex.lock()
	_news.append(["direct", stun_servers.duplicate(true), lan])
	_mutex.unlock()


## How many relay addresses hold a socket. For tests; the relay thread's count.
func _relayed_players() -> int:
	return _peers.size()


# ── On the relay connection's thread ─────────────────────────────────────────

## A packet the relay carried from [param address]:[param port].
func _from_relay(address: String, port: int, payload: PackedByteArray) -> void:
	if FlockRelayDirectLink.is_message(payload):
		var link: FlockRelayDirectLink = _link if not _as_host and address == _host_address and port == _host_port \
			else _peers.get("%s:%d" % [address, port], {}).get("link")
		if link != null:
			link.heard_through_the_relay(payload)
		return
	if not _as_host:
		# Only the host's relay address reaches the game: anyone else who learned this
		# player's relay address is dropped here.
		if address == _host_address and port == _host_port:
			_socket.put_packet(payload)
		return
	var key := "%s:%d" % [address, port]
	var peer: Dictionary = _peers.get(key, {})
	if peer.is_empty():
		peer = _make_room_for(key, address, port)
		if peer.is_empty():
			return
	(peer["socket"] as PacketPeerUDP).put_packet(payload)


## Carries what the game sent toward the relay, through [param connection].
func _carry(connection: FlockRelayConnection) -> void:
	_connection = connection
	_take_main_thread_news()
	if not _as_host:
		if _link != null:
			_link.tick()
		while _socket.get_available_packet_count() > 0:
			var packet := _socket.get_packet()
			# Only the game's own ENet socket: another program on this device reaches nobody.
			if _socket.get_packet_ip() == _LOOPBACK and _socket.get_packet_port() == _game_port:
				_send(connection, _link, _host_address, _host_port, packet)
		return
	if _link_socket != null:
		_link_socket.hear()
	# The links' timers work in steps of a fifth of a second or more: every few milliseconds is enough.
	var now := Time.get_ticks_msec()
	var timers_due := now >= _next_link_timers
	if timers_due:
		_next_link_timers = now + _LINK_TIMERS_EVERY_MILLISECONDS
	for peer: Dictionary in _peers.values():
		var link: FlockRelayDirectLink = peer["link"]
		if link != null:
			if _link_socket == null:
				link.tick()
			elif timers_due:
				link.keep_time(now)
		var socket: PacketPeerUDP = peer["socket"]
		while socket.get_available_packet_count() > 0:
			var packet := socket.get_packet()
			if socket.get_packet_ip() == _LOOPBACK and socket.get_packet_port() == _game_port:
				_send(connection, link, peer["address"], peer["port"], packet)


func _send(connection: FlockRelayConnection, link: FlockRelayDirectLink, address: String, port: int,
		packet: PackedByteArray) -> void:
	if link == null or not link.try_send(packet):
		sent_through_the_relay += 1
		connection._send_to_peer(address, port, packet)


## Closes every socket. On the relay thread as it ends, or the main thread when never handed over.
func _close() -> void:
	for key: String in _peers:
		(_peers[key]["socket"] as PacketPeerUDP).close()
		if _peers[key]["link"] != null:
			_peers[key]["link"].close()
	_peers.clear()
	if _link != null:
		_link.close()
		_link = null  # its callables hold this bridge
	if _link_socket != null:
		_link_socket.close()
		_link_socket = null
	_connection = null
	if _socket != null:
		_socket.close()


func _take_main_thread_news() -> void:
	_mutex.lock()
	var news := _news
	_news = []
	_mutex.unlock()
	for item: Array in news:
		if item[0] is String:
			_start_going_direct(item[1], item[2])
			continue
		for key: String in _peers:
			var peer: Dictionary = _peers[key]
			if (peer["socket"] as PacketPeerUDP).get_local_port() == item[0]:
				if not item[1]:
					_drop(key)
				else:
					peer["let_in"] = true
					_link_player(peer)
				break


func _start_going_direct(stun_servers: Array, lan: PackedStringArray) -> void:
	_goes_direct = true
	_lan = lan
	_address_servers = stun_servers
	# The relay server answers STUN where it is reached over UDP: another link's address is learnt there.
	if _connection != null and _connection.login.get("way") == FlockRelayWire.WAY_UDP \
			and FlockDirectAddresses.is_ipv4(_connection._server_address):
		_address_servers.append({"host": _connection._server_address, "port": int(_connection.login["port"])})
	if _as_host and _link_socket == null:
		_link_socket = FlockRelayDirectLink.LinkSocket.open(true)
	if not _as_host and _link == null:
		_link = _link_to(_host_address, _host_port, "the host", func(packet: PackedByteArray) -> void: _socket.put_packet(packet))
	for key: String in _peers:
		if _peers[key]["let_in"]:
			_link_player(_peers[key])


## On the host, a link to a player the game let in, once going direct.
func _link_player(peer: Dictionary) -> void:
	if not _goes_direct or peer["link"] != null:
		return
	var socket: PacketPeerUDP = peer["socket"]
	peer["link"] = _link_to(peer["address"], peer["port"], "the player at relay address %s:%d" % [peer["address"], peer["port"]],
		func(packet: PackedByteArray) -> void: socket.put_packet(packet))


## A link to the relayed peer at [param address]:[param port]; null when no socket could be had (it stays on the relay).
func _link_to(address: String, port: int, peer_name: String, hand_to_the_game: Callable) -> FlockRelayDirectLink:
	var connection := _connection
	return FlockRelayDirectLink.start(_address_servers, _lan, peer_name,
		func(message: PackedByteArray) -> void: connection._send_to_peer(address, port, message),
		hand_to_the_game, _link_timing, _link_socket)


## Closes [param key]'s socket, and has the relay stop keeping a channel to it.
func _drop(key: String) -> void:
	var peer: Dictionary = _peers[key]
	(peer["socket"] as PacketPeerUDP).close()
	if peer["link"] != null:
		peer["link"].close()
	_peers.erase(key)
	if _connection != null:
		_connection._let_go(peer["address"], peer["port"])


## A socket for a relay address heard for the first time; empty when the bridge is
## full and no address the game never let in has waited [constant NEVER_LET_IN_SECONDS].
func _make_room_for(key: String, address: String, port: int) -> Dictionary:
	var now := Time.get_ticks_msec()
	if _peers.size() >= MOST_RELAYED_PLAYERS:
		var stale := ""
		for other: String in _peers:
			var peer: Dictionary = _peers[other]
			if not peer["let_in"] and now - int(peer["first_heard_milliseconds"]) >= int(NEVER_LET_IN_SECONDS * 1000):
				stale = other
				break
		if stale.is_empty():
			return {}
		_drop(stale)
	var made := PacketPeerUDP.new()
	if made.bind(0, _LOOPBACK) != OK:
		return {}
	made.set_dest_address(_LOOPBACK, _game_port)
	var peer := {"address": address, "port": port, "socket": made, "first_heard_milliseconds": now, "let_in": false, "link": null}
	_peers[key] = peer
	return peer
