class_name FlockNotificationWatermark
extends RefCounted

## How far the SDK has already announced one player's inbox, so a read can tell
## a genuinely new notification from one the game was told about before.
##
## [b]Not a wire model[/b] — nothing sends or receives it. It is persisted by
## [FlockNotificationProvider] under [constant FlockSnapshotStore.STATE_SCOPE],
## because it is state rather than cache: losing it either re-announces a whole
## inbox or silently swallows everything up to that point. A cache clear must not
## touch it, and neither may a build shipping a new game version.
##
## [b]In `core/`, not `models/`, on purpose.[/b] It is internal state that never
## arrives in a response, and `models/` is what the C# facade is generated from —
## there it became a public type nobody could obtain, with a microsecond key
## truncated to 32 bits.
##
## [b]Pure[/b]: no clock, no disk, no signals. Every rule below is asserted by the
## headless suite with nothing else built.
##
## Four rules decide novelty, and each exists because the obvious version is
## wrong:
##
## - [b]Only a read that can see the newest rows may seed.[/b] A player's first
##   read is silent — an inbox that already holds mail must not arrive as a burst.
##   But an [i]unread-only[/i] page, a page past the first, or an empty summary
##   cannot see the newest rows, and seeding from one leaves no cutoff: the next
##   full read would then announce the player's entire history as new. Nor can a
##   full page whose rows all share the newest instant, since more rows stamped
##   at that instant may lie past it — see [method can_seed_from].
## - [b]Microseconds, not seconds.[/b] Measured on 4.7.1:
##   `Time.get_unix_time_from_datetime_string` drops the fraction, so two
##   notifications created in the same second compare equal and the second is
##   never announced. [method timestamp_key] keeps the fraction.
## - [b]A tie at the cutoff is not a repeat.[/b] A strict `created_at > cutoff`
##   swallows a second notification stamped at the same instant as the newest
##   one already seen — which happens: a campaign stamps every row it writes in
##   one transaction with one time. The ids seen at the newest instant are kept,
##   so a tie is decided by identity.
## - [b]Only a read that reaches back to the cutoff may move it.[/b] A burst
##   larger than one read fills the page with new rows, and moving the cutoff to
##   the newest of them would put the rest of the burst behind it, never to be
##   announced. Such a read announces what it sees and remembers those ids
##   instead; the cutoff moves once a read shows everything newer than it — the
##   first page, unfiltered, that came back short or contains a row already
##   accounted for.

## Bumped when the persisted shape changes. A record of another version reads as
## unseeded, which costs one silent seed rather than a burst. Records written
## before [member _announced] existed carry none, which is what they mean.
const FORMAT_VERSION := 1

## How many ids [member _announced] keeps. Bounded so a game that never makes a
## read reaching back to the cutoff cannot grow it forever; the oldest go first,
## and an id that falls off could only be announced again by a later read that
## still cannot reach the cutoff.
const MAX_ANNOUNCED := 500

## False until a read that can see the newest rows has been observed.
var seeded: bool = false

## The newest `created_at` announced or seeded so far, as the server sent it.
## Empty when the inbox was empty at seed time, which makes everything later new.
var newest_created_at: String = ""

## Every notification id already accounted for at exactly [member newest_created_at].
var _ids_at_newest: Array[String] = []

## Whether the last [method observe] moved the mark, so a caller knows whether it
## has anything to persist.
var changed: bool = false

## Ids announced from reads that could not reach [member newest_created_at],
## oldest first. They stop the next such read announcing the same rows again, and
## are dropped once a read reaches the cutoff and moves it past them.
var _announced: Array[String] = []

static var _pattern: RegEx = null


