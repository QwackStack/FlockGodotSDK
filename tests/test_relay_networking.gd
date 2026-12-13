extends RefCounted

## G38 — Godot's networking through Flock's relay: [FlockRelayBridge] stands
## sockets on this device in front of the game's [ENetMultiplayerPeer] and
## carries their packets through a [FlockRelayConnection];
## [member FlockMultiplayerSession.relay_mode] says when
## [method FlockMultiplayerSession.start_multiplayer] goes through it.
##
## The relay is the relay client suite's [code]FakeRelay[/code] on the loopback,
## which gives every address one IP (127.0.0.1) as a relay serving one address
## per device does. Godot's networking is real: a host and a player in this one
## process, each on a MultiplayerAPI of its own. The seat route's answer is the
## session, as the host's publish answers (read off the backend's route, 2026-12-10).

const RelaySuite := preload("res://tests/test_relay_client.gd")
const DirectSuite := preload("res://tests/test_direct_connect.gd")
const JoinSuite := preload("res://tests/test_join_verification.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")

const HOST := SessionSuite.HOST
const FRIEND := SessionSuite.FRIEND
const CREDENTIALS := "/relay-credentials"
const SEAT := "/participants/me/connection-info"
const PUBLISH := DirectSuite.PUBLISH
const VERIFY := JoinSuite.VERIFY
const MINT_TOKEN := JoinSuite.MINT


## Stands in for a relay connection: records what the bridge sends.
class RecordingConnection extends FlockRelayConnection:
	var sent: Array = []
	var let_go: Array = []

	func _send_to_peer(address: String, port: int, payload: PackedByteArray) -> void:
		# The links' own messages are bytes, not text: kept as they are.
		sent.append([address, port, payload if FlockRelayDirectLink.is_message(payload) else payload.get_string_from_utf8()])

	func _let_go(address: String, port: int) -> void:
		let_go.append("%s:%d" % [address, port])


## A STUN server answering every player's lookup, while set: the fake relay's own
## answers name no address.
var _stun: DirectSuite.StunServer


func run(t) -> void:
	await _the_players_bridge(t)
	await _the_hosts_bridge(t)
	_what_is_published(t)
	await _choosing_the_way(t)
	await _playing_through_the_relay(t)
	await _keeping_the_relay(t)
	t.test("no relay connection is left running once every test has closed its own")
	t.equal(FlockRelayConnection._running.map(func(connection: FlockRelayConnection) -> String: return connection.way()), [])


static func _packets(socket: PacketPeerUDP) -> Array:
	var got: Array = []
	while socket.get_available_packet_count() > 0:
		got.append(socket.get_packet().get_string_from_utf8())
	return got


# ── The bridge ───────────────────────────────────────────────────────────────

func _the_players_bridge(t) -> void:
	t.section("Relay networking: a player's bridge")
	var bridge := FlockRelayBridge.for_player("192.0.2.10", 40000)
	var relay := RecordingConnection.new()
	var game := PacketPeerUDP.new()
	game.bind(0, "127.0.0.1")
	game.set_dest_address("127.0.0.1", bridge.local_port())
	bridge.set_game_port(game.get_local_port())

	t.test("the game's packets to the bridge go to the host's relay address; counter-case: another program on this device sending first reaches nobody")
	var other := PacketPeerUDP.new()
	other.bind(0, "127.0.0.1")
	other.set_dest_address("127.0.0.1", bridge.local_port())
	other.put_packet("not the game".to_utf8_buffer())
	await t.wait(0.05)
	game.put_packet("hello".to_utf8_buffer())
	await t.wait(0.05)
	bridge._carry(relay)
	t.equal(relay.sent, [["192.0.2.10", 40000, "hello"]])
	other.close()

	t.test("the host's packets reach the game; anyone else's are dropped, even from the host's IP on another port")
	bridge._from_relay("192.0.2.10", 40000, "from the host".to_utf8_buffer())
	bridge._from_relay("192.0.2.66", 40000, "a stranger".to_utf8_buffer())
	bridge._from_relay("192.0.2.10", 40001, "another port".to_utf8_buffer())
	await t.wait(0.05)
	t.equal(_packets(game), ["from the host"])

	t.test("two bridges on one device take two ports, so two copies of the game never collide")
	var second := FlockRelayBridge.for_player("192.0.2.10", 40000)
	t.check(second.local_port() > 0 and second.local_port() != bridge.local_port(),
		"%d and %d" % [bridge.local_port(), second.local_port()])
	second._close()
	bridge._close()
	game.close()


