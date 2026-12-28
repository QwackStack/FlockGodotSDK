extends Node

## A playtest feedback form with a session timer, for a game with a playtest on Protokite.
##
## Add a Node with this script to the game's first scene. Once Flock has started it loads the
## game's playtest from Protokite, asks the player whether to help the developers (every launch:
## the answer is not saved) and, on yes, starts a playtest session. With
## [member session_length_minutes] set, the feedback form opens when the time is up; when it
## closes, sent or not, the session ends and a "Thanks for playing" screen covers the game until
## the game is closed. Until then the time left shows over the game as minutes and seconds, at
## the top in the middle unless the settings after [member session_length_minutes] place, size,
## fade or hide it, or give the player a key to hide it. The time starts at the player's answer, or,
## with [member start_session_timer_automatically] off, when the game calls [method start_session_timer]. The question links to a pop-up saying
## what is collected.
## [method open_form] opens the form at any other time, from a key or a button of the game's own
## (here the node is named PlaytestFeedback):
##
## [codeblock]
## func _unhandled_input(event: InputEvent) -> void:
##     if event.is_action_pressed("give_feedback"):
##         get_node("/root/PlaytestFeedback").open_form()
## [/codeblock]
##
## The questions are the ones published on Protokite for the game version the project uses, so
## editing the form there needs no new build. Answers Protokite could not be reached for are
## kept on disk and sent at the next launch. No video is recorded.
##
## A session is ended only when its time is up. With no timer, or when the game is closed before
## time up, the session is never ended: Protokite lists it as in progress and, two hours on, as
## abandoned, with no duration.
##
## The panels have Flock's one playtest look and approved words, in
## English or, with [member language] set, in Arabic, read right to left. A switch on the form
## lets the player change its language for the rest of the launch. The three images beside this
## script are the marks the panels carry; without them the panels carry none.
##
## The node moves itself under the scene tree's root, which is why the example finds it there:
## a scene change does not stop the timer, and a second copy (the first scene loaded again)
## removes itself.
##
## [b]Needs[/b] the Flock addon enabled and initialized, and a playtest on Protokite linked to
## the game version in [member FlockConfig.game_version_id]. With no playtest loaded (no network
## at launch, or none linked) nothing is shown that launch, and a warning says why.

## What the sample is doing: WAITING until the playtest is loaded, OFF when it could not be,
## ASKING while the question shows, PLAYING, FORM while the form is open, ENDED once the
## session-ended screen shows.
enum State { WAITING, OFF, ASKING, PLAYING, FORM, ENDED }

## The language of the sample's own words.
enum Language { ENGLISH, ARABIC }

## Where the session timer sits on the screen.
enum SessionTimerPosition { TOP_LEFT, TOP_CENTER, TOP_RIGHT, BOTTOM_LEFT, BOTTOM_CENTER, BOTTOM_RIGHT }

## How large the session timer's digits are.
enum SessionTimerSize { SMALL, MEDIUM, LARGE }

## Every text the sample shows, as [English, Arabic]. The wording is approved for every Flock
## playtest panel: change a line here only through that approval.
const TEXTS := {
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
	# The form's switch names the other language, in its own letters.
	"language_switch": ["العربية", "English"],
}

## What the pop-up behind "What's collected?" explains, in order: a title and its explanation.
const COLLECTED := [
	["collected_runs", "collected_runs_text"], ["collected_who", "collected_who_text"],
	["collected_not_now", "collected_not_now_text"], ["collected_choices", "collected_choices_text"],
	["collected_answer", "collected_answer_text"],
]

## How long after an end call Protokite did not answer the next one is made.
const END_AGAIN_AFTER_MSEC := 10000

## How many 401 answers to the session's end are tried again (five minutes of them) before
## the key itself is taken as refused.
const MOST_REFUSED_ENDS := 30

## The characters Python's `str.strip()` takes off, which is how Protokite trims an answer and
## decides it is blank. Godot's `strip_edges()` leaves the ones past U+0020, a full-width or a
## no-break space among them.
const _BLANKS := "\t\n\u000b\u000c\r\u001c\u001d\u001e\u001f \u0085\u00a0\u1680\u2000\u2001\u2002\u2003" \
	+ "\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000"

# The playtest look, as its colours show on screen: the question, its pop-up and the
# session-ended screen on a near-black card, the form on a slate one.
const _CARD_WIDTH := 620.0
const _POP_UP_WIDTH := 560.0
const _CARD_PADDING := 28.0
const _CARD_COLOUR := Color8(10, 13, 18, 245)
const _FORM_COLOUR := Color8(56, 63, 75, 240)
const _DIM_COLOUR := Color8(0, 0, 0, 153)
const _LABEL_COLOUR := Color8(235, 237, 245)
const _HELP_COLOUR := Color8(158, 166, 184)
const _ACCENT_COLOUR := Color8(250, 194, 46)
const _ACCENT_HOVER_COLOUR := Color8(255, 217, 107)
const _ACCENT_TEXT_COLOUR := Color8(18, 20, 26)
const _BUTTON_COLOUR := Color8(56, 56, 56)
const _BUTTON_HOVER_COLOUR := Color8(87, 87, 87)
const _BUTTON_LINE_COLOUR := Color8(27, 28, 28)
const _FORM_LABEL_COLOUR := Color8(246, 247, 250)
const _FORM_HELP_COLOUR := Color8(205, 210, 220)
const _NEEDED_COLOUR := Color8(255, 221, 144)
const _PROBLEM_COLOUR := Color8(255, 173, 165)
const _INPUT_COLOUR := Color8(15, 15, 15)
const _INPUT_LINE_COLOUR := Color8(52, 53, 53)
const _INPUT_TEXT_COLOUR := Color8(215, 215, 215)
const _RATING_COLOUR := Color8(19, 19, 22)
const _RATING_CHOSEN_COLOUR := Color8(51, 133, 245)
# The session timer's type size for Small, Medium (the form title's) and Large, and how far it
# keeps from the screen's edge.
const _TIMER_POINTS := [16.0, 22.0, 30.0]
const _TIMER_MARGIN := 20.0

