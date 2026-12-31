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
##     var summary: FlockResult = await Flock.notifications.get_summary().completed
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
## `offline_cache_enabled` off there is nowhere to keep it, and the first read
## after a restart is silent again.
##
## [b]Templates, scheduling and push tokens live here too.[/b] A game schedules a
## template by name — [method schedule_in] for "in four hours", [method schedule_at]
## for a fixed moment — lists what is pending with [method get_scheduled], and
## cancels with [method cancel_scheduled] or [method cancel_all_scheduled]. The
## server holds the schedules, so a reinstall or a second device sees the same
## list, and none of it is cached. A token the platform issued is registered with
## [method register_device_token]; [b]signing out unregisters every token the SDK
## registered for that player[/b], so the next player on a shared device is not sent
## the last one's pushes.
##
## [b]A cached answer is shared, so treat it as read-only.[/b] The models and lists
## a read hands back are the ones the cache holds, and the next read of the same
## thing answers them again.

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

## The most schedules one [method get_scheduled] page may hold — the server's own
## ceiling, so a larger limit is refused locally rather than spending a request on a
## `request.validation_failed`.
const MAX_SCHEDULE_PAGE := 100

## The most push tokens remembered for release at sign-out, [b]per player[/b]. A
## token the platform has rotated away is dead anyway, so a player's own oldest goes
## first — never another player's, which nothing could unregister without that
## player's session.
const MAX_TOKENS_PER_PLAYER := 8

const _TEMPLATE_LEAF := "notification_template"
const _KEY_TEMPLATES := "templates"
const _KEY_TEMPLATE_PREFIX := "template:"
const _DEVICE_STATE_LEAF := "notification_device"
const _KEY_DEVICE_TOKENS := "device_tokens"

## Player id -> [FlockNotificationWatermark], loaded from disk on first use.
var _watermarks: Dictionary = {}

## Whose count [member _last_unread_count] is. The edge is per player: without
## this, a second player whose count happened to equal the first player's would
## never be told it.
var _count_player_id: String = ""
var _last_unread_count: int = -1

## The player signed in as far as this provider has heard — from its own
## construction, `signed_in` and `sign_in_restored`, and nothing else.
## Remembered rather than read when the session ends, because `signed_out` and
## `sign_in_expired` are both delivered after the session has already been cleared.
var _signed_in_player_id: String = ""

## Player id -> how many writes have landed for them. A read remembers the number
## it started under; one that finishes under a later number was overtaken by a
## write, and what it carries predates it.
var _writes: Dictionary = {}

## The template catalogue read this launch, or null. Game content, not a player's,
## so it outlives a sign-out.
var _template_list: Variant = null

## Templates looked up by name this launch, keyed by [method _template_key].
var _templates_by_key: Dictionary = {}

## Player id -> how many schedules and cancels have landed for them. Part of every
## listing's in-flight key, so a listing asked for after a write never joins one the
## write overtook.
var _schedule_writes: Dictionary = {}

## Token -> {"player", "platform", "at"}: every token registered through the SDK on
## this device and not since unregistered, loaded on first use. [b]Keyed by token,
## not by player[/b] — the server keeps one row per token and moves it to whoever
## registered it last, so a player's later sign-out must never retire a token that
## now belongs to someone else.
var _device_tokens: Variant = null

## Where [member _device_tokens] is kept: the backend and API key this provider was
## built for. Worked out once, because the transport is shared with the client that
## replaces this one, and by then it names the new backend.
var _device_tokens_scope: String = ""

## Token -> how many registers and unregisters have started for it. A reply only
## changes what is remembered when nothing newer has started since.
var _token_ops: Dictionary = {}

## Player id -> every registration in flight for them. Sign-out waits for all of
## them, so a token registered a moment before signing out is still released.
var _registering: Dictionary = {}

## Player ids whose sign-out is releasing their tokens. A registration started then
## is refused: it would land after the release and never be unregistered.
var _releasing: Dictionary = {}


