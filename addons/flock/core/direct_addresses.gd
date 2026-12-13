class_name FlockDirectAddresses
extends RefCounted

## How a device is reached directly: its LAN addresses, read off its network
## adapters, and its public address, from one request to a STUN server Flock
## lists. Also which of a host's published addresses a player connects to. The
## SDK's own; a game reads [member FlockMultiplayerSession.connection].

## The mode of a direct connection, and the values it carries on the wire.
const MODE_DIRECT := "direct"
## The address players on another network connect to: the public one, else a LAN one.
const ADDRESS := "address"
const PORT := "port"
## The LAN address most likely to be the one players on the host's network reach.
const LAN_ADDRESS := "lan_address"
## Every LAN address the host has, most likely first: a device with a virtual
## adapter (a virtual machine's, a container's) has several.
const LAN_ADDRESSES := "lan_addresses"
const PUBLIC_ADDRESS := "public_address"

## A STUN server answers in about 100 ms; one silent this long is out of reach.
const STUN_WAIT_SECONDS := 2.0
const _SEND_AGAIN_MILLISECONDS := 500
const _DEFAULT_STUN_PORT := 3478
const _MAGIC_COOKIE := 0x2112A442
const _BINDING_REQUEST := 0x0001
const _BINDING_SUCCESS := 0x0101
const _MAPPED_ADDRESS := 0x0001
const _XOR_MAPPED_ADDRESS := 0x0020


## The IPv4 addresses among [param local] that other devices could reach: no
## loopback or link-local address. Most likely first: 192.168.x.x, then 10.x.x.x,
## then 172.16.x.x to 172.31.x.x (where virtual adapters usually sit), then any other.
static func lan_addresses(local: PackedStringArray) -> PackedStringArray:
	var ranked: Array = []
	for address in local:
		if not is_ipv4(address) or address.begins_with("127.") or address.begins_with("169.254.") \
				or address == "0.0.0.0":
			continue
		ranked.append([_rank(address), ranked.size(), address])
	ranked.sort()
	var found := PackedStringArray()
	for entry in ranked:
		found.append(entry[2])
	return found


static func _rank(address: String) -> int:
	var parts := address.split(".")
	if parts[0] == "192" and parts[1] == "168":
		return 0
	if parts[0] == "10":
		return 1
	if parts[0] == "172" and int(parts[1]) >= 16 and int(parts[1]) <= 31:
		return 2
	return 3


## A dotted IPv4 address (four numbers from 0 to 255).
static func is_ipv4(value: Variant) -> bool:
	if not value is String:
		return false
	var parts := (value as String).split(".")
	if parts.size() != 4:
		return false
	for part in parts:
		if part.is_empty() or part.length() > 3 or not part.is_valid_int() or int(part) > 255 or not part.lstrip("0123456789").is_empty():
			return false
	return true


## The values a direct connection publishes for [param port]: [param lan] and
## [param public_address] as found, the unknown left out. Empty when neither is known.
static func direct_values(lan: PackedStringArray, public_address: String, port: int) -> Dictionary:
	if lan.is_empty() and public_address.is_empty():
		return {}
	var values := {"mode": MODE_DIRECT, ADDRESS: public_address if not public_address.is_empty() else lan[0], PORT: port}
	if not lan.is_empty():
		values[LAN_ADDRESS] = lan[0]
		values[LAN_ADDRESSES] = Array(lan)
	if not public_address.is_empty():
		values[PUBLIC_ADDRESS] = public_address
	return values


## True when the player's public address decides which of [param connection]'s
## addresses to use: the host published a LAN address and a public one.
static func needs_public_address(connection: Dictionary) -> bool:
	return not _lan_list(connection).is_empty() and is_ipv4(connection.get(PUBLIC_ADDRESS))


## Where a player connects to reach the host of [param connection]:
## `{"address", "port", "is_lan"}`, or empty when it holds no IPv4 address and
## port. A player sharing the host's public address ([param my_public_address])
## is on its network and takes the host's LAN address nearest its own
## ([param my_lan]), as does every player when the host published no public
## address (only its network reaches it); anyone else takes the published address.
static func choose(connection: Dictionary, my_public_address: String, my_lan: PackedStringArray) -> Dictionary:
	var port := _port_of(connection.get(PORT))
	if port == 0:
		return {}
	var lan := _lan_list(connection)
	var public_address: String = connection[PUBLIC_ADDRESS] if is_ipv4(connection.get(PUBLIC_ADDRESS)) else ""
	if not lan.is_empty() and (public_address.is_empty() or my_public_address == public_address):
		return {"address": _nearest(lan, my_lan), "port": port, "is_lan": true}
	var chosen: String = connection[ADDRESS] if is_ipv4(connection.get(ADDRESS)) else public_address
	if chosen.is_empty() and not lan.is_empty():
		chosen = lan[0]
	if chosen.is_empty():
		return {}
	return {"address": chosen, "port": port, "is_lan": lan.has(chosen)}


