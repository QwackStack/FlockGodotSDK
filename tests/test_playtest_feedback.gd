extends RefCounted

## The playtest feedback sample (`samples/playtest_feedback`): what it sends Protokite, when the
## session timer opens the form and ends the session, and what it keeps on disk.
##
## Protokite is a fake that answers a frame later, as a real request does, and the clock is the
## test's own, so nothing here waits for real time or touches the network.
##
## [b]The shapes are read off Protokite's code[/b] (`protokite/packages/playtest_form` and
## `protokite/dependencies/get_sdk_playtest_context.py`, Qwacks main d568d159), not copied off a
## running backend: no test game existed when this was written. The answer rules mirror
## `services/validate_fields.py`, which is what refuses a form on the server.

## The sample's script. Loaded when the suite runs rather than preloaded: it names the `Flock`
## autoload, as a game's own script does, and a script loaded with the harness is compiled before
## the autoloads exist.
var Sample

const HttpSuite := preload("res://tests/test_http_client.gd")

const FOLDER := "user://flock_test/playtest_feedback"

## `GET /game/sdk/playtest-config`: a form with one question of each of the five kinds.
const _CONFIG := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{' \
	+ '"session_started_event":"session_started","test_id":"01TEST","flock_game_version_id":"version-1",' \
	+ '"features":{"video_recording":true,"exception_capturing":true,"heavy_analytics":true},' \
	+ '"form":{"id":"01FORM","test_id":"01TEST","game_id":"01GAME","title":"How was this playtest?",' \
	+ '"description":"Tell the studio what you liked.","is_published":true,"fields":[' \
	+ '{"id":"rating","type":"rating","label":"How was this session?","required":true,"help_text":null,"options":[]},' \
	+ '{"id":"category","type":"select","label":"What is this about?","required":true,"help_text":null,' \
	+ '"options":["Bug","Feedback"]},' \
	+ '{"id":"title","type":"text","label":"Short title","required":true,"help_text":null,"options":[]},' \
	+ '{"id":"steps","type":"textarea","label":"Steps to reproduce","required":false,' \
	+ '"help_text":"One per line.","options":[]},' \
	+ '{"id":"again","type":"checkbox","label":"Would you play again?","required":true,"help_text":null,"options":[]}' \
	+ '],"created_at":"2026-12-16T09:00:00Z","updated_at":"2026-12-16T09:00:00Z"}}}'

## The same playtest with no published form.
const _CONFIG_WITHOUT_FORM := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{' \
	+ '"session_started_event":"session_started","test_id":"01TEST","flock_game_version_id":"version-1",' \
	+ '"features":{"video_recording":true},"form":null}}'

## `POST /game/sdk/playtest-session`.
const _SESSION := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"session_id":"01SESSION"}}'

## `POST /game/sdk/feedback-form`, taken.
const _FORM_TAKEN := '{"error":{"code":null},"response":{"message":null,"code":null},"result":{"id":"01RESPONSE",' \
	+ '"form_id":"01FORM","test_id":"01TEST","session_id":"01SESSION","steam_id":null,"device_id":"device",' \
	+ '"answers":{"rating":4},"created_at":"2026-12-16T09:10:00Z"}}'

const _MINUTE := 60000

## Every text the sample may show, as [English, Arabic]: the list approved for the three SDKs,
## kept here a second time so a changed letter in the sample fails.
const _APPROVED := {
	"question_heading": ["Help the developers improve this game?", "هل ترغب في مساعدة المطورين على تحسين هذه اللعبة؟"],
	"question_introduction": ["We may record how the game runs while you play. Only the game's developers see it.", "قد نسجل أداء اللعبة أثناء اللعب، ولا يطلع على ذلك إلا مطورو اللعبة."],
	"answer_yes": ["Yes, help the developers", "نعم، أرغب في المساعدة"],
	"answer_not_now": ["Not now", "ليس الآن"],
	"collected_link": ["What's collected?", "ما الذي نجمعه؟"],
	"collected_heading": ["What's collected", "ما الذي نجمعه"],
	"collected_runs": ["How the game runs", "أداء اللعبة"],
	"collected_runs_text": ["Frame rate, memory and the levels you load.", "معدل الإطارات واستهلاك الذاكرة والمراحل التي تدخلها."],
	"collected_who": ["Who sees it", "من يطلع عليها"],
	"collected_who_text": ["Only the game's developers, to find what to fix.", "مطورو اللعبة فقط، لمعرفة ما يحتاج إلى إصلاح."],
	"collected_not_now": ["Not now", "ليس الآن"],
	"collected_not_now_text": ["Nothing is recorded or sent. Feedback you choose to send still reaches the developers.", "لن نسجل أو نرسل أي شيء. الملاحظات التي تختار إرسالها تصل إلى المطورين."],
	"collected_choices": ["Your other choices", "خياراتك الأخرى"],
	"collected_choices_text": ["This does not change any privacy choice the game asks you about.", "لا يؤثر هذا في أي خيار آخر للخصوصية تعرضه عليك اللعبة."],
	"collected_answer": ["Your answer", "إجابتك"],
	"collected_answer_text": ["Asked again every time the game starts.", "نسألك من جديد في كل مرة تبدأ فيها اللعبة."],
	"back": ["Back", "رجوع"],
	"form_title": ["Feedback", "رأيك"],
	"close": ["Close", "إغلاق"],
	"send": ["Send", "إرسال"],
	"problem_needed": ["This one is needed.", "هذا الحقل مطلوب."],
	"problem_rating": ["Choose a rating from 1 to 5.", "اختر تقييماً من 1 إلى 5."],
	"problem_option": ["Choose one of the options given.", "اختر أحد الخيارات المتاحة."],
	"not_sent": ["Some answers need a look: see the notes above, then send again.", "بعض الإجابات تحتاج إلى مراجعة. انظر إلى التنبيهات أعلاه ثم أعد الإرسال."],
	"choose_one": ["Choose one", "اختر خياراً"],
	"ended_heading": ["Thanks for playing", "شكراً على اللعب"],
	"ended_text": ["This session has ended.", "انتهت هذه الجلسة."],
	"language_switch": ["العربية", "English"],
}


## Protokite, answering a frame later. A path answers what [member answers] holds for the first
## part of it that matches, and 200 with no body otherwise.
class FakeProtokite:
	extends RefCounted

	var tree: SceneTree
	var calls: Array[Dictionary] = []
	var answers: Dictionary = {}

	func request(method: int, path: String, body: Variant, game_version_id: String) -> Dictionary:
		calls.append({"method": method, "path": path, "body": body, "game_version_id": game_version_id})
		await tree.process_frame
		for part: String in answers:
			if path.contains(part):
				return answers[part]
		return {"status": 200, "result": null, "text": ""}

	func paths() -> Array:
		return calls.map(func(call: Dictionary) -> String: return call["path"])

	func calls_to(part: String) -> Array:
		return calls.filter(func(call: Dictionary) -> bool: return call["path"].contains(part))


## The game's own node, counting the key presses that reach it unhandled.
class GameKeys:
	extends Node

	var heard: Array = []

	func _unhandled_input(event: InputEvent) -> void:
		if event is InputEventKey and event.pressed:
			heard.append(event.keycode)


func run(t) -> void:
	Sample = load("res://samples/playtest_feedback/playtest_feedback.gd")
	_cleanup()
	_texts(t)
	_answers(t)
	_requests(t)
	await _question_and_session(t)
	await _timer(t)
	await _sending(t)
	await _kept_answers(t)
	await _on_screen(t)
	await _arabic_on_screen(t)
	_timer_settings(t)
	await _timer_on_screen(t)
	await _language_switch(t)
	await _game_translation(t)
	_cleanup()


# ── Texts ────────────────────────────────────────────────────────────────────

