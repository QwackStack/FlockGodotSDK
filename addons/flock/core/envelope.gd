class_name FlockEnvelope
extends RefCounted

## Decodes a response body into a [FlockResult].
##
## The API uses five response shapes and [b]which one a route uses does not follow
## its path[/b]. So this never guesses: the shape is passed in, read from
## [FlockEndpoints], which is generated from the spec. Choosing wrongly by hand
## passes every fixture and fails only against a real backend, which is exactly
## the bug this arrangement removes.
##
## Shapes, as measured from the spec:
## - [b]ENVELOPED[/b] — `{error, response, result}`; the model is under `result`.
## - [b]ENVELOPED_NULLABLE[/b] — same, but a null `result` is a real answer.
## - [b]ROOT[/b] — the body is the model.
## - [b]PAGINATED[/b] — `{items, total, page, limit}` at the root.
## - [b]EMPTY[/b] — no declared schema; an empty body is a success.

const _KEY_ERROR := "error"
const _KEY_RESULT := "result"
const _KEY_RESPONSE := "response"
const _KEY_DETAIL := "detail"
const _KEY_ITEMS := "items"


## Turns a decoded body into a result.
##
## [param shape] comes from the endpoint table — see [FlockEndpoints].
static func decode(body: Variant, status: int, shape: String) -> FlockResult:
	if status >= 400:
		return FlockResult.failure(decode_error(body, status))
	# Only a 2xx answers the request: a redirect points somewhere else, and a 1xx is not final.
	if status >= 300:
		return FlockResult.failure(FlockError.redirected(status))
	if status < 200:
		return FlockResult.fail(FlockError.INVALID_RESPONSE,
			"The server answered HTTP %d, which is not a final answer" % [status], status)

	match shape:
		FlockEndpoints.SHAPE_EMPTY:
			# These routes declare no 200 schema. Whatever arrived, the call worked.
			return FlockResult.success(null)

		FlockEndpoints.SHAPE_ROOT, FlockEndpoints.SHAPE_PAGINATED:
			return FlockResult.success(body)

		FlockEndpoints.SHAPE_ENVELOPED:
			var enveloped := _as_dictionary(body, status)
			if enveloped.error != null:
				return enveloped.error
			if not enveloped.value.has(_KEY_RESULT):
				return FlockResult.fail(
					FlockError.INVALID_RESPONSE,
					"The server's answer has no result in it",
					status)
			return FlockResult.success(enveloped.value[_KEY_RESULT])

		FlockEndpoints.SHAPE_ENVELOPED_NULLABLE:
			var nullable := _as_dictionary(body, status)
			if nullable.error != null:
				return nullable.error
			# A missing or null `result` is the answer here — "no party", "no ban".
			return FlockResult.success(nullable.value.get(_KEY_RESULT))

	return FlockResult.fail(
		FlockError.INVALID_RESPONSE, "Unknown response shape '%s'" % [shape], status)


## Builds an error from a failed response.
##
## Coded errors arrive as `{"detail": {"code", "message"}}`. Validation failures
## (422) arrive as `{"detail": [{loc, msg, type}, …]}` — an array, not an object —
## so both are handled rather than assuming the object form.
##
## A coded error keeps the server's own message in [member FlockError.server_message]
## as well, empty when the server sent none.
static func decode_error(body: Variant, status: int) -> FlockError:
	if typeof(body) == TYPE_DICTIONARY:
		var dict: Dictionary = body
		var detail: Variant = dict.get(_KEY_DETAIL)

		if typeof(detail) == TYPE_DICTIONARY:
			var coded: Dictionary = detail
			var code := str(coded.get("code", "")).strip_edges()
			var raw_message: Variant = coded.get("message")
			var message := "" if raw_message == null else str(raw_message)
			if not code.is_empty():
				return FlockError.make(code, message if not message.is_empty() else code, status, message)

		if typeof(detail) == TYPE_ARRAY:
			return FlockError.make(
				FlockError.code_for_status(status), _describe_validation(detail), status)

		if typeof(detail) == TYPE_STRING and not str(detail).is_empty():
			return FlockError.make(FlockError.code_for_status(status), str(detail), status)

		# Some errors still ride the success envelope's `error` member.
		var embedded := _embedded_error_code(dict)
		if not embedded.is_empty():
			return FlockError.make(embedded, _envelope_message(dict, embedded), status,
				_envelope_message(dict, ""))

	return FlockError.from_status(status)


