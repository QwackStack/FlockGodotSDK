class_name FlockMultiplayerProvider
extends FlockProviderBase

## Parties, sessions and matchmaking — reached as `Flock.multiplayer_service`.
##
## [b]Named [code]multiplayer_service[/code] because [code]multiplayer[/code] is
## taken:[/b] the `Flock` autoload is a [Node], and every node already has the
## engine's own [member Node.multiplayer].
##
## The party, session and search a player holds hear their changes in the
## background, through one held call to the server shared by all three, and only
## while the player holds one of them.

## The background updates the party, session and search objects listen to.
var _live_updates: FlockLiveUpdates


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache, live_updates: FlockLiveUpdates) -> void:
	super(http, session, events, cache)
	_live_updates = live_updates