func _texts(t) -> void:
	t.section("Playtest feedback sample: the approved texts")

	t.test("the sample names no other engine")
	var source := FileAccess.get_file_as_string(Sample.resource_path)
	var whole_word := RegEx.new()
	for foreign in ["unity", "unreal", "monobehaviour", "blueprint", "uproperty"]:
		# Whole words only, so "community" or "a blueprint for" in plain English is not a mention.
		whole_word.compile("(?i)\\b" + foreign + "\\b")
		t.check(whole_word.search(source) == null, "the sample mentions " + foreign)

	t.test("every text is the approved one, letter for letter, in English and in Arabic")
	t.equal(Sample.TEXTS.size(), _APPROVED.size())
	for key: String in _APPROVED:
		t.equal(Sample.TEXTS.get(key), _APPROVED[key], key)

	t.test("no text speaks of a video or of the screen: this sample records neither")
	for key: String in Sample.TEXTS:
		for text: String in Sample.TEXTS[key]:
			for word: String in ["video", "screen", "فيديو", "شاشت"]:
				t.check(not text.to_lower().contains(word), "%s: %s" % [key, text])

	t.test("the pop-up explains five things, the last one that the question is asked again every launch")
	t.equal(Sample.COLLECTED, [
		["collected_runs", "collected_runs_text"], ["collected_who", "collected_who_text"],
		["collected_not_now", "collected_not_now_text"], ["collected_choices", "collected_choices_text"],
		["collected_answer", "collected_answer_text"]])
	t.equal(_en("collected_answer_text"), "Asked again every time the game starts.")

	t.test("the language is English unless the game's developer picks Arabic")
	var sample: Node = Sample.new()
	t.equal(sample.language, Sample.Language.ENGLISH)
	t.equal(sample.text("send"), "Send")
	sample.language = Sample.Language.ARABIC
	t.equal(sample.text("send"), _ar("send"))
	sample.free()


# ── Answers ──────────────────────────────────────────────────────────────────

func _answers(t) -> void:
	t.section("Playtest feedback sample: answers, by Protokite's rules")
	var fields: Array = Sample.read_answer(200, _CONFIG)["result"]["form"]["fields"]

	t.test("a required question left empty or blank is a problem; an optional one is not")
	var problems: Dictionary = Sample.find_problems(fields, {"title": "   "})
	t.check(problems.has("rating"), "an unchosen rating")
	t.check(problems.has("category"), "an unchosen option")
	t.check(problems.has("title"), "a blank text")
	t.check(not problems.has("steps"), "the optional question")

	t.test("a problem is named by the text to show for it, whichever the language")
	t.equal(problems.get("title"), "problem_needed")
	t.equal(Sample.find_problems(fields, _good({"rating": 6})).get("rating"), "problem_rating")
	t.equal(Sample.find_problems(fields, _good({"category": "Crash"})).get("category"), "problem_option")

	t.test("blank is what Protokite calls blank: a full-width or no-break space alone is no answer")
	# Python's str.strip() takes these off; left in, Protokite refuses the whole form after it closed.
	for blank: String in ["\u3000", "\u00a0", "\u2003 \u0085"]:
		t.check(Sample.find_problems(fields, _good({"title": blank})).has("title"), "U+%04X" % [blank.unicode_at(0)])
	var spaced: Dictionary = _good({"title": "\u00a0Stuck\u3000", "category": "\u3000Bug"})
	t.equal(Sample.find_problems(fields, spaced), {})
	t.equal(Sample.answers_to_send(fields, spaced).get("title"), "Stuck")
	t.equal(Sample.answers_to_send(fields, spaced).get("category"), "Bug")

	t.test("a required checkbox is answered unticked")
	t.check(not problems.has("again"))

	t.test("a rating outside 1 to 5 is a problem")
	t.check(Sample.find_problems(fields, _good({"rating": 0})).has("rating"))
	t.check(Sample.find_problems(fields, _good({"rating": 6})).has("rating"))

	t.test("an option the question does not offer is a problem")
	t.check(Sample.find_problems(fields, _good({"category": "Crash"})).has("category"))

	t.test("answers Protokite would take have no problem")
	t.equal(Sample.find_problems(fields, _good()), {})

	t.test("what is sent: text trimmed, a rating as a number, a checkbox as true or false")
	t.equal(Sample.answers_to_send(fields, {
		"rating": 4, "category": " Bug ", "title": "  Stuck  ", "steps": "1. Jump", "again": true,
	}), {"rating": 4, "category": "Bug", "title": "Stuck", "steps": "1. Jump", "again": true})

	t.test("an empty optional answer and an answer to a question the form does not ask are left out")
	var sent: Dictionary = Sample.answers_to_send(fields, _good({"steps": "  ", "removed_question": "x"}))
	t.check(not sent.has("steps"))
	t.check(not sent.has("removed_question"))

	t.test("an unticked checkbox is sent as false: Protokite refuses a required one that is missing")
	t.equal(Sample.answers_to_send(fields, {})["again"], false)

	t.test("a kind this sample does not know is read as text, as Protokite reads it")
	var unknown: Array = [{"id": "colour", "type": "colour", "label": "Colour", "required": true, "options": []}]
	t.check(Sample.find_problems(unknown, {}).has("colour"))
	t.equal(Sample.answers_to_send(unknown, {"colour": " red "}), {"colour": "red"})


# ── Requests ─────────────────────────────────────────────────────────────────

func _requests(t) -> void:
	t.section("Playtest feedback sample: requests")

	t.test("a request carries the game's API key and its game version id")
	var headers: PackedStringArray = Sample.request_headers("test-key", "version-1")
	t.check(headers.has("X-Flock-API-Key: test-key"))
	t.check(headers.has("X-Game-Version-ID: version-1"))

	t.test("with no game version id the header is left out, and Protokite takes the game's newest playtest")
	t.check(not "\n".join(Sample.request_headers("test-key", "")).contains("X-Game-Version-ID"))

	t.test("an answer's result is read out of Protokite's envelope")
	var config: Dictionary = Sample.read_answer(200, _CONFIG)
	t.equal(config["status"], 200)
	t.equal(config["result"]["form"]["fields"].size(), 5)

	t.test("an answer with no body, or one that is not JSON, has no result")
	t.equal(Sample.read_answer(204, "")["result"], null)
	t.equal(Sample.read_answer(200, "<html>Sign in to the Wi-Fi</html>")["result"], null)


# ── The question and the session ─────────────────────────────────────────────

func _question_and_session(t) -> void:
	t.section("Playtest feedback sample: the question and the session")

	t.test("the question is asked once the playtest is loaded, and no session starts before the answer")
	var protokite := _protokite(t)
	var clock := {"now": 0}
	var sample := _sample(protokite, clock)
	await sample.start()
	t.equal(sample.state, Sample.State.ASKING)
	t.equal(protokite.paths(), ["/playtest-config"])
	t.equal(protokite.calls[0]["game_version_id"], "version-1")

	t.test("yes starts a session naming this device")
	await sample.answer_consent(true)
	t.equal(sample.state, Sample.State.PLAYING)
	t.equal(sample.session_id, "01SESSION")
	t.equal(protokite.paths(), ["/playtest-config", "/playtest-session"])
	t.check(not str(protokite.calls[1]["body"].get("device_id", "")).is_empty(), "no device_id in the body")
	sample.free()

	t.test("while the pop-up saying what is collected is open, an answer is not taken")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	await sample.start()
	sample.open_whats_collected()
	t.check(sample.whats_collected_open)
	await sample.answer_consent(true)
	t.equal(sample.state, Sample.State.ASKING)
	sample.close_whats_collected()
	t.check(not sample.whats_collected_open)
	await sample.answer_consent(true)
	t.equal(sample.state, Sample.State.PLAYING)

	t.test("the pop-up opens over the question only")
	sample.open_whats_collected()
	t.check(not sample.whats_collected_open)
	sample.free()

	t.test("not now starts no session")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	await sample.start()
	await sample.answer_consent(false)
	t.equal(sample.state, Sample.State.PLAYING)
	t.equal(sample.session_id, "")
	t.equal(protokite.paths(), ["/playtest-config"])
	sample.free()

	t.test("with the question turned off, the session starts without asking")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.ask_for_consent = false
	await sample.start()
	t.equal(sample.state, Sample.State.PLAYING)
	t.equal(sample.session_id, "01SESSION")
	sample.free()

	t.test("with no playtest loaded nothing is asked, nothing starts and the timer does nothing")
	protokite = _protokite(t)
	protokite.answers["/playtest-config"] = Sample.read_answer(0, "")
	sample = _sample(protokite, clock)
	sample.session_length_minutes = 1.0
	await sample.start()
	t.equal(sample.state, Sample.State.OFF)
	clock["now"] += 10 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.OFF)
	t.check(not sample.open_form(), "a form opened with no playtest")
	t.equal(protokite.paths(), ["/playtest-config"])
	sample.free()

	t.test("with no API key Protokite is not asked at all")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.flock_config.api_key = ""
	await sample.start()
	t.equal(sample.state, Sample.State.OFF)
	t.equal(protokite.paths(), [])
	sample.free()

	t.test("with no settings given, the file the SDK starts from is read; this project has none")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.flock_config = null
	await sample.start()
	t.equal(sample.state, Sample.State.OFF)
	t.equal(protokite.paths(), [])
	sample.free()


