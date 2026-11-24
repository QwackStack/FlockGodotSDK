class_name FlockErrorHints
extends RefCounted

## What to actually do about a failure — a code-to-next-step table.
##
## [b]This exists because an error code names what went wrong and never what to
## do next.[/b] `player.oauth_failed` is the case that earned it: the server
## returns it for a malformed token, an expired token, a wrong `aud`, a provider
## that is not configured for the game, and a server-side defect — five different
## problems, one string, nothing logged client-side. Two of those cost this
## project days to tell apart. A hint cannot make the server more specific, but
## it can list what to check, in the order worth checking it.
##
## [b]Hints are engine-specific and must name symbols that exist here.[/b] Every
## API named below is a real part of this SDK's public surface — `FlockConfig`
## fields, `Flock.auth` methods, `Flock.events` signals. A hint that names a
## symbol from another engine's SDK is worse than no hint, because it sends a
## developer looking for something they will never find.
##
## [b]The text is for a developer, not for a player.[/b] It says "set
## `FlockConfig.game_version_id`", not "something went wrong". Never show it in a
## UI: it names internals and assumes access to the dashboard.

## Every request is `api_url` plus `/v1/<route>`, so a path in the setting doubles
## or misses part of every route.
const API_URL_ALONE := "`FlockConfig.api_url` must be the Flock server's address alone, such as " \
	+ "https://api.example.com, with no /v1 or other path after it."

## A purchase and the item read take the shop item's own id, which a newcomer
## cannot tell from the item's name.
const SHOP_ITEM_ID_FROM_SHOP := "`Flock.shop.purchase()` and `Flock.shop.get_item()` take the shop " \
	+ "item's id (`FlockShopItem.id`, read from its shop with `Flock.shop.get_all()`, `get_by_name()` " \
	+ "or `get_items_by_shop()`), not the item's name or the shop's id. If the id is right, check " \
	+ "`FlockConfig.api_key` is the key of the game that owns the shop."

## A wallet is built once, at registration; neither a purchase nor
## `Flock.commands.add_game_funds()` adds a currency to it.
const WALLET_HOLDS_TEMPLATE_CURRENCIES := "A wallet holds the currencies of its game version's " \
	+ "currency template, each starting at zero when the player registers."

## A 2xx answer that lacks what only Flock's game API would send.
const NOT_FLOCKS_ANSWER := "The answer did not come from Flock's game API: a captive portal (a Wi-Fi " \
	+ "sign-in page), a proxy, or an `api_url` that points at another server answers like this. Sign " \
	+ "in to the network if it asks, and check the address. " + API_URL_ALONE

