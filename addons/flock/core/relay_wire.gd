class_name FlockRelayWire
extends RefCounted

## The parts of TURN (RFC 8656) and STUN (RFC 8489) Flock's relay needs: messages
## signed with the relay login, the addresses in them, channel frames, and the
## ways in to a relay as Flock lists them. Every function is a pure function of
## its arguments, so the relay thread and the tests share them.

const MAGIC_COOKIE := 0x2112A442
const HEADER_SIZE := 20

const BINDING := 0x001
const ALLOCATE := 0x003
const REFRESH := 0x004
const DATA := 0x007
const CREATE_PERMISSION := 0x008
const CHANNEL_BIND := 0x009

const INDICATION := 0x010
const SUCCESS := 0x100
const ERROR := 0x110

const USERNAME := 0x0006
const MESSAGE_INTEGRITY := 0x0008
const ERROR_CODE := 0x0009
const CHANNEL_NUMBER := 0x000C
const LIFETIME := 0x000D
const XOR_PEER_ADDRESS := 0x0012
const DATA_VALUE := 0x0013
const REALM := 0x0014
const NONCE := 0x0015
const XOR_RELAYED_ADDRESS := 0x0016
const REQUESTED_TRANSPORT := 0x0019
const FINGERPRINT := 0x8028

const UDP_TRANSPORT := 17
const FIRST_CHANNEL := 0x4000
const LAST_CHANNEL := 0x4FFF

const WAY_UDP := "udp"
const WAY_TCP := "tcp"
const WAY_TLS := "tls"

const _DEFAULT_PORT := 3478
const _DEFAULT_TLS_PORT := 5349
const _FINGERPRINT_MASK := 0x5354554E
const _INTEGRITY_SIZE := 20

## UDP never holds a packet back for a lost one, so it comes first on either
## family; TCP and TLS are for a network that blocks UDP, IPv6 for one with IPv6 alone.
const _ORDER := [[WAY_UDP, false], [WAY_UDP, true], [WAY_TCP, false], [WAY_TLS, false], [WAY_TCP, true], [WAY_TLS, true]]

# Made when the script loads, so two relay threads never build it at once.
static var _crc_table := _make_crc_table()


## A whole message of [param kind] (method and class), its [param attributes]
## (already encoded), signed with [param key] when one is given, then fingerprinted.
static func message(kind: int, transaction: PackedByteArray, attributes: PackedByteArray,
		key: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	var body := attributes.duplicate()
	if not key.is_empty():
		var signed := _header(kind, body.size() + 4 + _INTEGRITY_SIZE, transaction) + body
		body += attribute(MESSAGE_INTEGRITY, _hmac_sha1(key, signed))
	var before_fingerprint := _header(kind, body.size() + 8, transaction) + body
	body += attribute(FINGERPRINT, four_bytes(crc32(before_fingerprint) ^ _FINGERPRINT_MASK))
	return _header(kind, body.size(), transaction) + body


## One attribute, padded to four bytes.
static func attribute(kind: int, value: PackedByteArray) -> PackedByteArray:
	var out := two_bytes(kind) + two_bytes(value.size()) + value
	while out.size() % 4 != 0:
		out.append(0)
	return out


## The login key the relay checks a signature with: MD5 of "username:realm:password".
static func login_key(username: String, realm: String, password: String) -> PackedByteArray:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_MD5)
	hashing.update(("%s:%s:%s" % [username, realm, password]).to_utf8_buffer())
	return hashing.finish()


## [param packet] read as a STUN message: `kind`, `transaction` (12 bytes),
## `attributes` (the first of each kind) and `integrity_at` (where its signature
## starts, or -1); empty when it is not one.
static func read(packet: PackedByteArray) -> Dictionary:
	if packet.size() < HEADER_SIZE or packet[0] & 0xC0 != 0 or read_four_bytes(packet, 4) != MAGIC_COOKIE:
		return {}
	var length := read_two_bytes(packet, 2)
	if HEADER_SIZE + length > packet.size() or length % 4 != 0:
		return {}
	var attributes := {}
	var integrity_at := -1
	var offset := HEADER_SIZE
	var end := HEADER_SIZE + length
	while offset + 4 <= end:
		var kind := read_two_bytes(packet, offset)
		var size := read_two_bytes(packet, offset + 2)
		if offset + 4 + size > end:
			return {}
		if kind == MESSAGE_INTEGRITY and integrity_at < 0:
			integrity_at = offset
		if not attributes.has(kind) and (integrity_at < 0 or kind == MESSAGE_INTEGRITY or kind == FINGERPRINT):
			attributes[kind] = packet.slice(offset + 4, offset + 4 + size)
		offset += 4 + size + (4 - size % 4) % 4
	return {"kind": read_two_bytes(packet, 0), "transaction": packet.slice(8, 20), "attributes": attributes,
		"integrity_at": integrity_at, "bytes": packet.slice(0, end)}