## A whole number from 1 to 65535, as JSON gives it (a float) or as text; else 0.
static func _port_of(value: Variant) -> int:
	if value is String and (value as String).is_valid_int():
		value = int(value)
	if (value is float or value is int) and float(value) == floorf(float(value)) and value >= 1 and value <= 65535:
		return int(value)
	return 0


## The host's LAN addresses, most likely first: the list when there is one,
## else the single one.
static func _lan_list(connection: Dictionary) -> PackedStringArray:
	var found := PackedStringArray()
	var listed: Variant = connection.get(LAN_ADDRESSES)
	if listed is Array:
		for address in listed:
			if is_ipv4(address) and not found.has(address):
				found.append(address)
	if found.is_empty() and is_ipv4(connection.get(LAN_ADDRESS)):
		found.append(connection[LAN_ADDRESS])
	return found


## The address in [param theirs] sharing the most leading bits with one of
## [param mine]; on a tie, the first (the host's most likely).
static func _nearest(theirs: PackedStringArray, mine: PackedStringArray) -> String:
	var best := theirs[0]
	var best_bits := -1
	for address in theirs:
		for own in mine:
			if not is_ipv4(own):
				continue
			var bits := _shared_bits(address, own)
			if bits > best_bits:
				best_bits = bits
				best = address
	return best


static func _shared_bits(a: String, b: String) -> int:
	var difference := _as_number(a) ^ _as_number(b)
	var bits := 32
	while difference != 0:
		difference >>= 1
		bits -= 1
	return bits


static func _as_number(address: String) -> int:
	var parts := address.split(".")
	return (int(parts[0]) << 24) | (int(parts[1]) << 16) | (int(parts[2]) << 8) | int(parts[3])


# ── STUN ────────────────────────────────────────────────────────────────────

## The STUN servers Flock's relay-credentials answer lists, each `{"host", "port"}`.
## Only plain `stun:` entries over IPv4: `stuns:` and IPv6 hosts are left out,
## since the request is plain UDP.
static func stun_servers_in(answer: Variant) -> Array:
	var found: Array = []
	var entries: Variant = answer.get("ice_servers") if answer is Dictionary else null
	if not entries is Array:
		return found
	for entry in entries:
		var urls: Variant = entry.get("urls") if entry is Dictionary else null
		if not urls is Array:
			continue
		for url in urls:
			var server := _stun_server(url)
			if not server.is_empty():
				found.append(server)
	return found


static func _stun_server(url: Variant) -> Dictionary:
	if not url is String or not (url as String).to_lower().begins_with("stun:"):
		return {}
	var rest: String = (url as String).substr(5).get_slice("?", 0)
	if rest.is_empty() or rest.begins_with("["):
		return {}
	var colon := rest.rfind(":")
	if colon < 0:
		return {"host": rest, "port": _DEFAULT_STUN_PORT}
	var port := _port_of(rest.substr(colon + 1))
	if colon == 0 or port == 0:
		return {}
	return {"host": rest.substr(0, colon), "port": port}


## A binding request with [param transaction] (12 bytes).
static func stun_request(transaction: PackedByteArray) -> PackedByteArray:
	# The type, a length of 0, then the magic cookie, all big-endian.
	return PackedByteArray([0x00, _BINDING_REQUEST, 0x00, 0x00, 0x21, 0x12, 0xA4, 0x42]) + transaction


## The IPv4 address a binding success answering [param transaction] names (the
## XOR-MAPPED-ADDRESS, else the older MAPPED-ADDRESS); empty for anything else.
static func public_address_in_stun_answer(answer: PackedByteArray, transaction: PackedByteArray) -> String:
	var seen_at := public_endpoint_in_stun_answer(answer, transaction)
	return seen_at.left(seen_at.rfind(":")) if not seen_at.is_empty() else ""