func _the_hosts_bridge(t) -> void:
	t.section("Relay networking: a host's bridge")
	var game := PacketPeerUDP.new()
	game.bind(0, "127.0.0.1")
	var game_port := game.get_local_port()
	var bridge := FlockRelayBridge.for_host(game_port)
	var relay := RecordingConnection.new()

	t.test("each relayed player reaches the game from a socket of its own, and the game's answer goes back to that player alone")
	bridge._from_relay("192.0.2.1", 5001, "one".to_utf8_buffer())
	bridge._from_relay("192.0.2.2", 5002, "two".to_utf8_buffer())
	await t.wait(0.05)
	var from := {}
	while game.get_available_packet_count() > 0:
		var text := game.get_packet().get_string_from_utf8()
		from[text] = game.get_packet_port()
	t.equal(from.keys(), ["one", "two"])
	t.check(from.get("one", 0) != from.get("two", 0), "two sockets")
	game.set_dest_address("127.0.0.1", from.get("two", 0))
	game.put_packet("to two".to_utf8_buffer())
	await t.wait(0.05)
	bridge._carry(relay)
	t.equal(relay.sent, [["192.0.2.2", 5002, "to two"]])

	t.test("counter-case: a packet to a player's socket from anything but the game's port is dropped")
	relay.sent.clear()
	var other := PacketPeerUDP.new()
	other.bind(0, "127.0.0.1")
	other.set_dest_address("127.0.0.1", from.get("one", 0))
	other.put_packet("not the game".to_utf8_buffer())
	await t.wait(0.05)
	bridge._carry(relay)
	t.equal(relay.sent, [])
	other.close()

	t.test("the bridge holds %d relayed players at most: one more gets no socket" % FlockRelayBridge.MOST_RELAYED_PLAYERS)
	for i in FlockRelayBridge.MOST_RELAYED_PLAYERS - 2:
		bridge._from_relay("198.51.100.%d" % (i + 1), 6000, "x".to_utf8_buffer())
	t.equal(bridge._relayed_players(), FlockRelayBridge.MOST_RELAYED_PLAYERS)
	await t.wait(0.05)
	_packets(game)
	bridge._from_relay("203.0.113.99", 7000, "one too many".to_utf8_buffer())
	await t.wait(0.05)
	t.equal(bridge._relayed_players(), FlockRelayBridge.MOST_RELAYED_PLAYERS)
	t.equal(_packets(game), [], "nothing from the extra player reached the game")

	t.test("once full, a relayed player the game never let in gives its place up after %s s" % FlockRelayBridge.NEVER_LET_IN_SECONDS)
	var aged: Dictionary = bridge._peers["198.51.100.1:6000"]
	aged["first_heard_milliseconds"] -= int(FlockRelayBridge.NEVER_LET_IN_SECONDS * 1000) + 1
	bridge._from_relay("203.0.113.99", 7000, "a place now".to_utf8_buffer())
	await t.wait(0.05)
	t.equal(_packets(game), ["a place now"])
	t.check(not bridge._peers.has("198.51.100.1:6000"), "the stale one is gone")
	t.equal(relay.let_go, ["198.51.100.1:6000"], "and the relay stops keeping a channel to it")

	t.test("counter-case: a player the game let in keeps its place however long ago it was first heard")
	bridge.let_in(from.get("one", 0))
	bridge._carry(relay)
	(bridge._peers["192.0.2.1:5001"] as Dictionary)["first_heard_milliseconds"] -= 999999
	bridge._from_relay("203.0.113.100", 7000, "no place".to_utf8_buffer())
	await t.wait(0.05)
	t.check(bridge._peers.has("192.0.2.1:5001"), "the let-in player stays")
	t.equal(_packets(game), [], "and the newcomer got nothing")

	t.test("a player the game dropped gives its socket back, and is heard afresh after")
	bridge.forget(from.get("two", 0))
	bridge._carry(relay)
	t.check(not bridge._peers.has("192.0.2.2:5002"), "forgotten")
	t.equal(relay.let_go, ["198.51.100.1:6000", "192.0.2.2:5002"], "its channel let go")
	t.equal(bridge._relayed_players(), FlockRelayBridge.MOST_RELAYED_PLAYERS - 1)
	bridge._close()
	t.equal(bridge._relayed_players(), 0, "closing gives every socket back")
	game.close()

	t.test("a channel let go stops being kept, and its number is used again only once the relay has forgotten it")
	var connection := FlockRelayConnection.new()
	connection._channels["192.0.2.5:4000"] = {"number": FlockRelayWire.FIRST_CHANNEL, "address": "192.0.2.5", "port": 4000}
	connection._channel_peers[FlockRelayWire.FIRST_CHANNEL] = "192.0.2.5:4000"
	connection._next_channel = FlockRelayWire.FIRST_CHANNEL + 1
	connection._let_go("192.0.2.5", 4000)
	t.check(connection._channels.is_empty(), "no longer kept")
	t.equal(connection._channel_number("192.0.2.6:4000"), FlockRelayWire.FIRST_CHANNEL + 1, "counter-case: a fresh number meanwhile")
	connection._channels_let_go[0][1] = 0
	t.equal(connection._channel_number("192.0.2.6:4001"), FlockRelayWire.FIRST_CHANNEL, "the number let go, once its time has passed")
	connection._next_channel = FlockRelayWire.LAST_CHANNEL + 1
	t.equal(connection._channel_number("192.0.2.6:4002"), -1, "none once every number is taken")

	t.test("a peer let go and heard again takes its own number back at once: the relay may still bind it to that peer")
	connection = FlockRelayConnection.new()
	connection._channels["192.0.2.5:4000"] = {"number": FlockRelayWire.FIRST_CHANNEL, "address": "192.0.2.5", "port": 4000}
	connection._next_channel = FlockRelayWire.FIRST_CHANNEL + 1
	connection._let_go("192.0.2.5", 4000)
	t.equal(connection._channel_number("192.0.2.5:4000"), FlockRelayWire.FIRST_CHANNEL)
	t.equal(connection._channels_let_go, [], "no longer waiting to be reused")

	t.test("a peer let go is still heard on its channel until the number is used again, as the relay may keep it bound ten minutes")
	connection = FlockRelayConnection.new()
	connection._channels["192.0.2.5:4000"] = {"number": FlockRelayWire.FIRST_CHANNEL, "address": "192.0.2.5", "port": 4000}
	connection._channel_peers[FlockRelayWire.FIRST_CHANNEL] = "192.0.2.5:4000"
	connection._let_go("192.0.2.5", 4000)
	connection._handle(FlockRelayWire.channel_frame(FlockRelayWire.FIRST_CHANNEL, "back".to_utf8_buffer(), false))
	connection._handle(FlockRelayWire.channel_frame(FlockRelayWire.FIRST_CHANNEL + 1, "nobody's".to_utf8_buffer(), false))
	t.equal(connection.take_arrivals().map(func(arrival: Array) -> String:
		return "%s:%d %s" % [arrival[0], arrival[1], arrival[2].get_string_from_utf8()]),
		["192.0.2.5:4000 back"], "counter-case: a number never bound is dropped")

	t.test("an opening no seat and no live channel uses any more is not renewed; counter-case: the seats' and a channel's are")
	connection = FlockRelayConnection.new()
	connection.timing = FlockRelayConnection.Timing.new()
	connection.allow_only(["192.0.2.1", "192.0.2.2"] as Array[String])
	connection._send_what_was_handed_over()
	connection.allow_only(["192.0.2.1"] as Array[String])  # the second seat's player left
	connection._send_what_was_handed_over()
	connection._send_to_peer("192.0.2.3", 4000, "x".to_utf8_buffer())  # a channel to an address no seat names
	connection._keep_up(Time.get_ticks_msec())
	t.equal(str(connection._openings), str(["192.0.2.1", "192.0.2.3"]))
	connection._asks.clear()  # as the thread does at its end: each ask's answer holds the connection

	t.test("a peer the relay cannot carry (IPv6) is refused without using up a channel number")
	connection = FlockRelayConnection.new()
	for i in 3:
		connection._send_to_peer("2001:db8::1", 4000, "x".to_utf8_buffer())
	t.equal(connection._next_channel, FlockRelayWire.FIRST_CHANNEL)
	t.check(connection.refusal_of("2001:db8::1") != null, "refused, saying why")


