extends RefCounted

## G2 — two copies of one game on one machine: a folder per launch, and a
## temporary file of its own for every write.
##
## [b]Launches here are real ones.[/b] A launch is a folder with its lock held
## open, exactly as the client makes it; a launch that "crashes" is one whose lock
## is let go without a word written, which is what the system does when a process
## dies. On this machine (Windows) that is the production path: the system refuses
## to rename a held lock. The heartbeat path every other system uses is driven
## here too, with the system's help switched off and a clock of the test's own —
## the only part of that path a single machine cannot measure is the system
## itself.
##
## Temporary files are asserted on the files: the stores would be their own
## witnesses.

const ROOT := "user://flock_test/launches"
const GAME := "game-a"
const OTHER_GAME := "game-b"
const T0 := 1_800_000_000

const AuthSuite := preload("res://tests/test_auth.gd")


func run(t) -> void:
	_launch_folder(t)
	_heartbeat(t)
	_taking_over(t)
	_earlier_build(t)
	_moving_when_taken(t)
	_temporary_files(t)
	await _downloads(t)
	await _client(t)
	_cleanup()


# ── One launch folder ────────────────────────────────────────────────────────

func _launch_folder(t) -> void:
	t.section("Launch folders (the lock the system holds)")
	_cleanup()
	var parent := _dir("folders")

	t.test("a running launch's folder is not taken over, even from inside its own process")
	var running := FlockLaunchFolder.create(parent)
	t.check(running != null and running.is_holding(), "a launch holds a folder of its own")
	t.check(FlockLaunchFolder.claim_ended(running.directory) == null,
		"a folder whose lock is held must not be taken over")
	running.release()
	var after_quit := FlockLaunchFolder.claim_ended(running.directory)
	t.check(after_quit != null, "the control: once it quits, it is taken over")
	t.check(FlockLaunchFolder.claim_ended(running.directory) == null,
		"and by one launch only: a second claimant finds it taken")
	after_quit.delete_everything()

	t.test("a launch that crashed is taken over at once")
	var crashed := FlockLaunchFolder.create(parent)
	var crashed_path := crashed.directory
	crashed = null  # the lock let go without a word, as the system does
	silence(crashed_path)
	var claimed := FlockLaunchFolder.claim_ended(crashed_path)
	t.check(claimed != null, "a lock nobody holds is a launch that has ended")
	t.check(claimed.delete_everything(), "and its folder is deleted")
	t.check(not DirAccess.dir_exists_absolute(crashed_path), "the folder is gone")

	t.test("a folder with no lock is never taken over")
	var bare := parent.path_join("20200101-000000-00000000")
	DirAccess.make_dir_recursive_absolute(bare)
	_write(bare.path_join("something.json"), "{}")
	t.check(FlockLaunchFolder.claim_ended(bare) == null, "no lock, no launch")

	t.test("a folder left without a lock is taken over once everything in it is two minutes old")
	var lockless := parent.path_join("20200101-000000-0000beef")
	_write(lockless.path_join("spooled_events.json"), "[]")
	var real_now := int(Time.get_unix_time_from_system())
	t.check(FlockLaunchFolder.claim_ended(lockless, true, func() -> int: return real_now) == null,
		"fresh: it may be a launch in the moment between making its folder and its lock")
	var adopted := FlockLaunchFolder.claim_ended(lockless, true,
		func() -> int: return real_now + FlockLaunchFolder.SILENT_FOR_SECONDS + 5)
	t.check(adopted != null, "old: nothing will ever lock it, so it is taken over")
	t.check(adopted != null and adopted.directory != lockless and adopted.directory.begins_with(lockless),
		"by renaming the folder itself, which only one claimant can do")
	t.check(not DirAccess.dir_exists_absolute(lockless), "the old name is gone")
	t.check(adopted != null and FileAccess.file_exists(adopted.directory.path_join("spooled_events.json")),
		"with what it held")
	adopted.delete_everything()

	t.test("a folder is named for the UTC time it was made, so the oldest sorts first")
	var older := FlockLaunchFolder.create(parent, true, func() -> int: return T0)
	var newer := FlockLaunchFolder.create(parent, true, func() -> int: return T0 + 3600)
	t.check(older.directory.get_file().begins_with("20270115-080000-"),
		"named %s" % [older.directory.get_file()])
	var listed := FlockLaunchFolder.list(parent)
	t.check(listed.find(older.directory) < listed.find(newer.directory), "older first")
	older.release()
	newer.release()

	t.test("a launch that cannot make its folder answers null and leaves nothing")
	var blocked := _dir("blocked_parent")
	_write(blocked, "a file where the folder should be")
	t.check(FlockLaunchFolder.create(blocked) == null, "no folder, no launch")

	if FlockLaunchFolder.system_holds_open_files():
		t.test("a folder holding a file another process has open is kept, and found again later")
		var busy := FlockLaunchFolder.create(parent)
		var busy_path := busy.directory
		var open_file := FileAccess.open(busy_path.path_join("held.json"), FileAccess.WRITE)
		busy.release()
		var busy_claim := FlockLaunchFolder.claim_ended(busy_path)
		t.check(not busy_claim.delete_everything(), "a file that cannot be deleted keeps the folder")
		t.check(DirAccess.dir_exists_absolute(busy_path), "the folder is still there")
		open_file.close()
		var later := FlockLaunchFolder.claim_ended(busy_path)
		t.check(later != null, "and a later launch finds it again, rather than nothing ever claiming it")
		t.check(later != null and later.delete_everything(), "and deletes it then")


