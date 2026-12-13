extends RefCounted

## G34 — connecting players directly: the host publishes how to reach it (its LAN
## addresses and its public address, found through STUN), a player picks the
## address to use, and [method FlockMultiplayerSession.start_multiplayer] starts
## the game's own Godot networking at it.
##
## [b]The answers are the server's own[/b], copied off the running backend on
## 2026-12-08 (`Qwacks/Libraries/Godot/direct-connect/wire/`): publishing answers
## the whole session with `connection_info` and a `connection_epoch` one higher;
## relay credentials without a session list STUN servers alone.
##
## Godot's networking is real here: ENet on this machine's loopback, a host and a
## player in this one process, each on a MultiplayerAPI of its own that the tree
## polls. STUN is real too, against a STUN server this suite runs on the loopback.

const AuthSuite := preload("res://tests/test_auth.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const SessionSuite := preload("res://tests/test_sessions.gd")

const HOST := SessionSuite.HOST
const FRIEND := SessionSuite.FRIEND
const PUBLISH := "/connection-info"
const STUN := "/relay-credentials"
const HEARTBEAT := SessionSuite.HEARTBEAT
const CURRENT := SessionSuite.CURRENT
const BY_ID := SessionSuite.BY_ID

## What this machine's adapters gave on 2026-12-08: a virtual adapter's address first.
const MEASURED_LOCAL := ["fe80:0:0:0:831e:6c26:6ffe:c06b", "172.30.80.1", "0:0:0:0:0:0:0:1", "127.0.0.1",
	"2001:16a2:f7a7:eb00:cc36:58ec:7387:915d", "fe80:0:0:0:2982:3952:a888:788f", "192.168.1.17"]


## A session answer of [param seats] hosted by [param host], carrying [param connection] at [param epoch].
static func _session(seats: Array, host: String, connection: Dictionary = {}, epoch: int = 0,
		host_epoch: int = 1) -> String:
	var answer: Dictionary = JSON.parse_string(SessionSuite._session(seats, host, {"host_epoch": host_epoch}))
	answer["connection_info"] = connection
	answer["connection_epoch"] = epoch
	return PartySuite._enveloped(JSON.stringify(answer))


static func _stun_answer(urls: Array) -> String:
	return PartySuite._enveloped(JSON.stringify({"ttl": 600, "relay_paused": false,
		"ice_servers": [{"urls": urls, "username": null, "credential": null}]}))


## A STUN server on the loopback that answers every binding request with [param public_address].
class StunServer extends Node:
	var udp := PacketPeerUDP.new()
	var public_address := "203.0.113.7"
	var answered := 0
	## How many requests it receives and leaves unanswered first, as a lost packet would be.
	var ignore := 0
	## Answers with the address and port the request came from, as a real STUN server does.
	var answers_with_sender := false

	func open() -> int:
		udp.bind(0, "127.0.0.1")
		return udp.get_local_port()

	func _process(_delta: float) -> void:
		while udp.get_available_packet_count() > 0:
			var request := udp.get_packet()
			if request.size() < 20:
				continue
			if ignore > 0:
				ignore -= 1
				continue
			udp.set_dest_address(udp.get_packet_ip(), udp.get_packet_port())
			udp.put_packet(binding_success(request.slice(8, 20), udp.get_packet_ip() if answers_with_sender else public_address,
				udp.get_packet_port() if answers_with_sender else 50123))
			answered += 1

	func _exit_tree() -> void:
		udp.close()

	## A binding success for [param transaction] naming [param address]:[param port],
	## XOR-mapped, as RFC 5389 writes it.
	static func binding_success(transaction: PackedByteArray, address: String, port: int,
			xor_mapped: bool = true) -> PackedByteArray:
		var parts := address.split(".")
		var answer := PackedByteArray([0x01, 0x01, 0x00, 12, 0x21, 0x12, 0xA4, 0x42]) + transaction
		if xor_mapped:
			var masked_port := port ^ 0x2112
			answer += PackedByteArray([0x00, 0x20, 0x00, 0x08, 0x00, 0x01, masked_port >> 8, masked_port & 0xFF,
				int(parts[0]) ^ 0x21, int(parts[1]) ^ 0x12, int(parts[2]) ^ 0xA4, int(parts[3]) ^ 0x42])
		else:
			answer += PackedByteArray([0x00, 0x01, 0x00, 0x08, 0x00, 0x01, port >> 8, port & 0xFF,
				int(parts[0]), int(parts[1]), int(parts[2]), int(parts[3])])
		return answer



func run(t) -> void:
	_addresses(t)
	_choosing_an_address(t)
	_stun_wire(t)
	await _stun_on_the_loopback(t)
	await _hearing_the_connection(t)
	await _publishing(t)
	await _refusals(t)
	await _hosting(t)
	await _waiting_for_the_host(t)
	await _connecting(t)


func _kit(t, player: String) -> Dictionary:
	var kit: Dictionary = PartySuite.new()._kit(t, player)
	var provider: FlockMultiplayerProvider = kit["provider"]
	provider._local_addresses = func() -> PackedStringArray: return PackedStringArray(MEASURED_LOCAL)
	provider._connect_timeout_milliseconds = 500
	return kit


## A kit holding a session of [param seats] hosted by [param host], seen by [param player].
func _holding(t, player: String, host: String = HOST, connection: Dictionary = {}, epoch: int = 0) -> Dictionary:
	var kit := _kit(t, player)
	var answer := _session([HOST, FRIEND], host, connection, epoch)
	kit["http"].routes = {HEARTBEAT: [{"text": answer}], CURRENT: [{"text": answer}],
		"/join-token": [{"text": PartySuite._enveloped('{"token":"a-join-token","expires_in":60}')}]}
	var result: FlockResult = await t.await_request(kit["provider"].get_my_session())
	await t.settle()
	kit["held"] = result.value
	kit["http"].calls.clear()
	return kit


func _free(kit: Dictionary) -> void:
	if kit["provider"]._multiplayer_session != null:
		kit["provider"]._stop()
	(kit["loop"] as Node).queue_free()
	(kit["http"] as Node).queue_free()
	if kit.has("stun"):
		(kit["stun"] as Node).queue_free()


## A MultiplayerAPI of its own the tree polls, at [param name].
func _api(t, name: String) -> SceneMultiplayer:
	var api := SceneMultiplayer.new()
	t.set_multiplayer(api, NodePath("/root/" + name))
	return api


func _drop_api(t, api: MultiplayerAPI, name: String) -> void:
	if api.multiplayer_peer != null:
		api.multiplayer_peer.close()
	api.multiplayer_peer = null
	# A test's callback that names the API would hold it past the test, and the scripts with it.
	if api is SceneMultiplayer:
		(api as SceneMultiplayer).auth_callback = Callable()
	t.set_multiplayer(null, NodePath("/root/" + name))


## Starts [param held] and answers whether it worked, keeping nothing: this
## function's own stack, request and result included, is gone once it returns.
func _started(t, held: FlockMultiplayerSession, port: int, api: MultiplayerAPI) -> bool:
	# Not t.await_request(): its timeout timer would hold the result, and the peer with it.
	var result: FlockResult = await held.start_multiplayer(port, api).completed
	return result.ok


static func _free_port() -> int:
	return 20000 + randi() % 20000


# ── Addresses ────────────────────────────────────────────────────────────────

func _addresses(t) -> void:
	t.section("Connecting players: this device's addresses")

	t.test("a LAN address list leaves out loopback, link-local and IPv6, and puts 192.168 ahead of a virtual adapter's 172")
	t.equal(FlockDirectAddresses.lan_addresses(PackedStringArray(MEASURED_LOCAL)),
		PackedStringArray(["192.168.1.17", "172.30.80.1"]))
	t.equal(FlockDirectAddresses.lan_addresses(PackedStringArray(["172.17.0.1", "8.8.4.4", "10.0.0.5", "169.254.3.3", "0.0.0.0"])),
		PackedStringArray(["10.0.0.5", "172.17.0.1", "8.8.4.4"]))
	t.equal(FlockDirectAddresses.lan_addresses(PackedStringArray(["172.15.0.1", "172.32.0.1", "172.16.0.1"])),
		PackedStringArray(["172.16.0.1", "172.15.0.1", "172.32.0.1"]), "only 172.16 to 172.31 is ranked as private")

	t.test("an IPv4 address is four numbers from 0 to 255")
	for good in ["1.2.3.4", "255.255.255.255", "0.0.0.0"]:
		t.check(FlockDirectAddresses.is_ipv4(good), good)
	for bad in ["7", "1.2.3", "256.1.1.1", "-1.2.3.4", "a.b.c.d", "1..2.3", "1.2.3.4.5", "", 7, null, "1.2.3.0004", "+1.2.3.4", "1.2.3. 4"]:
		t.check(not FlockDirectAddresses.is_ipv4(bad), str(bad))

	t.test("a direct connection publishes the public address as the address, the LAN ones beside it, and the port")
	t.equal(FlockDirectAddresses.direct_values(PackedStringArray(["192.168.1.17", "172.30.80.1"]), "203.0.113.7", 7777),
		{"mode": "direct", "address": "203.0.113.7", "port": 7777, "lan_address": "192.168.1.17",
			"lan_addresses": ["192.168.1.17", "172.30.80.1"], "public_address": "203.0.113.7"})
	t.test("with no public address, the LAN address is the address; with neither, nothing")
	t.equal(FlockDirectAddresses.direct_values(PackedStringArray(["192.168.1.17"]), "", 7777),
		{"mode": "direct", "address": "192.168.1.17", "port": 7777, "lan_address": "192.168.1.17",
			"lan_addresses": ["192.168.1.17"]})
	t.equal(FlockDirectAddresses.direct_values(PackedStringArray(), "203.0.113.7", 9000),
		{"mode": "direct", "address": "203.0.113.7", "port": 9000, "public_address": "203.0.113.7"})
	t.equal(FlockDirectAddresses.direct_values(PackedStringArray(), "", 7777), {})


func _choosing_an_address(t) -> void:
	t.section("Connecting players: which of the host's addresses a player uses")
	var host := {"mode": "direct", "address": "203.0.113.7", "port": 7777.0, "lan_address": "192.168.1.17",
		"lan_addresses": ["192.168.1.17", "172.30.80.1"], "public_address": "203.0.113.7"}

	t.test("a player sharing the host's public address takes the LAN address nearest its own")
	t.equal(FlockDirectAddresses.choose(host, "203.0.113.7", PackedStringArray(["192.168.1.40"])),
		{"address": "192.168.1.17", "port": 7777, "is_lan": true})
	t.equal(FlockDirectAddresses.choose(host, "203.0.113.7", PackedStringArray(["172.30.90.4"])),
		{"address": "172.30.80.1", "port": 7777, "is_lan": true}, "a player on the virtual adapter's network")
	t.equal(FlockDirectAddresses.choose(host, "203.0.113.7", PackedStringArray()),
		{"address": "192.168.1.17", "port": 7777, "is_lan": true}, "with no address of its own, the host's most likely")

	t.test("a player on another network takes the published address")
	t.equal(FlockDirectAddresses.choose(host, "198.51.100.2", PackedStringArray(["192.168.1.40"])),
		{"address": "203.0.113.7", "port": 7777, "is_lan": false})
	t.equal(FlockDirectAddresses.choose(host, "", PackedStringArray(["192.168.1.40"])),
		{"address": "203.0.113.7", "port": 7777, "is_lan": false}, "its own public address unknown")

	t.test("a host that knew only its LAN address is reached there; one publishing a single lan_address too")
	t.equal(FlockDirectAddresses.choose({"mode": "direct", "address": "192.168.1.17", "port": 7777,
		"lan_address": "192.168.1.17"}, "", PackedStringArray()), {"address": "192.168.1.17", "port": 7777, "is_lan": true})
	t.equal(FlockDirectAddresses.choose({"mode": "direct", "port": 7777, "lan_address": "192.168.1.17",
		"public_address": "203.0.113.7"}, "203.0.113.7", PackedStringArray(["192.168.1.2"])),
		{"address": "192.168.1.17", "port": 7777, "is_lan": true})
	t.equal(FlockDirectAddresses.choose({"mode": "direct", "address": "192.168.1.17", "port": 7777,
		"lan_address": "192.168.1.17", "lan_addresses": ["192.168.1.17", "172.30.80.1"]}, "",
		PackedStringArray(["172.30.90.4"])), {"address": "172.30.80.1", "port": 7777, "is_lan": true},
		"a host with no public address is reached at its LAN address nearest the player's")
	t.check(not FlockDirectAddresses.needs_public_address({"address": "192.168.1.17", "port": 7777,
		"lan_address": "192.168.1.17"}), "no public address published: nothing to compare")
	t.check(FlockDirectAddresses.needs_public_address(host))

	t.test("a port is a whole number from 1 to 65535, as JSON or as text; anything else gives no address")
	t.equal(FlockDirectAddresses.choose({"address": "1.2.3.4", "port": "7777"}, "", PackedStringArray())["port"], 7777)
	for bad_port in [0, 65536, 7777.5, -1, "77x", null, "", true]:
		t.equal(FlockDirectAddresses.choose({"address": "1.2.3.4", "port": bad_port}, "", PackedStringArray()), {},
			str(bad_port))
	t.test("an address that is not IPv4 gives no address")
	t.equal(FlockDirectAddresses.choose({"address": "host.example", "port": 7777}, "", PackedStringArray()), {})
	t.equal(FlockDirectAddresses.choose({"address": "::1", "port": 7777, "lan_addresses": ["fe80::1"]}, "",
		PackedStringArray()), {})


func _stun_wire(t) -> void:
	t.section("Connecting players: STUN on the wire")
	var transaction := PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])

	t.test("a binding request is 20 bytes: type, a length of 0, the magic cookie, the transaction")
	t.equal(FlockDirectAddresses.stun_request(transaction),
		PackedByteArray([0, 1, 0, 0, 0x21, 0x12, 0xA4, 0x42, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]))

	t.test("a binding success names the address, XOR-mapped or plain")
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(StunServer.binding_success(transaction, "203.0.113.7", 50123), transaction),
		"203.0.113.7")
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(
		StunServer.binding_success(transaction, "198.51.100.200", 1, false), transaction), "198.51.100.200")

	t.test("an answer to another transaction, a failure, or a short answer names nothing")
	var other := transaction.duplicate()
	other[0] = 99
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(StunServer.binding_success(other, "203.0.113.7", 1), transaction), "")
	var failure := StunServer.binding_success(transaction, "203.0.113.7", 1)
	failure[1] = 0x11
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(failure, transaction), "")
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(StunServer.binding_success(transaction, "203.0.113.7", 1).slice(0, 26),
		transaction), "", "an attribute cut short")
	t.equal(FlockDirectAddresses.public_address_in_stun_answer(PackedByteArray([1, 1]), transaction), "")

	t.test("the STUN servers come off Flock's answer: plain stun: entries over IPv4, port 3478 when none is given")
	var listed: Variant = JSON.parse_string(_stun_answer(["stun:stun.l.google.com:19302", "STUN:10.0.0.2",
		"stuns:secure.example:5349", "turn:relay.example:3478", "stun:[::1]:3478", "stun:host.example:3478?transport=udp",
		"stun::3478", "stun:bad.example:0"]))["result"]
	t.equal(FlockDirectAddresses.stun_servers_in(listed), [{"host": "stun.l.google.com", "port": 19302},
		{"host": "10.0.0.2", "port": 3478}, {"host": "host.example", "port": 3478}])
	t.equal(FlockDirectAddresses.stun_servers_in({"ice_servers": "nope"}), [])
	t.equal(FlockDirectAddresses.stun_servers_in(null), [])


