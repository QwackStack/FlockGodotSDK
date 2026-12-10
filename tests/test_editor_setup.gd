extends RefCounted

## T1 — the editor setup panel's policy, and the version resolver's wire work.
##
## [b]This suite exists because of how T1 is built, not despite it.[/b] The
## headless runner has no editor: it cannot open a panel, click a button, or read
## a dock. If the setup rules lived in the panel, none of them could be covered —
## which is exactly why the facts (editor-specific) are separated from the policy
## (pure). Everything asserted here is reachable without an editor, and that
## separation is the thing under test as much as the rules are.
##
## The same split covers the resolver: building the URL and reading the id back
## are the two things that actually break, and both are pure. Only the request
## itself needs a server, and it is exercised by the live tester instead.

const CONFIG_PATH := "res://flock_config.tres"


func run(t) -> void:
	_checklist(t)
	_checklist_ordering(t)
	_classifier(t)
	_resolver_url(t)
	_resolver_reading(t)
	_resolver_failures(t)
	_resolver_preconditions(t)
	_resolver_game(t)
	_resolver_name_check(t)
	_config_form(t)
	_export_options(t)
	_export_version(t)
	_play_guard_switch(t)
	_purity(t)


# ── The checklist ────────────────────────────────────────────────────────────

func _facts(values: Dictionary) -> FlockSetupFacts:
	return FlockSetupFacts.make(values)


func _healthy() -> FlockSetupFacts:
	return _facts({
		"autoload_registered": true,
		"config_exists": true,
		"config_valid": true,
		"version_resolved": true,
		"connection_verified": true,
		"auto_initialize": true,
	})


func _keys(items: Array) -> Array:
	var out: Array = []
	for item in items:
		out.append(str(item.get("key", "")))
	return out


func _state_of(items: Array, key: String) -> String:
	for item in items:
		if str(item.get("key", "")) == key:
			return str(item.get("state", ""))
	return "<absent>"


func _checklist(t) -> void:
	t.section("T1 — the setup checklist")

	t.test("a fully configured project has no blockers")
	var healthy := FlockSetupChecklist.build(_healthy())
	t.check(not FlockSetupChecklist.has_blockers(healthy))
	for key in ["autoload", "config", "credentials", "version", "connection", "initialization"]:
		t.equal(_state_of(healthy, key), FlockSetupChecklist.DONE, key)

	t.test("every field defaults to the worst case")
	# A fact nobody gathered must read as not-done. The opposite default would
	# make a panel that failed to inspect anything report a healthy project.
	var empty := FlockSetupChecklist.build(FlockSetupFacts.new())
	t.check(FlockSetupChecklist.has_blockers(empty))
	t.equal(_state_of(empty, "autoload"), FlockSetupChecklist.REQUIRED)
	t.equal(_state_of(empty, "config"), FlockSetupChecklist.REQUIRED)

	t.test("a missing config stops the list rather than judging what it cannot see")
	# There is nothing useful to say about credentials in a config that does not
	# exist, and saying it anyway would bury the one row that matters.
	t.equal(_keys(empty), ["autoload", "config"])

	t.test("an unresolved version is REQUIRED, not advisory")
	# initialize() refuses without it, so it genuinely blocks — this is the
	# whole reason the ticket exists.
	var no_version := _healthy()
	no_version.version_resolved = false
	no_version.config_valid = false
	no_version.config_error = "game_version_id is not set. Resolve it from the dashboard."
	var rows := FlockSetupChecklist.build(no_version)
	t.equal(_state_of(rows, "version"), FlockSetupChecklist.REQUIRED)
	t.check(FlockSetupChecklist.has_blockers(rows))

	t.test("and it does not also report the API key as wrong")
	# The two fail validation together but are fixed in completely different
	# ways: one is pasted, the other is looked up. Reporting both sends a
	# developer to check a key that was never the problem.
	t.equal(_state_of(rows, "credentials"), FlockSetupChecklist.DONE)

	t.test("a genuinely bad key IS reported")
	var bad_key := _healthy()
	bad_key.config_valid = false
	bad_key.config_error = "api_key is not set."
	t.equal(_state_of(FlockSetupChecklist.build(bad_key), "credentials"),
		FlockSetupChecklist.REQUIRED)

	t.test("an untested connection is MANUAL, never a failure")
	# Nobody has pressed the button. That is an unknown, not a broken project,
	# and calling it a failure would make a correct setup look broken.
	var untested := _healthy()
	untested.connection_verified = false
	var untested_rows := FlockSetupChecklist.build(untested)
	t.equal(_state_of(untested_rows, "connection"), FlockSetupChecklist.MANUAL)
	t.check(not FlockSetupChecklist.has_blockers(untested_rows),
		"an untested connection must not block")

	t.test("auto-initialize off is ADVISORY, not a blocker")
	# Calling initialize() by hand is a legitimate way to ship.
	var manual_init := _healthy()
	manual_init.auto_initialize = false
	var manual_rows := FlockSetupChecklist.build(manual_init)
	t.equal(_state_of(manual_rows, "initialization"), FlockSetupChecklist.ADVISORY)
	t.check(not FlockSetupChecklist.has_blockers(manual_rows))

	t.test("a missing autoload blocks, because every Flock call would be null")
	var no_autoload := _healthy()
	no_autoload.autoload_registered = false
	t.equal(_state_of(FlockSetupChecklist.build(no_autoload), "autoload"),
		FlockSetupChecklist.REQUIRED)

	t.test("blockers() names exactly the rows that block")
	var named := FlockSetupChecklist.blockers(FlockSetupChecklist.build(no_autoload))
	t.equal(named.size(), 1)
	t.equal(str(named[0].get("key", "")), "autoload")

	t.test("every row carries a detail a developer can act on")
	for item in FlockSetupChecklist.build(FlockSetupFacts.new()):
		t.check(not str(item.get("detail", "")).strip_edges().is_empty(),
			"empty detail on " + str(item.get("key", "")))

	t.test("every state is one of the declared four")
	for item in FlockSetupChecklist.build(untested):
		t.check(str(item.get("state", "")) in FlockSetupChecklist.STATES,
			"unknown state on " + str(item.get("key", "")))


