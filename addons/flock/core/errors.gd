class_name FlockError
extends RefCounted

## A failed call.
##
## Every failure the SDK surfaces is one of these. Transport failures, HTTP error
## statuses, and coded errors the server returns in its body all arrive here, so
## a caller has exactly one failure shape to handle rather than three.
##
## [b]Codes.[/b] Server codes are namespaced by feature — `shop.insufficient_funds`,
## `notification_template.not_found`. The SDK's own codes are namespaced `flock.`
## so the two can never collide, and so a log line says which side produced it.
##
## Every server code this SDK has a fix for is also a constant here, named after the
## code itself: `multiplayer.session_full` is [code]MULTIPLAYER_SESSION_FULL[/code].
## Compare [member code] (or [method FlockResult.error_code]) with these rather than
## with a typed string, which a typo turns into a check that never matches. A code
## newer than this SDK has no constant and arrives as the server's own string.

# ── Client-side codes — raised by the SDK, never sent by the server ──────────

## The request never reached the server.
const NETWORK_UNREACHABLE := "flock.network_unreachable"
## The request reached the server but no response arrived in time.
const TIMEOUT := "flock.timeout"
## A response arrived but could not be decoded, or lacked what its shape promised.
const INVALID_RESPONSE := "flock.invalid_response"
## The server answered with a redirect (HTTP 3xx), which the SDK never follows: it
## would carry the API key and the player's token on to the address it names. The
## message names that address when the server gave one.
const REDIRECTED := "flock.redirected"
## The SDK has not been configured yet.
const NOT_INITIALIZED := "flock.not_initialized"
## The call needs a signed-in player and there is none.
const NOT_SIGNED_IN := "flock.not_signed_in"
## A local player signed in as a player already signed in on this machine.
const PLAYER_ALREADY_SIGNED_IN := "flock.player_already_signed_in"
## A caller-supplied argument was rejected before anything was sent.
const INVALID_ARGUMENT := "flock.invalid_argument"
## [method FlockShopProvider.consume_one] found no unused entry of the item in the
## player's inventory, so nothing was used.
const ITEM_NOT_OWNED := "flock.item_not_owned"
## The caller cancelled the request.
const CANCELLED := "flock.cancelled"

## Real money cannot be taken here: [method FlockStoreProvider.start] was called on iOS, whose store this
## version cannot start yet; Google Play or its plugin is missing or did not answer; the store is not
## started; or the device has no browser to open the payment page in. The message says which.
const STORE_NOT_AVAILABLE := "flock.store_not_available"

## The payment failed, or it was refunded. After a failed one [member FlockError.outcome_unknown] is true:
## the payment page may still take another card.
const PAYMENT_DECLINED := "flock.payment_declined"

## A checkout ended without being paid.
const CHECKOUT_EXPIRED := "flock.checkout_expired"

## Google Play is waiting for the payment, such as cash at a shop or a parent's approval. The player does
## not have the item yet: [signal FlockEvents.purchase_completed] reports it once it is paid.
const PAYMENT_PENDING := "flock.payment_pending"

## The player's Google account already owns this item, or a purchase of it is still to be delivered.
const ITEM_ALREADY_OWNED := "flock.item_already_owned"

## The phone's store does not sell the item: it has no product id there, or the store has no active
## product with that id.
const PRODUCT_NOT_IN_STORE := "flock.product_not_in_store"

## Anything not otherwise classified.
const UNKNOWN := "flock.unknown"

## An asset's presigned download link had expired before the transfer ran.
##
## Distinct from [constant FORBIDDEN] on purpose, and the distinction cannot be
## made from the status: object storage answers 403 both for an expired link and
## for a bad signature, and only the response body separates them. The asset
## provider refetches the record and retries once on this code, which is exactly
## what a genuine refusal must not do.
const ASSET_URL_EXPIRED := "flock.asset_url_expired"

## Asset bytes arrived intact but are not the kind that was asked for.
##
## Not [constant INVALID_RESPONSE]: the server's answer was well-formed and the
## file is whatever it is — a caller asked a `.mp3` for a texture, or the bytes
## are corrupt. Nothing about re-sending would change it.
const ASSET_DECODE_FAILED := "flock.asset_decode_failed"

## An asset download could not be written to this device: the disk is full, or
## the folder it is saved to cannot be written.
##
## Not [constant NETWORK_UNREACHABLE]: the storage answered, so the player is not
## offline, and downloading again would only fail the same write. Not retried.
const ASSET_NOT_SAVED := "flock.asset_not_saved"