## Server-side codes, namespaced by feature, plus the SDK's own `flock.` codes.
##
## Kept as one flat table so a code added by the backend is a one-line change
## here, and so [method has_hint] can be asserted over the whole set.
const HINTS := {
	# ── Provider sign-in — the reason this table exists ──────────────────────
	"player.oauth_failed":
		"The server rejected the provider credential. In the order worth checking: "
		+ "the provider must be configured for this game in the dashboard; the token's `aud` must "
		+ "equal the client ID configured there (watch for whitespace when it was pasted); and the "
		+ "token must be fresh, since provider tokens last minutes. Decode the token and compare "
		+ "`aud` before spending another request.",
	"player.game_version_id_required":
		"Set `FlockConfig.game_version_id` before offering provider sign-in. The OAuth routes are "
		+ "the only ones that require it, so email and device sign-in working is not evidence that "
		+ "it is set.",

	# ── Credentials and registration ────────────────────────────────────────
	"player.invalid_login_credentials":
		"The email or password did not match an account. This is the same answer for an unknown "
		+ "email as for a wrong password, on purpose — do not tell the player which it was.",
	"player.name_already_registered":
		"Player names are unique per game. Call `Flock.auth.is_name_available()` before "
		+ "registering, or leave the display name empty and let the server assign one.",
	"player.device_already_registered":
		"This device id already has an account. Use `Flock.auth.login_with_device()` instead of "
		+ "registering again.",
	"player.account_already_linked":
		"That credential is already attached — to this player, or to a different one. Read "
		+ "`Flock.auth.list_linked_accounts()` to see which credentials this player already has.",
	"player.cannot_unlink_last_credential":
		"A player must keep at least one way to sign in. Link a replacement credential before "
		+ "removing this one.",

	# ── Tokens and session ──────────────────────────────────────────────────
	"player.missing_token":
		"This route needs a signed-in player and no bearer was sent. Sign in first, or call "
		+ "`Flock.auth.try_restore_session()` on launch to recover a stored session.",
	"player.expired_token":
		"The access token has expired. The SDK normally refreshes and retries this automatically, "
		+ "so seeing it usually means the refresh token was rejected too — handle "
		+ "`Flock.events.auth_expired` and send the player back to sign-in.",
	"player.invalid_token":
		"The server could not read the access token. If it was restored from disk, the stored "
		+ "session is unusable — clear it by calling `Flock.auth.sign_out()` and sign in again.",
	"player.invalid_refresh_token":
		"The refresh token is no longer valid. A password reset and a sign-out both invalidate it "
		+ "server-side, so every other device is signed out too. The player must sign in again.",

	# ── Game and request ────────────────────────────────────────────────────
	"game.invalid_api_key":
		"`FlockConfig.api_key` was rejected. Check it matches the environment in "
		+ "`FlockConfig.api_url` — a key from another environment fails exactly like a typo.",
	"game.missing_api_key":
		"No API key was sent. Set `FlockConfig.api_key` and call `Flock.initialize()` before any "
		+ "other call.",
	"request.validation_failed":
		"The server rejected the request body or headers; the message names the offending member "
		+ "(`body.<name>` is a member the SDK sent, `header.<name>` a header). It is usually a value "
		+ "passed to the call: check it against the call's documentation. `header.X-Flock-API-Key` "
		+ "means `FlockConfig.api_key` is empty; a member you never pass means this SDK and the "
		+ "server are on different Flock versions.",
	"request.not_found":
		"The server found nothing for this request; the message says what. A bare \"Not Found\" means "
		+ "no route answers at this address: " + API_URL_ALONE + " Any other message names a record "
		+ "this game or player does not have. On `Flock.notifications` that is a notification id "
		+ "belonging to another player or game, or one never issued — mark read the ids `get_inbox()` "
		+ "or `get_summary()` returned for this player, not ids kept across sign-ins.",
	"request.method_not_allowed":
		"The server has a route at this address, but not for this kind of request, so the address "
		+ "is not the one this SDK expects. " + API_URL_ALONE + " If it is, the server runs an older "
		+ "Flock than this SDK.",
	"request.unauthorized":
		"The server refused the request's credentials. Check `FlockConfig.api_key` against the "
		+ "dashboard, and sign the player in again.",
	"request.forbidden":
		"The server does not allow this request; the message is its own reason. Check the call is "
		+ "one a game may make with its API key, for the player signed in now.",
	"request.payload_too_large":
		"The request is larger than the server accepts. Send less in one call: split a large write "
		+ "into several.",
	"request.rate_limited":
		"The server turned the request away for volume; the message says which kind. Too many calls "
		+ "in a short time: send writes less often, several values together. A limit on how many of a "
		+ "thing a player may hold, such as pending scheduled notifications: cancel some, as waiting "
		+ "will not help.",
	"request.failed":
		"The server could not complete the request; the message is its own reason. Try again later, "
		+ "and check the server is running if it lasts.",

	# ── The SDK's own codes ─────────────────────────────────────────────────
	FlockError.NOT_INITIALIZED:
		"Call `Flock.initialize(config)` before using any provider, or commit a "
		+ "`res://flock_config.tres` so the autoload initializes itself on launch.",
	FlockError.NOT_SIGNED_IN:
		"This call needs a signed-in player. Sign in, or call `Flock.auth.try_restore_session()` and "
		+ "branch on its value — `false` means there was nothing stored, which is a normal first "
		+ "launch rather than an error.",
	FlockError.PLAYER_ALREADY_SIGNED_IN:
		"Sign each player in once on a machine: use the main player or the local player already signed "
		+ "in as them, or remove that local player first. The sign-in already here keeps working.",
	FlockError.NETWORK_UNREACHABLE:
		"The request never reached the server. Check `FlockConfig.api_url`, and treat this as the "
		+ "offline case rather than as a failure — `Flock.events.offline_changed` reports it.",
	FlockError.TIMEOUT:
		"No answer within `FlockConfig.request_timeout_seconds`. On this engine an unreachable "
		+ "host usually arrives as a timeout rather than as a connection error, so treat it the "
		+ "same way you treat being offline.",
	FlockError.INVALID_RESPONSE:
		NOT_FLOCKS_ANSWER + " If the address is right and the answer is Flock's, this SDK and the "
		+ "server are on different Flock versions.",
	FlockError.INVALID_ARGUMENT:
		"Change the argument the message names, then make the call again.",
	FlockError.CANCELLED:
		"Nothing needs fixing if the game cancelled this call or the player signed out; otherwise "
		+ "make the call again.",
	FlockError.VALIDATION_FAILED:
		"The server rejected the request as malformed. An SDK-side bug rather than a player one.",
	FlockError.RATE_LIMITED:
		"The server turned the request away for volume. On `Flock.notifications` this is also how "
		+ "scheduling answers once a player holds the maximum number of pending schedules (100 by "
		+ "default) — cancel some with `cancel_scheduled()` or `cancel_all_scheduled()`, which "
		+ "waiting will not fix.",

	# ── Remote config ───────────────────────────────────────────────────────
	"game_config.config_not_found":
		"No config with that name or id in this game version. Two very different causes give this "
		+ "same answer: a name that does not exist, and a `FlockConfig.game_version_id` that was "
		+ "never set — names are unique per version, so the server has nothing to match against "
		+ "without one. Check the version first, then list what exists with "
		+ "`Flock.game_config.get_configs()`.",
	"game_config.invalid_tag":
		"That tag is not one the server knows. Pass one of the `FlockGameConfig.TAG_*` constants, "
		+ "or no tag at all to list everything.",
	"game_config.player_not_found":
		"No player with that id. Read it from `Flock.auth.player_id()` rather than storing one "
		+ "across environments — a player id from another backend will not resolve here.",
	"game_config.player_no_game_version":
		"The player has no current game version recorded server-side, so there is no version whose "
		+ "features could be resolved. The player needs a session on a build that sets "
		+ "`FlockConfig.game_version_id`.",
	"game_config.feature_config_not_found":
		"This game version has no feature-tagged config, so there is nothing to resolve for the "
		+ "player. Author one in the dashboard, or treat the absence as 'no features gated'.",
	"game_patch.patch_not_found":
		"No patch with that id. List them with `Flock.game_config.get_patches()`; a patch deleted "
		+ "in the dashboard keeps its id in any answer the SDK cached before the deletion.",
	"game_patch.game_config_not_found":
		"The config that patch list was asked for does not exist. Check the id against "
		+ "`Flock.game_config.get_configs()` — this is the config's id, not the patch's.",

	# ── Player data and templates ───────────────────────────────────────────
	"player_template.not_found":
		"No player template with that id. List them with `Flock.player.get_templates()`; a template "
		+ "deleted in the dashboard keeps its id in any answer the SDK cached before the deletion.",
	"player_template.not_found_by_name":
		"No player template with that name in this game version. Template names are unique per "
		+ "version, so check `FlockConfig.game_version_id` as well as the spelling — "
		+ "`Flock.player.get_templates()` lists what this version actually has.",
	"player_data.not_found":
		"No player data row with that id. Rows are created by writing to them, so a player who has "
		+ "never saved has none — `Flock.player.get_my_data_by_template()` answers null for that "
		+ "case rather than failing.",
	"player_ban.player_not_found":
		"No player with that id. Leave the argument off `Flock.player.get_ban()` to ask about the "
		+ "signed-in player, rather than passing an id stored from another environment.",

	# ── Notification templates and scheduling ───────────────────────────────
	"notification_template.not_found":
		"No active notification template with that name in this game. The match is exact — case and "
		+ "whitespace count, and a template switched off in the dashboard is invisible — so compare "
		+ "against `Flock.notifications.get_templates()`. A `locale` the template was never authored "
		+ "in fails the same way.",
	"request.conflict":
		"The server refused because the thing is no longer in the state the call needs. Cancelling "
		+ "a scheduled notification answers this when it is not pending any more — already "
		+ "cancelled, already delivered, never issued, or another player's. A cancel retried after "
		+ "its reply was lost lands here too, so read `Flock.notifications.get_scheduled()` before "
		+ "treating it as a failure.",

	# ── Shop ────────────────────────────────────────────────────────────────
	"shop_item.shop_item_not_found":
		"No shop item has that id in this game. " + SHOP_ITEM_ID_FROM_SHOP,
	"shop.item_not_found":
		"No shop item has that id in this game. " + SHOP_ITEM_ID_FROM_SHOP,
	"shop_item.shop_not_found":
		"No shop has that id in this game. `Flock.shop.get_items_by_shop()` takes the shop's id "
		+ "(`FlockShop.id`, read with `get_all()` or `get_by_name()`), not its name.",
	"shop.shop_not_found":
		"No shop by that name in this build's game version, or by that id in this game. A shop "
		+ "belongs to one game version: create it in the dashboard under the version this build "
		+ "runs (`FlockConfig.game_version_id`), and give its name exactly as the dashboard shows it, "
		+ "letter case included.",
	"shop.player_not_found":
		"No player has that id in this game. Leave `player_id` off `Flock.shop.purchase()` so it acts "
		+ "on the signed-in player; a player id from another game or another backend is not found.",
	"shop.insufficient_funds":
		"The player cannot afford this item. Read the wallet balance before offering the purchase.",
	"shop.wallet_not_found":
		"This player has no wallet in this game version. The server makes a player's wallet when "
		+ "the player registers, from the version's currency template, so a player who registered "
		+ "before that template existed, or under another game version, has none. Create the "
		+ "currency template first, then register the player under this build's game version.",
	"shop.currency_template_not_found":
		"This game version has no currency template (a player-data template tagged currency), so no "
		+ "player has a wallet to pay from. Create one in the dashboard under the version this build "
		+ "runs (`FlockConfig.game_version_id`).",
	"shop.currency_not_held":
		"The player's wallet has no balance in the item's currency. " + WALLET_HOLDS_TEMPLATE_CURRENCIES
		+ " Price the item in one of those, or add the currency to the currency template in the "
		+ "dashboard.",
	"shop.reward_currency_not_held":
		"The reward pays out a currency the player's wallet does not have. "
		+ WALLET_HOLDS_TEMPLATE_CURRENCIES + " Reward one of those, or add the currency to the "
		+ "currency template in the dashboard.",
	"shop.real_currency_needs_checkout":
		"This item is priced in a currency the game's currency config lists as real money, and "
		+ "`Flock.shop.purchase()` only spends game currencies from the player's wallet. Price the "
		+ "item in a game currency in the dashboard, or leave it out of what the game sells this way.",
	"game_command.currency_not_found":
		"The player's wallet has no currency by that code. " + WALLET_HOLDS_TEMPLATE_CURRENCIES
		+ " Use one of those codes, letter case included, or add the currency to the currency "
		+ "template in the dashboard.",

	# ── Leaderboards ────────────────────────────────────────────────────────
	"leaderboard.not_found":
		"No leaderboard with that name in this game. Boards are addressed by name only — there is "
		+ "no id-addressed read on this API — so check the spelling against the dashboard. Note "
		+ "that a wrong *window* does not fail this way: it answers an empty board, so an unranked "
		+ "result with `FlockStandings.total` of 0 is the symptom to look for there.",

	# ── Assets ──────────────────────────────────────────────────────────────
	"asset.asset_not_found":
		"No asset with that id in this game. Assets are addressed by id — read the ids from "
		+ "`Flock.assets.get_all()` rather than hardcoding one, since a re-upload through the "
		+ "dashboard keeps the id but a delete-and-re-add does not.",
	"flock.asset_url_expired":
		"The download link had expired. Links are signed for about eight minutes, and the SDK "
		+ "already refetches the record and retries once — seeing this means the second link "
		+ "expired too, which points at a clock skew or a very slow connection. If you drove the "
		+ "transfer yourself from `FlockAsset.download_url`, re-read the asset for a fresh one.",
	"flock.asset_decode_failed":
		"The bytes are not the kind that was asked for. Check `FlockAsset.extension_type` before "
		+ "calling `Flock.assets.get_texture()` or `get_audio_stream()` — images decode from jpg, "
		+ "png, webp, bmp, tga, svg, ktx and dds, and audio from mp3, ogg and wav. Use "
		+ "`Flock.assets.get_bytes()` for anything else.",
}


