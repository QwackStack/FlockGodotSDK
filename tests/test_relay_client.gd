extends RefCounted

## G37 — the relay client: an address on Flock's relay (a TURN relay), reserved
## with the login Flock mints for the player's seat, reached over UDP, TCP or TLS,
## kept alive and renewed on a thread of its own, and told lost once it stops
## working.
##
## The relay here is [FakeRelay], a TURN server on this machine's loopback that
## does what a real one does with the parts the client uses (the login challenge,
## stale nonces, addresses, openings, channels, both kinds of data), over UDP and
## TCP, with switches that make it misbehave. The answers of Flock's own route are
## the server's, copied off the running backend (`Qwacks/Libraries/Godot/relay-client/wire/`).

const DirectSuite := preload("res://tests/test_direct_connect.gd")
const PartySuite := preload("res://tests/test_parties.gd")
const MINT := "/relay-credentials"

const USER := "1796300000:game-1:player-1"
const PASSWORD := "a-relay-password"
const SEND := 0x006  # the TURN method a peer's packet goes out with when it has no channel


## A TURN relay on the loopback, run from the tree. One allocation per client.
class FakeRelay extends Node:
	var udp := PacketPeerUDP.new()
	var tcp_server := TCPServer.new()
	var streams: Array = []           # [StreamPeerTCP, buffer]
	var clients := {}                 # "udp ip:port" or a stream's id -> allocation
	var realm := "flock.test"
	var nonce := "nonce-1"
	var password := PASSWORD
	var lifetime := 600
	## The lifetime the last request for an address asked for, or -1 when it asked none.
	var lifetime_asked := -1
	## Answers nothing at all while true, as a relay the network lost.
	var silent := false
	## Leaves this many first binding requests unanswered, as a relay that answers only some ports.
	var ignore_bindings := 0
	## Answers the next signed request with a stale nonce (438) and this new one.
	var stale_nonce_next := ""
	## Refuses a request for an address with this code.
	var refuse_allocate := 0
	## Refuses the first, unsigned request for an address with this code, before any challenge.
	var refuse_unsigned_allocate := 0
	## Answers a signed request with a login it does not accept with this code, unsigned and without words, as Cloudflare's relay does (400).
	var wrong_login_code := 401
	## Refuses a renewal with this code.
	var refuse_refresh := 0
	## Refuses an opening or a channel to this address.
	var refuse_peer := ""
	## Signs its answers with a wrong key.
	var sign_wrongly := false
	## Sends its refusals unsigned, as someone answering for it would.
	var unsigned_refusals := false
	## Reserves an address without saying which.
	var omit_relayed_address := false
	## Leaves channel requests unanswered until this tick (Time.get_ticks_msec()).
	var ignore_channel_binds_until := 0
	## Reads nothing more from its TCP connections, so their senders' buffers fill.
	var stop_reading := false
	## Keeps its answers to signed requests for an address in [member held_answers] instead of sending them.
	var hold_allocations := false
	var held_answers: Array = []   # [reply, bytes]
	var received := {}                # method -> count
	var releases := 0
	var stale_nonces_sent := 0

	func open() -> int:
		# TCP listens on the UDP port's number, which another program may hold for TCP: tried until both are free.
		# Windows keeps blocks of 100 TCP ports for itself and hands UDP ports out in order, so 20 tries can all miss.
		for attempt in 1000:
			udp.bind(0, "127.0.0.1")
			if tcp_server.listen(udp.get_local_port(), "127.0.0.1") == OK:
				break
			udp.close()
			tcp_server.stop()
		return udp.get_local_port()

	func _exit_tree() -> void:
		udp.close()
		tcp_server.stop()
		for client: Dictionary in clients.values():
			client["relay"].close()

	func _process(_delta: float) -> void:
		while udp.get_available_packet_count() > 0:
			var packet := udp.get_packet()
			var ip := udp.get_packet_ip()
			var port := udp.get_packet_port()
			_take(packet, "%s:%d" % [ip, port], func(bytes: PackedByteArray) -> void:
				udp.set_dest_address(ip, port)
				udp.put_packet(bytes))
		while tcp_server.is_connection_available():
			var stream := tcp_server.take_connection()
			stream.set_no_delay(true)
			streams.append([stream, PackedByteArray()])
		for entry: Array in streams:
			if stop_reading:
				break
			var stream: StreamPeerTCP = entry[0]
			stream.poll()
			if stream.get_status() != StreamPeerTCP.STATUS_CONNECTED:
				continue
			var waiting := stream.get_available_bytes()
			if waiting > 0:
				entry[1].append_array(stream.get_partial_data(waiting)[1])
			while true:
				var size := FlockRelayWire.next_size_on_stream(entry[1])
				if size == 0 or entry[1].size() < size:
					break
				var packet: PackedByteArray = entry[1].slice(0, size)
				entry[1] = entry[1].slice(size)
				_take(packet, "stream %d" % stream.get_instance_id(), func(bytes: PackedByteArray) -> void:
					while bytes.size() % 4 != 0:
						bytes.append(0)
					stream.put_data(bytes))
		for client: Dictionary in clients.values():
			var relay: PacketPeerUDP = client["relay"]
			while relay.get_available_packet_count() > 0:
				var payload := relay.get_packet()
				var peer := "%s:%d" % [relay.get_packet_ip(), relay.get_packet_port()]
				if silent or not relay.get_packet_ip() in client["openings"]:
					continue
				if client["channel_of"].has(peer):
					client["reply"].call(FlockRelayWire.channel_frame(client["channel_of"][peer], payload, false))
				else:
					client["reply"].call(FlockRelayWire.message(FlockRelayWire.DATA | FlockRelayWire.INDICATION,
						Crypto.new().generate_random_bytes(12),
						FlockRelayWire.attribute(FlockRelayWire.XOR_PEER_ADDRESS, FlockRelayWire.xor_address(relay.get_packet_ip(), relay.get_packet_port()))
						+ FlockRelayWire.attribute(FlockRelayWire.DATA_VALUE, payload)))

	## Closes every stream a client opened, as a relay that hangs up.
	func hang_up() -> void:
		for entry: Array in streams:
			(entry[0] as StreamPeerTCP).disconnect_from_host()
		streams.clear()

	func key() -> PackedByteArray:
		return FlockRelayWire.login_key(USER, realm, password)

	func _take(packet: PackedByteArray, from: String, reply: Callable) -> void:
		if silent:
			return
		if FlockRelayWire.is_channel_frame(packet):
			var client: Dictionary = clients.get(from, {})
			var peer: String = client.get("peer_of", {}).get(FlockRelayWire.read_two_bytes(packet, 0), "")
			if not peer.is_empty():
				var parts := peer.split(":")
				client["relay"].set_dest_address(parts[0], int(parts[1]))
				client["relay"].put_packet(packet.slice(4, 4 + FlockRelayWire.read_two_bytes(packet, 2)))
			return
		var message := FlockRelayWire.read(packet)
		if message.is_empty():
			return
		var method: int = message["kind"] & ~0x110  # the method, its class bits taken out
		var attributes: Dictionary = message["attributes"]
		var transaction: PackedByteArray = message["transaction"]
		received[method] = received.get(method, 0) + 1
		if method == FlockRelayWire.BINDING:
			if ignore_bindings > 0:
				ignore_bindings -= 1
				return
			reply.call(FlockRelayWire.message(FlockRelayWire.BINDING | FlockRelayWire.SUCCESS, transaction, PackedByteArray()))
			return
		if method == SEND:
			var client: Dictionary = clients.get(from, {})
			var peer := FlockRelayWire.read_xor_address(attributes.get(FlockRelayWire.XOR_PEER_ADDRESS, PackedByteArray()), transaction)
			if not client.is_empty() and peer.get("address", "") in client["openings"]:
				client["relay"].set_dest_address(peer["address"], peer["port"])
				client["relay"].put_packet(attributes.get(FlockRelayWire.DATA_VALUE, PackedByteArray()))
			return
		var challenge := FlockRelayWire.attribute(FlockRelayWire.REALM, realm.to_utf8_buffer()) + FlockRelayWire.attribute(FlockRelayWire.NONCE, nonce.to_utf8_buffer())
		if message["integrity_at"] < 0:
			if refuse_unsigned_allocate != 0 and method == FlockRelayWire.ALLOCATE:
				reply.call(_error(method, transaction, refuse_unsigned_allocate, "", PackedByteArray(), PackedByteArray()))
				return
			reply.call(_error(method, transaction, 401, "Unauthorized", challenge, PackedByteArray()))
			return
		if not FlockRelayWire.signature_holds(message, key()) or attributes.get(FlockRelayWire.USERNAME, PackedByteArray()).get_string_from_utf8() != USER:
			if wrong_login_code != 401:
				reply.call(_error(method, transaction, wrong_login_code, "", PackedByteArray(), PackedByteArray()))
				return
			reply.call(_error(method, transaction, 401, "Unauthorized", challenge, PackedByteArray()))
			return
		if not stale_nonce_next.is_empty() or attributes.get(FlockRelayWire.NONCE, PackedByteArray()).get_string_from_utf8() != nonce:
			if not stale_nonce_next.is_empty():
				nonce = stale_nonce_next
				stale_nonce_next = ""
			stale_nonces_sent += 1
			reply.call(_error(method, transaction, 438, "Stale Nonce",
				FlockRelayWire.attribute(FlockRelayWire.REALM, realm.to_utf8_buffer()) + FlockRelayWire.attribute(FlockRelayWire.NONCE, nonce.to_utf8_buffer()), key()))
			return
		var client: Dictionary = clients.get(from, {})
		match method:
			FlockRelayWire.ALLOCATE:
				var wanted: PackedByteArray = attributes.get(FlockRelayWire.LIFETIME, PackedByteArray())
				lifetime_asked = FlockRelayWire.read_four_bytes(wanted, 0) if wanted.size() == 4 else -1
				if refuse_allocate != 0:
					reply.call(_error(method, transaction, refuse_allocate, "Refused", PackedByteArray(), key()))
					return
				if client.is_empty():
					var relay := PacketPeerUDP.new()
					relay.bind(0, "127.0.0.1")
					client = {"relay": relay, "openings": [], "channel_of": {}, "peer_of": {}, "reply": reply}
					clients[from] = client
				_success(reply, method, transaction,
					(PackedByteArray() if omit_relayed_address else
						FlockRelayWire.attribute(FlockRelayWire.XOR_RELAYED_ADDRESS, FlockRelayWire.xor_address("127.0.0.1", client["relay"].get_local_port())))
					+ FlockRelayWire.attribute(FlockRelayWire.LIFETIME, FlockRelayWire.four_bytes(lifetime)))
			FlockRelayWire.REFRESH:
				var asked: PackedByteArray = attributes.get(FlockRelayWire.LIFETIME, PackedByteArray())
				if asked.size() == 4 and FlockRelayWire.read_four_bytes(asked, 0) == 0:
					releases += 1
					if not client.is_empty():
						client["relay"].close()
						clients.erase(from)
					_success(reply, method, transaction, FlockRelayWire.attribute(FlockRelayWire.LIFETIME, FlockRelayWire.four_bytes(0)))
				elif refuse_refresh != 0:
					reply.call(_error(method, transaction, refuse_refresh, "Refused", PackedByteArray(),
						PackedByteArray() if unsigned_refusals else key()))
				else:
					_success(reply, method, transaction, FlockRelayWire.attribute(FlockRelayWire.LIFETIME, FlockRelayWire.four_bytes(lifetime)))
			FlockRelayWire.CREATE_PERMISSION:
				var peer := FlockRelayWire.read_xor_address(attributes.get(FlockRelayWire.XOR_PEER_ADDRESS, PackedByteArray()), transaction)
				if peer.get("address", "") == refuse_peer:
					reply.call(_error(method, transaction, 403, "Forbidden", PackedByteArray(), key()))
					return
				if not client.is_empty() and not peer.get("address", "") in client["openings"]:
					client["openings"].append(peer["address"])
				_success(reply, method, transaction, PackedByteArray())
			FlockRelayWire.CHANNEL_BIND:
				if Time.get_ticks_msec() < ignore_channel_binds_until:
					return
				var peer := FlockRelayWire.read_xor_address(attributes.get(FlockRelayWire.XOR_PEER_ADDRESS, PackedByteArray()), transaction)
				if peer.get("address", "") == refuse_peer:
					reply.call(_error(method, transaction, 403, "Forbidden", PackedByteArray(), key()))
					return
				var number := FlockRelayWire.read_two_bytes(attributes.get(FlockRelayWire.CHANNEL_NUMBER, PackedByteArray([0, 0])), 0)
				var peer_key := "%s:%d" % [peer["address"], peer["port"]]
				client["channel_of"][peer_key] = number
				client["peer_of"][number] = peer_key
				if not peer["address"] in client["openings"]:
					client["openings"].append(peer["address"])
				_success(reply, method, transaction, PackedByteArray())

	func _success(reply: Callable, method: int, transaction: PackedByteArray, attributes: PackedByteArray) -> void:
		var signing := FlockRelayWire.login_key(USER, realm, "wrong") if sign_wrongly else key()
		if hold_allocations and method == FlockRelayWire.ALLOCATE:
			held_answers.append([reply, FlockRelayWire.message(method | FlockRelayWire.SUCCESS, transaction, attributes, signing)])
			return
		reply.call(FlockRelayWire.message(method | FlockRelayWire.SUCCESS, transaction, attributes, signing))

	static func _error(method: int, transaction: PackedByteArray, code: int, words: String, more: PackedByteArray,
			signing: PackedByteArray) -> PackedByteArray:
		var value := PackedByteArray([0, 0, code / 100, code % 100]) + words.to_utf8_buffer()
		return FlockRelayWire.message(method | FlockRelayWire.ERROR, transaction,
			FlockRelayWire.attribute(FlockRelayWire.ERROR_CODE, value) + more, signing)


