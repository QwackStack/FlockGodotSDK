extends RefCounted

## G40 — direct paths for relayed players: once the game let a relayed player in,
## its bridge and the host's each run a [FlockRelayDirectLink] that offers its
## addresses through the relay, probes the other end's, and moves the game's
## packets to the direct path once a probe is answered both ways, back to the
## relay when it goes quiet. With RelayMode.WHEN_NEEDED only.
##
## The links run here on the main thread, ticked by the test (in a game the relay
## thread ticks them), on the loopback; "through the relay" is a callable.

const NetSuite := preload("res://tests/test_relay_networking.gd")
const RelaySuite := preload("res://tests/test_relay_client.gd")
const DirectSuite := preload("res://tests/test_direct_connect.gd")

const KEY_A := [1, 2, 3, 4, 5, 6, 7, 8]
const KEY_B := [9, 9, 9, 9, 9, 9, 9, 9]


func run(t) -> void:
	_the_wire(t)
	await _two_links(t)
	await _the_bridge(t)
	await _one_socket_for_every_player(t)
	await _playing_directly(t)


static func _quick() -> FlockRelayDirectLink.Timing:
	var timing := FlockRelayDirectLink.Timing.new()
	timing.ask_address_every_seconds = 0.05
	timing.offer_every_seconds = 0.1
	timing.offer_for_seconds = 1.5
	timing.probe_every_seconds = 0.05
	timing.probe_for_seconds = 0.8
	timing.keep_alive_every_seconds = 0.1
	timing.quiet_for_seconds = 0.5
	return timing


# ── The wire ─────────────────────────────────────────────────────────────────

func _the_wire(t) -> void:
	t.section("Direct paths: the links' messages")
	var a := PackedByteArray(KEY_A)
	var b := PackedByteArray(KEY_B)
	var addresses: Array[String] = ["203.0.113.7:50123", "192.168.1.20:40000"]

	t.test("an offer reads back as written: the sender's key, no receiver's key (zeros) and the addresses")
	var offer := FlockRelayDirectLink.read_offer(FlockRelayDirectLink.write_offer(a, PackedByteArray(), addresses))
	t.equal(offer.get("senders_key"), a)
	t.equal(offer.get("receivers_key"), PackedByteArray())
	t.equal(offer.get("addresses"), addresses)
	t.equal(FlockRelayDirectLink.read_offer(FlockRelayDirectLink.write_offer(a, b, addresses)).get("receivers_key"), b,
		"the receiver's key once held")

	t.test("an offer carries at most four addresses")
	var many: Array[String] = ["1.1.1.1:1", "2.2.2.2:2", "3.3.3.3:3", "4.4.4.4:4", "5.5.5.5:5"]
	t.equal(FlockRelayDirectLink.read_offer(FlockRelayDirectLink.write_offer(a, b, many)).get("addresses", []).size(), 4)

	t.test("a malformed offer reads as nothing: no address, a port of 0, cut short, a later version")
	var none: Array[String] = []
	t.equal(FlockRelayDirectLink.read_offer(FlockRelayDirectLink.write_offer(a, b, none)), {}, "no address")
	var zero_port: Array[String] = ["1.2.3.4:0"]
	t.equal(FlockRelayDirectLink.read_offer(FlockRelayDirectLink.write_offer(a, b, zero_port)), {}, "port 0")
	var whole := FlockRelayDirectLink.write_offer(a, b, addresses)
	t.equal(FlockRelayDirectLink.read_offer(whole.slice(0, whole.size() - 1)), {}, "cut short")
	var later := whole.duplicate()
	later[4] = 2
	t.equal(FlockRelayDirectLink.read_offer(later), {}, "version 2")
	t.check(not FlockRelayDirectLink.read_offer(whole).is_empty(), "counter-case: the whole offer reads")

	t.test("every message of the links' own is told apart from the game's, whatever its version; the game's packets are not")
	t.check(FlockRelayDirectLink.is_message(later), "version 2 is still kept from the game")
	t.check(FlockRelayDirectLink.is_message(FlockRelayDirectLink.write_between(FlockRelayDirectLink.PROBE, a, b)), "a probe")
	t.check(not FlockRelayDirectLink.is_message(PackedByteArray([0xFA, 0x4C, 0x4E])), "too short to be one")
	t.check(not FlockRelayDirectLink.is_message(PackedByteArray([0x8F, 0xFF, 0x00, 0x01, 0x02, 0x03, 0x04])), "an ENet packet")

	t.test("a probe counts only with both keys of this pair, the receiver's first")
	var probe := FlockRelayDirectLink.write_between(FlockRelayDirectLink.PROBE, a, b)
	t.check(FlockRelayDirectLink.is_between(probe, a, b), "this pair")
	t.check(not FlockRelayDirectLink.is_between(probe, b, a), "counter-case: the keys the other way round")
	t.check(not FlockRelayDirectLink.is_between(probe, a, PackedByteArray([7, 7, 7, 7, 7, 7, 7, 7])), "counter-case: another sender")
	t.check(not FlockRelayDirectLink.is_between(probe, PackedByteArray([7, 7, 7, 7, 7, 7, 7, 7]), b), "counter-case: another receiver")
	t.check(not FlockRelayDirectLink.is_between(probe, a, PackedByteArray()), "counter-case: before the sender's key is known")