func _stun_on_the_loopback(t) -> void:
	t.section("Connecting players: asking a STUN server")
	var server := StunServer.new()
	t.root.add_child(server)
	var port := server.open()

	t.test("the first server that answers names the public address")
	var found: String = await FlockDirectAddresses.find_public_address([{"host": "127.0.0.1", "port": port}], 2.0)
	t.equal(found, "203.0.113.7")
	t.equal(server.answered, 1)

	t.test("a server that never answers is given up after the wait, and the next one is asked")
	var silent := PacketPeerUDP.new()
	silent.bind(0, "127.0.0.1")
	var started := Time.get_ticks_msec()
	found = await FlockDirectAddresses.find_public_address([{"host": "127.0.0.1", "port": silent.get_local_port()},
		{"host": "127.0.0.1", "port": port}], 0.3)
	t.equal(found, "203.0.113.7")
	t.check(Time.get_ticks_msec() - started >= 300, "waited out the silent one")

	t.test("a server named by its host name is looked up first")
	found = await FlockDirectAddresses.find_public_address([{"host": "localhost", "port": port}], 2.0)
	t.equal(found, "203.0.113.7")

	t.test("a request that got no answer is sent again within the wait")
	server.ignore = 1
	var answered_before := server.answered
	found = await FlockDirectAddresses.find_public_address([{"host": "127.0.0.1", "port": port}], 2.0)
	t.equal(found, "203.0.113.7")
	t.equal(server.answered, answered_before + 1)

	t.test("no server answering gives no address, within the wait")
	found = await FlockDirectAddresses.find_public_address([{"host": "127.0.0.1", "port": silent.get_local_port()}], 0.3)
	t.equal(found, "")
	t.equal(await FlockDirectAddresses.find_public_address([], 0.3), "")
	silent.close()
	server.queue_free()


