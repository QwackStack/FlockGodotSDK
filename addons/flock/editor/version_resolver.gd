@tool
class_name FlockVersionResolver
extends RefCounted

## Resolves a game version [b]name[/b] to the id the SDK sends, at edit time.
##
## [b]This is the reason T1 exists.[/b] `FlockConfig.game_version_id` is required
## — [method FlockConfig.validation_error] refuses without it — but it is a ULID
## nobody can type from memory. Before this, a developer read it off the
## dashboard and pasted it in by hand, which is exactly the first-five-minutes
## friction that decides whether an SDK gets adopted.
##
## [b]Edit time, never runtime.[/b] Initialization contacts no server on purpose:
## a launch with no connectivity still has to produce a usable client. So the
## lookup happens here, in the editor, and the answer is baked into the config
## resource — the running game reads a value, not a network.
##
## [b]The wire work is split from the request on purpose.[/b] [method url_for]
## and [method read_id] are pure, so the headless suite can cover the two things
## that actually break — building the wrong URL and misreading the envelope —
## without an editor or a server. Only [method resolve] needs either.

## Route the id is looked up through. Kept as the endpoint key rather than a
## literal path so this cannot drift from the table the SDK itself routes on.
const ENDPOINT := "get_game_version_by_name"

## The game the API key belongs to. Same reasoning — the key, not the path.
##
## [b]This route needs only the API key[/b]: no bearer, and no version header
## either. That is what makes it the right connection test — it proves exactly
## what "the URL and key work" means, and it can be run before a version name is
## known, which the by-name lookup cannot.
##
## [b]It is also how the game id is resolved[/b], and there is no other way: this
## API has no by-name game lookup, because the key already identifies the game.
## So the name a developer types is not a query — it is a claim the server's
## answer is checked against. See [method name_mismatch].
const GAME_ENDPOINT := "get_game"


## The by-name lookup URL for this API and version name.
##
## Single source, so the resolve and the connection test cannot disagree about
## where the server is — the mistake would otherwise be invisible until one of
## them worked and the other did not.
static func url_for(api_url: String, version_name: String) -> String:
	var endpoint: Dictionary = FlockEndpoints.ALL.get(ENDPOINT, {})
	var path := str(endpoint.get("path", ""))
	return "%s%s" % [api_url.rstrip("/"), path.replace("{name}", version_name.uri_encode())]


## The URL of the game the API key identifies.
static func game_url_for(api_url: String) -> String:
	var endpoint: Dictionary = FlockEndpoints.ALL.get(GAME_ENDPOINT, {})
	return "%s%s" % [api_url.rstrip("/"), str(endpoint.get("path", ""))]