## [method FlockMultiplayerSession.start_multiplayer] waited for the session's
## host to publish how to reach it, and it did not: the host's game has not
## started its networking, the session ended, or hosting moved to this player.
const HOST_NEVER_PUBLISHED := "flock.host_never_published"

## [method FlockMultiplayerSession.start_multiplayer] could not start Godot's
## networking on this device: the port is taken, the device has no network
## address, a player's connection could not be created, the session ended while
## the host started, or it is a web build, which cannot open the connection.
const COULD_NOT_START := "flock.could_not_start"

## [method FlockMultiplayerSession.start_multiplayer] could not reach the host at
## the address it published, the host published no usable address, or a
## connection of the game's own, or the session ended while this player connected.
const COULD_NOT_CONNECT := "flock.could_not_connect"

## [method FlockMultiplayerSession.start_multiplayer] reached the host, and the
## host did not let this player in: Flock found its join token not valid, the
## same player is already connected, the host could not get Flock's answer in
## time, the session ended or moved to another host, or the host's game refused
## it (its own reason is quoted). The message says which; a host that held the
## player without answering is refused this way too.
const JOIN_REFUSED := "flock.join_refused"

## Flock listed no relay this device can use: the relay is switched off for the
## game in the Flock dashboard, none is set up, or the studio's relay is paused
## until its bill is paid. The message says which.
const RELAY_NOT_OFFERED := "flock.relay_not_offered"

## No way in to Flock's relay answered: its name could not be looked up, or it did
## not answer over UDP, TCP or TLS. The message names every way tried and why each
## failed.
const RELAY_UNREACHABLE := "flock.relay_unreachable"

## Flock's relay answered and said no: it refused the login Flock minted, has no
## room for another address, would not let a device's address in, or refused with
## a code of its own. The message says which, with the relay's code.
const RELAY_REFUSED := "flock.relay_refused"

## This device's address on Flock's relay stopped working: the relay answered
## nothing for 45 seconds, closed the connection, or let the address go.
const RELAY_LOST := "flock.relay_lost"

# ── Status-derived codes, for error responses carrying no coded body ─────────

const UNAUTHORIZED := "flock.unauthorized"        # 401
const PAYMENT_REQUIRED := "flock.payment_required"  # 402 — quota or billing
const FORBIDDEN := "flock.forbidden"              # 403
const NOT_FOUND := "flock.not_found"              # 404
const CONFLICT := "flock.conflict"                # 409
const VALIDATION_FAILED := "flock.validation_failed"  # 422
const RATE_LIMITED := "flock.rate_limited"        # 429
const SERVER_ERROR := "flock.server_error"        # 5xx

# ── The server's codes ──────────────────────────────────────────────────────

