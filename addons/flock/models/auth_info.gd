class_name FlockAuthInfo
extends RefCounted

## Who signed in, and how. Payload of [signal FlockEvents.authenticated].
##
## The signal was declared with an untyped parameter precisely so this could
## arrive later as an addition rather than as a signature change every subscriber
## had to follow. This is that addition.

## How a session began. `SESSION_RESTORE` is not a credential — it means the
## tokens came off disk — which matters to a game gating a flow on the player
## having actually just proven who they are.
const METHOD_EMAIL := "email"
const METHOD_DEVICE := "device_id"
const METHOD_GOOGLE := "google"
const METHOD_APPLE := "apple"
const METHOD_STEAM := "steam"
const METHOD_SESSION_RESTORE := "session_restore"

var player_id: String = ""

## One of the `METHOD_*` constants. A plain String rather than an enum: the
## values are the API's own `LoginType` vocabulary, and an enum here would have
## to be widened by hand every time the server learns a new provider.
var method: String = ""

## True when this session began by restoring stored tokens rather than by the
## player presenting a credential.
var restored: bool = false


static func make(p_player_id: String, p_method: String) -> FlockAuthInfo:
	var info := FlockAuthInfo.new()
	info.player_id = p_player_id
	info.method = p_method
	info.restored = p_method == METHOD_SESSION_RESTORE
	return info


func _to_string() -> String:
	return "FlockAuthInfo(%s via %s)" % [player_id, method]