func _init(http: FlockHttpClient, session: FlockSession, events: FlockEvents,
		cache: FlockCache = null) -> void:
	super(http, session, events, cache)
	_device_tokens_scope = _device_state_scope()
	if _session != null:
		_signed_in_player_id = _session.player_id()
	if _events != null:
		_events.signed_in.connect(_on_signed_in)
		# A restored session raises no `signed_in`, so it is heard separately.
		_events.sign_in_restored.connect(_on_sign_in_restored)
		# Both end the player's session on this device, and an expired session
		# raises no `signed_out` — which is why it is listened for separately.
		_events.signed_out.connect(_on_session_ended)
		_events.sign_in_expired.connect(_on_session_ended)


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
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1:
		return FlockRequest._failed(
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
		return FlockRequest._failed(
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
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A notification id is required.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Marking a notification read")

	return _finish_write("mark_player_notification_read", {}, {"notification_id": notification_id},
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

	return _finish_write("mark_all_player_notifications_read", {}, {},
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


# ── Templates ────────────────────────────────────────────────────────────────

## Every active notification template this game can schedule.
##
## [b]No sign-in needed[/b]: the catalogue belongs to the game, which the API key
## identifies. A template switched off in the dashboard never appears.
##
## Kept in memory for the launch once the server has answered. It is snapshotted too,
## and the snapshot is served only while the server cannot be reached — [b]and never
## kept[/b], so the first read after connectivity returns asks the server rather than
## answering the offline copy for the rest of the launch. [b]A template authored in several locales appears once
## per locale[/b], sharing a name — the server sends nothing to tell them apart, so
## use [method get_template_by_name] when the locale matters.
##
## Completes with an [Array] of [FlockNotificationTemplate].
func get_templates() -> FlockRequest:
	if _template_list != null:
		return FlockRequest._succeeded(_template_list)
	var joined := _joining(_KEY_TEMPLATES)
	if joined != null:
		return joined
	var answered := {"live": false}
	var reading := _read_through(_template_scope(), _KEY_TEMPLATES,
		func() -> FlockRequest: return _send("get_notification_templates", null, {}, {}, false), answered)
	return _share(_KEY_TEMPLATES, _finish_read(reading, TYPE_ARRAY, func(rows: Array) -> Variant:
		var templates := FlockNotificationTemplate.list_from(rows)
		if answered["live"]:
			_template_list = templates
		return templates))


## One active template, by its exact name.
##
## [b]The match is exact[/b]: case and whitespace count and nothing is trimmed —
## measured, `" GameplayTest"` and `"GAMEPLAYTEST"` are both refused where
## `"GameplayTest"` is found. [param locale] picks one localisation; left empty, the
## server prefers English and otherwise the first locale on file.
##
## Kept in memory and snapshotted like [method get_templates] — only a live answer is
## kept.
## A name this game does not have fails with `notification_template.not_found`.
##
## Completes with a [FlockNotificationTemplate].
func get_template_by_name(template_name: String, locale: String = "") -> FlockRequest:
	if template_name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template name is required.")
	var key := _template_key(template_name, locale)
	if _templates_by_key.has(key):
		return FlockRequest._succeeded(_templates_by_key[key])
	var joined := _joining(key)
	if joined != null:
		return joined

	var query := {"name": template_name}
	if not locale.is_empty():
		query["locale"] = locale
	var answered := {"live": false}
	var reading := _read_through(_template_scope(), key,
		func() -> FlockRequest: return _send("get_notification_template_by_name", null, {}, query, false),
		answered)
	return _share(key, _finish_read(reading, TYPE_DICTIONARY, func(row: Dictionary) -> Variant:
		var template := FlockNotificationTemplate.from_dict(row)
		if template.id.is_empty():
			_discard_template(key)
			return _unreadable("notification template", "id")
		if answered["live"]:
			_templates_by_key[key] = template
		return template))


# ── Scheduling ───────────────────────────────────────────────────────────────

## Schedules [param template_name] to reach the signed-in player after
## [param delay_seconds] — the shape most reminders take, "energy is full in four
## hours".
##
## The same as [method schedule_at], measured from this device's clock at the moment
## of the call. Zero delivers on the server's next sweep; a negative delay is refused.
##
## Completes with a [FlockScheduledNotification] — the one the server created.
func schedule_in(template_name: String, delay_seconds: float, variables: Dictionary = {},
		channels: PackedStringArray = PackedStringArray(), locale: String = "") -> FlockRequest:
	if not is_finite(delay_seconds) or delay_seconds < 0.0:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A delay is a number of seconds from now, zero or more.")
	return schedule_at(template_name, _utc_string(Time.get_unix_time_from_system() + delay_seconds),
		variables, channels, locale)


## Schedules [param template_name] to reach the signed-in player at
## [param deliver_at_utc] — an ISO 8601 date and time such as `2027-01-31T18:00:00Z`,
## read as UTC when it carries no offset.
##
## [param variables] fill the template's placeholders; a whole number read back from
## JSON is sent as an integer, so it renders as `5` rather than `5.0`. Anything JSON
## cannot carry — an object, a vector, a number that is not finite — is refused locally.
## [param channels] picks from [constant FlockScheduledNotification.CHANNEL_IN_APP],
## [constant FlockScheduledNotification.CHANNEL_EMAIL] and
## [constant FlockScheduledNotification.CHANNEL_PUSH]; left empty, the template's own
## channels apply. [param locale] picks one localisation of the template.
##
## [b]The name is resolved to an id first[/b], so a name this game does not have fails
## with `notification_template.not_found` and schedules nothing. The id is remembered
## for the launch; if the template has since been deleted and recreated, the server's
## `request.not_found` makes the SDK look the name up again and send once more — safe,
## because nothing was created.
##
## [b]Never re-sent after an ambiguous failure[/b]: a second send is a second reminder,
## and the game only ever learns one id to cancel. After a timeout, read
## [method get_scheduled] to see whether it landed. Never queued while offline either
## — a reminder replayed later is a reminder at the wrong time.
##
## A time in the past is accepted and delivers on the server's next sweep. A player
## holds at most 100 pending schedules by default; past that, scheduling fails with
## `flock.rate_limited`.
##
## Completes with a [FlockScheduledNotification] — the one the server created.
func schedule_at(template_name: String, deliver_at_utc: String, variables: Dictionary = {},
		channels: PackedStringArray = PackedStringArray(), locale: String = "") -> FlockRequest:
	if template_name.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A template name is required.")
	if FlockNotificationWatermark.timestamp_key(deliver_at_utc) < 0:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"The delivery time must be an ISO 8601 date and time, like 2027-01-31T18:00:00Z.")
	if not FlockProviderBase._json_safe(variables):
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"Variables must be strings, finite numbers, booleans or null, or arrays and "
			+ "string-keyed dictionaries of those.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Scheduling a notification")

	var body := {"deliver_at": deliver_at_utc.strip_edges()}
	if not variables.is_empty():
		body["variables"] = FlockProviderBase._normalize(variables)
	if not channels.is_empty():
		body["channels"] = Array(channels)

	var out := FlockRequest.new()
	_when_done(get_template_by_name(template_name, locale), func(resolved: FlockResult) -> void:
		_send_schedule(out, player, template_name, locale, body, resolved, true))
	return out


## The signed-in player's schedules, as the server holds them — latest delivery first.
##
## [param status] is [constant FlockScheduledNotification.STATUS_PENDING],
## [constant FlockScheduledNotification.STATUS_DELIVERED] or
## [constant FlockScheduledNotification.STATUS_CANCELED], spelled exactly — the server
## refuses anything else with `request.validation_failed`. Left empty, the default, it
## is not sent and the server lists the pending ones. [param page] is 1-based and
## [param limit] runs from 1 to [constant MAX_SCHEDULE_PAGE]; both are checked locally.
##
## [b]Never cached[/b], because schedules change whenever one is made, cancelled or
## delivered — from any device. While the server is unreachable this fails.
##
## Completes with a [FlockScheduledNotificationPage].
func get_scheduled(status: String = "", page: int = 1, limit: int = MAX_SCHEDULE_PAGE) -> FlockRequest:
	if page < 1:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "Pages are numbered from 1.")
	if limit < 1 or limit > MAX_SCHEDULE_PAGE:
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"A page holds between 1 and %d schedules." % [MAX_SCHEDULE_PAGE])
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Listing scheduled notifications")

	var flight := "scheduled:g%d:%s:p%d:l%d" % [int(_schedule_writes.get(player, 0)), status, page, limit]
	var joined := _joining(flight)
	if joined != null:
		return joined
	return _share(flight, _finish_read(_list_scheduled(status, page, limit), TYPE_DICTIONARY,
		func(data: Dictionary) -> Variant: return _schedule_page(data)))