## The game's name and stage out of a response body, or an empty Dictionary.
##
## Answers `{"id", "name", "stage"}`. Empty means the body was not a game, so a
## caller tests the result rather than the shape — the same rule
## [method read_id] follows.
static func read_game(body: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(body) != OK:
		return {}
	var parsed: Variant = json.data
	if parsed is not Dictionary:
		return {}

	# Enveloped, like every other read here: the game sits under `result`.
	var result: Variant = (parsed as Dictionary).get("result")
	if result is not Dictionary:
		return {}

	var row: Dictionary = result
	var id: Variant = row.get("id")
	if id == null or str(id).is_empty():
		return {}

	# `deleted_at` and `read_me` are present-as-null on this route, so anything
	# read here is read with an explicit null check rather than `get(key, "")`.
	var name: Variant = row.get("name")
	var stage: Variant = row.get("stage")
	return {
		"id": str(id),
		"name": str(name) if name != null else "",
		"stage": str(stage) if stage != null else "",
	}


## A game rendered for the panel: `New (development)`, or just the name when the
## server reports no stage.
static func describe_game(game: Dictionary) -> String:
	var name := str(game.get("name", "")).strip_edges()
	if name.is_empty():
		return ""
	var stage := str(game.get("stage", "")).strip_edges()
	return name if stage.is_empty() else "%s (%s)" % [name, stage]


## One GET, hosted by [param parent] and freed when it ends. Answers
## [code]{"result", "status", "body"}[/code], whatever happened: the edit-time
## tools read a failure from it rather than waiting on one.
static func request_once(parent: Node, url: String, headers: PackedStringArray,
		timeout: float = 15.0) -> Dictionary:
	var http := HTTPRequest.new()
	http.max_redirects = 0  # it carries the API key
	http.timeout = timeout
	parent.add_child(http)
	var started := http.request(url, headers, HTTPClient.METHOD_GET)
	if started != OK:
		http.queue_free()
		# A request that never left never emits request_completed, so awaiting it
		# would hang the caller with no error rather than failing.
		return {"result": HTTPRequest.RESULT_CANT_CONNECT, "status": 0, "body": ""}
	var answer: Array = await http.request_completed
	http.queue_free()
	return {
		"result": answer[0],
		"status": answer[1],
		"body": FlockHttpClient.body_as_text(answer[3] as PackedByteArray),
	}


## Headers for an edit-time lookup.
##
## No bearer: measured, this route takes none, which is what makes resolving
## possible before anyone has signed in — and there is no player at edit time to
## sign in as.
static func headers_for(api_key: String) -> PackedStringArray:
	return PackedStringArray([
		"X-Flock-API-Key: " + api_key,
		"Accept: application/json",
	])


## Reads the version id out of a response body.
##
## Answers an empty String for anything that is not a usable id, so a caller
## tests the result rather than the shape. The route is enveloped, so the id sits
## under `result` — reading the root would find nothing and look like a server
## that answered wrongly.
static func read_id(body: String) -> String:
	var json := JSON.new()
	if json.parse(body) != OK:
		return ""
	var parsed: Variant = json.data
	if parsed is not Dictionary:
		return ""

	var result: Variant = (parsed as Dictionary).get("result")
	if result is not Dictionary:
		return ""

	# Present-as-null is the norm on this API, so `get(key, "")` would hand back
	# the stored null and `str(null)` is the non-empty "<null>".
	var id: Variant = (result as Dictionary).get("id")
	return str(id) if id != null else ""


## A human-readable reason a lookup failed, from what the exchange reported.
##
## Prefers the server's own coded message, because it is more specific than
## anything this file could infer from a status alone.
static func failure_for(result_code: int, status: int, body: String) -> String:
	if result_code != HTTPRequest.RESULT_SUCCESS:
		return "No answer from the server: %s." % [FlockError.describe_transport(result_code)]

	# decode_error takes a PARSED body. Handing it the raw String is not an
	# error — it falls through to a status-derived code and silently drops the
	# server's own message, which is the more specific of the two.
	#
	# Instance API rather than JSON.parse_string, because the static helper
	# pushes a red engine error on malformed input and a failed lookup is an
	# ordinary outcome here.
	var json := JSON.new()
	var parsed: Variant = json.data if json.parse(body) == OK else null

	# [b]"Has a message" is not the same as "the server said something".[/b]
	# decode_error always answers: with no coded body it falls back to
	# from_status, whose message is a restatement of the number we already have.
	# Taking that would shadow the specific advice below with "HTTP 401".
	#
	# A fallback is recognisable by its code being exactly the one the status maps
	# to; anything else came from the server and is more specific than we can be.
	var coded := FlockEnvelope.decode_error(parsed, status)
	var server_spoke := coded != null \
		and not coded.message.is_empty() \
		and coded.code != FlockError.code_for_status(status)
	if server_spoke:
		if status == 404:
			return "%s — check the version name against the dashboard." % [coded.message]
		return coded.message

	if status == 404:
		return "No game version by that name. Check it against the dashboard."
	if status == 401 or status == 403:
		return "The API key was refused (HTTP %d)." % [status]
	if status == 422:
		return "The server rejected the request (HTTP 422) — check the API URL and key."
	return "The server answered HTTP %d." % [status]


## What has to be true before a lookup is worth sending.
##
## Returns an empty String when the inputs are usable. Checked locally so a
## developer who has not filled the form in gets told which field, rather than a
## 422 from the server that names a header they never typed.
static func precondition_error(api_url: String, api_key: String, version_name: String) -> String:
	var credentials := game_precondition_error(api_url, api_key)
	if not credentials.is_empty():
		return credentials
	if version_name.is_empty():
		return "Enter the game version name as it appears in the dashboard."
	return ""


## What has to be true before the game read is worth sending.
##
## The credential half on its own, because the game route takes no version name —
## which is what lets it run first, before anything else is known. Shared with
## [method precondition_error] rather than restated, so the two cannot come to
## disagree about what a usable API URL looks like.
static func game_precondition_error(api_url: String, api_key: String) -> String:
	if api_url.is_empty():
		return "Set the API URL first."
	if not api_url.begins_with("http://") and not api_url.begins_with("https://"):
		return "The API URL needs a scheme (http:// or https://)."
	if api_key.is_empty():
		return "Set the API key first."
	return ""


## Why a typed game name and the game the key opens are not the same game, or an
## empty String when there is nothing to report.
##
## [b]This is the whole reason the name is typed rather than displayed.[/b] An API
## key from the wrong game is otherwise invisible: every call succeeds, against
## the wrong project, and neither the key nor the version id says which game it
## belongs to. A name the developer wrote down is something the server's answer
## can be checked against.
##
## An empty name is not a mismatch — nothing was claimed yet, and the resolve
## fills it in instead. Comparison ignores surrounding whitespace and case,
## because a dashboard name is author-supplied and a trailing space is not a
## different game.
static func name_mismatch(typed_name: String, game: Dictionary) -> String:
	var typed := typed_name.strip_edges()
	var actual := str(game.get("name", "")).strip_edges()
	if typed.is_empty() or actual.is_empty():
		return ""
	if typed.to_lower() == actual.to_lower():
		return ""
	return ("This API key opens “%s”, not “%s”. Check the key against the dashboard — "
		+ "every call would succeed against the wrong game.") % [actual, typed]