## How long a play session lasts, in minutes, counted in real time from the moment the session
## timer starts (the player's answer to the question, or the game's [method start_session_timer]
## call with [member start_session_timer_automatically] off): a pause, the time scale and a scene
## change do not change it. 0 is no timer, and so is a value that is not a finite number.
@export var session_length_minutes: float = 0.0

## Starts the session timer at the player's answer to the question. Turn it off to start it from
## the game instead, with [method start_session_timer]: nothing counts until that call.
@export var start_session_timer_automatically: bool = true

## Shows the player the time left of the session, from the moment it starts counting until time up.
@export var show_session_timer: bool = true

## Where the session timer sits: a corner, or the middle of the screen's top or bottom edge.
@export var session_timer_position: SessionTimerPosition = SessionTimerPosition.TOP_CENTER

## How large the session timer's digits are; Medium is the size of the form's title.
@export var session_timer_size: SessionTimerSize = SessionTimerSize.MEDIUM

## How solid the session timer is drawn, from 0.2 (faint) to 1 (solid).
@export_range(0.2, 1.0, 0.05) var session_timer_opacity: float = 1.0

## A key the player presses to hide and show the session timer for the rest of the launch; none by default.
@export var session_timer_hide_key: Key = KEY_NONE

## Protokite's API, with no path.
@export var protokite_api_url: String = "https://api-protokite.qwacks.com"

## Ask the player whether to help the developers before a session starts. Turn it off only when
## the game asks its own question first: a session then starts without asking.
@export var ask_for_consent: bool = true

## Pause the game (the scene tree) while the feedback form is open. The session-ended screen
## pauses it whatever this says.
@export var pause_game_while_form_is_open: bool = false

## The language every panel starts in at each launch: English unless the game's developer picks
## Arabic, whatever the machine's language. The player can switch the form to the other one for
## the rest of the launch; nothing is saved. In Arabic the panels read right to left. What the
## studio wrote on Protokite (the form's title, its questions, their help and options) is drawn
## as written.
@export var language: Language = Language.ENGLISH

## The game's Flock settings, for its API key and game version id. Left empty, the file the SDK
## itself starts from (`res://flock_config.tres`) is read; a game that initializes Flock by hand
## sets this to the config it passes to `Flock.initialize()`, before that call.
@export var flock_config: FlockConfig

var state: State = State.WAITING
## The playtest session Protokite opened for this launch; empty when none is open.
var session_id: String = ""
## The published form as Protokite gives it; empty when the playtest has none.
var form: Dictionary = {}
## What the player has filled in, by question id: text for a text or an option, a whole number
## for a rating, true or false for a checkbox.
var answers: Dictionary = {}
## What is wrong with [member answers], by question id, since the last [method send_form]:
## each the name in [constant TEXTS] of what to tell the player.
var problems: Dictionary = {}
## Whether the pop-up saying what is collected is open over the question.
var whats_collected_open: bool = false
## Where filled-in forms wait until Protokite has taken them.
var kept_answers_folder: String = "user://playtest_feedback"

## Sends one request to Protokite and completes with [method read_answer]'s dictionary.
## Replaceable for a test.
var _request: Callable
## Real time in milliseconds. Replaceable for a test.
var _now_msec: Callable = func() -> int: return Time.get_ticks_msec()
## The platform's own device id; on the Web and iOS, which have none, one made up for this launch.
var _device_id: String = FlockAuthProvider.this_device_id()

var _started: bool = false
var _ends_at_msec: int = -1
## The game called [method start_session_timer] before the count could start.
var _timer_asked: bool = false
var _time_is_up: bool = false
var _ending: bool = false
var _end_again_at_msec: int = 0
var _refused_ends: int = 0
var _paused_for_form: bool = false
## The file holding this session's last send, while it may still be waiting.
var _kept_for_session: String = ""

var _layer: CanvasLayer
var _covering: bool = false
var _mouse_mode_before: Input.MouseMode = Input.MOUSE_MODE_VISIBLE
var _shown_at_msec: int = 0
var _unit: float = 1.0
var _problem_labels: Dictionary = {}
var _not_sent: Label
## The room across the card on screen, inside its padding.
var _card_room: float = 0.0
## The scrolled part of the card on screen, what it holds and the card: see [method _fit].
var _fitting: Array = []
## The machine's own sans-serif in two weights: no font ships with the sample.
var _regular := SystemFont.new()
var _bold := SystemFont.new()
var _language_switch: Button
## The time left, over the game; made when it first shows.
var _timer_label: Label
var _timer_hidden_by_key: bool = false
## The place, size, opacity and screen the timer was last laid out for.
var _timer_look: Array = []

## The one that runs for this launch.
static var _running: Node


func _init() -> void:
	# The timer and these screens go on while the game is paused.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_request = _request_over_http
	for font: SystemFont in [_regular, _bold]:
		font.font_names = PackedStringArray(["Roboto", "Arial", "Helvetica", "sans-serif"])
	_bold.font_weight = 700
	if _device_id.is_empty():
		_device_id = "godot-%08x%08x" % [randi(), randi()]


func _ready() -> void:
	if is_instance_valid(_running) and _running != self:
		queue_free()
		return
	_running = self
	if get_parent() != get_tree().root:
		reparent.call_deferred(get_tree().root)
	_show()
	Flock.events.when_initialized(start)


func _process(_delta: float) -> void:
	tick()
	_show_timer()
	_fit()
	if _covering:
		# A game that captures the cursor again would leave these screens with nothing to click.
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if state == State.ENDED:
		get_tree().paused = true