## Cancels one pending schedule.
##
## [b]`request.conflict` means it was no longer pending[/b] — already cancelled,
## already delivered, never issued, or another player's: the server answers all four
## the same way. A cancel retried after its reply was lost lands there too, because
## the first attempt had already cancelled it, so read [method get_scheduled] before
## reporting that one as a failure.
##
## Completes with the cancelled [FlockScheduledNotification].
func cancel_scheduled(scheduled_id: String) -> FlockRequest:
	if scheduled_id.strip_edges().is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, "A scheduled notification id is required.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Cancelling a scheduled notification")
	return _cancel_one(scheduled_id, player)


## Cancels every pending schedule the signed-in player has — on every device — and
## completes with how many this call cancelled.
##
## Works from the server's own list, cancelling in order and reading again while the
## server reports more. A schedule that stopped being pending in the meantime is
## skipped rather than failing the batch. A failure the server did not decide — a
## timeout, a dropped connection, a 500 — stops the walk and completes with that
## failure; what was already cancelled stays cancelled. Signing out or switching
## player mid-walk stops it too, so nothing is cancelled as the wrong player.
##
## Completes with an [int].
func cancel_all_scheduled() -> FlockRequest:
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Cancelling scheduled notifications")
	var out := FlockRequest.new()
	_cancel_all_round(out, player, 0)
	return out