# ── What is published and read ───────────────────────────────────────────────

func _what_is_published(t) -> void:
	t.section("Relay networking: what is published")
	var relay := RecordingConnection.new()
	relay.login = {"host": "turn.example.com", "port": 3478}
	relay._relayed_address = "203.0.113.5"
	relay._relayed_port = 50000

	t.test("a host publishes its relay address and server beside its direct addresses, as mode relay")
	t.equal(FlockRelayPlay.host_values({"mode": "direct", "address": "198.51.100.7", "port": 7777}, relay),
		{"mode": "relay", "address": "198.51.100.7", "port": 7777, "relay_address": "203.0.113.5:50000",
		"relay_server": "turn.example.com:3478"})
	t.equal(FlockRelayPlay.host_values({}, relay), {"mode": "relay", "relay_address": "203.0.113.5:50000",
		"relay_server": "turn.example.com:3478"}, "a host through the relay alone publishes nothing else")

	t.test("a player publishes its own relay address on its seat")
	t.equal(FlockRelayPlay.seat_values(relay), {"mode": "relay", "relay_address": "203.0.113.5:50000"})

	t.test("the host's relay address is read off a relay connection only, as an IPv4 address and a port")
	t.equal(FlockRelayPlay.host_relay_address({"mode": "relay", "relay_address": "203.0.113.5:50000"}),
		{"address": "203.0.113.5", "port": 50000})
	for bad in [{"mode": "direct", "relay_address": "203.0.113.5:50000"}, {"mode": "relay"},
			{"mode": "relay", "relay_address": "203.0.113.5"}, {"mode": "relay", "relay_address": "203.0.113.5:0"},
			{"mode": "relay", "relay_address": "203.0.113.5:70000"}, {"mode": "relay", "relay_address": "[2001:db8::1]:5000"},
			{"mode": "relay", "relay_address": 5}, {"mode": "relay", "relay_address": "relay.example.com:5000"}]:
		t.equal(FlockRelayPlay.host_relay_address(bad), {}, str(bad))

	t.test("a seat's published relay address is kept as its IP; a seat without one, or a bad one, keeps none")
	t.equal(FlockMultiplayerSessionPlayer.from_dict({"player_id": "p", "connection_info": {"mode": "relay",
		"relay_address": "203.0.113.8:4000"}})._relay_address, "203.0.113.8")
	t.equal(FlockMultiplayerSessionPlayer.from_dict({"player_id": "p"})._relay_address, "")
	t.equal(FlockMultiplayerSessionPlayer.from_dict({"player_id": "p", "connection_info": {"mode": "relay",
		"relay_address": "not an address"}})._relay_address, "")
	t.equal(FlockMultiplayerSessionPlayer.from_dict({"player_id": "p", "connection_info": {"mode": "relay",
		"relay_address": "203.0.113.8:99999"}})._relay_address, "", "a port out of range")


# ── Starting through the relay ───────────────────────────────────────────────

## Flock's answer listing the fake relay on [param port] as a TURN server (and a STUN one).
static func _credentials(port: int) -> Dictionary:
	return {"text": PartySuite._enveloped(JSON.stringify({"ttl": 600, "relay_paused": false, "ice_servers": [
		{"urls": ["stun:127.0.0.1:%d" % port], "username": null, "credential": null},
		{"urls": ["turn:127.0.0.1:%d?transport=udp" % port], "username": RelaySuite.USER, "credential": RelaySuite.PASSWORD}]}))}


## Flock's answer listing STUN alone: the relay is off for the game.
static func _no_relay(port: int) -> Dictionary:
	return {"text": DirectSuite._stun_answer(["stun:127.0.0.1:%d" % port])}


func _prepare(kit: Dictionary, credentials: Dictionary) -> void:
	var provider: FlockMultiplayerProvider = kit["provider"]
	provider._relay_timing = RelaySuite._quick()
	kit["http"].routes[CREDENTIALS] = [credentials]