func _checklist_ordering(t) -> void:
	t.section("T1 — the checklist is in fix-it order")

	t.test("the install comes before what it holds")
	# Order is the whole value of a checklist: a developer works down it. Telling
	# them about a connection before the config that configures it is noise.
	var order := _keys(FlockSetupChecklist.build(_healthy()))
	t.equal(order, ["autoload", "config", "credentials", "version",
		"connection", "initialization"])

	t.test("credentials come before the version that needs them")
	# The resolve cannot run without an API key, so a developer sent to resolve
	# first would fail and not know why.
	t.check(order.find("credentials") < order.find("version"))


# ── The play guard ───────────────────────────────────────────────────────────

func _classifier(t) -> void:
	t.section("T1 — the play guard")

	t.test("a healthy project runs with nothing said")
	t.equal(FlockSetupClassifier.classify(_healthy()), FlockSetupClassifier.OK)
	t.check(FlockSetupClassifier.reason(_healthy()).is_empty(),
		"OK must have nothing to say, so emptiness can be the test")

	t.test("the project's own opt-out wins over every fact")
	# A guard a project cannot switch off is a guard it works around. Checked
	# first, before anything else, so nothing can override it.
	t.equal(FlockSetupClassifier.classify(FlockSetupFacts.new(), false),
		FlockSetupClassifier.OK)
	t.check(FlockSetupClassifier.reason(FlockSetupFacts.new(), false).is_empty())

	t.test("no config WARNS rather than blocks")
	# The SDK is offline-safe and a project may simply not be running the scene
	# that uses Flock. Blocking that would be wrong.
	t.equal(FlockSetupClassifier.classify(FlockSetupFacts.new()), FlockSetupClassifier.WARN)

	t.test("a missing autoload BLOCKS")
	var no_autoload := _healthy()
	no_autoload.autoload_registered = false
	t.equal(FlockSetupClassifier.classify(no_autoload), FlockSetupClassifier.BLOCK)

	t.test("an unresolved version BLOCKS, because initialize() refuses")
	var no_version := _healthy()
	no_version.version_resolved = false
	t.equal(FlockSetupClassifier.classify(no_version), FlockSetupClassifier.BLOCK)

	t.test("an otherwise invalid config BLOCKS")
	var invalid := _healthy()
	invalid.config_valid = false
	invalid.config_error = "api_key is not set."
	t.equal(FlockSetupClassifier.classify(invalid), FlockSetupClassifier.BLOCK)

	t.test("an untested connection does NOT block")
	# Counter-case to the four above: this proves the guard blocks on what stops
	# the SDK starting, rather than on anything merely unfinished.
	var untested := _healthy()
	untested.connection_verified = false
	t.equal(FlockSetupClassifier.classify(untested), FlockSetupClassifier.OK)

	t.test("manual initialization does NOT block either")
	var manual_init := _healthy()
	manual_init.auto_initialize = false
	t.equal(FlockSetupClassifier.classify(manual_init), FlockSetupClassifier.OK)

	t.test("every non-OK verdict explains itself")
	for facts in [FlockSetupFacts.new(), no_autoload, no_version, invalid]:
		var verdict := FlockSetupClassifier.classify(facts)
		t.check(not FlockSetupClassifier.reason(facts).strip_edges().is_empty(),
			"no reason given for " + verdict)

	t.test("the blocking reasons name the specific problem, not a generic one")
	t.check(FlockSetupClassifier.reason(no_autoload).contains("autoload"))
	t.check(FlockSetupClassifier.reason(no_version).contains("game version"))
	t.check(FlockSetupClassifier.reason(invalid).contains("api_key"),
		"the config's own error should be passed through")

	t.test("the reasons point at the panel that fixes them")
	# A message naming the problem without naming the fix is half a message.
	t.check(FlockSetupClassifier.reason(no_version).contains("Open Flock setup"))
	t.check(FlockSetupClassifier.reason(FlockSetupFacts.new()).contains("Open Flock setup"))


# ── The resolver ─────────────────────────────────────────────────────────────

func _resolver_url(t) -> void:
	t.section("T1 — the resolver's URL")

	t.test("the route comes from the endpoint table, not a literal")
	# A hardcoded path here could drift from the table the SDK actually routes
	# on, and the two disagreeing is invisible until one of them is wrong.
	var endpoint: Dictionary = FlockEndpoints.ALL.get(FlockVersionResolver.ENDPOINT, {})
	t.check(not endpoint.is_empty(), "the resolver's endpoint key must exist in the table")
	t.equal(str(endpoint.get("path", "")), "/v1/game_version/by-name/{name}")

	t.test("the route takes no bearer, which is what makes edit-time resolving possible")
	# There is no player at edit time to sign in as. If this route needed one,
	# the whole approach would be impossible rather than merely awkward.
	t.check(not bool(endpoint.get("bearer", true)))

	t.test("the name is substituted into the path")
	t.equal(FlockVersionResolver.url_for("https://api.example.test", "1.4.0"),
		"https://api.example.test/v1/game_version/by-name/1.4.0")

	t.test("a trailing slash on the API URL does not double up")
	t.equal(FlockVersionResolver.url_for("https://api.example.test/", "1.4.0"),
		"https://api.example.test/v1/game_version/by-name/1.4.0")

	t.test("a name with spaces or slashes is encoded, not pasted raw")
	# A version called "1.4 rc/2" would otherwise build a URL with a path
	# segment break in it and look up something else entirely.
	var url := FlockVersionResolver.url_for("https://api.example.test", "1.4 rc/2")
	t.check(not url.contains(" "), url)
	t.check(url.ends_with("1.4%20rc%2F2"), url)

	t.test("the API key rides the header the whole SDK uses")
	var headers := FlockVersionResolver.headers_for("key-123")
	var joined := "\n".join(headers)
	t.check(joined.contains("X-Flock-API-Key: key-123"), joined)

	t.test("and no Authorization header is sent")
	t.check(not joined.to_lower().contains("authorization"), joined)