# ── Push tokens ──────────────────────────────────────────────────────────────

## Registers a push token for the signed-in player, so notifications scheduled or
## sent on the push channel reach this device.
##
## [param token] is what the platform issued: the FCM registration token on Android or
## web, or the APNs device token on iOS as a hex string. [b]An iOS token that is not
## hex is refused locally[/b] — an FCM token filed under iOS is accepted by the server
## and then fails on every send without ever being retired. So is a token carrying any
## whitespace: the server would store the stray newline too, and it would never deliver.
##
## [param platform] is [constant FlockDeviceToken.PLATFORM_ANDROID],
## [constant FlockDeviceToken.PLATFORM_IOS] or [constant FlockDeviceToken.PLATFORM_WEB].
## Left empty it is taken from the running build, and refused on desktop and in the
## editor: a token filed under a guessed platform fails silently at delivery.
##
## Safe to repeat — the server keeps one row per token, and a token another player
## registered on this device moves to this one. Register again whenever the platform
## issues a new token. This SDK does not obtain tokens itself yet; pass the one your
## platform plugin gives you.
##
## [b]Signing out unregisters every token registered through the SDK for that
## player[/b], before the session is revoked. The SDK remembers them in the offline
## cache's state directory, so that survives a restart; with
## [member FlockConfig.offline_cache_enabled] off it lasts until the game closes. A
## session that expires rather than being signed out cannot unregister anything —
## the server needs a player's token to do it — so signing in as another player
## unregisters what earlier players left registered here. Registering while that player's
## sign-out is under way is refused with `flock.not_signed_in`, because the token could
## not be released. Tokens are remembered per backend and API key, so a game switching
## environment never sends one environment's tokens to another.
##
## Completes with the [FlockDeviceToken] the server stored.
func register_device_token(token: String, platform: String = "") -> FlockRequest:
	var problem := _token_problem(token)
	if not problem.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, problem)
	var filed_under := platform if not platform.is_empty() else FlockDeviceToken.platform_of_this_device()
	if filed_under.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"This build has no push service. Pass the platform explicitly (android, ios or web) "
			+ "for a token obtained elsewhere.")
	if not FlockDeviceToken.PLATFORMS.has(filed_under):
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"'%s' is not a push platform. Use android, ios or web." % [filed_under])
	if filed_under == FlockDeviceToken.PLATFORM_IOS and not FlockDeviceToken.is_apple_push_token(token):
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT,
			"An iOS token is the APNs device token as hex. An FCM registration token belongs "
			+ "under android or web.")
	var player := _player()
	if player.is_empty():
		return _require_sign_in("Registering a push token")
	if _releasing.has(player):
		return FlockRequest._failed(FlockError.NOT_SIGNED_IN,
			"This player is signing out, so a token registered now could not be released. "
			+ "Register it after the next sign-in.")

	# The game may register before the sign-in event reaches this provider.
	_release_tokens_of_earlier_players(player)
	# Still being released for the player who was here before: registered now, the
	# release could reach the server second and turn it off again.
	var releasing: FlockRequest = _released_for_the_next_player.get(token)
	if releasing != null and not releasing.is_done():
		var waiting := FlockRequest.new()
		_when_done(releasing, func(_result: FlockResult) -> void:
			if waiting.is_done():
				return
			if _player() != player:
				waiting._complete(FlockResult.fail(FlockError.CANCELLED,
					"The player signed out or changed before the push token was registered, so it was not."))
				return
			_when_done(register_device_token(token, platform),
				func(result: FlockResult) -> void: waiting._complete(result)))
		return waiting

	var op := _begin_token_op(token)
	var registering := FlockRequest.new()
	# A sign-out waits for the server's answer, not for the game's handle: a game that
	# cancels its handle has not stopped the server registering the token.
	var answered := _finish_read(_send("register_device_token", {"platform": filed_under, "token": token},
		{}, {}, true, 0, registering), TYPE_DICTIONARY,
		func(row: Dictionary) -> Variant:
			# The status proves the server holds the token for this player.
			if _token_op_is_latest(token, op):
				_remember_token(token, player, filed_under)
				# Answered after someone else signed in, whose sign-in found nothing to release.
				if not _player().is_empty() and _player() != player:
					_released_for_the_next_player[token] = _unregister(token)
			var stored := FlockDeviceToken.from_dict(row)
			if stored.id.is_empty():
				return _unreadable("device token", "id")
			return stored)
	_when_done(answered, func(result: FlockResult) -> void: registering._complete(result))
	_track_registering(player, answered)
	return registering