## A host holding the session through [code]JoinSuite[/code], verifying [param verify],
## with Flock listing [param credentials].
func _host(t, credentials: Dictionary, choice: FlockMultiplayerSession.RelayMode, verify: Array = [], name: String = "relay_host") -> Dictionary:
	var kit: Dictionary = await JoinSuite.new()._holding(t, HOST)
	kit["http"].routes.erase(MINT_TOKEN)
	kit["http"].routes[VERIFY] = verify if not verify.is_empty() else [{"text": JoinSuite._verified(FRIEND)}]
	_prepare(kit, credentials)
	kit["held"].relay_mode = choice
	kit["api"] = DirectSuite.new()._api(t, name)
	kit["name"] = name
	kit["port"] = DirectSuite._free_port()
	return kit


## A player holding the session with [param connection] published.
func _player(t, credentials: Dictionary, choice: FlockMultiplayerSession.RelayMode, connection: Dictionary, name: String = "relay_player") -> Dictionary:
	var kit: Dictionary = await JoinSuite.new()._holding(t, FRIEND, connection)
	kit["http"].routes.erase(PUBLISH)
	# Before the host's publish route, which its path contains.
	var routes: Dictionary = {SEAT: [{"text": DirectSuite._session([HOST, FRIEND], HOST, connection, 1)}]}
	routes.merge(kit["http"].routes)
	kit["http"].routes = routes
	_prepare(kit, credentials)
	kit["held"].relay_mode = choice
	kit["api"] = DirectSuite.new()._api(t, name)
	kit["name"] = name
	return kit


func _drop(t, kit: Dictionary) -> void:
	var held: FlockMultiplayerSession = kit["held"]
	if held._relay != null:
		var relay := held._relay
		relay.close()
		await RelaySuite.new()._ended(t, relay)
	JoinSuite.new()._drop(t, kit)


static func _published(kit: Dictionary) -> Dictionary:
	var body: Variant = JSON.parse_string(kit["http"].bodies.get(PUBLISH, "null"))
	return body["connection_info"] if body is Dictionary else {}


func _choosing_the_way(t) -> void:
	t.section("Relay networking: choosing the way")
	var fake: RelaySuite.FakeRelay = RelaySuite.new()._relay(t)
	var relay_port := fake.udp.get_local_port()

	t.test("a relay that stopped as soon as it opened is told lost, with a fix, not handed on")
	var stopped := RecordingConnection.new()
	stopped.login = {"host": "127.0.0.1", "port": relay_port, "way": FlockRelayWire.WAY_UDP}
	stopped._state = FlockRelayConnection._CLOSED
	var opened: FlockResult = await FlockMultiplayerProvider._relay_opened(FlockRequest._completed_with(FlockResult.success(stopped)))
	t.equal(opened.error_code(), FlockError.RELAY_LOST)
	t.check(not opened.error.fix.is_empty(), "with a fix")

	t.test("a relay_mode that is none of RelayMode's values is refused before anything starts")
	var host := await _host(t, _credentials(relay_port), 7 as FlockMultiplayerSession.RelayMode)
	var result: FlockResult = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.equal(result.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(result.error.fix.contains("RelayMode.WHEN_NEEDED"), result.error.fix)
	t.equal(host["http"].count(CREDENTIALS), 0, "nothing asked of Flock")
	await _drop(t, host)

	t.test("a host with the relay off in the dashboard hosts directly, as RelayMode.WHEN_NEEDED says, publishing mode direct")
	host = await _host(t, _no_relay(relay_port), FlockMultiplayerSession.RelayMode.WHEN_NEEDED)
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(_published(host).get("mode"), "direct")
	t.check(host["held"]._relay == null, "no relay held")
	await _drop(t, host)

	t.test("counter-case: a RelayMode.ALWAYS host with the relay off fails with relay_not_offered, and frees its port")
	host = await _host(t, _no_relay(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.equal(host["http"].count(PUBLISH), 0, "nothing published")
	var again := ENetMultiplayerPeer.new()
	t.equal(again.create_server(host["port"]), OK, "the port is free again")
	again.close()
	await _drop(t, host)

	t.test("a start cancelled while its relay opens lets the port go at once: started again on it, it listens")
	host = await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
	(host["provider"]._relay_timing as FlockRelayConnection.Timing).socket_round_seconds = 3.0  # the relay's first contact waits unanswered
	fake.silent = true
	var cancelled: FlockRequest = host["held"].start_multiplayer(host["port"], host["api"])
	await t.wait(0.3)
	cancelled.cancel()
	await t.wait(0.2)
	fake.silent = false
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 8.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	await _drop(t, host)

	t.test("a host whose public address is unknown is told who can join: nobody from other networks with RelayMode.NEVER, else through the relay alone")
	var never := FlockMultiplayerProvider._public_address_unknown_warning("no STUN server answered", FlockMultiplayerSession.RelayMode.NEVER)
	var when_needed := FlockMultiplayerProvider._public_address_unknown_warning("no STUN server answered", FlockMultiplayerSession.RelayMode.WHEN_NEEDED)
	t.check(never.contains("only players on its own network") and never.contains("Set relay_mode to RelayMode.WHEN_NEEDED")
		and not never.contains("join only through"), never)
	t.check(when_needed.contains("join only through Flock's relay") and when_needed.contains("switched off"), when_needed)

	t.test("a RelayMode.NEVER host asks Flock for no relay and publishes mode direct")
	host = await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.NEVER)
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(_published(host).get("mode"), "direct")
	t.equal(host["http"].count(CREDENTIALS), 0)
	await _drop(t, host)

	t.test("a RelayMode.ALWAYS host publishes its relay address alone, and listens on this device only")
	host = await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	var published := _published(host)
	t.equal(published.keys(), ["mode", "relay_address", "relay_server"], str(published))
	t.equal(published.get("relay_server"), "127.0.0.1:%d" % relay_port)
	var lan := FlockDirectAddresses.lan_addresses(IP.get_local_addresses())
	if not lan.is_empty():
		# A socket on the LAN address cannot reach a server bound to 127.0.0.1: ENet sees nothing.
		var probe := ENetMultiplayerPeer.new()
		probe.create_client(lan[0], host["port"])
		var connected := [false]
		host["api"].peer_authenticating.connect(func(_id: int) -> void: connected[0] = true)
		var client_api := DirectSuite.new()._api(t, "relay_lan_probe")
		client_api.multiplayer_peer = probe
		await t.wait(1.0)
		t.check(not connected[0], "nothing reached the host on its LAN address %s" % lan[0])
		DirectSuite.new()._drop_api(t, client_api, "relay_lan_probe")
	await _drop(t, host)

	t.test("counter-case: a RelayMode.ALWAYS player against a host that published no relay address fails with relay_not_offered")
	var player := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS,
		{"mode": "direct", "address": "127.0.0.1", "port": 7777})
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.check(result.error.fix.contains("RelayMode.WHEN_NEEDED"), result.error.fix)
	t.equal(player["http"].count(CREDENTIALS), 0, "no relay opened")
	await _drop(t, player)

	t.test("counter-case: a RelayMode.NEVER player against a host through the relay alone fails with could_not_connect")
	player = await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.NEVER,
		{"mode": "relay", "relay_address": "127.0.0.1:50000", "relay_server": "127.0.0.1:%d" % relay_port})
	result = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 5.0)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("RelayMode.NEVER") and result.error.fix.contains("RelayMode.WHEN_NEEDED"), result.error.describe())
	t.equal(player["http"].count(CREDENTIALS), 0, "no relay opened")
	await _drop(t, player)
	fake.queue_free()