func _resolver_reading(t) -> void:
	t.section("T1 — reading the id back")

	t.test("the id is read from inside the envelope")
	# The route is ENVELOPED. Reading the root would find nothing and present as
	# a server that answered wrongly.
	var body := '{"error":{"code":null},"result":{"id":"01KVCSB5ND68QBATA4468M0APS","name":"1.4.0"}}'
	t.equal(FlockVersionResolver.read_id(body), "01KVCSB5ND68QBATA4468M0APS")

	t.test("a success carrying a null error code is still a success")
	# The P1 trap: every enveloped 200 really does carry {"error":{"code":null}}.
	t.check(not FlockVersionResolver.read_id(body).is_empty())

	t.test("an id sent as null reads as empty, never as \"<null>\"")
	t.equal(FlockVersionResolver.read_id('{"result":{"id":null}}'), "")

	t.test("a root-level id is NOT accepted")
	# Proves the envelope is actually being opened rather than the reader
	# happening to find an `id` wherever it sits.
	t.equal(FlockVersionResolver.read_id('{"id":"01ROOTLEVEL0000000000000A"}'), "")

	t.test("malformed JSON is an empty answer, not a crash")
	t.equal(FlockVersionResolver.read_id("{not json"), "")
	t.equal(FlockVersionResolver.read_id(""), "")
	t.equal(FlockVersionResolver.read_id("[]"), "")
	t.equal(FlockVersionResolver.read_id('{"result":"a string"}'), "")


func _resolver_failures(t) -> void:
	t.section("T1 — explaining a failed lookup")

	t.test("the server's own coded message is preferred over the status")
	# It is the more specific of the two, and it is already written for a
	# developer to read.
	var coded := '{"detail":{"code":"game_version.game_version_by_name_not_found",' \
		+ '"message":"No game version named \'9.9.9\' for this game"}}'
	var explained := FlockVersionResolver.failure_for(HTTPRequest.RESULT_SUCCESS, 404, coded)
	t.check(explained.contains("No game version named"), explained)

	t.test("a coded body is PARSED — handing decode_error a raw String loses it")
	# decode_error takes a parsed body; a String falls through to a
	# status-derived code and silently drops the message above.
	t.check(not explained.begins_with("The server answered"), explained)

	t.test("a lookup that never got an answer names why, not a number")
	var untrusted := FlockVersionResolver.failure_for(HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR, 0, "")
	t.check(untrusted.contains("TLS handshake failed"), untrusted)

	t.test("a 404 says to check the name against the dashboard")
	t.check(FlockVersionResolver.failure_for(
		HTTPRequest.RESULT_SUCCESS, 404, "{}").to_lower().contains("dashboard"))

	t.test("a refused key says so rather than blaming the name")
	for status in [401, 403]:
		var text := FlockVersionResolver.failure_for(HTTPRequest.RESULT_SUCCESS, status, "{}")
		t.check(text.to_lower().contains("key"), "%d: %s" % [status, text])

	t.test("a 422 points at the URL and key, which is what it actually means here")
	t.check(FlockVersionResolver.failure_for(
		HTTPRequest.RESULT_SUCCESS, 422, "{}").contains("API URL"))

	t.test("a transport failure is reported as unreachable, not as a status")
	var unreachable := FlockVersionResolver.failure_for(
		HTTPRequest.RESULT_CANT_CONNECT, 0, "")
	t.check(unreachable.begins_with("No answer from the server"), unreachable)

	t.test("every failure path produces something to show")
	for status in [400, 404, 401, 403, 422, 500, 503]:
		t.check(not FlockVersionResolver.failure_for(
			HTTPRequest.RESULT_SUCCESS, status, "{}").strip_edges().is_empty(),
			"nothing said for HTTP %d" % [status])


func _resolver_game(t) -> void:
	t.section("T1 — reading which game the key opens")

	t.test("the game route needs only the API key")
	# [b]This is why it is the connection test.[/b] No bearer and no version
	# header, so it proves exactly what "the URL and key work" means — and it can
	# be run before a version name is known, which the by-name lookup cannot.
	var endpoint: Dictionary = FlockEndpoints.ALL.get(FlockVersionResolver.GAME_ENDPOINT, {})
	t.check(not endpoint.is_empty(), "the game endpoint key must exist in the table")
	t.check(not bool(endpoint.get("bearer", true)), "the game read must not need a bearer")
	t.equal(str(endpoint.get("path", "")), "/v1/game")

	t.test("the URL comes from the table, not a literal")
	t.equal(FlockVersionResolver.game_url_for("https://api.example.test"),
		"https://api.example.test/v1/game")
	t.equal(FlockVersionResolver.game_url_for("https://api.example.test/"),
		"https://api.example.test/v1/game")

	t.test("the game is read from inside the envelope")
	# Copied off the live route, `deleted_at` null and all.
	var body := '{"error":{"code":null},"result":{"id":"01KVCSANMD9V0CRW85ADE1WJA1",' 		+ '"name":"New","read_me":"","stage":"development",' 		+ '"studio_id":"01KHZVY9HC6Q3G94EE67XBNXVK","deleted_at":null}}'
	var game := FlockVersionResolver.read_game(body)
	t.equal(str(game.get("id", "")), "01KVCSANMD9V0CRW85ADE1WJA1")
	t.equal(str(game.get("name", "")), "New")
	t.equal(str(game.get("stage", "")), "development")

	t.test("a root-level game is NOT accepted")
	# Proves the envelope is opened rather than an `id` being found wherever it
	# happens to sit.
	t.equal(FlockVersionResolver.read_game('{"id":"01ROOT","name":"New"}').size(), 0)

	t.test("anything without an id is not a game")
	# Emptiness is the only test a caller needs, so nothing half-read gets through.
	t.equal(FlockVersionResolver.read_game('{"result":{"name":"New"}}').size(), 0)
	t.equal(FlockVersionResolver.read_game('{"result":{"id":null}}').size(), 0)
	t.equal(FlockVersionResolver.read_game("{not json").size(), 0)
	t.equal(FlockVersionResolver.read_game("").size(), 0)

	t.test("present-as-null members read as empty, never as \"<null>\"")
	var sparse := FlockVersionResolver.read_game('{"result":{"id":"01X","name":null,"stage":null}}')
	t.equal(str(sparse.get("name", "")), "")
	t.equal(str(sparse.get("stage", "")), "")

	t.test("a game renders as name and stage, or just the name")
	t.equal(FlockVersionResolver.describe_game(game), "New (development)")
	t.equal(FlockVersionResolver.describe_game({"name": "New", "stage": ""}), "New")
	t.equal(FlockVersionResolver.describe_game({"name": "", "stage": "development"}), "")
	t.equal(FlockVersionResolver.describe_game({}), "",
		"nothing read means nothing to show, not a stray bracket")


