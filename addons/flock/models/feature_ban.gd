class_name FlockFeatureBan
extends RefCounted

## One feature a player is banned from, and why.
##
## Reached through [member FlockPlayerBan.data], keyed by the feature name.

## Free text from whoever issued the ban. Safe to show a player; it is written
## for them rather than for a log.
var reason: String = ""

## How long the ban runs, as the dashboard spells it. A plain String rather than
## a parsed duration: the server declares no format, so parsing it here would be
## guessing at one.
var ban_duration: String = ""

## When the ban takes effect, as sent. Also unparsed, for the same reason.
var effective_datetime: String = ""


static func from_dict(dict: Dictionary) -> FlockFeatureBan:
	var ban := FlockFeatureBan.new()
	ban.reason = str(dict.get("reason", ""))
	ban.ban_duration = str(dict.get("ban_duration", ""))
	ban.effective_datetime = str(dict.get("effective_datetime", ""))
	return ban


func _to_string() -> String:
	return "FlockFeatureBan(%s)" % [reason if not reason.is_empty() else "no reason given"]