# ── The heartbeat, where the system holds nothing ────────────────────────────

func _heartbeat(t) -> void:
	t.section("Launch folders (the heartbeat)")
	_cleanup()
	var parent := _dir("heartbeat")
	var now := [T0]
	var clock := func() -> int: return now[0]

	t.test("a lock refreshed lately is a running launch; one silent for two minutes has ended")
	var live := FlockLaunchFolder.create(parent, false, clock)
	now[0] = T0 + FlockLaunchFolder.SILENT_FOR_SECONDS - 1
	t.check(FlockLaunchFolder.claim_ended(live.directory, false, clock) == null,
		"a second short of silent is still running")
	now[0] = T0 + 100
	t.check(live.keep_alive(), "the running launch refreshes its lock")
	now[0] = T0 + 100 + FlockLaunchFolder.SILENT_FOR_SECONDS - 1
	t.check(FlockLaunchFolder.claim_ended(live.directory, false, clock) == null,
		"a refresh starts the two minutes again — without it this launch would be taken")
	now[0] = T0 + 100 + FlockLaunchFolder.SILENT_FOR_SECONDS
	var taken := FlockLaunchFolder.claim_ended(live.directory, false, clock)
	t.check(taken != null, "silent for two minutes: ended")

	t.test("of two launches claiming one ended launch, one wins")
	t.check(FlockLaunchFolder.claim_ended(live.directory, false, clock) == null,
		"the claimant's lock is fresh, so a second claimant finds the launch running")

	t.test("a launch whose folder was taken while it was silent finds out on its next refresh")
	t.check(not live.keep_alive(), "its lock is gone")
	t.check(not live.is_holding(), "and it no longer holds the folder")
	taken.delete_everything()

	t.test("a clean quit can be taken over at once, without waiting for silence")
	now[0] = T0
	var quitting := FlockLaunchFolder.create(parent, false, clock)
	quitting.release()
	t.check(FlockLaunchFolder.claim_ended(quitting.directory, false, clock) != null,
		"a lock reading 'ended' has ended")

	t.test("a lock written before the clock was set back has ended once it is two minutes off")
	now[0] = T0 + 10_000
	var from_the_future := FlockLaunchFolder.create(parent, false, clock)
	from_the_future.release()
	var future_path := from_the_future.directory
	var crashed_in_future := FlockLaunchFolder.claim_ended(future_path, false, clock)
	crashed_in_future._write_lock(str(T0 + 10_000))
	crashed_in_future._close_lock()
	now[0] = T0
	t.check(FlockLaunchFolder.claim_ended(future_path, false, clock) != null,
		"a time far ahead of the clock is not a launch still running — otherwise it waits for the clock to catch up")

	t.test("where only one copy can run, a launch that crashed is taken over at once")
	now[0] = T0
	var crashed_on_a_phone := FlockLaunchFolder.create(parent, false, clock)
	var phone_path := crashed_on_a_phone.directory
	crashed_on_a_phone = null
	now[0] = T0 + 5
	t.check(FlockLaunchFolder.claim_ended(phone_path, false, clock, false) == null,
		"the control: where two copies can run, five seconds of silence is still a running launch")
	var on_a_phone := FlockLaunchFolder.claim_ended(phone_path, false, clock, true)
	t.check(on_a_phone != null,
		"on Android or iOS nothing else can be running, so it is not left for two minutes")
	on_a_phone.delete_everything()
	var fresh_lockless := parent.path_join("20270115-080005-0ddba11a")
	_write(fresh_lockless.path_join("spooled_events.json"), "[]")
	var real_clock := func() -> int: return int(Time.get_unix_time_from_system())
	t.check(FlockLaunchFolder.claim_ended(fresh_lockless, false, real_clock, false) == null,
		"the control: a fresh folder with no lock waits where two copies can run")
	var adopted_on_a_phone := FlockLaunchFolder.claim_ended(fresh_lockless, false, real_clock, true)
	t.check(adopted_on_a_phone != null, "and is taken at once where only one can")
	adopted_on_a_phone.delete_everything()

	t.test("a lock that says nothing readable is judged by the file's own age")
	var unreadable := parent.path_join("20270101-000000-unreadab")
	DirAccess.make_dir_recursive_absolute(unreadable)
	_write(unreadable.path_join(FlockLaunchFolder.LOCK_FILE), "")
	var real_now := int(Time.get_unix_time_from_system())
	t.check(FlockLaunchFolder.claim_ended(unreadable, false, func() -> int: return real_now) == null,
		"made a moment ago and not yet written: a launch starting, not one that ended")
	t.check(FlockLaunchFolder.claim_ended(unreadable, false,
			func() -> int: return real_now + FlockLaunchFolder.SILENT_FOR_SECONDS + 5) != null,
		"the control: the same file two minutes later has ended")


# ── Taking ended launches over ───────────────────────────────────────────────