# ── Two links ────────────────────────────────────────────────────────────────

## Two links on this device, A and B, each other's peer: what one sends through
## the relay reaches the other while [code]relay_carries[/code] is true. Holds
## "a", "b", their game packets "to_a" and "to_b", and the messages each sent
## through the relay, "relayed_by_a" and "relayed_by_b".
func _pair(timing: FlockRelayDirectLink.Timing, servers: Array = []) -> Dictionary:
	var pair := {"to_a": [], "to_b": [], "relayed_by_a": [], "relayed_by_b": [], "relay_carries": true}
	var lan := PackedStringArray(["127.0.0.1"])
	pair["a"] = FlockRelayDirectLink.start(servers, lan, "B", func(message: PackedByteArray) -> void:
		pair["relayed_by_a"].append(message)
		if pair["relay_carries"]:
			pair["b"].heard_through_the_relay(message),
		func(packet: PackedByteArray) -> void: pair["to_a"].append(packet), timing)
	pair["b"] = FlockRelayDirectLink.start(servers, lan, "A", func(message: PackedByteArray) -> void:
		pair["relayed_by_b"].append(message)
		if pair["relay_carries"]:
			pair["a"].heard_through_the_relay(message),
		func(packet: PackedByteArray) -> void: pair["to_b"].append(packet), timing)
	return pair


## Ticks both links until [param done] answers true or [param seconds] pass; true when it did.
func _tick_until(t, pair: Dictionary, done: Callable, seconds: float) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until:
		pair["a"].tick()
		pair["b"].tick()
		if done.call():
			return true
		await t.process_frame
	return done.call()


# Sends 300 packets to the socket in batches, asking after each how many are waiting: that moves them from the
# system's receive buffer into Godot's own queue, so a system buffer smaller than 300 packets (Linux's default
# holds about 170 this small) does not drop the flood before the pass under test reads it.
func _flood(t, target: PacketPeerUDP) -> PacketPeerUDP:
	var flood := PacketPeerUDP.new()
	flood.bind(0, "127.0.0.1")
	flood.set_dest_address("127.0.0.1", target.get_local_port())
	for batch in 6:
		for i in 50:
			flood.put_packet("flood".to_utf8_buffer())
		await t.wait(0.05)
		target.get_available_packet_count()
	t.equal(target.get_available_packet_count(), 300, "the whole flood is waiting before the pass")
	return flood


static func _close(pair: Dictionary) -> void:
	pair["a"].close()
	pair["b"].close()


static func _offers(messages: Array) -> int:
	return messages.filter(func(message: PackedByteArray) -> bool: return not FlockRelayDirectLink.read_offer(message).is_empty()).size()