# ── The session timer ────────────────────────────────────────────────────────

func _timer(t) -> void:
	t.section("Playtest feedback sample: the session timer")

	t.test("the time counts from the answer, not from the launch")
	var protokite := _protokite(t)
	var clock := {"now": 0}
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = 2.0
	await sample.start()
	clock["now"] = 10 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.ASKING, "the timer fired while the question was open")
	await sample.answer_consent(true)
	clock["now"] = 12 * _MINUTE - 1
	sample.tick()
	t.equal(sample.state, Sample.State.PLAYING)

	t.test("at time up the form opens, and the session is still open")
	clock["now"] = 12 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.FORM)
	t.equal(protokite.calls_to("/end").size(), 0)

	t.test("closing the form unsent ends the session and shows the session-ended screen")
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.paths()[-1], "/playtest-session/01SESSION/end")
	t.equal(sample.session_id, "")

	t.test("it fires once a launch: nothing opens or ends again")
	var calls_before := protokite.calls.size()
	clock["now"] += 30 * _MINUTE
	sample.tick()
	await t.settle()
	t.check(not sample.open_form(), "the form opened over the session-ended screen")
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.calls.size(), calls_before)
	sample.free()

	t.test("with no published form, time up goes straight to the session-ended screen")
	protokite = _protokite(t)
	protokite.answers["/playtest-config"] = Sample.read_answer(200, _CONFIG_WITHOUT_FORM)
	sample = await _playing(protokite, clock, 2.0, true)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.calls_to("/end").size(), 1)
	sample.free()

	t.test("a form already open at time up stays open, and closing it ends the session")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 2.0, true)
	t.check(sample.open_form())
	clock["now"] += 2 * _MINUTE
	sample.tick()
	await t.settle()
	t.equal(sample.state, Sample.State.FORM)
	t.equal(protokite.calls_to("/end").size(), 0)
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.calls_to("/end").size(), 1)
	sample.free()

	t.test("before time up, closing the form goes back to the game")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 2.0, true)
	t.check(sample.open_form())
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.PLAYING)
	t.equal(protokite.calls_to("/end").size(), 0)
	sample.free()

	t.test("with the timer off nothing ends, however long the game runs")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 0.0, true)
	clock["now"] += 24 * 60 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.PLAYING)
	sample.free()

	t.test("after not now the form still opens at time up, and with no session there is no end call")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 2.0, false)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.FORM)
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.calls_to("/end").size(), 0)
	sample.free()

	t.test("an end call Protokite did not answer is made again while the session-ended screen shows")
	protokite = _protokite(t)
	protokite.answers["/playtest-session/"] = Sample.read_answer(0, "")
	sample = await _playing(protokite, clock, 2.0, true)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	sample.close_form()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 1)
	sample.tick()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 1, "tried again at once instead of after a wait")
	protokite.answers["/playtest-session/"] = Sample.read_answer(204, "")
	clock["now"] += Sample.END_AGAIN_AFTER_MSEC
	sample.tick()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 2)
	clock["now"] += Sample.END_AGAIN_AFTER_MSEC
	sample.tick()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 2, "an answered end call was made again")
	sample.free()

	t.test("an end call answered 401 is made again: Protokite says 401 whenever Flock does not vouch for the key")
	protokite = _protokite(t)
	protokite.answers["/playtest-session/"] = Sample.read_answer(401, '{"detail":"Invalid API Key"}')
	sample = await _playing(protokite, clock, 2.0, true)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	sample.close_form()
	await t.settle()
	clock["now"] += Sample.END_AGAIN_AFTER_MSEC
	sample.tick()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 2)

	t.test("an end call Protokite refuses for good is not made again")
	protokite.answers["/playtest-session/"] = Sample.read_answer(404, '{"detail":"Playtest session not found"}')
	clock["now"] += Sample.END_AGAIN_AFTER_MSEC
	sample.tick()
	await t.settle()
	clock["now"] += Sample.END_AGAIN_AFTER_MSEC
	sample.tick()
	await t.settle()
	t.equal(protokite.calls_to("/end").size(), 3)
	sample.free()

	t.test("a key Protokite keeps refusing stops after MOST_REFUSED_ENDS calls, saying what to check")
	protokite = _protokite(t)
	protokite.answers["/playtest-session/"] = Sample.read_answer(401, '{"detail":"Invalid API Key"}')
	sample = await _playing(protokite, clock, 2.0, true)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	sample.close_form()
	for i in Sample.MOST_REFUSED_ENDS + 5:
		await t.settle()
		clock["now"] += Sample.END_AGAIN_AFTER_MSEC
		sample.tick()
	t.equal(protokite.calls_to("/end").size(), Sample.MOST_REFUSED_ENDS)
	sample.free()

	await _timer_started_by_the_game(t)


func _timer_started_by_the_game(t) -> void:
	t.test("with start_session_timer_automatically on, the default, the answer starts the timer as before")
	var protokite := _protokite(t)
	var clock := {"now": 0}
	var sample := _sample(protokite, clock)
	t.check(sample.start_session_timer_automatically)
	sample.session_length_minutes = 2.0
	await sample.start()
	clock["now"] = 5 * _MINUTE
	await sample.answer_consent(true)
	t.equal(sample._ends_at_msec, 7 * _MINUTE)

	t.test("on, a call once the timer counts returns false with one warning saying it already started")
	var result := {}
	var said: Variant = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.equal(result["started"], false)
	t.check(_one_warning(said, "already started"), str(said))
	t.equal(sample._ends_at_msec, 7 * _MINUTE, "the call moved the time up")
	sample.free()

	t.test("on, a call before the answer returns true, warns nothing, and the answer starts the timer")
	sample = _sample(protokite, clock)
	sample.session_length_minutes = 2.0
	await sample.start()
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.check(result["started"] and _no_warning(said), str(said))
	t.equal(sample._ends_at_msec, -1)
	await sample.answer_consent(true)
	t.equal(sample._ends_at_msec, clock["now"] + 2 * _MINUTE)
	sample.free()

	t.test("off, nothing counts after the answer until the game's call, and the time counts from the call")
	clock["now"] = 0
	sample = _sample(protokite, clock)
	sample.start_session_timer_automatically = false
	sample.session_length_minutes = 2.0
	await sample.start()
	await sample.answer_consent(true)
	t.equal(sample._ends_at_msec, -1)
	clock["now"] = 60 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.PLAYING, "time ran out with no call")
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.check(result["started"] and _no_warning(said), str(said))
	clock["now"] = 62 * _MINUTE - 1
	sample.tick()
	t.equal(sample.state, Sample.State.PLAYING)
	clock["now"] = 62 * _MINUTE
	sample.tick()
	t.equal(sample.state, Sample.State.FORM)

	t.test("a call once the time ran out returns false with one warning saying so, and counts nothing again")
	var ended_at: int = sample._ends_at_msec
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.equal(result["started"], false)
	t.check(_one_warning(said, "ran out"), str(said))
	t.equal(sample._ends_at_msec, ended_at)

	t.test("a call once the session ended returns false with one warning saying so")
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.equal(result["started"], false)
	t.check(_one_warning(said, "ended"), str(said))
	sample.free()

	t.test("off, a call before the answer waits for it, and the time counts from the answer")
	clock["now"] = 0
	sample = _sample(protokite, clock)
	sample.start_session_timer_automatically = false
	sample.session_length_minutes = 2.0
	t.check(sample.start_session_timer(), "a call before the playtest loaded was refused")
	await sample.start()
	clock["now"] = 10 * _MINUTE
	sample.tick()
	t.equal([sample.state, sample._ends_at_msec], [Sample.State.ASKING, -1])
	await sample.answer_consent(false)
	t.equal(sample._ends_at_msec, 12 * _MINUTE)

	t.test("called twice, the second call returns false and the time is not moved")
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.equal(result["started"], false)
	t.check(_one_warning(said, "already started"), str(said))
	t.equal(sample._ends_at_msec, 12 * _MINUTE)
	sample.free()

	t.test("with no session length a call returns false with one warning naming session_length_minutes")
	sample = _sample(protokite, clock)
	sample.start_session_timer_automatically = false
	await sample.start()
	await sample.answer_consent(true)
	said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
	t.equal(result["started"], false)
	t.check(_one_warning(said, "session_length_minutes"), str(said))
	t.equal(sample._ends_at_msec, -1)
	sample.free()

	for not_finite: float in [NAN, INF]:
		t.test("a session length of %s is refused like 0, with the same warning" % not_finite)
		sample = _sample(protokite, clock)
		sample.start_session_timer_automatically = false
		sample.session_length_minutes = not_finite
		await sample.start()
		await sample.answer_consent(true)
		said = await _warnings_during(func() -> void: result["started"] = sample.start_session_timer())
		t.equal(result["started"], false)
		t.check(_one_warning(said, "session_length_minutes"), str(said))
		t.equal(sample._ends_at_msec, -1)
		sample.free()

		t.test("on, a session length of %s starts no timer at the answer" % not_finite)
		sample = _sample(protokite, clock)
		sample.session_length_minutes = not_finite
		await sample.start()
		await sample.answer_consent(true)
		t.equal(sample._ends_at_msec, -1)
		sample.free()

	t.test("off, a call while the form is open starts the timer from the call")
	clock["now"] = 0
	sample = _sample(protokite, clock)
	sample.start_session_timer_automatically = false
	sample.session_length_minutes = 2.0
	await sample.start()
	await sample.answer_consent(true)
	t.check(sample.open_form())
	t.equal(sample.state, Sample.State.FORM)
	clock["now"] = 5 * _MINUTE
	t.check(sample.start_session_timer(), "a call with the form open was refused")
	t.equal(sample._ends_at_msec, 7 * _MINUTE)
	sample.free()