## The session timer's key: heard, never taken, so the game gets the key too.
func _unhandled_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if (key != null and key.pressed and not key.echo and session_timer_hide_key != KEY_NONE
			and key.keycode == session_timer_hide_key and show_session_timer and _ends_at_msec >= 0
			and not _time_is_up):
		_timer_hidden_by_key = not _timer_hidden_by_key


# ── The playtest ─────────────────────────────────────────────────────────────

## Loads the game's playtest from Protokite, then asks the question, or starts the session at
## once with [member ask_for_consent] off. Called by itself once Flock has started.
func start() -> void:
	if _started:
		return
	_started = true
	var settings := _settings()
	if settings == null or settings.api_key.is_empty():
		_turn_off("there is no Flock API key. Fix: save the game's settings as res://flock_config.tres "
			+ "(Project > Tools > Flock > Open Flock setup), or set this node's flock_config.")
		return
	_send_kept_answers()
	var loaded: Dictionary = await _request.call(
		HTTPClient.METHOD_GET, "/playtest-config", null, settings.game_version_id)
	if loaded["status"] != 200 or not (loaded["result"] is Dictionary):
		_turn_off(("Protokite did not give this game's playtest (%s). Fix: check the network and "
			+ "protokite_api_url, that the API key is this game's, and that a playtest on Protokite is "
			+ "linked to the game version in FlockConfig.game_version_id.") % [_describe(loaded)])
		return
	var published: Variant = loaded["result"].get("form")
	form = published if published is Dictionary else {}
	if ask_for_consent:
		state = State.ASKING
		_show()
	else:
		await _begin_play(true)


## The player's answer to the question. The session timer starts here, whatever the answer, unless
## [member start_session_timer_automatically] is off; a playtest session starts only on yes.
func answer_consent(yes: bool) -> void:
	if state == State.ASKING and not whats_collected_open:
		await _begin_play(yes)


## Opens the pop-up saying what is collected, over the question. No answer is taken while it
## is open.
func open_whats_collected() -> void:
	if state == State.ASKING and not whats_collected_open:
		whats_collected_open = true
		_show()


## Closes the pop-up and goes back to the question.
func close_whats_collected() -> void:
	if whats_collected_open:
		whats_collected_open = false
		_show()


## One of the sample's own texts, in [member language].
func text(key: String) -> String:
	return TEXTS[key][language]


## Opens the feedback form. False when it cannot open: no playtest is loaded, it has no published
## form, the question is still open, or the session has ended.
func open_form() -> bool:
	if state != State.PLAYING or _fields().is_empty():
		return false
	state = State.FORM
	problems = {}
	if pause_game_while_form_is_open and is_inside_tree() and not get_tree().paused:
		get_tree().paused = true
		_paused_for_form = true
	_show()
	return true


## Sends [member answers] and closes the form. False, with [member problems] filled in and the
## form left open, when Protokite would refuse them. Answers it would take are written to disk
## first and stay there until Protokite has them, so true does not wait for the network.
##
## Protokite keeps one response for a session, and a later send replaces it. So in a session the
## form opens again holding what was sent, for the player to add to, and an earlier send still
## waiting on disk gives way to the new one. With no session every send is a response of its own.
func send_form() -> bool:
	if state != State.FORM:
		return false
	problems = find_problems(_fields(), answers)
	if is_inside_tree():
		_show_problems()
	if not problems.is_empty():
		return false
	var body := {"device_id": _device_id, "answers": answers_to_send(_fields(), answers)}
	# Left out when empty: Protokite stores an empty session_id as a session rather than as none.
	if not session_id.is_empty():
		body["session_id"] = session_id
	var saved := {"game_version_id": _settings().game_version_id, "body": body}
	var path := _keep(saved)
	if session_id.is_empty():
		answers = {}
	else:
		if FileAccess.file_exists(_kept_for_session):
			DirAccess.remove_absolute(_kept_for_session)
		_kept_for_session = path
	close_form()
	_send_kept(saved, path)
	return true


## Closes the form. Once the session's time is up this ends the session and shows the
## session-ended screen; before that the game goes on.
func close_form() -> void:
	if state != State.FORM:
		return
	state = State.PLAYING
	if _paused_for_form:
		_paused_for_form = false
		get_tree().paused = false
	if _time_is_up:
		_end()
	else:
		_show()


## Starts the session timer: now if the question has been answered, otherwise as soon as it is.
## For a game with [member start_session_timer_automatically] off, at the moment its own play
## starts. False, with a warning saying why, when [member session_length_minutes] is not above 0,
## the timer already started or ran out, or the session ended. True means the call is taken: the
## timer starts once allowed, and never in a launch whose playtest is turned off.
func start_session_timer() -> bool:
	var why := ""
	if not _has_session_length():
		why = ("session_length_minutes is not a number above 0. Fix: set it to the session's length in "
			+ "minutes.")
	elif state == State.ENDED:
		why = "the session already ended this launch. Fix: none needed; the next launch starts a new session."
	elif _time_is_up:
		why = ("the session's time already ran out. Fix: none needed; closing the feedback form ends the "
			+ "session.")
	elif _ends_at_msec >= 0:
		why = ("it already started. Fix: call start_session_timer() once a launch, with "
			+ "start_session_timer_automatically off for the game to choose the moment.")
	if not why.is_empty():
		push_warning("Playtest feedback: the session timer did not start, because " + why)
		return false
	_timer_asked = true
	if state == State.PLAYING or state == State.FORM:
		_start_counting()
	return true


## Moves the session timer on. Called every frame; a test calls it with its own clock.
func tick() -> void:
	var now: int = _now_msec.call()
	if state == State.ENDED:
		if not session_id.is_empty() and not _ending and now >= _end_again_at_msec:
			_post_end()
		return
	if _ends_at_msec < 0 or _time_is_up or now < _ends_at_msec:
		return
	_time_is_up = true
	# A form the player already has open stays open: closing it ends the session.
	if state == State.PLAYING and not open_form():
		_end()