func _two_links(t) -> void:
	t.section("Direct paths: two links")
	t.test("two links that reach each other go direct both ways, and the game's packets then pass directly")
	var pair := _pair(_quick())
	var a: FlockRelayDirectLink = pair["a"]
	var b: FlockRelayDirectLink = pair["b"]
	t.check(not a.try_send("too early".to_utf8_buffer()), "counter-case: nothing goes directly before the path is proven")
	t.check(await _tick_until(t, pair, func() -> bool: return a.is_direct() and b.is_direct(), 3.0), "both direct")
	t.check(a.try_send("from A".to_utf8_buffer()) and b.try_send("from B".to_utf8_buffer()), "sent directly")
	await _tick_until(t, pair, func() -> bool: return not pair["to_a"].is_empty() and not pair["to_b"].is_empty(), 1.0)
	t.equal(pair["to_b"], [PackedByteArray("from A".to_utf8_buffer())])
	t.equal(pair["to_a"], [PackedByteArray("from B".to_utf8_buffer())])
	t.equal([a.sent_directly, b.heard_directly], [1, 1], "counted")

	t.test("counter-case: a packet from an address that never named both keys does not reach the game")
	var stranger_socket := PacketPeerUDP.new()
	stranger_socket.bind(0, "127.0.0.1")
	stranger_socket.set_dest_address("127.0.0.1", a._socket.udp.get_local_port())
	stranger_socket.put_packet("stranger".to_utf8_buffer())
	await _tick_until(t, pair, func() -> bool: return false, 0.2)
	t.equal(pair["to_a"], [PackedByteArray("from B".to_utf8_buffer())], "only B's")
	stranger_socket.close()

	t.test("counter-case: word of going back to the relay without both keys changes nothing")
	a.heard_through_the_relay(FlockRelayDirectLink.write_between(FlockRelayDirectLink.BACK_TO_THE_RELAY, a._our_key, PackedByteArray(KEY_B)))
	t.check(a.is_direct(), "still direct")

	t.test("offers are answered only while the other end lacks this one's key: the two never bounce offers")
	t.check(_offers(pair["relayed_by_a"]) <= 4 and _offers(pair["relayed_by_b"]) <= 4,
		"offers through the relay: A %d, B %d" % [_offers(pair["relayed_by_a"]), _offers(pair["relayed_by_b"])])

	t.test("a direct path kept alive stays direct past the quiet time; counter-case of the next test")
	t.check(not await _tick_until(t, pair, func() -> bool: return a.has_stopped() or b.has_stopped(), 1.2), "still direct")

	t.test("an end whose direct path goes quiet goes back to the relay and says so; the other end follows at once")
	b._hears_nothing = true
	var quiet_began := Time.get_ticks_msec()
	t.check(await _tick_until(t, pair, func() -> bool: return b.has_stopped(), 2.0), "B went back")
	var b_back := Time.get_ticks_msec()
	t.check(await _tick_until(t, pair, func() -> bool: return a.has_stopped(), 1.0), "A followed")
	t.check(Time.get_ticks_msec() - b_back < 250,
		"A followed %d ms after B, before its own quiet time (%d ms after the path went quiet)" % [Time.get_ticks_msec() - b_back, Time.get_ticks_msec() - quiet_began])
	t.check(not a.try_send("after".to_utf8_buffer()), "nothing more goes directly")
	t.check(pair["relayed_by_b"].any(func(message: PackedByteArray) -> bool:
		return FlockRelayDirectLink.is_between(message, a._our_key, b._our_key) and message[5] == FlockRelayDirectLink.BACK_TO_THE_RELAY),
		"B's word went through the relay")
	a.close()
	b.close()

	t.test("an end that never offers: the other gives up after offering for its time, and sends nothing directly")
	pair = _pair(_quick())
	pair["relay_carries"] = false
	t.check(not await _tick_until(t, pair, func() -> bool: return pair["a"].has_stopped(), 1.0),
		"counter-case: still offering before its time is up")
	t.check(await _tick_until(t, pair, func() -> bool: return pair["a"].has_stopped(), 2.0), "gave up")
	t.check(not pair["a"].is_direct(), "never direct")
	_close(pair)

	t.test("a path that works one way only: the end whose probes are never answered stays on the relay")
	pair = _pair(_quick())
	pair["b"]._drops_answers = true
	await _tick_until(t, pair, func() -> bool: return pair["b"].has_stopped(), 3.0)
	t.check(pair["b"].has_stopped() and not pair["b"].is_direct(), "B gave up on the direct path")
	_close(pair)

	t.test("an end behind a router that gives each destination its own port is reached at the address its probes came from")
	pair = _pair(_quick())
	var nobody := PacketPeerUDP.new()
	nobody.bind(0, "127.0.0.1")
	var unanswered: Array[String] = ["127.0.0.1:%d" % nobody.get_local_port()]
	pair["b"]._offers_instead = unanswered  # what B offers reaches nobody
	pair["b"]._filters_like_a_router = true  # and B hears only where it sent
	t.check(await _tick_until(t, pair, func() -> bool: return pair["a"].is_direct() and pair["b"].is_direct(), 3.0), "both direct")
	t.check(nobody.get_available_packet_count() > 0, "A probed the offered address too")
	nobody.close()
	_close(pair)

	t.test("an offer from another key once one is held is ignored: no address taken, no offer sent back")
	pair = _pair(_quick())
	pair["relay_carries"] = false
	var a2: FlockRelayDirectLink = pair["a"]
	var stranger: Array[String] = ["198.51.100.9:9"]
	await _tick_until(t, pair, func() -> bool: return not pair["relayed_by_a"].is_empty(), 2.0)
	a2.heard_through_the_relay(FlockRelayDirectLink.write_offer(PackedByteArray(KEY_A), a2._our_key, unanswered))
	var offers_before: int = pair["relayed_by_a"].size()
	a2.heard_through_the_relay(FlockRelayDirectLink.write_offer(PackedByteArray(KEY_B), PackedByteArray(), stranger))
	a2.tick()
	t.equal(a2._their_key, PackedByteArray(KEY_A))
	t.equal(a2._their_addresses, unanswered)
	t.equal(pair["relayed_by_a"].size(), offers_before, "no offer sent back to the stranger")
	_close(pair)

	t.test("a link learns where a STUN server sees its socket and offers that first, then its LAN address")
	var stun := DirectSuite.StunServer.new()
	t.root.add_child(stun)
	var stun_port := stun.open()
	stun.public_address = "203.0.113.7"
	pair = _pair(_quick(), [{"host": "127.0.0.1", "port": stun_port}])
	await _tick_until(t, pair, func() -> bool: return not pair["relayed_by_a"].is_empty(), 2.0)
	var offered: Array = FlockRelayDirectLink.read_offer(pair["relayed_by_a"][0]).get("addresses", []) if not pair["relayed_by_a"].is_empty() else []
	t.equal(offered, ["203.0.113.7:50123", "127.0.0.1:%d" % pair["a"]._socket.udp.get_local_port()])
	_close(pair)

	t.test("counter-case: with no STUN answer the LAN address alone is offered, once the asks are spent")
	stun.ignore = 1000
	pair = _pair(_quick(), [{"host": "127.0.0.1", "port": stun_port}])
	await _tick_until(t, pair, func() -> bool: return not pair["relayed_by_a"].is_empty(), 2.0)
	offered = FlockRelayDirectLink.read_offer(pair["relayed_by_a"][0]).get("addresses", []) if not pair["relayed_by_a"].is_empty() else []
	t.equal(offered, ["127.0.0.1:%d" % pair["a"]._socket.udp.get_local_port()])
	_close(pair)
	stun.queue_free()

	t.test("a link with no server to ask offers at once; counter-case: one with a server waits for its asks")
	pair = _pair(_quick())
	pair["a"].tick()
	pair["a"].tick()
	t.equal(_offers(pair["relayed_by_a"]), 1, "offered on its second pass")
	_close(pair)
	pair = _pair(_quick(), [{"host": "127.0.0.1", "port": 9}])
	pair["a"].tick()
	pair["a"].tick()
	t.equal(_offers(pair["relayed_by_a"]), 0, "still asking where it is seen")
	_close(pair)

	t.test("STUN servers' names are looked up before a link gets them: one that cannot be looked up is left out")
	var looked_up: Array = await FlockDirectAddresses.servers_looked_up([{"host": "no-such-name.invalid", "port": 3478},
		{"host": "127.0.0.1", "port": 5}])
	t.equal(looked_up, [{"host": "127.0.0.1", "port": 5}])

	t.test("an end that gives up tells the other, which goes back to the relay at once rather than after its quiet time")
	var slow_to_go_quiet := _quick()
	slow_to_go_quiet.quiet_for_seconds = 3.0
	pair = _pair(slow_to_go_quiet)
	pair["b"]._drops_answers = true  # A's probes reach B and are answered: A goes direct, B never does
	t.check(await _tick_until(t, pair, func() -> bool: return pair["a"].is_direct(), 1.0), "A went direct")
	var a_direct_at := Time.get_ticks_msec()
	t.check(await _tick_until(t, pair, func() -> bool: return pair["b"].has_stopped(), 2.0), "B gave up")
	t.check(await _tick_until(t, pair, func() -> bool: return pair["a"].has_stopped(), 0.5),
		"A went back %d ms after going direct, before its own quiet time (3000 ms)" % (Time.get_ticks_msec() - a_direct_at))
	_close(pair)

	t.test("a link reads at most a pass's worth of packets, so a flood cannot hold the relay thread")
	pair = _pair(_quick())
	var flood := await _flood(t, pair["a"]._socket.udp)
	pair["a"].tick()
	var left: int = pair["a"]._socket.udp.get_available_packet_count()
	t.check(left >= 300 - FlockRelayDirectLink._MOST_READ_A_PASS and left < 300, "%d left for the next pass, and some read" % left)
	flood.close()
	_close(pair)


