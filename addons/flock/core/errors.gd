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
## A local player signed in as a player already signed in on this machine.
const PLAYER_ALREADY_SIGNED_IN := "flock.player_already_signed_in"
## A caller-supplied argument was rejected before anything was sent.
const INVALID_ARGUMENT := "flock.invalid_argument"
## The caller cancelled the request.
const CANCELLED := "flock.cancelled"
## Anything not otherwise classified.
const UNKNOWN := "flock.unknown"

## An asset's presigned download link had expired before the transfer ran.
##
## Distinct from [constant FORBIDDEN] on purpose, and the distinction cannot be
## made from the status: object storage answers 403 both for an expired link and
## for a bad signature, and only the response body separates them. The asset
## provider refetches the record and retries once on this code, which is exactly
## what a genuine refusal must not do.
const ASSET_URL_EXPIRED := "flock.asset_url_expired"

## Asset bytes arrived intact but are not the kind that was asked for.
##
## Not [constant INVALID_RESPONSE]: the server's answer was well-formed and the
## file is whatever it is — a caller asked a `.mp3` for a texture, or the bytes
## are corrupt. Nothing about re-sending would change it.
const ASSET_DECODE_FAILED := "flock.asset_decode_failed"

## An asset download could not be written to this device: the disk is full, or
## the folder it is saved to cannot be written.
##
## Not [constant NETWORK_UNREACHABLE]: the storage answered, so the player is not
## offline, and downloading again would only fail the same write. Not retried.
const ASSET_NOT_SAVED := "flock.asset_not_saved"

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

## The server's own message, when it sent one with its error code. Empty for
## client-side failures and for answers carrying no Flock error code.
var server_message: String = ""

## How to fix it, given where the failure was made when that place knows better
## than the code does (an answer from asset storage rather than the Flock server).
## Empty otherwise; [method hint] is the one to read.
var fix: String = ""


static func make(p_code: String, p_message: String, p_status: int = 0, p_server_message: String = "") -> FlockError:
	var e := FlockError.new()
	e.code = p_code
	e.message = p_message
	e.status = p_status
	e.server_message = p_server_message
	return e


## Classifies an HTTP error status that carried no coded error body.
##
## With no message of its own, the failure reads as what the status means. Flock's
## game API always gives a reason, so this is mostly read on answers from something
## else: a proxy, a captive portal, another server.
static func from_status(p_status: int, p_message: String = "") -> FlockError:
	var text := p_message if not p_message.is_empty() else describe_status(p_status)
	return FlockError.make(code_for_status(p_status), text, p_status)


## Gives this failure the fix the place that made it knows, and returns it.
func with_fix(p_fix: String) -> FlockError:
	fix = p_fix
	return self


## What a failed status means, for an answer that gave no reason of its own.
static func describe_status(p_status: int) -> String:
	match p_status:
		400: return "The server could not use the request"
		401: return "The server did not accept the request's credentials"
		403: return "The server refused to do this"
		404: return "The server found nothing at this address"
		405: return "The server does not take this kind of request at this address"
		408: return "The server stopped waiting for the request"
		409: return "The request clashes with what the server holds now"
		413: return "The request is larger than the server accepts"
		422: return "The server refused a value in the request"
		429: return "The server is getting too many requests from this game"
	if p_status >= 500:
		return "The server failed while handling the request"
	return "The server refused the request"


## Why an exchange never got an answer, from the result Godot's HTTPRequest gave.
## The number alone ("5") says nothing to the developer reading it.
static func describe_transport(p_result: int) -> String:
	match p_result:
		HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH:
			return "the answer was cut short"
		HTTPRequest.RESULT_CANT_CONNECT:
			return "the connection was refused or never opened"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "the host name did not resolve"
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return "the connection broke"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return ("the TLS handshake failed: the address uses https on a port that does not speak TLS, "
				+ "or the server's certificate is not trusted (expired, self-signed, issued for another "
				+ "host, or the device clock is wrong)")
		HTTPRequest.RESULT_NO_RESPONSE:
			return "the server sent no response"
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			return "the answer was larger than the download limit"
		HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED:
			return "the answer could not be decompressed"
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN:
			return "the file to download into could not be opened"
		HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			return "the downloaded file could not be written to disk"
		HTTPRequest.RESULT_REQUEST_FAILED:
			return "the request could not be sent"
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			return "the server redirected too many times"
		HTTPRequest.RESULT_TIMEOUT:
			return "no answer in time"
	return "the exchange failed (HTTPRequest result %d)" % [p_result]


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
## [b]A timeout counts as "did not answer", and the reason is a timing race.[/b]
## Godot does report `RESULT_CANT_CONNECT` for an unreachable host — but only
## once the OS gives up on the TCP connect, which on Windows loopback takes about
## 30 seconds. `HTTPRequest.timeout` runs its own clock in parallel, so whenever
## [member FlockConfig.request_timeout_seconds] is shorter than the platform's
## connect timeout, Godot's timer fires first and the failure surfaces as
## `RESULT_TIMEOUT` instead. Measured on 4.7.1: the same unreachable port reports
## `CANT_CONNECT` after ~30s with no timeout set, and `TIMEOUT` at 20s with one.
##
## The SDK's default is 30s — right at that boundary — so an unreachable server
## reaches us as a timeout far more often than not. Treating a timeout as though
## the server replied would therefore leave the offline latch rarely able to arm
## and the offline path mostly dead.
##
## Use this rather than comparing codes by hand — the set of codes that mean
## "never arrived" is not obvious and has already been got wrong once.
func reached_server() -> bool:
	return code != NETWORK_UNREACHABLE and code != TIMEOUT


