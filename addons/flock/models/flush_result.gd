class_name FlockFlushResult
extends RefCounted

## What a flush did with what was queued: [method FlockAnalyticsProvider.flush]
## with the waiting events, [method FlockPlayerProvider.flush_pending_writes] with
## the queued writes.
##
## [codeblock]
## var result: FlockResult = await Flock.analytics.flush().completed
## var flushed: FlockFlushResult = result.value
## if not flushed.nothing_lost():
##     push_warning("%d analytics entries dropped: %s" % [flushed.refused, flushed.first_refusal])
## [/codeblock]
##
## [b]Entries neither sent nor refused are still queued[/b] — offline, or the
## server failing for now — and go on a later flush. So [method nothing_lost]
## does not mean the queue is empty.

## Queued entries the server took.
var sent: int = 0

## Queued entries dropped: refused by the server for good, or given up on after
## failing too many times.
var refused: int = 0

## Why the first dropped entry went, or empty when nothing was dropped.
var first_refusal: String = ""


## True when no entry was dropped.
func nothing_lost() -> bool:
	return refused == 0


func _to_string() -> String:
	var text := "FlockFlushResult(sent %d, refused %d" % [sent, refused]
	if not first_refusal.is_empty():
		text += ", first: %s" % [first_refusal]
	return text + ")"