# ── The bridge ───────────────────────────────────────────────────────────────

func _the_bridge(t) -> void:
	t.section("Direct paths: the bridge")
	var probe := FlockRelayDirectLink.write_between(FlockRelayDirectLink.PROBE, PackedByteArray(KEY_A), PackedByteArray(KEY_B))
	var later := probe.duplicate()
	later[4] = 2

	t.test("a player's bridge keeps the links' messages from the game, any version; counter-case: the game's packets pass")
	var bridge := FlockRelayBridge.for_player("192.0.2.10", 40000)
	var game := PacketPeerUDP.new()
	game.bind(0, "127.0.0.1")
	bridge.set_game_port(game.get_local_port())
	bridge._from_relay("192.0.2.10", 40000, probe)
	bridge._from_relay("192.0.2.10", 40000, later)
	bridge._from_relay("192.0.2.10", 40000, "game".to_utf8_buffer())
	await t.settle()
	t.equal(NetSuite._packets(game), ["game"])
	bridge._close()
	game.close()

	t.test("a host's bridge keeps them from the game too, and a relay address heard only through them takes no socket")
	var host := FlockRelayBridge.for_host(DirectSuite._free_port())
	host._from_relay("192.0.2.1", 5001, later)
	t.equal(host._relayed_players(), 0, "no socket for a message alone")
	host._from_relay("192.0.2.1", 5001, "game".to_utf8_buffer())
	var socket: PacketPeerUDP = host._peers["192.0.2.1:5001"]["socket"]
	var listener := PacketPeerUDP.new()
	listener.bind(host._game_port, "127.0.0.1")
	host._from_relay("192.0.2.1", 5001, probe)
	host._from_relay("192.0.2.1", 5001, "after".to_utf8_buffer())
	await t.settle()
	t.equal(NetSuite._packets(listener), ["after"], "only the game's packet")
	listener.close()

	t.test("a host's bridge gives a link only to a player the game let in, once going direct; and closes it when the player is dropped")
	var connection := NetSuite.RecordingConnection.new()
	connection.login = {"way": FlockRelayWire.WAY_UDP, "port": 3478}
	connection._server_address = "192.0.2.200"
	host._carry(connection)
	host.let_in(socket.get_local_port())
	host._from_relay("192.0.2.2", 5002, "never let in".to_utf8_buffer())
	host._carry(connection)
	t.check(host._peers["192.0.2.1:5001"]["link"] == null, "counter-case: let in, but not going direct (RelayMode.ALWAYS): no link")
	host.go_direct([{"host": "stun.example", "port": 3478}], PackedStringArray(["127.0.0.1"]))
	host._carry(connection)
	var link: FlockRelayDirectLink = host._peers["192.0.2.1:5001"]["link"]
	t.check(link != null, "a link once going direct")
	t.check(host._peers["192.0.2.2:5002"]["link"] == null, "counter-case: a player heard but not let in gets none")
	host._from_relay("192.0.2.3", 5003, "heard after".to_utf8_buffer())
	host._carry(connection)
	t.check(host._peers["192.0.2.3:5003"]["link"] == null, "counter-case: nor one heard after going direct")
	t.equal(host._address_servers, [{"host": "stun.example", "port": 3478}, {"host": "192.0.2.200", "port": 3478}],
		"the STUN servers Flock lists, then the relay server reached over UDP")
	host.forget(socket.get_local_port())
	host._carry(connection)
	t.check(link.has_stopped(), "closed with the player")
	host._close()
	t.check(host._peers.is_empty(), "closed")

	t.test("a player's bridge links to the host once going direct, and its offers go to the host's relay address")
	bridge = FlockRelayBridge.for_player("192.0.2.10", 40000)
	bridge._link_timing = _quick()
	connection = NetSuite.RecordingConnection.new()
	bridge._carry(connection)
	t.check(bridge._link == null, "counter-case: no link before going direct")
	bridge.go_direct([], PackedStringArray(["127.0.0.1"]))
	var until := Time.get_ticks_msec() + 2000
	while connection.sent.is_empty() and Time.get_ticks_msec() < until:
		bridge._carry(connection)
		await t.process_frame
	t.check(bridge._link != null, "linked")
	t.check(not connection.sent.is_empty() and connection.sent[0][0] == "192.0.2.10" and connection.sent[0][1] == 40000,
		"offered to the host's relay address: %s" % [connection.sent.slice(0, 1)])
	var players_link := bridge._link
	bridge._close()
	t.check(players_link.has_stopped(), "the link closes with the bridge")


