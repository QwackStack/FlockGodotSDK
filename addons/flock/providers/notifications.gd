class_name FlockNotificationProvider
extends FlockProviderBase

## The signed-in player's notification inbox — reached as `Flock.notifications`.
##
## [codeblock]
## func _ready() -> void:
##     Flock.events.unread_count_changed.connect(func(count): badge.text = str(count))
##     Flock.events.notification_received.connect(func(n): toast(n.title))
##
## func refresh_bell() -> void:
##     var summary := await Flock.notifications.get_summary().completed
##     if summary.ok:
##         for n in summary.value.items:
##             preview(n)
##
## func open(n: FlockNotification) -> void:
##     await Flock.notifications.mark_read(n.id).completed
## [/codeblock]
##
## [b]Every call needs a signed-in player.[/b] An inbox belongs to exactly one, so
## a signed-out call fails locally with `flock.not_signed_in` rather than spending
## a request the server would answer with a 401.
##
## [b]Nothing polls.[/b] The routes are metered, so the game decides when to
## refresh — [method get_summary] is the cheapest way to do it, one call for the
## count and the newest few. Both events ride the reads the game makes:
##
## - [signal FlockEvents.unread_count_changed] carries a count the server just
##   reported, from [method get_unread_count], [method get_summary] and
##   [method mark_all_read] (which reports 0 — it has one possible outcome). It is
##   edge-triggered per player, so a repeated refresh is silent while a different
##   player's first count is always reported. [b]A count served from the offline
##   cache is returned but not raised[/b]: it is an old answer, and raising it
##   would repaint a badge with mail that may no longer exist.
## - [signal FlockEvents.notification_received] fires once per notification the SDK
##   has not surfaced before, oldest first, from [method get_inbox] and
##   [method get_summary]. "Received" means first seen by a read: there is no
##   realtime channel, and a push wakes the operating system rather than the game.
##   [b]A player's first read is silent[/b], so an inbox that already holds mail
##   does not arrive as a burst, and a burst larger than one read is announced as
##   later reads reach it — see [FlockNotificationWatermark] for the rules.
##
## [b]Reads are cached per player; writes are never cached and never queued.[/b]
## The inbox, the count and the summary are snapshotted under a scope that names
## the player, and served only while the server cannot be reached — so a
## notifications screen shows the last-known list on a plane, and one player's
## mail can never be served to the next on a shared device. A read receipt is the
## opposite: replayed an hour later it would mark messages the player never saw,
## so [method mark_read] and [method mark_all_read] fail while unreachable.
##
## Marking read drops this player's cached count and summaries, which it has just
## made wrong; marking everything read also caches a count of 0. [b]A count or a
## summary already on its way when a write lands is overtaken[/b]: its caller gets
## the answer it asked for, but that answer predates the write, so it is neither
## raised nor cached — and a call made after the write never joins it. Signing out
## — or a session the server expired — drops the departing player's cached inbox,
## including a read that lands after it.
##
## [b]An answer missing the count it exists for is refused[/b] with
## `flock.invalid_response` rather than read as 0: a badge cleared by a number the
## server never sent is the one thing this surface must not do.
##
## [b]The seen-watermark is state, not cache.[/b] It lives under
## [constant FlockSnapshotStore.STATE_SCOPE], so with the offline cache on (the
## default) neither [method clear_cache] nor a build shipping a new game version
## can make old notifications arrive again — or swallow new ones. With
## `enable_offline_cache` off there is nowhere to keep it, and the first read
## after a restart is silent again.

## First segment of every cache scope this provider writes, after the version.
const _SCOPE_LEAF := "notification"

## The feature's segment under [constant FlockSnapshotStore.STATE_SCOPE].
const _STATE_LEAF := "notification"

const _KEY_WATERMARK := "seen_watermark"
const _KEY_UNREAD := "unread_count"

## What every cached inbox page's key begins with. Marking read keeps these —
## a stale read flag on a page shown offline is a smaller lie than a stale count,
## which drives a badge — and drops everything else in the player's scope.
const _KEY_INBOX_PREFIX := "inbox:"

## The page size [method get_inbox] asks for when none is given. Sent explicitly,
## because the server's own default is 10.
const DEFAULT_PAGE_SIZE := 50

## How many notifications [method get_summary] previews when no limit is given.
const DEFAULT_SUMMARY_SIZE := 10

## Player id -> [FlockNotificationWatermark], loaded from disk on first use.
var _watermarks: Dictionary = {}

