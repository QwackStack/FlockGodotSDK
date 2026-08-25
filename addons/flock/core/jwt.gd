class_name FlockJwt
extends RefCounted

## Reads the expiry out of an access token.
##
## [b]Why this exists at all.[/b] The API's login response is
## `{player_id, access_token, refresh_token}` — it carries no `expires_in` and no
## expiry timestamp. The only place the lifetime is written down is the token's
## own `exp` claim, so a client that wants to know whether a stored session is
## still usable has to read it there.
##
## [b]It is not verification, and must never be mistaken for it.[/b] The
## signature is not checked and cannot be — the client has no key. A token could
## be forged and this would happily report its expiry. That is fine for the one
## thing it is used for: deciding whether to spend a refresh call before trying a
## restored session. The server is what actually validates the token, on every
## request.
##
## Every malformed input answers [constant NO_EXPIRY] rather than raising, so a
## corrupt stored token degrades into "refresh it" instead of a crash.

## Returned when the token carries no readable expiry — not a JWT, wrong number
## of segments, undecodable payload, or no `exp` claim.
const NO_EXPIRY := -1.0

## Characters that may appear in a base64url segment. Checked before decoding
## because `Marshalls.base64_to_utf8` pushes an engine error on malformed input,
## which would put a red console line under an ordinary corrupt-token case.
const _BASE64URL := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_="


## Unix timestamp the token expires at, or [constant NO_EXPIRY] when unknown.
static func expires_at(token: String) -> float:
	var claims := decode_claims(token)
	if not claims.has("exp"):
		return NO_EXPIRY
	var exp: Variant = claims["exp"]
	if typeof(exp) != TYPE_FLOAT and typeof(exp) != TYPE_INT:
		return NO_EXPIRY
	return float(exp)


## True when the token is known to have expired.
##
## [b]Unknown expiry is reported as NOT expired.[/b] The alternative would treat
## every unreadable token as expired and burn a refresh call on it; letting it
## through costs one request that the server rejects, which is the cheaper and
## more honest of the two mistakes — the same asymmetry the offline latch uses.
##
## [param leeway_seconds] treats a token as expired slightly early, so one that
## would die mid-flight is refreshed first.
static func is_expired(token: String, leeway_seconds: float = 30.0) -> bool:
	var exp := expires_at(token)
	if exp == NO_EXPIRY:
		return false
	return Time.get_unix_time_from_system() + leeway_seconds >= exp


## The token's payload claims, or an empty Dictionary when it cannot be read.
static func decode_claims(token: String) -> Dictionary:
	if token.is_empty():
		return {}

	var segments := token.split(".")
	if segments.size() != 3:
		return {}

	var payload := _decode_segment(segments[1])
	if payload.is_empty():
		return {}

	var parser := JSON.new()
	if parser.parse(payload) != OK:
		return {}
	if typeof(parser.data) != TYPE_DICTIONARY:
		return {}
	return parser.data


## Decodes one base64url segment to text, or "" when it cannot be decoded.
static func _decode_segment(segment: String) -> String:
	if segment.is_empty():
		return ""

	# Guard before decoding rather than after: Marshalls pushes an engine error
	# on invalid input, and a corrupt token is a condition to handle quietly.
	for i in segment.length():
		if not _BASE64URL.contains(segment[i]):
			return ""

	# base64url -> standard base64, then restore the padding the format omits.
	var standard := segment.replace("-", "+").replace("_", "/")
	while standard.length() % 4 != 0:
		standard += "="

	return Marshalls.base64_to_utf8(standard)