# Named after the code itself; the class description says how to use them.
const ANALYTICS_EVENTS_LIMIT_EXCEEDED := "ANALYTICS_EVENTS_LIMIT_EXCEEDED"
const API_CALLS_LIMIT_EXCEEDED := "API_CALLS_LIMIT_EXCEEDED"
const ANALYTICS_INVALID_CURRENCY_ID := "analytics.invalid_currency_id"
const ANALYTICS_PLAYER_NOT_FOUND := "analytics.player_not_found"
const ANALYTICS_SESSION_NOT_FOUND := "analytics.session_not_found"
const ASSET_ASSET_NOT_FOUND := "asset.asset_not_found"
const GAME_GAME_NOT_FOUND := "game.game_not_found"
const GAME_INVALID_API_KEY := "game.invalid_api_key"
const GAME_MISSING_API_KEY := "game.missing_api_key"
const GAME_MISSING_STUDIO_ID := "game.missing_studio_id"
const GAME_COMMAND_ACHIEVEMENT_NOT_FOUND := "game_command.achievement_not_found"
const GAME_COMMAND_CURRENCY_NOT_FOUND := "game_command.currency_not_found"
const GAME_COMMAND_CURRENCY_SERVER_ONLY := "game_command.currency_server_only"
const GAME_COMMAND_NOT_A_WALLET := "game_command.not_a_wallet"
const GAME_COMMAND_NOT_AN_ACHIEVEMENT_RECORD := "game_command.not_an_achievement_record"
const GAME_COMMAND_PLAYER_DATA_NOT_FOUND := "game_command.player_data_not_found"
const GAME_COMMAND_PLAYER_DATA_NOT_LINKED_TO_TEMPLATE := "game_command.player_data_not_linked_to_template"
const GAME_COMMAND_PLAYER_TEMPLATE_NOT_FOUND := "game_command.player_template_not_found"
const GAME_COMMAND_RATE_LIMITED := "game_command.rate_limited"
const GAME_COMMAND_TEMPLATE_VALIDATION_FAILED := "game_command.template_validation_failed"
const GAME_CONFIG_CONFIG_NOT_FOUND := "game_config.config_not_found"
const GAME_CONFIG_FEATURE_CONFIG_NOT_FOUND := "game_config.feature_config_not_found"
const GAME_CONFIG_INVALID_TAG := "game_config.invalid_tag"
const GAME_CONFIG_PLAYER_NO_GAME_VERSION := "game_config.player_no_game_version"
const GAME_CONFIG_PLAYER_NOT_FOUND := "game_config.player_not_found"
const GAME_PATCH_GAME_CONFIG_NOT_FOUND := "game_patch.game_config_not_found"
const GAME_PATCH_PATCH_NOT_FOUND := "game_patch.patch_not_found"
const GAME_VERSION_GAME_VERSION_BY_NAME_NOT_FOUND := "game_version.game_version_by_name_not_found"
const GAME_VERSION_GAME_VERSION_NOT_FOUND := "game_version.game_version_not_found"
const LEADERBOARD_NOT_FOUND := "leaderboard.not_found"
const LIVE_UPDATES_DISABLED := "live_updates.disabled"
const LOG_EVENT_GAME_NOT_FOUND := "log_event.game_not_found"
const MATCHMAKING_ALREADY_QUEUED := "matchmaking.already_queued"
const MATCHMAKING_MATCH_NOT_FOUND := "matchmaking.match_not_found"
const MATCHMAKING_NOT_PARTY_LEADER := "matchmaking.not_party_leader"
const MATCHMAKING_PARTY_TOO_LARGE := "matchmaking.party_too_large"
const MATCHMAKING_PLAYER_NOT_ELIGIBLE := "matchmaking.player_not_eligible"
const MATCHMAKING_QUEUE_HAS_OPEN_TICKETS := "matchmaking.queue_has_open_tickets"
const MATCHMAKING_QUEUE_NOT_FOUND := "matchmaking.queue_not_found"
const MATCHMAKING_SEARCH_INPUT_REQUIRED := "matchmaking.search_input_required"
const MATCHMAKING_TICKET_NOT_CANCELABLE := "matchmaking.ticket_not_cancelable"
const MATCHMAKING_TICKET_NOT_FOUND := "matchmaking.ticket_not_found"
const MATCHMAKING_VERSION_MISMATCH := "matchmaking.version_mismatch"
const MULTIPLAYER_ALREADY_IN_SESSION := "multiplayer.already_in_session"
const MULTIPLAYER_BACKFILL_NOT_FOUND := "multiplayer.backfill_not_found"
const MULTIPLAYER_BACKFILL_UNAVAILABLE := "multiplayer.backfill_unavailable"
const MULTIPLAYER_CANNOT_KICK_HOST := "multiplayer.cannot_kick_host"
const MULTIPLAYER_INVALID_JOIN_CODE := "multiplayer.invalid_join_code"
const MULTIPLAYER_INVALID_JOIN_TOKEN := "multiplayer.invalid_join_token"
const MULTIPLAYER_JOIN_CODE_UNAVAILABLE := "multiplayer.join_code_unavailable"
const MULTIPLAYER_KICKED := "multiplayer.kicked"
const MULTIPLAYER_MAX_PLAYERS_BELOW_SEATED := "multiplayer.max_players_below_seated"
const MULTIPLAYER_MINT_RATE_LIMITED := "multiplayer.mint_rate_limited"
const MULTIPLAYER_NO_OPEN_SEATS := "multiplayer.no_open_seats"
const MULTIPLAYER_NOT_A_PARTICIPANT := "multiplayer.not_a_participant"
const MULTIPLAYER_NOT_HOST := "multiplayer.not_host"
const MULTIPLAYER_SEAT_MINT_LIMIT := "multiplayer.seat_mint_limit"
const MULTIPLAYER_SESSION_CLOSED := "multiplayer.session_closed"
const MULTIPLAYER_SESSION_FULL := "multiplayer.session_full"
const MULTIPLAYER_SESSION_NOT_FOUND := "multiplayer.session_not_found"
const MULTIPLAYER_TARGET_NOT_A_PARTICIPANT := "multiplayer.target_not_a_participant"
const MULTIPLAYER_VERSION_MISMATCH := "multiplayer.version_mismatch"
const NOTIFICATION_TEMPLATE_NOT_FOUND := "notification_template.not_found"
const PARTY_ALREADY_IN_PARTY := "party.already_in_party"
const PARTY_CANNOT_KICK_LEADER := "party.cannot_kick_leader"
const PARTY_FULL := "party.full"
const PARTY_INVALID_INVITE_CODE := "party.invalid_invite_code"
const PARTY_NOT_A_MEMBER := "party.not_a_member"
const PARTY_NOT_FOUND := "party.not_found"
const PARTY_NOT_PARTY_LEADER := "party.not_party_leader"
const PARTY_TARGET_NOT_A_MEMBER := "party.target_not_a_member"
const PAYMENT_PROVIDER_CHECKOUT_FAILED := "payment_provider.checkout_failed"
const PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE := "payment_provider.credentials_unreadable"
const PAYMENT_PROVIDER_PROVIDER_NOT_FOUND := "payment_provider.provider_not_found"
const PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE := "payment_provider.provider_not_supported_here"
const PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER := "payment_provider.receipt_belongs_to_another_player"
const PAYMENT_PROVIDER_RECEIPT_INVALID := "payment_provider.receipt_invalid"
const PAYMENT_PROVIDER_RECEIPT_PENDING := "payment_provider.receipt_pending"
const PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH := "payment_provider.receipt_product_mismatch"
const PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED := "payment_provider.store_credentials_rejected"
const PAYMENT_PROVIDER_STORE_UNAVAILABLE := "payment_provider.store_unavailable"
const PLAYER_ACCOUNT_ALREADY_LINKED := "player.account_already_linked"
const PLAYER_ACCOUNT_NOT_LINKED := "player.account_not_linked"
const PLAYER_APPLE_ACCOUNT_ALREADY_REGISTERED := "player.apple_account_already_registered"
const PLAYER_CANNOT_UNLINK_LAST_CREDENTIAL := "player.cannot_unlink_last_credential"
const PLAYER_DEVICE_ALREADY_REGISTERED := "player.device_already_registered"
const PLAYER_EMAIL_ALREADY_REGISTERED := "player.email_already_registered"
const PLAYER_EXPIRED_TOKEN := "player.expired_token"
const PLAYER_GAME_JWK_NOT_CONFIGURED := "player.game_jwk_not_configured"
const PLAYER_GAME_VERSION_ID_REQUIRED := "player.game_version_id_required"
const PLAYER_GOOGLE_ACCOUNT_ALREADY_REGISTERED := "player.google_account_already_registered"
const PLAYER_INVALID_LINK_REQUEST := "player.invalid_link_request"
const PLAYER_INVALID_LOGIN_CREDENTIALS := "player.invalid_login_credentials"
const PLAYER_INVALID_REFRESH_TOKEN := "player.invalid_refresh_token"
const PLAYER_INVALID_RESET_CODE := "player.invalid_reset_code"
const PLAYER_INVALID_TOKEN := "player.invalid_token"
const PLAYER_INVALID_VERIFICATION_CODE := "player.invalid_verification_code"
const PLAYER_MISSING_TOKEN := "player.missing_token"
const PLAYER_NAME_ALREADY_REGISTERED := "player.name_already_registered"
const PLAYER_NO_EMAIL_ACCOUNT := "player.no_email_account"
const PLAYER_OAUTH_FAILED := "player.oauth_failed"
const PLAYER_PLAYER_NOT_FOUND := "player.player_not_found"
const PLAYER_STEAM_ACCOUNT_ALREADY_REGISTERED := "player.steam_account_already_registered"
const PLAYER_BAN_PLAYER_NOT_FOUND := "player_ban.player_not_found"
const PLAYER_DATA_NOT_FOUND := "player_data.not_found"
const PLAYER_DATA_PLAYER_NOT_FOUND := "player_data.player_not_found"
const PLAYER_INVENTORY_ALREADY_USED := "player_inventory.already_used"
const PLAYER_INVENTORY_INVENTORY_ENTRY_NOT_FOUND := "player_inventory.inventory_entry_not_found"
const PLAYER_INVENTORY_PLAYER_NOT_FOUND := "player_inventory.player_not_found"
const PLAYER_TEMPLATE_NOT_FOUND := "player_template.not_found"
const PLAYER_TEMPLATE_NOT_FOUND_BY_NAME := "player_template.not_found_by_name"
const REQUEST_CONFLICT := "request.conflict"
const REQUEST_FAILED := "request.failed"
const REQUEST_FORBIDDEN := "request.forbidden"
const REQUEST_METHOD_NOT_ALLOWED := "request.method_not_allowed"
const REQUEST_NOT_FOUND := "request.not_found"
const REQUEST_PAYLOAD_TOO_LARGE := "request.payload_too_large"
const REQUEST_RATE_LIMITED := "request.rate_limited"
const REQUEST_UNAUTHORIZED := "request.unauthorized"
const REQUEST_VALIDATION_FAILED := "request.validation_failed"
const SHOP_CURRENCY_NOT_HELD := "shop.currency_not_held"
const SHOP_CURRENCY_TEMPLATE_NOT_FOUND := "shop.currency_template_not_found"
const SHOP_IDEMPOTENCY_KEY_REUSED := "shop.idempotency_key_reused"
const SHOP_INSUFFICIENT_FUNDS := "shop.insufficient_funds"
const SHOP_INVALID_PURCHASE_STATUS := "shop.invalid_purchase_status"
const SHOP_ITEM_NOT_FOR_SALE := "shop.item_not_for_sale"
const SHOP_ITEM_NOT_FOUND := "shop.item_not_found"
const SHOP_MALFORMED_REWARD := "shop.malformed_reward"
const SHOP_NOT_A_REAL_CURRENCY_ITEM := "shop.not_a_real_currency_item"
const SHOP_PACK_GRANTS_NOTHING := "shop.pack_grants_nothing"
const SHOP_PLAYER_MISMATCH := "shop.player_mismatch"
const SHOP_PLAYER_NOT_FOUND := "shop.player_not_found"
const SHOP_PURCHASE_NOT_FOUND := "shop.purchase_not_found"
const SHOP_REAL_CURRENCY_NEEDS_CHECKOUT := "shop.real_currency_needs_checkout"
const SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE := "shop.real_currency_settlement_unavailable"
const SHOP_REWARD_CURRENCY_NOT_HELD := "shop.reward_currency_not_held"
const SHOP_SHOP_NOT_FOUND := "shop.shop_not_found"
const SHOP_WALLET_NOT_FOUND := "shop.wallet_not_found"
const SHOP_WEBHOOK_PROVIDER_UNKNOWN := "shop.webhook_provider_unknown"
const SHOP_ITEM_SHOP_ITEM_NOT_FOUND := "shop_item.shop_item_not_found"
const SHOP_ITEM_SHOP_NOT_FOUND := "shop_item.shop_not_found"