# ── A host's shared socket ───────────────────────────────────────────────────

## The relay between a host's bridge and its players' ends: the links' messages
## reach the end at that relay address; the game's packets are only counted.
class LinkRelay extends FlockRelayConnection:
	var ends := {}
	var relayed := 0

	func _send_to_peer(address: String, port: int, payload: PackedByteArray) -> void:
		var end: FlockRelayDirectLink = ends.get("%s:%d" % [address, port])
		if end != null and FlockRelayDirectLink.is_message(payload):
			end.heard_through_the_relay(payload)
		else:
			relayed += 1

	func _let_go(_address: String, _port: int) -> void:
		pass


## A host's bridge with [param count] players let in, each with its own end standing in for the player's device.
func _host_with_players(count: int) -> Dictionary:
	var lan := PackedStringArray(["127.0.0.1"])
	var game := PacketPeerUDP.new()
	game.bind(0, "127.0.0.1")
	var host := FlockRelayBridge.for_host(game.get_local_port())
	host._link_timing = _quick()
	var relay := LinkRelay.new()
	var players: Array = []
	for i in count:
		var address := "192.0.2.%d" % (i + 1)
		var port := 6000 + i
		host._from_relay(address, port, "hello".to_utf8_buffer())
		var socket: PacketPeerUDP = host._peers["%s:%d" % [address, port]]["socket"]
		host.let_in(socket.get_local_port())
		var player := {"heard": [], "socket_port": socket.get_local_port()}
		player["end"] = FlockRelayDirectLink.start([], lan, "the host",
			func(message: PackedByteArray) -> void: host._from_relay(address, port, message),
			func(packet: PackedByteArray) -> void: player["heard"].append(packet.get_string_from_utf8()), _quick())
		relay.ends["%s:%d" % [address, port]] = player["end"]
		players.append(player)
	host._carry(relay)
	host.go_direct([], lan)
	return {"game": game, "host": host, "relay": relay, "players": players}