func _resolver_name_check(t) -> void:
	t.section("T1 — checking the typed game name against the key")

	# [b]There is no by-name game lookup on this API[/b], because the key already
	# identifies one game — so a typed name cannot be a query. It is a claim, and
	# this is what checks it. Without the check, an API key from the wrong game is
	# completely silent: every call succeeds, against the wrong project.
	var game := {"id": "01KVCSANMD9V0CRW85ADE1WJA1", "name": "New", "stage": "development"}

	t.test("the name the server reports is not a mismatch")
	t.equal(FlockVersionResolver.name_mismatch("New", game), "")

	t.test("a different name IS, and names both sides")
	# Naming only one leaves the developer guessing which of the two is wrong.
	var wrong := FlockVersionResolver.name_mismatch("Prototype", game)
	t.check(not wrong.is_empty(), "a key opening another game must be reported")
	t.check(wrong.contains("New"), "the mismatch must name the game the key opens")
	t.check(wrong.contains("Prototype"), "and the name that was typed")

	t.test("a name nobody typed is not a disagreement")
	# On a first run the server knows the name and the developer has not written
	# it down yet, so the resolve fills it in rather than refusing.
	t.equal(FlockVersionResolver.name_mismatch("", game), "")
	t.equal(FlockVersionResolver.name_mismatch("   ", game), "")

	t.test("nor is a server that reported no name")
	# Nothing to compare against. Reporting a mismatch here would blame the
	# developer for a sparse response.
	t.equal(FlockVersionResolver.name_mismatch("New", {"id": "01X"}), "")
	t.equal(FlockVersionResolver.name_mismatch("New", {}), "")

	t.test("surrounding whitespace and case are not a different game")
	# A dashboard name is author-supplied and travels through a form field. A
	# trailing space reading as "wrong key" is the BE-8 shape — a single leading
	# space in a stored clientId that presented as a completely different fault.
	t.equal(FlockVersionResolver.name_mismatch("  New  ", game), "")
	t.equal(FlockVersionResolver.name_mismatch("new", game), "")
	t.equal(FlockVersionResolver.name_mismatch("NEW", game), "")

	t.test("but a name that merely contains the other one is a mismatch")
	# The control: a substring test would call these equal, and "New Game" is a
	# perfectly ordinary second project alongside "New".
	t.check(not FlockVersionResolver.name_mismatch("New Game", game).is_empty())
	t.check(not FlockVersionResolver.name_mismatch("Ne", game).is_empty())


func _resolver_preconditions(t) -> void:
	t.section("T1 — refusing a lookup that cannot work")

	t.test("complete inputs pass")
	t.equal(FlockVersionResolver.precondition_error(
		"https://api.example.test", "key-123", "1.4.0"), "")

	t.test("each missing field is named specifically")
	# Sending anyway would answer 422 naming a header the developer never typed,
	# which is a worse message than the one they need.
	t.check(FlockVersionResolver.precondition_error("", "key", "1.4.0").contains("API URL"))
	t.check(FlockVersionResolver.precondition_error(
		"https://x.test", "", "1.4.0").contains("API key"))
	t.check(FlockVersionResolver.precondition_error(
		"https://x.test", "key", "").contains("version name"))

	t.test("a URL with no scheme is caught here rather than at the transport")
	t.check(FlockVersionResolver.precondition_error(
		"api.example.test", "key", "1.4.0").contains("scheme"))

	t.test("the game read needs the credentials and NOT a name")
	# Which is what lets it run first, before a version name is known — and before
	# the game's own name is known, since that is what it answers.
	t.equal(FlockVersionResolver.game_precondition_error(
		"https://api.example.test", "key-123"), "")
	t.check(FlockVersionResolver.game_precondition_error("", "key").contains("API URL"))
	t.check(FlockVersionResolver.game_precondition_error("https://x.test", "").contains("API key"))
	t.check(FlockVersionResolver.game_precondition_error(
		"api.example.test", "key").contains("scheme"))

	t.test("and the two checks cannot disagree about a usable URL")
	# Shared rather than restated: a rule fixed in one and not the other would let
	# one button send a request the other refuses, with no way to see why.
	for bad_url in ["", "api.example.test", "ftp://api.example.test"]:
		t.equal(FlockVersionResolver.game_precondition_error(bad_url, "key"),
			FlockVersionResolver.precondition_error(bad_url, "key", "1.4.0"),
			"the credential half must be the same rule in both")


# ── The generated config form ────────────────────────────────────────────────

