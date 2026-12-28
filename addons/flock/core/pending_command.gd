class_name FlockPendingCommand
extends RefCounted

## One write waiting to reach the server, held on disk until it does.
##
## [b]The body is serialized at enqueue time and replayed verbatim[/b], so a
## replay cannot drift from the call the game actually made — a later change to
## how a body is built has no way to alter a command already queued.
##
## Internal to the command surface. A game reads
## [method FlockPlayerProvider.pending_write_count] rather than these.
##
## [b]Money is never queued[/b], so no entry here can be a funds grant.

## Which endpoint to replay against — a key into [constant FlockEndpoints.ALL],
## not a URL, so a queue written by an older build still routes correctly.
var endpoint_key: String = ""

## The request body exactly as it would have been posted.
var body: Dictionary = {}

## What to call this in a log line ("Update player data"), carried so a replay
## reports itself the way the original call would have.
var context: String = ""

## The row this write targets. Kept alongside the body so the flush can evict the
## optimistic copy of a rejected write without re-parsing anything.
var player_data_id: String = ""

## How many times replaying this has come back a failure [b]the server
## answered[/b].
##
## Persisted with the entry, because a queue that survives a relaunch is exactly
## the one that can wedge forever.
##
## [b]A backstop, not a policy.[/b] The classifier decides what to drop; this
## only bounds how long something it cannot decide about may hold up everything
## behind it. Any classifier can be wrong about a status it has never seen, and
## without a cap being wrong once is permanent.
##
## [b]Only an answered exchange counts.[/b] A failure that never reached the
## server says nothing about whether this write is deliverable, and counting one
## would aim the backstop at precisely the case it exists to protect: the offline
## latch lapses every 30 seconds, so a game left open with no network retries on
## its own every half-minute and a budget counting those would throw the player's
## change away after less than half an hour of being on a plane. A failure that
## passes on its own (a 5xx, 408 or 429) is not counted either, nor is a refusal of
## the game's key or version, so an outage or a wrong version of any length keeps the
## write.
var attempts: int = 0


static func make(p_endpoint_key: String, p_body: Dictionary, p_context: String,
		p_player_data_id: String) -> FlockPendingCommand:
	var out := FlockPendingCommand.new()
	out.endpoint_key = p_endpoint_key
	out.body = p_body.duplicate(true)
	out.context = p_context
	out.player_data_id = p_player_data_id
	return out


## Rebuilds an entry read back off disk. Returns null for anything that is not a
## usable command, so a corrupt file costs the entries it damaged rather than the
## whole queue.
static func from_dict(dict: Dictionary) -> FlockPendingCommand:
	var key := str(dict.get("endpoint_key", ""))
	if key.is_empty() or not FlockEndpoints.ALL.has(key):
		return null
	var body: Variant = dict.get("body")
	if typeof(body) != TYPE_DICTIONARY:
		return null

	var out := FlockPendingCommand.new()
	out.endpoint_key = key
	out.body = (body as Dictionary).duplicate(true)
	out.context = str(dict.get("context", ""))
	out.player_data_id = str(dict.get("player_data_id", ""))
	out.attempts = int(dict.get("attempts", 0))
	return out


## The entry as plain data the snapshot store can write.
func to_dict() -> Dictionary:
	return {
		"endpoint_key": endpoint_key,
		"body": body,
		"context": context,
		"player_data_id": player_data_id,
		"attempts": attempts,
	}


## Whether this is the same queued command as [param other].
##
## Compared by endpoint and body rather than by identity, so a flush completing
## can tell whether the head it was working on is still the head — the queue can
## be replaced underneath an in-flight replay.
func matches(other: FlockPendingCommand) -> bool:
	return other != null \
		and other.endpoint_key == endpoint_key \
		and JSON.stringify(other.body) == JSON.stringify(body)


func _to_string() -> String:
	return "FlockPendingCommand(%s row=%s attempts=%d)" % [endpoint_key, player_data_id, attempts]