## Stops push delivery to [param token] for this game.
##
## Completes with a [bool]: true when the token was active and is now retired, false
## when it was never registered or already retired — so it is safe to repeat.
func unregister_device_token(token: String) -> FlockRequest:
	var problem := _token_problem(token)
	if not problem.is_empty():
		return FlockRequest._failed(FlockError.INVALID_ARGUMENT, problem)
	if _player().is_empty():
		return _require_sign_in("Unregistering a push token")
	return _unregister(token)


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

func _on_signed_in(info) -> void:
	var player: String = info.player_id if info is FlockAuthInfo else ""
	if player.is_empty() and _session != null:
		player = _session.player_id()
	# Deliberately no count reset here. _report_count() resets the edge whenever
	# the player it answers for changes, and _on_session_ended() resets it when a
	# session ends. A third reset here was redundant, and redundant defence is
	# what lets a deliberate break come back green.
	_signed_in_player_id = player
	_releasing.erase(player)
	_release_tokens_of_earlier_players(player)


func _on_sign_in_restored(restored) -> void:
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
	_registering.erase(departed)
	_releasing.erase(departed)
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
	_events._raise(_events.unread_count_changed, [count])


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
		_events._raise(_events.notification_received, [notification])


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
	var reading := _read_through(_cache_scope(player), key, fetch, answered)
	return _share(flight, _finish_read(reading, TYPE_DICTIONARY, func(data: Dictionary) -> Variant:
		var overtaken: bool = int(_writes.get(player, 0)) != generation
		var built: Variant = build.call(data, answered["live"] and not overtaken)
		if built is FlockResult or not _is_current(player) \
				or (overtaken and not key.begins_with(_KEY_INBOX_PREFIX)):
			_discard(player, key)
		return built))


## A write's answer, read as [method _finish_read] reads it, on a handle made first
## and handed to [method _send] as the call the game holds — or [param caller], when
## the game holds another: once the game cancels it, the write is not sent again
## after the player's token is renewed.
func _finish_write(endpoint_key: String, body: Variant, path_params: Dictionary,
		build: Callable, caller: FlockRequest = null) -> FlockRequest:
	var out := FlockRequest.new()
	var held_by_game := caller if caller != null else out
	_when_done(_finish_read(_send(endpoint_key, body, path_params, {}, true, 0, held_by_game),
			TYPE_DICTIONARY, build),
		func(result: FlockResult) -> void: out._complete(result))
	return out


func _discard(player: String, key: String) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_cache_scope(player), key)


# ── Internals: templates ─────────────────────────────────────────────────────

## `{version}/notification_template` — the game's catalogue, which belongs to no
## player, so a sign-out leaves it alone.
func _template_scope() -> String:
	var version := _http.game_version_id if _http != null else ""
	return "%s/%s" % [version if not version.is_empty() else "_", _TEMPLATE_LEAF]


## A name's key, hashed. Template names carry spaces, colons and slashes, and two
## different names must never share a snapshot file.
static func _template_key(template_name: String, locale: String) -> String:
	return _KEY_TEMPLATE_PREFIX + ("%s\n%s" % [template_name, locale]).sha256_text().substr(0, 40)


func _discard_template(key: String) -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_template_scope(), key)


