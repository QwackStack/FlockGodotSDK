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
		"The server rejected the request body or headers. The error's `fields` names the offending "
		+ "member — this is an SDK-side bug rather than something a player can resolve.",
	"request.not_found":
		"The server has nothing at that address for the signed-in player. On `Flock.notifications` "
		+ "that is a notification id belonging to another player or game, or one never issued — mark "
		+ "read the ids `get_inbox()` or `get_summary()` returned for this player, not ids kept across "
		+ "sign-ins.",

	# ── The SDK's own codes ─────────────────────────────────────────────────
	FlockError.NOT_INITIALIZED:
		"Call `Flock.initialize(config)` before using any provider, or commit a "
		+ "`res://flock_config.tres` so the autoload initializes itself on launch.",
	FlockError.NOT_SIGNED_IN:
		"This call needs a signed-in player. Sign in, or call `Flock.auth.try_restore_session()` and "
		+ "branch on its value — `false` means there was nothing stored, which is a normal first "
		+ "launch rather than an error.",
	FlockError.NETWORK_UNREACHABLE:
		"The request never reached the server. Check `FlockConfig.api_url`, and treat this as the "
		+ "offline case rather than as a failure — `Flock.events.offline_changed` reports it.",
	FlockError.TIMEOUT:
		"No answer within `FlockConfig.request_timeout_seconds`. On this engine an unreachable "
		+ "host usually arrives as a timeout rather than as a connection error, so treat it the "
		+ "same way you treat being offline.",
	FlockError.INVALID_RESPONSE:
		"The response could not be read as the shape the route declares. That is an SDK-side bug — "
		+ "check the route's `shape` in `FlockEndpoints` against the OpenAPI spec.",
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


static func has_hint(code: String) -> bool:
	return HINTS.has(code)


## Every code this table covers. Exists so a test can assert coverage over the
## whole set rather than spot-checking a few entries by hand — the check that
## catches a hint quietly deleted along with the code it described.
static func codes() -> Array:
	return HINTS.keys()