func _config_form(t) -> void:
	t.section("T1 — the config form is generated from the resource")

	var config := FlockConfig.new()
	var fields := FlockConfigForm.describe(config)

	t.test("every SDK setting is described")
	# Generated rather than hand-listed, so this is also the assertion that the
	# panel cannot silently lose a field.
	t.check(fields.size() >= 40, "only %d fields described" % [fields.size()])

	t.test("EVERY property maps to a field kind the form can build")
	# [b]The gap-catcher.[/b] field_kind answers "" for anything it cannot
	# express, and a property drawn with the wrong editor — a range as free text,
	# say — lets a developer type a value the config will not hold. A config field
	# added later with an unhandled type fails here rather than appearing broken
	# in the panel.
	for field in fields:
		t.check(str(field["kind"]) in FlockConfigForm.KINDS,
			"%s.%s (type=%d hint=%d) maps to no field kind" % [
				field["group"], field["name"], field["type"], field["hint"]])

	t.test("every field lands on exactly one tab")
	var configuration := FlockConfigForm.for_tab(config, "Configuration")
	var advanced := FlockConfigForm.for_tab(config, "Advanced")
	t.equal(configuration.size() + advanced.size(), fields.size(),
		"a field is on both tabs or neither")
	t.check(configuration.size() > 0)
	t.check(advanced.size() > 0)

	t.test("the settings that must be right come first")
	# Connection and HTTP are what a project cannot work without; the rest are
	# tuning. Splitting them is the whole reason there are two tabs.
	var primary_groups: Array = []
	for field in configuration:
		if not primary_groups.has(str(field["group"])):
			primary_groups.append(str(field["group"]))
	t.check(primary_groups.has("Connection"), str(primary_groups))
	t.check(primary_groups.has("HTTP"), str(primary_groups))

	t.test("Godot's own Resource members are not shown as SDK settings")
	for field in fields:
		t.check(str(field["group"]) != "Resource", str(field["name"]))
		t.check(str(field["name"]) != "resource_path", "resource_path leaked in")

	t.test("the API key is a secret field, not plain text")
	# It is the one value on the panel worth not displaying over someone's
	# shoulder, and the only way the form knows is by name.
	var key_kind := ""
	for field in fields:
		if str(field["name"]) == "api_key":
			key_kind = str(field["kind"])
	t.equal(key_kind, FlockConfigForm.SECRET)

	t.test("a plain string is text, a directory is a directory")
	t.equal(FlockConfigForm.field_kind("api_url", TYPE_STRING, PROPERTY_HINT_NONE),
		FlockConfigForm.TEXT)
	t.equal(FlockConfigForm.field_kind("offline_cache_directory", TYPE_STRING, PROPERTY_HINT_DIR),
		FlockConfigForm.DIRECTORY)

	t.test("a number without a range is a GAP, not a text box")
	# Silently rendering it as text is how a developer types something the config
	# cannot hold. Refusing forces the field to declare a range.
	t.equal(FlockConfigForm.field_kind("whatever", TYPE_INT, PROPERTY_HINT_NONE), "")
	t.equal(FlockConfigForm.field_kind("whatever", TYPE_FLOAT, PROPERTY_HINT_NONE), "")
	t.equal(FlockConfigForm.field_kind("whatever", TYPE_INT, PROPERTY_HINT_RANGE),
		FlockConfigForm.NUMBER)

	t.test("a type the form has never met is a gap too")
	t.equal(FlockConfigForm.field_kind("whatever", TYPE_COLOR, PROPERTY_HINT_NONE), "")
	t.equal(FlockConfigForm.field_kind("whatever", TYPE_DICTIONARY, PROPERTY_HINT_NONE), "")

	t.test("a range hint is read as min, max and step")
	var limits := FlockConfigForm.range_of("1.0,120.0,0.5")
	t.equal(limits["min"], 1.0)
	t.equal(limits["max"], 120.0)
	t.equal(limits["step"], 0.5)

	t.test("a range with no step still gives usable bounds")
	# `@export_range(1, 10)` declares no step, and a form that read 0 there would
	# build a spin box that refuses every value.
	var stepless := FlockConfigForm.range_of("1.0,10.0")
	t.equal(stepless["min"], 1.0)
	t.equal(stepless["max"], 10.0)
	t.equal(stepless["step"], 0.0, "no step declared — the panel supplies one")

	t.test("a range open at one end lets a value past it, as the inspector does")
	var open_ended := FlockConfigForm.range_of("1.0,1000.0,0.5,or_greater")
	t.equal([open_ended["or_greater"], open_ended["or_less"]], [true, false])
	t.equal([stepless["or_greater"], stepless["or_less"]], [false, false], "counter-case: a closed range stays closed")
	var hitch := FlockConfigForm.for_tab(FlockConfig.new(), "Advanced").filter(
		func(field): return field["name"] == "analytics_hitch_frame_time_ms")
	t.check(hitch.size() == 1 and FlockConfigForm.range_of(hitch[0]["hint_string"])["or_greater"],
		"the hitch threshold goes past 1000 ms")
	var panel_text := FileAccess.get_file_as_string("res://addons/flock/editor/setup_panel.gd")
	t.check(panel_text.contains('spin.allow_greater = limits["or_greater"]')
		and panel_text.contains('spin.allow_lesser = limits["or_less"]'), "the panel's number field honours it")

	t.test("only a folder that takes empty says to leave it empty")
	t.check(FlockConfigForm.empty_is_default("offline_cache_directory"))
	t.check(FlockConfigForm.empty_is_default("asset_cache_directory"))
	t.check(not FlockConfigForm.empty_is_default("generated_code_path"),
		"counter-case: the generated code folder refuses empty")
	t.check(not FlockContentCodeGenerator.folder_error("").is_empty(), "which is why it must not say so")

	t.test("a new API address, API key or version name clears the resolved ids, which then read as not resolved")
	t.equal(FlockConfigForm.RESOLVED_FROM_FIELDS, ["api_url", "api_key", "game_version"], "another backend, game or version")
	for property in FlockConfigForm.RESOLVED_FROM_FIELDS:
		var resolved := FlockConfig.new()
		resolved.api_url = "https://old.example"
		resolved.api_key = "flock_old"
		resolved.game_version = "1.0.0"
		resolved.game_id = "game-1"
		resolved.game_version_id = "version-1"
		t.check(FlockConfigForm.set_setting(resolved, property, "changed"), property + " asks to resolve again")
		t.equal([resolved.get(property), resolved.game_id, resolved.game_version_id], ["changed", "", ""], property)
		var facts := _facts({"autoload_registered": true, "config_exists": true,
			"config_error": resolved.validation_error(), "version_resolved": not resolved.game_version_id.is_empty()})
		t.equal(_state_of(FlockSetupChecklist.build(facts), "version"), FlockSetupChecklist.REQUIRED)
		var export_plugin: GDScript = load("res://addons/flock/editor/export_plugin.gd")
		t.check(not export_plugin.version_problem(resolved.game_version_id, "", true).is_empty(),
			"the export check says it is not resolved")
	t.test("counter-case: the same value, spaces aside, or another setting, keeps them")
	var kept := FlockConfig.new()
	kept.api_key = "flock_old"
	kept.game_version_id = "version-1"
	t.check(not FlockConfigForm.set_setting(kept, "api_key", " flock_old "))
	t.check(not FlockConfigForm.set_setting(kept, "request_timeout_seconds", 5.0))
	t.equal(kept.game_version_id, "version-1")

	t.test("labels read like the inspector's, so the two do not look like two settings")
	t.equal(FlockConfigForm.label_for("retry_base_delay_seconds"), "Retry base delay seconds")
	t.equal(FlockConfigForm.label_for("api_url"), "Api url")
	t.equal(FlockConfigForm.label_for(""), "")

	t.test("a group nobody assigned is not silently dropped onto a tab")
	t.equal(FlockConfigForm.tab_for_group("Resource"), "")
	t.equal(FlockConfigForm.tab_for_group(""), "")
	t.equal(FlockConfigForm.tab_for_group("Connection"), "Configuration")
	t.equal(FlockConfigForm.tab_for_group("Assets"), "Advanced")

	t.test("a group added to FlockConfig later still gets a home")
	# Better than dropping it: a new group appearing under Advanced is visible and
	# fixable, whereas one silently absent is the failure this whole form avoids.
	t.equal(FlockConfigForm.tab_for_group("Something New"), "Advanced")

	t.test("describe() on no config is empty rather than an error")
	t.equal(FlockConfigForm.describe(null).size(), 0)

	t.test("a RESOLVED value gets no second editor on the generated tabs")
	# [b]Not tidiness.[/b] These are answers the Setup tab looks up. An id typed by
	# hand no longer matches the name beside it, and nothing here can report the
	# disagreement — a config cannot see the dashboard. That is the exact failure
	# the resolve exists to prevent, so an editable copy would reopen it.
	var described := {}
	for field in fields:
		described[str(field["name"])] = field
	t.check(not described.has("game_id"),
		"game_id is the answer to game_name — it belongs on the Setup tab only")
	t.check(described.has("game_version_id"),
		"the id that actually travels must stay VISIBLE, or a project cannot see what is baked in")
	t.check(not bool(described["game_version_id"]["editable"]),
		"visible is not the same as typeable")

	t.test("and the rule is a declared list, not a pattern")
	# The control. "Anything ending in _id" would have hidden game_version_id too,
	# and a field silently absent from the panel is the gap this form exists to
	# close. Both lists are also checked against the resource, so a typo or a
	# stale entry cannot quietly hide nothing.
	var config_properties := {}
	for property in FlockConfig.new().get_property_list():
		config_properties[str(property["name"])] = true
	for name in FlockConfigForm.HIDDEN_FIELDS:
		t.check(config_properties.has(name), "HIDDEN_FIELDS names %s, which is not a setting" % [name])
	for name in FlockConfigForm.READ_ONLY_FIELDS:
		t.check(config_properties.has(name),
			"READ_ONLY_FIELDS names %s, which is not a setting" % [name])
	t.check(FlockConfigForm.is_editable("game_name"),
		"the NAME is what a developer types — it must stay editable")
	t.check(FlockConfigForm.is_editable("api_url"))
	t.check(not FlockConfigForm.is_editable("game_version_id"))

	t.test("the Setup tab's credential rows are the CONNECTION settings, not copies")
	# [b]Two views of one value that can disagree are worse than one view.[/b] The
	# Setup rows are shortcuts, so each must be the same setting the Configuration
	# tab lists under Connection — asserted rather than trusted, because a shortcut
	# that quietly edited something else would look identical until the two showed
	# different values.
	var connection := {}
	for field in configuration:
		if str(field["group"]) == "Connection":
			connection[str(field["name"])] = field
	for name in FlockConfigForm.SETUP_CREDENTIAL_FIELDS:
		t.check(described.has(name), "%s is not a described setting at all" % [name])
		t.check(connection.has(name),
			"%s is a Setup shortcut but is not a Connection row" % [name])
		t.check(bool(connection.get(name, {}).get("editable", false)),
			"%s is typed on the Setup tab, so it cannot be read-only here" % [name])

	t.test("and a RESOLVED row is not one of them")
	# The control. These two are shown on Setup and are answers, not inputs —
	# listing them as credentials would make the panel write an id the developer
	# never typed over one the server resolved.
	for name in ["game_id", "game_version_id"]:
		t.check(not (name in FlockConfigForm.SETUP_CREDENTIAL_FIELDS),
			"%s is resolved, never typed" % [name])

	t.test("every other field is still editable")
	# So a rule aimed at two settings cannot quietly freeze the tab.
	var frozen: Array = []
	for field in fields:
		if not bool(field["editable"]):
			frozen.append(str(field["name"]))
	t.equal(frozen.size(), FlockConfigForm.READ_ONLY_FIELDS.size(), str(frozen))


