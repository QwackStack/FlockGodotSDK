class_name FlockSpooledEvent
extends RefCounted

## One analytics event or log entry waiting to reach the server.
##
## [b]The body is serialized when it is recorded and sent verbatim[/b], for the
## same reason a queued command's is: a later change to how a body is built must
## not be able to alter something already spooled.
##
## Internal to the analytics surface. A game reads
## [method FlockAnalyticsProvider.waiting_event_count] rather than these.

## An analytics event, drained to `/v1/analytics/events`.
const KIND_EVENT := "event"

## A log or crash entry, drained to `/v1/log_event`.
const KIND_LOG := "log"

## Which stream this belongs to — [constant KIND_EVENT] or [constant KIND_LOG].
##
## [b]Two streams rather than one[/b], because they drain to different routes
## with different body shapes. An entry that lost its kind could only be guessed
## at, so anything carrying an unrecognised one is dropped on read.
var kind: String = KIND_EVENT

## The request body exactly as it will be posted.
var body: Dictionary = {}

## How many times sending this has come back a failure [b]the server
## answered[/b].
##
## Only answered exchanges count, and not a refusal of the game's key or version, for
## the reason spelled out on [member FlockPendingCommand.attempts]: the offline latch lapses every 30
## seconds, so counting unanswered failures would aim the backstop at a player
## on a plane rather than at an entry the server keeps refusing.
var attempts: int = 0


static func make(p_kind: String, p_body: Dictionary) -> FlockSpooledEvent:
	var out := FlockSpooledEvent.new()
	out.kind = p_kind
	out.body = p_body.duplicate(true)
	return out


## Rebuilds an entry read back off disk, or null when it is not usable.
##
## A corrupt file costs the entries it damaged rather than the whole spool —
## telemetry is the last thing that should take a game's other state with it.
##
## Whole decimals in the body become integers again: the file is plain JSON, which
## reads `1310` back as `1310.0`, and an entry has to say the same on any launch.
## A body is built that way when it is recorded, so nothing it held is lost.
static func from_dict(dict: Dictionary) -> FlockSpooledEvent:
	var kind := str(dict.get("kind", ""))
	if kind != KIND_EVENT and kind != KIND_LOG:
		return null
	var body: Variant = dict.get("body")
	if typeof(body) != TYPE_DICTIONARY:
		return null

	var out := FlockSpooledEvent.new()
	out.kind = kind
	out.body = FlockProviderBase._normalize(body)
	out.attempts = int(dict.get("attempts", 0))
	return out


## The entry as plain data the snapshot store can write.
func to_dict() -> Dictionary:
	return {"kind": kind, "body": body, "attempts": attempts}


## Whether this entry is an analytics event still waiting for a player to
## attribute it to.
##
## [b]Only the event stream can be unattributed.[/b] `LogEventRequest` carries no
## `player_id` at all — measured against the spec — so a log entry is complete the
## moment it is recorded and must never be held back waiting for a sign-in.
func needs_player() -> bool:
	if kind != KIND_EVENT:
		return false
	var raw: Variant = body.get("player_id")
	return raw == null or str(raw).is_empty()


## Attributes an unattributed event to [param player_id].
func attribute_to(player_id: String) -> void:
	if needs_player() and not player_id.is_empty():
		body["player_id"] = player_id


func _to_string() -> String:
	return "FlockSpooledEvent(%s attempts=%d%s)" % [
		kind, attempts, ", unattributed" if needs_player() else ""]