## Stands in for a TLS stream, which hands over one record each poll.
class OneRecordAPoll extends RefCounted:
	var waiting: Array = []   # records not handed over yet
	var available := PackedByteArray()

	func poll() -> void:
		if not waiting.is_empty():
			available.append_array(waiting.pop_front())

	func get_available_bytes() -> int:
		return available.size()

	func get_partial_data(size: int) -> Array:
		var taken := available.slice(0, size)
		available = available.slice(size)
		return [OK, taken]


## Short waits, so a whole suite of silences and renewals takes seconds.
static func _quick() -> FlockRelayConnection.Timing:
	var timing := FlockRelayConnection.Timing.new()
	timing.answer_seconds = 1.0
	timing.connect_seconds = 1.0
	timing.name_lookup_seconds = 2.0
	timing.sockets_tried_at_once = 4
	timing.rounds_of_sockets = 2
	timing.socket_round_seconds = 0.3
	timing.ask_every_seconds = 0.3
	timing.lost_when_silent_seconds = 1.5
	timing.release_answer_seconds = 0.5
	return timing


static func _staggered(next_way_after: float, next_port_after: float) -> FlockRelayConnection.Timing:
	var timing := _quick()
	timing.next_way_after_seconds = next_way_after
	timing.next_port_after_seconds = next_port_after
	return timing