# ── Sending the form ─────────────────────────────────────────────────────────

func _sending(t) -> void:
	t.section("Playtest feedback sample: sending the form")
	var clock := {"now": 0}

	t.test("answers with a problem are not sent, and the form stays open")
	var protokite := _protokite(t)
	var sample := await _playing(protokite, clock, 0.0, true)
	t.check(sample.open_form())
	sample.answers = {"title": "Stuck"}
	t.check(not sample.send_form())
	await t.settle()
	t.equal(sample.state, Sample.State.FORM)
	t.check(sample.problems.has("rating"))
	t.equal(protokite.calls_to("/feedback-form").size(), 0)
	t.equal(sample.kept_answers().size(), 0)

	t.test("good answers are sent with the session and the device, and the form closes")
	sample.answers = _good()
	t.check(sample.send_form())
	await t.settle()
	t.equal(sample.state, Sample.State.PLAYING)
	var sent: Array = protokite.calls_to("/feedback-form")
	t.equal(sent.size(), 1)
	t.equal(sent[0]["body"].get("session_id"), "01SESSION")
	t.equal(sent[0]["body"].get("answers"), {"rating": 4, "category": "Bug", "title": "Stuck", "again": false})
	t.check(not str(sent[0]["body"].get("device_id", "")).is_empty(), "no device_id: Protokite refuses the form")
	t.equal(sent[0]["game_version_id"], "version-1")

	t.test("answers Protokite took are not kept on disk")
	t.equal(sample.kept_answers().size(), 0)

	t.test("in a session the form opens again holding what was sent: a second send replaces the first on Protokite")
	t.equal(sample.answers, _good())
	sample.free()

	t.test("with no session the body names none: Protokite stores an empty one as a session")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 0.0, false)
	sample.open_form()
	sample.answers = _good()
	sample.send_form()
	await t.settle()
	t.check(not protokite.calls_to("/feedback-form")[0]["body"].has("session_id"))

	t.test("with no session every send is a response of its own, so the form opens empty")
	t.equal(sample.answers, {})
	sample.free()

	t.test("at time up, sending the form ends the session too")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 2.0, true)
	clock["now"] += 2 * _MINUTE
	sample.tick()
	sample.answers = _good()
	t.check(sample.send_form())
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(protokite.calls_to("/feedback-form").size(), 1)
	t.equal(protokite.calls_to("/end").size(), 1)
	sample.free()


# ── Answers kept on disk ─────────────────────────────────────────────────────

func _kept_answers(t) -> void:
	t.section("Playtest feedback sample: answers kept until Protokite takes them")
	var clock := {"now": 0}

	t.test("answers Protokite could not be reached for stay on disk")
	var protokite := _protokite(t)
	protokite.answers["/feedback-form"] = Sample.read_answer(0, "")
	var sample := await _playing(protokite, clock, 0.0, true)
	sample.open_form()
	sample.answers = _good()
	t.check(sample.send_form(), "the player is not asked to send again: the answers are kept")
	await t.settle()
	t.equal(sample.state, Sample.State.PLAYING)
	var kept: PackedStringArray = sample.kept_answers()
	t.equal(kept.size(), 1)
	sample.free()

	t.test("a kept file never holds the API key")
	t.check(not FileAccess.get_file_as_string(kept[0]).contains("test-key"))

	t.test("the next launch sends them under the game version they were written under, then forgets them")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.flock_config.game_version_id = "version-2"
	await sample.start()
	await t.settle()
	var sent: Array = protokite.calls_to("/feedback-form")
	t.equal(sent.size(), 1)
	t.equal(sent[0]["game_version_id"], "version-1")
	t.equal(sent[0]["body"].get("session_id"), "01SESSION")
	t.equal(sent[0]["body"]["answers"].get("title"), "Stuck")
	t.equal(sample.kept_answers().size(), 0)
	sample.free()

	t.test("answers Protokite refuses are forgotten: sending them again could never work")
	for status: int in [404, 422]:
		_keep_one()
		protokite = _protokite(t)
		protokite.answers["/feedback-form"] = Sample.read_answer(status, '{"detail":"Missing required answer \'title\'"}')
		sample = _sample(protokite, clock)
		await sample.start()
		await t.settle()
		t.equal(sample.kept_answers().size(), 0, "HTTP %d" % [status])
		sample.free()

	t.test("with no answer from Protokite they stay, and the ones behind are not tried this launch")
	_keep_one()
	_keep_one()
	protokite = _protokite(t)
	protokite.answers["/feedback-form"] = Sample.read_answer(0, "")
	sample = _sample(protokite, clock)
	await sample.start()
	await t.settle()
	t.equal(protokite.calls_to("/feedback-form").size(), 1)
	t.equal(sample.kept_answers().size(), 2)
	sample.free()

	t.test("a server error keeps one without holding back the ones behind it")
	protokite = _protokite(t)
	protokite.answers["/feedback-form"] = Sample.read_answer(503, '{"detail":"Could not reach Flock to verify SDK key"}')
	sample = _sample(protokite, clock)
	await sample.start()
	await t.settle()
	await t.settle()
	t.equal(protokite.calls_to("/feedback-form").size(), 2)
	t.equal(sample.kept_answers().size(), 2)
	sample.free()
	_cleanup()

	t.test("a 200 that is not Protokite's own answer does not count as taken")
	_keep_one()
	protokite = _protokite(t)
	protokite.answers["/feedback-form"] = Sample.read_answer(200, "<html>Sign in to the Wi-Fi</html>")
	sample = _sample(protokite, clock)
	await sample.start()
	await t.settle()
	t.equal(sample.kept_answers().size(), 1)
	sample.free()
	_cleanup()

	t.test("a second send in a session replaces the first one still waiting on disk, as it would on Protokite")
	protokite = _protokite(t)
	protokite.answers["/feedback-form"] = Sample.read_answer(503, "{}")
	sample = await _playing(protokite, clock, 0.0, true)
	for title: String in ["First", "Second"]:
		sample.open_form()
		sample.answers = _good({"title": title})
		sample.send_form()
		await t.settle()
	var waiting: PackedStringArray = sample.kept_answers()
	t.equal(waiting.size(), 1)
	t.check(waiting.size() == 1 and FileAccess.get_file_as_string(waiting[0]).contains("Second"), "the first one stayed")
	sample.free()
	_cleanup()

	t.test("a kept file that cannot be read is removed without a request")
	DirAccess.make_dir_recursive_absolute(FOLDER)
	var unreadable := FileAccess.open(FOLDER.path_join("1-00000000.json"), FileAccess.WRITE)
	unreadable.store_string("{ not json")
	unreadable.close()
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	await sample.start()
	await t.settle()
	t.equal(protokite.calls_to("/feedback-form").size(), 0)
	t.equal(sample.kept_answers().size(), 0)
	sample.free()