# ── The separation itself ────────────────────────────────────────────────────

func _export_options(t) -> void:
	t.section("G12 — the export options the SDK sets")
	var plugin: GDScript = load("res://addons/flock/editor/export_plugin.gd")

	t.test("the export plugin is a tool script, or the editor never calls it")
	t.check(plugin.is_tool())

	t.test("an Android export gets the INTERNET permission")
	# Godot's Android export leaves it off, and then every call fails as offline.
	t.equal(plugin.options_for("Android"), {"permissions/internet": true})

	t.test("no other platform has an option forced")
	for os_name in ["Windows", "Linux", "macOS", "iOS", "Web"]:
		t.equal(plugin.options_for(os_name), {}, os_name)

	t.test("the editor plugin registers the export plugin")
	var source: String = load("res://addons/flock/plugin.gd").source_code
	t.check(source.contains("add_export_plugin(") and source.contains("remove_export_plugin("),
		"plugin.gd must add the export plugin on enable and remove it on disable")

	t.test("the export plugin has no class_name, so an exported game never tries to load it")
	t.equal(plugin.get_global_name(), StringName(),
		"a named script extending an editor class fails to load in an exported game")


func _export_version(t) -> void:
	t.section("Owner-58 — an export reports a game version it cannot use")
	var plugin: GDScript = load("res://addons/flock/editor/export_plugin.gd")

	t.test("the export plugin runs for every platform, so every export is checked")
	# Its export hook runs only for a platform it supports; Android-only would leave
	# the version unchecked on every desktop, phone and web export. Read off the
	# source: an editor export plugin cannot be made outside the editor.
	t.check(plugin.source_code.contains(
		"func _supports_platform(_platform: EditorExportPlatform) -> bool:\n\treturn true\n"),
		"the plugin must support every platform")

	t.test("no game version: the export is reported, with the fix")
	var unresolved: String = plugin.version_problem("", "", true)
	t.check(unresolved.contains("not resolved") and unresolved.contains("Resolve game version"), unresolved)
	t.check(unresolved.contains("Fail export if version unresolved"), "the problem must say how to turn the check off")

	t.test("content code generated for another version: reported, naming both")
	var drifted: String = plugin.version_problem("gv-new", "gv-old", true)
	t.check(drifted.contains("gv-new") and drifted.contains("gv-old")
		and drifted.contains("Generate content code"), drifted)

	t.test("the matching version, or no content code at all, exports quietly")
	t.equal(plugin.version_problem("gv-1", "gv-1", true), "")
	t.equal(plugin.version_problem("gv-1", "", true), "")

	t.test("counter-case: the setting off silences both")
	t.equal(plugin.version_problem("", "", false), "")
	t.equal(plugin.version_problem("gv-new", "gv-old", false), "")

	t.test("the export hook reads the config's own setting and content code folder")
	var source: String = plugin.source_code
	t.check(source.contains("config.fail_export_if_version_unresolved")
		and source.contains("generated_version(config.generated_code_path)")
		and source.contains("EXPORT_MESSAGE_ERROR"), "_export_begin must check the config and report an error")

	t.test("the version the content code was generated for is read off its manifest")
	var folder := "user://flock_test/export_version"
	DirAccess.make_dir_recursive_absolute(folder)
	t.equal(FlockContentCodeGenerator.generated_version(folder), "", "no manifest yet")
	var manifest := FileAccess.open(folder + "/" + FlockContentCodeGenerator.MANIFEST_FILE, FileAccess.WRITE)
	manifest.store_string(FlockContentCodeGdscript.manifest("gv-made", "hash", "2026-12-01T00:00:00Z", {}))
	manifest.close()
	t.equal(FlockContentCodeGenerator.generated_version(folder), "gv-made")
	t.equal(FlockContentCodeGenerator.generated_version(folder + "/"), "gv-made", "a trailing slash")
	DirAccess.remove_absolute(folder + "/" + FlockContentCodeGenerator.MANIFEST_FILE)
	DirAccess.remove_absolute(folder)