static func _login(port: int, way: String = FlockRelayWire.WAY_UDP, password: String = PASSWORD) -> Dictionary:
	return {"host": "127.0.0.1", "port": port, "way": way, "ipv6": false, "username": USER, "password": password}


func run(t) -> void:
	_wire(t)
	_ways_in(t)
	await _reserving(t)
	await _sending_through_the_relay(t)
	await _refusals(t)
	await _keeping_it(t)
	await _losing_it(t)
	await _choosing_a_way(t)
	await _minting_for_the_seat(t)
	t.test("no relay connection is left running once every test has closed its own")
	t.equal(FlockRelayConnection._running.map(func(connection: FlockRelayConnection) -> String: return connection.way()), [])


func _relay(t) -> FakeRelay:
	var relay := FakeRelay.new()
	t.root.add_child(relay)
	t.check(relay.open() != 0, "the stand-in relay opened (no port of 1000 tried was free for both UDP and TCP)")
	return relay


## Opens [param login] and waits for [signal FlockRelayConnection.opened].
func _open(t, login: Dictionary, timing: FlockRelayConnection.Timing = null) -> FlockResult:
	var connection := FlockRelayConnection.start(login, timing if timing != null else _quick())
	var result: FlockResult = await connection.opened
	if not result.ok:
		await _ended(t, connection)
	return result


## Waits until [param connection]'s thread has ended, so nothing outlives the test.
func _ended(t, connection: FlockRelayConnection) -> void:
	var until := Time.get_ticks_msec() + 5000
	while connection._thread != null and connection._thread.is_alive() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
	await t.settle()


func _close(t, connection: FlockRelayConnection) -> void:
	connection.close()
	await _ended(t, connection)


## Waits up to [param seconds] for packets to arrive at [param connection].
func _arrivals(t, connection: FlockRelayConnection, seconds: float = 2.0) -> Array:
	var until := Time.get_ticks_msec() + int(seconds * 1000)
	var got: Array = []
	while got.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.02)
		got = connection.take_arrivals()
	return got


# ── The wire ─────────────────────────────────────────────────────────────────