## The time left as minutes and seconds, M:SS, rounded up to the whole second (five minutes
## start at 5:00), with minutes past 59 as they are (75:00).
static func _clock(msec_left: int) -> String:
	var seconds := ceili(maxi(msec_left, 0) / 1000.0)
	return "%d:%02d" % [floori(seconds / 60.0), seconds % 60]


func _begin_play(with_session: bool) -> void:
	state = State.PLAYING
	if start_session_timer_automatically or _timer_asked:
		_start_counting()
	_show()
	if not with_session:
		return
	var body := {"device_id": _device_id, "platform": OS.get_name()}
	if Flock.analytics != null and Flock.analytics.has_session():
		body["flock_session_id"] = Flock.analytics.current_session_id()
	var started: Dictionary = await _request.call(
		HTTPClient.METHOD_POST, "/playtest-session", body, _settings().game_version_id)
	if started["status"] == 200 and started["result"] is Dictionary:
		session_id = str(started["result"].get("session_id", ""))
	else:
		push_warning(("Playtest feedback: Protokite started no playtest session (%s), so this launch has "
			+ "none. The feedback form is still sent.") % [_describe(started)])


# Not "<= 0.0" alone: NAN fails every comparison, and INF would overflow the end time and never come.
func _has_session_length() -> bool:
	return is_finite(session_length_minutes) and session_length_minutes > 0.0


func _start_counting() -> void:
	if _has_session_length():
		_ends_at_msec = _now_msec.call() + int(session_length_minutes * 60000.0)


func _end() -> void:
	state = State.ENDED
	if is_inside_tree():
		get_tree().paused = true
	_show()
	_post_end()


func _post_end() -> void:
	if session_id.is_empty():
		return
	_ending = true
	var ended: Dictionary = await _request.call(
		HTTPClient.METHOD_POST, "/playtest-session/%s/end" % [session_id], null, _settings().game_version_id)
	_ending = false
	# Made again after no answer and after one that may pass: Protokite says 401 whenever Flock does
	# not vouch for the key, a Flock outage included.
	if ended["status"] == 401:
		_refused_ends += 1
	if _refused_ends >= MOST_REFUSED_ENDS:
		session_id = ""
		push_warning(("Playtest feedback: Protokite was not told this session ended (%s). Check "
			+ "FlockConfig.api_key is the key of the game this playtest belongs to.") % [_describe(ended)])
	elif ended["status"] in [0, 401, 408, 429] or ended["status"] >= 500:
		_end_again_at_msec = _now_msec.call() + END_AGAIN_AFTER_MSEC
	else:
		session_id = ""


func _turn_off(why: String) -> void:
	state = State.OFF
	push_warning("Playtest feedback: no question, form or session this launch, because " + why)


func _settings() -> FlockConfig:
	if flock_config == null and ResourceLoader.exists(Flock.CONFIG_PATH):
		flock_config = load(Flock.CONFIG_PATH) as FlockConfig
	return flock_config


func _fields() -> Array:
	var fields: Variant = form.get("fields")
	return fields if fields is Array else []


# ── Answers, by Protokite's rules ────────────────────────────────────────────

## What Protokite would refuse [param given] over, by question id, each as the name in
## [constant TEXTS] of what to tell the player; empty when it would take them. A checkbox is
## answered ticked or not, so it is never a problem.
static func find_problems(fields: Array, given: Dictionary) -> Dictionary:
	var found := {}
	for field: Dictionary in fields:
		var id: String = field["id"]
		var kind: String = field.get("type", "")
		var value: Variant = given.get(id)
		if kind == "checkbox":
			continue
		if _is_empty(value):
			if field.get("required", true):
				found[id] = "problem_needed"
		elif kind == "rating":
			if not (value is int and value >= 1 and value <= 5):
				found[id] = "problem_rating"
		elif kind == "select":
			if not field.get("options", []).has(_trim(value)):
				found[id] = "problem_option"
	return found


## [param given] as Protokite keeps answers: a rating as a number, a checkbox as true or false,
## anything else as trimmed text. An empty answer and an answer to a question the form does not
## ask are left out.
static func answers_to_send(fields: Array, given: Dictionary) -> Dictionary:
	var cleaned := {}
	for field: Dictionary in fields:
		var id: String = field["id"]
		var value: Variant = given.get(id)
		match field.get("type", ""):
			"checkbox":
				cleaned[id] = value is bool and value
			"rating":
				if value is int:
					cleaned[id] = value
			_:
				if not _is_empty(value):
					cleaned[id] = _trim(value)
	return cleaned


static func _is_empty(value: Variant) -> bool:
	return value == null or (value is String and _trim(value).is_empty())


static func _trim(value: Variant) -> String:
	return str(value).lstrip(_BLANKS).rstrip(_BLANKS)


# ── Answers kept on disk ─────────────────────────────────────────────────────

## The filled-in forms waiting on disk, oldest first.
func kept_answers() -> PackedStringArray:
	var waiting := PackedStringArray()
	if DirAccess.dir_exists_absolute(kept_answers_folder):
		for file_name in DirAccess.get_files_at(kept_answers_folder):
			if file_name.ends_with(".json"):
				waiting.append(kept_answers_folder.path_join(file_name))
	waiting.sort()
	return waiting


## Writes one filled-in form down, with the game version it belongs to and never the API key.
## Its path, or empty when it could not be written.
func _keep(saved: Dictionary) -> String:
	DirAccess.make_dir_recursive_absolute(kept_answers_folder)
	var path := kept_answers_folder.path_join(
		"%d-%08x.json" % [int(Time.get_unix_time_from_system() * 1000.0), randi()])
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_warning("Playtest feedback: the answers could not be kept at %s, so they are sent once only." % [path])
		return ""
	file.store_string(JSON.stringify(saved))
	file.close()
	return path