# ── The session's connection ─────────────────────────────────────────────────

func _hearing_the_connection(t) -> void:
	t.section("Connecting players: a session's connection")
	var direct := {"mode": "direct", "address": "203.0.113.7", "port": 7777}

	t.test("a session holds no connection until the host publishes, then holds what it published")
	var kit := await _holding(t, FRIEND)
	var held: FlockMultiplayerSession = kit["held"]
	t.equal(held.connection, {})
	var heard := [0]
	held.connection_changed.connect(func() -> void: heard[0] += 1)
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, direct, 1))["result"])
	await t.settle()
	t.equal(held.connection, {"mode": "direct", "address": "203.0.113.7", "port": 7777.0})
	t.equal(heard[0], 1, "connection_changed once")

	t.test("the same reading again raises nothing; the host publishing again raises it again")
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, direct, 1))["result"])
	await t.settle()
	t.equal(heard[0], 1)
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, direct, 2))["result"])
	await t.settle()
	t.equal(heard[0], 2)

	t.test("a reading older than the connection held changes nothing")
	var number: int = kit["provider"]._number_answer_of_change(held._sign_in_number)
	kit["provider"]._take_session(number, JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 1))["result"], false)
	await t.settle()
	t.equal(held.connection.get("address"), "203.0.113.7")
	t.equal(heard[0], 2)

	t.test("hosting moving empties the connection and raises it, after host_changed")
	var order: Array[String] = []
	held.host_changed.connect(func() -> void: order.append("host_changed"))
	held.connection_changed.connect(func() -> void: order.append("connection_changed"))
	held._take(JSON.parse_string(_session([HOST, FRIEND], FRIEND, {}, 2, 2))["result"])
	await t.settle()
	t.equal(held.connection, {})
	t.equal(heard[0], 3)
	t.equal(order, ["host_changed", "connection_changed"] as Array[String])

	t.test("a background update about the session reads it, and its connection arrives")
	kit["http"].routes = {BY_ID: [{"text": _session([HOST, FRIEND], FRIEND, direct, 3, 2)}]}
	kit["provider"]._on_session_update({"session_id": held.id, "reason": "connection_published"})
	for i in 10:
		await t.process_frame
	t.equal(held.connection["port"], 7777.0)
	t.equal(heard[0], 4)
	_free(kit)