## The next step for [param code], or an empty String when there is no hint.
##
## An empty answer is the normal case for the long tail of server codes — a
## caller shows the message alone rather than treating the absence as a fault.
static func for_code(code: String) -> String:
	return str(HINTS.get(code, ""))


## The next step for any failure: its code's advice when the table has some,
## otherwise the advice for its kind. Never empty.
##
## The kinds: an answer with no Flock code (every failure Flock's game API sends
## carries one, so it came from a proxy, a captive portal or another server), a
## code newer than this SDK (named in the fix), and a server failure.
static func for_failure(error: FlockError) -> String:
	var hint := for_code(error.code)
	if not hint.is_empty():
		return hint
	if error.status >= 500 or error.code == FlockError.SERVER_ERROR:
		return "The server, or a proxy in front of it, failed while handling the call; the call did " \
			+ "not cause it. Try again later, and check the server is running if it lasts."
	if not error.code.begins_with("flock."):
		# Flock answered with a code this version has no advice for: its reason is all there is.
		return ("The message is the server's own reason. This version of the Flock SDK has no advice "
			+ "for the code %s; a newer version may.") % [error.code]
	if error.status == 0:
		# Found by the SDK itself, before or without the server.
		if error.code == FlockError.UNKNOWN:
			return "Make the call again. If it keeps failing, report it with this log line."
		return "Change what the message names, then make the call again."
	# A status-derived code: every failure Flock's game API sends carries a code of its own.
	return "The answer carries no Flock error code, so it did not come from Flock's game API: a " \
		+ "proxy, a firewall or a captive portal answered, or the request went to another server. " \
		+ API_URL_ALONE


## The next step for a failed download of an asset's file, which comes from
## storage rather than the Flock server; [param status] is 0 when storage was
## never reached.
static func for_storage_download(status: int) -> String:
	if status <= 0:
		return "Check the device is online and that a firewall or VPN lets it reach the asset's " \
			+ "download address; asset files come from storage, not from the Flock server."
	if status == 401 or status == 403:
		return "The download link expired or storage refused it. Read the asset again with " \
			+ "`Flock.assets.get_by_id()` for a fresh link, then download it again."
	if status == 404:
		return "The asset's file is missing from storage. Upload it again in the dashboard and " \
			+ "publish it to this game version."
	if status >= 500:
		return "Storage failed while serving the file; the call did not cause it. Try again later."
	return "Storage refused the download. Read the asset again for a fresh link, then download it again."


static func has_hint(code: String) -> bool:
	return HINTS.has(code)


## Every code this table covers. Exists so a test can assert coverage over the
## whole set rather than spot-checking a few entries by hand — the check that
## catches a hint quietly deleted along with the code it described.
static func codes() -> Array:
	return HINTS.keys()
