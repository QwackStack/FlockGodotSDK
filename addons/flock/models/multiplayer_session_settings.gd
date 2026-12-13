class_name FlockMultiplayerSessionSettings
extends RefCounted

## How a session is set up: whether anyone may find and join it, whether it takes
## new players, the two labels players filter on, its seats and the game's own
## data. Passed to [method FlockMultiplayerProvider.host_session],
## [method FlockMultiplayerProvider.quick_join], [method FlockParty.host_session]
## and the host's [method FlockMultiplayerSession.update].
##
## [b]Every member starts as null[/b], which means "the server's default" when
## hosting and "unchanged" in [method FlockMultiplayerSession.update]: set only what
## the call should change. A value of another type is refused before sending.
## [codeblock]
## var settings := FlockMultiplayerSessionSettings.new()
## settings.public = true
## settings.mode = "duel"
## settings.map = "dunes"
## settings.max_players = 4
## var result: FlockResult = await Flock.multiplayer_service.host_session(settings).completed
## [/codeblock]

## A [bool]. True lists the session in [method FlockMultiplayerProvider.browse_sessions],
## lets any player join it by its id or with [method FlockMultiplayerProvider.quick_join],
## and lets every seated player read its join code. False keeps it private (the default
## when hosting): joined with its join code alone, which only the host reads.
var public: Variant = null
## A [bool]. False closes the session to new players: no one joins it by code, by id
## or with quick_join(). True opens it again (the default when hosting).
var open_to_new_players: Variant = null
## A [String], up to 32 characters: a label players filter on in
## [method FlockMultiplayerProvider.browse_sessions] and quick_join(), such as the
## game's mode. Spaces around it are dropped; an empty one clears it in update().
var mode: Variant = null
## A [String], up to 64 characters: a second label players filter on, such as the
## map's name. Spaces around it are dropped; an empty one clears it in update().
var map: Variant = null
## An [int], or null for the game's default: how many players the session seats,
## 2 to 16. update() cannot set it below the players already seated.
var max_players: Variant = null
## A [Dictionary]: the game's own data on the session (comfortably under 4 KB as
## JSON). In update() it replaces all of the old data; an empty one clears it.
var data: Variant = null
## A [bool], when hosting or quick-joining only: true (the default) keeps out players
## on another game version; false lets every version join. update() refuses it: a
## session keeps the choice it was hosted with.
var same_version_only: Variant = null