## Sends one kept form and removes its file once Protokite took it or refused it for good (404,
## 422); after any other answer, or none, the file stays for the next launch. Completes with the
## HTTP status, 0 when Protokite did not answer.
func _send_kept(saved: Dictionary, path: String) -> int:
	var sent: Dictionary = await _request.call(
		HTTPClient.METHOD_POST, "/feedback-form", saved["body"], str(saved.get("game_version_id", "")))
	var status: int = sent["status"]
	if status == 404 or status == 422:
		push_warning(("Playtest feedback: Protokite refused a feedback form (%s), so it is not kept. Fix: "
			+ "check the playtest still has a published form with the questions the game loaded.")
			% [_describe(sent)])
	elif status < 200 or status >= 300:
		return status
	elif not (sent["result"] is Dictionary):
		# A 2xx that is not Protokite's own answer (a Wi-Fi sign-in page, another server behind
		# protokite_api_url) took nothing.
		return 0
	if not path.is_empty():
		DirAccess.remove_absolute(path)
	return status


func _send_kept_answers() -> void:
	for path in kept_answers():
		var json := JSON.new()
		var saved: Variant = json.data if json.parse(FileAccess.get_file_as_string(path)) == OK else null
		if not (saved is Dictionary and saved.get("body") is Dictionary):
			DirAccess.remove_absolute(path)
		elif await _send_kept(saved, path) == 0:
			# No answer at all: the ones behind would wait for the same timeout, so they wait for
			# the next launch. A form the server answered for stays or goes on its own.
			return


# ── Requests ─────────────────────────────────────────────────────────────────

## The headers Protokite knows the game by. With no game version id it takes the game's newest
## playtest.
static func request_headers(api_key: String, game_version_id: String) -> PackedStringArray:
	var headers := PackedStringArray(["X-Flock-API-Key: " + api_key, "Content-Type: application/json"])
	if not game_version_id.is_empty():
		headers.append("X-Game-Version-ID: " + game_version_id)
	return headers


## One answer from Protokite: its HTTP status (0 when none came back), the "result" of its
## envelope (null when it has none) and its text, for a warning.
static func read_answer(status: int, text: String) -> Dictionary:
	var json := JSON.new()
	var parsed: Variant = json.data if json.parse(text) == OK else null
	return {"status": status, "result": parsed.get("result") if parsed is Dictionary else null, "text": text}


func _request_over_http(method: int, path: String, body: Variant, game_version_id: String) -> Dictionary:
	var answer := read_answer(0, "")
	if not is_inside_tree():
		return answer
	var http := HTTPRequest.new()
	http.timeout = 15.0
	http.process_mode = Node.PROCESS_MODE_ALWAYS
	# Under the root, not under this node: Godot drops a request without a word when its node
	# leaves the tree, as this node does once to move under the root.
	get_tree().root.add_child(http)
	var started := http.request(protokite_api_url.trim_suffix("/") + "/game/sdk" + path,
		request_headers(_settings().api_key, game_version_id), method,
		"" if body == null else JSON.stringify(body))
	if started == OK:
		var completed: Array = await http.request_completed
		if completed[0] == HTTPRequest.RESULT_SUCCESS:
			answer = read_answer(completed[1], completed[3].get_string_from_utf8())
	http.queue_free()
	return answer


static func _describe(answer: Dictionary) -> String:
	if answer["status"] == 0:
		return "no answer"
	return "HTTP %d: %s" % [answer["status"], str(answer["text"]).left(200)]


# ── What the player sees ─────────────────────────────────────────────────────
#
# Flock's one playtest look, so a studio's players meet the same panels in any game. Sizes are
# design units, one pixel on a screen 1080 high and scaled with the screen's height; type sizes
# are points, four thirds of a unit.

## Draws the screen for [member state] over the game, or takes it away.
func _show() -> void:
	if not is_inside_tree():
		return
	if _layer != null:
		_layer.queue_free()
		_layer = null
	_fitting = []
	var covers := state in [State.ASKING, State.FORM, State.ENDED]
	if covers and not _covering:
		_mouse_mode_before = Input.mouse_mode
	elif _covering and not covers:
		Input.mouse_mode = _mouse_mode_before
	_covering = covers
	if not covers:
		return
	_shown_at_msec = Time.get_ticks_msec()
	_unit = _screen_unit()
	_layer = CanvasLayer.new()
	_layer.layer = 128
	add_child(_layer)
	# The whole screen, so no click reaches the game beside a panel.
	var screen := Control.new()
	screen.set_anchors_preset(Control.PRESET_FULL_RECT)
	# The developer's pick, whatever the machine's own language is.
	screen.layout_direction = (Control.LAYOUT_DIRECTION_RTL if language == Language.ARABIC
		else Control.LAYOUT_DIRECTION_LTR)
	screen.theme = _theme()
	# The approved words and the studio's, as written: never the game's own translation of them.
	screen.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_layer.add_child(screen)
	match state:
		State.ASKING:
			_draw_question(_card(screen, _CARD_WIDTH, _CARD_COLOUR))
			if whats_collected_open:
				# Opaque, so the question's words do not show through it.
				_draw_whats_collected(_card(_dim(screen), _POP_UP_WIDTH, Color(_CARD_COLOUR, 1.0)))
		State.FORM:
			_draw_form(_card(screen, _CARD_WIDTH, _FORM_COLOUR))
		State.ENDED:
			var card := _card(_dim(screen), _CARD_WIDTH, _CARD_COLOUR)
			_text(card, text("ended_heading"), 22, _LABEL_COLOUR, true)
			_gap(card, 8)
			_text(card, text("ended_text"), 11, _HELP_COLOUR)