## Runs the host's passes and the players' ends until [param done] answers true or [param seconds] pass.
func _carry_until(t, setup: Dictionary, done: Callable, seconds: float) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until:
		setup["host"]._carry(setup["relay"])
		for player: Dictionary in setup["players"]:
			player["end"].tick()
		if done.call():
			return true
		await t.process_frame
	return done.call()


## What the game's socket received: [text, the port of the bridge socket it came from].
static func _game_heard(game: PacketPeerUDP) -> Array:
	var heard: Array = []
	while game.get_available_packet_count() > 0:
		var text := game.get_packet().get_string_from_utf8()
		heard.append([text, game.get_packet_port()])
	return heard


## True once every link, the host's and the players', is direct.
static func _all_direct(setup: Dictionary) -> bool:
	return setup["host"]._peers.values().all(func(peer: Dictionary) -> bool: return peer["link"] != null and peer["link"].is_direct()) \
		and setup["players"].all(func(player: Dictionary) -> bool: return player["end"].is_direct())


static func _close_host(setup: Dictionary) -> void:
	for player: Dictionary in setup["players"]:
		player["end"].close()
	setup["host"]._close()
	setup["game"].close()


func _one_socket_for_every_player(t) -> void:
	t.section("Direct paths: one socket for every player on a host")
	var setup := _host_with_players(3)
	var host: FlockRelayBridge = setup["host"]
	var players: Array = setup["players"]

	t.test("a host's links share one socket and all three players go direct; counter-case: each player's end has its own")
	t.check(await _carry_until(t, setup, _all_direct.bind(setup), 3.0), "every link direct")
	for player: Dictionary in players:
		player["end_port"] = player["end"]._socket.udp.get_local_port()
	var shared: FlockRelayDirectLink.LinkSocket = host._link_socket
	t.check(shared != null and host._peers.values().all(func(peer: Dictionary) -> bool: return peer["link"]._socket == shared),
		"one socket for the host's links")
	t.check(players.all(func(player: Dictionary) -> bool:
		return player["end"]._socket != shared and not player["end"]._socket._shared), "the players' own")

	t.test("each player's packets reach that player's place in the game, and the game's reach that player alone")
	_game_heard(setup["game"])
	for i in players.size():
		players[i]["end"].try_send(("from %d" % i).to_utf8_buffer())
		setup["game"].set_dest_address("127.0.0.1", players[i]["socket_port"])
		setup["game"].put_packet(("to %d" % i).to_utf8_buffer())
	var heard: Array = []
	await _carry_until(t, setup, func() -> bool:
		heard.append_array(_game_heard(setup["game"]))
		return heard.size() >= 3 and players.all(func(player: Dictionary) -> bool: return not player["heard"].is_empty()), 1.0)
	heard.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	t.equal(heard, [["from 0", players[0]["socket_port"]], ["from 1", players[1]["socket_port"]], ["from 2", players[2]["socket_port"]]])
	t.equal(players.map(func(player: Dictionary) -> Array: return player["heard"]), [["to 0"], ["to 1"], ["to 2"]])
	t.equal(setup["relay"].relayed, 0, "none of it through the relay")

	t.test("counter-case: a packet to the shared socket from an address no player proved reaches no one")
	var stranger := PacketPeerUDP.new()
	stranger.bind(0, "127.0.0.1")
	stranger.set_dest_address("127.0.0.1", shared.udp.get_local_port())
	stranger.put_packet("stranger".to_utf8_buffer())
	await _carry_until(t, setup, func() -> bool: return false, 0.2)
	t.equal(_game_heard(setup["game"]), [])
	stranger.close()

	t.test("the timers run every few milliseconds, not every pass; counter-case: once due, a quiet path goes back")
	host._next_link_timers = Time.get_ticks_msec() + 100000
	# Earlier steps' packets still waiting would count as heard and hide a timer that ran.
	while host._link_socket.udp.get_available_packet_count() > 0:
		host._link_socket.hear()
	for peer: Dictionary in host._peers.values():
		peer["link"]._last_heard = -100000
	host._carry(setup["relay"])
	t.check(host._peers.values().all(func(peer: Dictionary) -> bool: return peer["link"].is_direct()), "not yet due: still direct")
	host._next_link_timers = 0
	for peer: Dictionary in host._peers.values():
		peer["link"]._last_heard = -100000
	host._carry(setup["relay"])
	t.check(host._peers.values().all(func(peer: Dictionary) -> bool: return peer["link"].has_stopped()), "due: back to the relay")
	t.check(host._link_socket._links.is_empty() and host._link_socket._links_by_address.is_empty(),
		"the shared socket holds none of them once they went back")
	t.test("counter-case: a message to the shared socket naming no link's key reaches none, and a stopped link's address reaches no one")
	var outsider := PacketPeerUDP.new()
	outsider.bind(0, "127.0.0.1")
	outsider.set_dest_address("127.0.0.1", shared.udp.get_local_port())
	outsider.put_packet(FlockRelayDirectLink.write_between(FlockRelayDirectLink.KEEP_ALIVE, PackedByteArray(KEY_A), PackedByteArray(KEY_B)))
	_game_heard(setup["game"])
	var senders: Array = []
	for player: Dictionary in players:
		# The end stopped too and let its socket go: its address, sent from again.
		var sender := PacketPeerUDP.new()
		sender.bind(player["end_port"], "127.0.0.1")
		sender.set_dest_address("127.0.0.1", shared.udp.get_local_port())
		sender.put_packet("after going back".to_utf8_buffer())
		senders.append(sender)
	await t.wait(0.1)
	host._carry(setup["relay"])
	t.equal(_game_heard(setup["game"]), [], "nothing reached the game directly")
	t.equal(senders.size(), 3, "sent from each stopped link's address")
	for sender: PacketPeerUDP in senders:
		sender.close()
	outsider.close()
	_close_host(setup)

	t.test("a player the game dropped is forgotten by the shared socket; the others keep their direct paths")
	setup = _host_with_players(3)
	host = setup["host"]
	players = setup["players"]
	t.check(await _carry_until(t, setup, _all_direct.bind(setup), 3.0), "every link direct")
	var dropped_end_port: int = players[0]["end"]._socket.udp.get_local_port()
	host.forget(players[0]["socket_port"])
	host._carry(setup["relay"])
	t.check(not host._link_socket._links_by_address.has(dropped_end_port), "its address is forgotten")
	t.equal(host._link_socket._links.size(), 2, "its key too")
	_game_heard(setup["game"])
	for player: Dictionary in players:
		player["end"].try_send("after".to_utf8_buffer())
	var after: Array = []
	await _carry_until(t, setup, func() -> bool:
		after.append_array(_game_heard(setup["game"]))
		return false, 0.3)
	t.equal(after.map(func(item: Array) -> int: return item[1]), [players[1]["socket_port"], players[2]["socket_port"]],
		"only the two still let in")
	_close_host(setup)

	t.test("the shared socket reads at most a pass's worth of packets, so a flood cannot hold the relay thread")
	var socket := FlockRelayDirectLink.LinkSocket.open(true)
	var flood := await _flood(t, socket.udp)
	socket.hear()
	var left := socket.udp.get_available_packet_count()
	t.check(left >= 300 - FlockRelayDirectLink._MOST_READ_A_PASS and left < 300, "%d left for the next pass, and some read" % left)
	flood.close()
	socket.close()

	t.test("a link that stops forgets only itself on the shared socket: a newer link holding the same key keeps it")
	socket = FlockRelayDirectLink.LinkSocket.open(true)
	var older := FlockRelayDirectLink.start([], PackedStringArray(["127.0.0.1"]), "older", func(_m: PackedByteArray) -> void: pass,
		func(_p: PackedByteArray) -> void: pass, _quick(), socket)
	var newer := FlockRelayDirectLink.start([], PackedStringArray(["127.0.0.1"]), "newer", func(_m: PackedByteArray) -> void: pass,
		func(_p: PackedByteArray) -> void: pass, _quick(), socket)
	socket._links.erase(newer._our_key.hex_encode())
	newer._our_key = older._our_key  # the same key drawn twice, as unlikely as that is
	socket._add_link(newer)
	older.close()
	t.check(socket._links.get(newer._our_key.hex_encode()) == newer, "the newer link still heard")
	newer.close()
	t.check(socket._links.is_empty(), "counter-case: the link holding the key forgets it")
	socket.close()

	t.test("two links on one shared socket each learn where a STUN server sees it, from the answer to their own question")
	var stun := DirectSuite.StunServer.new()
	t.root.add_child(stun)
	var stun_port := stun.open()
	socket = FlockRelayDirectLink.LinkSocket.open(true)
	var offers: Array = [[], []]
	var links: Array = []
	for i in 2:
		links.append(FlockRelayDirectLink.start([{"host": "127.0.0.1", "port": stun_port}], PackedStringArray(),
			"player %d" % i, func(message: PackedByteArray) -> void: offers[i].append(message),
			func(_packet: PackedByteArray) -> void: pass, _quick(), socket))
	var until := Time.get_ticks_msec() + 2000
	while (offers[0].is_empty() or offers[1].is_empty()) and Time.get_ticks_msec() < until:
		socket.hear()
		for link: FlockRelayDirectLink in links:
			link.keep_time(Time.get_ticks_msec())
		await t.process_frame
	for i in 2:
		t.equal(FlockRelayDirectLink.read_offer(offers[i][0]).get("addresses", []) if not offers[i].is_empty() else [],
			["203.0.113.7:50123"], "player %d" % i)
	for link: FlockRelayDirectLink in links:
		link.close()
	socket.close()
	stun.queue_free()


