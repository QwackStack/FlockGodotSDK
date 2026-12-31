class_name FlockRequest
extends RefCounted

## The handle every SDK call returns.
##
## [codeblock]
## var result: FlockResult = await Flock.auth.sign_in_with_device().completed
##
## # or, without awaiting:
## Flock.auth.sign_in_with_device().completed.connect(_on_signed_in)
## [/codeblock]
##
## This is the same shape as the engine's own async APIs — `create_timer().timeout`,
## `tween.finished`, `http.request_completed` — rather than a coroutine you await
## directly. Two reasons, both measured rather than assumed:
##
## [b]1. A coroutine's return type depends on runtime timing.[/b] Called dynamically,
## a GDScript coroutine returns an internal `GDScriptFunctionState` when it suspends
## but the [i]bare value[/i] when it returns before ever awaiting. The SDK takes that
## second path constantly — cache hits, guard failures, validation errors — so C#
## callers would meet both shapes and `ToSignal` throws on the bare one. The handle
## is the same object either way.
##
## [b]2. Signals are the only async currency GDScript and C# share.[/b] C# cannot
## await a GDScript coroutine; it awaits signals through `ToSignal`. Completing
## through a signal is what lets one client serve both languages.
##
## [b]Completion is always deferred, never synchronous.[/b] A caller connects
## [i]after[/i] the method returns, so emitting inline would fire before anyone is
## listening and the await would hang forever. [method _complete] defers for that
## reason, and it is why the fast paths work at all.

## Emitted exactly once, on a later frame. Never emitted synchronously.
signal completed(result: FlockResult)

## The result, once there is one, or null while the request is still running.
##
## [b]A signal fires once and is not replayed.[/b] Code that connects after
## completion receives nothing and would wait forever, so the outcome is kept
## here too — check [method is_done] and read this rather than awaiting a handle
## you did not just create.
var result: FlockResult = null

var _done: bool = false
var _cancelled: bool = false

## True once a write made for this call has been sent, so cancelling it may come too late.
## Set by [FlockHttpClient], and by [FlockStoreProvider] as a payment page opens.
var _write_was_sent: bool = false

## Holds this handle alive between [method _complete] and the deferred emit.
##
## [b]Without it, a handle nothing else references is freed before its own signal
## fires.[/b] A `Signal` connection stores an object id rather than a strong
## reference, and `call_deferred` does not keep its target alive either — so an
## intermediate handle held only by the code that connected to it (a refresh
## inside a session, a fetch inside the cache) is collected the moment the
## creating method returns, and `completed` is delivered to nothing. The symptom
## is an await that hangs forever with no error, on exactly the async path that
## is hardest to test.
##
## The self-reference is released in [method _emit_deferred], so it lasts one
## frame and cannot outlive delivery.
var _keepalive: FlockRequest = null


## Completes the request. Safe to call from any point in a provider method,
## including before any network work starts.
##
## Ignored after the first call — a request completes once, so a late error from
## an abandoned retry cannot overwrite a result the caller already has.
func _complete(p_result: FlockResult) -> void:
	if _done:
		return
	_done = true
	result = p_result
	_keepalive = self
	_emit_deferred.call_deferred(p_result)


## A handle that is already resolved. This is the fast path — guard failures,
## validation errors and cache hits — and it still completes on a later frame, so
## callers see one behaviour regardless of whether the call touched the network.
static func _completed_with(result: FlockResult) -> FlockRequest:
	var request := FlockRequest.new()
	request._complete(result)
	return request


## An already-resolved failure. Shorthand for the most common guard clause.
static func _failed(code: String, message: String, status: int = 0) -> FlockRequest:
	return FlockRequest._completed_with(FlockResult.fail(code, message, status))


## An already-resolved success.
static func _succeeded(value: Variant = null) -> FlockRequest:
	return FlockRequest._completed_with(FlockResult.success(value))


## A handle of the caller's own that completes with whatever [param shared]
## reports. For the SDK's calls that several callers share: cancelling a handle
## affects nothing but that handle, never the exchange the others wait on.
static func _following(shared: FlockRequest) -> FlockRequest:
	var out := FlockRequest.new()
	if shared.is_done() and shared.result != null:
		out._complete(shared.result)
		return out
	shared.completed.connect(
		func(shared_result: FlockResult) -> void: out._complete(shared_result),
		CONNECT_ONE_SHOT)
	return out


## Asks the SDK to abandon this request and completes it with
## [constant FlockError.CANCELLED].
##
## In-flight network work is not guaranteed to stop, and a mutation the server has
## already accepted still happened — cancelling reports that the caller stopped
## caring, not that the operation was undone. [member FlockError.outcome_unknown] is true
## when a purchase or another write had already been sent.
func cancel() -> void:
	if _done:
		return
	_cancelled = true
	var stopped := FlockResult.fail(FlockError.CANCELLED, "Request was cancelled by the caller")
	stopped.error.outcome_unknown = _write_was_sent
	_complete(stopped)


## True once [signal completed] has been scheduled. It may not have fired yet.
func is_done() -> bool:
	return _done


func was_cancelled() -> bool:
	return _cancelled


func _emit_deferred(p_result: FlockResult) -> void:
	completed.emit(p_result)
	# Delivered — let the handle go if nothing else is holding it.
	_keepalive = null