func _taking_over(t) -> void:
	t.section("FlockAnalyticsLaunches (taking ended launches over)")
	_cleanup()

	t.test("an ended launch's unsent events join the next launch's spool, and its folder goes")
	var cache := _cache("takeover")
	var first := _launch(cache)
	first["spool"].add(_event("recorded_by_the_first"))
	first["launches"].release()
	var second := _launch(cache)
	t.equal(second["spool"].count(), 1, "the event is the second launch's now")
	t.equal(second["launches"].ended_launch_count(), 1, "one ended launch taken over")
	t.equal(_folders(cache).size(), 1, "only the running launch's folder is left")
	second["launches"].release()

	t.test("a running launch's events stay where they are")
	cache = _cache("running")
	var running := _launch(cache)
	running["spool"].add(_event("still_running"))
	var beside := _launch(cache)
	t.equal(beside["spool"].count(), 0, "the copy beside it takes none of them")
	t.equal(_folders(cache).size(), 2, "and the running launch keeps its folder")
	t.equal(FlockEventSpool.new(cache, running["launches"].own_scope(), 10).count(), 1,
		"with its event still in it")
	beside["launches"].release()
	running["launches"].release()

	t.test("two launches starting together take one ended launch over once")
	cache = _cache("together")
	var ended := _launch(cache)
	ended["spool"].add(_event("only_once"))
	ended["tracker"].arm({"session_id": "s-once"})
	crash(ended)
	var one := FlockAnalyticsLaunches.start(cache.store(), GAME)
	var two := FlockAnalyticsLaunches.start(cache.store(), GAME)
	t.equal(one.ended_launch_count() + two.ended_launch_count(), 1,
		"one of them takes it, never both")
	one.release()
	two.release()

	t.test("events that could not be saved keep the ended launch, and its lost session is still reported once")
	cache = _cache("unsaved")
	var crashed := _launch(cache)
	crashed["spool"].add(_event("kept_for_later"))
	crashed["tracker"].arm({"session_id": "s-kept"})
	crash(crashed)
	var unlucky_launches := FlockAnalyticsLaunches.start(cache.store(), GAME)
	# A folder where the spool's file should go: the save cannot land.
	DirAccess.make_dir_recursive_absolute(cache.store().path_for(
		unlucky_launches.own_scope(), FlockAnalyticsState.SPOOLED_EVENTS_KEY))
	var unlucky_spool := FlockEventSpool.new(cache, unlucky_launches.own_scope(), 10)
	var unlucky_tracker := FlockTerminationTracker.new(cache, unlucky_launches.own_scope(), 1)
	unlucky_launches.hand_over(unlucky_spool, unlucky_tracker)
	t.equal(str(unlucky_tracker.take_unreported().get("session_id", "")), "s-kept",
		"the lost session is handed over")
	t.equal(_folders(cache).size(), 2, "the ended launch is kept, its events still inside")
	t.equal(unlucky_spool.count(), 0,
		"and this launch does not hold them as well — held in both places, they would be sent twice")
	unlucky_launches.release()
	var lucky := _launch(cache, GAME, 8)
	t.check(lucky["tracker"].take_unreported().is_empty(),
		"the lost session is not reported a second time")
	t.equal(lucky["spool"].count(), 1, "and its event reaches a later launch")
	lucky["launches"].release()

	t.test("unsent session ends that could not be saved keep the ended launch, without its events")
	cache = _cache("unsaved_ends")
	var with_ends := _launch(cache)
	with_ends["spool"].add(_event("taken_once"))
	with_ends["tracker"].save_unsent_session_ends({"s-end": {}})
	crash(with_ends)
	var full_launches := FlockAnalyticsLaunches.start(cache.store(), GAME)
	DirAccess.make_dir_recursive_absolute(cache.store().path_for(
		full_launches.own_scope(), FlockAnalyticsState.UNSENT_SESSION_ENDS_KEY))
	var full_spool := FlockEventSpool.new(cache, full_launches.own_scope(), 10)
	full_launches.hand_over(full_spool, FlockTerminationTracker.new(cache, full_launches.own_scope(), 1))
	t.equal(full_spool.count(), 1, "its event is taken")
	t.equal(_folders(cache).size(), 2, "the ended launch is kept, its ends still inside")
	full_launches.release()
	var roomy := _launch(cache, GAME, 8)
	t.check(roomy["tracker"].unsent_session_ends().has("s-end"), "a later launch gets them")
	t.equal(roomy["spool"].count(), 1, "and the event once, not twice")
	roomy["launches"].release()

	t.test("with spooling off, an ended launch's events are neither taken nor erased")
	cache = _cache("spooling_off")
	var before_off := _launch(cache)
	before_off["spool"].add(_event("recorded_while_on"))
	before_off["launches"].release()
	var off_launches := FlockAnalyticsLaunches.start(cache.store(), GAME)
	var off_spool := FlockEventSpool.new(cache, off_launches.own_scope(), 0)
	off_launches.hand_over(off_spool, FlockTerminationTracker.new(cache, off_launches.own_scope(), 1))
	t.equal(off_spool.count(), 0, "off holds nothing")
	t.equal(_folders(cache).size(), 2, "and the ended launch keeps what was recorded while it was on")
	off_launches.release()
	var back_on := _launch(cache, GAME, 9)
	t.equal(back_on["spool"].count(), 1, "so turning spooling back on finds it")
	back_on["launches"].release()

	t.test("a launch that cannot make its folder keeps nothing and takes nothing")
	cache = _cache("no_folder")
	var left_behind := _launch(cache)
	left_behind["spool"].add(_event("left"))
	left_behind["launches"].release()
	var launches_dir := cache.store().directory_of(FlockAnalyticsLaunches.launches_scope(OTHER_GAME))
	DirAccess.make_dir_recursive_absolute(launches_dir.get_base_dir())
	_write(launches_dir, "a file where the launches folder should be")
	var homeless := FlockAnalyticsLaunches.start(cache.store(), OTHER_GAME)
	t.check(not homeless.is_holding_its_folder(), "no folder")
	t.equal(homeless.own_scope(), "", "so nothing is written anywhere")
	var homeless_spool := FlockEventSpool.new(cache, homeless.own_scope(), 10)
	t.check(not homeless_spool.add(_event("in_memory_only")), "an event does not reach disk")
	t.equal(homeless_spool.count(), 1, "but it is held in memory, to be sent while the game runs")
	t.equal(FlockLaunchFolder.list(launches_dir).size(), 0, "and nothing is written anywhere")
	t.check(not FlockTerminationTracker.new(cache, homeless.own_scope(), 1).is_enabled(),
		"and it tracks no session on disk")

	t.test("several ended launches are handed over oldest first")
	cache = _cache("oldest_first")
	var at := [T0]
	var tick := func() -> int: return at[0]
	# Both running at once, so neither takes the other over; then both end.
	var olds: Array = []
	for name in ["recorded_first", "recorded_second"]:
		var old := FlockAnalyticsLaunches.start(cache.store(), GAME, false, FlockLaunchFolder.system_holds_open_files(), tick)
		var old_spool := FlockEventSpool.new(cache, old.own_scope(), 10)
		var old_tracker := FlockTerminationTracker.new(cache, old.own_scope(), 3)
		old.hand_over(old_spool, old_tracker)
		old_spool.add(_event(name))
		old_tracker.arm({"session_id": "s-" + name})
		olds.append(old)
		at[0] += 10
	for old in olds:
		old.release()
	var heir := _launch(cache, GAME, 4)
	var order: Array = []
	for entry in heir["spool"].take(FlockSpooledEvent.KIND_EVENT, 10):
		order.append(str(entry.body["event_name"]))
	t.equal(order, ["recorded_first", "recorded_second"], "events oldest first")
	t.equal(str(heir["tracker"].take_unreported().get("session_id", "")), "s-recorded_first",
		"and lost sessions oldest first")
	heir["launches"].release()

	t.test("a spool let go of its folder writes nothing more into it")
	cache = _cache("let_go")
	var leaving := _launch(cache)
	var leaving_scope: String = leaving["spool"].scope()
	leaving["spool"].move_to("")
	leaving["tracker"].move_to("")
	leaving["launches"].release()
	var taker := _launch(cache, GAME, 9)
	t.equal(_folders(cache).size(), 1, "the taker deleted the folder it took over")
	leaving["spool"].add(_event("late"))
	leaving["tracker"].arm({"session_id": "s-late"})
	t.check(not DirAccess.dir_exists_absolute(cache.store().directory_of(leaving_scope)),
		"a late write does not make the folder again, without a lock nothing would claim")
	t.equal(leaving["spool"].count(), 1, "what it still holds stays in memory")
	taker["launches"].release()

	t.test("another game's ended launches are left for that game")
	cache = _cache("games")
	var of_b := _launch(cache, OTHER_GAME)
	of_b["spool"].add(_event("game_b_only"))
	of_b["launches"].release()
	var a := _launch(cache)
	t.equal(a["spool"].count(), 0, "game A takes none of game B's")
	var b := _launch(cache, OTHER_GAME)
	t.equal(b["spool"].count(), 1, "game B takes its own")
	a["launches"].release()
	b["launches"].release()

	t.test("the session number stays the game's, shared by every launch")
	var scope: String = a["spool"].scope()
	t.equal(FlockAnalyticsLaunches.game_scope_of(scope), FlockAnalyticsState.game_scope(GAME),
		"a launch scope leads back to its game")
	t.equal(FlockAnalyticsLaunches.game_scope_of(FlockAnalyticsState.game_scope(GAME)), "",
		"and something that is not a launch scope leads nowhere")

	t.test("erasing local data reaches every launch folder")
	cache = _cache("erase")
	var to_erase := _launch(cache)
	to_erase["spool"].add(_event("erase_me"))
	to_erase["tracker"].arm({"session_id": "s-erase"})
	to_erase["launches"].release()
	FlockAnalyticsState.erase_every_game(cache.store())
	var after_erase := _launch(cache)
	t.equal(after_erase["spool"].count(), 0, "no event survives")
	t.check(after_erase["tracker"].take_unreported().is_empty(), "nor the lost session")
	after_erase["launches"].release()