func _draw_question(card: VBoxContainer) -> void:
	if _image(card, "qwacks_logo.png", 48, Control.SIZE_SHRINK_CENTER):
		_gap(card, 12)
	var heading := _text(card, text("question_heading"), 22, _LABEL_COLOUR, true)
	# On one line, as the look has it, when a size up to a tenth smaller does it.
	var width := _bold.get_string_size(heading.text, HORIZONTAL_ALIGNMENT_LEFT, -1, _px(22)).x
	if width > _card_room and width * 0.9 <= _card_room:
		heading.add_theme_font_size_override("font_size", int(_px(22) * _card_room / width))
	_gap(card, 8)
	_text(card, text("question_introduction"), 11, _HELP_COLOUR)
	_gap(card, 4)
	var link := LinkButton.new()
	link.text = text("collected_link")
	link.underline = LinkButton.UNDERLINE_MODE_ALWAYS
	link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	link.add_theme_font_size_override("font_size", _px(11))
	for colour: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		link.add_theme_color_override(colour, _ACCENT_COLOUR)
	link.pressed.connect(open_whats_collected)
	card.add_child(link)
	_gap(card, 20)
	var yes := _button(card, text("answer_yes"), answer_consent.bind(true))
	_dress(yes, _ACCENT_COLOUR, _ACCENT_HOVER_COLOUR, _ACCENT_COLOUR, _ACCENT_TEXT_COLOUR, _bold, 13, Vector2(14, 12))
	_gap(card, 10)
	_button(card, text("answer_not_now"), answer_consent.bind(false))
	_gap(card, 10)
	if not whats_collected_open:
		yes.grab_focus()


func _draw_whats_collected(card: VBoxContainer) -> void:
	_text(card, text("collected_heading"), 20, _LABEL_COLOUR, true)
	_gap(card, 14)
	var parts := _scrolled(card)
	for part: Array in COLLECTED:
		_text(parts, text(part[0]), 12, _LABEL_COLOUR, true)
		_gap(parts, 2)
		_text(parts, text(part[1]), 10, _HELP_COLOUR)
		_gap(parts, 10)
	_gap(card, 6)
	# Not held back for the first half second: nothing of the game's is under this one.
	var back := _button(card, text("back"), Callable())
	back.pressed.connect(close_whats_collected)
	back.grab_focus()


func _draw_form(card: VBoxContainer) -> void:
	var heading := HBoxContainer.new()
	heading.add_theme_constant_override("separation", int(_u(12)))
	card.add_child(heading)
	_image(heading, "feedback_form_icon.png", 32, Control.SIZE_SHRINK_BEGIN)
	var title: Variant = form.get("title")
	_text(heading, title if title is String and not _trim(title).is_empty() else text("form_title"), 22,
		_FORM_LABEL_COLOUR, true).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_language_switch = _button(heading, text("language_switch"), _switch_language)
	_dress(_language_switch, _BUTTON_COLOUR, _BUTTON_HOVER_COLOUR, _BUTTON_COLOUR, _INPUT_TEXT_COLOUR, _regular, 10,
		Vector2(12, 4), _BUTTON_LINE_COLOUR)
	_language_switch.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_language_switch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var description: Variant = form.get("description")
	if description is String and not _trim(description).is_empty():
		_gap(card, 6)
		_text(card, description, 11, _FORM_HELP_COLOUR)
	_gap(card, 20)
	var questions := _scrolled(card)
	_problem_labels = {}
	for field: Dictionary in _fields():
		var id: String = field["id"]
		_question_label(questions, str(field.get("label", id)), field.get("required", true))
		var help: Variant = field.get("help_text")
		if help is String and not _trim(help).is_empty():
			_gap(questions, 3)
			_text(questions, help, 10, _FORM_HELP_COLOUR)
		_gap(questions, 8)
		questions.add_child(_answer_control(field))
		_problem_labels[id] = _text(questions, "", 10, _PROBLEM_COLOUR)
		_problem_labels[id].visible = false
		_gap(questions, 18)
	_not_sent = _text(card, text("not_sent"), 10, _PROBLEM_COLOUR)
	_not_sent.visible = false
	_gap(card, 16)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", int(_u(10)))
	card.add_child(buttons)
	_image(buttons, "powered_by_qwacks.png", 22, Control.SIZE_SHRINK_BEGIN)
	var room := Control.new()
	room.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	buttons.add_child(room)
	for small: Button in [_button(buttons, text("close"), close_form), _button(buttons, text("send"), send_form)]:
		_dress(small, _BUTTON_COLOUR, _BUTTON_HOVER_COLOUR, _BUTTON_COLOUR, _INPUT_TEXT_COLOUR, _regular, 10,
			Vector2(12, 4), _BUTTON_LINE_COLOUR)
		small.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_show_problems()


## Redraws the form in the other language, with what the player has filled in. The choice holds
## for the rest of the launch and is not saved.
func _switch_language() -> void:
	language = Language.ARABIC if language == Language.ENGLISH else Language.ENGLISH
	_show()
	_language_switch.grab_focus()


## Writes each of [member problems] against its question, and the note under the questions.
func _show_problems() -> void:
	for id: String in _problem_labels:
		_problem_labels[id].text = text(problems[id]) if problems.has(id) else ""
		_problem_labels[id].visible = problems.has(id)
	_not_sent.visible = not problems.is_empty()


## A question's own words, as the studio wrote them, with the mark of a needed answer after them.
func _question_label(parent: Node, label: String, needed: bool) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(_u(4)))
	parent.add_child(row)
	var words := _text(row, label, 13, _FORM_LABEL_COLOUR, true)
	# As wide as its words, up to the row less the mark and the scroll bar: past that it wraps.
	words.custom_minimum_size.x = minf(_bold.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, _px(13)).x + 1.0,
		_card_room - _u(32))
	if needed:
		_text(row, "*", 13, _NEEDED_COLOUR, true).autowrap_mode = TextServer.AUTOWRAP_OFF