## True when [param read_message] carries a signature that [param key] makes.
static func signature_holds(read_message: Dictionary, key: PackedByteArray) -> bool:
	var at: int = read_message.get("integrity_at", -1)
	var bytes: PackedByteArray = read_message.get("bytes", PackedByteArray())
	if at < 0 or key.is_empty() or at + 4 + _INTEGRITY_SIZE > bytes.size():
		return false
	var signed := bytes.slice(0, at)
	var length := at - HEADER_SIZE + 4 + _INTEGRITY_SIZE
	signed[2] = (length >> 8) & 255
	signed[3] = length & 255
	return _hmac_sha1(key, signed) == bytes.slice(at + 4, at + 4 + _INTEGRITY_SIZE)


## The class of a message kind: 0 for a request, [constant INDICATION], [constant SUCCESS] or [constant ERROR].
static func class_of(kind: int) -> int:
	return kind & 0x110


## The relay's refusal code in an ERROR-CODE attribute, and its words.
static func error_of(value: PackedByteArray) -> Dictionary:
	if value.size() < 4:
		return {"code": 0, "words": ""}
	return {"code": (value[2] & 0x7) * 100 + value[3], "words": value.slice(4).get_string_from_utf8()}


## An IPv4 [param address] and [param port], XOR-ed as an XOR-*-ADDRESS attribute carries them.
static func xor_address(address: String, port: int) -> PackedByteArray:
	return PackedByteArray([0, 1]) + two_bytes(port ^ (MAGIC_COOKIE >> 16)) + four_bytes(_ipv4_number(address) ^ MAGIC_COOKIE)


## The address and port in an XOR-*-ADDRESS attribute, IPv4 or IPv6 ([param transaction]
## is the message's); empty when it holds neither.
static func read_xor_address(value: PackedByteArray, transaction: PackedByteArray) -> Dictionary:
	if value.size() < 8:
		return {}
	var port := read_two_bytes(value, 2) ^ (MAGIC_COOKIE >> 16)
	if value[1] == 1:
		var number := read_four_bytes(value, 4) ^ MAGIC_COOKIE
		return {"address": "%d.%d.%d.%d" % [(number >> 24) & 255, (number >> 16) & 255, (number >> 8) & 255, number & 255], "port": port}
	if value[1] == 2 and value.size() >= 20 and transaction.size() == 12:
		var mask := four_bytes(MAGIC_COOKIE) + transaction
		var groups := PackedStringArray()
		for i in 8:
			groups.append("%x" % (((value[4 + i * 2] ^ mask[i * 2]) << 8) | (value[5 + i * 2] ^ mask[i * 2 + 1])))
		return {"address": ":".join(groups), "port": port}
	return {}


## A channel frame: [param number], the payload's size, the payload; padded to four
## bytes when it goes over a stream (TCP or TLS).
static func channel_frame(number: int, payload: PackedByteArray, over_stream: bool) -> PackedByteArray:
	var frame := two_bytes(number) + two_bytes(payload.size()) + payload
	if over_stream:
		while frame.size() % 4 != 0:
			frame.append(0)
	return frame


## True when [param packet] is a channel frame rather than a STUN message.
static func is_channel_frame(packet: PackedByteArray) -> bool:
	return packet.size() >= 4 and packet[0] & 0xC0 == 0x40


## How many bytes of [param buffer] (read off a stream) the next message or channel
## frame takes, padding included; 0 while its header has not all arrived.
static func next_size_on_stream(buffer: PackedByteArray) -> int:
	if buffer.size() < 4:
		return 0
	if is_channel_frame(buffer):
		var size := 4 + read_two_bytes(buffer, 2)
		return size + (4 - size % 4) % 4
	return HEADER_SIZE + read_two_bytes(buffer, 2)


## Every way in to a relay in Flock's answer of servers to connect through, in
## Flock's order: a Dictionary of `host`, `port`, `way` ("udp", "tcp" or "tls"),
## `ipv6` (false) `username` and `password`. STUN entries, entries without a login
## and ways this client cannot use (DTLS, a bracketed IPv6 address) are left out.
static func logins_in(answer: Variant) -> Array:
	var logins: Array = []
	if not answer is Dictionary or not answer.get("ice_servers") is Array:
		return logins
	for entry: Variant in answer["ice_servers"]:
		if not entry is Dictionary:
			continue
		var username: Variant = entry.get("username")
		var password: Variant = entry.get("credential")
		if not username is String or not password is String or username.is_empty() or password.is_empty():
			continue
		var urls: Variant = entry.get("urls")
		if urls is String:
			urls = [urls]
		if not urls is Array:
			continue
		for url: Variant in urls:
			var way := read_server(str(url))
			if not way.is_empty():
				way["username"] = username
				way["password"] = password
				way["ipv6"] = false
				logins.append(way)
	return logins


