class_name FlockTokenStore
extends RefCounted

## Where a signed-in session is kept between launches.
##
## [b]This base class keeps nothing.[/b] It holds tokens for the lifetime of the
## process and forgets them on exit, which is the correct default for an SDK that
## has not been told where it may write: a game that never asks for persistence
## never gets a credential on disk. [FlockEncryptedTokenStore] is the saved one,
## and [FlockSession] only ever talks to this interface.
##
## [b]Methods are named `read_tokens` / `write_tokens`, not `load` / `save`.[/b]
## `load` is a global GDScript function and shadowing it inside a class is a
## parse error, not a warning.
##
## A subclass overrides the three methods below. It must treat every failure as
## "no session" rather than raising: an unreadable token file should send the
## player to a login screen, never crash the game. [b]It must keep the dictionary
## [method write_tokens] receives whole[/b], members it does not know included: a
## record missing [constant KEY_API_KEY_HASH] is never restored.

## Keys a stored session is expected to carry. Kept here so a subclass writing
## the file and [FlockSession] reading it cannot drift apart.
const KEY_PLAYER_ID := "player_id"
const KEY_ACCESS_TOKEN := "access_token"
const KEY_REFRESH_TOKEN := "refresh_token"
const KEY_AUTH_METHOD := "auth_method"
## A hash of the API key the sign-in was made with, never the key itself. A sign-in
## is restored only under the same key, as another key may be another game's.
const KEY_API_KEY_HASH := "api_key_hash"

## The tokens the same player held before these, when another sign-in replaced them: see
## [member FlockSession._pair_held_before].
const KEY_HELD_BEFORE := "held_before"

var _tokens: Dictionary = {}


## The stored session, or an empty Dictionary when there is none.
##
## Never returns null, so a caller checks `is_empty()` rather than null-testing —
## the same reason [FlockSnapshotResult] has `found`.
func read_tokens() -> Dictionary:
	return _tokens.duplicate()


## Persists [param tokens]. Returns false when they did not reach storage, so a
## caller can tell the difference between "saved" and "will be gone next launch".
func write_tokens(tokens: Dictionary) -> bool:
	_tokens = tokens.duplicate()
	return true


## Forgets the stored session. Must succeed even when nothing was stored — this
## runs on sign-out, and a failure to clear would leave a credential behind.
func clear_tokens() -> void:
	_tokens.clear()


## Whether this store outlives the process. False for the in-memory default, so
## the SDK can say plainly that a restore will find nothing rather than
## reporting a mysterious empty result.
func is_persistent() -> bool:
	return false