func _wire(t) -> void:
	t.section("Relay client: the wire")

	t.test("a message signed with the login key reads back, and its signature holds only for that key")
	var transaction := PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
	var key := FlockRelayWire.login_key(USER, "realm", PASSWORD)
	var bytes := FlockRelayWire.message(FlockRelayWire.ALLOCATE, transaction,
		FlockRelayWire.attribute(FlockRelayWire.USERNAME, USER.to_utf8_buffer()), key)
	var message := FlockRelayWire.read(bytes)
	t.equal(message["kind"], FlockRelayWire.ALLOCATE)
	t.equal(message["transaction"], transaction)
	t.equal(message["attributes"][FlockRelayWire.USERNAME].get_string_from_utf8(), USER)
	t.check(FlockRelayWire.signature_holds(message, key), "signed with this key")
	t.check(not FlockRelayWire.signature_holds(message, FlockRelayWire.login_key(USER, "realm", "another")), "not with another")
	t.check(not FlockRelayWire.signature_holds(FlockRelayWire.read(FlockRelayWire.message(FlockRelayWire.ALLOCATE, transaction, PackedByteArray())), key),
		"an unsigned message holds no signature")

	t.test("the fingerprint is CRC-32 as the standard reads it, and every message carries one last")
	t.equal(FlockRelayWire.crc32("123456789".to_utf8_buffer()), 0xCBF43926)
	t.equal(FlockRelayWire.read_two_bytes(bytes, bytes.size() - 8), FlockRelayWire.FINGERPRINT)
	t.equal(FlockRelayWire.read_four_bytes(bytes, bytes.size() - 4),
		FlockRelayWire.crc32(bytes.slice(0, bytes.size() - 8)) ^ 0x5354554E)

	t.test("an address reads back as it was written; an IPv6 one with the transaction")
	t.equal(FlockRelayWire.read_xor_address(FlockRelayWire.xor_address("198.51.100.7", 50123), transaction),
		{"address": "198.51.100.7", "port": 50123})
	var ipv6 := PackedByteArray([0, 2]) + FlockRelayWire.two_bytes(443 ^ 0x2112)
	var mask := FlockRelayWire.four_bytes(FlockRelayWire.MAGIC_COOKIE) + transaction
	var plain := PackedByteArray([0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
	for i in 16:
		ipv6.append(plain[i] ^ mask[i])
	t.equal(FlockRelayWire.read_xor_address(ipv6, transaction), {"address": "2001:db8:0:0:0:0:0:1", "port": 443})

	t.test("a channel frame is padded to four bytes over a stream and not over UDP; a stream reads frame by frame")
	var frame := FlockRelayWire.channel_frame(0x4001, PackedByteArray([7, 7, 7]), false)
	t.equal(frame.size(), 7)
	var padded := FlockRelayWire.channel_frame(0x4001, PackedByteArray([7, 7, 7]), true)
	t.equal(padded.size(), 8)
	t.check(FlockRelayWire.is_channel_frame(padded))
	t.equal(FlockRelayWire.next_size_on_stream(padded + bytes), 8)
	t.equal(FlockRelayWire.next_size_on_stream(bytes), bytes.size())
	t.equal(FlockRelayWire.next_size_on_stream(PackedByteArray([0x40, 1])), 0, "not until its header has arrived")

	t.test("a message whose length runs past the packet, or with no magic cookie, is not read")
	t.equal(FlockRelayWire.read(bytes.slice(0, bytes.size() - 4)), {})
	var wrong_cookie := bytes.duplicate()
	wrong_cookie[4] = 0
	t.equal(FlockRelayWire.read(wrong_cookie), {})

	t.test("a refusal's code and words are read off its ERROR-CODE")
	t.equal(FlockRelayWire.error_of(PackedByteArray([0, 0, 4, 38]) + "Stale Nonce".to_utf8_buffer()), {"code": 438, "words": "Stale Nonce"})


func _ways_in(t) -> void:
	t.section("Relay client: the ways in Flock lists")

	t.test("every TURN address in Flock's answer is a way in, with its login; STUN, DTLS and bracketed addresses are not")
	var answer := {"ttl": 600, "relay_paused": false, "ice_servers": [
		{"urls": ["stun:stun.example.com:3478"], "username": null, "credential": null},
		{"urls": ["turn:turn.example.com:3478?transport=udp", "turn:turn.example.com:3478?transport=tcp",
			"turns:turn.example.com:5349?transport=tcp", "turns:turn.example.com:443?transport=udp",
			"turn:[2001:db8::1]:3478", "turn:turn.example.com", "turns:turn.example.com", "turn:turn.example.com:0",
			"TURN:turn.example.com:53?transport=UDP"],
			"username": USER, "credential": PASSWORD},
		{"urls": ["turn:no-login.example.com:3478"], "username": "", "credential": ""}]}
	var logins := FlockRelayWire.logins_in(answer)
	var names := logins.map(func(login: Dictionary) -> String: return FlockRelayWire.way_name(login))
	t.equal(names, ["turn.example.com:3478 over UDP", "turn.example.com:3478 over TCP", "turn.example.com:5349 over TLS",
		"turn.example.com:3478 over UDP", "turn.example.com:5349 over TLS", "turn.example.com:53 over UDP"])
	t.equal(logins[0]["username"], USER)
	t.equal(logins[0]["password"], PASSWORD)
	t.equal(FlockRelayWire.logins_in({"ice_servers": [{"urls": "turn:one.example.com", "username": "u", "credential": "p"}]}).size(), 1,
		"a single address given as text")
	t.equal(FlockRelayWire.logins_in(null), [])
	t.equal(FlockRelayWire.logins_in({"ice_servers": "nothing"}), [])

	t.test("ways are tried UDP over IPv4, UDP over IPv6, then TCP and TLS over IPv4, then over IPv6; an address given as an IP has no IPv6 way")
	var ordered := FlockRelayWire.in_the_order_tried([
		{"host": "turn.example.com", "port": 5349, "way": "tls", "ipv6": false},
		{"host": "turn.example.com", "port": 3478, "way": "tcp", "ipv6": false},
		{"host": "198.51.100.1", "port": 3478, "way": "udp", "ipv6": false},
		{"host": "turn.example.com", "port": 3478, "way": "udp", "ipv6": false}])
	t.equal(ordered.map(func(login: Dictionary) -> String: return FlockRelayWire.way_name(login)), [
		"198.51.100.1:3478 over UDP", "turn.example.com:3478 over UDP", "turn.example.com:3478 over UDP on IPv6",
		"turn.example.com:3478 over TCP", "turn.example.com:5349 over TLS",
		"turn.example.com:3478 over TCP on IPv6", "turn.example.com:5349 over TLS on IPv6"])


# ── Reserving an address ─────────────────────────────────────────────────────

func _reserving(t) -> void:
	t.section("Relay client: reserving an address")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()

	t.test("over UDP, the login challenge is answered and the relay's address for this device is read")
	var result := await _open(t, _login(port))
	t.check(result.ok, str(result))
	var connection: FlockRelayConnection = result.value
	t.check(connection.is_open())
	t.equal(connection.relayed_address(), "127.0.0.1")
	t.equal(connection.relayed_port(), relay.clients.values()[0]["relay"].get_local_port())
	t.equal(connection.way(), "127.0.0.1:%d over UDP" % port)
	t.equal(relay.received.get(FlockRelayWire.ALLOCATE), 2, "asked unsigned, challenged, then asked signed")
	t.equal(relay.lifetime_asked, FlockRelayConnection.RESERVATION_SECONDS_ASKED, "the address is asked for ten minutes")

	t.test("closing gives the address back, and tells no loss")
	var told := []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	await _close(t, connection)
	t.equal(relay.releases, 1)
	t.check(connection.has_stopped())
	t.check(not connection.is_open())
	t.equal(told, [])
	t.check(not connection._thread.is_alive(), "its thread ended")

	t.test("over TCP the same, frame by frame")
	result = await _open(t, _login(port, FlockRelayWire.WAY_TCP))
	t.check(result.ok, str(result))
	t.equal(result.value.relayed_address(), "127.0.0.1")
	await _close(t, result.value)
	t.equal(relay.releases, 2)

	t.test("a connection closed while it opens ends as cancelled, and nothing is reserved after")
	relay.silent = true
	var opening := FlockRelayConnection.start(_login(port), _quick())
	opening.close()
	var cancelled: FlockResult = await opening.opened
	t.equal(cancelled.error_code(), FlockError.CANCELLED)
	await _ended(t, opening)
	relay.silent = false

	t.test("an address the relay reserves after the connection was closed is given back")
	relay.hold_allocations = true
	var releases_at_start := relay.releases
	var late_opening := FlockRelayConnection.start(_login(port), _quick())
	var until := Time.get_ticks_msec() + 3000
	while relay.held_answers.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.02)
	late_opening.close()
	relay.hold_allocations = false
	for held: Array in relay.held_answers:
		held[0].call(held[1])
	relay.held_answers.clear()
	var late_result: FlockResult = await late_opening.opened
	t.equal(late_result.error_code(), FlockError.CANCELLED)
	await _ended(t, late_opening)
	await t.wait(0.3)
	t.equal(relay.releases, releases_at_start + 1, "the reservation answered after the close was released")
	t.equal(relay.clients.size(), 0)

	t.test("an address the relay reserves but answers too late for is given back, and the opening is unreachable")
	relay.hold_allocations = true
	releases_at_start = relay.releases
	var too_late := await _open(t, _login(port))
	relay.hold_allocations = false
	relay.held_answers.clear()
	t.equal(too_late.error_code(), FlockError.RELAY_UNREACHABLE)
	t.equal(relay.releases, releases_at_start + 1, "the address reserved meanwhile was released")
	t.equal(relay.clients.size(), 0)

	t.test("a closed connection is freed once its owner lets go, even with an ask unanswered at the close")
	connection = (await _open(t, _login(port))).value
	relay.silent = true
	await t.wait(0.4)
	await _close(t, connection)
	relay.silent = false
	var gone: WeakRef = weakref(connection)
	connection = null
	await t.settle()
	t.check(gone.get_ref() == null, "nothing holds the closed connection")
	for left: Dictionary in relay.clients.values():
		left["relay"].close()
	relay.clients.clear()

	t.test("closing and waiting ends the thread before it returns, and the address is given back")
	connection = (await _open(t, _login(port))).value
	var releases_before := relay.releases
	var started_at := Time.get_ticks_msec()
	connection.close_and_wait()
	t.check(not connection._thread.is_alive(), "its thread ended")
	t.check(Time.get_ticks_msec() - started_at <= 1500, "waited %d ms" % (Time.get_ticks_msec() - started_at))
	await t.wait(0.3)
	t.equal(relay.releases, releases_before + 1, "the release went out before the thread ended")
	await t.settle()

	t.test("every connection still running is closed and waited for at once, as when the game quits")
	var first: FlockRelayConnection = (await _open(t, _login(port))).value
	var second: FlockRelayConnection = (await _open(t, _login(port, FlockRelayWire.WAY_TCP))).value
	FlockRelayConnection.close_all_and_wait()
	t.check(first.has_stopped() and second.has_stopped())
	t.check(not first._thread.is_alive() and not second._thread.is_alive(), "both threads ended")
	t.equal(FlockRelayConnection._running.size(), 0)
	await t.settle()

	t.test("a Flock node leaving the tree closes every relay connection")
	var client: Node = preload("res://addons/flock/core/flock_client.gd").new()
	t.root.add_child(client)
	connection = (await _open(t, _login(port))).value
	t.root.remove_child(client)
	t.check(connection.has_stopped(), "closed as the node left")
	t.check(not connection._thread.is_alive(), "and its thread ended")
	client.free()
	await t.settle()

	t.test("a reservation that names no address is refused, and given back")
	relay.omit_relayed_address = true
	releases_before = relay.releases
	result = await _open(t, _login(port))
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(not result.ok and result.error.message.contains("did not say which"), str(result))
	await t.wait(0.3)
	t.equal(relay.releases, releases_before + 1)
	relay.omit_relayed_address = false
	relay.queue_free()


# ── Data through the relay ───────────────────────────────────────────────────

func _sending_through_the_relay(t) -> void:
	t.section("Relay client: packets through the relay")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()
	var host: FlockRelayConnection = (await _open(t, _login(port))).value
	var player: FlockRelayConnection = (await _open(t, _login(port, FlockRelayWire.WAY_TCP))).value

	t.test("a player's packets reach a host that let its relay address in, through a channel, and the answer comes back")
	host.allow(player.relayed_address())
	await t.wait(0.2)
	player.send_to(host.relayed_address(), host.relayed_port(), "ping 1".to_utf8_buffer())
	player.send_to(host.relayed_address(), host.relayed_port(), "ping 2".to_utf8_buffer())
	var at_host := await _arrivals(t, host)
	await t.wait(0.1)
	at_host += host.take_arrivals()
	t.equal(at_host.map(func(arrival: Array) -> String: return arrival[2].get_string_from_utf8()), ["ping 1", "ping 2"],
		"the packets sent before the channel was bound waited for it, in order")
	t.equal(at_host[0][0], player.relayed_address())
	t.equal(at_host[0][1], player.relayed_port())
	host.send_to(player.relayed_address(), player.relayed_port(), "pong".to_utf8_buffer())
	var at_player := await _arrivals(t, player)
	t.equal(at_player.map(func(arrival: Array) -> String: return arrival[2].get_string_from_utf8()), ["pong"])

	t.test("a refused opening is kept for the owner to read")
	relay.refuse_peer = "192.0.2.9"
	host.allow("192.0.2.9")
	await t.wait(0.3)
	t.equal(host.refusal_of("192.0.2.9").code if host.refusal_of("192.0.2.9") != null else "", FlockError.RELAY_REFUSED)
	t.check(host.refusal_of(player.relayed_address()) == null, "the one it let in was not refused")

	t.test("a peer reached through a channel is kept let in, as an opening renewed with the rest")
	t.check(player._openings.has(host.relayed_address()), str(player._openings))

	t.test("over TLS, every record waiting is read in one pass, though each poll hands over only one")
	var reading := FlockRelayConnection.new()
	reading._tcp = StreamPeerTCP.new()
	reading._tcp.connect_to_host("127.0.0.1", port)
	var connecting_until := Time.get_ticks_msec() + 2000
	while reading._tcp.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() < connecting_until:
		await t.process_frame
		reading._tcp.poll()
	var records := OneRecordAPoll.new()
	for text in ["one", "two", "three"]:
		records.waiting.append(FlockRelayWire.channel_frame(FlockRelayWire.FIRST_CHANNEL, text.to_utf8_buffer(), true))
	reading._stream = records
	reading._channel_peers[FlockRelayWire.FIRST_CHANNEL] = "192.0.2.5:4000"
	reading._read_everything()
	t.equal(reading.take_arrivals().map(func(arrival: Array) -> String: return arrival[2].get_string_from_utf8()),
		["one", "two", "three"])
	reading._tcp.disconnect_from_host()

	t.test("a channel frame longer than the packet carrying it is dropped; counter-case: a whole one arrives")
	var host_side: Dictionary = {}
	for client: Dictionary in relay.clients.values():
		if client["relay"].get_local_port() == host.relayed_port():
			host_side = client
	var to_player: int = host._channels["%s:%d" % [player.relayed_address(), player.relayed_port()]]["number"]
	host_side["reply"].call(FlockRelayWire.two_bytes(to_player) + FlockRelayWire.two_bytes(100) + "short".to_utf8_buffer())
	await t.wait(0.3)
	t.equal(host.take_arrivals(), [])
	host_side["reply"].call(FlockRelayWire.two_bytes(to_player) + FlockRelayWire.two_bytes(5) + "whole".to_utf8_buffer())
	var whole := await _arrivals(t, host)
	t.equal(whole.map(func(arrival: Array) -> String: return arrival[2].get_string_from_utf8()), ["whole"])

	t.test("an IPv6 peer is refused, saying why")
	player.send_to("::1", 5, "hello".to_utf8_buffer())
	await t.wait(0.3)
	var ipv6_refusal := player.refusal_of("::1")
	t.check(ipv6_refusal != null and ipv6_refusal.message.contains("IPv4 relay addresses only"), str(ipv6_refusal))

	t.test("a packet too large for a channel is not sent; counter-case: a large one that fits is")
	var too_large := PackedByteArray()
	too_large.resize(FlockRelayConnection.LARGEST_PACKET + 1)
	host.take_arrivals()
	player.send_to(host.relayed_address(), host.relayed_port(), too_large)
	too_large.resize(60000)  # what a UDP packet the relay forwards can carry
	player.send_to(host.relayed_address(), host.relayed_port(), too_large)
	var sizes: Array = []
	var until := Time.get_ticks_msec() + 2000
	while sizes.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
		sizes = host.take_arrivals().map(func(arrival: Array) -> int: return arrival[2].size())
	t.equal(sizes, [60000])

	t.test("a channel request left unanswered is asked again, and the packets held for it go out")
	var retrying := _quick()
	retrying.retry_renewal_seconds = 0.3
	var late: FlockRelayConnection = (await _open(t, _login(port), retrying)).value
	host.allow(late.relayed_address())
	await t.wait(0.2)
	relay.ignore_channel_binds_until = Time.get_ticks_msec() + 1500
	late.send_to(host.relayed_address(), host.relayed_port(), "held".to_utf8_buffer())
	var held_arrivals := await _arrivals(t, host, 6.0)
	t.equal(held_arrivals.map(func(arrival: Array) -> String: return arrival[2].get_string_from_utf8()), ["held"])
	t.check(late.refusal_of(host.relayed_address()) == null, "no refusal kept for it")
	await _close(t, late)

	t.test("nothing handed over after close is sent")
	var stranger: FlockRelayConnection = (await _open(t, _login(port))).value
	await _close(t, stranger)
	stranger.send_to(host.relayed_address(), host.relayed_port(), "late".to_utf8_buffer())
	t.equal(stranger._outbox, [])
	await _close(t, host)
	await _close(t, player)
	relay.queue_free()


# ── Refusals ─────────────────────────────────────────────────────────────────

func _refusals(t) -> void:
	t.section("Relay client: refusals")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()

	t.test("a wrong login is refused as relay_refused, naming the login")
	var result := await _open(t, _login(port, FlockRelayWire.WAY_UDP, "not-the-password"))
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("refused the login Flock minted (401"), result.error.message)
	t.check(result.error.fix.contains("fresh login"), result.error.fix)

	t.test("a wrong login answered with 400, as Cloudflare's relay does, is still told as the login refused")
	relay.wrong_login_code = 400
	result = await _open(t, _login(port, FlockRelayWire.WAY_UDP, "not-the-password"))
	relay.wrong_login_code = 401
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("refused the login Flock minted (400"), result.error.message)
	t.check(result.error.fix.contains("fresh login"), result.error.fix)

	t.test("counter-case: a 400 before any challenge, with nothing signed yet, is not told as a login refused")
	relay.refuse_unsigned_allocate = 400
	result = await _open(t, _login(port))
	relay.refuse_unsigned_allocate = 0
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("refused an address (400"), result.error.message)
	t.check(not result.error.message.contains("login"), result.error.message)

	t.test("a relay with no room is refused as relay_refused, with the fix to try again shortly")
	relay.refuse_allocate = 486
	result = await _open(t, _login(port))
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("no room") and result.error.message.contains("486"), result.error.message)
	t.check(result.error.fix.contains("shortly"), result.error.fix)

	t.test("any other code is refused as relay_refused with the relay's code, and the hint is the fix")
	relay.refuse_allocate = 420
	result = await _open(t, _login(port))
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("420"), result.error.message)
	t.check(not FlockErrorHints.for_failure(result.error).is_empty())
	relay.refuse_allocate = 0

	t.test("an answer signed with another key is nobody's answer: the request goes unanswered")
	relay.sign_wrongly = true
	result = await _open(t, _login(port))
	t.equal(result.error_code(), FlockError.RELAY_UNREACHABLE)
	t.check(result.error.message.contains("did not answer the request for an address"), result.error.message)
	relay.sign_wrongly = false

	t.test("counter-case: the same relay answering with the right key reserves")
	result = await _open(t, _login(port))
	t.check(result.ok, str(result))
	await _close(t, result.value)
	relay.queue_free()