# ── What a build up to 0.18.0 left ───────────────────────────────────────────

func _earlier_build(t) -> void:
	t.section("FlockAnalyticsLaunches (an earlier build's files)")
	_cleanup()

	t.test("the spool and marker an earlier build kept for the game go to the first launch, once")
	var cache := _cache("earlier")
	var store := cache.store()
	var game_scope := FlockAnalyticsState.game_scope(GAME)
	store.write(game_scope, FlockAnalyticsState.SPOOLED_EVENTS_KEY, [_event("from_0_18").to_dict()])
	store.write(game_scope, FlockAnalyticsState.TERMINATION_MARKER_KEY,
		{"session_id": "s-0-18", "_flock_run": 1})
	store.write(game_scope, FlockAnalyticsState.SESSION_NUMBER_KEY, {"value": 9})
	var first := _launch(cache)
	t.equal(first["spool"].count(), 1, "the earlier build's event is the first launch's")
	t.equal(str(first["tracker"].take_unreported().get("session_id", "")), "s-0-18",
		"and so is its lost session")
	t.check(not store.has(game_scope, FlockAnalyticsState.SPOOLED_EVENTS_KEY), "gone from the old place")
	t.check(not store.has(game_scope, FlockAnalyticsState.TERMINATION_MARKER_KEY), "both of them")
	t.check(store.has(game_scope, FlockAnalyticsState.SESSION_NUMBER_KEY),
		"the session number stays where it is: it is the game's, not a launch's")
	var second := _launch(cache)
	t.equal(second["spool"].count(), 0, "a second launch takes none of it")
	t.check(second["tracker"].take_unreported().is_empty(), "and reports nothing")
	first["launches"].release()
	second["launches"].release()

	t.test("an ended launch's events reach the next launch with whole numbers whole")
	# The ended launch's file holding 1310.0, as plain JSON reads a whole number back.
	cache = _cache("hand_over")
	var ended_launch := _launch(cache)
	cache.store().write(ended_launch["spool"].scope(), FlockAnalyticsState.SPOOLED_EVENTS_KEY,
		[{"kind": "event", "body": {"event_name": "plain", "player_id": "p-1", "session_number": 1310.0,
			"ratio": 2.5}, "attempts": 0.0}])
	ended_launch["launches"].release()
	var next_launch := _launch(cache)
	var handed: Array = next_launch["spool"].take(FlockSpooledEvent.KIND_EVENT, 10)
	t.equal(handed.size(), 1, "the ended launch's event is handed over")
	if not handed.is_empty():
		t.equal(typeof(handed[0].body["session_number"]), TYPE_INT, "as a whole number")
		t.equal(handed[0].body["ratio"], 2.5, "the counter-case: 2.5 stays 2.5")
	next_launch["launches"].release()

	t.test("two launches starting together take an earlier build's files once")
	cache = _cache("earlier_together")
	store = cache.store()
	store.write(game_scope, FlockAnalyticsState.SPOOLED_EVENTS_KEY, [_event("once").to_dict()])
	var one := FlockAnalyticsLaunches.start(store, GAME)
	var two := FlockAnalyticsLaunches.start(store, GAME)
	var spool_one := FlockEventSpool.new(cache, one.own_scope(), 10)
	var spool_two := FlockEventSpool.new(cache, two.own_scope(), 10)
	one.hand_over(spool_one, null)
	two.hand_over(spool_two, null)
	t.equal(spool_one.count() + spool_two.count(), 1, "one of them has it, never both")
	one.release()
	two.release()


