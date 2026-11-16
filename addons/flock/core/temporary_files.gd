class_name FlockTemporaryFiles
extends RefCounted

## The one owner of how the SDK names and cleans up the files it writes before
## moving them into place.
##
## [b]A temporary file of its own for every write.[/b] Every store writes to a
## temporary file and renames it over the destination, so a crash mid-write never
## leaves a half-written file under the real name. When that temporary file was
## named after its destination alone (`session.dat.tmp`), two copies of one game
## running on the same machine wrote into the same temporary file: one copy could
## rename the other's half-written bytes into place, or delete them mid-write.
## Each write now gets `<destination>.<32 hex>.tmp`, so two writers never share
## one.
##
## [b]Left-over files are deleted by age, not by name alone.[/b] A temporary file
## lives for the moment between its write and its rename; a download streaming
## into one lives as long as the download. One a crash left behind is never
## renamed. So a sweep deletes only temporary files untouched for longer than
## [constant LEFT_OVER_AFTER_SECONDS]: a younger one may be another copy of the
## game writing right now.

## How old a temporary file must be before a sweep treats it as left over.
const LEFT_OVER_AFTER_SECONDS := 60

## The endings a temporary file carries. `.part` is what downloads and earlier
## builds of the asset cache used.
const _ENDINGS: Array[String] = [".tmp", ".part"]

## The current time in Unix seconds for every sweep, when set. Only tests set it:
## a file's age cannot be set from inside the engine, so a test that must see an
## old temporary file swept moves the clock instead. Empty means the system clock.
static var clock: Callable = Callable()


## A temporary file of its own for one write to [param destination].
static func path_for(destination: String, ending: String = ".tmp") -> String:
	return "%s.%s%s" % [destination, random_hex(16), ending]


## [param byte_count] random bytes as lower-case hex.
static func random_hex(byte_count: int) -> String:
	return Crypto.new().generate_random_bytes(byte_count).hex_encode()


## Whether [param file_name] is a temporary file of the SDK's, of either form —
## this build's `<name>.<hex>.tmp` or an earlier build's `<name>.tmp`.
static func is_temporary(file_name: String) -> bool:
	for ending in _ENDINGS:
		if file_name.ends_with(ending):
			return true
	return false


## Whether [param file_name] is one of the temporary files written for
## [param destination_name] (a file name, not a path).
static func belongs_to(file_name: String, destination_name: String) -> bool:
	return file_name.begins_with(destination_name + ".") and is_temporary(file_name)


## Deletes the temporary files in [param directory] older than
## [constant LEFT_OVER_AFTER_SECONDS], and in its subfolders when
## [param recursive]. Answers how many it deleted.
##
## [param now_unix] is the current time in Unix seconds; a test passes its own.
static func delete_left_over(directory: String, recursive: bool,
		now_unix: int = -1) -> int:
	var now := now_unix if now_unix >= 0 else _now()
	var dir := DirAccess.open(directory)
	if dir == null:
		return 0
	var deleted := 0
	for file_name in dir.get_files():
		if not is_temporary(file_name):
			continue
		var path := directory.path_join(file_name)
		if now - int(FileAccess.get_modified_time(path)) <= LEFT_OVER_AFTER_SECONDS:
			continue
		if DirAccess.remove_absolute(path) == OK:
			deleted += 1
	if recursive:
		for directory_name in dir.get_directories():
			deleted += delete_left_over(directory.path_join(directory_name), true, now)
	return deleted


## Deletes the temporary files written for [param destination] that are older
## than [constant LEFT_OVER_AFTER_SECONDS]: what a crash mid-save left beside it.
static func delete_left_over_for(destination: String, now_unix: int = -1) -> void:
	var now := now_unix if now_unix >= 0 else _now()
	var directory := destination.get_base_dir()
	var dir := DirAccess.open(directory)
	if dir == null:
		return
	var name := destination.get_file()
	for file_name in dir.get_files():
		if not belongs_to(file_name, name):
			continue
		var path := directory.path_join(file_name)
		if now - int(FileAccess.get_modified_time(path)) > LEFT_OVER_AFTER_SECONDS:
			DirAccess.remove_absolute(path)


## Deletes every temporary file written for [param destination], however young.
##
## For a store being cleared: forgetting a sign-in outranks another copy's save
## of it finishing a moment later.
static func delete_all_for(destination: String) -> void:
	var directory := destination.get_base_dir()
	var dir := DirAccess.open(directory)
	if dir == null:
		return
	var name := destination.get_file()
	for file_name in dir.get_files():
		if belongs_to(file_name, name):
			DirAccess.remove_absolute(directory.path_join(file_name))


static func _now() -> int:
	return int(clock.call()) if clock.is_valid() else int(Time.get_unix_time_from_system())