## The same answer's IPv4 address and port, "a.b.c.d:port"; empty for anything else.
static func public_endpoint_in_stun_answer(answer: PackedByteArray, transaction: PackedByteArray) -> String:
	if answer.size() < 20 or _u16(answer, 0) != _BINDING_SUCCESS or _u32(answer, 4) != _MAGIC_COOKIE:
		return ""
	for i in 12:
		if answer[8 + i] != transaction[i]:
			return ""
	var end := mini(answer.size(), 20 + _u16(answer, 2))
	var plain := ""
	var position := 20
	while position + 4 <= end:
		var kind := _u16(answer, position)
		var length := _u16(answer, position + 2)
		var value := position + 4
		if value + length > end:
			break
		# Family 0x01 is IPv4: a reserved byte, the family, the port, then four address bytes.
		if length >= 8 and answer[value + 1] == 0x01:
			if kind == _XOR_MAPPED_ADDRESS:
				var seen := FlockRelayWire.read_xor_address(answer.slice(value, value + length), transaction)
				return "%s:%d" % [seen["address"], seen["port"]]
			if kind == _MAPPED_ADDRESS and plain.is_empty():
				plain = "%d.%d.%d.%d:%d" % [answer[value + 4], answer[value + 5], answer[value + 6], answer[value + 7], _u16(answer, value + 2)]
		position = value + length + ((4 - length % 4) % 4)
	return plain


## This device's public address: the first of [param servers] to answer one
## binding request within [param wait_seconds] says it (the request is sent
## again every half second, as a packet can be lost). Empty when none does.
## Runs over frames; never blocks the game.
static func find_public_address(servers: Array, wait_seconds: float = STUN_WAIT_SECONDS) -> String:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return ""
	for server in servers:
		var address: String = await _look_up(tree, str(server["host"]), wait_seconds)
		if address.is_empty():
			continue
		# Never the game's own random numbers, which a game may seed for replays.
		var transaction := Crypto.new().generate_random_bytes(12)
		var udp := PacketPeerUDP.new()
		udp.set_dest_address(address, int(server["port"]))
		if udp.put_packet(stun_request(transaction)) != OK:
			udp.close()
			continue
		var until := Time.get_ticks_msec() + int(wait_seconds * 1000.0)
		var send_again_at := Time.get_ticks_msec() + _SEND_AGAIN_MILLISECONDS
		var found := ""
		while found.is_empty() and Time.get_ticks_msec() < until:
			await tree.process_frame
			if Time.get_ticks_msec() >= send_again_at:
				udp.put_packet(stun_request(transaction))
				send_again_at += _SEND_AGAIN_MILLISECONDS
			while udp.get_available_packet_count() > 0 and found.is_empty():
				found = public_address_in_stun_answer(udp.get_packet(), transaction)
		udp.close()
		if not found.is_empty():
			return found
	return ""


## [param servers] ({host, port} each) with each name looked up to its IPv4
## address, a server whose name cannot be looked up left out. Runs over frames.
static func servers_looked_up(servers: Array) -> Array:
	var tree := Engine.get_main_loop() as SceneTree
	var found: Array = []
	if tree == null:
		return found
	for server in servers:
		var address: String = await _look_up(tree, str(server["host"]), STUN_WAIT_SECONDS)
		if not address.is_empty():
			found.append({"host": address, "port": int(server["port"])})
	return found


## [param host]'s IPv4 address, looked up without blocking the game; empty when
## the lookup fails or takes longer than [param wait_seconds].
static func _look_up(tree: SceneTree, host: String, wait_seconds: float) -> String:
	if is_ipv4(host):
		return host
	var item := IP.resolve_hostname_queue_item(host, IP.TYPE_IPV4)
	if item == IP.RESOLVER_INVALID_ID:
		return ""
	var until := Time.get_ticks_msec() + int(wait_seconds * 1000.0)
	while IP.get_resolve_item_status(item) == IP.RESOLVER_STATUS_WAITING and Time.get_ticks_msec() < until:
		await tree.process_frame
	var address := IP.get_resolve_item_address(item) \
		if IP.get_resolve_item_status(item) == IP.RESOLVER_STATUS_DONE else ""
	IP.erase_resolve_item(item)
	return address if is_ipv4(address) else ""


static func _u16(bytes: PackedByteArray, at: int) -> int:
	return (bytes[at] << 8) | bytes[at + 1]


static func _u32(bytes: PackedByteArray, at: int) -> int:
	return (bytes[at] << 24) | (bytes[at + 1] << 16) | (bytes[at + 2] << 8) | bytes[at + 3]