# ── On screen ────────────────────────────────────────────────────────────────

func _on_screen(t) -> void:
	t.section("Playtest feedback sample: on screen")
	var clock := {"now": 0}
	var protokite := _protokite(t)
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = 1.0
	await sample.start()
	var first_scene := Node.new()
	t.root.add_child(first_scene)
	first_scene.add_child(sample)
	# As a node saved in a scene file is: owned by the scene's root.
	sample.owner = first_scene
	await t.settle()

	t.test("it moves under the root, so a scene change does not stop the timer")
	t.equal(sample.get_parent(), t.root)
	first_scene.free()
	t.check(is_instance_valid(sample), "freed with the scene it was added to")

	t.test("a second one, from the first scene loaded again, removes itself")
	var second := _sample(protokite, clock)
	t.root.add_child(second)
	await t.settle()
	t.check(not is_instance_valid(second))

	t.test("the question offers its two answers and the link to what is collected")
	t.equal(_button_texts(sample), [_en("answer_yes"), _en("answer_not_now")])
	t.check(_label_texts(sample).has(_en("question_heading")))
	t.check(_label_texts(sample).has(_en("question_introduction")))
	t.equal(_link_texts(sample), [_en("collected_link")])

	t.test("the pop-up lists what is collected under its heading, with Back, over the dimmed question")
	sample.open_whats_collected()
	await t.settle()
	var explained := _label_texts(sample)
	for key: String in ["collected_heading", "collected_runs", "collected_runs_text", "collected_answer",
			"collected_answer_text"]:
		t.check(explained.has(_en(key)), key)
	t.check(_button_texts(sample).has(_en("back")))
	t.check(_dims_the_game(sample), "nothing dims what is behind the pop-up")
	sample.close_whats_collected()
	await t.settle()
	t.check(not _label_texts(sample).has(_en("collected_heading")), "Back left the pop-up up")

	t.test("in a running game the timer needs no call, and goes on while the game is paused")
	await sample.answer_consent(true)
	t.paused = true
	clock["now"] += _MINUTE
	await t.settle()
	t.equal(sample.state, Sample.State.FORM)
	t.paused = false

	t.test("the form draws a control for each of the five kinds of question")
	t.equal(_on_the_panel(sample, "LineEdit").size(), 1, "text")
	t.equal(_on_the_panel(sample, "TextEdit").size(), 1, "textarea")
	t.equal(_on_the_panel(sample, "CheckBox").size(), 1, "checkbox")
	var texts := _button_texts(sample)
	for wanted: String in ["1", "5", _en("close"), _en("send")]:
		t.check(texts.has(wanted), "no '%s' button among %s" % [wanted, texts])
	var shown := _label_texts(sample)
	t.equal(shown[shown.find("How was this session?") + 1], "*", "a required question is not marked")
	t.check(shown[shown.find("Steps to reproduce") + 1] != "*", "an optional question is marked")
	t.check(_label_texts(sample).has("How was this playtest?"), "the studio's title is not shown")

	t.test("a question with options is a list that starts unanswered, and its first line takes the answer back")
	var lists: Array = _on_the_panel(sample, "OptionButton")
	t.equal(lists.size(), 1)
	var list: OptionButton = lists[0]
	t.equal([list.get_item_text(0), list.get_item_text(1), list.get_item_text(2)], [_en("choose_one"), "Bug", "Feedback"])
	list.item_selected.emit(2)
	t.equal(sample.answers.get("category"), "Feedback")
	list.item_selected.emit(0)
	t.check(not sample.answers.has("category"), "the first line left the answer in")

	t.test("the game is not paused under the form unless the setting says so")
	t.check(not t.paused)

	t.test("a problem shows against its question once sending is tried")
	t.check(not _label_texts(sample).has(_en("problem_needed")))
	sample.send_form()
	await t.settle()
	t.check(_label_texts(sample).has(_en("problem_needed")))
	t.check(_label_texts(sample).has(_en("not_sent")))

	t.test("the session-ended screen says so, offers no control and pauses the game")
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.equal(_button_texts(sample), [])
	t.equal(_label_texts(sample), [_en("ended_heading"), _en("ended_text")])
	t.check(t.paused)

	t.test("the game shows dimmed behind the session-ended screen, not blacked out")
	t.check(_dims_the_game(sample))

	t.test("the game stays paused under the session-ended screen when something unpauses it")
	t.paused = false
	await t.settle()
	t.check(t.paused)
	t.paused = false
	sample.free()

	t.test("with the setting on, the game is paused while the form is open and goes on when it closes")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.pause_game_while_form_is_open = true
	sample.session_length_minutes = 1.0
	await sample.start()
	t.root.add_child(sample)
	await sample.answer_consent(true)
	t.check(sample.open_form())
	t.check(t.paused)
	sample.close_form()
	t.check(not t.paused)

	t.test("with the setting on, the form closed at time up leaves the game paused under the session-ended screen")
	clock["now"] += _MINUTE
	await t.settle()
	t.equal(sample.state, Sample.State.FORM)
	sample.close_form()
	await t.settle()
	t.equal(sample.state, Sample.State.ENDED)
	t.check(t.paused)
	t.paused = false
	sample.free()

	t.test("over real HTTP, a playtest asked for before the node has moved under the root still loads")
	# Godot drops a request without a word when its node leaves the tree, which the move is.
	var body := _CONFIG.to_utf8_buffer()
	var host = HttpSuite.OneAnswerHost.new()
	var port: int = host.start(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
		% [body.size()] + "Connection: close\r\n\r\n").to_utf8_buffer() + body)
	sample = Sample.new()
	sample.flock_config = FlockConfig.new()
	sample.flock_config.api_key = "test-key"
	sample.protokite_api_url = "http://127.0.0.1:%d" % [port]
	sample.kept_answers_folder = FOLDER
	var scene := Node.new()
	t.root.add_child(scene)
	scene.add_child(sample)
	sample.start()
	var give_up_at := Time.get_ticks_msec() + 4000
	while sample.state == Sample.State.WAITING and Time.get_ticks_msec() < give_up_at:
		await t.process_frame
	host.finish()
	t.equal(sample.state, Sample.State.ASKING)
	t.equal(sample.form.get("title"), "How was this playtest?")
	sample.free()
	scene.free()


# ── Arabic ───────────────────────────────────────────────────────────────────

func _arabic_on_screen(t) -> void:
	t.section("Playtest feedback sample: Arabic")
	var clock := {"now": 0}
	var protokite := _protokite(t)
	var sample := _sample(protokite, clock)
	sample.language = Sample.Language.ARABIC
	sample.session_length_minutes = 1.0
	await sample.start()
	t.root.add_child(sample)
	await t.settle()

	t.test("with Arabic picked the question is in Arabic and reads right to left")
	t.equal(_button_texts(sample), [_ar("answer_yes"), _ar("answer_not_now")])
	t.check(_label_texts(sample).has(_ar("question_heading")))
	t.equal(_link_texts(sample), [_ar("collected_link")])
	t.check(_panel(sample).is_layout_rtl())

	t.test("the pop-up is in Arabic")
	sample.open_whats_collected()
	await t.settle()
	t.check(_label_texts(sample).has(_ar("collected_answer_text")))
	t.check(_button_texts(sample).has(_ar("back")))
	sample.close_whats_collected()

	t.test("the form's own words are Arabic; what the studio wrote on Protokite is drawn as written")
	await sample.answer_consent(true)
	t.check(sample.open_form())
	await t.settle()
	t.check(_button_texts(sample).has(_ar("send")))
	t.check(_button_texts(sample).has(_ar("close")))
	t.check(_label_texts(sample).has("How was this session?"))
	t.equal(_on_the_panel(sample, "OptionButton")[0].get_item_text(0), _ar("choose_one"))
	sample.send_form()
	await t.settle()
	t.check(_label_texts(sample).has(_ar("problem_needed")))
	t.check(_label_texts(sample).has(_ar("not_sent")))
	t.check(_panel(sample).is_layout_rtl())

	t.test("the session-ended screen is in Arabic")
	clock["now"] += _MINUTE
	await t.settle()
	sample.close_form()
	await t.settle()
	t.equal(_label_texts(sample), [_ar("ended_heading"), _ar("ended_text")])
	t.paused = false
	sample.free()

	t.test("English stays left to right on a machine set to Arabic: the language is the developer's pick")
	var machine_language := TranslationServer.get_locale()
	TranslationServer.set_locale("ar")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	await sample.start()
	t.root.add_child(sample)
	await t.settle()
	t.equal(_button_texts(sample), [_en("answer_yes"), _en("answer_not_now")])
	t.check(not _panel(sample).is_layout_rtl())
	TranslationServer.set_locale(machine_language)
	sample.free()


