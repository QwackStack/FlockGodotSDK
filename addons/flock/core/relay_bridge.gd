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

## The most players one host reaches through the relay at once.
const MOST_RELAYED_PLAYERS := 64
## How long a relay address the game never let in keeps its socket once the bridge is full.
const NEVER_LET_IN_SECONDS := 30.0

const _LOOPBACK := "127.0.0.1"

var _as_host := false
# The port the game's ENet uses on this device: the host's listening port, or a player's own
# ([method set_game_port]). A player: the host's relay address and port.
var _game_port := 0
var _host_address := ""
var _host_port := 0

var _mutex := Mutex.new()
# Under _mutex: [local port, let in (true) or forgotten (false)], for the next pass.
var _news: Array = []

# The relay thread's own once handed over.
# "address:port" -> {address, port, socket, first_heard_milliseconds, let_in}
var _peers := {}
# The connection carrying the bridge, from its first pass until it closes.
var _connection: FlockRelayConnection
# A player's one socket.
var _socket: PacketPeerUDP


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


## How many relay addresses hold a socket. For tests; the relay thread's count.
func _relayed_players() -> int:
	return _peers.size()


# ── On the relay connection's thread ─────────────────────────────────────────

## A packet the relay carried from [param address]:[param port].
func _from_relay(address: String, port: int, payload: PackedByteArray) -> void:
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
		while _socket.get_available_packet_count() > 0:
			var packet := _socket.get_packet()
			# Only the game's own ENet socket: another program on this device reaches nobody.
			if _socket.get_packet_ip() == _LOOPBACK and _socket.get_packet_port() == _game_port:
				connection._send_to_peer(_host_address, _host_port, packet)
		return
	for key: String in _peers:
		var peer: Dictionary = _peers[key]
		var socket: PacketPeerUDP = peer["socket"]
		while socket.get_available_packet_count() > 0:
			var packet := socket.get_packet()
			if socket.get_packet_ip() == _LOOPBACK and socket.get_packet_port() == _game_port:
				connection._send_to_peer(peer["address"], peer["port"], packet)


## Closes every socket. On the relay thread as it ends, or the main thread when never handed over.
func _close() -> void:
	for key: String in _peers:
		(_peers[key]["socket"] as PacketPeerUDP).close()
	_peers.clear()
	_connection = null
	if _socket != null:
		_socket.close()


func _take_main_thread_news() -> void:
	_mutex.lock()
	var news := _news
	_news = []
	_mutex.unlock()
	for item: Array in news:
		for key: String in _peers:
			if (_peers[key]["socket"] as PacketPeerUDP).get_local_port() == item[0]:
				if item[1]:
					_peers[key]["let_in"] = true
				else:
					_drop(key)
				break


## Closes [param key]'s socket, and has the relay stop keeping a channel to it.
func _drop(key: String) -> void:
	var peer: Dictionary = _peers[key]
	(peer["socket"] as PacketPeerUDP).close()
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
	var peer := {"address": address, "port": port, "socket": made, "first_heard_milliseconds": now, "let_in": false}
	_peers[key] = peer
	return peer
