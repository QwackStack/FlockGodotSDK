class_name FlockSnapshotResult
extends RefCounted

## What a snapshot read reports.
##
## [b]`found` is the only hit test.[/b] Two API routes answer a nullable model —
## "no party", "no ban" — so a stored `null` is real data that was cached on
## purpose, not an empty slot. Testing the payload instead would turn a correct
## cached "there is no ban" into a miss and send the caller back to the network
## every time. Same reasoning as [member FlockResult.ok].

## Whether a usable snapshot existed. False covers every failure alike: absent,
## unreadable, malformed, wrong envelope version.
var found: bool = false

## The cached payload. Meaningless unless [member found].
var data: Variant = null

## When the snapshot was written, ISO-8601 UTC, or empty if the file did not say.
##
## The store never expires anything, so this is how a caller decides whether an
## answer is too old for its purposes — a leaderboard and a player profile do not
## agree on what stale means, and the store should not pick for them.
var stored_at_utc: String = ""

## SDK version that wrote the snapshot. Diagnostics only — never a gate, since a
## payload written by an older SDK is still the server's own answer.
var sdk_version: String = ""


static func hit(p_data: Variant, p_stored_at_utc: String = "", p_sdk_version: String = "") -> FlockSnapshotResult:
	var r := FlockSnapshotResult.new()
	r.found = true
	r.data = p_data
	r.stored_at_utc = p_stored_at_utc
	r.sdk_version = p_sdk_version
	return r


static func miss() -> FlockSnapshotResult:
	return FlockSnapshotResult.new()


func _to_string() -> String:
	return "FlockSnapshotResult(miss)" if not found \
		else "FlockSnapshotResult(hit, stored_at=%s)" % [stored_at_utc]
