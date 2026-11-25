class_name FlockLaunchFolder
extends RefCounted

## A folder that belongs to one running launch of the game, and the only answer to
## "has the launch that wrote these files ended?".
##
## [codeblock]
## <parent>/<UTC time>-<8 hex>/in-use.lock    held by the launch that made it
## <parent>/<UTC time>-<8 hex>/…              that launch's files
## [/codeblock]
##
## [b]Why a launch needs to know.[/b] Files a game finds at start-up may be a
## previous run's leftovers — or the files of another copy of the same game that is
## still running beside it. Treating a running copy's files as leftovers reports its
## live session as a crash and sends its queued events as this copy's own.
##
## [b]How a launch is told to be running.[/b] The folder's lock file says so, in one
## of two ways, because Godot has no file lock that works everywhere:
## [br]- [b]Where the system refuses to rename or delete an open file[/b] (Windows),
## the launch keeps its lock file open for as long as it runs, and the system lets go
## however the game ends — a quit, a crash, a kill. A lock that can be renamed is a
## launch that has ended. Measured with real Godot processes: an open lock cannot be
## renamed or deleted by another process, nor its folder renamed; after a hard kill
## it can.
## [br]- [b]Everywhere else[/b], an open file can be renamed and deleted, so holding
## it proves nothing. The launch writes the time into its lock file every
## [constant KEEP_ALIVE_EVERY_SECONDS] seconds — opening it, writing, closing it —
## and a lock silent for [constant SILENT_FOR_SECONDS] is a launch that has ended. A
## clean quit writes [constant ENDED] instead, so the next launch need not wait.
## Each refresh opens the lock by its name and requires it to exist, which is how a
## launch learns its folder was taken over while it was silent.
## [br]- [b]Where only one copy of a game can run at all[/b] (Android, iOS), every
## folder but this launch's own belongs to a launch that has ended, so it is taken
## over at once — no heartbeat, and no two minutes for a crash to wait out before
## the next launch reports it (owner, 2026-11-16).
## [br]Never a process id: Godot can only ask about processes it started itself.
##
## [b]One claimant at a time.[/b] Taking an ended launch over renames its lock to a
## name of the claimant's own, then opens it. A rename either happens or does not,
## so of two launches claiming one ended launch only one rename succeeds; and the
## open requires the file to exist, so a claimant whose lock was renamed away before
## it opened it gives up. A claimant that dies leaves its renamed lock behind, which
## a later launch claims the same way.

## The lock file a launch makes for itself.
const LOCK_FILE := "in-use.lock"

## What a launch writes into its lock when it quits cleanly.
const ENDED := "ended"

## How long a lock may go unrefreshed before its launch counts as ended, where
## the lock is a heartbeat.
const SILENT_FOR_SECONDS := 120

## How often a running launch refreshes its lock, where the lock is a heartbeat.
const KEEP_ALIVE_EVERY_SECONDS := 30.0

## The lock's contents are always this wide, so a refresh written over an older
## one never leaves a tail of it behind.
const _CONTENT_WIDTH := 16

## This launch's folder, an absolute path.
var directory: String

## The lock, held open — only where the system holds open files.
var _lock: FileAccess
var _lock_path: String
var _holding: bool = false
var _system_holds_open_files: bool
var _clock: Callable


## Whether this system refuses to rename or delete a file another process holds
## open — what makes an open lock file a lock.
static func system_holds_open_files() -> bool:
	return OS.get_name() == "Windows"


## Whether this system runs one copy of a game at a time, so that a launch folder
## other than this launch's own can only be an ended launch's.
static func only_one_copy_runs() -> bool:
	return OS.get_name() in ["Android", "iOS"]


## Makes a folder for this launch under [param parent] and takes its lock.
## Answers null when either cannot be done, leaving nothing behind.
##
## [param system_holds_open_files] and [param clock] (a [Callable] answering Unix
## seconds) are for tests; a game passes neither.
static func create(parent: String,
		system_holds_open_files: bool = system_holds_open_files(),
		clock: Callable = Callable()) -> FlockLaunchFolder:
	var now := _now_from(clock)
	var stamp := Time.get_datetime_dict_from_unix_time(now)
	var name := "%04d%02d%02d-%02d%02d%02d-%s" % [
		stamp.year, stamp.month, stamp.day, stamp.hour, stamp.minute, stamp.second,
		FlockTemporaryFiles.random_hex(4)]
	var folder_path := parent.path_join(name)
	if DirAccess.make_dir_recursive_absolute(folder_path) != OK:
		return null
	var lock_path := folder_path.path_join(LOCK_FILE)
	# Opened for writing straight away, so the file is held from the moment it
	# exists. Where the lock is a heartbeat, the moment between creating it and
	# writing the time is covered by the file's own age (see _has_ended).
	var lock := FileAccess.open(lock_path, FileAccess.WRITE)
	if lock == null:
		DirAccess.remove_absolute(folder_path)
		return null
	return _holding_folder(folder_path, lock_path, lock, system_holds_open_files, clock, now)