## The control answering one question, showing what [member answers] already holds for it.
func _answer_control(field: Dictionary) -> Control:
	var id: String = field["id"]
	match field.get("type", ""):
		"rating":
			# Pressing the chosen score again takes the answer back.
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", int(_u(6)))
			var group := ButtonGroup.new()
			group.allow_unpress = true
			for score: int in [1, 2, 3, 4, 5]:
				var choice := Button.new()
				choice.text = str(score)
				choice.custom_minimum_size.x = _u(44)
				choice.toggle_mode = true
				choice.button_group = group
				choice.button_pressed = answers.get(id) is int and answers[id] == score
				_dress(choice, _RATING_COLOUR, _BUTTON_COLOUR, _RATING_CHOSEN_COLOUR, Color.WHITE, _regular, 10,
					Vector2(4, 4))
				choice.toggled.connect(func(chosen: bool) -> void:
					if chosen:
						answers[id] = score
					elif answers.get(id) is int and answers[id] == score:
						answers.erase(id))
				row.add_child(choice)
			return row
		"select":
			# The first line is no answer, so an optional question can be left unanswered again.
			var list := OptionButton.new()
			list.fit_to_longest_item = false
			list.add_item(text("choose_one"))
			for option: Variant in field.get("options", []):
				list.add_item(str(option))
				if answers.get(id) is String and answers[id] == str(option):
					list.select(list.item_count - 1)
			_dress(list, _INPUT_COLOUR, _INPUT_COLOUR, _INPUT_COLOUR, _INPUT_TEXT_COLOUR, _regular, 11,
				Vector2(8, 4), _INPUT_LINE_COLOUR)
			list.item_selected.connect(func(index: int) -> void:
				if index == 0:
					answers.erase(id)
				else:
					answers[id] = list.get_item_text(index))
			return list
		"checkbox":
			var box := CheckBox.new()
			box.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
			box.button_pressed = answers.get(id) is bool and answers[id]
			box.toggled.connect(func(ticked: bool) -> void: answers[id] = ticked)
			return box
		"textarea":
			var lines := TextEdit.new()
			lines.text = str(answers.get(id, ""))
			lines.custom_minimum_size.y = _u(96)
			lines.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
			lines.text_changed.connect(func() -> void: answers[id] = lines.text)
			return lines
	# Text, and any kind this sample does not know, which Protokite reads as text.
	var line := LineEdit.new()
	line.text = str(answers.get(id, ""))
	line.text_changed.connect(func(typed: String) -> void: answers[id] = typed)
	return line


## Shows the time left over the game while the count runs, the form opened by the game
## included, and hides it otherwise. Every frame.
func _show_timer() -> void:
	var showing := (show_session_timer and not _timer_hidden_by_key and _ends_at_msec >= 0 and not _time_is_up
		and state in [State.PLAYING, State.FORM] and is_inside_tree())
	if _timer_label == null:
		if not showing:
			return
		var layer := CanvasLayer.new()
		# Under the panels, so the form covers it where they meet. A Label takes no click and no focus.
		layer.layer = 127
		add_child(layer)
		_timer_label = Label.new()
		_timer_label.name = "SessionTimer"
		# The place the developer picked, whatever the language.
		_timer_label.layout_direction = Control.LAYOUT_DIRECTION_LTR
		_timer_label.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
		_timer_label.add_theme_font_override("font", _bold)
		_timer_label.add_theme_color_override("font_color", _LABEL_COLOUR)
		_timer_label.add_theme_color_override("font_outline_color", Color(_CARD_COLOUR, 1.0))
		layer.add_child(_timer_label)
	_timer_label.visible = showing
	if not showing:
		return
	_timer_label.text = _clock(_ends_at_msec - _now_msec.call())
	var look := [session_timer_position, session_timer_size, session_timer_opacity, _screen_unit()]
	if look == _timer_look:
		return
	_timer_look = look
	_unit = look[3]
	# Across the screen inside the margin, at its top or bottom edge, as tall as the digits.
	var top := session_timer_position <= SessionTimerPosition.TOP_RIGHT
	var margin := _u(_TIMER_MARGIN)
	_timer_label.set_anchors_preset(Control.PRESET_TOP_WIDE if top else Control.PRESET_BOTTOM_WIDE)
	_timer_label.grow_vertical = Control.GROW_DIRECTION_END if top else Control.GROW_DIRECTION_BEGIN
	_timer_label.offset_left = margin
	_timer_label.offset_right = -margin
	_timer_label.offset_top = margin if top else -margin
	_timer_label.offset_bottom = _timer_label.offset_top
	_timer_label.horizontal_alignment = [HORIZONTAL_ALIGNMENT_LEFT, HORIZONTAL_ALIGNMENT_CENTER,
		HORIZONTAL_ALIGNMENT_RIGHT][session_timer_position % 3]
	_timer_label.add_theme_font_size_override("font_size", _px(_TIMER_POINTS[session_timer_size]))
	_timer_label.add_theme_constant_override("outline_size", maxi(1, roundi(_u(4))))
	_timer_label.modulate = Color(1, 1, 1, session_timer_opacity)


## A card in the middle of [param parent]; what it holds goes in the column this answers.
func _card(parent: Control, width: float, colour: Color) -> VBoxContainer:
	var middle := CenterContainer.new()
	middle.set_anchors_preset(Control.PRESET_FULL_RECT)
	parent.add_child(middle)
	var card := PanelContainer.new()
	var padding := Vector2(_CARD_PADDING, _CARD_PADDING)
	card.add_theme_stylebox_override("panel", _box(colour, padding, Color.TRANSPARENT, 0))
	middle.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	_card_room = (minf(_u(width), get_viewport().get_visible_rect().size.x - _u(40))
		- 2.0 * _u(_CARD_PADDING))
	column.custom_minimum_size.x = _card_room
	card.add_child(column)
	return column