func _publishing(t) -> void:
	t.section("Connecting players: publishing a connection of the game's own")
	var kit := await _holding(t, HOST)
	var held: FlockMultiplayerSession = kit["held"]
	var http: AuthSuite.RouteFake = kit["http"]
	var steam := {"mode": "steam", "lobby": 1097752412.0}

	t.test("publish_connection sends the values whole as connection_info and completes with the session holding them")
	http.routes = {PUBLISH: [{"text": _session([HOST, FRIEND], HOST, steam, 1)}]}
	var result: FlockResult = await t.await_request(held.publish_connection(steam))
	t.check(result.ok, str(result.error_code()))
	t.equal(http.bodies[PUBLISH], '{"connection_info":{"lobby":1097752412,"mode":"steam"}}')
	t.check(result.value == held)
	t.equal(held.connection["mode"], "steam")

	t.test("a missing, empty or long mode is refused before sending, with a fix")
	for values in [{}, {"mode": ""}, {"mode": "   "}, {"mode": 7}, {"mode": "x".repeat(33)}]:
		var refused: FlockResult = await t.await_request(held.publish_connection(values))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT, str(values))
		t.check(refused.error.fix.contains("mode"), refused.error.fix)
	t.test("values JSON cannot carry are refused before sending")
	var not_json: FlockResult = await t.await_request(held.publish_connection({"mode": "x", "at": Vector2.ONE}))
	t.equal(not_json.error_code(), FlockError.INVALID_ARGUMENT)
	t.equal(http.count(PUBLISH), 1)

	t.test("a player who does not host is refused by the server with multiplayer.not_host, and its hint names publish_connection")
	http.routes = {PUBLISH: [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")]}
	var refused: FlockResult = await t.await_request(held.publish_connection({"mode": "steam"}))
	t.equal(refused.error_code(), FlockError.MULTIPLAYER_NOT_HOST)
	t.check(refused.error.hint().contains("publish_connection()"), refused.error.hint())
	t.check(not held.has_ended(), "the session is kept")
	_free(kit)


func _refusals(t) -> void:
	t.section("Connecting players: start_multiplayer refused before anything starts")
	var kit := await _holding(t, HOST)
	var held: FlockMultiplayerSession = kit["held"]
	var provider: FlockMultiplayerProvider = kit["provider"]

	t.test("a port outside 1 to 65535, or a wait of 0 or less, is refused with a fix")
	for port in [0, 65536, -7]:
		var refused: FlockResult = await t.await_request(held.start_multiplayer(port))
		t.equal(refused.error_code(), FlockError.INVALID_ARGUMENT, str(port))
		t.check(refused.error.fix.contains("port"), refused.error.fix)
	held.relay_mode = 7 as FlockMultiplayerSession.RelayMode
	var no_mode: FlockResult = await t.await_request(held.start_multiplayer(7777))
	t.equal(no_mode.error_code(), FlockError.INVALID_ARGUMENT, "a relay_mode outside RelayMode is refused")
	t.check(no_mode.error.fix.contains("RelayMode.WHEN_NEEDED"), no_mode.error.fix)
	held.relay_mode = FlockMultiplayerSession.RelayMode.WHEN_NEEDED
	var no_wait: FlockResult = await t.await_request(held.start_multiplayer(7777, null, 0.0))
	t.equal(no_wait.error_code(), FlockError.INVALID_ARGUMENT)

	t.test("a web build is refused with could_not_start, pointing at publish_connection")
	provider._on_the_web = true
	var web: FlockResult = await t.await_request(held.start_multiplayer())
	t.equal(web.error_code(), FlockError.COULD_NOT_START)
	t.check(web.error.fix.contains("publish_connection()"), web.error.fix)
	for code in [FlockError.HOST_NEVER_PUBLISHED, FlockError.COULD_NOT_START, FlockError.COULD_NOT_CONNECT]:
		t.check(FlockErrorHints.has_hint(code), code)
	provider._on_the_web = false
	t.equal(kit["http"].calls.size(), 0, "nothing sent")

	t.test("a peer already running on the API is refused, saying to stop it first")
	var api := _api(t, "direct_refusals")
	var running := ENetMultiplayerPeer.new()
	running.create_server(_free_port())
	api.multiplayer_peer = running
	var busy: FlockResult = await t.await_request(held.start_multiplayer(7777, api))
	t.equal(busy.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(busy.error.fix.contains("stop_multiplayer()"), busy.error.fix)
	t.check(api.multiplayer_peer == running, "the running peer is left alone")
	running.close()
	_drop_api(t, api, "direct_refusals")
	t.equal(kit["http"].calls.size(), 0, "nothing sent")

	t.test("an ended session refuses it")
	provider._end_session(held, FlockMultiplayerSession.END_LEFT)
	var ended: FlockResult = await t.await_request(held.start_multiplayer())
	t.equal(ended.error_code(), FlockError.INVALID_ARGUMENT)
	_free(kit)


# ── The host ─────────────────────────────────────────────────────────────────

func _host_kit(t) -> Dictionary:
	var kit := await _holding(t, HOST)
	# Direct alone: the relay's own choices are the relay networking suite's.
	kit["held"].relay_mode = FlockMultiplayerSession.RelayMode.NEVER
	var stun := StunServer.new()
	t.root.add_child(stun)
	kit["stun"] = stun
	var stun_port := stun.open()
	kit["http"].routes = {
		STUN: [{"text": _stun_answer(["stun:127.0.0.1:%d" % stun_port])}],
		PUBLISH: [{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 1)}]}
	return kit


func _hosting(t) -> void:
	t.section("Connecting players: the host starts its networking")
	var kit := await _host_kit(t)
	var held: FlockMultiplayerSession = kit["held"]
	var http: AuthSuite.RouteFake = kit["http"]
	var api := _api(t, "direct_host")
	var port := _free_port()

	t.test("the host listens, sets its peer on the API, publishes its LAN and public addresses and completes with the peer")
	var result: FlockResult = await t.await_request(held.start_multiplayer(port, api), 5.0)
	t.check(result.ok, str(result.error.describe() if not result.ok else ""))
	var peer: ENetMultiplayerPeer = result.value
	t.check(api.multiplayer_peer == peer, "the peer is the API's")
	t.check(api.is_server(), "it listens as the server")
	t.equal(JSON.parse_string(http.bodies[PUBLISH]), {"connection_info": {"mode": "direct", "address": "203.0.113.7",
		"port": float(port), "lan_address": "192.168.1.17", "lan_addresses": ["192.168.1.17", "172.30.80.1"],
		"public_address": "203.0.113.7"}})
	t.equal(http.count(STUN), 1)

	t.test("the STUN servers are read from Flock once; the address is asked again on each start")
	_drop_api(t, api, "direct_host")
	api = _api(t, "direct_host")
	result = await t.await_request(held.start_multiplayer(_free_port(), api), 5.0)
	t.check(result.ok)
	t.equal(http.count(STUN), 1)
	t.equal(kit["stun"].answered, 2)

	t.test("a finished start is not kept: a peer the game lets go of frees its port")
	var let_go_port := _free_port()
	var let_go_api := _api(t, "direct_host_three")
	t.check(await _started(t, held, let_go_port, let_go_api))
	let_go_api.multiplayer_peer = OfflineMultiplayerPeer.new()
	await t.settle()
	var rebound := ENetMultiplayerPeer.new()
	t.equal(rebound.create_server(let_go_port), OK, "the port was let go")
	rebound.close()
	t.set_multiplayer(null, NodePath("/root/direct_host_three"))

	t.test("a port already taken is refused with could_not_start, naming the port; nothing is published")
	var taken := ENetMultiplayerPeer.new()
	var taken_port := _free_port()
	taken.create_server(taken_port)
	http.calls.clear()
	var other_api := _api(t, "direct_host_two")
	var refused: FlockResult = await t.await_request(held.start_multiplayer(taken_port, other_api))
	t.equal(refused.error_code(), FlockError.COULD_NOT_START)
	t.check(refused.error.message.contains(str(taken_port)), refused.error.message)
	t.check(not other_api.multiplayer_peer is ENetMultiplayerPeer, "no peer set")
	t.equal(http.count(PUBLISH), 0)
	taken.close()

	t.test("a refused publish closes the peer and takes it off the API, and the port is free again")
	var refused_port := _free_port()
	http.routes[PUBLISH] = [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")]
	refused = await t.await_request(held.start_multiplayer(refused_port, other_api), 5.0)
	t.equal(refused.error_code(), FlockError.MULTIPLAYER_NOT_HOST)
	t.check(other_api.multiplayer_peer is OfflineMultiplayerPeer, "the peer is taken off, Godot's offline peer put back")
	var again := ENetMultiplayerPeer.new()
	t.equal(again.create_server(refused_port), OK, "the port was let go")
	again.close()

	t.test("a peer the game set on the API meanwhile is left there, and the start fails with could_not_start naming it")
	http.routes[PUBLISH] = [PartySuite._refusal(403, "multiplayer.not_host", "Only the host can perform this action")
		.merged({"held": true})]
	var starting := held.start_multiplayer(_free_port(), other_api)
	while http.held.is_empty():
		await t.process_frame
	var games_own := ENetMultiplayerPeer.new()
	games_own.create_client("127.0.0.1", _free_port())
	other_api.multiplayer_peer = games_own
	http.release()
	refused = await t.await_request(starting, 5.0)
	t.equal(refused.error_code(), FlockError.COULD_NOT_START, refused.error.describe())
	t.check(refused.error.message.contains("Another peer"), refused.error.message)
	t.check(other_api.multiplayer_peer == games_own, "the game's own peer stays")
	games_own.close()
	other_api.multiplayer_peer = null

	t.test("a second start while one runs is refused; once that one ends, a start runs again")
	http.routes[PUBLISH] = [{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 1), "held": true}]
	starting = held.start_multiplayer(_free_port(), other_api)
	while http.held.is_empty():
		await t.process_frame
	var second: FlockResult = await t.await_request(held.start_multiplayer(_free_port(), other_api))
	t.equal(second.error_code(), FlockError.INVALID_ARGUMENT)
	t.check(second.error.message.contains("already starting"), second.error.message)
	http.release()
	var first: FlockResult = await t.await_request(starting, 5.0)
	t.check(first.ok, "the first start is not disturbed")
	other_api.multiplayer_peer.close()
	other_api.multiplayer_peer = OfflineMultiplayerPeer.new()

	t.test("hosting moving while the host publishes closes its peer and fails with could_not_start, saying to call again")
	http.routes[PUBLISH] = [{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 2), "held": true}]
	var moving_port := _free_port()
	starting = held.start_multiplayer(moving_port, other_api)
	while http.held.is_empty():
		await t.process_frame
	held._take(JSON.parse_string(_session([HOST, FRIEND], FRIEND, {}, 2, 2))["result"])
	http.release()
	var moved: FlockResult = await t.await_request(starting, 5.0)
	t.equal(moved.error_code(), FlockError.COULD_NOT_START)
	t.check(moved.error.message.contains("Hosting moved"), moved.error.message)
	t.check(other_api.multiplayer_peer is OfflineMultiplayerPeer, "Godot's offline peer is put back")
	var freed := ENetMultiplayerPeer.new()
	t.equal(freed.create_server(moving_port), OK, "the port was let go")
	freed.close()

	t.test("a start under way when hosting moves gives way to the game's start after host_changed, and ends as hosting moved")
	var retry_delay_before: float = http.retry_base_delay_seconds
	http.retry_base_delay_seconds = 0.05
	http.routes[PUBLISH] = [PartySuite._refusal(503, "", "Busy").merged({"held": true}),
		{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 2, 2)}]
	var publishes_before := http.count(PUBLISH)
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 2, 2))["result"])
	var replaced_port := _free_port()
	starting = held.start_multiplayer(replaced_port, other_api)
	while http.held.is_empty():
		await t.process_frame
	held._take(JSON.parse_string(_session([HOST, FRIEND], FRIEND, {}, 2, 3))["result"])
	var not_closed: FlockResult = await t.await_request(held.start_multiplayer(7777, other_api, 30.0))
	t.check(not_closed.error.message.contains("peer already running"), "a restart that did not close the peer is refused: %s" % not_closed.error.message)
	t.check(not starting.is_done(), "and the refused call leaves the earlier start alone")
	# The game's host_changed handler: close the peer, start again (as a player now, waiting for the new host).
	other_api.multiplayer_peer.close()
	var restarted := held.start_multiplayer(7777, other_api, 30.0)
	t.check(not restarted.is_done(), "the restart is not refused while the earlier start is still waiting on its publish")
	var replaced: FlockResult = await t.await_request(starting, 1.0)
	t.equal(replaced.error_code(), FlockError.COULD_NOT_START, replaced.error.describe())
	t.check(replaced.error.message.contains("Hosting moved"), replaced.error.message)
	http.release()
	var settle_until := Time.get_ticks_msec() + 600
	while Time.get_ticks_msec() < settle_until:
		await t.process_frame
	t.equal(http.count(PUBLISH) - publishes_before, 1, "the replaced start's publish was not sent again after the server's 503")
	t.check(not restarted.is_done(), "the earlier start's publish answer does not end the restart")
	http.retry_base_delay_seconds = retry_delay_before

	t.test("a player's start still waiting for the host gives way when hosting moves again, as could_not_connect")
	# The same host, a later host epoch (moved away and back): the epoch decides, not who hosts.
	held._take(JSON.parse_string(_session([HOST, FRIEND], FRIEND, {}, 2, 4))["result"])
	var player_restart := held.start_multiplayer(7777, other_api, 30.0)
	t.check(not player_restart.is_done(), "the player's restart is not refused")
	replaced = await t.await_request(restarted, 1.0)
	t.equal(replaced.error_code(), FlockError.COULD_NOT_CONNECT, replaced.error.describe())
	t.check(replaced.error.message.contains("Hosting moved"), replaced.error.message)
	player_restart.cancel()
	await t.await_request(player_restart)

	t.test("a host start replaced while it looks up its address lets its port go at once, so the restart can listen on it")
	var stun_servers_before: Variant = kit["provider"]._stun_servers
	kit["provider"]._stun_servers = null
	http.routes[STUN] = [{"text": _stun_answer(["stun:127.0.0.1:%d" % _free_port()]), "held": true}]
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 2, 5))["result"])
	other_api.multiplayer_peer = OfflineMultiplayerPeer.new()
	var looking_port := _free_port()
	var looking := held.start_multiplayer(looking_port, other_api)
	while http.held.is_empty():
		await t.process_frame
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 2, 6))["result"])
	var relistening := held.start_multiplayer(looking_port, other_api)
	t.check(not relistening.is_done(), "the restart listens on the same port (a port still held fails it at once)")
	replaced = await t.await_request(looking, 1.0)
	t.equal(replaced.error_code(), FlockError.COULD_NOT_START, replaced.error.describe())
	relistening.cancel()
	await t.await_request(relistening)
	var publishes_at_lookup := http.count(PUBLISH)
	http.release()
	# The replaced start's lookup runs on until the STUN wait ends; it must stop there, not publish.
	var lookup_ends := Time.get_ticks_msec() + int((FlockDirectAddresses.STUN_WAIT_SECONDS + 0.5) * 1000)
	while Time.get_ticks_msec() < lookup_ends:
		await t.process_frame
	t.equal(http.count(PUBLISH), publishes_at_lookup, "the replaced start publishes nothing once its lookup ends")
	t.check(other_api.multiplayer_peer is OfflineMultiplayerPeer, "and sets no peer on the API")
	kit["provider"]._stun_servers = stun_servers_before

	t.test("a second start under the same host is still refused while one runs")
	http.routes[PUBLISH] = [{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 2, 7), "held": true}]
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 2, 7))["result"])
	other_api.multiplayer_peer = OfflineMultiplayerPeer.new()
	starting = held.start_multiplayer(_free_port(), other_api)
	while http.held.is_empty():
		await t.process_frame
	var refused_again: FlockResult = await t.await_request(held.start_multiplayer(_free_port(), other_api))
	t.equal(refused_again.error_code(), FlockError.INVALID_ARGUMENT)
	http.release()
	first = await t.await_request(starting, 5.0)
	t.check(first.ok, "the first start is not disturbed")
	other_api.multiplayer_peer.close()
	other_api.multiplayer_peer = OfflineMultiplayerPeer.new()
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 2, 8))["result"])

	t.test("a device with no address at all is refused with could_not_start, and nothing is published")
	kit["provider"]._local_addresses = func() -> PackedStringArray: return PackedStringArray(["127.0.0.1"])
	kit["provider"]._stun_servers = []
	http.calls.clear()
	var no_address: FlockResult = await t.await_request(held.start_multiplayer(_free_port(), other_api), 5.0)
	t.equal(no_address.error_code(), FlockError.COULD_NOT_START)
	t.check(no_address.error.fix.contains("network"), no_address.error.fix)
	t.equal(http.count(PUBLISH), 0)

	t.test("no STUN server answering publishes the LAN address alone, with one warning")
	kit["provider"]._local_addresses = func() -> PackedStringArray: return PackedStringArray(MEASURED_LOCAL)
	http.routes[PUBLISH] = [{"text": _session([HOST, FRIEND], HOST, {"mode": "direct"}, 2)}]
	result = await t.await_request(held.start_multiplayer(_free_port(), other_api), 5.0)
	t.check(result.ok)
	var body: Dictionary = JSON.parse_string(http.bodies[PUBLISH])["connection_info"]
	t.equal(body["address"], "192.168.1.17")
	t.check(not body.has("public_address"))
	t.check(kit["provider"]._told_public_address_unknown)

	t.test("a STUN list Flock could not give is read again on the next start")
	kit["provider"]._stun_servers = null
	http.routes[STUN] = [PartySuite._refusal(429, "multiplayer.mint_rate_limited", "Too many")]
	_drop_api(t, other_api, "direct_host_two")
	other_api = _api(t, "direct_host_two")
	result = await t.await_request(held.start_multiplayer(_free_port(), other_api), 5.0)
	t.check(result.ok, "the LAN address is still published")
	t.equal(kit["provider"]._stun_servers, null)

	t.test("the session ending while the host looks up its address lets its port go at once, and publishes nothing")
	var stopping_port := _free_port()
	_drop_api(t, other_api, "direct_host_two")
	other_api = _api(t, "direct_host_two")
	http.calls.clear()
	kit["provider"]._stun_servers = null
	http.routes[STUN] = [{"text": _stun_answer(["stun:127.0.0.1:%d" % _free_port()]), "held": true}]
	var untouched: MultiplayerPeer = other_api.multiplayer_peer
	var stopping := held.start_multiplayer(stopping_port, other_api)
	while http.held.is_empty():
		await t.process_frame
	kit["provider"]._end_session(held, FlockMultiplayerSession.END_LEFT)
	# A game that hosts another session at once listens on the same port while this start still waits.
	var reopened := ENetMultiplayerPeer.new()
	t.equal(reopened.create_server(stopping_port), OK, "the port was let go before the lookup answered")
	reopened.close()
	http.release()
	var stopped: FlockResult = await t.await_request(stopping, 5.0)
	t.equal(stopped.error_code(), FlockError.COULD_NOT_START)
	t.check(other_api.multiplayer_peer == untouched, "the peer was never set on the API")
	t.equal(http.count(PUBLISH), 0)
	_drop_api(t, api, "direct_host")
	_drop_api(t, other_api, "direct_host_two")
	_free(kit)