# ── A launch that loses its folder while silent ──────────────────────────────

func _moving_when_taken(t) -> void:
	t.section("FlockAnalyticsLaunches (a launch whose folder was taken)")
	_cleanup()
	var now := [T0]
	var clock := func() -> int: return now[0]

	t.test("a launch silent too long moves into a new folder and writes its events there")
	var cache := _cache("moved")
	var frozen := FlockAnalyticsLaunches.start(cache.store(), GAME, false, false, clock)
	var frozen_spool := FlockEventSpool.new(cache, frozen.own_scope(), 10)
	var frozen_tracker := FlockTerminationTracker.new(cache, frozen.own_scope(), 1)
	frozen.hand_over(frozen_spool, frozen_tracker)
	frozen_spool.add(_event("written_before_the_pause"))
	frozen_tracker.arm({"session_id": "s-frozen"})
	var old_scope := frozen.own_scope()
	now[0] = T0 + FlockLaunchFolder.SILENT_FOR_SECONDS + 1
	var thief := FlockAnalyticsLaunches.start(cache.store(), GAME, false, false, clock)
	t.equal(thief.ended_launch_count(), 1, "the silent launch was taken over")
	thief.hand_over(FlockEventSpool.new(cache, thief.own_scope(), 10), null)
	# Back from the pause, before its next refresh: this write makes the folder
	# the thief deleted again, with no lock in it.
	frozen_spool.add(_event("written_after_the_pause"))
	t.check(frozen.keep_alive(), "its refresh finds the folder taken, and it moves")
	var moved_to := frozen.own_scope()
	t.check(not moved_to.is_empty() and moved_to != old_scope, "into a new folder")
	t.check(not DirAccess.dir_exists_absolute(cache.store().directory_of(old_scope)),
		"and the lockless folder its late write made is gone, not left for nothing to claim")
	frozen_spool.move_to(moved_to)
	frozen_tracker.move_to(moved_to)
	t.equal(FlockEventSpool.new(cache, moved_to, 10).count(), 2,
		"its events are written in the new folder")
	t.check(cache.store().has(moved_to, FlockAnalyticsState.TERMINATION_MARKER_KEY),
		"and so is its live marker, at once — a crash before the next refresh is still reported")

	t.test("where the system holds the lock, a refresh never moves anything")
	var held := FlockAnalyticsLaunches.start(cache.store(), OTHER_GAME, false, true, clock)
	t.check(not held.needs_keep_alive(), "no timer is needed")
	t.check(not held.keep_alive(), "and a refresh never moves anything")
	held.release()
	thief.release()
	frozen.release()

	t.test("the refresh timer keeps real time, whatever the game does with its clock")
	var timer: Timer = preload("res://addons/flock/core/flock_client.gd").make_launch_keep_alive_timer()
	t.check(timer.ignore_time_scale, "a time scale of 0 or slow motion must not let the lock fall silent")
	t.equal(timer.process_mode, Node.PROCESS_MODE_ALWAYS, "nor a paused tree")
	t.equal(timer.wait_time, FlockLaunchFolder.KEEP_ALIVE_EVERY_SECONDS, "every 30 seconds")
	timer.free()

	t.test("where only one copy can run, no heartbeat is written at all")
	var phone := FlockAnalyticsLaunches.start(cache.store(), "phone-game", false, false, clock, true)
	t.check(not phone.needs_keep_alive(), "no timer on Android or iOS")
	phone.release()
	var desktop := FlockAnalyticsLaunches.start(cache.store(), "desktop-game", false, false, clock, false)
	t.check(desktop.needs_keep_alive(), "the control: a heartbeat system without it does refresh")
	desktop.release()
	t.equal(FlockLaunchFolder.only_one_copy_runs(), OS.get_name() in ["Android", "iOS"],
		"decided by the system the game runs on")

	t.test("a game on this system refreshes on a timer only where the lock is a heartbeat")
	var production := FlockAnalyticsLaunches.start(cache.store(), "production-game")
	t.equal(production.needs_keep_alive(), not FlockLaunchFolder.system_holds_open_files(),
		"the default follows the system it runs on")
	production.release()