## A sign-in the server cannot sign: the game has no signing key. A 500 that every
## attempt answers the same until the key is issued on the server.
const _GAME_HAS_NO_SIGNING_KEY := "player.game_jwk_not_configured"


## True when re-sending the same request could plausibly succeed.
##
## A 5xx is transient except [code]player.game_jwk_not_configured[/code], which no
## attempt can clear.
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
	if code == _GAME_HAS_NO_SIGNING_KEY:
		return false
	if status == 408 or status == 429:
		return true
	return status >= 500


## Whether the server authoritatively refused this, so re-sending it can never
## succeed.
##
## [b]Not the inverse of [method is_transient].[/b] That answers "is another
## attempt worth making right now"; this answers "did the server decide", which
## is a different question with three cases that fall between them.
##
## [b]An unreadable response is not a refusal.[/b] It says the SDK could not make
## sense of what came back, which is silent on whether the server applied the
## write — a captive portal answering HTML with a 200 arrives here. Judged by
## status it looks transient and stalls a queue forever; judged by kind it looks
## permanent and discards something the server never saw. Keeping it is the
## recoverable mistake.
##
## [b]Nor is a refusal of the game's setup[/b]: `game.*` and `game_version.*` codes
## (the API key, a version of another game) and a bare 404 (an address no Flock
## route answers) refuse every request alike and clear when the setup is fixed, so a
## queue that dropped its entries for one would lose a player's writes to a typo.
##
## [b]401 is not a refusal either[/b] — it clears on the next sign-in. And a 403
## is only this backend's answer when it carries a coded body; a bare one came
## from a proxy or gateway that never consulted the backend at all.
##
## [b]Lives here rather than on a provider because two surfaces now need the same
## verdict.[/b] The offline write queue and the waiting analytics events both have to
## decide whether to drop an entry or keep retrying it, and a second copy of this
## reasoning is a copy that drifts — the two would disagree about a status
## neither author thought about, in the one code path whose bugs are silently
## discarded player data.
func is_permanently_refused() -> bool:
	if code == INVALID_RESPONSE:
		return false
	# About the game's setup, not what was sent: the key, the version, or an address
	# no Flock route answers. Every request is refused the same way until the setup is
	# fixed, and then the same request succeeds.
	if code.begins_with("game.") or code.begins_with("game_version.") \
			or (status == 404 and code.begins_with("flock.")):
		return false
	if status == 401 or code == UNAUTHORIZED:
		return false
	if status == 403:
		return not code.begins_with("flock.")
	if status == 408 or status == 429:
		return false
	return status >= 400 and status < 500


## What to do about this failure: the [member fix] given where it was made, else
## the code's advice, else the advice for its kind of failure
## ([method FlockErrorHints.for_failure]). Never empty.
##
## [b]Deliberately not folded into [member message].[/b] `message` is what the
## server said, and callers log it, compare it and show it — changing it to a
## composed string would rewrite text that existing code already depends on. A
## hint is a second, separate thing: advice the SDK adds, which a caller opts
## into. [method describe] is there for the common case of wanting both.
func hint() -> String:
	return fix if not fix.is_empty() else FlockErrorHints.for_failure(self)


## The failure and how to fix it, as one line a developer can act on: the message,
## then a "Fix:" line. Always safe to log rather than something to guard.
func describe() -> String:
	return "%s\nFix: %s" % [message, hint()]


func _to_string() -> String:
	var head := ("FlockError(%s, status=%d): %s" % [code, status, message]) if status > 0 \
		else ("FlockError(%s): %s" % [code, message])
	return "%s\nFix: %s" % [head, hint()]
