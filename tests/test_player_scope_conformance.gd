extends RefCounted

## Player-scope conformance — every read that answers for "the signed-in player".
##
## [b]Why a conformance suite, not more per-provider tests.[/b] The defects that
## reached review on the notification inbox all sat at the same kind of crossing:
## a session changing underneath data that belongs to one player — a sign-out, an
## expiry, a switch, a reply still in flight, a relaunch over the same disk. Each
## provider's own suite tests what that provider's author thought of. This one
## runs [b]every[/b] player-scoped read through the [b]same[/b] transitions, so a
## provider cannot pass by not having been thought about.
##
## Invariants, identical for every spec:
##
## - [b]I1[/b] After sign-out, expiry, or a switch without signing out, player B is
##   never answered with player A's data — unreachable or online.
## - [b]I2[/b] A call made as B never joins a request A still has in flight, and
##   A's reply landing after the switch is never served to B afterwards.
## - [b]I3[/b] A relaunch over the same disk never serves A's data to B.
## - [b]I4[/b] With caching off, the read still answers — and no provider reaches
##   for the snapshot store without first asking whether the cache is on.
## - [b]I5[/b] A build shipping a new game version does not serve A the previous
##   version's cached answer.
## - [b]I6[/b] (a spec that declares it clears on session end) sign-out and expiry
##   leave none of A's data on disk outside the state scope — including a reply
##   that lands after the sign-out.
##
## [b]The coverage scan is what makes it binding.[/b] Any provider whose code reads
## the session must have a spec here or a stated exemption, and an exemption whose
## provider no longer reads the session fails as stale. A new player-scoped
## provider cannot ship without deciding which.

const AuthSuite := preload("res://tests/test_auth.gd")
const ShopSuite := preload("res://tests/test_shop.gd")

const ROOT := "user://flock_test/conformance"

## The two players every scenario switches between. Their ids are the markers:
## each fixture answers with the id of the player the routes were set up for.
const A := "01M0CONFORMANCEPLAYERA0000"
const B := "01M0CONFORMANCEPLAYERB0000"

## Providers that read the session but have no player-scoped READ to conform,
## each with the reason. Deleting a reason here is a decision, not a cleanup.
const EXEMPT := {
	"auth.gd": "it IS the session: every transition is its own behaviour, covered by the A1-A5 suites",
	"analytics.gd": "records and never reads player data back; attribution across sign-in and sign-out is covered by the C2/C3 suite",
	"store.gd": "reads only through shop.get_purchase and shop.get_purchases, both specified here; every sign-in change under a checkout being read is the web checkout suite's",
	"commands.gd": "writes only; its per-player queue and the mid-flush player switch are covered by the P4 suite",
}

## What marks a method as reading the signed-in player.
const PLAYER_MARKERS := ["_player()", "_session.player_id()", "_session.is_signed_in()", "_require_sign_in("]

## Public methods that read the signed-in player but are not player-scoped READS,
## each with its reason. [b]Checked per method, not per file[/b]: a provider already
## carrying one spec said nothing about the next read added to it — removing the
## `notifications.get_scheduled` spec stayed green until this existed.
const METHOD_EXEMPT := {
	"notifications.mark_read": "a write: never cached, queued or coalesced; what it does to reads in flight is the N1 suite's",
	"notifications.mark_all_read": "a write: never cached, queued or coalesced; what it does to reads in flight is the N1 suite's",
	"notifications.clear_cache": "not a read: it clears only the signed-in player's scope, covered by the N1 suite",
	"notifications.schedule_at": "a write: never cached or queued; a player leaving while the name resolves is the N2 suite's",
	"notifications.schedule_in": "a write that delegates to schedule_at, covered by the N2 suite",
	"notifications.cancel_scheduled": "a write: never cached or queued, covered by the N2 suite",
	"notifications.cancel_all_scheduled": "a write that walks the server's list; a player switch mid-walk is the N2 suite's",
	"notifications.register_device_token": "a write: which player a token is remembered for, across a switch and a sign-out, is the N2 suite's",
	"notifications.unregister_device_token": "a write, covered by the N2 suite",
	"shop.purchase": "a write: never cached, queued or coalesced, covered by the P5 suite",
	"shop.redeem_google_play_purchase": "a write: never cached, queued or coalesced; a player switch before it is sent again is the store purchases suite's",
	"shop.redeem_app_store_purchase": "as redeem_google_play_purchase",
	"shop.start_checkout": "a write: never cached, queued or coalesced; a player switch before it answers is the web checkout suite's",
	"store.start": "not a read: that it stops nobody's reads and starts none before a sign-in is the web checkout suite's",
	"store.restore": "reads through shop.get_purchases, specified here; what it starts is stopped with its sign-in (the web checkout suite)",
	"store.check_setup": "answers nothing about the player: only that one must be signed in, covered by the web checkout suite",
	"shop.consume_one": "a write: never cached, queued or coalesced; a player switch while it reads or uses is the wallet and shop screen suite's",
	"shop.get_owned_item_counts": "reads through get_my_inventory, specified here; a player switch between its pages is the wallet and shop screen suite's",
	"shop.owns": "answers from get_owned_item_counts",
	"player.get_wallet": "reads through get_my_data_by_tag, specified here; a player switch is the wallet and shop screen suite's",
	"multiplayer_service.create_party": "a write: never cached, queued or coalesced; an answer landing after a sign-in change holds nothing (the G31 parties suite)",
	"multiplayer_service.join_party": "a write: never cached, queued or coalesced; an answer landing after a sign-in change holds nothing (the G31 parties suite)",
	"multiplayer_service.host_session": "a write: never cached, queued or coalesced; an answer landing after a sign-in change holds nothing (the G32 sessions suite)",
	"multiplayer_service.join_session": "a write: never cached, queued or coalesced; an answer landing after a sign-in change holds nothing (the G32 sessions suite)",
	"multiplayer_service.find_match": "a write: never cached, queued or coalesced; an answer landing after a sign-in change holds nothing (the G33 matchmaking suite)",
	"multiplayer_service.quick_join": "a write: never cached, queued or coalesced; it holds its answer as host_session does (the G45 session features suite)",
	"multiplayer_service.join_session_by_id": "a write: never cached, queued or coalesced; it holds its answer as join_session does (the G45 session features suite)",
	"multiplayer_service.browse_sessions": "not the player's own data: the game's public sessions, read fresh each call, never cached or coalesced (the G45 session features suite)",
}