# ── Keeping the address ──────────────────────────────────────────────────────

func _keeping_it(t) -> void:
	t.section("Relay client: keeping the address")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()
	relay.lifetime = 2
	var timing := _quick()
	timing.renew_channels_every_seconds = 0.5
	timing.renew_openings_every_seconds = 0.5
	var connection: FlockRelayConnection = (await _open(t, _login(port), timing)).value
	var told := []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	connection.allow("127.0.0.1")
	connection.send_to("127.0.0.1", 9, PackedByteArray([1]))

	t.test("the relay is asked, the address renewed at half its lifetime, openings and channels renewed, past the time it was silent enough to be lost")
	await t.wait(2.5)
	t.check(relay.received.get(FlockRelayWire.BINDING, 0) >= 5, "asked %d times" % relay.received.get(FlockRelayWire.BINDING, 0))
	t.check(relay.received.get(FlockRelayWire.REFRESH, 0) >= 2, "renewed %d times" % relay.received.get(FlockRelayWire.REFRESH, 0))
	t.check(relay.received.get(FlockRelayWire.CREATE_PERMISSION, 0) >= 3, "openings %d" % relay.received.get(FlockRelayWire.CREATE_PERMISSION, 0))
	t.check(relay.received.get(FlockRelayWire.CHANNEL_BIND, 0) >= 3, "channels %d" % relay.received.get(FlockRelayWire.CHANNEL_BIND, 0))
	t.check(connection.is_open())
	t.equal(told, [])

	t.test("a stale nonce is answered by sending again with the new one, and the address is kept")
	relay.stale_nonce_next = "nonce-2"
	await t.wait(1.2)
	t.check(relay.stale_nonces_sent >= 1, "the relay sent %d stale nonces" % relay.stale_nonces_sent)
	t.equal(connection._nonce, "nonce-2")
	t.check(connection.is_open())
	t.equal(told, [])

	t.test("an opening whose renewal the relay refuses is kept for the owner to read, and the address stays")
	relay.refuse_peer = "127.0.0.1"
	await t.wait(1.0)
	var refusal := connection.refusal_of("127.0.0.1")
	t.equal(refusal.code if refusal != null else "", FlockError.RELAY_REFUSED)
	t.check(refusal != null and refusal.message.contains("keep letting packets in"), str(refusal))
	t.check(connection.is_open())
	t.equal(told, [])
	relay.refuse_peer = ""

	t.test("the release after a stale nonce goes again with the new one")
	relay.stale_nonce_next = "nonce-3"
	await _close(t, connection)
	t.equal(relay.releases, 1)
	relay.queue_free()