func _play_guard_switch(t) -> void:
	t.section("Owner-58 — the play guard follows the config's switch")
	var panel: GDScript = load("res://addons/flock/editor/setup_panel.gd")

	t.test("the config's play_mode_guard_enabled turns the guard off and on")
	var config := FlockConfig.new()
	config.play_mode_guard_enabled = false
	t.equal(panel.guard_enabled(config), false)
	config.play_mode_guard_enabled = true
	t.equal(panel.guard_enabled(config), true)

	t.test("with no config the guard runs: nothing holds the switch")
	t.check(not ResourceLoader.exists(panel.CONFIG_PATH), "the test host must have no flock_config.tres")
	t.equal(panel.guard_enabled(), true)

	t.test("called as the editor calls it, the guard reads flock_config.tres")
	var saved := FlockConfig.new()
	saved.play_mode_guard_enabled = false
	t.equal(ResourceSaver.save(saved, panel.CONFIG_PATH), OK)
	t.equal(panel.guard_enabled(), false, "the project's config turned the guard off")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(panel.CONFIG_PATH))
	t.check(not FileAccess.file_exists(panel.CONFIG_PATH), "the temporary config must be removed")

	t.test("no project setting holds the switch any more")
	t.check(not panel.source_code.contains("guard_on_play"), "the guard must have one switch, on the config")