## Whose count [member _last_unread_count] is. The edge is per player: without
## this, a second player whose count happened to equal the first player's would
## never be told it.
var _count_player_id: String = ""
var _last_unread_count: int = -1

## The player signed in as far as this provider has heard — from its own
## construction, `authenticated` and `session_restored`, and nothing else.
## Remembered rather than read when the session ends, because `logged_out` and
## `auth_expired` are both delivered after the session has already been cleared.
var _signed_in_player_id: String = ""

## Player id -> how many writes have landed for them. A read remembers the number
## it started under; one that finishes under a later number was overtaken by a
## write, and what it carries predates it.
var _writes: Dictionary = {}


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null) -> void:
	super(http, session, events, cache)
	if _session != null:
		_signed_in_player_id = _session.player_id()
	if _events != null:
		_events.authenticated.connect(_on_authenticated)
		# A restored session raises no `authenticated`, so it is heard separately.
		_events.session_restored.connect(_on_session_restored)
		# Both end the player's session on this device, and an expired session
		# raises no `logged_out` — which is why it is listened for separately.
		_events.logged_out.connect(_on_session_ended)
		_events.auth_expired.connect(_on_session_ended)


## One page of the inbox, newest first.
##
## [param unread_only] leaves out notifications already read. [param page] is
## 1-based and [param limit] at least 1 — both are checked locally, because the
## server answers `page=0` with a 500, and `limit=0` with an empty page that reads
## exactly like an empty inbox.
##
## Completes with a [FlockNotificationPage].
func get_inbox(unread_only: bool = false, page: int = 1, limit: int = DEFAULT_PAGE_SIZE) -> FlockRequest:
	if page < 1:
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A page must hold at least one notification.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Reading the inbox")

	var query := {"page": page, "limit": limit}
	# Omitted rather than sent as false, per the wire convention.
	if unread_only:
		query["unread_only"] = true

	return _read(player, "%sp%d:l%d:u%d" % [_KEY_INBOX_PREFIX, page, limit, 1 if unread_only else 0],
		func() -> FlockRequest:
			return _send("get_player_notifications", null, {}, query, true),
		func(data: Dictionary, _live: bool) -> Variant:
			var inbox := FlockNotificationPage.from_dict(data)
			# Only the first page, unfiltered, holds the newest rows with nothing
			# left out — the only kind of read that may seed or move the watermark.
			_announce(player, inbox.items, limit, page == 1 and not unread_only)
			return inbox)


## How many notifications the player has not read. The cheapest call for a badge.
##
## Completes with an [int]. An answer carrying no count fails with
## `flock.invalid_response`.
func get_unread_count() -> FlockRequest:
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Reading the unread count")

	return _read(player, _KEY_UNREAD,
		func() -> FlockRequest:
			return _send("get_player_unread_count", null, {}, {}, true),
		func(data: Dictionary, live: bool) -> Variant:
			var count := FlockEnvelope.count_in(data, "count")
			if count < 0:
				return _unreadable("unread count", "count")
			if live:
				_report_count(player, count)
			return count)


## The unread count and the newest notifications in one call — the bell-icon
## payload, and the cheapest way to keep both current.
##
## [param limit] caps the preview, not the count. Zero is allowed and answers the
## count with no rows; a negative limit is refused, because the server 500s on it.
##
## Completes with a [FlockNotificationSummary]. An answer carrying no unread count
## fails with `flock.invalid_response`.
func get_summary(limit: int = DEFAULT_SUMMARY_SIZE) -> FlockRequest:
	if limit < 0:
		return FlockRequest.failed(
			FlockError.INVALID_ARGUMENT, "A summary cannot preview a negative number of notifications.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Reading the notification summary")

	return _read(player, "summary:l%d" % [limit],
		func() -> FlockRequest:
			return _send("get_player_notification_summary", null, {}, {"limit": limit}, true),
		func(data: Dictionary, live: bool) -> Variant:
			if FlockEnvelope.count_in(data, "unread_count") < 0:
				return _unreadable("notification summary", "unread_count")
			var summary := FlockNotificationSummary.from_dict(data)
			# The summary's rows are the inbox's first page, read or not, so they
			# are as complete as an unfiltered first page of the same size.
			_announce(player, summary.items, limit, true)
			if live:
				_report_count(player, summary.unread_count)
			return summary)


