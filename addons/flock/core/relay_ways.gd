class_name FlockRelayWays
extends RefCounted

## Opens an address on Flock's relay through the first way in that works, for a
## network that blocks some of them (UDP to the relay, as some phone hotspots,
## offices and schools do): UDP over IPv4, then over IPv6, then TCP and TLS over
## IPv4, then over IPv6. Each way starts once the one before it failed or has had
## [member FlockRelayConnection.Timing.next_way_after_seconds] to open
## ([member FlockRelayConnection.Timing.next_port_after_seconds] for another port of
## the same transport and family), so a way a network drops
## costs that rather than its own waits. The first to open is kept; every other is
## closed, giving back any address it reserved.

var _ways: Array = []
var _timing: FlockRelayConnection.Timing
var _started: Array[FlockRelayConnection] = []
var _failures: Array = []
var _out := FlockRequest.new()


## Completes with the [FlockRelayConnection] on the first of [param logins] (as
## [method FlockRelayWire.logins_in] reads them) to open, or with the failure of
## Flock's main server: [constant FlockError.RELAY_UNREACHABLE] names every way
## tried and why each failed. Cancelling the request closes every way still opening.
static func open_first(logins: Array, timing: FlockRelayConnection.Timing = null) -> FlockRequest:
	var race := FlockRelayWays.new()
	race._ways = FlockRelayWire.in_the_order_tried(logins)
	race._timing = timing if timing != null else FlockRelayConnection.Timing.new()
	if race._ways.is_empty():
		race._out._complete(FlockResult.failure(FlockError.make(FlockError.RELAY_NOT_OFFERED,
			"Flock listed no relay server this device can use.")))
		return race._out
	race._out.completed.connect(func(_result: FlockResult) -> void: race._close_all_but_the_kept(), CONNECT_ONE_SHOT)
	race._start_next()
	return race._out


func _start_next() -> void:
	if _out.is_done() or _started.size() >= _ways.size():
		return
	var index := _started.size()
	var connection := FlockRelayConnection.start(_ways[index], _timing)
	_started.append(connection)
	_failures.append(null)
	connection.opened.connect(func(result: FlockResult) -> void: _on_opened(index, result), CONNECT_ONE_SHOT)
	if index + 1 < _ways.size():
		var same_kind: bool = _ways[index + 1]["way"] == _ways[index]["way"] and _ways[index + 1]["ipv6"] == _ways[index]["ipv6"]
		var tree := Engine.get_main_loop() as SceneTree
		tree.create_timer(_timing.next_port_after_seconds if same_kind else _timing.next_way_after_seconds, true, false, true).timeout.connect(func() -> void:
			if _started.size() == index + 1:
				_start_next())


func _on_opened(index: int, result: FlockResult) -> void:
	# Once the race is decided every other way was already closed (_close_all_but_the_kept).
	if _out.is_done():
		return
	if result.ok:
		var kept: Dictionary = _ways[index]
		if kept["way"] != FlockRelayWire.WAY_UDP or kept["ipv6"]:
			print("[Flock] Flock's relay is reached at %s: %s.%s" % [FlockRelayWire.way_name(kept),
				"no way in over IPv4 opened first, as on a network with IPv6 alone" if kept["ipv6"]
				else "no UDP way in opened first, as on a network that blocks UDP to the relay" if _ways.any(func(way: Dictionary) -> bool: return way["way"] == FlockRelayWire.WAY_UDP)
				else "Flock lists no UDP way in to it",
				"" if kept["way"] == FlockRelayWire.WAY_UDP else " A packet lost on the way holds back the ones after it until it is sent again, so play may stutter on a poor connection."])
		_out._complete(result)
		return
	_failures[index] = result.error
	if index == _started.size() - 1:
		_start_next()
	if _failures.has(null):
		return
	_out._complete(FlockResult.failure(_none_opened()))


## The failure of Flock's main server (the first it lists), from a way that reached
## it when one did (a refused login says more than a blocked port), with every way's own message.
func _none_opened() -> FlockError:
	if _failures.size() == 1:
		return _failures[0]
	var main_server: String = _ways[0]["host"]
	var told: FlockError = null
	for i in _failures.size():
		var failure: FlockError = _failures[i]
		if _ways[i]["host"] != main_server:
			continue
		if told == null or (told.code == FlockError.RELAY_UNREACHABLE and failure.code != FlockError.RELAY_UNREACHABLE):
			told = failure
	if told == null:
		told = _failures[0]
	var message := "No way in to Flock's relay opened."
	for failure: FlockError in _failures:
		message += " " + failure.message
	return FlockError.make(told.code, message).with_fix(told.fix)


func _close_all_but_the_kept() -> void:
	var kept: Variant = _out.result.value if _out.result != null and _out.result.ok else null
	for connection in _started:
		if connection != kept:
			connection.close()