# ── The timer on screen ──────────────────────────────────────────────────────

func _timer_settings(t) -> void:
	t.section("Playtest feedback sample: the timer's settings")

	t.test("the timer's six settings sit beside the session length, in the inspector's order")
	var sample: Node = Sample.new()
	var shown: Array = []
	var hints := {}
	for property: Dictionary in sample.get_property_list():
		if property["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE and property["usage"] & PROPERTY_USAGE_EDITOR:
			shown.append(property["name"])
			hints[property["name"]] = property
	t.equal(shown, ["session_length_minutes", "start_session_timer_automatically", "show_session_timer",
		"session_timer_position", "session_timer_size", "session_timer_opacity", "session_timer_hide_key", "protokite_api_url", "ask_for_consent",
		"pause_game_while_form_is_open", "language", "flock_config"])

	t.test("the place, the size and the key are lists to pick from, the opacity a slider from 0.2 to 1")
	for name: String in ["session_timer_position", "session_timer_size", "session_timer_hide_key"]:
		t.equal(hints.get(name, {}).get("hint"), PROPERTY_HINT_ENUM, name)
	t.equal(_choices(hints.get("session_timer_position", {})),
		"top left:0,top center:1,top right:2,bottom left:3,bottom center:4,bottom right:5")
	t.equal(_choices(hints.get("session_timer_size", {})), "small:0,medium:1,large:2")
	t.equal(hints.get("session_timer_opacity", {}).get("hint"), PROPERTY_HINT_RANGE)
	t.check(str(hints.get("session_timer_opacity", {}).get("hint_string")).begins_with("0.2,1"),
		str(hints.get("session_timer_opacity", {}).get("hint_string")))

	t.test("by default it shows, at the top in the middle, Medium, solid, with no key to hide it")
	t.equal([sample.get("show_session_timer"), sample.get("session_timer_position"), sample.get("session_timer_size"),
		sample.get("session_timer_opacity"), sample.get("session_timer_hide_key")], [true, 1, 1, 1.0, KEY_NONE])
	sample.free()

	t.test("each of the five has a tooltip of one line, and the language's says it is where the panels start")
	var lines := FileAccess.get_file_as_string(Sample.resource_path).split("\n")
	for name: String in ["show_session_timer", "session_timer_position", "session_timer_size", "session_timer_opacity",
			"session_timer_hide_key"]:
		var at := -1
		for i in lines.size():
			if lines[i].begins_with("@export") and lines[i].contains(" var %s:" % [name]):
				at = i
		t.check(at > 1 and lines[at - 1].begins_with("## ") and not lines[at - 2].begins_with("##"), name)
	var about_language := ""
	for i in lines.size():
		if lines[i].begins_with("@export var language:"):
			var j := i - 1
			while lines[j].begins_with("##"):
				about_language = lines[j] + " " + about_language
				j -= 1
	t.check(about_language.contains("starts in at each launch"), about_language)

	t.test("the time left reads M:SS in Western digits, rounded up to the whole second, minutes past 59 as they are")
	t.equal(Sample._clock(5 * _MINUTE), "5:00")
	t.equal(Sample._clock(5 * _MINUTE - 999), "5:00")
	t.equal(Sample._clock(5 * _MINUTE - 1000), "4:59")
	t.equal(Sample._clock(61000), "1:01")
	t.equal(Sample._clock(1), "0:01")
	t.equal(Sample._clock(75 * _MINUTE), "75:00")
	t.equal(Sample._clock(100 * _MINUTE + 59000), "100:59")
	t.equal(Sample._clock(1800), "0:02", "a session_length_minutes of 0.03")


func _timer_on_screen(t) -> void:
	t.section("Playtest feedback sample: the timer on screen")
	var clock := {"now": 0}
	var protokite := _protokite(t)
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = 5.0
	await sample.start()
	t.root.add_child(sample)
	await t.settle()

	t.test("nothing shows while the question is open: the count has not started")
	t.check(not _timer_showing(sample))

	t.test("from the answer it shows the time left, 5:00 for five minutes, and counts down")
	await sample.answer_consent(true)
	await t.settle()
	t.check(_timer_showing(sample))
	t.equal(_timer_text(sample), "5:00")
	clock["now"] += 1
	await t.settle()
	t.equal(_timer_text(sample), "5:00")
	clock["now"] = 1000
	await t.settle()
	t.equal(_timer_text(sample), "4:59")
	var timer := _timer_label(sample)
	if timer == null:
		t.check(false, "no timer on screen")
		sample.free()
		return

	t.test("it is the digits alone, in the panels' light colour with a thin dark outline, and no box")
	t.equal(timer.get_theme_color("font_color"), Color8(235, 237, 245))
	t.check(timer.get_theme_constant("outline_size") in range(1, 7), str(timer.get_theme_constant("outline_size")))
	t.check(timer.get_theme_color("font_outline_color").get_luminance() < 0.1)
	t.check(timer.get_theme_stylebox("normal") is StyleBoxEmpty, "a box behind the digits")
	t.equal(timer.get_parent().get_child_count(), 1, "something drawn beside the digits")
	t.equal(timer.modulate.a, 1.0)

	t.test("it takes no input: clicks pass through and it never has the focus")
	t.equal(timer.mouse_filter, Control.MOUSE_FILTER_IGNORE)
	t.equal(timer.focus_mode, Control.FOCUS_NONE)

	t.test("it goes on over a paused game, and pauses nothing itself")
	t.check(not t.paused)
	t.paused = true
	clock["now"] = _MINUTE
	await t.settle()
	t.equal(_timer_text(sample), "4:00")
	t.paused = false

	t.test("each of the six places puts it at that edge and side of the screen, clear of the edge")
	var screen: Vector2 = t.root.get_visible_rect().size
	for place: Array in [[0, true, HORIZONTAL_ALIGNMENT_LEFT], [1, true, HORIZONTAL_ALIGNMENT_CENTER],
			[2, true, HORIZONTAL_ALIGNMENT_RIGHT], [3, false, HORIZONTAL_ALIGNMENT_LEFT],
			[4, false, HORIZONTAL_ALIGNMENT_CENTER], [5, false, HORIZONTAL_ALIGNMENT_RIGHT]]:
		sample.set("session_timer_position", place[0])
		await t.settle()
		var box := timer.get_global_rect()
		t.equal(timer.horizontal_alignment, place[2], "place %d" % [place[0]])
		t.equal(box.get_center().y < screen.y / 2.0, place[1], "place %d at %s" % [place[0], box])
		t.check(box.position.y > 0.0 and box.end.y < screen.y and box.position.x > 0.0 and box.end.x < screen.x,
			"place %d at %s on %s" % [place[0], box, screen])
	sample.set("session_timer_position", 1)

	t.test("Small, Medium and Large grow, and the opacity is the setting's")
	var sizes: Array = []
	for size: int in [0, 1, 2]:
		sample.set("session_timer_size", size)
		await t.settle()
		sizes.append(timer.get_theme_font_size("font_size"))
	t.check(sizes[0] < sizes[1] and sizes[1] < sizes[2], str(sizes))
	sample.set("session_timer_size", 1)
	sample.set("session_timer_opacity", 0.5)
	await t.settle()
	t.equal(timer.modulate.a, 0.5)
	sample.set("session_timer_opacity", 1.0)

	t.test("the form the game opens leaves it counting, drawn under the form; Medium is the size of the form's title")
	t.check(sample.open_form())
	await t.settle()
	t.check(_timer_showing(sample))
	var title: Label = _labels(sample, "How was this playtest?")[0]
	t.equal(timer.get_theme_font_size("font_size"), title.get_theme_font_size("font_size"))
	t.check(timer.get_parent().layer < title.get_canvas_layer_node().layer, "drawn over the form")
	sample.close_form()

	t.test("at time up it goes as the form opens, and stays gone")
	clock["now"] = 5 * _MINUTE
	await t.settle()
	t.equal(sample.state, Sample.State.FORM)
	t.check(not _timer_showing(sample))
	sample.close_form()
	await t.settle()
	t.check(not _timer_showing(sample))
	t.paused = false
	sample.free()

	t.test("not translated: in Arabic, on a machine set to Arabic, the same digits read left to right at the same place")
	var machine_language := TranslationServer.get_locale()
	TranslationServer.set_locale("ar")
	protokite = _protokite(t)
	sample = await _playing(protokite, clock, 5.0, true)
	sample.language = Sample.Language.ARABIC
	sample.set("session_timer_position", 0)
	t.root.add_child(sample)
	await t.settle()
	t.equal(_timer_text(sample), "5:00")
	t.check(_timer_label(sample) != null and not _timer_label(sample).is_layout_rtl(), "the timer reads right to left")
	t.check(_timer_label(sample) != null and _timer_label(sample).get_global_rect().position.x < 100.0, "Top Left is not on the left")
	TranslationServer.set_locale(machine_language)
	sample.free()

	t.test("no timer with the session length at 0, nor with Show Session Timer off")
	for setting: Array in [[0.0, true], [5.0, false]]:
		protokite = _protokite(t)
		sample = _sample(protokite, clock)
		sample.session_length_minutes = setting[0]
		sample.set("show_session_timer", setting[1])
		await sample.start()
		t.root.add_child(sample)
		await sample.answer_consent(true)
		await t.settle()
		t.check(not _timer_showing(sample), "%s" % [setting])
		sample.set("session_timer_hide_key", KEY_T)
		_key(t, KEY_T)
		await t.settle()
		t.check(not _timer_showing(sample), "the key brought it back: %s" % [setting])
		sample.free()

	t.test("its key hides it and shows it again, and the game hears the key too")
	var game := GameKeys.new()
	t.root.add_child(game)
	# First in the tree, so the last to hear an unhandled key: whatever the sample does, it is heard after it.
	t.root.move_child(game, 0)
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.session_length_minutes = 5.0
	sample.set("session_timer_hide_key", KEY_T)
	await sample.start()
	t.root.add_child(sample)
	await sample.answer_consent(true)
	await t.settle()
	t.check(_timer_showing(sample))
	_key(t, KEY_T)
	await t.settle()
	t.check(not _timer_showing(sample), "the key did not hide it")
	clock["now"] += _MINUTE
	_key(t, KEY_T)
	await t.settle()
	t.check(_timer_showing(sample), "the key did not show it again")
	t.equal(_timer_text(sample), "4:00", "hidden, it stopped counting")
	t.equal(game.heard, [KEY_T, KEY_T])

	t.test("a held key and other keys change nothing")
	_key(t, KEY_T, true)
	_key(t, KEY_Y)
	await t.settle()
	t.check(_timer_showing(sample))
	sample.free()
	game.free()

	t.test("with no key set, no key hides it")
	protokite = _protokite(t)
	sample = _sample(protokite, clock)
	sample.session_length_minutes = 5.0
	await sample.start()
	t.root.add_child(sample)
	await sample.answer_consent(true)
	for key: Key in [KEY_NONE, KEY_T, KEY_H, KEY_ESCAPE]:
		_key(t, key)
	await t.settle()
	t.check(_timer_showing(sample))
	sample.free()


# ── The language switch ──────────────────────────────────────────────────────

func _language_switch(t) -> void:
	t.section("Playtest feedback sample: the language switch")
	var clock := {"now": 0}
	var protokite := _protokite(t)
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = 5.0
	await sample.start()
	t.root.add_child(sample)
	await t.settle()

	t.test("the question and its pop-up carry no switch")
	t.equal(_switch(sample), null)
	sample.open_whats_collected()
	await t.settle()
	t.equal(_switch(sample), null)
	sample.close_whats_collected()

	t.test("the form carries the switch at the far end of its title row, naming Arabic in its own letters")
	await sample.answer_consent(true)
	t.check(sample.open_form())
	await t.settle()
	var switch := _switch(sample)
	var title: Label = _labels(sample, "How was this playtest?")[0]
	if switch == null:
		t.check(false, "no switch on the form")
		sample.free()
		return
	t.equal(switch.text, "العربية")
	t.equal(switch.get_parent(), title.get_parent())
	t.equal(switch.get_index(), switch.get_parent().get_child_count() - 1)
	t.check(switch.get_global_rect().position.x > title.get_global_rect().end.x - 1.0, "not after the title")

	t.test("pressing it redraws the form in Arabic, right to left, with the answers given and the notes shown")
	_on_the_panel(sample, "Button").filter(func(button: Button) -> bool: return button.text == "4")[0].button_pressed = true
	_on_the_panel(sample, "OptionButton")[0].select(2)
	_on_the_panel(sample, "OptionButton")[0].item_selected.emit(2)
	_on_the_panel(sample, "TextEdit")[0].text = "Jump, then fall"
	_on_the_panel(sample, "TextEdit")[0].text_changed.emit()
	_on_the_panel(sample, "CheckBox")[0].button_pressed = true
	t.check(not sample.send_form(), "sent with the title blank")
	var given: Dictionary = sample.answers.duplicate()
	t.equal(given, {"rating": 4, "category": "Feedback", "steps": "Jump, then fall", "again": true})
	_press(sample, switch)
	await t.settle()
	t.equal(sample.answers, given)
	t.check(_button_texts(sample).has(_ar("send")) and _button_texts(sample).has(_ar("close")))
	t.check(_panel(sample).is_layout_rtl())
	t.check(_labels(sample, "How was this session?").size() == 1, "the studio's words changed")
	var list: OptionButton = _on_the_panel(sample, "OptionButton")[0]
	t.equal([list.get_item_text(0), list.selected], [_ar("choose_one"), 2])
	t.equal(_on_the_panel(sample, "TextEdit")[0].text, "Jump, then fall")
	t.check(_on_the_panel(sample, "CheckBox")[0].button_pressed)
	t.equal(_on_the_panel(sample, "Button").filter(func(button: Button) -> bool:
		return button.button_pressed and button.text.is_valid_int()).map(func(button: Button) -> String:
			return button.text), ["4"])
	t.check(_label_texts(sample).has(_ar("problem_needed")), "the note against the title went")
	t.check(_label_texts(sample).has(_ar("not_sent")))
	t.check(not _label_texts(sample).has(_en("problem_needed")))
	t.equal(sample.state, Sample.State.FORM)

	t.test("in Arabic it names English, still at the far end of the row, which is now the left")
	switch = _switch(sample)
	title = _labels(sample, "How was this playtest?")[0]
	t.equal(switch.text, "English")
	t.check(switch.get_global_rect().end.x < title.get_global_rect().position.x + 1.0, "not after the title")
	t.check(switch.has_focus(), "the focus is lost after a press")

	t.test("the timer is not translated: the switch leaves its digits and its place as they were")
	t.equal(_timer_text(sample), "5:00")
	t.check(_timer_label(sample) != null and not _timer_label(sample).is_layout_rtl())

	t.test("pressing it again goes back to English, the answers still there")
	_press(sample, switch)
	await t.settle()
	t.equal(sample.answers, given)
	t.check(not _panel(sample).is_layout_rtl())
	t.check(_label_texts(sample).has(_en("problem_needed")))
	t.equal(_switch(sample).text, "العربية")

	t.test("the choice holds for the rest of the launch: the form opened again, the session-ended screen")
	_press(sample, _switch(sample))
	await t.settle()
	sample.close_form()
	await t.settle()
	t.check(sample.open_form())
	await t.settle()
	t.check(_button_texts(sample).has(_ar("send")), "the form opened again in English")
	t.equal(_switch(sample).text, "English")
	clock["now"] = 5 * _MINUTE
	await t.settle()
	sample.close_form()
	await t.settle()
	t.equal(_label_texts(sample), [_ar("ended_heading"), _ar("ended_text")])
	t.paused = false
	sample.free()

	t.test("nothing is saved: the next launch starts in the language the developer picked")
	_cleanup()
	for picked: int in [Sample.Language.ENGLISH, Sample.Language.ARABIC]:
		protokite = _protokite(t)
		sample = await _playing(protokite, clock, 5.0, true)
		sample.language = picked
		t.root.add_child(sample)
		t.check(sample.open_form())
		await t.settle()
		t.equal(_switch(sample).text, _APPROVED["language_switch"][picked])
		t.equal(_panel(sample).is_layout_rtl(), picked == Sample.Language.ARABIC)
		sample.free()
	t.check(not DirAccess.dir_exists_absolute(FOLDER), "something was written")



# ── The game's own translations ──────────────────────────────────────────────

func _game_translation(t) -> void:
	t.section("Playtest feedback sample: the game's own translations")
	# A game with a gettext catalogue whose keys are English words, in the machine's language.
	var translation := Translation.new()
	translation.locale = TranslationServer.get_locale()
	for words: String in [_en("answer_not_now"), _en("collected_link"), _en("close"), _en("send"), _en("choose_one"),
			_en("language_switch"), "How was this session?", "Bug", "5:00"]:
		translation.add_message(words, "the game's word")
	TranslationServer.add_translation(translation)
	var clock := {"now": 0}
	var protokite := _protokite(t)
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = 5.0
	await sample.start()
	t.root.add_child(sample)
	await t.settle()
	var games_own := Label.new()
	t.root.add_child(games_own)
	t.equal(games_own.atr(_en("close")), "the game's word", "the game's catalogue is not in use, so this proves nothing")
	games_own.free()

	t.test("a translation the game loads changes none of the question's words")
	t.equal(_translated(sample), [])

	t.test("nor the form's own words, what the studio wrote, or the timer's digits")
	await sample.answer_consent(true)
	t.check(sample.open_form())
	await t.settle()
	t.equal(_timer_text(sample), "5:00")
	t.equal(_translated(sample), [])
	sample.free()
	TranslationServer.remove_translation(translation)


# ── Helpers ──────────────────────────────────────────────────────────────────

func _en(key: String) -> String:
	return _APPROVED[key][0]


func _ar(key: String) -> String:
	return _APPROVED[key][1]


func _protokite(t) -> FakeProtokite:
	var protokite := FakeProtokite.new()
	protokite.tree = t
	protokite.answers["/playtest-config"] = Sample.read_answer(200, _CONFIG)
	protokite.answers["/playtest-session/"] = Sample.read_answer(204, "")
	protokite.answers["/playtest-session"] = Sample.read_answer(200, _SESSION)
	protokite.answers["/feedback-form"] = Sample.read_answer(200, _FORM_TAKEN)
	return protokite


## A sample that is not in the scene tree: its logic runs, nothing is drawn.
func _sample(protokite: FakeProtokite, clock: Dictionary) -> Node:
	var sample: Node = Sample.new()
	sample.flock_config = FlockConfig.new()
	sample.flock_config.api_key = "test-key"
	sample.flock_config.game_version_id = "version-1"
	sample.kept_answers_folder = FOLDER
	sample._request = protokite.request
	sample._now_msec = func() -> int: return clock["now"]
	return sample


## A sample whose question was just answered.
func _playing(protokite: FakeProtokite, clock: Dictionary, minutes: float, yes: bool) -> Node:
	var sample := _sample(protokite, clock)
	sample.session_length_minutes = minutes
	await sample.start()
	await sample.answer_consent(yes)
	return sample


## The warnings pushed while [param body] runs, through a Logger (Godot 4.5 and later); null on an
## engine without one.
func _warnings_during(body: Callable) -> Variant:
	if not ClassDB.class_exists("Logger"):
		await body.call()
		return null
	var source := GDScript.new()
	source.source_code = "\n".join([
		"extends Logger",
		"var warnings: Array = []",
		"func _log_error(_function, _file, _line, code, rationale, _notify, type, _backtraces):",
		"\tif type == 1:",
		"\t\twarnings.append(str(rationale) if str(rationale) != \"\" else str(code))",
	])
	source.reload()
	var listener: Object = source.new()
	OS.call("add_logger", listener)
	await body.call()
	OS.call("remove_logger", listener)
	return listener.warnings


## Whether [param said] is one warning holding [param words]; true when no Logger could listen.
func _one_warning(said: Variant, words: String) -> bool:
	return said == null or (said.size() == 1 and str(said[0]).contains(words))


## Whether [param said] holds no warning; true when no Logger could listen.
func _no_warning(said: Variant) -> bool:
	return said == null or said.is_empty()


## Answers the fixture's form takes, with [param changed] over them.
func _good(changed: Dictionary = {}) -> Dictionary:
	var answers := {"rating": 4, "category": "Bug", "title": "Stuck"}
	answers.merge(changed, true)
	return answers


## Leaves one filled-in form on disk, as a send Protokite did not answer does.
func _keep_one() -> void:
	var sample: Node = Sample.new()
	sample.kept_answers_folder = FOLDER
	sample._keep({"game_version_id": "version-1", "body": {"device_id": "device", "answers": _good()}})
	sample.free()


func _button_texts(sample: Node) -> Array:
	return sample.find_children("*", "Button", true, false).map(func(button: Button) -> String: return button.text)


## Every text showing that is not on a button, top to bottom.
func _label_texts(sample: Node) -> Array:
	var texts: Array = []
	for control: Control in sample.find_children("*", "Control", true, false):
		if not control.is_visible_in_tree():
			continue
		if control is Label:
			texts.append(control.text)
		elif control is RichTextLabel:
			texts.append(control.get_parsed_text())
	return texts


func _link_texts(sample: Node) -> Array:
	return sample.find_children("*", "LinkButton", true, false).map(func(link: LinkButton) -> String: return link.text)


## The controls of one kind drawn on the panel itself: a list's own pop-up, a window of its
## own, is not counted.
func _on_the_panel(sample: Node, kind: String) -> Array:
	return sample.find_children("*", kind, true, false).filter(
		func(control: Control) -> bool: return control.get_window() == sample.get_window())


## The control every panel is drawn in.
func _panel(sample: Node) -> Control:
	return sample._layer.get_child(0)


## Whether a see-through shade lies over the game.
func _dims_the_game(sample: Node) -> bool:
	for shade: ColorRect in sample.find_children("*", "ColorRect", true, false):
		if shade.is_visible_in_tree() and shade.color.a > 0.3 and shade.color.a < 1.0:
			return true
	return false


## The session timer's digits, or null when none was ever drawn.
func _timer_label(sample: Node) -> Label:
	return sample.find_child("SessionTimer", true, false) as Label


func _timer_showing(sample: Node) -> bool:
	return _timer_label(sample) != null and _timer_label(sample).is_visible_in_tree()


func _timer_text(sample: Node) -> String:
	return _timer_label(sample).text if _timer_showing(sample) else ""


## The form's language switch, or null when none shows.
func _switch(sample: Node) -> Button:
	for button: Button in _on_the_panel(sample, "Button"):
		if button.text in _APPROVED["language_switch"] and button.is_visible_in_tree() \
				and not button.is_queued_for_deletion():
			return button
	return null


## A press of [param button] by the player, past the first half second the panels ignore.
func _press(sample: Node, button: Button) -> void:
	sample._shown_at_msec = Time.get_ticks_msec() - 1000
	button.pressed.emit()


## The visible labels reading [param words].
func _labels(sample: Node, words: String) -> Array:
	return sample.find_children("*", "Label", true, false).filter(func(label: Label) -> bool:
		return label.text == words and label.is_visible_in_tree() and not label.is_queued_for_deletion())


## One press and release of [param key], as the game's window gets it.
func _key(t, key: Key, held: bool = false) -> void:
	for pressed: bool in [true, false]:
		var event := InputEventKey.new()
		event.keycode = key
		event.pressed = pressed
		event.echo = held and pressed
		t.root.push_input(event)


## Each text the sample shows that the game's translations would change, as "words: shown".
func _translated(sample: Node) -> Array:
	var changed: Array = []
	for control: Control in sample.find_children("*", "Control", true, false):
		var words: Variant = control.get("text")
		if words is String and not words.is_empty() and control.atr(words) != words:
			changed.append("%s: %s" % [words, control.atr(words)])
	for list: OptionButton in sample.find_children("*", "OptionButton", true, false):
		for i in list.item_count:
			if list.get_popup().atr(list.get_item_text(i)) != list.get_item_text(i):
				changed.append("%s: %s" % [list.get_item_text(i), list.get_popup().atr(list.get_item_text(i))])
	return changed


## An enum setting's choices as the inspector lists them, in lower case and spaced.
func _choices(property: Dictionary) -> String:
	return str(property.get("hint_string", "")).replace("_", " ").to_lower()


func _cleanup() -> void:
	FlockLaunchFolder.delete_tree(ProjectSettings.globalize_path(FOLDER))