# ── A temporary file of its own ──────────────────────────────────────────────

func _temporary_files(t) -> void:
	t.section("FlockTemporaryFiles")
	_cleanup()
	var dir := _dir("temporary")
	DirAccess.make_dir_recursive_absolute(dir.path_join("sub"))

	t.test("every write gets a temporary file of its own")
	var one := FlockTemporaryFiles.path_for(dir.path_join("dest.json"))
	var two := FlockTemporaryFiles.path_for(dir.path_join("dest.json"))
	t.check(one != two, "two writes of one file never share a temporary file")
	var shape := RegEx.create_from_string("^dest\\.json\\.[0-9a-f]{32}\\.tmp$")
	t.check(shape.search(one.get_file()) != null, "named <destination>.<32 hex>.tmp: " + one.get_file())

	t.test("a sweep deletes only temporary files older than a minute")
	_write(dir.path_join("left.json.tmp"), "an earlier build's fixed name")
	_write(dir.path_join("kept.json"), "{}")
	_write(dir.path_join("sub/deeper.tmp"), "x")
	var real_now := int(Time.get_unix_time_from_system())
	t.equal(FlockTemporaryFiles.delete_left_over(dir, true, real_now), 0,
		"fresh ones may be another copy writing right now")
	var later := real_now + FlockTemporaryFiles.LEFT_OVER_AFTER_SECONDS + 5
	t.equal(FlockTemporaryFiles.delete_left_over(dir, false, later), 1, "an old one goes")
	t.check(FileAccess.file_exists(dir.path_join("kept.json")), "a file that is not temporary stays")
	t.check(FileAccess.file_exists(dir.path_join("sub/deeper.tmp")), "subfolders only when asked")
	t.equal(FlockTemporaryFiles.delete_left_over(dir, true, later), 1, "and then they are swept too")

	t.test("the session file: a save leaves another copy's fresh save alone, and a sign-out leaves none")
	var session_path := dir.path_join("session.dat")
	var store := FlockEncryptedTokenStore.new(session_path, "a key seed")
	var in_progress := FlockTemporaryFiles.path_for(session_path)
	_write(in_progress, "another copy saving right now")
	t.check(store.write_tokens({"player_id": "p-1", "access_token": "a", "refresh_token": "r"}),
		"the save lands")
	t.check(FileAccess.file_exists(in_progress), "another copy's save in progress is not deleted")
	store.clear_tokens()
	t.check(not FileAccess.file_exists(in_progress),
		"signing out deletes every temporary session file, however fresh")
	t.check(not FileAccess.file_exists(session_path), "and the session itself")

	t.test("the snapshot store writes through a temporary file of its own and leaves none")
	var snapshots := FlockSnapshotStore.new(dir.path_join("snapshots"))
	var other_copy := FlockSnapshotStore.new(dir.path_join("snapshots"))
	t.check(snapshots.write("s", "k", {"v": 1}) and other_copy.write("s", "k", {"v": 2}),
		"two copies writing one key both land")
	t.equal(int(snapshots.read("s", "k").data["v"]), 2, "the last write wins")
	var someone_elses := snapshots.path_for("s", "k") + ".tmp"
	_write(someone_elses, "another copy, part way through its own write")
	t.check(snapshots.write("s", "k", {"v": 3}), "a write lands beside it")
	t.equal(FileAccess.get_file_as_string(someone_elses), "another copy, part way through its own write",
		"a write never touches a temporary file it did not make")
	DirAccess.remove_absolute(someone_elses)
	var strays := 0
	for name in DirAccess.get_files_at(snapshots.directory_of("s")):
		if FlockTemporaryFiles.is_temporary(name):
			strays += 1
	t.equal(strays, 0, "no temporary file is left")

	t.test("the asset cache sweeps old temporary files when it first loads, and keeps fresh ones")
	var assets_dir := dir.path_join("assets")
	DirAccess.make_dir_recursive_absolute(assets_dir)
	var fresh_part := assets_dir.path_join("big.bin." + FlockTemporaryFiles.random_hex(16) + ".part")
	_write(fresh_part, "another copy downloading")
	var assets := FlockAssetCache.new(assets_dir)
	t.check(assets.store("a-1", "2026-01-01T00:00:00Z", PackedByteArray([1, 2, 3])), "stored")
	t.check(FileAccess.file_exists(fresh_part), "a download in progress is kept")
	_move_clock_past_a_minute()
	FlockAssetCache.new(assets_dir).count()
	FlockTemporaryFiles.clock = Callable()
	t.check(not FileAccess.file_exists(fresh_part),
		"the control: the same file, once over a minute old, is swept when the cache loads")