## Starts a host with [param choice] and a player with [param player_choice]
## against it, the player seeing the host's published connection (with
## [param edit] applied). Holds "host", "player", "result".
func _start_both(t, relay_port: int, choice: FlockMultiplayerSession.RelayMode, player_choice: FlockMultiplayerSession.RelayMode, verify: Array = [],
		edit: Callable = Callable(), connect_timeout_milliseconds: int = 500, approve: Callable = Callable()) -> Dictionary:
	var host := await _host(t, _credentials(relay_port), choice, verify)
	if approve.is_valid():
		host["held"].approve_joining_player = approve
		host["provider"]._join_hold_seconds = 8.0
	var started: FlockResult = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(started.ok, started.error.describe() if not started.ok else "")
	var connection := _published(host)
	if edit.is_valid():
		connection = edit.call(connection)
	var player := await _player(t, _credentials(relay_port), player_choice, connection)
	player["provider"]._connect_timeout_milliseconds = connect_timeout_milliseconds
	if approve.is_valid():
		player["provider"]._join_hold_seconds = 8.0
	if _stun != null:
		player["provider"]._stun_servers = [{"host": "127.0.0.1", "port": _stun.udp.get_local_port()}]
	var joined := []
	host["api"].peer_connected.connect(func(id: int) -> void: joined.append(id))
	host["joined"] = joined
	var result: FlockResult = await t.await_request(player["held"].start_multiplayer(7777, player["api"]), 10.0)
	return {"host": host, "player": player, "result": result}


## Sends [param text] from [param from] and waits for it at [param to].
func _passes(t, from: SceneMultiplayer, to: SceneMultiplayer, peer: int, text: String) -> bool:
	var got := []
	var on_packet := func(_id: int, packet: PackedByteArray) -> void: got.append(packet.get_string_from_utf8())
	to.peer_packet.connect(on_packet)
	from.send_bytes(text.to_utf8_buffer(), peer)
	var until := Time.get_ticks_msec() + 2000
	while got.is_empty() and Time.get_ticks_msec() < until:
		await t.process_frame
	to.peer_packet.disconnect(on_packet)
	return got == [text]