## The coded error the server returned, or one of the codes above.
var code: String = UNKNOWN

## Text safe to log. Not safe to show a player verbatim.
var message: String = ""

## HTTP status, or 0 when the request never reached the server.
var status: int = 0

## The server's own message, when it sent one with its error code. Empty for
## client-side failures and for answers carrying no Flock error code.
var server_message: String = ""

## How to fix it, given where the failure was made when that place knows better
## than the code does (an answer from asset storage rather than the Flock server).
## Empty otherwise; [method hint] is the one to read.
var fix: String = ""

## True when a call that spends or grants may have gone through even though it
## failed: no answer came back, the server failed, or its answer could not be read.
## Set by a purchase, a store purchase's redemption, a consume and a grant of funds, and by
## any call that writes when, once it was sent, the game cancelled it or Flock's node left the
## scene tree. Read the wallet and the inventory before offering the same thing again; a
## redemption is made again instead, the store's purchase left unfinished meanwhile.
var outcome_unknown: bool = false


static func make(p_code: String, p_message: String, p_status: int = 0, p_server_message: String = "") -> FlockError:
	var e := FlockError.new()
	e.code = p_code
	e.message = p_message
	e.status = p_status
	e.server_message = p_server_message
	return e


## Classifies an HTTP error status that carried no coded error body.
##
## With no message of its own, the failure reads as what the status means. Flock's
## game API always gives a reason, so this is mostly read on answers from something
## else: a proxy, a captive portal, another server.
static func from_status(p_status: int, p_message: String = "") -> FlockError:
	var text := p_message if not p_message.is_empty() else describe_status(p_status)
	return FlockError.make(code_for_status(p_status), text, p_status)


