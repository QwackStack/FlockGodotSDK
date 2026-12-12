class_name FlockReplacementSearch
extends RefCounted

## The search for players to fill a session's free seats that
## [method FlockMultiplayerSession.find_replacement_players] started, as
## [member FlockMultiplayerSession.replacement_search] reads it: the session's
## newest one, kept up to date with the session.

## [member status]. An open set: the server can add statuses, so compare with
## these constants and keep a default.
## Searching: players waiting in the queue that made the session take its free seats.
const STATUS_OPEN := "open"
## Every seat the queue's match holds is taken.
const STATUS_FILLED := "filled"
## The host stopped it with [method FlockMultiplayerSession.stop_finding_replacement_players].
const STATUS_CANCELLED := "cancelled"
## Its time limit passed.
const STATUS_EXPIRED := "expired"
## The session ended.
const STATUS_ENDED := "ended"

## One of the `STATUS_` constants, or a status the server added.
var status: String = ""
## How many seats are still to fill while it is open; 0 once it is not.
var seats_open: int = 0
## How many players it has seated.
var seats_filled: int = 0
## When it stops searching (UTC, ISO 8601): its time limit, never past the session's own end.
var expires_at: String = ""


static func from_dict(found: Dictionary) -> FlockReplacementSearch:
	var search := FlockReplacementSearch.new()
	search.status = str(found.get("status", ""))
	search.seats_open = int(found.get("seats_open", 0))
	search.seats_filled = int(found.get("seats_filled", 0))
	search.expires_at = str(found["expires_at"]) if found.get("expires_at") is String else ""
	return search