func _playing_through_the_relay(t) -> void:
	t.section("Relay networking: playing through the relay")
	var fake: RelaySuite.FakeRelay = RelaySuite.new()._relay(t)
	var relay_port := fake.udp.get_local_port()

	t.test("a RelayMode.ALWAYS player reaches a RelayMode.WHEN_NEEDED host through the relay, is let in after its token, and packets pass both ways")
	var both := await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.ALWAYS)
	var host: Dictionary = both["host"]
	var player: Dictionary = both["player"]
	var result: FlockResult = both["result"]
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(_published(host).get("mode"), "relay")
	t.check(_published(host).has("address") and _published(host).has("relay_address"), "direct addresses beside the relay's")
	t.equal(JSON.parse_string(player["http"].bodies.get(SEAT, "{}")).get("connection_info", {}).keys(), ["mode", "relay_address"],
		"the player published its relay address on its seat")
	t.equal(host["http"].count(VERIFY), 1, "the host verified the player's token first")
	# The player's start completes on its own side; the host's peer_connected can come some frames later on a busy machine.
	var seen_by := Time.get_ticks_msec() + 2000
	while host["joined"].is_empty() and Time.get_ticks_msec() < seen_by:
		await t.process_frame
	await t.settle()
	t.equal(host["joined"].size(), 1, "the host's game saw one player")
	if result.ok and host["joined"].size() == 1:
		var id: int = host["joined"][0]
		t.equal(host["held"].player_id_of_peer(id), FRIEND, "the relayed peer is the Flock player")
		t.check(await _passes(t, host["api"], player["api"], id, "to the player"), "host to player")
		t.check(await _passes(t, player["api"], host["api"], 1, "to the host"), "player to host")
	t.check(player["held"]._relay != null and host["held"]._relay != null, "each holds its relay while it plays")
	await _drop(t, player)
	await _drop(t, host)

	t.test("a start replaced while it publishes its seat (hosting moved, the game started again) sends that relay address no more")
	var mover := await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, [], "relay_host_moving")
	var hosted: FlockResult = await t.await_request(mover["held"].start_multiplayer(mover["port"], mover["api"]), 5.0)
	t.check(hosted.ok, hosted.error.describe() if not hosted.ok else "")
	var seating := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(mover), "relay_player_moving")
	seating["http"].retry_base_delay_seconds = 0.05
	seating["http"].retry_use_jitter = false
	seating["http"].routes[SEAT] = [PartySuite._refusal(503, "", "Busy").merged({"held": true}),
		{"text": DirectSuite._session([HOST, FRIEND], HOST, _published(mover), 1)}]
	var earlier: FlockRequest = seating["held"].start_multiplayer(7777, seating["api"], 5.0)
	while seating["http"].held.is_empty():
		await t.process_frame
	seating["held"]._take(JSON.parse_string(DirectSuite._session([HOST, FRIEND], HOST, {}, 1, 2))["result"])
	var later: FlockRequest = seating["held"].start_multiplayer(7777, seating["api"], 5.0)
	t.equal((await t.await_request(earlier, 1.0)).error_code(), FlockError.COULD_NOT_CONNECT)
	seating["http"].release()
	var settle_until := Time.get_ticks_msec() + 600
	while Time.get_ticks_msec() < settle_until:
		await t.process_frame
	t.equal(seating["http"].count(SEAT), 1, "the replaced start's seat publish was not sent again")
	later.cancel()
	await t.await_request(later)
	await _drop(t, seating)

	t.test("a start replaced while its relay logins are read stops its relay opening: the relay is asked for no address for it")
	var opener := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(mover), "relay_player_opening")
	opener["http"].routes[CREDENTIALS] = [_credentials(relay_port).merged({"held": true})]
	var allocations_before: int = fake.received.get(FlockRelayWire.ALLOCATE, 0)
	var opening_start: FlockRequest = opener["held"].start_multiplayer(7777, opener["api"], 5.0)
	while opener["http"].held.is_empty():
		await t.process_frame
	opener["held"]._take(JSON.parse_string(DirectSuite._session([HOST, FRIEND], HOST, {}, 1, 2))["result"])
	var opening_restart: FlockRequest = opener["held"].start_multiplayer(7777, opener["api"], 5.0)
	t.equal((await t.await_request(opening_start, 1.0)).error_code(), FlockError.COULD_NOT_CONNECT)
	opener["http"].release()
	settle_until = Time.get_ticks_msec() + 600
	while Time.get_ticks_msec() < settle_until:
		await t.process_frame
	t.equal(fake.received.get(FlockRelayWire.ALLOCATE, 0), allocations_before, "the replaced start opened no relay address")
	opening_restart.cancel()
	await t.await_request(opening_restart)
	await _drop(t, opener)
	await _drop(t, mover)

	t.test("counter-case: a player the host's Flock check refuses through the relay is told join_refused, and the game never sees it")
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.ALWAYS,
		[JoinSuite._refused(422, "multiplayer.invalid_join_token", "Join token is invalid or expired")])
	t.equal(both["result"].error_code(), FlockError.JOIN_REFUSED)
	t.equal(both["host"]["joined"], [], "the host's game saw nobody")
	t.check(both["player"]["held"]._relay == null, "the refused player's relay is given back")
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	t.test("a RelayMode.WHEN_NEEDED player off the host's network goes through the relay, though the host published a public address")
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection["address"] = "127.0.0.1"
			connection["public_address"] = "127.0.0.1"
			connection.erase("lan_address")
			connection.erase("lan_addresses")
			return connection)
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(both["player"]["http"].count(SEAT), 1, "it went through the relay")
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	_stun = DirectSuite.StunServer.new()
	t.root.add_child(_stun)
	_stun.open()
	t.test("a RelayMode.WHEN_NEEDED player on the host's network (the same public address) connects to its LAN address, opening no relay")
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection["public_address"] = _stun.public_address
			connection["lan_addresses"] = ["127.0.0.1"]
			return connection)
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(both["player"]["http"].count(SEAT), 0, "no seat published")
	t.check(both["player"]["held"]._relay == null, "no relay held")
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	t.test("a LAN address that does not answer is tried for %s s, then the relay" % FlockRelayPlay.LAN_TRY_SECONDS)
	var began := Time.get_ticks_msec()
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection["public_address"] = _stun.public_address
			connection["lan_addresses"] = ["127.0.0.1"]
			connection["port"] = DirectSuite._free_port()  # nothing listens there
			return connection, 0)  # ENet's own timeout is far longer: the LAN try ends by its own
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(both["player"]["http"].count(SEAT), 1, "it went through the relay after the LAN")
	t.check(Time.get_ticks_msec() - began < 9000, "in %d ms" % (Time.get_ticks_msec() - began))
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	t.test("counter-case: a host that answers on the LAN but takes longer than %s s to let the player in keeps it on the LAN" % FlockRelayPlay.LAN_TRY_SECONDS)
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection["public_address"] = _stun.public_address
			connection["lan_addresses"] = ["127.0.0.1"]
			return connection, 500, func(_peer_id: int, _player_id: String) -> Variant:
				await t.wait(FlockRelayPlay.LAN_TRY_SECONDS + 1.0)
				return true)
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(both["player"]["http"].count(SEAT), 0, "no relay tried")
	t.equal(both["host"]["joined"].size(), 1, "the host's game saw one player")
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	t.test("a host that published no public address may be on any network: a player goes through the relay, not to its LAN address")
	both = await _start_both(t, relay_port, FlockMultiplayerSession.RelayMode.WHEN_NEEDED, FlockMultiplayerSession.RelayMode.WHEN_NEEDED,
		[], func(connection: Dictionary) -> Dictionary:
			connection.erase("public_address")
			connection["lan_addresses"] = ["127.0.0.1"]
			return connection)
	t.check(both["result"].ok, both["result"].error.describe() if not both["result"].ok else "")
	t.equal(both["player"]["http"].count(SEAT), 1, "it went through the relay")
	await _drop(t, both["player"])
	await _drop(t, both["host"])

	_stun.queue_free()
	_stun = null

	# One provider's shut-down closes every relay in the process, as a game's own does: the host's tests go first.
	var host_only := await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.WHEN_NEEDED)
	result = await t.await_request(host_only["held"].start_multiplayer(host_only["port"], host_only["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")

	t.test("the host lets each seat's published relay address in through its relay")
	var held: FlockMultiplayerSession = host_only["held"]
	var answer: Dictionary = JSON.parse_string(DirectSuite._session([HOST, FRIEND], HOST, _published(host_only), 3))["result"]
	answer["participants"][1]["connection_info"] = {"mode": "relay", "relay_address": "192.0.2.77:4000"}
	held._take(answer)
	await t.wait(0.3)
	var opened_to := []
	for client: Dictionary in fake.clients.values():
		opened_to.append_array(client["openings"])
	t.check("192.0.2.77" in opened_to, str(opened_to))

	t.test("a RelayMode.WHEN_NEEDED player whose own relay cannot open connects to the host's public address instead")
	var direct_too := _published(host_only)
	direct_too["address"] = "127.0.0.1"
	direct_too["port"] = host_only["port"]
	direct_too.erase("lan_address")
	direct_too.erase("lan_addresses")
	var fallback := await _player(t, _no_relay(relay_port), FlockMultiplayerSession.RelayMode.WHEN_NEEDED, direct_too)
	result = await t.await_request(fallback["held"].start_multiplayer(7777, fallback["api"]), 10.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(fallback["http"].count(CREDENTIALS) >= 1 and fallback["http"].count(SEAT) == 0, true, "the relay was asked for, then the host reached directly")
	await _drop(t, fallback)

	t.test("counter-case: when the public address does not answer either, the failure is the relay's, with its fix, naming that address")
	var nobody := direct_too.duplicate()
	nobody["port"] = DirectSuite._free_port()
	fallback = await _player(t, _no_relay(relay_port), FlockMultiplayerSession.RelayMode.WHEN_NEEDED, nobody)
	fallback["provider"]._connect_give_up_milliseconds = 1500
	result = await t.await_request(fallback["held"].start_multiplayer(7777, fallback["api"]), 10.0)
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.check(result.error.message.contains("127.0.0.1:%d did not answer either" % nobody["port"]) and not result.error.fix.is_empty(),
		result.error.describe())
	await _drop(t, fallback)

	t.test("counter-case: a RelayMode.ALWAYS player whose relay cannot open never tries the public address")
	fallback = await _player(t, _no_relay(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, direct_too)
	result = await t.await_request(fallback["held"].start_multiplayer(7777, fallback["api"]), 10.0)
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.check(not result.error.message.contains("did not answer"), result.error.message)
	await _drop(t, fallback)

	t.test("a player opens its relay address on the host's relay server only: Flock listing none there is relay_not_offered")
	var elsewhere := _published(host_only)
	elsewhere["relay_server"] = "turn.elsewhere.example:3478"
	var other_server := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, elsewhere)
	result = await t.await_request(other_server["held"].start_multiplayer(7777, other_server["api"]), 5.0)
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.check(result.error.message.contains("turn.elsewhere.example:3478"), result.error.message)
	t.equal(other_server["http"].count(SEAT), 0, "nothing published")
	await _drop(t, other_server)

	t.test("a start that stops after the relay opened but before it plays gives the relay back (the join token refused)")
	var running_before := FlockRelayConnection._running.size()
	var no_token := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(host_only))
	no_token["http"].routes[MINT_TOKEN] = [PartySuite._refusal(403, "multiplayer.kicked", "You were removed from this session")]
	result = await t.await_request(no_token["held"].start_multiplayer(7777, no_token["api"]), 5.0)
	t.equal(result.error_code(), "multiplayer.kicked")
	t.equal(no_token["http"].count(SEAT), 1, "counter-case: the relay had opened and been published")
	await t.wait(0.3)
	t.equal(FlockRelayConnection._running.size(), running_before, "no relay left running")
	await _drop(t, no_token)

	t.test("a relay lost before the host let the player in fails the start as relay_lost at once, not as a host that never answered")
	var lost_kit := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(host_only))
	var stopped_relay := RecordingConnection.new()
	stopped_relay.login = {"host": "127.0.0.1", "port": relay_port, "way": FlockRelayWire.WAY_UDP}
	stopped_relay._state = FlockRelayConnection._CLOSED
	var lost_out := FlockRequest.new()
	var lost_began := Time.get_ticks_msec()
	var lost_held: FlockMultiplayerSession = lost_kit["held"]
	# ENet's own give-up (about 30 s) stays, so only the relay stopping can end the wait within 5 s.
	lost_kit["provider"]._connect_timeout_milliseconds = 0
	var never_answered: bool = await lost_kit["provider"]._connect_and_wait(lost_held, lost_kit["api"], lost_out,
		lost_held.connection, lost_held._host_epoch, "127.0.0.1", DirectSuite._free_port(), 40000, stopped_relay,
		FlockRelayBridge.for_player("127.0.0.1", 1))
	t.check(not never_answered and lost_out.is_done(), "answered")
	t.equal(lost_out.result.error_code() if lost_out.result != null else "", FlockError.RELAY_LOST)
	t.check(Time.get_ticks_msec() - lost_began < 5000, "in %d ms" % (Time.get_ticks_msec() - lost_began))
	await t.settle()
	await _drop(t, lost_kit)

	t.test("a relay told lost while the player joins fails the start alone: the session raises no relay_lost beside it")
	lost_kit = await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(host_only))
	var losing := RecordingConnection.new()
	losing.login = {"host": "127.0.0.1", "port": relay_port, "way": FlockRelayWire.WAY_UDP}
	lost_held = lost_kit["held"]
	var raised := []
	lost_held.relay_lost.connect(func(error: FlockError) -> void: raised.append(error.code))
	lost_out = FlockRequest.new()
	lost_kit["provider"]._connect_and_wait(lost_held, lost_kit["api"], lost_out, lost_held.connection, lost_held._host_epoch,
		"127.0.0.1", DirectSuite._free_port(), 40000, losing, FlockRelayBridge.for_player("127.0.0.1", 1))
	await t.wait(0.3)
	t.check(not lost_out.is_done(), "counter-case: still joining while the relay runs")
	# As the relay's thread does: stopped, then told on the main thread, here before the start's next look.
	losing._state = FlockRelayConnection._CLOSED
	losing.lost.emit(FlockError.make(FlockError.RELAY_LOST, "Flock's relay at a stand-in was lost."))
	var lost_until := Time.get_ticks_msec() + 5000
	while not lost_out.is_done() and Time.get_ticks_msec() < lost_until:
		await t.process_frame
	await t.settle()
	t.equal(lost_out.result.error_code() if lost_out.result != null else "", FlockError.RELAY_LOST)
	t.equal(raised, [], "relay_lost raised beside the start's failure")
	await _drop(t, lost_kit)

	t.test("a seat refused by the server fails the player's start with the server's code, and gives the relay back")
	var refused := await _player(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS, _published(host_only))
	refused["http"].routes[SEAT] = [PartySuite._refusal(422, "validation_error", "Validation failed")]
	result = await t.await_request(refused["held"].start_multiplayer(7777, refused["api"]), 5.0)
	t.equal(result.error_code(), "validation_error")
	t.check(refused["held"]._relay == null, "no relay held")
	await t.wait(0.3)
	t.equal(FlockRelayConnection._running.size(), running_before, "no relay left running")
	await _drop(t, refused)
	await _drop(t, host_only)
	fake.queue_free()


