class_name FlockEvents
extends RefCounted

## The SDK's event hub — reached as `Flock.events`.
##
## [codeblock]
## func _ready() -> void:
##     # Fires whether or not the SDK finished initializing before this scene
##     # existed. Use this rather than connecting, for anything init-gated.
##     Flock.events.when_initialized(_on_flock_ready)
##
##     # Ordinary Godot semantics — no replay, forward deliveries only.
##     Flock.events.offline_changed.connect(_on_offline_changed)
## [/codeblock]
##
## [b]Nothing here is ever emitted synchronously.[/b] Every raise goes through
## [method _raise], which defers to a later frame. This is not a stylistic
## preference — it is the difference between an event a game can receive and one
## it cannot. An autoload's `_ready()` runs [i]before[/i] every other node's, so
## a signal emitted inline during auto-initialization is missed by every script
## in the project, 100% of the time rather than as a race. Measured on 4.7.1:
## deferring moves the emission past the main scene's `_ready()`, where handlers
## are actually connected.
##
## [b]Late subscribers.[/b] Deferral fixes the same-frame case, not the general
## one — a scene loaded two frames in still misses an event that has been and
## gone. For the two signals that report [i]latched state[/i] rather than an
## edge, [method when_initialized] and [method when_initialization_failed] close
## that gap explicitly: they fire even if the thing already happened. Plain
## `.connect()` on those same signals keeps ordinary, non-replaying behaviour, so
## replay never happens behind a caller's back.
##
## Replay stops there on purpose. Signals like [signal sign_in_renewed] or
## [signal notification_received] are edges; handing one to a late subscriber
## would report history as though it were happening now.
##
## [b]Two things the engine does for us.[/b] A handler that hits a runtime error
## is logged and the remaining handlers still run, so a broken subscriber cannot
## break the SDK or its siblings — there is no wrapper here doing that, because
## GDScript has no exceptions to catch and the emit loop already continues.
## Connections are also dropped automatically when either end is freed, so a
## handler cannot outlive the node that registered it and no `clear_all()` is
## needed. Both verified on 4.7.1.
##
## [b]Every payload is typed[/b], so a handler can declare its parameter's type
## and C# receives the same model.
##
## [b]A [RefCounted], not a [Node].[/b] The hub needs no frame processing and no
## tree notifications, and being reference-owned by the client means it cannot
## outlive it or be left orphaned in `ObjectDB` when a client is constructed
## without ever entering the tree — which is exactly how the SDK's own tests
## build one. Tree membership would have bought only visibility in the remote
## debugger; it is not worth a lifetime hazard. Signals, deferred calls and
## connection inspection are all [Object] behaviour, so none of them are lost.

# ── Lifecycle ────────────────────────────────────────────────────────────────

## The SDK finished initializing and is usable.
##
## Raised on every successful [method FlockClient.initialize], including
## re-initialization against a different environment. Prefer
## [method when_initialized] over connecting to this: under auto-init the SDK is
## already up before any game script runs.
signal initialized

## An [method FlockClient.initialize] attempt was rejected.
##
## Carries the same [FlockError] the call returned, so a handler and a direct
## caller see one failure, not two descriptions of it.
signal initialization_failed(error: FlockError)

# ── Connectivity ─────────────────────────────────────────────────────────────

## The transport's view of reachability changed. Edge-triggered.
##
## [b]Not a platform connectivity query.[/b] Only a request that never arrived
## sets this, and any completed exchange clears it — a 500 means the server is
## reachable. It is cleared too when the window lapses, and when [method
## FlockClient.initialize] moves to another [code]api_url[/code], which has not failed yet. An OS-level "connected" answer says nothing about whether this API
## in particular can be reached, which is why the transport latch is the source.
signal offline_changed(is_offline: bool)

# ── Auth ─────────────────────────────────────────────────────────────────────
# All wired by FlockAuthProvider.

## A player signed in, by any route — a sign-in, a registration, or a restored
## sign-in. Carries who signed in, and how.
signal signed_in(info: FlockAuthInfo)

## The sign-in was renewed: the player's access token was replaced with a new one.
signal sign_in_renewed

## The server refused to renew the sign-in, and the saved sign-in is gone. The
## player must sign in again; nothing else will recover it.
signal sign_in_expired

## Sign-out completed on this device: the player's sign-in is cleared here and its
## token revoked on the server when the server could be reached.
signal signed_out

## Restoring the saved sign-in finished. [param was_restored] is false when there
## was no sign-in to restore, which is a normal outcome rather than a failure.
signal sign_in_restored(was_restored: bool)

## A credential was attached to the signed-in player. [param provider] is the
## login type, such as [constant FlockAuthInfo.METHOD_GOOGLE].
signal account_linked(provider: String)

## A credential was removed from the signed-in player. [param provider] is the
## login type, such as [constant FlockAuthInfo.METHOD_GOOGLE].
signal account_unlinked(provider: String)

# ── Analytics session ────────────────────────────────────────────────────────
# All wired by FlockAnalyticsProvider. Distinct from auth: this is the gameplay
# session, which starts and ends many times within one sign-in.

## A gameplay session began. Carries the local session id.
signal session_started(session_id: String)

## A gameplay session ended: by the game, a sign-out, a timeout, a quit or a
## re-initialize. Carries what it accumulated, as
## [method FlockAnalyticsProvider.session_summary] answered it last. A session
## erased by [method FlockAnalyticsProvider.clear_local_data] or dropped by a
## consent withdrawal ends without it.
signal session_ended(summary: FlockSessionSummary)