func _specs() -> Array:
	return [
		{
			"name": "multiplayer_service.get_my_party", "file": "multiplayer_service.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockMultiplayerProvider.new(http, session, events, cache, null),
			"routes": func(player: String) -> Dictionary: return {"/v1/party/me": [{"text": _enveloped(
				'{"id":"party-%s","game_id":"g","leader_player_id":"%s","status":"active","invite_code":"ABC123","max_size":4,"settings":{},"created_at":"2026-12-07T10:00:00Z","updated_at":"2026-12-07T10:00:00Z","members":[{"player_id":"%s","game_version_id":null,"joined_at":"2026-12-07T10:00:00Z"}]}' % [player, player, player])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_party(),
			"owner": func(v) -> String: return "" if v == null else (v as FlockParty).leader_player_id,
		},
		{
			"name": "multiplayer_service.get_my_session", "file": "multiplayer_service.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockMultiplayerProvider.new(http, session, events, cache, null),
			"routes": func(player: String) -> Dictionary: return {"/v1/multiplayer/sessions/current": [{"text": _enveloped(
				'{"id":"session-%s","status":"open","ended_reason":null,"host_player_id":"%s","host_epoch":1,"join_code":"ABC123","max_players":4,"data":{},"heartbeat_interval_seconds":20,"participants":[{"player_id":"%s","status":"joined"}]}' % [player, player, player])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_session(),
			"owner": func(v) -> String: return "" if v == null else (v as FlockMultiplayerSession).host_player_id,
		},
		{
			"name": "notifications.get_inbox", "file": "notifications.gd", "clears_on_session_end": true,
			"make": func(http, session, events, cache) -> Object: return FlockNotificationProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/notification": [{"text": _inbox_page(player)}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_inbox(),
			"owner": func(v) -> String: return "" if (v as FlockNotificationPage).items.is_empty() else (v as FlockNotificationPage).items[0].recipient_id,
		},
		{
			"name": "notifications.get_unread_count", "file": "notifications.gd", "clears_on_session_end": true,
			"make": func(http, session, events, cache) -> Object: return FlockNotificationProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/notification/unread_count": [{"text": _enveloped('{"count":%d}' % [1 if player == A else 2])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_unread_count(),
			"owner": func(v) -> String: return A if int(v) == 1 else (B if int(v) == 2 else ""),
		},
		{
			"name": "notifications.get_summary", "file": "notifications.gd", "clears_on_session_end": true,
			"make": func(http, session, events, cache) -> Object: return FlockNotificationProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/notification/summary": [{"text": _enveloped('{"unread_count":1,"items":[%s]}' % [_notification_row(player)])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_summary(),
			"owner": func(v) -> String: return "" if (v as FlockNotificationSummary).items.is_empty() else (v as FlockNotificationSummary).items[0].recipient_id,
		},
		{
			"name": "player.get_my_data_by_template", "file": "player.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockPlayerProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/player_data": [{"text": _player_data_page(player)}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_data_by_template("tpl-1"),
			"owner": func(v) -> String: return "" if v == null else (v as FlockPlayerData).player_id,
		},
		{
			"name": "shop.get_my_inventory", "file": "shop.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockShopProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/player_inventory/player/": [{"text": _inventory_page(player)}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_inventory(),
			"owner": func(v) -> String: return "" if (v as FlockPlayerInventoryPage).items.is_empty() else (v as FlockPlayerInventoryPage).items[0].player_id,
		},
		{
			"name": "shop.get_store_account_token", "file": "shop.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockShopProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/shop/account-token": [{"text": '{"player_id":"%s","account_token":"%s"}' % [player, player]}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_store_account_token(),
			"owner": func(v) -> String: return v,
		},
		{
			"name": "shop.get_purchase", "file": "shop.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockShopProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/shop/purchases/pur-1": [{"text": '{"id":"pur-1","status":"paid","shop_item_id":"%s"}' % [player]}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_purchase("pur-1"),
			"owner": func(v) -> String: return (v as FlockPlayerPurchase).shop_item_id,
		},
		{
			"name": "shop.get_purchases", "file": "shop.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockShopProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/shop/purchases": [{"text": '{"items":[{"id":"%s","status":"paid"}],"page":1,"limit":100,"total":1}' % [player]}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_purchases(),
			"owner": func(v) -> String: return "" if (v as FlockPlayerPurchasePage).items.is_empty() else (v as FlockPlayerPurchasePage).items[0].id,
		},
		{
			"name": "leaderboard.get_my_rank", "file": "leaderboard.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockLeaderboardProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/leaderboard/by-name/Board/me": [{"text": _enveloped('{"player_id":"%s","window":"all","rank":1,"score":1.0}' % [player])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_rank("Board"),
			"owner": func(v) -> String: return (v as FlockPlayerRank).player_id,
		},
		{
			"name": "leaderboard.get_around_me", "file": "leaderboard.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockLeaderboardProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/leaderboard/by-name/Board/around-me": [{"text": _enveloped(_standings(player))}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_around_me("Board"),
			"owner": func(v) -> String: return "" if (v as FlockStandings).items.is_empty() else (v as FlockStandings).items[0].player_id,
		},
		{
			"name": "config.get_player_features", "file": "config.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockGameConfigProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/game_config/player/": [{"text": _enveloped(_features(player))}]},
			"read": func(p, kit) -> FlockRequest: return p.get_player_features(kit["session"].player_id()),
			"owner": func(v) -> String: return (v as FlockGameConfig).id.trim_prefix("feat-"),
		},
		{
			"name": "config.resolve_config_data", "file": "config.gd", "clears_on_session_end": false,
			# The 30 s pause after an unanswered player read is the config suite's to test; here
			# it would keep B's online read on the game's answer right after the unreachable one.
			"make": func(http, session, events, cache) -> Object:
				var provider := FlockGameConfigProvider.new(http, session, events, cache)
				provider._player_read_pause_seconds = 0.0
				return provider,
			"routes": func(player: String) -> Dictionary: return {
				"/v1/game_config/me/by-name/": [{"text": _enveloped(_player_config(player))}],
				"/v1/game_config/cfg-p": [{"text": _enveloped(_player_config(""))}],
				"/v1/game_patch/config/cfg-p": [{"text": _enveloped("[]")}],
			},
			"read": func(p, _kit) -> FlockRequest: return p.resolve_config_data("cfg-p"),
			"owner": func(v) -> String: return (v as FlockStructuredData).get_string("Owner"),
		},
		{
			"name": "notifications.get_scheduled", "file": "notifications.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockNotificationProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/notification/schedule": [{"text": _schedule_page(player)}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_scheduled(),
			"owner": func(v) -> String: return "" if (v as FlockScheduledNotificationPage).items.is_empty() else (v as FlockScheduledNotificationPage).items[0].player_id,
		},
		{
			"name": "player.get_my_data", "file": "player.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockPlayerProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/player_data": [{"text": _player_data_page(player)}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_data(),
			"owner": func(v) -> String: return "" if (v as FlockPlayerDataPage).items.is_empty() else (v as FlockPlayerDataPage).items[0].player_id,
		},
		{
			"name": "player.get_my_data_by_tag", "file": "player.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockPlayerProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {
				"/v1/player_template": [{"text": _enveloped(_player_templates())}],
				"/v1/player_data": [{"text": _player_data_page(player)}],
			},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_data_by_tag("gameplay"),
			"owner": func(v) -> String: return "" if v == null else (v as FlockPlayerData).player_id,
		},
		{
			"name": "player.get_my_ban", "file": "player.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockPlayerProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/player-ban": [{"text": _enveloped(_ban(player))}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_my_ban(),
			"owner": func(v) -> String: return (v as FlockPlayerBan).player_id,
		},
		{
			"name": "player.get_template_player_data", "file": "player.gd", "clears_on_session_end": false,
			"make": func(http, session, events, cache) -> Object: return FlockPlayerProvider.new(http, session, events, cache),
			"routes": func(player: String) -> Dictionary: return {"/v1/player_template/tpl-1/player-data": [{"text": _enveloped('[{"id":"pd-%s","player_template_id":"tpl-1","game_id":"game-1","player_id":"%s","data":[],"created_at":"","updated_at":""}]' % [player, player])}]},
			"read": func(p, _kit) -> FlockRequest: return p.get_template_player_data("tpl-1"),
			"owner": func(v) -> String: return "" if (v as Array).is_empty() else ((v as Array)[0] as FlockPlayerData).player_id,
		},
	]


func run(t) -> void:
	_cleanup()
	_coverage(t)
	_store_guard(t)
	for spec in _specs():
		await _conform(t, spec)
	_cleanup()


# ── Coverage — the part that makes this binding ──────────────────────────────

func _coverage(t) -> void:
	t.section("Player-scope conformance — coverage")

	var covered := {}
	for spec in _specs():
		covered[spec["file"]] = true

	var session_aware: Array = []
	for file in DirAccess.get_files_at("res://addons/flock/providers"):
		if not file.ends_with(".gd"):
			continue
		var source := _code_only(FileAccess.get_file_as_string("res://addons/flock/providers/" + file))
		if source.contains("_session.player_id()") or source.contains("_session.is_signed_in()"):
			session_aware.append(file)

	t.test("the scan finds the providers it must")
	# The control: a scan that matched nothing would pass every check below.
	for known in ["notifications.gd", "leaderboard.gd", "player.gd", "shop.gd", "auth.gd"]:
		t.check(session_aware.has(known), "the session scan missed " + known)

	t.test("every provider that reads the session has a conformance spec or a stated exemption")
	for file in session_aware:
		t.check(covered.has(file) or EXEMPT.has(file),
			"%s reads the session but has no conformance spec and no exemption with a reason" % [file])

	t.test("no exemption is stale, and nothing is both exempt and specified")
	for file in EXEMPT:
		t.check(session_aware.has(file), "%s is exempt but no longer reads the session" % [file])
		t.check(not covered.has(file), "%s is both exempt and specified — pick one" % [file])

	var found := {}
	for file in session_aware:
		for method in _player_methods(file):
			found["%s.%s" % [file.get_basename(), method]] = true

	t.test("the method scan finds the methods it must")
	# The control for the check below: a scan that found no methods would pass it.
	# `notifications.schedule_in` reads the player only by calling schedule_at, so it is
	# the control that the scan follows calls rather than scanning bodies alone.
	for known in ["notifications.get_scheduled", "leaderboard.get_my_rank", "player.get_my_ban", "shop.purchase",
			"notifications.schedule_in"]:
		t.check(found.has(known), "the method scan missed " + known)
	t.test("a call named only inside a message is not a call")
	# get_player_data's refusal tells the game to call get_my_data(), which reads
	# the signed-in player; get_player_data itself does not.
	t.check(not found.has("player.get_player_data"), "the scan read a message as code")

	t.test("every player-scoped METHOD, not only every file, has a spec or a stated exemption")
	var specified := {}
	for spec in _specs():
		specified[spec["name"]] = true
	for key in found:
		if EXEMPT.has(str(key).get_slice(".", 0) + ".gd"):
			continue
		t.check(specified.has(key) or METHOD_EXEMPT.has(key),
			"%s reads the signed-in player but has no conformance spec and no exemption with a reason" % [key])

	t.test("no method exemption is stale, and none is also specified")
	for key in METHOD_EXEMPT:
		t.check(found.has(key), "%s is exempt but no longer reads the signed-in player" % [key])
		t.check(not specified.has(key), "%s is both exempt and specified — pick one" % [key])


# ── I4's source half: the store is never reached with the cache off ──────────

## With the offline cache off there is no store at all, and a dereference of it
## changes no result: this engine aborts only the faulting function, so the read
## still answers and the failure is an engine error in the log. Behaviour cannot
## see that, so the source is scanned instead: [b]every[/b] use of
## `_cache.store()` must sit inside an `if` asking the cache is on, or after an
## early return taken when it is off. A class's own `is_enabled()` counts only
## when that method itself asks the cache. Providers and core stores both.
func _store_guard(t) -> void:
	t.section("Player-scope conformance — the store is never reached with the cache off")
	var nl := char(10)
	var tab := char(9)
	var write := "_cache.store().write('s', 'k', 1)"

	t.test("the guard scan's controls: what it must flag and what it must pass")
	# A checker that flagged nothing, or everything, would pass or fail the real
	# scan below for reasons unrelated to the code.
	t.equal(_unguarded_store_uses("func f() -> void:" + nl + tab + write + nl),
		["f:2"], "an unguarded use must be flagged")
	t.equal(_unguarded_store_uses("func g() -> void:" + nl + tab + "if _cache != null and _cache.is_enabled():"
		+ nl + tab + tab + write + nl), [], "a use inside a guard must pass")
	t.equal(_unguarded_store_uses("func h() -> void:" + nl + tab + "if _cache == null or not _cache.is_enabled():"
		+ nl + tab + tab + "return" + nl + tab + write + nl), [], "a use after an early return must pass")
	t.equal(_unguarded_store_uses("func i() -> void:" + nl + tab + "if _cache != null and _cache.is_enabled():"
		+ nl + tab + tab + write + nl + tab + write + nl), ["i:4"],
		"a second use after the guarded block must be flagged, although the first is guarded")
	t.equal(_unguarded_store_uses("func j() -> void:" + nl + tab + "if not _cache.is_enabled():"
		+ nl + tab + tab + write + nl), ["j:3"], "a use under an inverted guard must be flagged")
	var guarded_by_wrapper := "func k() -> void:" + nl + tab + "if is_enabled():" + nl + tab + tab + write + nl
	t.equal(_unguarded_store_uses("func is_enabled() -> bool:" + nl + tab
		+ "return _cache != null and _cache.is_enabled()" + nl + guarded_by_wrapper), [],
		"a class's own is_enabled() counts when it asks the cache")
	t.equal(_unguarded_store_uses("func is_enabled() -> bool:" + nl + tab + "return true" + nl
		+ guarded_by_wrapper), ["k:5"], "and not when it does not")

	var inspected := 0
	for folder in ["res://addons/flock/providers", "res://addons/flock/core"]:
		for file in DirAccess.get_files_at(folder):
			if not file.ends_with(".gd"):
				continue
			var source := _code_only(FileAccess.get_file_as_string(folder.path_join(file)))
			if not source.contains("_cache.store()"):
				continue
			inspected += source.count("_cache.store()")
			t.test("%s asks whether the cache is on before every use of the store" % [file])
			t.equal(_unguarded_store_uses(source), [],
				"these uses of _cache.store() are reachable with the offline cache off")

	t.test("the guard scan inspected real uses, in providers and core stores alike")
	t.check(inspected >= 20, "only %d store uses found — the scan is looking at nothing" % [inspected])


## Every use of `_cache.store()` in [param source] that nothing guards, as
## `function:line`.
static func _unguarded_store_uses(source: String) -> Array:
	var lines := source.split(char(10))
	var tokens: Array[String] = ["_cache.is_enabled()"]
	if _wrapper_asks_cache(lines):
		tokens.append("is_enabled()")
	var found: Array = []
	var function := ""
	var body := -1
	for i in lines.size():
		var line: String = lines[i]
		if line.begins_with("func ") or line.begins_with("static func "):
			function = line.get_slice("func ", 1).get_slice("(", 0)
			body = i
		elif body >= 0 and line.contains("_cache.store()") and not _guarded(lines, body, i, tokens):
			found.append("%s:%d" % [function, i + 1])
	return found


## Whether the use at line [param use] sits inside an `if` asking the cache is on,
## or after an early return taken when it is off, in the function whose `func`
## line is [param body].
static func _guarded(lines: PackedStringArray, body: int, use: int, tokens: Array[String]) -> bool:
	var depth := _indent(lines[use])
	for i in range(use - 1, body, -1):
		var line: String = lines[i]
		if line.strip_edges().is_empty() or _indent(line) >= depth:
			continue
		depth = _indent(line)
		if line.strip_edges().begins_with("if ") and _asks(line, tokens, false):
			return true
	for i in range(body + 1, use):
		var header: String = lines[i]
		if _indent(header) != 1 or not header.strip_edges().begins_with("if ") \
				or not _asks(header, tokens, true):
			continue
		for j in range(i + 1, use):
			var next: String = lines[j]
			if next.strip_edges().is_empty():
				continue
			if _indent(next) <= 1:
				break
			if _indent(next) == 2:
				if next.strip_edges().begins_with("return"):
					return true
				break
	return false


## Whether [param line] asks one of [param tokens] — as `not token` when
## [param negated], plainly otherwise. A token only counts where it starts a term,
## so `_cache.is_enabled()` is not also read as a bare `is_enabled()`.
static func _asks(line: String, tokens: Array[String], negated: bool) -> bool:
	for token in tokens:
		var at := line.find(token)
		while at != -1:
			var before := line.substr(at - 1, 1) if at > 0 else " "
			if before == " " or before == "(":
				var inverted := at >= 4 and line.substr(at - 4, 4) == "not "
				if inverted == negated:
					return true
			at = line.find(token, at + 1)
	return false


## Whether the class defines its own `is_enabled()` that asks the cache.
static func _wrapper_asks_cache(lines: PackedStringArray) -> bool:
	for i in lines.size():
		if not lines[i].begins_with("func is_enabled("):
			continue
		for j in range(i + 1, lines.size()):
			var line: String = lines[j]
			if line.begins_with("func ") or line.begins_with("static func "):
				return false
			if line.contains("_cache.is_enabled()"):
				return true
	return false


static func _indent(line: String) -> int:
	var depth := 0
	while depth < line.length() and line.unicode_at(depth) == 9:
		depth += 1
	return depth


# ── The invariants, per spec ─────────────────────────────────────────────────

func _conform(t, spec: Dictionary) -> void:
	var name: String = spec["name"]
	var base := ROOT.path_join(name.replace(".", "_"))
	t.section("Player-scope conformance — " + name)

	# I1
	for transition in ["sign-out", "expiry", "switch"]:
		t.test("%s: after %s, B is never answered with A's data" % [name, transition])
		var kit := _kit(t, base.path_join("i1_" + transition))
		var provider: Object = _make(spec, kit)
		_sign_in(kit, A)
		_online(kit, spec, A)
		var first: FlockResult = await t.await_request(spec["read"].call(provider, kit))
		t.equal(_owner(spec, first), A, "the fixture must answer for A first (%s)" % [_why(first)])
		if transition != "switch":
			_end(kit, transition)
			await t.settle()
		_sign_in(kit, B)
		await t.settle()
		_unreachable(kit)
		var offline: FlockResult = await t.await_request(spec["read"].call(provider, kit))
		t.check(_owner(spec, offline) != A, "unreachable, B was served A's data")
		_online(kit, spec, B)
		var online: FlockResult = await t.await_request(spec["read"].call(provider, kit))
		t.equal(_owner(spec, online), B, "online, B's read did not answer as B (%s)" % [_why(online)])

	# I2
	t.test("%s: a call made as B never joins A's request in flight" % [name])
	var flight := _kit(t, base.path_join("i2"))
	var flight_provider: Object = _make(spec, flight)
	_sign_in(flight, A)
	_online(flight, spec, A)
	var pending: FlockRequest = spec["read"].call(flight_provider, flight)
	_sign_in(flight, B)
	_online(flight, spec, B)
	var joined: FlockResult = await t.await_request(spec["read"].call(flight_provider, flight))
	await t.await_request(pending)
	await t.settle()
	t.equal(_owner(spec, joined), B, "B's call was answered by A's request still in flight")
	t.test("%s: A's reply landing after the switch is never served to B" % [name])
	_unreachable(flight)
	var afterwards: FlockResult = await t.await_request(spec["read"].call(flight_provider, flight))
	t.check(_owner(spec, afterwards) != A, "A's late reply was served to B")

	# I3
	t.test("%s: a relaunch over the same disk never serves A's data to B" % [name])
	var relaunch_root := base.path_join("i3")
	var before := _kit(t, relaunch_root)
	var before_provider: Object = _make(spec, before)
	_sign_in(before, A)
	_online(before, spec, A)
	await t.await_request(spec["read"].call(before_provider, before))
	var relaunched := _kit(t, relaunch_root)
	var relaunched_provider: Object = _make(spec, relaunched)
	_sign_in(relaunched, B)
	_unreachable(relaunched)
	var served: FlockResult = await t.await_request(spec["read"].call(relaunched_provider, relaunched))
	t.check(_owner(spec, served) != A, "a relaunch served A's cached data to B")

	# I4
	t.test("%s: with caching off it still answers" % [name])
	# Only the answer is asserted. A disabled cache holds no store at all, so
	# "nothing reaches disk" is true by construction, and a check for it could
	# not fail against any implementation.
	var uncached := _kit(t, base.path_join("i4"), false)
	var uncached_provider: Object = _make(spec, uncached)
	_sign_in(uncached, A)
	_online(uncached, spec, A)
	var plain: FlockResult = await t.await_request(spec["read"].call(uncached_provider, uncached))
	t.equal(_owner(spec, plain), A, "with caching off the read must still answer (%s)" % [_why(plain)])

	# I5
	t.test("%s: a new game version does not serve A the previous version's cache" % [name])
	var version_root := base.path_join("i5")
	var old_build := _kit(t, version_root, true, "gv-1")
	var old_provider: Object = _make(spec, old_build)
	_sign_in(old_build, A)
	_online(old_build, spec, A)
	await t.await_request(spec["read"].call(old_provider, old_build))
	FlockSnapshotStore.new(version_root).prune_other_versions("gv-2")
	var new_build := _kit(t, version_root, true, "gv-2")
	var new_provider: Object = _make(spec, new_build)
	_sign_in(new_build, A)
	_unreachable(new_build)
	var stale: FlockResult = await t.await_request(spec["read"].call(new_provider, new_build))
	t.check(_owner(spec, stale) != A, "a build shipping a new game version served the previous version's cache")

	# I6
	if not spec["clears_on_session_end"]:
		return
	for transition in ["sign-out", "expiry"]:
		t.test("%s: %s leaves none of A's data on disk" % [name, transition])
		var root := base.path_join("i6_" + transition)
		var kit := _kit(t, root)
		var provider: Object = _make(spec, kit)
		_sign_in(kit, A)
		_online(kit, spec, A)
		await t.await_request(spec["read"].call(provider, kit))
		_end(kit, transition)
		await t.settle()
		t.equal(_residue(root, A), "", "A's data is still on disk after " + transition)

	t.test("%s: a reply landing after sign-out is not written back" % [name])
	var late_root := base.path_join("i6_late")
	var late := _kit(t, late_root)
	var late_provider: Object = _make(spec, late)
	_sign_in(late, A)
	_online(late, spec, A)
	var in_flight: FlockRequest = spec["read"].call(late_provider, late)
	_end(late, "sign-out")
	await t.await_request(in_flight)
	await t.settle()
	t.equal(_residue(late_root, A), "", "a reply that outlived its player was left on disk")


# ── Kits and transitions ─────────────────────────────────────────────────────

func _kit(t, root: String, caching: bool = true, version: String = "gv-1") -> Dictionary:
	var http = AuthSuite.RouteFake.new()
	http.configure("https://api.example.test", "key-123", version)
	http.retry_base_delay_seconds = 0.01
	t.root.add_child(http)
	var events := FlockEvents.new()
	var state := {"offline": false}
	var cache := FlockCache.new(
		FlockSnapshotStore.new(root) if caching else null,
		func() -> bool: return state["offline"])
	var session := FlockSession.new(http, events, FlockTokenStore.new())
	return {"http": http, "events": events, "cache": cache, "session": session, "state": state}


func _make(spec: Dictionary, kit: Dictionary) -> Object:
	return spec["make"].call(kit["http"], kit["session"], kit["events"], kit["cache"])


func _sign_in(kit: Dictionary, player: String) -> void:
	kit["session"].adopt({
		"player_id": player, "access_token": "access-" + player, "refresh_token": "refresh-" + player,
	}, "email")
	kit["events"]._raise(kit["events"].signed_in, [FlockAuthInfo.make(player, "email")])


## Ends the session the way the SDK really does: cleared first, then the signal.
func _end(kit: Dictionary, how: String) -> void:
	kit["session"].clear()
	var events: FlockEvents = kit["events"]
	events._raise(events.signed_out if how == "sign-out" else events.sign_in_expired)


func _online(kit: Dictionary, spec: Dictionary, player: String) -> void:
	kit["state"]["offline"] = false
	# In a game the cache asks the transport, so both say "online" together.
	kit["http"]._clear_offline()
	kit["http"].routes = spec["routes"].call(player)


func _unreachable(kit: Dictionary) -> void:
	kit["state"]["offline"] = true
	kit["http"].routes = {"/v1/": [{"result_code": HTTPRequest.RESULT_CANT_CONNECT}]}


func _owner(spec: Dictionary, result: FlockResult) -> String:
	if result == null or not result.ok or result.value == null:
		return ""
	return spec["owner"].call(result.value)


func _why(result: FlockResult) -> String:
	return "ok" if result != null and result.ok else (result.error_code() if result != null else "no result")


## The first file under [param root], outside the state scope, whose contents
## mention [param marker] — or empty when there is none.
func _residue(root: String, marker: String) -> String:
	var absolute := ProjectSettings.globalize_path(root)
	if not DirAccess.dir_exists_absolute(absolute):
		return ""
	return _find_marker(absolute, marker, true)


func _find_marker(path: String, marker: String, top: bool) -> String:
	for directory in DirAccess.get_directories_at(path):
		if top and directory == FlockSnapshotStore.STATE_SCOPE:
			continue
		var hit := _find_marker(path.path_join(directory), marker, false)
		if not hit.is_empty():
			return hit
	for file in DirAccess.get_files_at(path):
		if FileAccess.get_file_as_string(path.path_join(file)).contains(marker):
			return path.path_join(file)
	return ""


# ── Fixtures (shapes copied from each provider's own wire-derived suite) ─────

func _enveloped(payload: String) -> String:
	return '{"error":{"code":null},"response":{"message":null,"code":null},"result":' + payload + "}"


func _notification_row(player: String) -> String:
	return ('{"id":"n-%s","studio_id":"s-1","game_id":"g-1","recipient_type":"player","recipient_id":"%s",'
		+ '"type":"Test","severity":"info","title":"t","body":"b","data":{},"read_at":null,"campaign_id":null,'
		+ '"created_at":"2026-09-12T19:35:22.679597","updated_at":"2026-09-12T19:35:22.679600"}') % [player, player]


func _inbox_page(player: String) -> String:
	return '{"items":[%s],"total":1,"page":1,"limit":50}' % [_notification_row(player)]


func _player_data_page(player: String) -> String:
	return ('{"items":[{"id":"pd-%s","player_template_id":"tpl-1","game_id":"game-1","player_id":"%s",'
		+ '"data":[],"created_at":"","updated_at":""}],"limit":50,"page":1,"total":1}') % [player, player]


func _inventory_page(player: String) -> String:
	var row: String = ShopSuite._INV_ROW.replace('"player_id":"p-1"', '"player_id":"%s"' % [player]) \
		.replace('"id":"inv-1"', '"id":"inv-%s"' % [player])
	return '{"items":[%s],"total":1,"page":1,"limit":50}' % [row]


func _standings(player: String) -> String:
	return ('{"window":"all","total":1,"items":[{"rank":1,"player_id":"%s","player_name":"n","score":1.0,'
		+ '"country":null,"achieved_at":"2026-09-01T00:00:00","block_mode":null}]}') % [player]


func _features(player: String) -> String:
	return ('{"id":"feat-%s","name":"features","game_id":"game-1","game_version_id":"gv-1","tag":"feature",'
		+ '"data":[],"schema":null,"created_at":"","updated_at":""}') % [player]


## A gameplay config whose one value names the player it was resolved for; empty
## for the game's own read.
func _player_config(player: String) -> String:
	return ('{"id":"cfg-p","name":"pc","game_id":"game-1","game_version_id":"gv-1","tag":"gameplay",'
		+ '"data":[{"type":"string","value":"%s","type_name":"gameplay","field_name":"Owner"}],'
		+ '"schema":null,"created_at":"","updated_at":""}') % [player]


func _player_templates() -> String:
	return ('[{"id":"tpl-1","name":"Gameplay","game_id":"game-1","game_version_id":"gv-1","tag":"gameplay",'
		+ '"data":[],"schema":null,"created_at":"","updated_at":""}]')


func _ban(player: String) -> String:
	return ('{"id":"ban-%s","player_id":"%s","game_id":"game-1","data":{"chat":{"reason":"spam",'
		+ '"ban_duration":"7d","effective_datetime":"2026-09-01T00:00:00"}},"created_at":"","updated_at":""}') % [player, player]


## The public methods in provider [param file] that read the signed-in player — in
## their own body, or through any function in the same file they call, however deep.
##
## [b]Followed through calls on purpose.[/b] Scanning bodies alone missed a public read
## whose only session access sat in a private helper, which is the same gap per-file
## coverage had, one call deeper.
func _player_methods(file: String) -> Array[String]:
	var source := _code_only(FileAccess.get_file_as_string("res://addons/flock/providers/" + file))
	var header := RegEx.create_from_string("^(?:static )?func (\\w+)\\(")
	var bodies := {}
	var current := ""
	for line in source.split(char(10)):
		var match_header := header.search(line)
		var top_level := match_header != null or line.begins_with("var ") or line.begins_with("const ") \
			or line.begins_with("signal ") or line.begins_with("class ") or line.begins_with("@") \
			or line.begins_with("static var ")
		if top_level:
			current = match_header.get_string(1) if match_header != null else ""
			if not current.is_empty():
				bodies[current] = ""
			continue
		if not current.is_empty():
			bodies[current] = str(bodies[current]) + line + char(10)

	var reads := {}
	for name in bodies:
		for marker in PLAYER_MARKERS:
			if str(bodies[name]).contains(marker):
				reads[name] = true
	var grew := true
	while grew:
		grew = false
		for name in bodies:
			if reads.has(name):
				continue
			for other in reads.keys():
				# A call to `other` itself: not a longer name ending in it (`_finish_read(`
				# is no call to `_read`), and not a method on some other object.
				var call := RegEx.create_from_string("(?<![\\w.])" + str(other) + "\\(")
				if call.search(str(bodies[name])) != null:
					reads[name] = true
					grew = true
					break

	var methods: Array[String] = []
	for name in reads:
		if not str(name).begins_with("_"):
			methods.append(name)
	return methods


## [param source] with every comment line blanked rather than removed, so a scan
## reports the line numbers the file really has.
## The schedule list's body: the page at the ROOT, one pending row for [param player].
func _schedule_page(player: String) -> String:
	return ('{"items":[{"id":"sched-%s","game_id":"game-1","studio_id":"studio-1","player_id":"%s",'
		+ '"template_id":"tpl-1","variables":{},"channels":[],"deliver_at":"2027-09-13T11:25:59.479810",'
		+ '"status":"pending","source":"sdk","notification_id":null,"delivered_at":null,"canceled_at":null,'
		+ '"created_at":"2026-09-13T11:25:59.526362","updated_at":"2026-09-13T11:25:59.526366"}],'
		+ '"total":1,"page":1,"limit":100}') % [player, player]


## [param source] with its comments and the text inside its string literals left
## out: a message naming a call ("call get_my_data()") is not a call.
func _code_only(source: String) -> String:
	var strings := RegEx.create_from_string("\"(?:[^\"\\\\]|\\\\.)*\"")
	var kept := PackedStringArray()
	for line in source.split(char(10)):
		kept.append("" if str(line).strip_edges().begins_with("#") else strings.sub(line, "\"\"", true))
	return char(10).join(kept)


func _cleanup() -> void:
	var absolute := ProjectSettings.globalize_path(ROOT)
	if DirAccess.dir_exists_absolute(absolute):
		_delete_tree(absolute)


func _delete_tree(path: String) -> void:
	for directory in DirAccess.get_directories_at(path):
		_delete_tree(path.path_join(directory))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)