func _keeping_the_relay(t) -> void:
	t.section("Relay networking: how long the relay is kept")
	var fake: RelaySuite.FakeRelay = RelaySuite.new()._relay(t)
	var relay_port := fake.udp.get_local_port()
	var cases := [
		["the session ending", func(kit: Dictionary) -> void: kit["held"]._end("ended")],
		["hosting moving", func(kit: Dictionary) -> void: kit["held"]._host_epoch += 1],
		["the game closing its peer", func(kit: Dictionary) -> void: kit["api"].multiplayer_peer.close()],
		["the game setting another peer", func(kit: Dictionary) -> void: kit["api"].multiplayer_peer = OfflineMultiplayerPeer.new()]]
	for case in cases:
		t.test("%s gives the host's relay address back" % case[0])
		var host := await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
		var result: FlockResult = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
		t.check(result.ok, result.error.describe() if not result.ok else "")
		var relay: FlockRelayConnection = host["held"]._relay
		t.check(relay != null and not relay.has_stopped(), "held while it plays")
		await t.wait(0.2)
		t.check(relay != null and not relay.has_stopped(), "counter-case: still held with nothing happening")
		(case[1] as Callable).call(host)
		await RelaySuite.new()._ended(t, relay)
		t.check(relay == null or relay.has_stopped(), "given back")
		t.check(host["held"]._relay == null, "the session holds no relay")
		await _drop(t, host)

	t.test("a relay that stops answering mid-game raises relay_lost once, with relay_lost's code")
	var host := await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
	var result: FlockResult = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	var lost := []
	host["held"].relay_lost.connect(func(error: FlockError) -> void: lost.append(error.code))
	fake.silent = true
	var until := Time.get_ticks_msec() + 6000
	while lost.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.1)
	await t.settle()
	fake.silent = false
	t.equal(lost, [FlockError.RELAY_LOST])
	t.check(host["held"]._relay == null, "the session holds no relay")
	await _drop(t, host)

	for when in ["Flock is set up again", "the game quits"]:
		t.test("%s while a relay plays: it is let go at once, waiting for no frame" % when)
		host = await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
		result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
		t.check(result.ok, result.error.describe() if not result.ok else "")
		var kept: FlockRelayConnection = host["held"]._relay
		t.equal(FlockRelayPlay._keeping.size(), 1, "counter-case: the relay is kept while it plays")
		if when == "the game quits":
			var client: Node = load("res://addons/flock/core/flock_client.gd").new()
			client._exit_tree()
			client.free()
		else:
			(host["provider"] as FlockMultiplayerProvider)._stop()
		t.equal(FlockRelayPlay._keeping.size(), 0, "nothing is kept")
		t.check(host["held"]._relay == null, "the session holds no relay")
		t.check(kept == null or kept.has_stopped(), "the relay is given back")
		await _drop(t, host)

	t.test("counter-case: a relay given back because the session ended raises no relay_lost")
	host = await _host(t, _credentials(relay_port), FlockMultiplayerSession.RelayMode.ALWAYS)
	result = await t.await_request(host["held"].start_multiplayer(host["port"], host["api"]), 5.0)
	lost.clear()
	host["held"].relay_lost.connect(func(error: FlockError) -> void: lost.append(error.code))
	var relay: FlockRelayConnection = host["held"]._relay
	host["held"]._end("ended")
	if relay != null:
		await RelaySuite.new()._ended(t, relay)
	await t.settle()
	t.equal(lost, [])
	await _drop(t, host)
	fake.queue_free()