# ── A player ─────────────────────────────────────────────────────────────────

func _waiting_for_the_host(t) -> void:
	t.section("Connecting players: a player waits for the host")
	var kit := await _holding(t, FRIEND)
	var held: FlockMultiplayerSession = kit["held"]
	var api := _api(t, "direct_player")

	t.test("a host that never publishes ends the wait with host_never_published, its fix naming the wait")
	var started := Time.get_ticks_msec()
	var result: FlockResult = await t.await_request(held.start_multiplayer(7777, api, 0.3))
	t.equal(result.error_code(), FlockError.HOST_NEVER_PUBLISHED)
	t.check(result.error.fix.contains("wait_for_host_seconds"), result.error.fix)
	t.check(Time.get_ticks_msec() - started >= 300, "it waited")
	t.check(not api.multiplayer_peer is ENetMultiplayerPeer, "no peer set")
	t.equal(kit["http"].calls.size(), 0, "nothing sent while waiting: the background updates bring the connection")

	t.test("hosting moving to this player ends the wait, saying to call again to host")
	var waiting := held.start_multiplayer(7777, api, 5.0)
	await t.process_frame
	started = Time.get_ticks_msec()
	held._take(JSON.parse_string(_session([HOST, FRIEND], FRIEND, {}, 0, 2))["result"])
	result = await t.await_request(waiting)
	t.check(Time.get_ticks_msec() - started < 1000, "the wait ended at once")
	t.equal(result.error_code(), FlockError.HOST_NEVER_PUBLISHED)
	t.check(result.error.fix.contains("hosts now"), result.error.fix)

	t.test("the session ending ends the wait")
	held._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {}, 0, 3))["result"])
	waiting = held.start_multiplayer(7777, api, 5.0)
	await t.process_frame
	started = Time.get_ticks_msec()
	kit["provider"]._end_session(held, FlockMultiplayerSession.END_KICKED)
	result = await t.await_request(waiting)
	t.check(Time.get_ticks_msec() - started < 1000, "the wait ended at once")
	t.equal(result.error_code(), FlockError.HOST_NEVER_PUBLISHED)
	t.check(result.error.message.contains("kicked"), result.error.message)

	t.test("cancelling the wait completes it as cancelled")
	kit = await _holding(t, FRIEND)
	waiting = kit["held"].start_multiplayer(7777, api, 5.0)
	await t.process_frame
	waiting.cancel()
	result = await t.await_request(waiting)
	t.equal(result.error_code(), FlockError.CANCELLED)
	kit["held"]._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"mode": "direct", "address": "127.0.0.1",
		"port": _free_port()}, 1))["result"])
	await t.settle()
	t.check(not api.multiplayer_peer is ENetMultiplayerPeer, "a cancelled wait starts nothing when the host publishes later")
	_free(kit)

	t.test("a host that published a connection of the game's own is could_not_connect, pointing at connection")
	kit = await _holding(t, FRIEND, HOST, {"mode": "steam", "lobby": 1}, 1)
	result = await t.await_request(kit["held"].start_multiplayer(7777, api))
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("steam"), result.error.message)
	t.check(result.error.fix.contains("connection"), result.error.fix)
	_free(kit)

	t.test("a direct connection without an IPv4 address and port is could_not_connect")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "host.example"}, 1)
	result = await t.await_request(kit["held"].start_multiplayer(7777, api))
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	_free(kit)
	_drop_api(t, api, "direct_player")