## A redirect the SDK did not follow, naming [param location] (its Location header)
## when the server gave one.
static func redirected(p_status: int, location: String = "") -> FlockError:
	var to := " to %s" % [location] if not location.is_empty() else ""
	return FlockError.make(REDIRECTED,
		"The server answered HTTP %d, a redirect%s, which the SDK does not follow" % [p_status, to], p_status)


## Gives this failure the fix the place that made it knows, and returns it.
func with_fix(p_fix: String) -> FlockError:
	fix = p_fix
	return self


## What a failed status means, for an answer that gave no reason of its own.
static func describe_status(p_status: int) -> String:
	match p_status:
		400: return "The server could not use the request"
		401: return "The server did not accept the request's credentials"
		403: return "The server refused to do this"
		404: return "The server found nothing at this address"
		405: return "The server does not take this kind of request at this address"
		408: return "The server stopped waiting for the request"
		409: return "The request clashes with what the server holds now"
		413: return "The request is larger than the server accepts"
		422: return "The server refused a value in the request"
		429: return "The server is getting too many requests from this game"
	if p_status >= 500:
		return "The server failed while handling the request"
	return "The server refused the request"


## Why an exchange never got an answer, from the result Godot's HTTPRequest gave.
## The number alone ("5") says nothing to the developer reading it.
static func describe_transport(p_result: int) -> String:
	match p_result:
		HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH:
			return "the answer was cut short"
		HTTPRequest.RESULT_CANT_CONNECT:
			return "the connection was refused or never opened"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "the host name did not resolve"
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return "the connection broke"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return ("the TLS handshake failed: the address uses https on a port that does not speak TLS, "
				+ "or the server's certificate is not trusted (expired, self-signed, issued for another "
				+ "host, or the device clock is wrong)")
		HTTPRequest.RESULT_NO_RESPONSE:
			return "the server sent no response"
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			return "the answer was larger than the download limit"
		HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED:
			return "the answer could not be decompressed"
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN:
			return "the file to download into could not be opened"
		HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			return "the downloaded file could not be written to disk"
		HTTPRequest.RESULT_REQUEST_FAILED:
			return "the request could not be sent"
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			return "the server answered with a redirect, which is not followed"
		HTTPRequest.RESULT_TIMEOUT:
			return "no answer in time"
	return "the exchange failed (HTTPRequest result %d)" % [p_result]