## Folds [param items] into the mark and answers the ones to announce, oldest
## first.
##
## [param limit] is how many rows the read asked for. [param contiguous] is
## whether its rows are the newest of the whole inbox with nothing left out: the
## first page, not filtered to unread. A summary's rows are.
##
## Only a contiguous read that passes [method can_seed_from] may seed. Once
## seeded, any read announces what is new, but only a contiguous one that reaches
## back to the cutoff — it came back short, or it holds a row already accounted
## for — moves the cutoff. Anything else would move it past rows no read has
## shown yet.
##
## A row whose `created_at` cannot be read is skipped rather than announced: with
## nothing comparable it would announce on every read, and a duplicate is worse
## than a miss.
func observe(items: Array, limit: int, contiguous: bool) -> Array[FlockNotification]:
	changed = false
	var fresh: Array[FlockNotification] = []
	var rows := _readable(items)

	if not seeded:
		if contiguous and _can_seed(rows, items.size(), limit):
			var none: Array[String] = []
			_advance(rows, -1, "", none)
			seeded = true
			changed = true
		return fresh

	var cutoff := timestamp_key(newest_created_at)
	var at_cutoff := {}
	for id in _ids_at_newest:
		at_cutoff[id] = true
	var announced := {}
	for id in _announced:
		announced[id] = true

	# A short page holds the whole inbox; otherwise a row at or below the cutoff
	# proves every row newer than it is on this page too.
	var reaches := contiguous and items.size() < limit
	var candidates: Array = []
	for row in rows:
		var key: int = row[0]
		var notification: FlockNotification = row[2]
		if key < cutoff or (key == cutoff and at_cutoff.has(notification.id)):
			reaches = reaches or contiguous
		elif not announced.has(notification.id):
			candidates.append(row)

	# The page arrives newest first. Sorted rather than merely reversed, so the
	# order a handler sees does not rest on the server's ordering — and a tie keeps
	# the later index first, which is the older row.
	candidates.sort_custom(func(a: Array, b: Array) -> bool:
		return a[0] < b[0] if a[0] != b[0] else a[1] > b[1])
	for candidate in candidates:
		fresh.append(candidate[2])

	if reaches:
		# The announced ids go only once the cutoff passes them: a stale read from the
		# cache reaches the cutoff without moving it, and the rows those ids name are
		# still ahead of it.
		changed = _advance(rows, cutoff, newest_created_at, _ids_at_newest)
		if changed:
			_announced.clear()
	elif not fresh.is_empty():
		for notification in fresh:
			_announced.append(notification.id)
		while _announced.size() > MAX_ANNOUNCED:
			_announced.remove_at(0)
		changed = true
	return fresh


## Whether a newest-first read of at most [param limit] rows, which answered
## [param items], can see every notification stamped at the newest instant —
## the precondition for seeding from it.
##
## [b]False for a zero limit[/b], which sees nothing. [b]False when the page came
## back full and its oldest row shares the newest row's instant[/b]: rows past the
## page are no newer than its oldest, so they may still carry that instant, and
## seeding would record only the ones that fit — announcing the rest later as new
## although they were already waiting. A full page whose oldest row is older is
## complete at the newest instant, and so is any page that came back short.
##
## [b]False when there are rows but none has a readable timestamp[/b]: seeding
## then leaves no cutoff at all, which would announce everything later.
static func can_seed_from(items: Array, limit: int) -> bool:
	return _can_seed(_readable(items), items.size(), limit)


static func _can_seed(rows: Array, count: int, limit: int) -> bool:
	if limit < 1:
		return false
	if count == 0:
		return true
	if rows.is_empty():
		return false
	var newest: int = rows[0][0]
	var oldest: int = rows[0][0]
	for row in rows:
		newest = maxi(newest, row[0])
		oldest = mini(oldest, row[0])
	return count < limit or oldest != newest


## The notifications in [param items] whose timestamp can be read, as
## `[key, index, notification]` — so a read parses each timestamp once.
static func _readable(items: Array) -> Array:
	var rows: Array = []
	for index in items.size():
		var entry: Variant = items[index]
		if not (entry is FlockNotification):
			continue
		var key := timestamp_key((entry as FlockNotification).created_at)
		if key >= 0:
			rows.append([key, index, entry])
	return rows


## Moves the cutoff to the newest of [param rows], starting from [param cutoff]
## with its text and ids, keeping every id at that instant. Answers whether
## anything moved.
func _advance(rows: Array, cutoff: int, cutoff_text: String, cutoff_ids: Array[String]) -> bool:
	var newest := cutoff
	var newest_text := cutoff_text
	var newest_ids: Array[String] = []
	newest_ids.assign(cutoff_ids)
	for row in rows:
		var key: int = row[0]
		var notification: FlockNotification = row[2]
		if key > newest:
			newest = key
			newest_text = notification.created_at
			newest_ids.clear()
			newest_ids.append(notification.id)
		elif key == newest and not newest_ids.has(notification.id):
			newest_ids.append(notification.id)
	var moved := newest != cutoff or newest_ids.size() != cutoff_ids.size()
	newest_created_at = newest_text
	_ids_at_newest.assign(newest_ids)
	return moved