## Forgets everything that could answer [param template_name] with an old id.
func _forget_template(template_name: String, locale: String) -> void:
	var key := _template_key(template_name, locale)
	_templates_by_key.erase(key)
	_template_list = null
	_forget_in_flight(key)
	if _cache != null and _cache.is_enabled():
		_cache.store().delete(_template_scope(), key)
		_cache.store().delete(_template_scope(), _KEY_TEMPLATES)


# ── Internals: scheduling ────────────────────────────────────────────────────

## Sends the schedule once [param resolved] has named the template, and re-resolves
## once — only once — when the server says the id it was given no longer exists.
func _send_schedule(out: FlockRequest, player: String, template_name: String, locale: String,
		body: Dictionary, resolved: FlockResult, may_reresolve: bool) -> void:
	# Cancelled while the template was read: the game was told nothing was scheduled.
	if out.is_done():
		return
	if not resolved.ok:
		out._complete(resolved)
		return
	# Resolving took a round trip. A write sent now goes out with whoever holds the
	# session, so a player who left in the meantime must not schedule as the next one.
	if not _is_current(player):
		out._complete(FlockResult.fail(FlockError.NOT_SIGNED_IN,
			"The player who scheduled this signed out before it was sent."))
		return
	var template: FlockNotificationTemplate = resolved.value
	var sending := body.duplicate()
	sending["template_id"] = template.id
	_when_done(_send("schedule_notification", sending, {}, {}, true, 0, out), func(sent: FlockResult) -> void:
		if not sent.ok and sent.error_code() == FlockError.REQUEST_NOT_FOUND and may_reresolve:
			_forget_template(template_name, locale)
			_when_done(get_template_by_name(template_name, locale), func(again: FlockResult) -> void:
				if again.ok and (again.value as FlockNotificationTemplate).id == template.id:
					# The name still resolves to the id the server refused: sending again
					# would be refused the same way.
					out._complete(sent)
					return
				_send_schedule(out, player, template_name, locale, body, again, false))
			return
		out._complete(_scheduled_from(player, sent)))


func _scheduled_from(player: String, sent: FlockResult) -> FlockResult:
	if not sent.ok:
		return sent
	_note_schedule_write(player)
	if typeof(sent.value) != TYPE_DICTIONARY:
		return FlockResult.fail(FlockError.INVALID_RESPONSE,
			"The server's answer did not carry the expected object.")
	var scheduled := FlockScheduledNotification.from_dict(sent.value)
	if scheduled.id.is_empty():
		return _unreadable("schedule", "id")
	return FlockResult.success(scheduled)


func _note_schedule_write(player: String) -> void:
	_schedule_writes[player] = int(_schedule_writes.get(player, 0)) + 1


func _list_scheduled(status: String, page: int, limit: int) -> FlockRequest:
	var query := {"page": page, "limit": limit}
	if not status.is_empty():
		query["status"] = status
	return _send("list_scheduled_notifications", null, {}, query, true)


## A listing, or a refusal when the page lacks what a listing exists for.
static func _schedule_page(data: Dictionary) -> Variant:
	if typeof(data.get("items")) != TYPE_ARRAY:
		return _unreadable("scheduled notification list", "items")
	for member in ["total", "page", "limit"]:
		if FlockEnvelope.count_in(data, member) < 0:
			return _unreadable("scheduled notification list", member)
	return FlockScheduledNotificationPage.from_dict(data)


## One read of the pending list, then its cancels in order.
func _cancel_all_round(out: FlockRequest, player: String, cancelled: int) -> void:
	if not _is_current(player):
		out._complete(_walk_abandoned(cancelled))
		return
	var listing := _finish_read(
		_list_scheduled(FlockScheduledNotification.STATUS_PENDING, 1, MAX_SCHEDULE_PAGE),
		TYPE_DICTIONARY, func(data: Dictionary) -> Variant: return _schedule_page(data))
	_when_done(listing, func(listed: FlockResult) -> void:
		if not listed.ok:
			out._complete(listed)
			return
		var page: FlockScheduledNotificationPage = listed.value
		var ids: Array[String] = []
		for scheduled in page.items:
			if not scheduled.id.is_empty():
				ids.append(scheduled.id)
		if ids.is_empty():
			out._complete(FlockResult.success(cancelled))
			return
		_cancel_all_step(out, player, ids, 0, cancelled, 0, page.total > ids.size()))