## A shade over everything drawn so far, with the game showing through it.
func _dim(parent: Control) -> Control:
	var shade := ColorRect.new()
	shade.color = _DIM_COLOUR
	shade.set_anchors_preset(Control.PRESET_FULL_RECT)
	parent.add_child(shade)
	return shade


## The part of a card that scrolls when the screen has no room for all of it. [method _fit]
## gives it its height.
func _scrolled(card: VBoxContainer) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	card.add_child(scroll)
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_theme_constant_override("separation", 0)
	scroll.add_child(column)
	_fitting = [scroll, column, card.get_parent()]
	return column


## Keeps the scrolled part of the card on screen as tall as what it holds, up to the room the
## screen has. Every frame, since what it holds wraps, and grows when a problem shows.
func _fit() -> void:
	if _fitting.is_empty() or not is_instance_valid(_fitting[0]):
		return
	var scroll: ScrollContainer = _fitting[0]
	var card: Control = _fitting[2]
	var screen_height := get_viewport().get_visible_rect().size.y
	var room := minf(_u(720), screen_height - _u(40)) - (card.size.y - scroll.size.y)
	scroll.custom_minimum_size.y = minf(_fitting[1].size.y, maxf(room, 0.0))


func _text(parent: Node, words: String, points: float, colour: Color, bold: bool = false) -> Label:
	var label := Label.new()
	label.text = words
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_override("font", _bold if bold else _regular)
	label.add_theme_font_size_override("font_size", _px(points))
	label.add_theme_color_override("font_color", colour)
	parent.add_child(label)
	return label


func _gap(parent: Node, units: float) -> void:
	var gap := Control.new()
	gap.custom_minimum_size.y = _u(units)
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(gap)


## Draws one of the marks kept beside this script, [param height] units tall. False, drawing
## nothing, when the file is not in the project.
func _image(parent: Node, file: String, height: float, across: Control.SizeFlags) -> bool:
	var path: String = get_script().resource_path.get_base_dir().path_join(file)
	if not ResourceLoader.exists(path):
		return false
	var mark := TextureRect.new()
	mark.texture = load(path)
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	mark.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	mark.custom_minimum_size = Vector2(height * mark.texture.get_width() / mark.texture.get_height(), height) * _unit
	mark.size_flags_horizontal = across
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(mark)
	return true


## A wide button in the plain look; [method _dress] gives another look.
func _button(parent: Node, label: String, pressed: Callable) -> Button:
	var button := Button.new()
	button.text = label
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_dress(button, _BUTTON_COLOUR, _BUTTON_HOVER_COLOUR, _BUTTON_COLOUR, Color.WHITE, _bold, 13, Vector2(14, 12))
	# A press in the first half second was meant for the game, not for this screen.
	if pressed.is_valid():
		button.pressed.connect(func() -> void:
			if Time.get_ticks_msec() - _shown_at_msec >= 500:
				pressed.call())
	parent.add_child(button)
	return button


## Gives a button its fill (plain, under the pointer, and chosen), its text and its padding.
func _dress(button: Button, fill: Color, hover: Color, chosen: Color, ink: Color, font: Font, points: float,
		padding: Vector2, line: Color = Color.TRANSPARENT) -> void:
	# The second name of each is the one a list (an OptionButton) draws when it reads right to left.
	for normal: String in ["normal", "normal_mirrored"]:
		button.add_theme_stylebox_override(normal, _box(fill, padding, line))
	for hovered: String in ["hover", "hover_mirrored"]:
		button.add_theme_stylebox_override(hovered, _box(hover, padding, line))
	for pressed: String in ["pressed", "hover_pressed", "pressed_mirrored", "hover_pressed_mirrored"]:
		button.add_theme_stylebox_override(pressed, _box(chosen, padding, line))
	button.add_theme_stylebox_override("focus", _box(Color.TRANSPARENT, padding, _LABEL_COLOUR))
	for colour: String in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color",
			"font_focus_color"]:
		button.add_theme_color_override(colour, ink)
	button.add_theme_font_override("font", font)
	button.add_theme_font_size_override("font_size", _px(points))


## The type and the boxes to type in, for everything on the screen.
func _theme() -> Theme:
	var look := Theme.new()
	look.default_font = _regular
	look.default_font_size = _px(11)
	for kind: String in ["LineEdit", "TextEdit"]:
		look.set_stylebox("normal", kind, _box(_INPUT_COLOUR, Vector2(8, 5), _INPUT_LINE_COLOUR))
		look.set_stylebox("focus", kind, _box(Color.TRANSPARENT, Vector2(8, 5), _LABEL_COLOUR))
		look.set_color("font_color", kind, _INPUT_TEXT_COLOUR)
	return look


func _box(fill: Color, padding: Vector2, line: Color, corner: float = 4.0) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = fill
	box.draw_center = fill.a > 0.0
	box.set_corner_radius_all(int(_u(corner)))
	if line.a > 0.0:
		box.border_color = line
		box.set_border_width_all(maxi(1, int(_u(1))))
	box.content_margin_left = _u(padding.x)
	box.content_margin_right = _u(padding.x)
	box.content_margin_top = _u(padding.y)
	box.content_margin_bottom = _u(padding.y)
	return box


## A design unit as pixels on this screen: one on a screen 1080 high, scaled with its height.
## 0.34 keeps a 320 by 180 pixel-art game's panels inside its screen.
func _screen_unit() -> float:
	return clampf(get_viewport().get_visible_rect().size.y / 1080.0, 0.34, 4.0)


## Design units, as pixels on this screen.
func _u(units: float) -> float:
	return units * _unit


## A type size in points, as pixels on this screen; never under 8, where letters stop
## being readable.
func _px(points: float) -> int:
	return maxi(8, roundi(points * 4.0 / 3.0 * _unit))