# ── Downloads ────────────────────────────────────────────────────────────────

func _downloads(t) -> void:
	t.section("FlockAssetDownloader (a partial file of its own)")
	var dir := _dir("downloads")
	DirAccess.make_dir_recursive_absolute(dir)
	var downloader := FlockAssetDownloader.new()
	downloader.timeout_seconds = 1.0
	t.root.add_child(downloader)

	t.test("two downloads of one asset never write into the same partial file")
	var dest := dir.path_join("same.bin")
	var first := {"url": "http://127.0.0.1:9/never", "dest": dest, "part": "", "attempt": 99,
		"out": FlockRequest.new()}
	var second := first.duplicate()
	second["out"] = FlockRequest.new()
	downloader._start(first)
	downloader._start(second)
	var shape := RegEx.create_from_string("^same\\.bin\\.[0-9a-f]{32}\\.part$")
	t.check(shape.search(str(first["part"]).get_file()) != null, "named " + str(first["part"]).get_file())
	t.check(first["part"] != second["part"], "each has its own")
	await t.await_request(first["out"], 15.0)
	await t.await_request(second["out"], 15.0)

	t.test("a download sweeps the partial files a killed download left in its folder")
	var killed := dir.path_join("other.bin." + FlockTemporaryFiles.random_hex(16) + ".part")
	_write(killed, "a download whose process was killed")
	var third := {"url": "http://127.0.0.1:9/never", "dest": dir.path_join("third.bin"), "part": "",
		"attempt": 99, "out": FlockRequest.new()}
	downloader._start(third)
	t.check(FileAccess.file_exists(killed), "a young one may be another copy downloading: kept")
	await t.await_request(third["out"], 15.0)
	_move_clock_past_a_minute()
	var fourth := third.duplicate()
	fourth["out"] = FlockRequest.new()
	downloader._start(fourth)
	FlockTemporaryFiles.clock = Callable()
	t.check(not FileAccess.file_exists(killed),
		"over a minute old, it goes — with caching off nothing else would ever clean it up")
	await t.await_request(fourth["out"], 15.0)
	downloader.queue_free()


# ── The client ───────────────────────────────────────────────────────────────