## Cancels [param ids] one at a time. [param progress] counts this round's cancels, so
## a round that cancelled nothing ends the walk instead of reading the same list again.
func _cancel_all_step(out: FlockRequest, player: String, ids: Array[String], index: int,
		cancelled: int, progress: int, more: bool) -> void:
	# Cancelled by the game: nothing more is cancelled for it.
	if out.is_done():
		return
	if index >= ids.size():
		if more and progress > 0:
			_cancel_all_round(out, player, cancelled)
		else:
			out._complete(FlockResult.success(cancelled))
		return
	if not _is_current(player):
		out._complete(_walk_abandoned(cancelled))
		return
	_when_done(_cancel_one(ids[index], player, out), func(result: FlockResult) -> void:
		if result.ok:
			_cancel_all_step(out, player, ids, index + 1, cancelled + 1, progress + 1, more)
		elif result.error != null and result.error.is_permanently_refused():
			# No longer pending — delivered, cancelled elsewhere, or gone. Not this
			# call's to report.
			_cancel_all_step(out, player, ids, index + 1, cancelled, progress, more)
		else:
			out._complete(result))


## One cancel. [param caller] is the call a game holds for it when that is not the
## handle this returns: [method cancel_all_scheduled]'s, for each cancel of its walk.
func _cancel_one(scheduled_id: String, player: String, caller: FlockRequest = null) -> FlockRequest:
	return _finish_write("cancel_scheduled_notification", null, {"scheduled_id": scheduled_id},
		func(row: Dictionary) -> Variant:
			# What the cancel made stale follows the status, not the body.
			_note_schedule_write(player)
			var cancelled := FlockScheduledNotification.from_dict(row)
			if cancelled.id.is_empty():
				return _unreadable("cancel", "id")
			return cancelled, caller)


static func _walk_abandoned(cancelled: int) -> FlockResult:
	return FlockResult.fail(FlockError.NOT_SIGNED_IN,
		"The player changed while cancelling; %d schedule(s) had been cancelled." % [cancelled])


# ── Internals: push tokens ───────────────────────────────────────────────────

## Unregisters every token the SDK registered for the signed-in player, in turn, and
## completes when all have answered. Never fails: a sign-out must not be vetoed by a
## token the server could not be told about, which stays remembered for next time.
##
## Called by [method FlockAuthProvider.sign_out] while the player is still signed in —
## the server needs their token to unregister anything. Waits for every registration
## still in flight first, so a token registered a moment before signing out is released
## too, and refuses new ones from here on (see [member _releasing]).
func _release_device_tokens() -> FlockRequest:
	var player := _player()
	if player.is_empty():
		return FlockRequest._succeeded(0)
	_releasing[player] = true
	var out := FlockRequest.new()
	var sign_in := _session._sign_in_number()
	_after_registrations(player, func() -> void: _release_step(out, _tokens_of(player), 0, 0, sign_in))
	return out


## Tokens being released because another player signed in: token -> the call doing it.
var _released_for_the_next_player: Dictionary = {}

## The sign-in [method _release_tokens_of_earlier_players] last ran for.
var _released_for_sign_in: int = 0


## Unregisters every token this device registered for anyone but [param player], who has
## just signed in: a player who left without signing out would have their pushes shown
## here. The server takes it from any player of the game. One that fails stays
## remembered, for the next sign-in.
func _release_tokens_of_earlier_players(player: String) -> void:
	if player.is_empty() or _player() != player or _released_for_sign_in == _session._sign_in_number():
		return
	_released_for_sign_in = _session._sign_in_number()
	for token in _tokens().keys():
		if str(_tokens()[token].get("player")) != player:
			_released_for_the_next_player[token] = _unregister(token)


## Runs [param then] once no registration for [param player] is still unanswered.
##
## A registration that has completed has already remembered its token — that happens
## before its handle completes — so only unfinished ones are waited for, which is also
## what keeps this from calling itself forever on a handle that is done but not yet
## released from [member _registering].
func _after_registrations(player: String, then: Callable) -> void:
	for request in _registering.get(player, []):
		if not (request as FlockRequest).is_done():
			_when_done(request, func(_result: FlockResult) -> void: _after_registrations(player, then))
			return
	then.call()


## Why [param token] cannot be sent, or empty. Tokens never contain whitespace, and a
## token that does would be stored exactly as sent and never deliver.
static func _token_problem(token: String) -> String:
	if token.is_empty():
		return "A device token is required."
	for blank in [" ", "\t", "\n", "\r"]:
		if token.contains(blank):
			return ("A device token never contains whitespace; this one would be stored as sent "
				+ "and never deliver. Pass it exactly as the platform issued it.")
	return ""