# ── Playing ──────────────────────────────────────────────────────────────────

func _playing_directly(t) -> void:
	t.section("Direct paths: playing")
	var net := NetSuite.new()
	var fake: RelaySuite.FakeRelay = RelaySuite.new()._relay(t)
	var relay_port := fake.udp.get_local_port()
	net._stun = DirectSuite.StunServer.new()
	t.root.add_child(net._stun)
	net._stun.open()
	net._stun.answers_with_sender = true

	t.test("two RelayMode.WHEN_NEEDED ends that came through the relay move their packets to a direct path, both ways")
	# A host that published no public address may be anywhere: the player goes through the relay.
	var both := await net._start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection.erase("public_address")
			return connection)
	var host: Dictionary = both["host"]
	var player: Dictionary = both["player"]
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(player["http"].count(NetSuite.SEAT), 1, "the player came through the relay")
	var host_bridge: FlockRelayBridge = host["held"]._relay._bridge if host["held"]._relay != null else null
	var player_bridge: FlockRelayBridge = player["held"]._relay._bridge if player["held"]._relay != null else null
	t.check(host_bridge != null and player_bridge != null, "both bridges carry")
	if host_bridge != null and player_bridge != null:
		var until := Time.get_ticks_msec() + 5000
		var host_link := func() -> FlockRelayDirectLink:
			return host_bridge._peers.values()[0]["link"] if host_bridge._peers.size() == 1 else null
		while Time.get_ticks_msec() < until and not (player_bridge._link != null and player_bridge._link.is_direct()
				and host_link.call() != null and host_link.call().is_direct()):
			await t.process_frame
		t.check(player_bridge._link != null and player_bridge._link.is_direct(), "the player went direct")
		t.check(host_link.call() != null and host_link.call().is_direct(), "the host went direct")
		var through_relay := [host_bridge.sent_through_the_relay, player_bridge.sent_through_the_relay]
		var id: int = host["joined"][0] if not host["joined"].is_empty() else 0
		for i in 5:
			t.check(await net._passes(t, host["api"], player["api"], id, "to the player %d" % i), "host to player")
			t.check(await net._passes(t, player["api"], host["api"], 1, "to the host %d" % i), "player to host")
		t.equal([host_bridge.sent_through_the_relay, player_bridge.sent_through_the_relay], through_relay,
			"nothing more of the game's went through the relay")
		t.check(player_bridge._link != null and player_bridge._link.sent_directly > 0
			and host_link.call() != null and host_link.call().sent_directly > 0, "it went directly")
	await net._drop(t, player)
	await net._drop(t, host)

	t.test("counter-case: a RelayMode.ALWAYS player never moves: no link on it, and the relay carries every packet")
	both = await net._start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.ALWAYS)
	host = both["host"]
	player = both["player"]
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	player_bridge = player["held"]._relay._bridge if player["held"]._relay != null else null
	await t.wait(1.0)
	t.check(player_bridge != null and player_bridge._link == null, "no link on the player")
	if player_bridge != null and not host["joined"].is_empty():
		var before := player_bridge.sent_through_the_relay
		t.check(await net._passes(t, player["api"], host["api"], 1, "to the host"), "player to host")
		t.check(player_bridge.sent_through_the_relay > before, "through the relay")
	await net._drop(t, player)
	await net._drop(t, host)

	t.test("counter-case: a RelayMode.ALWAYS host never moves either: no link to the player it lets in")
	both = await net._start_both(t, relay_port, FlockMultiplayerSession.RelayMode.ALWAYS, FlockMultiplayerSession.RelayMode.WHEN_NEEDED)
	host = both["host"]
	player = both["player"]
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	host_bridge = host["held"]._relay._bridge if host["held"]._relay != null else null
	await t.wait(1.0)
	t.check(host_bridge != null and host_bridge._peers.size() == 1 and host_bridge._peers.values()[0]["link"] == null,
		"no link on the host")
	await net._drop(t, player)
	await net._drop(t, host)

	net._stun.queue_free()
	fake.queue_free()