static func code_for_status(p_status: int) -> String:
	match p_status:
		401: return UNAUTHORIZED
		402: return PAYMENT_REQUIRED
		403: return FORBIDDEN
		404: return NOT_FOUND
		408: return TIMEOUT
		409: return CONFLICT
		422: return VALIDATION_FAILED
		429: return RATE_LIMITED
	if p_status >= 500:
		return SERVER_ERROR
	return UNKNOWN


## Whether the server actually answered.
##
## [b]A timeout counts as "did not answer", and the reason is a timing race.[/b]
## Godot does report `RESULT_CANT_CONNECT` for an unreachable host — but only
## once the OS gives up on the TCP connect, which on Windows loopback takes about
## 30 seconds. `HTTPRequest.timeout` runs its own clock in parallel, so whenever
## [member FlockConfig.request_timeout_seconds] is shorter than the platform's
## connect timeout, Godot's timer fires first and the failure surfaces as
## `RESULT_TIMEOUT` instead. Measured on 4.7.1: the same unreachable port reports
## `CANT_CONNECT` after ~30s with no timeout set, and `TIMEOUT` at 20s with one.
##
## The SDK's default is 30s — right at that boundary — so an unreachable server
## reaches us as a timeout far more often than not. Treating a timeout as though
## the server replied would therefore leave the offline latch rarely able to arm
## and the offline path mostly dead.
##
## Use this rather than comparing codes by hand — the set of codes that mean
## "never arrived" is not obvious and has already been got wrong once.
func reached_server() -> bool:
	return code != NETWORK_UNREACHABLE and code != TIMEOUT


