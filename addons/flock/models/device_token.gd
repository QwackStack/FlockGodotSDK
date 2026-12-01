class_name FlockDeviceToken
extends RefCounted

## A push token as the server registered it — what
## [method FlockNotificationProvider.register_device_token] answers.

## An FCM registration token from an Android build.
const PLATFORM_ANDROID := "android"
## An APNs device token from an iOS build, as hex.
const PLATFORM_IOS := "ios"
## An FCM registration token from a web build.
const PLATFORM_WEB := "web"

## Every platform the server accepts. There is no desktop value on purpose: no
## desktop operating system runs a push service a game can register with.
##
## Spelled out rather than built from the constants above, so the C# facade can
## publish it; the suite asserts the two agree.
const PLATFORMS := ["android", "ios", "web"]

var id: String = ""
var player_id: String = ""
var game_id: String = ""

## One of the `PLATFORM_*` constants.
var platform: String = ""

## False once the token has been unregistered, or retired by the push service.
var is_active: bool = false

## When the token was last registered, or empty.
var last_seen_at: String = ""

var created_at: String = ""


## Whether the server has recorded a registration time. The field is nullable.
func has_last_seen() -> bool:
	return not last_seen_at.is_empty()


static func from_dict(row: Dictionary) -> FlockDeviceToken:
	var token := FlockDeviceToken.new()
	token.id = _text(row, "id")
	token.player_id = _text(row, "player_id")
	token.game_id = _text(row, "game_id")
	token.platform = _text(row, "platform")
	token.is_active = row.get("is_active") == true
	token.last_seen_at = _text(row, "last_seen_at")
	token.created_at = _text(row, "created_at")
	return token


## The platform the running build files a token under, or empty on a build with no
## push service — desktop, and the editor.
static func platform_of_this_device() -> String:
	if OS.has_feature("android"):
		return PLATFORM_ANDROID
	if OS.has_feature("ios"):
		return PLATFORM_IOS
	if OS.has_feature("web"):
		return PLATFORM_WEB
	return ""


## Whether [param token] has the shape of an APNs device token: hex digits only, in
## whole bytes.
##
## [b]Deliberately not a length check.[/b] Apple documents the token as variable
## length. What this refuses is the mistake that matters — an FCM registration token
## filed under iOS, which the server accepts and which then fails on every send
## without ever being retired.
static func is_apple_push_token(token: String) -> bool:
	if token.length() < 2 or token.length() % 2 != 0:
		return false
	for i in token.length():
		var code := token.unicode_at(i)
		var digit := code >= 48 and code <= 57
		var upper := code >= 65 and code <= 70
		var lower := code >= 97 and code <= 102
		if not (digit or upper or lower):
			return false
	return true


static func _text(row: Dictionary, key: String) -> String:
	var value: Variant = row.get(key)
	return "" if value == null else str(value)


func _to_string() -> String:
	return "FlockDeviceToken(%s %s%s)" % [platform, id, "" if is_active else " inactive"]