## Takes over the launch in [param folder_path] if it has ended. Answers null when
## it is still running, or another launch took it first. The folder taken over is
## [member directory] — not always [param folder_path] (see below).
##
## [b]A folder with no lock[/b] is never a running launch's once everything in it
## is [constant SILENT_FOR_SECONDS] old: a launch makes its lock the moment after
## it makes its folder. One is left by a launch killed in that moment, or by a
## write that landed after the folder was taken over. It is claimed by renaming
## the folder itself — of two claimants only one rename succeeds — and taken over
## like any other, so what it holds is not left where nothing would ever look.
##
## [param system_holds_open_files], [param clock] and [param only_one_copy_runs]
## are for tests; a game passes none of them.
static func claim_ended(folder_path: String,
		system_holds_open_files: bool = system_holds_open_files(),
		clock: Callable = Callable(),
		only_one_copy_runs: bool = only_one_copy_runs()) -> FlockLaunchFolder:
	var now := _now_from(clock)
	var lock_path := find_lock(folder_path)
	if lock_path.is_empty():
		return _claim_lockless(folder_path, system_holds_open_files, clock, now, only_one_copy_runs)
	if not system_holds_open_files and not only_one_copy_runs and not _has_ended(lock_path, now):
		return null
	var claimed_path := folder_path.path_join("in-use.%s.lock" % [FlockTemporaryFiles.random_hex(4)])
	if DirAccess.rename_absolute(lock_path, claimed_path) != OK:
		return null
	# READ_WRITE, never WRITE: it fails when the file is gone, which is how a
	# claimant whose lock another claimant renamed away learns it lost.
	var lock := FileAccess.open(claimed_path, FileAccess.READ_WRITE)
	if lock == null:
		return null
	var folder := _holding_folder(folder_path, claimed_path, lock, system_holds_open_files, clock, now)
	# Where the lock is a heartbeat, another claimant that read the lock before
	# this one wrote its time may have renamed it away since; a lock no longer
	# under this claimant's name is a claim lost. What is left is the moment
	# between that check and the other claimant's rename — two launches starting
	# in the same instant, both claiming one ended launch — which nothing here
	# can close without a file lock the engine does not have.
	if not system_holds_open_files and not FileAccess.file_exists(claimed_path):
		folder._holding = false
		return null
	return folder


## The launch folders under [param parent], oldest first. Their names begin with
## the UTC time they were made, so sorting by name is sorting by age.
static func list(parent: String) -> PackedStringArray:
	var found := PackedStringArray()
	var dir := DirAccess.open(parent)
	if dir == null:
		return found
	for directory_name in dir.get_directories():
		found.append(parent.path_join(directory_name))
	found.sort()
	return found


## The lock file in [param folder_path], or an empty string when it has none. A
## launch's own lock or one a claimant renamed, whichever is there.
static func find_lock(folder_path: String) -> String:
	var dir := DirAccess.open(folder_path)
	if dir == null:
		return ""
	for file_name in dir.get_files():
		if file_name.begins_with("in-use") and file_name.ends_with(".lock"):
			return folder_path.path_join(file_name)
	return ""


## Whether this launch still holds its folder.
func is_holding() -> bool:
	return _holding


## Refreshes the lock where it is a heartbeat. Answers false when the folder was
## taken over meanwhile — only possible where the lock is a heartbeat, after this
## launch stopped running for [constant SILENT_FOR_SECONDS] (a debugger pause) —
## so the caller can move into a new folder.
func keep_alive() -> bool:
	if not _holding:
		return false
	if _system_holds_open_files:
		return true
	if not _write_lock(str(_now_from(_clock))):
		_holding = false
		return false
	return true


## Lets go of the folder and its files, for a later launch to take over: writes
## [constant ENDED] into the lock, so that launch need not wait for it to fall
## silent, and closes it. Safe to call twice.
func release() -> void:
	if not _holding:
		return
	_write_lock(ENDED)
	_close_lock()


## Deletes the folder and everything in it, the lock last. Answers false, keeping
## the folder for a later launch, when anything in it could not be deleted.
##
## If a file arrives after the lock is gone and the folder cannot be removed, a
## lock reading [constant ENDED] is put back, so a later launch still finds the
## folder rather than leaving one nothing will ever claim.
func delete_everything() -> bool:
	if not _holding:
		return false
	if not _delete_contents_except(directory, _lock_path):
		release()
		return false
	# Written before the lock is removed: if the removal fails, the lock left
	# behind says the launch ended, rather than a time a later launch must wait
	# two minutes out.
	_write_lock(ENDED)
	_close_lock()
	if DirAccess.remove_absolute(_lock_path) != OK:
		return false
	if DirAccess.remove_absolute(directory) == OK:
		return true
	var put_back := FileAccess.open(directory.path_join(LOCK_FILE), FileAccess.WRITE)
	if put_back != null:
		put_back.store_string(ENDED.rpad(_CONTENT_WIDTH))
		put_back.close()
	return false