## Stops early when someone signed in since the release began: the rest would go out
## under their bearer and could retire a token they have just registered. What is left
## stays remembered, for that player's next sign-out.
func _release_step(out: FlockRequest, tokens: Array[String], index: int, released: int,
		sign_in: int) -> void:
	if index >= tokens.size() or _session._sign_in_number() != sign_in:
		out._complete(FlockResult.success(released))
		return
	_when_done(_unregister(tokens[index]), func(result: FlockResult) -> void:
		_release_step(out, tokens, index + 1, released + (1 if result.ok else 0), sign_in))


func _unregister(token: String) -> FlockRequest:
	var op := _begin_token_op(token)
	return _finish_write("unregister_device_token", {"token": token}, {},
		func(data: Dictionary) -> Variant:
			# The status proves the server no longer delivers to it, whoever held it.
			if _token_op_is_latest(token, op):
				_forget_token(token)
			var deactivated: Variant = data.get("deactivated")
			if typeof(deactivated) != TYPE_BOOL:
				return _unreadable("unregister", "deactivated")
			return deactivated)


func _begin_token_op(token: String) -> int:
	var op := int(_token_ops.get(token, 0)) + 1
	_token_ops[token] = op
	return op


func _token_op_is_latest(token: String, op: int) -> bool:
	return int(_token_ops.get(token, 0)) == op


func _track_registering(player: String, request: FlockRequest) -> void:
	if request.is_done():
		return
	var pending: Array = _registering.get(player, [])
	pending.append(request)
	_registering[player] = pending
	request.completed.connect(func(_result: FlockResult) -> void:
		var still: Array = _registering.get(player, [])
		still.erase(request)
		if still.is_empty():
			_registering.erase(player), CONNECT_ONE_SHOT)


## `_state/notification_device/{backend}` — outside every version, belonging to the
## device rather than to a player, and to one backend and API key: a token registered
## against one environment means nothing to another, and must not be sent to it at
## sign-out.
func _device_state_scope() -> String:
	var backend := "_"
	if _http != null:
		backend = ("%s\n%s" % [_http.api_url, _http.api_key]).sha256_text().substr(0, 16)
	return "%s/%s/%s" % [FlockSnapshotStore.STATE_SCOPE, _DEVICE_STATE_LEAF, backend]


func _tokens() -> Dictionary:
	if _device_tokens != null:
		return _device_tokens
	var loaded := {}
	if _cache != null and _cache.is_enabled():
		var stored := _cache.store().read(_device_tokens_scope, _KEY_DEVICE_TOKENS)
		if stored.found and typeof(stored.data) == TYPE_DICTIONARY:
			for token in stored.data:
				var entry: Variant = stored.data[token]
				if typeof(token) == TYPE_STRING and typeof(entry) == TYPE_DICTIONARY \
						and typeof(entry.get("player")) == TYPE_STRING:
					loaded[token] = entry
	_device_tokens = loaded
	return loaded


func _save_tokens() -> void:
	if _cache != null and _cache.is_enabled():
		_cache.store().write(_device_tokens_scope, _KEY_DEVICE_TOKENS, _tokens())


func _tokens_of(player: String) -> Array[String]:
	var owned: Array[String] = []
	var remembered := _tokens()
	for token in remembered:
		if str(remembered[token].get("player")) == player:
			owned.append(token)
	return owned


func _remember_token(token: String, player: String, platform: String) -> void:
	var remembered := _tokens()
	remembered[token] = {"player": player, "platform": platform, "at": Time.get_unix_time_from_system()}
	var owned := _tokens_of(player)
	while owned.size() > MAX_TOKENS_PER_PLAYER:
		var oldest := owned[0]
		for key in owned:
			if float(remembered[key].get("at", 0.0)) < float(remembered[oldest].get("at", 0.0)):
				oldest = key
		remembered.erase(oldest)
		owned.erase(oldest)
	_save_tokens()


func _forget_token(token: String) -> void:
	var remembered := _tokens()
	if remembered.erase(token):
		_save_tokens()


static func _utc_string(unix_time: float) -> String:
	var whole := int(floor(unix_time))
	var millis := clampi(int((unix_time - whole) * 1000.0), 0, 999)
	return "%s.%03dZ" % [Time.get_datetime_string_from_unix_time(whole, false), millis]
