class_name FlockAnalyticsAck
extends RefCounted

## What the write-only analytics and log routes answer.
##
## [codeblock]
## var result: FlockResult = await Flock.analytics.record_transaction(4.99, "USD").completed
## if result.ok and result.value.has_transaction_id():
##     reconcile(result.value.transaction_id)
## [/codeblock]
##
## [b]The spec declares no 200 schema for six of these seven routes, and the
## server sends one anyway.[/b] Measured on 2026-09-09: every route answers
## `{"ok": true, …}`, the event and log routes add a `count`, and
## `/v1/analytics/transactions` adds a server-issued `transaction_id`. That last
## one is the reason this type exists rather than the calls being
## fire-and-forget — a game cannot derive it, so discarding it leaves a purchase
## with nothing to reconcile a receipt against.
##
## [b]An absent body is still a success.[/b] The spec's position is that these
## routes may answer with nothing at all, and that stays true here: a null or
## non-object body produces [method plain], which claims nothing. So reading the
## body can never turn a working call into a failed one — the SDK reads more when
## more is sent and asserts nothing when it is not.
##
## [b][member count] is not a delivery receipt.[/b] It echoes how many entries
## the server accepted from the batch this call sent, which for a single-event
## route is always 1. It is worth surfacing for a batch drain, where it is the
## only confirmation that every waiting entry landed rather than some prefix.

## An [int], or null when the server did not say: how many entries it accepted.
##
## [b]Null rather than 0, because those are different answers.[/b] A batch that
## legitimately sent nothing reports 0, and a route that does not report a count
## at all reports null; collapsing them would make "the server accepted none"
## indistinguishable from "the server does not tell us".
var count: Variant = null

## The server-issued id of a recorded transaction, or empty when this was not a
## transaction call.
var transaction_id: String = ""


## Whether the server reported a count.
func has_count() -> bool:
	return count != null


## Whether the server issued a transaction id.
##
## [b]Named on the type rather than left as an `is_empty()` check at the call
## site[/b], because absence here is documented and ordinary — every route but
## `/v1/analytics/transactions` answers without one. A bare emptiness test reads
## as defending against a malformed server instead.
func has_transaction_id() -> bool:
	return not transaction_id.is_empty()


## The acknowledgement for a route that answered with no usable body.
##
## A named constructor rather than a null return, for the same reason
## [method FlockPlayerBan.none] is one: this is a documented success, not a
## missing answer.
static func plain() -> FlockAnalyticsAck:
	return FlockAnalyticsAck.new()


## Reads whatever the route sent back.
##
## [b]Every member is read with an explicit null check, never
## `Dictionary.get(key, default)`.[/b] The default applies only to a missing
## key: a key present holding null hands the null straight back, and `int(null)`
## and `str(null)` then produce 0 and the literal `"<null>"`. That trap has
## already shipped a defect in this SDK once, in the envelope decoder.
static func from_wire(value: Variant) -> FlockAnalyticsAck:
	var ack := FlockAnalyticsAck.new()
	if typeof(value) != TYPE_DICTIONARY:
		return ack
	var dict: Dictionary = value

	if dict.has("count"):
		var raw_count: Variant = dict["count"]
		# Godot parses every JSON number as a float, so this arrives as 1.0.
		if raw_count != null and typeof(raw_count) in [TYPE_INT, TYPE_FLOAT]:
			ack.count = int(raw_count)

	if dict.has("transaction_id"):
		var raw_id: Variant = dict["transaction_id"]
		if raw_id != null:
			ack.transaction_id = str(raw_id)

	return ack


func _to_string() -> String:
	var parts: Array[String] = []
	if has_count():
		parts.append("count %d" % [count])
	if has_transaction_id():
		parts.append("txn %s" % [transaction_id])
	return "FlockAnalyticsAck(%s)" % [", ".join(parts) if not parts.is_empty() else "accepted"]