# ── Internals ────────────────────────────────────────────────────────────────

## A launch folder held through [param lock], with the time written into it. The
## lock stays open only where the system holds open files.
static func _holding_folder(folder_path: String, lock_path: String, lock: FileAccess,
		system_holds_open_files: bool, clock: Callable, now: int) -> FlockLaunchFolder:
	var folder := FlockLaunchFolder.new()
	folder.directory = folder_path
	folder._lock_path = lock_path
	folder._system_holds_open_files = system_holds_open_files
	folder._clock = clock
	folder._holding = true
	_write_into(lock, str(now))
	if system_holds_open_files:
		folder._lock = lock
	else:
		lock.close()
	return folder


## Writes [param text] into the lock. Answers false when the lock is gone — renamed
## away by a launch that took the folder over.
func _write_lock(text: String) -> bool:
	if _lock != null:
		_write_into(_lock, text)
		return true
	# READ_WRITE, never WRITE: it fails rather than making a new lock when ours is gone.
	var lock := FileAccess.open(_lock_path, FileAccess.READ_WRITE)
	if lock == null:
		return false
	_write_into(lock, text)
	lock.close()
	return true


func _close_lock() -> void:
	if _lock != null:
		_lock.close()
		_lock = null
	_holding = false


static func _write_into(lock: FileAccess, text: String) -> void:
	lock.seek(0)
	lock.store_string(text.rpad(_CONTENT_WIDTH))
	lock.flush()


## Whether a lock that is a heartbeat says its launch has ended: it reads
## [constant ENDED], or the time in it is [constant SILENT_FOR_SECONDS] away from
## now. A lock with neither — made a moment ago and not yet written, or written by
## something else — is judged by the file's own age.
##
## [b]Away in either direction[/b]: a time far in the future means the clock was
## set back since it was written. A launch still running writes the new clock's
## time on its next refresh; one that ended never will, and would otherwise wait
## until the clock caught up — hours or days.
static func _has_ended(lock_path: String, now: int) -> bool:
	var file := FileAccess.open(lock_path, FileAccess.READ)
	if file == null:
		return false
	var text := file.get_as_text().strip_edges()
	file.close()
	if text == ENDED:
		return true
	if text.is_valid_int():
		return absi(now - int(text)) >= SILENT_FOR_SECONDS
	return absi(now - int(FileAccess.get_modified_time(lock_path))) >= SILENT_FOR_SECONDS


static func _claim_lockless(folder_path: String, system_holds_open_files: bool,
		clock: Callable, now: int, only_one_copy_runs: bool) -> FlockLaunchFolder:
	if not only_one_copy_runs and now - _newest_change_in(folder_path) < SILENT_FOR_SECONDS:
		return null
	var renamed := "%s-%s" % [folder_path, FlockTemporaryFiles.random_hex(4)]
	if DirAccess.rename_absolute(folder_path, renamed) != OK:
		return null
	var lock_path := renamed.path_join(LOCK_FILE)
	var lock := FileAccess.open(lock_path, FileAccess.WRITE)
	if lock == null:
		return null
	return _holding_folder(renamed, lock_path, lock, system_holds_open_files, clock, now)


## When anything in [param folder_path] last changed, in Unix seconds: its newest
## file, or the folder itself when it holds none.
static func _newest_change_in(folder_path: String) -> int:
	var newest := int(FileAccess.get_modified_time(folder_path))
	var dir := DirAccess.open(folder_path)
	if dir == null:
		return newest
	for file_name in dir.get_files():
		newest = maxi(newest, int(FileAccess.get_modified_time(folder_path.path_join(file_name))))
	return newest


## Deletes [param folder_path] and everything in it.
static func delete_tree(folder_path: String) -> void:
	_delete_contents_except(folder_path, "")
	DirAccess.remove_absolute(folder_path)


static func _delete_contents_except(folder_path: String, keep_path: String) -> bool:
	var dir := DirAccess.open(folder_path)
	if dir == null:
		return false
	var all_deleted := true
	for file_name in dir.get_files():
		var path := folder_path.path_join(file_name)
		if path == keep_path:
			continue
		if DirAccess.remove_absolute(path) != OK:
			all_deleted = false
	for directory_name in dir.get_directories():
		var sub := folder_path.path_join(directory_name)
		if not _delete_contents_except(sub, keep_path) or DirAccess.remove_absolute(sub) != OK:
			all_deleted = false
	return all_deleted


static func _now_from(clock: Callable) -> int:
	return int(clock.call()) if clock.is_valid() else int(Time.get_unix_time_from_system())
