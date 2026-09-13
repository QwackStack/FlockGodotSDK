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
## [method raise], which defers to a later frame. This is not a stylistic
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
## Replay stops there on purpose. Signals like [signal token_refreshed] or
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
## [b]Signals are declared ahead of their features.[/b] The whole surface is
## visible from the start, the same way [FlockConfig] declares every field before
## its consumer exists, so nothing has to be discovered mid-project. The cost is
## that connecting to a signal whose feature is unbuilt does nothing at all —
## which is why [method check_inert_subscribers] warns about exactly that, rather
## than leaving it silent. See [constant PENDING_EMITTERS].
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
## reachable. An OS-level "connected" answer says nothing about whether this API
## in particular can be reached, which is why the transport latch is the source.
signal offline_changed(is_offline: bool)

# ── Auth ─────────────────────────────────────────────────────────────────────
# All wired by FlockAuthProvider.

## A player signed in, by any route — login, register, or a restored session.
##
## Carries a [FlockAuthInfo]. The parameter stays untyped because that is what
## let the model arrive without changing a signature every subscriber follows —
## the reason it was declared this way in the first place.
signal authenticated(info)

## The access token was renewed successfully.
signal token_refreshed

## Token refresh failed and the stored session is gone. The player must sign in
## again; nothing else will recover it.
signal auth_expired

## Sign-out completed on this device. Local only — nothing is revoked server-side.
signal logged_out

## A persisted-session restore finished. [param was_restored] is false when there
## was no session to restore, which is a normal outcome rather than a failure.
signal session_restored(was_restored: bool)

## A credential was attached to the signed-in player.
signal account_linked(provider)

## A credential was removed from the signed-in player.
signal account_unlinked(provider)

# ── Analytics session ────────────────────────────────────────────────────────
# All wired by FlockAnalyticsProvider. Distinct from auth: this is the gameplay
# session, which starts and ends many times within one sign-in.

## A gameplay session began. Carries the local session id.
signal session_started(session_id: String)

## A gameplay session ended, by any path. The payload carries the final metrics
## and the reason it ended.
signal session_ended(info)

## The active session was paused — the application was backgrounded.
signal session_paused

## A paused session resumed. A session that timed out while backgrounded ends
## instead of resuming, so this never follows a timeout.
signal session_resumed

## Analytics consent was granted or revoked.
signal consent_changed(granted: bool)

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
## Carries a [FlockNotification]. Raised once per notification, oldest first. A
## player's first read that can see the newest rows is silent, so an inbox that
## already holds mail does not arrive as a burst.
signal notification_received(notification)


## Signals that are declared but have nothing raising them yet, mapped to the
## feature that will.
##
## Kept as data rather than as prose so [method check_inert_subscribers] can turn
## the one weakness of declaring ahead — a connection that silently never fires —
## into a warning that names both the signal and what it is waiting on.
##
## [b]Delete an entry in the same change that adds its emitter.[/b] A stale entry
## warns about a signal that works, which is worse than not warning at all.
##
## [b]Empty since 0.16.0: every declared signal has an emitter.[/b] The five
## analytics entries sat here for three releases after that provider shipped,
## telling any game that connected to them that working signals were inert — the
## same stale-entry failure this rule was written after. The map and the scan
## behind it stay for the next signal declared ahead of its feature.
const PENDING_EMITTERS: Dictionary = {}

## Mirrors [member FlockConfig.verbose_logging]. When on, every raise reports its
## signal and subscriber count, so wiring can be checked from the console without
## adding a handler to test with.
var verbose_logging: bool = false

var _initialized: bool = false
var _initialization_error: FlockError = null
var _warned_inert: Dictionary = {}


# ── Raising ──────────────────────────────────────────────────────────────────

## Raises [param sig] with [param args] on a later frame. SDK-internal — a game
## subscribes to these signals, it does not raise them.
##
## Takes the [Signal] itself rather than its name, so a typo is a parse error at
## the call site instead of an emission nobody receives.
func raise(sig: Signal, args: Array = []) -> void:
	if sig.get_object() != self:
		push_error(("Flock: FlockEvents.raise() was given `%s`, which belongs to another object. " % [sig.get_name()])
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


# ── Inert-signal diagnostics ─────────────────────────────────────────────────

## Warns about subscribers connected to signals nothing raises yet.
##
## The autoload schedules this once at startup, deferred so it lands after the
## frame in which scenes do their connecting rather than before it. Call it again
## from a scene that wires handlers up later — each signal warns at most once, so
## re-running is safe and quiet.
func check_inert_subscribers() -> void:
	_check_inert(PENDING_EMITTERS)


## The scan itself, over [param pending] rather than the constant.
##
## Separate so the warning path stays testable while [constant PENDING_EMITTERS]
## is empty: a constant cannot be swapped out from a test, and a diagnostic whose
## only proof is "it warned once, releases ago" is one nobody can trust to still
## work when the next signal is declared ahead of its feature.
func _check_inert(pending: Dictionary) -> void:
	for signal_name in pending:
		if _warned_inert.has(signal_name):
			continue
		if not has_signal(signal_name) or get_signal_connection_list(signal_name).is_empty():
			continue
		_warned_inert[signal_name] = true
		push_warning(("Flock: `%s` has a subscriber, but nothing emits it in SDK %s — %s is not implemented yet. "
			% [signal_name, FlockVersion.SDK_VERSION, pending[signal_name]])
			+ "The signal is declared ahead of its feature; the handler will not run until that lands.")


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