## True when [param answer] lists its servers and none carries a login: Flock
## serves STUN alone, as it does when the relay is switched off (or paused) for
## the game. False for an answer without that list, which is unreadable.
static func lists_no_login(answer: Variant) -> bool:
	if not answer is Dictionary or not answer.get("ice_servers") is Array:
		return false
	for entry: Variant in answer["ice_servers"]:
		if entry is Dictionary and entry.get("credential") is String and not (entry["credential"] as String).is_empty():
			return false
	return true


## A "turn:host[:port][?transport=udp|tcp]" or "turns:host[:port][?transport=tcp]"
## address as `host`, `port` and `way`; empty for anything else.
static func read_server(url: String) -> Dictionary:
	var lower := url.to_lower()
	var over_tls := lower.begins_with("turns:")
	if not over_tls and not lower.begins_with("turn:"):
		return {}
	var rest := url.substr(6 if over_tls else 5)
	var asked := ""
	var query := rest.find("?")
	if query >= 0:
		for part in rest.substr(query + 1).split("&"):
			if part.to_lower().begins_with("transport="):
				asked = part.substr(10).to_lower()
		rest = rest.substr(0, query)
	var way := WAY_UDP
	if over_tls:
		if not asked in ["", "tcp"]:
			return {}
		way = WAY_TLS
	elif asked == "tcp":
		way = WAY_TCP
	elif not asked in ["", "udp"]:
		return {}
	if rest.is_empty() or rest.begins_with("["):
		return {}
	var colon := rest.rfind(":")
	if colon < 0:
		return {"host": rest, "port": _DEFAULT_TLS_PORT if over_tls else _DEFAULT_PORT, "way": way}
	var port_text := rest.substr(colon + 1)
	if colon == 0 or not port_text.is_valid_int() or int(port_text) < 1 or int(port_text) > 65535:
		return {}
	return {"host": rest.substr(0, colon), "port": int(port_text), "way": way}


## [param logins] in the order they are tried: UDP over IPv4, UDP over IPv6, then
## TCP and TLS over IPv4, then over IPv6, each in Flock's order. A server given as
## an IPv4 address has no IPv6 way.
static func in_the_order_tried(logins: Array) -> Array:
	var ordered: Array = []
	for step: Array in _ORDER:
		for login: Dictionary in logins:
			if login["way"] != step[0]:
				continue
			if not step[1]:
				ordered.append(login)
			elif not str(login["host"]).is_valid_ip_address():
				var over_ipv6 := login.duplicate()
				over_ipv6["ipv6"] = true
				ordered.append(over_ipv6)
	return ordered


## A way in as a message names it, such as "turn.example.com:5349 over TLS" or
## "turn.example.com:3478 over UDP on IPv6".
static func way_name(login: Dictionary) -> String:
	return "%s:%d over %s%s" % [login["host"], login["port"], str(login["way"]).to_upper(), " on IPv6" if login.get("ipv6", false) else ""]


static func crc32(bytes: PackedByteArray) -> int:
	var crc := 0xFFFFFFFF
	for byte in bytes:
		crc = _crc_table[(crc ^ byte) & 0xFF] ^ (crc >> 8)
	return crc ^ 0xFFFFFFFF


static func _make_crc_table() -> PackedInt64Array:
	var table := PackedInt64Array()
	table.resize(256)
	for n in 256:
		var c := n
		for _bit in 8:
			c = (0xEDB88320 ^ (c >> 1)) if c & 1 else (c >> 1)
		table[n] = c
	return table


static func two_bytes(value: int) -> PackedByteArray:
	return PackedByteArray([(value >> 8) & 255, value & 255])


static func four_bytes(value: int) -> PackedByteArray:
	return PackedByteArray([(value >> 24) & 255, (value >> 16) & 255, (value >> 8) & 255, value & 255])


static func read_two_bytes(bytes: PackedByteArray, at: int) -> int:
	return (bytes[at] << 8) | bytes[at + 1]


static func read_four_bytes(bytes: PackedByteArray, at: int) -> int:
	return (bytes[at] << 24) | (bytes[at + 1] << 16) | (bytes[at + 2] << 8) | bytes[at + 3]


static func _header(kind: int, length: int, transaction: PackedByteArray) -> PackedByteArray:
	return two_bytes(kind) + two_bytes(length) + four_bytes(MAGIC_COOKIE) + transaction


static func _hmac_sha1(key: PackedByteArray, bytes: PackedByteArray) -> PackedByteArray:
	var mac := HMACContext.new()
	mac.start(HashingContext.HASH_SHA1, key)
	mac.update(bytes)
	return mac.finish()


static func _ipv4_number(address: String) -> int:
	var parts := address.split(".")
	return (int(parts[0]) << 24) | (int(parts[1]) << 16) | (int(parts[2]) << 8) | int(parts[3])