## The `items` array of a paginated body, or an empty array. Saves every caller
## repeating the key, and keeps the key name in one place if it ever changes.
static func page_items(value: Variant) -> Array:
	if typeof(value) != TYPE_DICTIONARY:
		return []
	var items: Variant = (value as Dictionary).get(_KEY_ITEMS, [])
	return items if typeof(items) == TYPE_ARRAY else []


## Total row count reported alongside a paginated body, or -1 when absent.
static func page_total(value: Variant) -> int:
	if typeof(value) != TYPE_DICTIONARY:
		return -1
	return int((value as Dictionary).get("total", -1))


## A count the server reported under [param key] — a whole, non-negative number —
## or -1 when [param payload] carries none.
##
## Every JSON number arrives as a float, so an integral float is accepted. A
## fraction, a negative, a string or an absent member is not a count, and -1 lets
## a caller refuse the answer rather than report a number the server never sent.
static func count_in(payload: Variant, key: String) -> int:
	if typeof(payload) != TYPE_DICTIONARY:
		return -1
	var value: Variant = (payload as Dictionary).get(key)
	if typeof(value) == TYPE_INT:
		return value if value >= 0 else -1
	if typeof(value) == TYPE_FLOAT and is_finite(value) and value >= 0.0 and value == floor(value):
		return int(value)
	return -1

# ── Internals ────────────────────────────────────────────────────────────────

## Validates that an enveloped body is an object and carries no embedded error.
## Returns `{value, error}` where `error` is a ready-made failing [FlockResult].
static func _as_dictionary(body: Variant, status: int) -> Dictionary:
	if typeof(body) != TYPE_DICTIONARY:
		return {
			"value": {},
			"error": FlockResult.fail(
				FlockError.INVALID_RESPONSE,
				"Expected an enveloped object, got %s" % [type_string(typeof(body))],
				status),
		}

	var dict: Dictionary = body
	var code := _embedded_error_code(dict)
	if not code.is_empty():
		return {
			"value": dict,
			"error": FlockResult.failure(
				FlockError.make(code, _envelope_message(dict, code), status, _envelope_message(dict, ""))),
		}
	return {"value": dict, "error": null}


## The envelope's error code, or an empty string when there is none.
##
## [b]`error` defaults to `{}` in the schema, not to null[/b], so presence alone
## means nothing — only a non-empty `code` inside it is an actual error. Treating
## `{}` as a failure would make every successful enveloped call fail.
##
## [b]And a present-but-null `code` is absent, which is not what
## `Dictionary.get(key, default)` does.[/b] The default applies only when the key
## is missing; when it is there holding null, the null comes back and `str()`
## turns it into the literal `"<null>"` — non-empty, so every successful
## enveloped response would be reported as an error whose code and message both
## read `<null>`. The live server sends exactly that shape (`{"code": null}`),
## which is why this only ever showed up against a real backend.
static func _embedded_error_code(dict: Dictionary) -> String:
	var raw: Variant = dict.get(_KEY_ERROR)
	if typeof(raw) == TYPE_DICTIONARY:
		var code: Variant = (raw as Dictionary).get("code")
		return "" if code == null else str(code).strip_edges()
	if typeof(raw) == TYPE_STRING:
		return str(raw).strip_edges()
	return ""


## Prefers the envelope's own `response.message` over repeating the code.
static func _envelope_message(dict: Dictionary, fallback: String) -> String:
	var response: Variant = dict.get(_KEY_RESPONSE)
	if typeof(response) == TYPE_DICTIONARY:
		# Same present-but-null trap as the code above: the server sends
		# `{"message": null, "code": null}` on a success.
		var raw: Variant = (response as Dictionary).get("message")
		var message := "" if raw == null else str(raw).strip_edges()
		if not message.is_empty():
			return message
	return fallback


## Flattens FastAPI's validation payload into one readable line.
static func _describe_validation(detail: Array) -> String:
	var parts: Array[String] = []
	for entry in detail:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var item: Dictionary = entry
		var location: Variant = item.get("loc", [])
		var field := ""
		if typeof(location) == TYPE_ARRAY and not (location as Array).is_empty():
			var segments: Array = location
			field = str(segments[segments.size() - 1])
		var message := str(item.get("msg", "invalid"))
		parts.append("%s: %s" % [field, message] if not field.is_empty() else message)
	return "Validation failed (%s)" % [", ".join(parts)] if not parts.is_empty() else "Validation failed"