func _connecting(t) -> void:
	t.section("Connecting players: a player connects to the host")
	var host_api := _api(t, "direct_host")
	var host_peer := ENetMultiplayerPeer.new()
	var port := _free_port()
	host_peer.create_server(port, 3)
	# A host that lets in whoever sends its join token: verifying it is join verification's own suite.
	host_api.auth_callback = func(id: int, _data: PackedByteArray) -> void:
		host_api.send_auth(id, JSON.stringify({"let_in": true}).to_utf8_buffer())
		host_api.complete_auth(id)
	host_api.multiplayer_peer = host_peer
	var player_api := _api(t, "direct_player")

	t.test("a player connects to the published address, sets its peer and completes once connected")
	var kit := await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": port}, 1)
	var joined := [0]
	host_api.peer_connected.connect(func(_id: int) -> void: joined[0] += 1)
	var result: FlockResult = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.check(player_api.multiplayer_peer == result.value, "the peer is the API's")
	t.equal((result.value as ENetMultiplayerPeer).get_connection_status(), MultiplayerPeer.CONNECTION_CONNECTED)
	await t.settle()
	t.equal(joined[0], 1, "the host saw the player")
	t.equal(kit["http"].count(STUN), 0, "no public address needed: nothing asked of Flock")
	_drop_api(t, player_api, "direct_player")
	player_api = _api(t, "direct_player")
	_free(kit)

	t.test("a player sharing the host's public address connects to its LAN address")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "203.0.113.7", "port": port,
		"lan_addresses": ["127.0.0.1"], "public_address": "203.0.113.7"}, 1)
	var stun := StunServer.new()
	t.root.add_child(stun)
	kit["stun"] = stun
	kit["http"].routes[STUN] = [{"text": _stun_answer(["stun:127.0.0.1:%d" % stun.open()])}]
	result = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.equal(kit["http"].count(STUN), 1, "its own public address was asked")
	_drop_api(t, player_api, "direct_player")
	player_api = _api(t, "direct_player")

	t.test("a player on another network connects to the public address; nothing answering there is could_not_connect")
	stun.public_address = "198.51.100.2"
	var silent_port := _free_port()
	kit["held"]._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"mode": "direct", "address": "127.0.0.1",
		"port": silent_port, "lan_addresses": ["127.0.0.2"], "public_address": "127.0.0.1"}, 2))["result"])
	result = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("127.0.0.1:%d" % silent_port), result.error.message)
	t.check(result.error.message.contains("public"), result.error.message)
	t.check(result.error.fix.contains("forwards UDP port %d" % silent_port), result.error.fix)
	t.check(player_api.multiplayer_peer is OfflineMultiplayerPeer, "the failed peer is taken off, Godot's offline peer put back")
	_free(kit)

	t.test("a LAN address that does not answer says to let the game through the host's firewall")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": silent_port,
		"lan_address": "127.0.0.1"}, 1)
	result = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.fix.contains("firewall") and not result.error.fix.contains("forwards"), result.error.fix)
	t.check(result.error.message.contains("published no public address"), result.error.message)
	# An unrouted call is recorded as "UNMATCHED <url>", so look for the route anywhere in each call.
	t.equal(kit["http"].calls.filter(func(c: String) -> bool: return c.contains(STUN)).size(), 0,
		"a connection with no public address needs none of the player's")
	_free(kit)

	t.test("a relay connection is reached at the direct addresses it carries")
	kit = await _holding(t, FRIEND, HOST, {"mode": "relay", "address": "127.0.0.1", "port": port}, 1)
	result = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	_drop_api(t, player_api, "direct_player")
	player_api = _api(t, "direct_player")
	_free(kit)

	t.test("hosting moving while the player connects closes its peer and says to call again")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": silent_port}, 1)
	kit["provider"]._connect_timeout_milliseconds = 0
	var moving: FlockRequest = kit["held"].start_multiplayer(7777, player_api, 5.0)
	for i in 5:
		await t.process_frame
	var moving_peer: MultiplayerPeer = player_api.multiplayer_peer
	kit["held"]._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"mode": "direct", "address": "127.0.0.1",
		"port": silent_port}, 1, 2))["result"])
	result = await t.await_request(moving)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("Hosting moved"), result.error.message)
	t.equal(moving_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)
	_free(kit)

	t.test("the host publishing a new way while the player connects closes its peer and says to call again")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": silent_port}, 1)
	kit["provider"]._connect_timeout_milliseconds = 0
	var renewed: FlockRequest = kit["held"].start_multiplayer(7777, player_api, 5.0)
	for i in 5:
		await t.process_frame
	var renewed_peer: MultiplayerPeer = player_api.multiplayer_peer
	kit["held"]._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"mode": "direct", "address": "127.0.0.1",
		"port": silent_port}, 2))["result"])
	for i in 3:
		await t.process_frame
	t.check(not renewed.is_done(), "the same values published again keep it connecting")
	kit["held"]._take(JSON.parse_string(_session([HOST, FRIEND], HOST, {"mode": "direct", "address": "127.0.0.1",
		"port": port}, 3))["result"])
	result = await t.await_request(renewed)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("new way"), result.error.message)
	t.equal(renewed_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)
	t.check(player_api.multiplayer_peer is OfflineMultiplayerPeer)
	_free(kit)

	t.test("a peer nothing polls is given up after the SDK's own time, with could_not_connect")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": silent_port}, 1)
	kit["provider"]._connect_timeout_milliseconds = 0
	kit["provider"]._connect_give_up_milliseconds = 300
	var unpolled := SceneMultiplayer.new()
	var started := Time.get_ticks_msec()
	result = await t.await_request(kit["held"].start_multiplayer(7777, unpolled, 5.0), 5.0)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(Time.get_ticks_msec() - started < 3000, "not ENet's 30 seconds")
	t.check(unpolled.multiplayer_peer is OfflineMultiplayerPeer)
	_free(kit)

	t.test("the session ending while the player connects closes its peer")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": silent_port}, 1)
	kit["provider"]._connect_timeout_milliseconds = 0
	var connecting: FlockRequest = kit["held"].start_multiplayer(7777, player_api, 5.0)
	for i in 5:
		await t.process_frame
	var connecting_peer: MultiplayerPeer = player_api.multiplayer_peer
	t.check(connecting_peer is ENetMultiplayerPeer, "connecting")
	kit["provider"]._end_session(kit["held"], FlockMultiplayerSession.END_DROPPED)
	result = await t.await_request(connecting)
	t.equal(result.error_code(), FlockError.COULD_NOT_CONNECT)
	t.check(result.error.message.contains("dropped"), result.error.message)
	t.equal(connecting_peer.get_connection_status(), MultiplayerPeer.CONNECTION_DISCONNECTED)
	t.check(not player_api.multiplayer_peer is ENetMultiplayerPeer)
	_free(kit)

	t.test("a player whose public address stays unknown connects to the published address and warns nothing")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": port,
		"lan_addresses": ["127.0.0.2"], "public_address": "203.0.113.9"}, 1)
	kit["provider"]._stun_servers = []
	result = await t.await_request(kit["held"].start_multiplayer(7777, player_api), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.check(not kit["provider"]._told_public_address_unknown, "only a host's publication suffers from it")
	_drop_api(t, player_api, "direct_player")
	player_api = _api(t, "direct_player")
	_free(kit)

	t.test("with no MultiplayerAPI given, the scene tree's own is started")
	kit = await _holding(t, FRIEND, HOST, {"mode": "direct", "address": "127.0.0.1", "port": port}, 1)
	result = await t.await_request(kit["held"].start_multiplayer(), 5.0)
	t.check(result.ok, result.error.describe() if not result.ok else "")
	t.check(t.get_multiplayer().multiplayer_peer == result.value)
	t.get_multiplayer().multiplayer_peer.close()
	t.get_multiplayer().multiplayer_peer = OfflineMultiplayerPeer.new()
	_free(kit)
	_drop_api(t, player_api, "direct_player")
	_drop_api(t, host_api, "direct_host")