func _client(t) -> void:
	t.section("FlockClient (one folder per launch)")
	var dir := _dir("client")
	var client: Node = preload("res://addons/flock/core/flock_client.gd").new()
	var fake := AuthSuite.RouteFake.new()
	client._http = fake
	client.add_child(fake)
	t.root.add_child(client)
	var config := FlockConfig.new()
	config.api_url = "https://api.example.test"
	config.api_key = "key-123"
	config.game_version_id = "01ARZ3NDEKTSV4RRFFQ69G5FAV"
	config.offline_cache_directory = dir
	config.asset_cache_enabled = false
	config.persist_sign_in = false
	config.analytics_heartbeat_interval_seconds = 0.0
	config.analytics_event_buffer_flush_interval_seconds = 0.0
	var store := FlockSnapshotStore.new(dir)
	var launches_dir := store.directory_of(FlockAnalyticsLaunches.launches_scope(config.game_key()))

	t.test("a client initialized before it is in the scene tree keeps its launch alive once it enters")
	# Where the lock is a heartbeat, a launch whose timer never ran falls silent
	# after two minutes and another copy of the game takes its folder over.
	var outside: Node = preload("res://addons/flock/core/flock_client.gd").new()
	var outside_fake := AuthSuite.RouteFake.new()
	outside._http = outside_fake
	outside.add_child(outside_fake)
	var outside_config: FlockConfig = config.duplicate()
	outside_config.offline_cache_directory = _dir("client_outside")
	t.check(outside.initialize(outside_config).ok, "initialized outside the tree")
	var beat: Timer = outside._launch_keep_alive
	t.root.add_child(outside)
	if FlockLaunchFolder.system_holds_open_files():
		t.check(beat == null, "where the system holds the lock, no timer is made (the counter-case)")
	else:
		t.check(beat != null and not beat.is_stopped(), "the heartbeat runs once the client is in the tree")
	outside.queue_free()

	t.test("initialize() sweeps temporary files a crash left in the snapshot store")
	var stray := store.path_for("_state/anything", "k") + ".tmp"
	_write(stray, "left by a crash mid-write")
	_move_clock_past_a_minute()
	var started: FlockResult = client.initialize(config)
	FlockTemporaryFiles.clock = Callable()
	t.check(not FileAccess.file_exists(stray), "an old temporary file is gone")

	t.test("initialize() gives the launch a folder of its own, held")
	t.check(started.ok, "initialized: %s" % [started.error_code()])
	var folders := FlockLaunchFolder.list(launches_dir)
	t.equal(folders.size(), 1, "one folder")
	t.check(folders.size() == 1 and FlockLaunchFolder.claim_ended(folders[0]) == null,
		"held for as long as the game runs")
	t.check(client.analytics.record_event("in_the_first_launch"), "recorded")

	t.test("initialize() again lets go of that folder and takes it over")
	var first_spool: FlockEventSpool = client._analytics_spool
	var first_scope := first_spool.scope()
	client.initialize(config)
	var after := FlockLaunchFolder.list(launches_dir)
	t.equal(after.size(), 1, "still one folder: the first was taken over and deleted")
	t.check(after.size() == 1 and after[0] != folders[0], "and it is a new one")
	var carried: Array = client._analytics_spool.take(FlockSpooledEvent.KIND_EVENT, 100).filter(
		func(entry: FlockSpooledEvent) -> bool: return entry.body.get("event_name") == "in_the_first_launch")
	t.equal(carried.size(), 1, "the first launch's event came with it")
	first_spool.add(_event("a late write from the provider initialize() replaced"))
	t.check(not DirAccess.dir_exists_absolute(store.directory_of(first_scope)),
		"the replaced launch's spool writes nothing more into the folder taken over")

	t.test("quitting lets go of the folder, so the next launch takes it over at once")
	await t.settle()
	client.free()
	var lock_path := FlockLaunchFolder.find_lock(after[0])
	t.equal(FileAccess.get_file_as_string(lock_path).strip_edges(), FlockLaunchFolder.ENDED,
		"the lock says the launch ended")


# ── Fixtures ─────────────────────────────────────────────────────────────────

## One launch of [param game]. [param run_id] stands for the process: launches
## meant to be different processes must pass different ones, or the rule that a
## process's own marker is no crash hides what the test is looking for.
func _launch(cache: FlockCache, game: String = GAME, run_id: int = 7) -> Dictionary:
	var launches := FlockAnalyticsLaunches.start(cache.store(), game)
	var spool := FlockEventSpool.new(cache, launches.own_scope(), 100)
	var tracker := FlockTerminationTracker.new(cache, launches.own_scope(), run_id)
	launches.hand_over(spool, tracker)
	return {"launches": launches, "spool": spool, "tracker": tracker}


## Makes every file written so far read as over a minute old to the sweeps. A
## file's age cannot be set from inside the engine; the caller puts the clock back.
func _move_clock_past_a_minute() -> void:
	var later := int(Time.get_unix_time_from_system()) + FlockTemporaryFiles.LEFT_OVER_AFTER_SECONDS + 5
	FlockTemporaryFiles.clock = func() -> int: return later


func _folders(cache: FlockCache, game: String = GAME) -> PackedStringArray:
	return FlockLaunchFolder.list(cache.store().directory_of(FlockAnalyticsLaunches.launches_scope(game)))


func _event(name: String) -> FlockSpooledEvent:
	return FlockSpooledEvent.make(FlockSpooledEvent.KIND_EVENT, {"event_name": name, "player_id": "p-1"})


func _cache(name: String) -> FlockCache:
	return FlockCache.new(FlockSnapshotStore.new(_dir(name)), func() -> bool: return false)


func _dir(name: String) -> String:
	return ProjectSettings.globalize_path(ROOT).path_join(name)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


func _cleanup() -> void:
	_delete_tree(ProjectSettings.globalize_path(ROOT))


func _delete_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name in dir.get_files():
		DirAccess.remove_absolute(path.path_join(file_name))
	for directory_name in dir.get_directories():
		_delete_tree(path.path_join(directory_name))
	DirAccess.remove_absolute(path)


## Ends the launch in [param launch] (its "launches" entry) as a crash does, the
## way this system sees one: its lock is let go, and where the lock is a heartbeat
## (off Windows) its last beat is made older than
## [constant FlockLaunchFolder.SILENT_FOR_SECONDS]. Without the second half a
## crashed launch reads as running for two minutes, which a test cannot wait.
static func crash(launch: Dictionary) -> void:
	var folder_directory: String = (launch["launches"] as FlockAnalyticsLaunches)._own_folder.directory
	launch.erase("launches")
	silence(folder_directory)


## The heartbeat half of [method crash], for a bare [FlockLaunchFolder].
static func silence(folder_directory: String) -> void:
	if FlockLaunchFolder.system_holds_open_files():
		return
	var lock_path := FlockLaunchFolder.find_lock(folder_directory)
	var lock := FileAccess.open(lock_path, FileAccess.WRITE) if not lock_path.is_empty() else null
	if lock == null:
		return
	var long_ago := int(Time.get_unix_time_from_system()) - FlockLaunchFolder.SILENT_FOR_SECONDS - 1
	lock.store_string(str(long_ago).lpad(16))
	lock.close()
