class_name FlockResult
extends RefCounted

## What every SDK call reports.
##
## GDScript has neither generics nor exceptions, so a result carries its payload
## as `Variant` and its failure as a [FlockError]. Callers branch on [member ok]
## and never have to treat a null payload as a stand-in for an error:
##
## [codeblock]
## var result: FlockResult = await Flock.auth.sign_in_with_device().completed
## if not result.ok:
##     push_warning(result.error.describe())
##     return
## var player = result.value
## [/codeblock]
##
## [b]`ok` is the only success test.[/b] Several routes legitimately answer with
## no body, and two answer a nullable model — "no party", "no ban" — so a null
## [member value] on a successful result is meaningful data, not a failure.

var ok: bool = false
var value: Variant = null
var error: FlockError = null


static func success(p_value: Variant = null) -> FlockResult:
	var r := FlockResult.new()
	r.ok = true
	r.value = p_value
	return r


static func failure(p_error: FlockError) -> FlockResult:
	var r := FlockResult.new()
	r.ok = false
	r.error = p_error
	return r


## Shorthand for building a failure from a code.
static func fail(p_code: String, p_message: String, p_status: int = 0) -> FlockResult:
	return FlockResult.failure(FlockError.make(p_code, p_message, p_status))


## The payload, or [param fallback] when the call failed. For callers that treat
## a failure as "no data" rather than as something to surface.
func value_or(fallback: Variant) -> Variant:
	return value if ok else fallback


## The failure's code, or an empty string on success. Saves callers a null check
## when all they want to do is compare.
func error_code() -> String:
	return error.code if error != null else ""


func _to_string() -> String:
	return "FlockResult(ok)" if ok else "FlockResult(%s)" % [error]