## Marks one notification read.
##
## [b]Already read is a success, not an error[/b], and the server keeps the
## original `read_at` rather than restamping it — so this is safe to retry.
##
## Does not report a new unread count: the server does not send one here, so
## refresh with [method get_unread_count] or [method get_summary]. The cached
## count and summaries are dropped, since they now overstate what is unread, and a
## count or summary already on its way is overtaken.
##
## An id this player does not own answers `request.not_found`.
##
## Completes with the updated [FlockNotification].
func mark_read(notification_id: String) -> FlockRequest:
	if notification_id.strip_edges().is_empty():
		return FlockRequest.failed(FlockError.INVALID_ARGUMENT, "A notification id is required.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Marking a notification read")

	return _finish_read(
		_send("mark_player_notification_read", {}, {"notification_id": notification_id}, {}, true),
		TYPE_DICTIONARY,
		func(data: Dictionary) -> Variant:
			_note_write(player)
			_drop_counts(player)
			return FlockNotification.from_dict(data))


## Marks every unread notification read.
##
## Reports [signal FlockEvents.unread_count_changed] with 0 on success, since that
## is the only possible outcome, and caches that 0 — so an offline read after it
## cannot bring the old number back.
##
## [b]The count is informational.[/b] A retry after a reply that was lost in
## transit answers 0, because the first attempt had already marked everything —
## the inbox ends up in the same state either way.
##
## Completes with an [int] — how many notifications were marked. A success whose
## body carries no such number still clears the badge, because the server did
## mark everything, but completes with `flock.invalid_response`.
func mark_all_read() -> FlockRequest:
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Marking every notification read")

	return _finish_read(
		_send("mark_all_player_notifications_read", {}, {}, {}, true),
		TYPE_DICTIONARY,
		func(data: Dictionary) -> Variant:
			# What the write made wrong follows the status, which says the server
			# marked everything; only the number follows the body.
			_note_write(player)
			_drop_counts(player)
			if _is_current(player) and _cache != null and _cache.is_enabled():
				_cache.put(_cache_scope(player), _KEY_UNREAD, {"count": 0})
			_report_count(player, 0)
			var updated := FlockEnvelope.count_in(data, "updated")
			if updated < 0:
				return _unreadable("mark-all-read", "updated")
			return updated)


# ── Cache ────────────────────────────────────────────────────────────────────

## Drops [b]the signed-in player's[/b] cached inbox, count and summary, so the
## next read cannot be answered from an old snapshot.
##
## Deliberately narrow. It never touches another player's cache on a shared
## device, and never the seen-watermark, which is state: dropping that would
## re-announce the whole inbox or swallow what arrives next. Signed out, there is
## no player to clear for, and it does nothing.
##
## Signing out already clears the departing player's cache; this is for a game
## that wants a fresh read without signing out.
func clear_cache() -> void:
	_in_flight.clear()
	var player := _player()
	if not player.is_empty():
		_delete_cache(player)


# ── Internals: events ────────────────────────────────────────────────────────

func _on_authenticated(info) -> void:
	var player: String = info.player_id if info is FlockAuthInfo else ""
	if player.is_empty() and _session != null:
		player = _session.player_id()
	# Deliberately no count reset here. _report_count() resets the edge whenever
	# the player it answers for changes, and _on_session_ended() resets it when a
	# session ends. A third reset here was redundant, and redundant defence is
	# what lets a deliberate break come back green.
	_signed_in_player_id = player


func _on_session_restored(restored) -> void:
	if restored == true and _session != null:
		_signed_in_player_id = _session.player_id()


## Signed out, or the server expired the session: either way the player has left
## this device, so their cached inbox goes and the count edge starts over — a
## player who signs straight back in is told their count again.
func _on_session_ended() -> void:
	var departed := _signed_in_player_id
	_signed_in_player_id = ""
	_count_player_id = ""
	_last_unread_count = -1
	_in_flight.clear()
	if not departed.is_empty():
		_delete_cache(departed)


## Reports a count the server just sent, when it moved.
##
## Ignored when [param player] is no longer the one signed in: a reply that lands
## after a sign-out or a switch answers for someone else.
func _report_count(player: String, count: int) -> void:
	if _events == null or not _is_current(player):
		return
	if player != _count_player_id:
		_count_player_id = player
		_last_unread_count = -1
	if count == _last_unread_count:
		return
	_last_unread_count = count
	_events.raise(_events.unread_count_changed, [count])


## Raises [signal FlockEvents.notification_received] for whatever in
## [param items] is new to [param player]'s watermark.
##
## [param limit] and [param contiguous] describe the read, and decide whether it
## may seed or move the watermark — see [method FlockNotificationWatermark.observe].
##
## [b]The watermark is saved before anything is raised[/b], so a handler that
## misbehaves cannot make the same notification arrive twice. A served-from-cache
## read goes through here too: the watermark decides novelty, not where the rows
## came from.
func _announce(player: String, items: Array, limit: int, contiguous: bool) -> void:
	if _events == null or not _is_current(player):
		return
	var mark := _watermark_for(player)
	var fresh := mark.observe(items, limit, contiguous)
	if mark.changed:
		_save_watermark(player, mark)
	for notification in fresh:
		_events.raise(_events.notification_received, [notification])