## True when re-sending the same request could plausibly succeed.
##
## A 5xx is transient except a setting on the server that no attempt can clear:
## [code]player.game_jwk_not_configured[/code], a payment provider's stored keys the
## server cannot use, and a server with no address for a web checkout to confirm into.
##
## [b]Retry policy depends on this, so the exclusions matter more than the
## inclusions.[/b] A 402 is a quota or billing refusal and a 409 is a conflict —
## both will refuse identically forever, and retrying only delays the error the
## caller needs to see. A 422 is the SDK sending something malformed; that is a
## bug to fix, not a condition to wait out.
##
## Idempotency is a separate question this does not answer: a transient failure on
## a non-idempotent route (a consume, a funds grant) still must not be re-sent,
## because the server may already have applied it.
func is_transient() -> bool:
	if code == NETWORK_UNREACHABLE or code == TIMEOUT:
		return true
	if code in [PLAYER_GAME_JWK_NOT_CONFIGURED, PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE,
			SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE]:
		return false
	if status == 408 or status == 429:
		return true
	return status >= 500


## Whether the server authoritatively refused this, so re-sending it can never
## succeed.
##
## [b]Not the inverse of [method is_transient].[/b] That answers "is another
## attempt worth making right now"; this answers "did the server decide", which
## is a different question with three cases that fall between them.
##
## [b]An unreadable response is not a refusal.[/b] It says the SDK could not make
## sense of what came back, which is silent on whether the server applied the
## write — a captive portal answering HTML with a 200 arrives here. Judged by
## status it looks transient and stalls a queue forever; judged by kind it looks
## permanent and discards something the server never saw. Keeping it is the
## recoverable mistake.
##
## [b]Nor is a refusal of the game's setup[/b]: `game.*` and `game_version.*` codes
## (the API key, a version of another game) and a bare 404 (an address no Flock
## route answers) refuse every request alike and clear when the setup is fixed, so a
## queue that dropped its entries for one would lose a player's writes to a typo.
##
## [b]Nor are the payment refusals that are not final[/b]: a store payment still
## pending, a store refusing the game's own keys, and a payment provider not connected
## or paused. The same store receipt redeems once the payment or the setup is done.
##
## [b]401 is not a refusal either[/b] — it clears on the next sign-in. And a 403
## is only this backend's answer when it carries a coded body; a bare one came
## from a proxy or gateway that never consulted the backend at all.
##
## [b]Lives here rather than on a provider because two surfaces now need the same
## verdict.[/b] The offline write queue and the waiting analytics events both have to
## decide whether to drop an entry or keep retrying it, and a second copy of this
## reasoning is a copy that drifts — the two would disagree about a status
## neither author thought about, in the one code path whose bugs are silently
## discarded player data.
func is_permanently_refused() -> bool:
	if code == INVALID_RESPONSE:
		return false
	# About the game's setup, not what was sent: the key, the version, or an address
	# no Flock route answers. Every request is refused the same way until the setup is
	# fixed, and then the same request succeeds.
	if _is_about_the_games_key_or_version() or (status == 404 and code.begins_with("flock.")):
		return false
	if code in [PAYMENT_PROVIDER_RECEIPT_PENDING, PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED,
			PAYMENT_PROVIDER_PROVIDER_NOT_FOUND]:
		return false
	if status == 401 or code == UNAUTHORIZED:
		return false
	if status == 403:
		return not code.begins_with("flock.")
	if status == 408 or status == 429:
		return false
	return status >= 400 and status < 500


## Whether the server refused the game's API key or its version, rather than what was
## sent: a queued entry it answered for is kept and spends none of its tries.
func _is_about_the_games_key_or_version() -> bool:
	return code.begins_with("game.") or code.begins_with("game_version.")


## What to do about this failure: the [member fix] given where it was made, else
## the code's advice, else the advice for its kind of failure
## ([method FlockErrorHints.for_failure]). Never empty.
##
## [b]Deliberately not folded into [member message].[/b] `message` is what the
## server said, and callers log it, compare it and show it — changing it to a
## composed string would rewrite text that existing code already depends on. A
## hint is a second, separate thing: advice the SDK adds, which a caller opts
## into. [method describe] is there for the common case of wanting both.
func hint() -> String:
	return fix if not fix.is_empty() else FlockErrorHints.for_failure(self)


## The failure and how to fix it, as one line a developer can act on: the message,
## then a "Fix:" line. Always safe to log rather than something to guard.
func describe() -> String:
	return "%s\nFix: %s" % [message, hint()]


func _to_string() -> String:
	var head := ("FlockError(%s, status=%d): %s" % [code, status, message]) if status > 0 \
		else ("FlockError(%s): %s" % [code, message])
	return "%s\nFix: %s" % [head, hint()]