# ── Losing it ────────────────────────────────────────────────────────────────

func _losing_it(t) -> void:
	t.section("Relay client: losing the address")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()

	t.test("a relay that answers nothing is told lost once, after the silence it is allowed")
	var connection: FlockRelayConnection = (await _open(t, _login(port))).value
	var told := []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	var went_silent := Time.get_ticks_msec()
	relay.silent = true
	var until := Time.get_ticks_msec() + 4000
	while told.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
	var waited := (Time.get_ticks_msec() - went_silent) / 1000.0
	t.equal(told.size(), 1)
	t.equal(told[0].code if not told.is_empty() else "", FlockError.RELAY_LOST)
	t.check(not told.is_empty() and told[0].message.contains("answered nothing for 1.5 s"), str(told))
	t.check(waited >= 1.1 and waited <= 2.5, "lost after %.2f s" % waited)
	t.check(connection.has_stopped())
	await _ended(t, connection)
	t.equal(relay.releases, 0, "a lost address is not released: the relay no longer hears this device")
	relay.silent = false

	t.test("a renewal the relay no longer knows loses the address at once")
	relay.lifetime = 1
	relay.refuse_refresh = 437
	connection = (await _open(t, _login(port))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	await t.wait(1.2)
	t.equal(told.size(), 1)
	t.check(not told.is_empty() and told[0].message.contains("no longer knows it"), str(told))
	await _ended(t, connection)

	t.test("a renewal refused otherwise is tried again until the address lapses, then lost")
	relay.lifetime = 2
	relay.refuse_refresh = 500
	var timing := _quick()
	timing.retry_renewal_seconds = 0.3
	connection = (await _open(t, _login(port), timing)).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	var renewals_before: int = relay.received.get(FlockRelayWire.REFRESH, 0)
	await t.wait(2.6)
	t.equal(told.size(), 1)
	t.check(relay.received.get(FlockRelayWire.REFRESH, 0) - renewals_before >= 3, "renewal tried again")
	t.check(not told.is_empty() and told[0].message.contains("500"), str(told))
	await _ended(t, connection)
	relay.refuse_refresh = 0
	relay.lifetime = 600

	t.test("a refusal sent unsigned to a signed renewal is nobody's: the address lapses unrenewed instead")
	relay.lifetime = 1
	relay.refuse_refresh = 437
	relay.unsigned_refusals = true
	connection = (await _open(t, _login(port))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	until = Time.get_ticks_msec() + 4000
	while told.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
	t.check(not told.is_empty() and told[0].message.contains("no renewal was answered"), str(told))
	await _ended(t, connection)
	relay.unsigned_refusals = false
	relay.refuse_refresh = 0
	relay.lifetime = 600

	t.test("a relay that stops taking this device's packets over TCP is lost, and the thread is not held up")
	var receiver: FlockRelayConnection = (await _open(t, _login(port))).value
	connection = (await _open(t, _login(port, FlockRelayWire.WAY_TCP))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	receiver.allow(connection.relayed_address())
	await t.wait(0.2)
	connection.send_to(receiver.relayed_address(), receiver.relayed_port(), "first".to_utf8_buffer())
	await _arrivals(t, receiver)
	relay.stop_reading = true
	var big := PackedByteArray()
	big.resize(60000)
	for _i in 400:
		connection.send_to(receiver.relayed_address(), receiver.relayed_port(), big)
	until = Time.get_ticks_msec() + 5000
	while told.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
	t.check(not told.is_empty() and told[0].message.contains("stopped taking"), str(told))
	await _ended(t, connection)
	relay.stop_reading = false
	relay.hang_up()
	await _close(t, receiver)

	t.test("a relay that hangs up a TCP connection is told lost")
	connection = (await _open(t, _login(port, FlockRelayWire.WAY_TCP))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	relay.hang_up()
	until = Time.get_ticks_msec() + 2000
	while told.is_empty() and Time.get_ticks_msec() < until:
		await t.wait(0.05)
	t.equal(told.size(), 1)
	t.check(not told.is_empty() and told[0].message.contains("closed the connection"), str(told))
	await _ended(t, connection)

	t.test("a relay that never answers an ask is judged by its renewals, not by the silence after them")
	relay.ignore_bindings = 1000000
	connection = (await _open(t, _login(port, FlockRelayWire.WAY_TCP))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	await t.wait(2.5)
	t.equal(told, [])
	t.check(connection.is_open())
	await _close(t, connection)
	relay.ignore_bindings = 0

	t.test("counter-case: a relay that keeps answering is not lost in the same time")
	connection = (await _open(t, _login(port))).value
	told = []
	connection.lost.connect(func(error: FlockError) -> void: told.append(error))
	await t.wait(2.5)
	t.equal(told, [])
	await _close(t, connection)
	relay.queue_free()


# ── Which way in ─────────────────────────────────────────────────────────────

func _choosing_a_way(t) -> void:
	t.section("Relay client: which way in")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()
	var nobody := PacketPeerUDP.new()
	nobody.bind(0, "127.0.0.1")
	var dead_port := nobody.get_local_port()

	t.test("a relay that answers only some ports is still reached: the first socket it answered is kept")
	relay.ignore_bindings = 3
	var result := await _open(t, _login(port))
	t.check(result.ok, str(result))
	if result.ok:
		await _close(t, result.value)

	t.test("a relay that answers none of the ports in any round is unreachable, naming the way and the tries")
	relay.ignore_bindings = 1000
	result = await _open(t, _login(port))
	t.equal(result.error_code(), FlockError.RELAY_UNREACHABLE)
	t.check(result.error.message.contains("127.0.0.1:%d over UDP did not answer from any of 8 ports in 2 rounds" % port), result.error.message)
	relay.ignore_bindings = 0

	t.test("a name that cannot be looked up is unreachable, naming it")
	var unnamed := _login(port)
	unnamed["host"] = "no-such-relay.invalid"
	result = await _open(t, unnamed)
	t.equal(result.error_code(), FlockError.RELAY_UNREACHABLE)
	t.check(result.error.message.contains("no-such-relay.invalid could not be looked up"), result.error.message)

	t.test("UDP blocked: the TCP way gets in, it is the one kept, and the way it took is printed")
	var opening := FlockRelayWays.open_first([_login(dead_port), _login(port, FlockRelayWire.WAY_TCP)], _staggered(0.4, 0.1))
	result = await t.await_request(opening)
	t.check(result.ok, str(result))
	t.equal(result.value.way() if result.ok else "", "127.0.0.1:%d over TCP" % port)
	if result.ok:
		await _close(t, result.value)

	t.test("a way that fails starts the next at once, not after its time")
	var started_at := Time.get_ticks_msec()
	opening = FlockRelayWays.open_first([_login(dead_port, FlockRelayWire.WAY_TCP), _login(port, FlockRelayWire.WAY_TCP)], _staggered(30.0, 30.0))
	result = await t.await_request(opening)
	t.check(result.ok, str(result))
	t.check(Time.get_ticks_msec() - started_at < 3000, "opened after %d ms" % (Time.get_ticks_msec() - started_at))
	if result.ok:
		await _close(t, result.value)

	t.test("two ways that both open: one is kept and the other is given back")
	opening = FlockRelayWays.open_first([_login(port), _login(port, FlockRelayWire.WAY_TCP)], _staggered(0.0, 0.0))
	result = await t.await_request(opening)
	t.check(result.ok, str(result))
	await t.wait(1.0)
	t.equal(relay.clients.size(), 1, "the TCP way's address was given back")
	if result.ok:
		await _close(t, result.value)

	t.test("no way in: relay_unreachable naming every way tried and why each failed")
	var dead_tcp := _login(dead_port, FlockRelayWire.WAY_TCP)
	opening = FlockRelayWays.open_first([_login(dead_port), dead_tcp], _staggered(0.2, 0.1))
	result = await t.await_request(opening, 8.0)
	t.equal(result.error_code(), FlockError.RELAY_UNREACHABLE)
	t.check(result.error.message.begins_with("No way in to Flock's relay opened."), result.error.message)
	t.check(result.error.message.contains("127.0.0.1:%d over UDP" % dead_port), result.error.message)
	t.check(result.error.message.contains("127.0.0.1:%d over TCP" % dead_port), result.error.message)
	t.check(not FlockErrorHints.for_failure(result.error).is_empty())

	t.test("a refusal from the main server is told rather than a blocked way")
	opening = FlockRelayWays.open_first([_login(dead_port), _login(port, FlockRelayWire.WAY_TCP, "wrong")], _staggered(0.2, 0.1))
	result = await t.await_request(opening, 8.0)
	t.equal(result.error_code(), FlockError.RELAY_REFUSED)
	t.check(result.error.message.contains("over UDP") and result.error.message.contains("refused the login"), result.error.message)

	t.test("Flock listing no way in is relay_not_offered")
	result = await t.await_request(FlockRelayWays.open_first([]))
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)

	t.test("cancelling the request closes every way still opening")
	relay.silent = true
	opening = FlockRelayWays.open_first([_login(port), _login(port, FlockRelayWire.WAY_TCP)], _staggered(0.05, 0.05))
	await t.wait(0.2)
	opening.cancel()
	await t.wait(0.3)
	t.equal(relay.clients.size(), 0)
	relay.silent = false
	await t.wait(1.0)
	nobody.close()
	relay.queue_free()


# ── Logins minted for the seat ───────────────────────────────────────────────

func _minting_for_the_seat(t) -> void:
	t.section("Relay client: logins minted for the seat")
	var relay := _relay(t)
	var port := relay.udp.get_local_port()
	var kit: Dictionary = await DirectSuite.new()._holding(t, DirectSuite.FRIEND)
	var provider: FlockMultiplayerProvider = kit["provider"]
	var held: FlockMultiplayerSession = kit["held"]
	var answer := func(urls: Array, paused: bool = false) -> Dictionary:
		return {"text": PartySuite._enveloped(JSON.stringify({"ttl": 600, "relay_paused": paused, "ice_servers": [
			{"urls": ["stun:127.0.0.1:%d" % port], "username": null, "credential": null},
			{"urls": urls, "username": USER, "credential": PASSWORD}]}))}

	t.test("the logins are asked for with the session, and the relay Flock lists is opened")
	kit["http"].routes[MINT] = [answer.call(["turn:127.0.0.1:%d?transport=udp" % port])]
	var stun_servers_before: Variant = provider._stun_servers
	provider._stun_servers = null
	var result: FlockResult = await t.await_request(provider._open_relay(held, _quick()))
	t.check(result.ok, str(result))
	t.equal(JSON.parse_string(kit["http"].bodies[MINT]), {"session_id": held.id})
	t.equal(provider._stun_servers, [{"host": "127.0.0.1", "port": port}], "the STUN servers it lists kept, for a direct path")
	provider._stun_servers = stun_servers_before
	if result.ok:
		await _close(t, result.value)

	t.test("an answer with STUN alone is relay_not_offered, saying the relay is off; a paused one says paused")
	kit["http"].routes[MINT] = [{"text": DirectSuite._stun_answer(["stun:127.0.0.1:%d" % port])}]
	result = await t.await_request(provider._open_relay(held, _quick()))
	t.equal(result.error_code(), FlockError.RELAY_NOT_OFFERED)
	t.check(result.error.message.contains("switched off"), result.error.message)
	kit["http"].routes[MINT] = [{"text": PartySuite._enveloped('{"ttl":0,"relay_paused":true,"ice_servers":[{"urls":["stun:x"],"username":null,"credential":null}]}')}]
	result = await t.await_request(provider._open_relay(held, _quick()))
	t.check(result.error.message.contains("paused"), result.error.message)

	t.test("an answer without its list of servers, or with logins in no form this SDK uses, is unreadable with a fix, not switched off")
	for unreadable in ['{"ttl":600,"relay_paused":false}', '{"ttl":600,"relay_paused":false,"ice_servers":{"urls":["turn:127.0.0.1"]}}',
			'{"ttl":600,"relay_paused":false,"ice_servers":[{"urls":["turn:[::1]:3478"],"username":"u","credential":"c"}]}']:
		kit["http"].routes[MINT] = [{"text": PartySuite._enveloped(unreadable)}]
		result = await t.await_request(provider._open_relay(held, _quick()))
		t.equal(result.error_code(), FlockError.INVALID_RESPONSE, unreadable)
		t.check(not result.ok and not result.error.message.contains("switched off") and not result.error.fix.is_empty(),
			result.error.describe() if not result.ok else "")

	t.test("Flock's refusal keeps its own code")
	kit["http"].routes[MINT] = [PartySuite._refusal(429, "multiplayer.seat_mint_limit", "This seat has drawn the most relay credentials a seat may (10)")]
	result = await t.await_request(provider._open_relay(held, _quick()))
	t.equal(result.error_code(), "multiplayer.seat_mint_limit")

	t.test("a relay that opens in the same frame its request is cancelled gives the address back")
	kit["http"].routes[MINT] = [answer.call(["turn:127.0.0.1:%d?transport=udp" % port])]
	relay.silent = true
	var before: Array = FlockRelayConnection._running.duplicate()
	var opening: FlockRequest = provider._open_relay(held, _quick())
	var started: FlockRelayConnection = null
	for frame in 300:
		await t.wait(0.01)
		for running in FlockRelayConnection._running:
			if not running in before:
				started = running
		if started != null:
			break
	t.check(started != null, "the relay began opening")
	if started != null:
		# Connected after the race's own handler: the race has completed, its answer not yet handed on.
		started.opened.connect(func(_result: FlockResult) -> void: opening.cancel(), CONNECT_ONE_SHOT)
	relay.silent = false
	result = await t.await_request(opening, 5.0)
	t.equal(result.error_code(), FlockError.CANCELLED)
	await t.wait(1.0)
	t.check(started == null or started.has_stopped(), "the relay that opened was closed")
	t.equal(relay.clients.size(), 0, "the address was given back")

	t.test("a session that ends while the relay opens gives the address back, and says the session ended")
	kit["http"].routes[MINT] = [answer.call(["turn:127.0.0.1:%d?transport=udp" % port])]
	relay.silent = true
	opening = provider._open_relay(held, _quick())
	await t.wait(0.2)
	held._end("ended")
	relay.silent = false
	result = await t.await_request(opening, 5.0)
	t.check(not result.ok and result.error.message.contains("session has ended"), str(result))
	await t.wait(1.0)
	t.equal(relay.clients.size(), 0, "the address reserved meanwhile was given back")

	t.test("an ended session asks for nothing")
	kit["http"].calls.clear()
	held._end("ended")
	result = await t.await_request(provider._open_relay(held, _quick()))
	t.check(not result.ok)
	t.equal(kit["http"].calls.size(), 0, "nothing sent")

	DirectSuite.new()._free(kit)

	t.test("a session that ends while its logins are minted opens nothing")
	kit = await DirectSuite.new()._holding(t, DirectSuite.FRIEND)
	provider = kit["provider"]
	held = kit["held"]
	kit["http"].routes[MINT] = [answer.call(["turn:127.0.0.1:%d?transport=udp" % port])]
	var allocations_before: int = relay.received.get(FlockRelayWire.ALLOCATE, 0)
	opening = provider._open_relay(held, _quick())
	held._end("ended")
	result = await t.await_request(opening, 5.0)
	t.check(not result.ok and result.error.message.contains("session has ended"), str(result))
	await t.wait(0.5)
	t.equal(relay.received.get(FlockRelayWire.ALLOCATE, 0), allocations_before, "no address asked for")
	DirectSuite.new()._free(kit)
	relay.queue_free()
	await t.settle()
