class_name FlockRelayPlay
extends RefCounted

## What a session's start publishes and reads to play through Flock's relay, and
## how long the relay it opened is kept: until the session ends, hosting moves, or
## the game's peer stops.

## The connection mode a host playing through the relay publishes; it carries the
## host's direct addresses too unless it hosts with [constant FlockMultiplayerSession.RelayMode.ALWAYS].
const MODE_RELAY := "relay"
## The host's address on the relay, "a.b.c.d:port"; a player publishes its own on its seat.
const RELAY_ADDRESS := "relay_address"
## The relay server the address is on, "name:port": a player opens its own address on the same server.
const RELAY_SERVER := "relay_server"

## How long a player on the host's network tries its LAN address before the relay.
const LAN_TRY_SECONDS := 3.0

# Every relay [method keep] is keeping, as the callable that stops keeping it.
static var _keeping: Array[Callable] = []


## [param direct] (the host's direct values, or empty) as a relay connection
## reaching [param relay]'s address.
static func host_values(direct: Dictionary, relay: FlockRelayConnection) -> Dictionary:
	var values := direct.duplicate()
	values["mode"] = MODE_RELAY
	values[RELAY_ADDRESS] = _address_of(relay)
	values[RELAY_SERVER] = "%s:%d" % [relay.login["host"], relay.login["port"]]
	return values


## A player's seat values, naming its own address on the relay.
static func seat_values(relay: FlockRelayConnection) -> Dictionary:
	return {"mode": MODE_RELAY, RELAY_ADDRESS: _address_of(relay)}


static func _address_of(relay: FlockRelayConnection) -> String:
	return "%s:%d" % [relay.relayed_address(), relay.relayed_port()]


## The relay address in [param connection] (the host's, or a seat's) as
## {address, port}, or empty when it holds none (or one that is not an IPv4
## address and port).
static func host_relay_address(connection: Dictionary) -> Dictionary:
	if str(connection.get("mode", "")) != MODE_RELAY or not connection.get(RELAY_ADDRESS) is String:
		return {}
	var parts := (connection[RELAY_ADDRESS] as String).split(":")
	if parts.size() != 2 or not FlockDirectAddresses.is_ipv4(parts[0]) or not parts[1].is_valid_int() \
			or int(parts[1]) < 1 or int(parts[1]) > 65535:
		return {}
	return {"address": parts[0], "port": int(parts[1])}


## Keeps [param relay] (carrying [param bridge]) for [param held] while
## [param peer] plays on [param api]: closes it once the session ends, hosting
## moves since [param host_epoch], or the peer stops or is replaced; raises
## [signal FlockMultiplayerSession.relay_lost] when the relay stops by itself. On
## the host, tells the bridge which relayed players the game let in or dropped.
static func keep(held: FlockMultiplayerSession, relay: FlockRelayConnection, bridge: FlockRelayBridge,
		peer: ENetMultiplayerPeer, api: MultiplayerAPI, host_epoch: int) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	var local_ports := {}  # peer id -> its loopback port, on the host
	var on_connected := func(id: int) -> void:
		var enet := peer.get_peer(id)
		if enet != null and enet.get_remote_address() == "127.0.0.1":
			local_ports[id] = enet.get_remote_port()
			bridge.let_in(local_ports[id])
	var on_disconnected := func(id: int) -> void:
		if local_ports.has(id):
			bridge.forget(local_ports[id])
			local_ports.erase(id)
	var stop := [Callable()]
	var each_frame := func() -> void:
		if stop.is_empty():  # stopped during this frame's emission, which still delivers to it
			return
		if held.has_ended() or held._host_epoch != host_epoch or api.multiplayer_peer != peer \
				or peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
			relay.close()
			stop[0].call()
	var on_lost := func(error: FlockError) -> void:
		if stop.is_empty():
			return
		stop[0].call()
		held._raise(held.relay_lost, [error])
	stop[0] = func() -> void:
		if tree != null and tree.process_frame.is_connected(each_frame):
			tree.process_frame.disconnect(each_frame)
		if relay.lost.is_connected(on_lost):
			relay.lost.disconnect(on_lost)
		if api.peer_connected.is_connected(on_connected):
			api.peer_connected.disconnect(on_connected)
			api.peer_disconnected.disconnect(on_disconnected)
		if held._relay == relay:
			held._relay = null
		_keeping.erase(stop[0])
		stop.clear()  # this callable holds the array that holds it
	_keeping.append(stop[0])
	held._relay = relay
	relay.lost.connect(on_lost)
	if held.is_host():
		api.peer_connected.connect(on_connected)
		api.peer_disconnected.connect(on_disconnected)
	if tree != null:
		tree.process_frame.connect(each_frame)
	held._let_relayed_players_in()


## Stops keeping every relay at once, without waiting for a frame: the game is
## quitting or Flock is being set up again, and a session that ended in this
## frame would otherwise keep its relay, peer and session alive past the exit.
## It closes no relay (the frame that would have is skipped): call
## [method FlockRelayConnection.close_all_and_wait] right after.
static func stop_all() -> void:
	for stop in _keeping.duplicate():
		stop.call()
