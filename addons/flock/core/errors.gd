class_name FlockError
extends RefCounted

## A failed call.
##
## Every failure the SDK surfaces is one of these. Transport failures, HTTP error
## statuses, and coded errors the server returns in its body all arrive here, so
## a caller has exactly one failure shape to handle rather than three.
##
## [b]Codes.[/b] Server codes are namespaced by feature — `shop.insufficient_funds`,
## `notification_template.not_found`. The SDK's own codes are namespaced `flock.`
## so the two can never collide, and so a log line says which side produced it.

# ── Client-side codes — raised by the SDK, never sent by the server ──────────

## The request never reached the server.
const NETWORK_UNREACHABLE := "flock.network_unreachable"
## The request reached the server but no response arrived in time.
const TIMEOUT := "flock.timeout"
## A response arrived but could not be decoded, or lacked what its shape promised.
const INVALID_RESPONSE := "flock.invalid_response"
## The SDK has not been configured yet.
const NOT_INITIALIZED := "flock.not_initialized"
## The call needs a signed-in player and there is none.
const NOT_SIGNED_IN := "flock.not_signed_in"
## A caller-supplied argument was rejected before anything was sent.
const INVALID_ARGUMENT := "flock.invalid_argument"
## The caller cancelled the request.
const CANCELLED := "flock.cancelled"
## Anything not otherwise classified.
const UNKNOWN := "flock.unknown"

# ── Status-derived codes, for error responses carrying no coded body ─────────

const UNAUTHORIZED := "flock.unauthorized"        # 401
const PAYMENT_REQUIRED := "flock.payment_required"  # 402 — quota or billing
const FORBIDDEN := "flock.forbidden"              # 403
const NOT_FOUND := "flock.not_found"              # 404
const CONFLICT := "flock.conflict"                # 409
const VALIDATION_FAILED := "flock.validation_failed"  # 422
const RATE_LIMITED := "flock.rate_limited"        # 429
const SERVER_ERROR := "flock.server_error"        # 5xx

## The coded error the server returned, or one of the codes above.
var code: String = UNKNOWN

## Text safe to log. Not safe to show a player verbatim.
var message: String = ""

## HTTP status, or 0 when the request never reached the server.
var status: int = 0

## The server's own message, when it sent one. Empty for client-side failures.
var server_message: String = ""


static func make(p_code: String, p_message: String, p_status: int = 0, p_server_message: String = "") -> FlockError:
	var e := FlockError.new()
	e.code = p_code
	e.message = p_message
	e.status = p_status
	e.server_message = p_server_message
	return e


## Classifies an HTTP error status that carried no coded error body.
static func from_status(p_status: int, p_message: String = "") -> FlockError:
	var text := p_message if not p_message.is_empty() else "HTTP %d" % [p_status]
	return FlockError.make(code_for_status(p_status), text, p_status)


static func code_for_status(p_status: int) -> String:
	match p_status:
		401: return UNAUTHORIZED
		402: return PAYMENT_REQUIRED
		403: return FORBIDDEN
		404: return NOT_FOUND
		408: return TIMEOUT
		409: return CONFLICT
		422: return VALIDATION_FAILED
		429: return RATE_LIMITED
	if p_status >= 500:
		return SERVER_ERROR
	return UNKNOWN


## Whether the server actually answered.
##
## [b]A timeout counts as "did not answer", and that is engine-driven.[/b] Godot's
## `HTTPRequest` never reports `RESULT_CANT_CONNECT`: a closed port on loopback,
## which the OS refuses instantly, still runs the full timeout and comes back as
## `RESULT_TIMEOUT` (measured on 4.7.1 — 30s configured, 29.99s elapsed). Only a
## DNS failure is distinguishable. So there is no "connection refused" signal to
## separate from "slow", and treating a timeout as though the server replied
## would leave the offline latch unable to arm at all and the whole offline path
## dead.
##
## Use this rather than comparing codes by hand — the set of codes that mean
## "never arrived" is not obvious and has already been got wrong once.
func reached_server() -> bool:
	return code != NETWORK_UNREACHABLE and code != TIMEOUT


## True when re-sending the same request could plausibly succeed.
##
## [b]Retry policy depends on this, so the exclusions matter more than the
## inclusions.[/b] A 402 is a quota or billing refusal and a 409 is a conflict —
## both will refuse identically forever, and retrying only delays the error the
## caller needs to see. A 422 is the SDK sending something malformed; that is a
## bug to fix, not a condition to wait out.
##
## Idempotency is a separate question this does not answer: a transient failure on
## a non-idempotent route (a purchase, a funds grant) still must not be re-sent,
## because the server may already have applied it.
func is_transient() -> bool:
	if code == NETWORK_UNREACHABLE or code == TIMEOUT:
		return true
	if status == 408 or status == 429:
		return true
	return status >= 500


func _to_string() -> String:
	if status > 0:
		return "FlockError(%s, status=%d): %s" % [code, status, message]
	return "FlockError(%s): %s" % [code, message]