func _purity(t) -> void:
	t.section("T1 — the policy stays testable")

	t.test("FlockConfig is a @tool script, or the editor cannot read it at all")
	# [b]Not a style rule.[/b] A resource whose script is not tool-mode reaches the
	# editor as a PLACEHOLDER — properties readable, methods uncallable — so
	# `validation_error()` fails with "Attempt to call a method on a placeholder
	# instance", `gather_facts()` aborts, and the panel renders nothing behind
	# three errors that never name the cause. Pinned because the symptom is so far
	# from the one line that fixes it.
	var config_source := FileAccess.get_file_as_string("res://addons/flock/core/config.gd")
	t.check(config_source.begins_with("@tool"),
		"config.gd must start with @tool — the editor reads this resource")

	t.test("every editor script is @tool too")
	for name in ["setup_facts", "setup_checklist", "setup_classifier", "config_form",
			"version_resolver", "setup_panel"]:
		var source := FileAccess.get_file_as_string("res://addons/flock/editor/%s.gd" % [name])
		t.check(source.begins_with("@tool"), name + ".gd must start with @tool")

	t.test("the pure files reach for no editor API")
	# [b]This is the structural assertion.[/b] The moment the checklist or the
	# classifier touches EditorInterface, ProjectSettings or the filesystem, every
	# test above becomes unrunnable — the headless suite has no editor. Asserted
	# on the source so the separation cannot erode quietly.
	for path in ["res://addons/flock/editor/setup_checklist.gd",
			"res://addons/flock/editor/setup_classifier.gd",
			"res://addons/flock/editor/setup_facts.gd",
			"res://addons/flock/editor/config_form.gd"]:
		var source := FileAccess.get_file_as_string(path)
		t.check(not source.is_empty(), "could not read " + path)
		for forbidden in ["EditorInterface", "EditorPlugin", "ProjectSettings",
				"ResourceLoader", "ResourceSaver", "FileAccess", "HTTPRequest"]:
			# Skip the doc comments, which legitimately name these to explain why
			# they are absent — the check is about code, not prose.
			var code := _strip_docs(source)
			t.check(not code.contains(forbidden),
				"%s reaches for %s — the policy must stay pure" % [path.get_file(), forbidden])

	t.test("the resolver's pure half reaches for no editor API either")
	var resolver := _strip_docs(FileAccess.get_file_as_string(
		"res://addons/flock/editor/version_resolver.gd"))
	for forbidden in ["EditorInterface", "EditorPlugin", "ResourceSaver"]:
		t.check(not resolver.contains(forbidden), "version_resolver.gd reaches for " + forbidden)

	t.test("every action that redraws persists the form first")
	# [b]The rule behind a real bug.[/b] These actions end by calling refresh(),
	# and the redraw fills the fields from the config — so an action that reads a
	# value off the form without saving it has that value wiped off screen a
	# moment later, looking exactly as if the button deleted it. Pinned by source
	# because the ordering is the whole fix and nothing else can see it: the
	# headless suite cannot press a button.
	var panel_source := FileAccess.get_file_as_string(
		"res://addons/flock/editor/setup_panel.gd")
	for action in ["func resolve_version", "func test_connection"]:
		var start := panel_source.find(action)
		t.check(start >= 0, "missing " + action)
		var body := panel_source.substr(start, 1800)
		var saves := body.find("save_config()")
		var requests := body.find("await _request(")
		t.check(saves >= 0, action + " must persist the form")
		t.check(requests >= 0, action + " should reach the server")
		t.check(saves < requests,
			action + " must save BEFORE the request, or a redraw eats what was typed")

	t.test("nothing bakes a resolved id without checking the game name first")
	# [b]Pinned by source because the call site is unreachable otherwise.[/b]
	# `name_mismatch` itself is covered above, but whether the panel actually
	# CONSULTS it is panel behaviour, and the headless runner cannot press a
	# button — a deliberate break that removed the call came back green until this
	# existed. The order is the rule: a version id resolved out of a game the
	# developer did not name is precisely what the check prevents.
	for action in ["func resolve_version", "func test_connection"]:
		var start := panel_source.find(action)
		t.check(start >= 0, "missing " + action)
		var body := panel_source.substr(start, 3400)
		var checked := body.find("FlockVersionResolver.name_mismatch(")
		t.check(checked >= 0, action + " must check the typed game name against the answer")
		for writes in ["_adopt_game(", "_config.game_version_id ="]:
			var written := body.find(writes)
			if written >= 0:
				t.check(checked < written,
					"%s writes %s before checking the name" % [action, writes])

	t.test("every Setup credential reaches the resource, and both tabs")
	# [b]A change in the window applies to the asset.[/b] Before this the Setup
	# boxes were read only when a button happened to be pressed, so typing a key
	# and switching tab showed the Connection row still empty — two views of one
	# setting, disagreeing. Pinned by source: the headless runner cannot type into
	# a LineEdit, so the wiring is the only thing that can be checked.
	for name in FlockConfigForm.SETUP_CREDENTIAL_FIELDS:
		t.check(panel_source.contains('"%s")' % [name]),
			"%s must be declared as the setting its Setup row edits" % [name])
	var add_field := panel_source.find("func _add_field")
	t.check(add_field >= 0, "missing _add_field")
	var add_field_body := panel_source.substr(add_field, 1200)
	t.check(add_field_body.contains("_write(property,"),
		"a named Setup row must write through to the config, not wait for a button")
	t.check(add_field_body.contains("focus_exited"),
		"leaving the field has to commit it, or switching tab discards it")

	t.test("and a write updates the other place that setting is shown")
	var write_at := panel_source.find("func _write")
	t.check(write_at >= 0, "missing _write")
	t.check(panel_source.substr(write_at, 900).contains("_mirror("),
		"a saved setting must appear on the other tab without a manual refresh")

	t.test("a write that clears the resolved ids looks them up again at once")
	var write_body := panel_source.substr(write_at, 1400)
	t.check(write_body.contains("var resolve_again := FlockConfigForm.set_setting(_config, property, value)")
		and write_body.contains("if resolve_again:\n\t\tresolve_version()"), "_write must clear and resolve again")
	t.check(panel_source.contains("FlockConfigForm.set_setting(_config, str(field[0]), typed)"),
		"saving the Setup form clears them too")
	var resolve_at := panel_source.find("func _resolve()")
	var stale_check := panel_source.find("if _looked_up != [", resolve_at)
	t.check(resolve_at >= 0 and stale_check >= 0
		and stale_check < panel_source.find("_config.game_version_id = id", resolve_at),
		"an answer for a key or name changed during the lookup must not be written")

	t.test("a redraw never blanks a field the config has nothing for")
	# The rule itself, not merely that a function with the right name exists —
	# the first version of this test asserted the latter and a deliberate break
	# came back green.
	t.check(not FlockConfigForm.should_fill(false, "", "typed-but-unsaved"),
		"a saved-empty value must not wipe text the developer has typed")
	t.check(FlockConfigForm.should_fill(false, "https://api.example.test", "typed-but-unsaved"),
		"a real saved value should still be shown")
	t.check(FlockConfigForm.should_fill(false, "", ""),
		"nothing to lose, nothing to protect")
	t.check(not FlockConfigForm.should_fill(true, "https://api.example.test", "half-ty"),
		"a field being typed into is never overwritten")
	t.check(FlockConfigForm.should_fill(false, "", "   "),
		"whitespace-only is not real input, so overwriting it is safe")

	t.test("and the panel, which is allowed to, exists")
	# The counter-case: if nothing used the editor API, the split above would be
	# proving something vacuous.
	var panel := FileAccess.get_file_as_string("res://addons/flock/editor/setup_panel.gd")
	t.check(not panel.is_empty(), "the panel should exist")
	t.check(panel.contains("EditorInterface") or panel.contains("ProjectSettings"),
		"the panel is where editor calls belong")


## Source with `##` doc lines and `#` comments removed, so a prose mention of a
## class is not mistaken for a call to it.
static func _strip_docs(source: String) -> String:
	var out: PackedStringArray = []
	for line in source.split("\n"):
		var trimmed := line.strip_edges()
		if trimmed.begins_with("#"):
			continue
		out.append(line)
	return "\n".join(out)
