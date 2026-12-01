class_name FlockCache
extends RefCounted

## Decides when a stored snapshot may stand in for a network call.
##
## [codeblock]
## # Inside a provider, which holds the cache as _cache:
## func get_profile() -> FlockRequest:
##     return _cache.read_through("gv-9/player", "profile",
##         func() -> FlockRequest: return _http.send("get_player"))
## [/codeblock]
##
## [FlockSnapshotStore] owns the disk; this owns the policy. The split matters
## because the interesting bugs live here, not in the file I/O.
##
## [b]The rule is not "serve cache when offline".[/b] That rule deadlocks against
## this SDK's transport. Reachability is a latch set by a failed request and
## cleared by a completed one — so a policy that stops making requests while
## offline removes the only thing that could ever clear the latch, and the SDK
## stays offline forever after one blip. The latch therefore expires on its own
## (see [method FlockHttpClient.is_likely_offline]) and this layer lets one
## request through when it does. Offline is a reason to skip a call for a while,
## never a reason to stop calling.
##
## [b]An error status is not an offline condition.[/b] A 500 means the server
## answered. Serving cache there would hide a live backend fault behind stale
## data, and the game would never learn anything was wrong.

## The store, or null when caching is disabled.
var _store: FlockSnapshotStore

## Supplies the transport's reachability view. Injected as a [Callable] rather
## than the client itself so the policy can be tested without a transport.
var _is_likely_offline: Callable

var _enabled: bool = true
var _verbose: bool = false


func _init(store: FlockSnapshotStore, offline_probe: Callable, verbose_logging: bool = false) -> void:
	_store = store
	_is_likely_offline = offline_probe
	_enabled = store != null
	_verbose = verbose_logging


## Whether snapshots are being kept at all. False when the game turned the cache
## off in config, in which case every call goes straight to the network and
## nothing is written — providers do not branch on this.
func is_enabled() -> bool:
	return _enabled


func store() -> FlockSnapshotStore:
	return _store


# ── The policy ───────────────────────────────────────────────────────────────

## Serves [param scope]/[param key] from cache or from [param fetch], whichever
## the current state calls for, and writes successful fetches through.
##
## [param fetch] is a [Callable] returning a [FlockRequest] — the provider's
## normal network call, deferred so it is never made when the cache answers.
##
## | State                                   | Behaviour                        |
## | --------------------------------------- | -------------------------------- |
## | Caching disabled                        | call, write nothing              |
## | Offline window open, cache hit          | serve cache, no call             |
## | Offline window open, no cache hit       | fail fast, do not hang on a call |
## | Offline window lapsed                   | call — this is the re-probe      |
## | Call succeeds                           | write through, return fresh      |
## | Call fails unreachable, cache hit       | serve cache                      |
## | Call fails unreachable, no cache hit    | return the failure               |
## | Call fails with a status, cache hit     | return the failure               |
func read_through(scope: String, key: String, fetch: Callable) -> FlockRequest:
	if not _enabled:
		return fetch.call()

	if _is_likely_offline.call():
		var cached := _store.read(scope, key)
		if cached.found:
			_log("offline, serving %s/%s from cache" % [scope, key])
			return FlockRequest._succeeded(cached.data)
		# Nothing to serve. Failing here rather than calling saves the caller a
		# full request timeout for an attempt already known to be doomed; the
		# window lapsing is what allows the next one through.
		return FlockRequest._failed(
			FlockError.NETWORK_UNREACHABLE,
			"No connection, and nothing cached for this request yet.")

	var request := FlockRequest.new()
	_await_fetch(request, scope, key, fetch)
	return request


## Writes a value into the cache without reading. For a provider that already has
## a fresh response in hand — a write that echoes the new state, say.
func put(scope: String, key: String, value: Variant) -> bool:
	if not _enabled:
		return false
	return _store.write(scope, key, value)


## Reads without any network fallback. For a caller that wants the cached answer
## specifically, rather than the best available one.
func peek(scope: String, key: String) -> FlockSnapshotResult:
	if not _enabled:
		return FlockSnapshotResult.miss()
	return _store.read(scope, key)


# ── Internals ────────────────────────────────────────────────────────────────

func _await_fetch(request: FlockRequest, scope: String, key: String, fetch: Callable) -> void:
	var inner: FlockRequest = fetch.call()
	if inner == null:
		request._complete(FlockResult.fail(
			FlockError.INVALID_ARGUMENT, "Cache fetch callable returned no request"))
		return

	# A handle that already finished never emits again, so read its retained
	# result rather than waiting for a signal that has been and gone.
	if inner.is_done() and inner.result != null:
		_settle(request, scope, key, inner.result)
		return

	inner.completed.connect(
		func(result: FlockResult) -> void: _settle(request, scope, key, result),
		CONNECT_ONE_SHOT)


func _settle(request: FlockRequest, scope: String, key: String, result: FlockResult) -> void:
	if result.ok:
		_store.write(scope, key, result.value)
		request._complete(result)
		return

	# Only a failure that never reached the server may fall back. A status the
	# server produced is real news and must not be papered over. Timeouts count
	# as "never arrived" here — see FlockError.reached_server().
	if result.error != null and not result.error.reached_server():
		var cached := _store.read(scope, key)
		if cached.found:
			_log("unreachable, falling back to cached %s/%s" % [scope, key])
			request._complete(FlockResult.success(cached.data))
			return

	request._complete(result)


func _log(message: String) -> void:
	if _verbose:
		print("[Flock] cache: %s" % [message])