## A comparable key for one of the server's timestamps, in microseconds since the
## epoch, or -1 when [param text] is not a timestamp.
##
## Accepts the server's own naive form (`2026-09-12T19:33:37.408567`) and the
## common variants — a space for the `T`, any fraction up to nanoseconds, and a
## `Z` or numeric offset, which is applied. A timestamp with no zone is UTC,
## which is what the server sends.
static func timestamp_key(text: String) -> int:
	if _pattern == null:
		_pattern = RegEx.new()
		_pattern.compile(
			"^(\\d{4})-(\\d{2})-(\\d{2})[T ](\\d{2}):(\\d{2}):(\\d{2})"
			+ "(?:\\.(\\d{1,9}))?(Z|[+-]\\d{2}:?\\d{2})?$")
	var found := _pattern.search(text.strip_edges())
	if found == null:
		return -1

	var month := found.get_string(2).to_int()
	var day := found.get_string(3).to_int()
	var hour := found.get_string(4).to_int()
	var minute := found.get_string(5).to_int()
	var second := found.get_string(6).to_int()
	# Checked before the engine sees them: an out-of-range field is not a
	# timestamp, and the engine's conversion would otherwise print about it.
	if month < 1 or month > 12 or day < 1 or day > 31 \
			or hour > 23 or minute > 59 or second > 60:
		return -1

	var seconds := Time.get_unix_time_from_datetime_dict({
		"year": found.get_string(1).to_int(), "month": month, "day": day,
		"hour": hour, "minute": minute, "second": second,
	})

	var zone := found.get_string(8)
	if zone.length() > 1:
		var digits := zone.substr(1).replace(":", "")
		var offset := digits.substr(0, 2).to_int() * 3600 + digits.substr(2, 2).to_int() * 60
		seconds -= offset if zone.begins_with("+") else -offset

	var fraction := found.get_string(7)
	var micros := 0
	if not fraction.is_empty():
		micros = (fraction + "000000").substr(0, 6).to_int()
	return seconds * 1000000 + micros


## The persisted form.
func to_dict() -> Dictionary:
	return {
		"v": FORMAT_VERSION,
		"seeded": seeded,
		"newest_created_at": newest_created_at,
		"ids_at_newest": _ids_at_newest.duplicate(),
		"announced": _announced.duplicate(),
	}


## Reads a persisted mark back. Anything unusable — not an object, another
## version, or a seeded mark whose cutoff cannot be read — is an unseeded mark:
## that costs one silent seed, where a cutoff read as "nothing" would announce
## the whole inbox.
static func from_dict(stored: Variant) -> FlockNotificationWatermark:
	var mark := FlockNotificationWatermark.new()
	if typeof(stored) != TYPE_DICTIONARY:
		return mark
	var version: Variant = stored.get("v")
	if typeof(version) not in [TYPE_INT, TYPE_FLOAT] or int(version) != FORMAT_VERSION:
		return mark

	var newest: Variant = stored.get("newest_created_at")
	var text: String = newest if typeof(newest) == TYPE_STRING else ""
	var is_seeded: bool = stored.get("seeded") == true
	if is_seeded and not text.is_empty() and timestamp_key(text) < 0:
		return mark

	mark.seeded = is_seeded
	mark.newest_created_at = text
	mark._ids_at_newest.assign(_strings(stored.get("ids_at_newest")))
	mark._announced.assign(_strings(stored.get("announced")))
	return mark


## The strings in [param raw], or none when it is not an array.
static func _strings(raw: Variant) -> Array[String]:
	var out: Array[String] = []
	if typeof(raw) == TYPE_ARRAY:
		for entry in raw:
			if typeof(entry) == TYPE_STRING:
				out.append(entry)
	return out


func _to_string() -> String:
	return "FlockNotificationWatermark(%s)" % [
		("seeded at '%s' +%d, %d ahead" % [newest_created_at, _ids_at_newest.size(), _announced.size()])
			if seeded else "unseeded"]