# ── Internals: scopes and state ──────────────────────────────────────────────

## The signed-in player, or empty.
func _player() -> String:
	return _session.player_id() if _session != null else ""


## Whether [param player] is still the one signed in.
func _is_current(player: String) -> bool:
	return _session != null and not player.is_empty() and player == _session.player_id()


## Records that a write landed for [param player], overtaking every count and
## summary read already on its way.
func _note_write(player: String) -> void:
	_writes[player] = int(_writes.get(player, 0)) + 1


## A failed result for an answer that lacks the [param member] it exists for.
static func _unreadable(what: String, member: String) -> FlockResult:
	return FlockResult.fail(FlockError.INVALID_RESPONSE,
		"The server's %s answer carried no usable `%s`." % [what, member])


## `{version}/notification/{player}` — this player's cached reads. The player is
## in the scope rather than the key, because a scope is the store's unit of
## deletion: dropping one player's cache is then a directory delete that cannot
## reach another player's.
func _cache_scope(player: String) -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s/%s" % [version if not version.is_empty() else "_", _SCOPE_LEAF, player]


## `_state/notification/{player}` — outside every version, so a new build cannot
## prune it.
func _state_scope(player: String) -> String:
	return "%s/%s/%s" % [FlockSnapshotStore.STATE_SCOPE, _STATE_LEAF, player]


func _delete_cache(player: String) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope(_cache_scope(player))


## Drops [param player]'s cached count and summaries, keeping the inbox pages.
func _drop_counts(player: String) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().delete_scope_except(_cache_scope(player), [_KEY_INBOX_PREFIX])


func _watermark_for(player: String) -> FlockNotificationWatermark:
	if _watermarks.has(player):
		return _watermarks[player]
	var mark := FlockNotificationWatermark.new()
	if _cache != null and _cache.is_enabled():
		var stored := _cache.store().read(_state_scope(player), _KEY_WATERMARK)
		if stored.found:
			mark = FlockNotificationWatermark.from_dict(stored.data)
	_watermarks[player] = mark
	return mark


## Persists [param mark]. With caching disabled there is nowhere to keep it: the
## events still fire this launch, and the first read after a restart seeds again
## silently.
func _save_watermark(player: String, mark: FlockNotificationWatermark) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().write(_state_scope(player), _KEY_WATERMARK, mark.to_dict())


# ── Internals: requests ──────────────────────────────────────────────────────

## A cached read under [param player]'s scope, coalesced while in flight.
##
## [param build] takes the payload and whether it is the server's answer
## [i]now[/i] — false when the offline cache answered, and false when a write
## landed while the read was on its way, which is what keeps an old count from
## being raised as though the server had just sent it. The fetch is wrapped to
## learn whether it was made at all, because only the fetch knows.
##
## [b]The in-flight key carries the write count[/b], so a call made after a write
## starts a fresh read instead of joining one the write overtook.
##
## [b]What must not stay on disk is removed again.[/b] The cache writes a
## successful read through before [param build] runs, so this discards the
## snapshot when the reply outlived its player, when a write overtook a count or a
## summary, or when [param build] refused the answer as unreadable.
func _read(player: String, key: String, fetch: Callable, build: Callable) -> FlockRequest:
	var generation: int = _writes.get(player, 0)
	var flight := "%d|%s" % [generation, key]
	var joined := _joining(flight)
	if joined != null:
		return joined
	var answered := {"live": false}
	var tracked := func() -> FlockRequest:
		var request: FlockRequest = fetch.call()
		_when_done(request, func(result: FlockResult) -> void: answered["live"] = result.ok)
		return request
	var reading := _cache.read_through(_cache_scope(player), key, tracked) if _cache != null else tracked.call()
	return _share(flight, _finish_read(reading, TYPE_DICTIONARY, func(data: Dictionary) -> Variant:
		var overtaken: bool = int(_writes.get(player, 0)) != generation
		var built: Variant = build.call(data, answered["live"] and not overtaken)
		if built is FlockResult or not _is_current(player) \
				or (overtaken and not key.begins_with(_KEY_INBOX_PREFIX)):
			_discard(player, key)
		return built))


func _discard(player: String, key: String) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_cache_scope(player), key)
