class_name FlockAuthInfo
extends RefCounted

## Who signed in, and how: what every sign-in and registration completes with,
## and what [signal FlockEvents.signed_in] carries. It holds no tokens: those stay
## in the SDK.

## How a sign-in began. `SIGN_IN_RESTORE` is not a credential — it means the
## saved sign-in was restored — which matters to a game gating a flow on the
## player having actually just proven who they are.
const METHOD_EMAIL := "email"
const METHOD_DEVICE := "device_id"
const METHOD_GOOGLE := "google"
const METHOD_APPLE := "apple"
const METHOD_STEAM := "steam"
const METHOD_SIGN_IN_RESTORE := "sign_in_restore"

var player_id: String = ""

## One of the `METHOD_*` constants. A plain String rather than an enum: the
## values are the API's own `LoginType` vocabulary, and an enum here would have
## to be widened by hand every time the server learns a new provider.
var method: String = ""

## True when this sign-in began by restoring the saved one rather than by the
## player presenting a credential.
var restored: bool = false


static func make(p_player_id: String, p_method: String) -> FlockAuthInfo:
	var info := FlockAuthInfo.new()
	info.player_id = p_player_id
	info.method = p_method
	info.restored = p_method == METHOD_SIGN_IN_RESTORE
	return info


func _to_string() -> String:
	return "FlockAuthInfo(%s via %s)" % [player_id, method]