## The active session was paused — the application was backgrounded.
signal session_paused

## A paused session resumed. A session that timed out while backgrounded ends
## instead of resuming, so this never follows a timeout.
signal session_resumed

## Analytics consent was granted or revoked.
signal consent_changed(granted: bool)

# ── Real-money purchases ─────────────────────────────────────────────────────
# Both wired by FlockStoreProvider, and raised only while it is started.

## The player paid and Flock delivered the item: one bought just now, one the game stopped waiting for,
## one paid after it was pending, or one an earlier launch left. Raised once for each, or again in a
## later launch when Google Play did not hear that it was finished: show it, never count it. Read the
## wallet and the inventory again here. [param item] is null when the item can no longer be read.
## On a web checkout [param purchase] carries no wallet: see [member FlockPurchaseResult.wallet].
signal purchase_completed(item: FlockShopItem, purchase: FlockPurchaseResult)

## The player paid Google Play for something Flock could not deliver; it is sent again later. Raised
## once a sign-in for each purchase. Never raised by a web checkout, whose item Flock's server delivers itself.
signal purchase_not_delivered(purchase: FlockUndeliveredPurchase)

# ── Notifications ────────────────────────────────────────────────────────────
# Both wired by FlockNotificationProvider, and both derived from reads the game
# already makes: there is no realtime channel and the SDK never polls, so
# "received" means first seen by a fetch.

## The player's unread count changed, as reported by the server. Edge-triggered
## per player, so an unchanged count after a refresh is silent while a different
## player's first count is always reported.
signal unread_count_changed(count: int)

## A notification the SDK has not surfaced before came back from a fetch.
##
## Raised once per notification, oldest first. A player's first read that can see
## the newest rows is silent, so an inbox that already holds mail does not arrive
## as a burst.
signal notification_received(notification: FlockNotification)


## Mirrors [member FlockConfig.verbose_logging]. When on, every raise reports its
## signal and subscriber count, so wiring can be checked from the console without
## adding a handler to test with.
var verbose_logging: bool = false

var _initialized: bool = false
var _initialization_error: FlockError = null


# ── Raising ──────────────────────────────────────────────────────────────────

## Raises [param sig] with [param args] on a later frame. SDK-internal — a game
## subscribes to these signals, it does not raise them.
##
## Takes the [Signal] itself rather than its name, so a typo is a parse error at
## the call site instead of an emission nobody receives.
func _raise(sig: Signal, args: Array = []) -> void:
	if sig.get_object() != self:
		push_error(("[Flock] FlockEvents._raise() was given `%s`, which belongs to another object. " % [sig.get_name()])
			+ "It would have emitted where no hub subscriber is listening.")
		return
	_raise_deferred.call_deferred(sig, args)


## True once [signal initialized] has actually been emitted — not merely queued.
func is_initialized() -> bool:
	return _initialized


## The error from the most recent failed initialization attempt, or null when
## none has failed. A successful initialization clears it.
func initialization_error() -> FlockError:
	return _initialization_error


# ── Replay ───────────────────────────────────────────────────────────────────

## Invokes [param callable] once the SDK is initialized — [b]including when it
## already is[/b].
##
## This is the one a game wants in `_ready()`. Under auto-init the SDK comes up
## during the autoload's `_ready()`, before any other node exists, so connecting
## to [signal initialized] there would register too late to ever hear it. This
## checks first and replays.
##
## The callable is invoked deferred in both cases, so a caller sees one behaviour
## rather than "synchronous when warm, next-frame when cold" — the same reason
## [FlockRequest] never completes inline.
func when_initialized(callable: Callable) -> void:
	if _initialized:
		callable.call_deferred()
		return
	initialized.connect(callable, CONNECT_ONE_SHOT)


## Invokes [param callable] with the [FlockError] from a failed initialization,
## replaying the most recent failure if one already happened.
##
## Does not fire for a failure a later successful initialization cleared: a
## handler registered after the SDK recovered is told nothing, because there is
## nothing left to act on.
func when_initialization_failed(callable: Callable) -> void:
	if _initialization_error != null:
		callable.call_deferred(_initialization_error)
		return
	initialization_failed.connect(callable, CONNECT_ONE_SHOT)


# ── Internals ────────────────────────────────────────────────────────────────

func _raise_deferred(sig: Signal, args: Array) -> void:
	_latch(sig.get_name(), args)
	if verbose_logging:
		print("[Flock] %s -> %d subscriber(s)" % [sig.get_name(), sig.get_connections().size()])
	sig.emit.callv(args)


## Records the state a replayable signal reports, at emission time.
##
## [b]Emission time, not raise time, and that ordering is load-bearing.[/b] Were
## the latch set when the raise was queued, a [method when_initialized] call
## landing in between would both replay immediately and then receive the queued
## emission — firing a one-shot handler twice.
func _latch(signal_name: StringName, args: Array) -> void:
	match signal_name:
		&"initialized":
			_initialized = true
			_initialization_error = null
		&"initialization_failed":
			# Deliberately does not clear `_initialized`: a client that came up
			# successfully and later rejected a bad config is still initialized,
			# and the hub mirrors the client rather than inventing its own rule.
			_initialization_error = args[0] if args.size() > 0 else null
