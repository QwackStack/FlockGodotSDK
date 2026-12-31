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
## symbol this SDK does not have is worse than no hint, because it sends a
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
## `Flock.player.add_game_funds()` adds a currency to it.
const WALLET_HOLDS_TEMPLATE_CURRENCIES := "A wallet holds the currencies of its game version's " \
	+ "currency template, each starting at zero when the player registers."

## Why a player has no wallet and how they get one: the fix of a purchase refused for it, and of
## `Flock.player.get_wallet()`.
const PLAYER_HAS_NO_WALLET := "This player has no wallet in this game version. The server makes a " \
	+ "player's wallet when the player registers, from the version's currency template, and moves it to a " \
	+ "new game version when the player signs in again (with a sign-in call, not a restored session). So " \
	+ "a player who registered under another game version gets theirs by signing in again under " \
	+ "this build's version (`FlockConfig.game_version_id`). A player who registered before any " \
	+ "currency template existed has no wallet and is never given one: create the template " \
	+ "before players register. After signing a player in again, call " \
	+ "`Flock.player.clear_player_data_cache()` so their wallet is read again."

## Where a game's payment providers are connected, paused and given their keys.
const PAYMENTS_PAGE := "Monetization > Payments in the dashboard"

## A receipt the store has not settled yet is never finished at the store, so it
## comes back to be sent again.
const SEND_THE_RECEIPT_AGAIN_LATER := "leave the store's purchase unfinished and redeem the same " \
	+ "receipt again later with " + REDEEM_CALLS + "."

## The calls that redeem a store's purchase.
const REDEEM_CALLS := "`Flock.shop.redeem_google_play_purchase()` or `Flock.shop.redeem_app_store_purchase()`"

## Google refunds a purchase nobody finished within three days, so a fix the
## studio makes has that long to save the sale.
const GOOGLE_REFUNDS_UNFINISHED := "Google Play refunds a purchase left unfinished for three days, " \
	+ "so fix it within that time."

## A setup fault met while redeeming a store receipt: the player has paid the
## store, and nothing was kept.
const PAID_IN_THE_STORE_ALREADY := " If this came from redeeming a store receipt, the player has " \
	+ "already paid the store: leave the store's purchase unfinished, and the same receipt redeems " \
	+ "once this is fixed, with " + REDEEM_CALLS + ". " + GOOGLE_REFUNDS_UNFINISHED

## A store refusing the game's own keys is fixed by the studio, never by the player.
const STORE_KEYS_FIX := "check the App Store or Google Play keys under " + PAYMENTS_PAGE \
	+ ", that the Google service account has access to the app in the Google Play Console, and " \
	+ "that the Google Play Android Developer API is turned on in the key's Google Cloud project."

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
		"The server got this sign-in without a game version. The SDK sends "
		+ "`FlockConfig.game_version_id` on every request, so something between the game and the "
		+ "server (a proxy) dropped the `X-Game-Version-ID` header: let it through.",

	# ── Credentials and registration ────────────────────────────────────────
	"player.invalid_login_credentials":
		"No account matches these credentials. Signing in never creates an account: call the "
		+ "matching `Flock.auth.register_with_*()` once first.",
	"player.name_already_registered":
		"Player names are unique per game. Call `Flock.auth.is_name_available()` before "
		+ "registering, or leave the display name empty and let the server assign one.",
	"player.device_already_registered":
		"This device id already has an account. Use `Flock.auth.sign_in_with_device()` instead of "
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
		+ "`Flock.auth.restore_sign_in()` on launch to recover a saved sign-in.",
	"player.expired_token":
		"The player's access token had expired, so the server did nothing with this call. The SDK "
		+ "renews an expired token and sends the call once more, a purchase, a consume and a grant of "
		+ "funds included, so this means the renewal did not go through. If `Flock.events.sign_in_expired` "
		+ "fired, the server refused it: send the player back to sign-in. Otherwise the renewal could "
		+ "not reach the server, or the player signed out or changed while the call was out: make the "
		+ "call again once the server can be reached. `Flock.auth.sign_out()` renews an expired token "
		+ "too, and answers this only when that renewal did not go through; it still signs the player "
		+ "out on this device.",
	"player.invalid_token":
		"The server could not read the access token. If it was restored from disk, the stored "
		+ "sign-in is unusable — clear it by calling `Flock.auth.sign_out()` and sign in again.",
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
	"game_version.game_version_not_found":
		"The server has no game version with the id in `FlockConfig.game_version_id` for this API key. "
		+ "Either the id does not exist, or it belongs to another game than `FlockConfig.api_key`: check "
		+ "the two are a pair, copying both from the same game in the dashboard.",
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
		+ "in a short time: send writes less often, several values together. Listing sessions "
		+ "(`Flock.multiplayer_service.browse_sessions()`) is limited per player, 30 times a minute by "
		+ "default: refresh the list when the player asks, not every frame. A limit on "
		+ "how many of a thing a player may hold, such as pending scheduled notifications: cancel "
		+ "some, as waiting will not help.",
	# ── The studio's plan ───────────────────────────────────────────────────
	"API_CALLS_LIMIT_EXCEEDED":
		"The studio has made every API call its Flock plan allows for this period, so the server "
		+ "refuses calls until the period resets or the plan is raised in the dashboard. Writes queued "
		+ "while offline and analytics events are kept and sent again, with a growing wait, for up to 50 "
		+ "answered attempts each.",
	"ANALYTICS_EVENTS_LIMIT_EXCEEDED":
		"The studio has recorded every analytics event its Flock plan allows for this period, so the "
		+ "server refuses more until the period resets or the plan is raised in the dashboard. The "
		+ "events this SDK queued are kept and sent again, with a growing wait, for up to 50 answered "
		+ "attempts; other calls are not affected.",
	"request.failed":
		"The server could not complete the request; the message is its own reason. Try again later, "
		+ "and check the server is running if it lasts.",

	# ── The SDK's own codes ─────────────────────────────────────────────────
	FlockError.NOT_INITIALIZED:
		"Call `Flock.initialize(config)` before using any provider, or commit a "
		+ "`res://flock_config.tres` so the autoload initializes itself on launch.",
	FlockError.NOT_SIGNED_IN:
		"This call needs a signed-in player. Sign in, or call `Flock.auth.restore_sign_in()` and "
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
	FlockError.REDIRECTED:
		"Set `FlockConfig.api_url` to the final https address the server answers on, the one the "
		+ "message names when the server gave it: an http address the server moves to https, or an "
		+ "old host that forwards to a new one, answers every call with a redirect. " + API_URL_ALONE,
	FlockError.INVALID_ARGUMENT:
		"Change the argument the message names, then make the call again.",
	FlockError.ITEM_NOT_OWNED:
		"The player holds no unused entry of that shop item: it was never bought, or its entries were "
		+ "used (on another device, say) or taken back by a refund. Offer to use an item only while "
		+ "`Flock.shop.get_owned_item_counts()` counts it. `consume_one()` takes the shop item's id "
		+ "(`FlockShopItem.id`), not an inventory entry's.",
	FlockError.CANCELLED:
		"Nothing needs fixing if the game cancelled this call or the player signed out; otherwise "
		+ "make the call again. When `outcome_unknown` is true it may still go through: read the "
		+ "player's wallet and inventory before offering the same thing again. If it was redeeming a store purchase, redeem it again "
		+ "while the player who paid is signed in.",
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
		+ "features could be resolved. The player needs to have played a build that sets "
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
		"No player with that id. Call `Flock.player.get_my_ban()` to ask about the signed-in "
		+ "player, rather than passing an id stored from another environment.",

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
		"No shop item has that id in this game. " + SHOP_ITEM_ID_FROM_SHOP + PAID_IN_THE_STORE_ALREADY,
	"shop_item.shop_not_found":
		"No shop has that id in this game, or the shop is set to Inactive in the dashboard, which "
		+ "players' reads cannot see. `Flock.shop.get_items_by_shop()` takes the shop's id "
		+ "(`FlockShop.id`, read with `get_all()` or `get_by_name()`), not its name.",
	"shop.shop_not_found":
		"No shop by that name in this build's game version, or by that id in this game. A shop "
		+ "belongs to one game version: create it in the dashboard under the version this build "
		+ "runs (`FlockConfig.game_version_id`), and give its name exactly as the dashboard shows it, "
		+ "letter case included. A shop set to Inactive in the dashboard answers this too: set it to "
		+ "Active to sell from it again.",
	"shop.item_not_for_sale":
		"The item, or the shop it sits in, is set to Inactive in the dashboard, so it is not sold right "
		+ "now. Set both to Active in the dashboard to sell it again. `Flock.shop.get_all()`, "
		+ "`get_by_name()` and `get_items_by_shop()` leave inactive items out, but `get_item()` does not. "
		+ "This refusal drops the shops this SDK had cached, so read the shop again and offer only what "
		+ "it lists.",
	"shop.player_mismatch":
		"While the main player is signed in, a purchase buys for that player only, and "
		+ "`Flock.shop.purchase_for_player()` naming anyone else, a local player included, is refused. "
		+ "Call `Flock.shop.purchase()`, which buys for the signed-in player. A local player has no "
		+ "shop of its own: to buy for one, sign the main player out and sign in as that player "
		+ "through `Flock.auth`.",
	"shop.player_not_found":
		"No player has that id in this game. Call `Flock.shop.purchase()` to buy for the signed-in "
		+ "player; a player id from another game or another backend is not found."
		+ PAID_IN_THE_STORE_ALREADY,
	"shop.insufficient_funds":
		"The player cannot afford this item. Offer it only while `can_afford(item)` is true on the wallet "
		+ "`Flock.player.get_wallet()` answers.",
	"shop.wallet_not_found":
		PLAYER_HAS_NO_WALLET + PAID_IN_THE_STORE_ALREADY,
	"shop.currency_template_not_found":
		"This game version has no currency template (a player-data template tagged currency), so no "
		+ "player has a wallet to pay from. Create one in the dashboard under the version this build "
		+ "runs (`FlockConfig.game_version_id`). Players who registered under this version before it "
		+ "existed have no wallet and are not given one; players with a wallet from another version "
		+ "get it moved here when they sign in again." + PAID_IN_THE_STORE_ALREADY,
	"shop.currency_not_held":
		"The player's wallet has no balance in the item's currency. " + WALLET_HOLDS_TEMPLATE_CURRENCIES
		+ " Price the item in one of those, or add the currency to the currency template in the "
		+ "dashboard.",
	"shop.reward_currency_not_held":
		"The reward pays out a currency the player's wallet does not have. "
		+ WALLET_HOLDS_TEMPLATE_CURRENCIES + " Reward one of those, or add the currency to the "
		+ "currency template in the dashboard." + PAID_IN_THE_STORE_ALREADY,
	"shop.real_currency_needs_checkout":
		"This item is priced in a currency the game's currency config lists as real money, and "
		+ "`Flock.shop.purchase()` takes real money only for the signed-in player, once "
		+ "`Flock.store.start()` was called and not refused: on Android it takes the payment in Google Play. If it "
		+ "was, buy again: the item became real money after the game read it. On iOS, or with another store plugin, "
		+ "let the player pay there and deliver it with " + REDEEM_CALLS + ". To sell it for game currency, price it in a game currency in the dashboard.",

	# ── Payments: store receipts, web checkouts and the purchase reads ──────
	"payment_provider.receipt_invalid":
		"The store did not confirm this purchase, so nothing was granted; the message says why. A "
		+ "store answer that was \"unreadable\" or \"unexpected\", one Flock \"could not read\", or "
		+ "one that \"returned no product id\": the store had a bad moment, so "
		+ SEND_THE_RECEIPT_AGAIN_LATER + " Missing ids (the App Store's transaction id; Google Play's "
		+ "product id and purchase token, both required): send the receipt exactly as the store "
		+ "handed it over. \"Google returned 400\" or \"404\" for every receipt, or Apple not "
		+ "recognising every transaction, is a setting: check the Google Play package name or the "
		+ "App Store bundle id under " + PAYMENTS_PAGE + ". Otherwise the answer is final for this "
		+ "receipt and sending it again changes nothing: the store does not know it, or reports it "
		+ "refunded, revoked or cancelled. An older Flock server also sends this code for three "
		+ "causes newer ones give codes of their own. \"Apple returned 401\" or \"403\", \"Google "
		+ "rejected the service account\", or Google returning 401 or 403: the store refused this "
		+ "game's own keys, not the receipt, so " + STORE_KEYS_FIX + " The store answering that it "
		+ "was busy or failing (status 429, or 500 and above, here or on Google's service account), "
		+ "or \"Could not reach\" (status 502): the store was busy or down. \"purchase state is 2\": "
		+ "Google is still waiting for the player's payment. In those last two, "
		+ SEND_THE_RECEIPT_AGAIN_LATER,
	"payment_provider.store_unavailable":
		"Flock could not ask the store about this receipt: the store was busy, down or out of reach, "
		+ "or Flock could not get its own Google token just then. Nothing is known about the purchase "
		+ "yet and this call granted nothing, and it is neither a fake receipt nor a setting, so "
		+ SEND_THE_RECEIPT_AGAIN_LATER,
	"payment_provider.store_credentials_rejected":
		"The store refused this game's own keys, so the receipt could not be checked; it may well be "
		+ "genuine, and nothing was granted. To fix it, " + STORE_KEYS_FIX + " When the message says "
		+ "Flock cannot act as an account, that is the Google service account the dashboard set up "
		+ "for the game: it is gone, or Flock may no longer use it, so connect Google Play again. "
		+ "Leave the store's purchase unfinished: once the keys are fixed, the same receipt goes "
		+ "through. " + GOOGLE_REFUNDS_UNFINISHED,
	"payment_provider.receipt_pending":
		"Google is still waiting for the player's payment (a slow way to pay, such as cash at a "
		+ "shop), so nothing was paid or granted yet: " + SEND_THE_RECEIPT_AGAIN_LATER,
	"payment_provider.receipt_belongs_to_another_player":
		"This store purchase is another player's, not the signed-in player's, so nothing was granted; "
		+ "the message says how. \"belongs to a different player\": the store keeps an account token "
		+ "with the purchase, and it is not the signed-in player's. Either the purchase was started "
		+ "for another Flock player, so leave it unfinished until that player signs in on this "
		+ "device; or the game set a value of its own as the store's account token (Google Play's "
		+ "obfuscated account id, the App Store's app account token), which Flock never matches: set "
		+ "what `Flock.shop.get_store_account_token()` answers there. \"redeemed by "
		+ "another player\": another player already redeemed this receipt, and it delivers nothing "
		+ "more. Redeem a receipt while the player who bought it is signed in.",
	"payment_provider.receipt_product_mismatch":
		"The receipt is not for this shop item; the message says which way. \"This item has no ... "
		+ "product id configured\": enter the item's product id for that store under Store product "
		+ "IDs on the shop item in the dashboard, exactly as App Store Connect or the Google Play "
		+ "Console shows it. \"Receipt is for 'X', but this item sells 'Y'\": the player bought the "
		+ "store product X, so redeem the receipt for the shop item whose store product id is X, or "
		+ "correct this item's id if it was entered wrong." + PAID_IN_THE_STORE_ALREADY,
	"payment_provider.provider_not_supported_here":
		"That payment provider cannot be used for this. A store receipt names its store as "
		+ "apple_app_store or google_play, in lower case exactly; tap, moyasar and stripe take "
		+ "payments through a web checkout, which has no receipt to redeem, and any other name is not "
		+ "a payment provider Flock knows.",
	"payment_provider.provider_not_found":
		"This game has no active payment provider by that name: it was never connected, or it is "
		+ "paused (the message reads the same for both). Connect it with the game's own keys under "
		+ PAYMENTS_PAGE + ", or turn Active back on for a paused one. If the dashboard shows it "
		+ "connected and active, check `FlockConfig.api_key` is the key of that game."
		+ PAID_IN_THE_STORE_ALREADY,
	"payment_provider.credentials_unreadable":
		"The server cannot use the keys stored for this payment provider, so nothing was checked or "
		+ "granted, and trying again will not help: it is a setting of the game, not of the player. "
		+ "Enter the provider's keys again under " + PAYMENTS_PAGE + ". The App Store's private key "
		+ "is the whole text of the .p8 file Apple gave you, its BEGIN and END lines included; Google "
		+ "Play's service account JSON is the whole key file Google gave you. If saving them is "
		+ "refused because encryption is unavailable, the Flock server has no key to keep secrets "
		+ "with, which nothing in the game can change; whoever runs that server sets one."
		+ PAID_IN_THE_STORE_ALREADY,
	"payment_provider.checkout_failed":
		"The payment provider would not open a checkout, so nothing was charged; the message carries "
		+ "the provider's own answer. Keys the provider refuses are fixed under " + PAYMENTS_PAGE
		+ "; a price in a currency the provider does not take is fixed in the Real Currencies of the "
		+ "currency config, whose code must be one the provider accepts, such as USD. A price below "
		+ "the smallest amount the provider charges (Stripe answers \"amount_too_small\", after "
		+ "converting it to the studio's own currency) is fixed by raising the item's price in the "
		+ "dashboard. A provider that was down, timed out, or answered with something Flock could not "
		+ "read (\"not valid JSON\", \"no payment URL\") recovers: the player can start the "
		+ "checkout again later.",
	"shop.not_a_real_currency_item":
		"This item is priced in a game currency, so it is bought from the player's wallet with "
		+ "`Flock.shop.purchase()`, never through a web checkout or a store: a checkout opens for "
		+ "real-money items only. The server reads an item's currency as real money only when the "
		+ "currency config of this build's game version lists it under Real Currencies, so a "
		+ "version with no currency config, or one that leaves the currency out, answers this too: "
		+ "add the item's currency to that version's Real Currencies in the dashboard.",
	"shop.real_currency_settlement_unavailable":
		"No web checkout can be opened for this game, so nothing was charged; the message says why. "
		+ "\"no web payment provider configured\" (status 422): connect Tap Payments, Moyasar or "
		+ "Stripe under " + PAYMENTS_PAGE + ", or turn Active back on for a paused one. "
		+ "\"PAYMENT_WEBHOOK_BASE_URL is not configured\" (status 503): the Flock server itself is "
		+ "not set up to confirm payments, which nothing in the game can change; whoever runs that "
		+ "server sets it.",
	"shop.webhook_provider_unknown":
		"The server could not tell which web checkout provider to use; the message says why. \"does "
		+ "not open web checkouts\": the provider named is a store (apple_app_store, google_play) or "
		+ "a name Flock does not know; name stripe, tap or moyasar, in lower case. \"Several payment "
		+ "providers are active\": name one of those the message lists in "
		+ "`FlockStoreSettings.payment_provider`, or pause the others under " + PAYMENTS_PAGE + ".",
	"shop.invalid_purchase_status":
		"Purchases were listed by a status the server does not have, so nothing was read. Ask for "
		+ "pending, paid, failed, expired or refunded, in lower case, or leave the status out for "
		+ "every purchase.",
	"shop.purchase_not_found":
		"The signed-in player has no purchase with that id in this game; another player's purchase "
		+ "answers the same way. A purchase's id is the one its checkout or redeem returned; an id "
		+ "from another game, or from another Flock server, is not found. An older Flock server also "
		+ "sends this code, with status 422, for a purchase list asked for by a status it does not "
		+ "have: ask for pending, paid, failed, expired or refunded.",
	"shop.idempotency_key_reused":
		"Nothing was bought: the server already used this purchase's key for another shop item. The SDK "
		+ "makes a new key for every purchase, so call `Flock.shop.purchase()` again; if it keeps "
		+ "happening, it is a fault in the SDK to report.",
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
	"flock.store_not_available":
		"`Flock.store.start()` takes payments in Google Play on Android, and on a web page on Windows, macOS, "
		+ "Linux and the web: name `stripe`, `tap` or `moyasar` there, or no provider at all. On iOS, or with another "
		+ "store plugin, let the player pay there and deliver the purchase with " + REDEEM_CALLS + ".",
	"flock.payment_pending":
		"Do not give the item yet. Tell the player it arrives once the payment goes through: Flock then delivers it "
		+ "and `purchase_completed` reports it, in a later launch if need be.",
	"flock.item_already_owned":
		"Call `Flock.store.restore()` and read the inventory. A purchase Flock had not delivered is sent by itself, and "
		+ "`purchase_completed` reports it. If this Google account bought it for another Flock player, only that player has it.",
	"flock.product_not_in_store":
		"Check the item's Google Play product id under Store product IDs in the Flock dashboard against Google Play "
		+ "Console: same spelling, a one-time product, active, and sold in the player's country. A new product can take a few "
		+ "hours to appear. `Flock.store.check_setup()` lists every such item.",
	"flock.payment_declined":
		"Let the player buy again: that opens a new checkout. Unless the payment was refunded, the page that "
		+ "opened may still take another card, so ask the player to close it first.",
	"flock.checkout_expired":
		"Let the player buy again: that opens a new checkout.",
	"flock.asset_url_expired":
		"The download link had expired. Links are signed for about eight minutes, and the SDK "
		+ "already refetches the record and retries once — seeing this means the second link "
		+ "expired too, which points at a clock skew or a very slow connection. If you drove the "
		+ "transfer yourself from `FlockAsset.download_url`, re-read the asset for a fresh one.",
	"flock.asset_not_saved":
		"This device could not keep the downloaded file. Free some disk space, and check the folder "
		+ "it is saved to can be written: `Flock.assets.cache_directory()`, set by "
		+ "`FlockConfig.asset_cache_directory`.",
	"flock.asset_decode_failed":
		"The bytes are not the kind that was asked for. Check `FlockAsset.extension_type` before "
		+ "calling `Flock.assets.get_texture()` or `get_audio_stream()` — images decode from jpg, "
		+ "png, webp, bmp, tga, svg, ktx and dds, and audio from mp3, ogg and wav. Use "
		+ "`Flock.assets.get_bytes()` for anything else.",

	# ── Sign-in setup ───────────────────────────────────────────────────────
	"player.game_jwk_not_configured":
		"The game has no signing key on the server, so no player can be signed in: every sign-in, "
		+ "registration and token renewal that gets as far as issuing tokens fails this way. Nothing in the "
		+ "game fixes it, so this SDK sends the call once rather than again. A game created in the "
		+ "dashboard gets its key then, so ask Flock support to issue one for this game.",

	# ── Credentials and registration ────────────────────────────────────────
	"player.email_already_registered":
		"This email already has an account in this game. Sign in with "
		+ "`Flock.auth.sign_in_with_email()`, or start `Flock.auth.forgot_password()` if the player "
		+ "lost the password. A registration that got no answer may still have made the account, "
		+ "so after one, sign in with the same email and password before registering again.",
	"player.google_account_already_registered":
		"This Google account already has a player in this game. Sign in with "
		+ "`Flock.auth.sign_in_with_google()` instead of registering again.",
	"player.apple_account_already_registered":
		"This Apple account already has a player in this game. Sign in with "
		+ "`Flock.auth.sign_in_with_apple()` instead of registering again.",
	"player.steam_account_already_registered":
		"This Steam account already has a player in this game. Sign in with "
		+ "`Flock.auth.sign_in_with_steam()`, with a fresh session ticket, instead of registering again.",

	# ── Account linking and email codes ─────────────────────────────────────
	"player.invalid_link_request":
		"The link named the wrong kind of credential. `Flock.auth.link_oauth()` takes a provider "
		+ "that signs in with a token — google, apple, steam, facebook or discord; attach an email "
		+ "with `link_email()` and a device with `link_device()`. `Flock.auth.unlink()` cannot "
		+ "remove the Qwacks account link: the player manages that outside the game.",
	"player.account_not_linked":
		"This player has no credential from that provider to remove. Unlink only a provider "
		+ "`Flock.auth.list_linked_accounts()` lists; an unlink repeated after its answer was lost "
		+ "lands here too, because the first one already removed it.",
	"player.player_not_found":
		"The signed-in player no longer exists in this game: the access token is still valid, but "
		+ "the player behind it was removed from the server. Call `Flock.auth.sign_out()`, then sign "
		+ "in or register again.",
	"player.no_email_account":
		"This player has no email address to verify. Attach one with `Flock.auth.link_email()` "
		+ "first; `Flock.auth.list_linked_accounts()` shows whether the player has one.",
	"player.invalid_reset_code":
		"The reset was refused. In the order worth checking: use the newest code, since each "
		+ "`Flock.auth.forgot_password()` replaces the one before; a code lasts 30 minutes and works "
		+ "once; and the email must be the account's exactly as registered, letter case included. "
		+ "An unknown email gets this same answer on purpose — do not tell the player which it was. "
		+ "A reset made again after an earlier one got no answer lands here too, though that one may "
		+ "have set the new password: try signing in with it.",
	"player.invalid_verification_code":
		"The code did not match. Use the newest one, since each "
		+ "`Flock.auth.send_email_verification()` replaces the one before; a code lasts 30 minutes "
		+ "and works once. A check made again after an earlier one got no answer lands here too, though "
		+ "that one may have verified the address: read `email_verified` from "
		+ "`Flock.auth.list_linked_accounts()` before asking for a new code.",

	# ── Analytics ───────────────────────────────────────────────────────────
	"analytics.player_not_found":
		"The signed-in player does not exist in the game `FlockConfig.api_key` belongs to. "
		+ "Analytics sends the signed-in player's id, and a saved sign-in is only restored under the "
		+ "`api_key` it was made with, so the player was removed from the server, or the sign-in was "
		+ "made on another server under the same key. Call `Flock.auth.sign_out()` and sign in again; "
		+ "events queued under that player are dropped, as the server will never take them.",
	"analytics.session_not_found":
		"No session with that id in the game `FlockConfig.api_key` belongs to: the server no longer "
		+ "has it, usually because its data was reset since the session started, or the saved state "
		+ "came from an earlier build run against another game. Its end cannot be recorded and nothing "
		+ "needs fixing; the next "
		+ "`Flock.analytics.start_session()` starts a new one.",
	"analytics.invalid_currency_id":
		"The `currency_id` detail of `Flock.analytics.record_transaction()` must be a 26-character "
		+ "id of letters and digits. Leave it out unless you have one: the currency goes in "
		+ "`currency_code`, such as USD.",

	# ── Game and versions ───────────────────────────────────────────────────
	"game.game_not_found":
		"The game this API key belongs to was deleted in the dashboard; the key still passes, but "
		+ "the game is gone. Set `FlockConfig.api_key` to a key of a game that exists.",
	"game.missing_studio_id":
		"The game this API key belongs to has no studio on the server. The SDK sends no studio, "
		+ "whatever the message says, and nothing in the game can supply one: ask Flock support to "
		+ "attach the game to its studio.",
	"game_version.game_version_by_name_not_found":
		"No version with that name in the game `FlockConfig.api_key` belongs to. The match is "
		+ "exact, letter case and spaces included, so copy the name from the dashboard; a version "
		+ "of another game is not found.",
	"log_event.game_not_found":
		"The server found no game for this API key, so the log entries have nowhere to go. Check "
		+ "`FlockConfig.api_key` is a key of a game that exists in the dashboard.",

	# ── Commands ────────────────────────────────────────────────────────────
	"game_command.player_data_not_found":
		"That row belongs to another player or another game. With a player signed in, these calls "
		+ "write only that player's own rows: pass an id read for them with "
		+ "`Flock.player.get_my_data()` or `get_my_data_by_template()`, not one kept across sign-ins "
		+ "or read for another player. If the id is right, check `FlockConfig.api_key` is the key of "
		+ "the game that owns the row. An id with no row at all answers `player_data.not_found`.",
	"game_command.template_validation_failed":
		"The row does not match its template; the message names the field. Every field the template "
		+ "declares is required, nullable ones included, and no other field is allowed: check the "
		+ "name (letter case included), that none is missing, and the value's type. "
		+ "`Flock.player.update_player_data()` replaces the whole row, so build it from the row you "
		+ "read (`FlockPlayerData.data.to_dictionary()`). If the field named is one the call did not "
		+ "write, the template changed after the row was saved: write the whole row with "
		+ "`update_player_data()`, that field included. `unlock_achievement()` writes a date and time.",
	"game_command.rate_limited":
		"Too many writes to this one player-data row (by default the server takes 60 a minute per "
		+ "row), so this write was refused. Wait up to a minute and send it again; meanwhile send the "
		+ "fields together in one `Flock.player.update_player_data()` rather than one "
		+ "`update_player_data_field()` each, and save less often. Writes queued while offline count "
		+ "too and stay queued: call `Flock.player.flush_pending_writes()` after the wait.",
	"game_command.currency_server_only":
		"This game lets only the server change currency, so `Flock.player.add_game_funds()` and "
		+ "writes to the wallet row (the row of the template tagged currency) are refused. Hand out "
		+ "currency through the shop (`Flock.shop.purchase()`, `consume()`), a trigger set up in the "
		+ "dashboard, or the dashboard itself; or, if the game should grant it, turn off the game's "
		+ "server-only currency setting.",
	"game_command.not_a_wallet":
		"The row `Flock.player.add_game_funds()` wrote to is not a wallet: its template is not "
		+ "tagged currency. A `currency_template_id` passed to it must be the id of the template "
		+ "tagged currency. Without one, the SDK finds that template in the list it keeps for the "
		+ "launch, so after moving the currency tag in the dashboard call "
		+ "`Flock.player.clear_cache()` and try again.",
	"game_command.not_an_achievement_record":
		"The row `Flock.player.unlock_achievement()` wrote to is not an achievements row: its "
		+ "template is no longer tagged achievement. The SDK finds that template in the list it keeps "
		+ "for the launch, so after moving the achievement tag in the dashboard call "
		+ "`Flock.player.clear_cache()` and try again.",
	"game_command.achievement_not_found":
		"The achievements template declares no field by that name. Pass "
		+ "`Flock.player.unlock_achievement()` a field name from the `schema` of the template "
		+ "tagged achievement (`Flock.player.get_template_by_tag(\"achievement\")`), letter case "
		+ "included.",
	"game_command.player_data_not_linked_to_template":
		"The player's row has no player template, so the server cannot tell it is a wallet or an "
		+ "achievements row. This SDK finds the row through its template, so the row was changed or "
		+ "made outside the templates; no change to the call fixes it: the row has to be replaced on "
		+ "the server by one made from its template.",
	"game_command.player_template_not_found":
		"The row's player template no longer exists on the server, so the write cannot be checked "
		+ "against it. No change to the call fixes this: the row has to be repaired on the server.",
	"player_data.player_not_found":
		"No player has that id in this game. Call `Flock.player.get_my_data()` for the signed-in "
		+ "player's rows; a player id from another game or another backend is not found. If a call acting on the signed-in "
		+ "player meets this, that player belongs to another game or was removed from the server: check "
		+ "`FlockConfig.api_key`, then call `Flock.auth.sign_out()` and sign in again.",

	# ── Shop and inventory ──────────────────────────────────────────────────
	"shop.malformed_reward":
		"The item's stored rewards cannot be granted (a reward with no currency code, or an amount "
		+ "that is not a whole number above zero), so the call was refused and nothing changed; no "
		+ "change to the call works around it. For `Flock.shop.purchase()`, fix the item's rewards in "
		+ "the dashboard, which checks them on save. For `Flock.shop.consume()`, the entry keeps the "
		+ "rewards copied when it was bought, so fixing the item mends later purchases only: this "
		+ "entry's rewards have to be corrected on the server." + PAID_IN_THE_STORE_ALREADY,
	"shop.pack_grants_nothing":
		"This currency pack has no rewards, so buying it would grant nothing; the purchase was "
		+ "refused and nothing was spent from the wallet. Add its rewards in the dashboard, or take "
		+ "the item off sale." + PAID_IN_THE_STORE_ALREADY,
	"player_inventory.inventory_entry_not_found":
		"No inventory entry with that id. `Flock.shop.consume()` takes the entry's id "
		+ "(`FlockPlayerInventory.id`, from `FlockPurchaseResult.inventory` or "
		+ "`Flock.shop.get_my_inventory()`), not the shop item's or the purchase's; a currency pack "
		+ "leaves no entry (`FlockPurchaseResult.has_inventory_row()` is false). With a player signed "
		+ "in, another player's entry answers the same, as does another game's.",
	"player_inventory.already_used":
		"This inventory entry is used up: consumed, or taken back by a refund (its `status` is then "
		+ "\"revoked\"). Offer only entries whose `FlockPlayerInventory.status` is "
		+ "`FlockPlayerInventory.STATUS_UNUSED`, read fresh with `Flock.shop.get_my_inventory()`. A "
		+ "consume that failed with no answer may still have gone through, so read the inventory "
		+ "before calling `Flock.shop.consume()` again.",
	# ── Connecting players (FlockMultiplayerSession.start_multiplayer) ──────
	"flock.host_never_published":
		"The session's host published no way to reach it while this player waited: the host's game "
		+ "has not called `start_multiplayer()` (or `publish_connection()`), it is not running, the "
		+ "session ended, or hosting moved to this player. Make sure the host's game starts its "
		+ "networking, then call `start_multiplayer()` again, with a longer `wait_for_host_seconds` "
		+ "when the host starts slowly. When this player hosts now, calling it again makes it listen.",
	"flock.could_not_start":
		"Godot's networking could not start on this device; the message says which way. The port is "
		+ "taken (another program, or another copy of the game, listens on it): pass "
		+ "`start_multiplayer()` another port, or close the other one. The device has no network "
		+ "address: connect it to a network. A web build cannot open the UDP connection a direct "
		+ "connection needs: host from a desktop or phone build, or connect with the game's own "
		+ "networking (such as a `WebSocketMultiplayerPeer` to a server the game runs) and share it "
		+ "with `publish_connection()`.",
	"flock.could_not_connect":
		"This player could not reach the host at the address it published. Players on the host's "
		+ "network connect to its LAN address once the host's firewall lets the game in; players on "
		+ "another network go through Flock's relay, or, without it (`relay_mode` set to `RelayMode.NEVER`, or "
		+ "the relay off for the game), reach the host only when its router forwards the port (UDP) to it. When the "
		+ "host published a connection of the game's own (`FlockMultiplayerSession.connection`'s "
		+ "`mode` is neither \"direct\" nor \"relay\"), connect with the game's own networking instead. "
		+ "When the host published a new way to reach it, call `start_multiplayer()` again.",
	"flock.join_refused":
		"The host reached by `start_multiplayer()` did not let this player in; the message says why. "
		+ "A join token Flock refused, or a host that could not reach Flock in time: call "
		+ "`start_multiplayer()` again, which asks for a new token (a player who lost the seat joins the "
		+ "session again first). The same player already connected: close the other copy of the game. "
		+ "The host's game refused the player: its reason is quoted. A host that held the player "
		+ "without answering: the host runs Flock SDK 1.8.0 or later.",

	"flock.relay_not_offered":
		"Flock gave this player no relay to connect through. Turn the relay on for the game in the "
		+ "Flock dashboard; when the message says the relay is paused, settle "
		+ "the studio's bill there. Meanwhile players connect directly.",
	"flock.relay_unreachable":
		"This device reached Flock's relay by none of the ways Flock lists (UDP, TCP and TLS; the "
		+ "message names each way tried and why it failed). Check the device is online and that its "
		+ "network, firewall or VPN lets the game reach the relay; then start the game's networking "
		+ "again. Players on the host's network still connect directly.",
	"flock.relay_refused":
		"Flock's relay said no; the message says why. A refused login: start the game's networking "
		+ "again so Flock mints a fresh one. No room for another address: try again shortly. An "
		+ "address the relay would not let in: that player connects directly, or joins the session "
		+ "again. Another code: start again, and connect players directly if it keeps refusing.",
	"flock.relay_lost":
		"This device's address on Flock's relay stopped working (the message says how: the relay "
		+ "went silent, closed the connection, or let the address go), so connections through it are "
		+ "gone. Start the game's networking again, which opens a new address on the relay.",

	"player_inventory.player_not_found":
		"No player has that id in this game. Call `Flock.shop.get_my_inventory()` to read the "
		+ "signed-in player's; a player id from another game or another backend is not found.",

	# ── Multiplayer sessions ────────────────────────────────────────────────
	# A 404 here usually means "not yours, or no longer live", not "never existed".
	"multiplayer.session_not_found":
		"The session is not there for this player: the session ended, the seat was lost, or the "
		+ "player never held a seat in it. The SDK keeps a seat with heartbeats while the game runs, "
		+ "so a game paused or closed past the session's timeout (90 seconds by default) loses it; "
		+ "the session then ends here with its reason (`FlockMultiplayerSession.end_reason()`). Call "
		+ "`Flock.multiplayer_service.get_my_session()` for the seat the player holds now, or join "
		+ "again with `join_session()` and the code from the host. `join_session_by_id()` finds a "
		+ "public session only while it is live, and a private one only for a player who held a seat "
		+ "in it and lost it (never one the host removed): refresh the list with `browse_sessions()`.",
	"multiplayer.not_a_participant":
		"The signed-in player holds no seat in this session, so there is nothing to leave: "
		+ "`FlockMultiplayerSession.leave()` counts this as left. Nothing more to do.",
	"multiplayer.not_host":
		"Only the session's current host can do this (`end()`, `make_host()`, `update()`, `kick()`, "
		+ "`new_join_code()`, `find_replacement_players()`, `stop_finding_replacement_players()`, "
		+ "`publish_connection()`), and hosting may have "
		+ "moved to another player. Check `FlockMultiplayerSession.is_host()` (kept up to date, with "
		+ "`host_changed` when it moves) and make the call from the host's game.",
	"multiplayer.kicked":
		"The host removed this player from the session, and a removed player cannot rejoin it: a "
		+ "session the player held ends here as `FlockMultiplayerSession.END_KICKED`, and a refused "
		+ "`join_session()` or `join_session_by_id()` holds nothing. Host one with "
		+ "`Flock.multiplayer_service.host_session()`, join another with `join_session()`, or let "
		+ "`quick_join()` pick one (it passes over sessions the player was removed from).",
	"multiplayer.session_full":
		"The session has no free seats. Join another session, or ask the host for more seats "
		+ "(`FlockMultiplayerSession.update()` with a larger `max_players`, 16 at most). From "
		+ "`FlockParty.host_session()`, the party has more members than the seats asked for (the "
		+ "message says how many): pass a `max_players` of at least the party's size.",
	"multiplayer.session_closed":
		"The host has closed this session to new players. Join another session, or ask the host to "
		+ "open it again: `FlockMultiplayerSession.update()` with `open_to_new_players` set to true. "
		+ "From `find_replacement_players()`, a closed session takes no replacements: the host opens it "
		+ "to new players that way first, then asks again.",
	"multiplayer.version_mismatch":
		"The session is kept to the game version it was hosted on, and this player (from "
		+ "`FlockParty.host_session()`, the member the message names) runs another or sets none "
		+ "(`FlockConfig.game_version_id`). Put every player on the same build, or host the session "
		+ "open to every version: set `same_version_only` to false on the "
		+ "`FlockMultiplayerSessionSettings` passed to `host_session(settings)`.",
	"multiplayer.invalid_join_code":
		"No open session has that join code. Codes are 6 characters, not case sensitive, and stop "
		+ "working once the session ends or the host replaces the code (`new_join_code()`); ask the "
		+ "host for the current one (`FlockMultiplayerSession.join_code`, which only the host reads "
		+ "while the session is private) and pass it to `Flock.multiplayer_service.join_session()`.",
	"multiplayer.invalid_join_token":
		"The join token is wrong, expired (tokens last 60 seconds), meant for another session, or "
		+ "its player no longer holds a seat. The joining player asks for a new token and connects "
		+ "again; a player who lost the seat joins the session again first.",
	"multiplayer.target_not_a_participant":
		"That player holds no seat in this session, so they cannot be removed or made host. Pick one "
		+ "from `FlockMultiplayerSession.players`, which is kept up to date.",
	"multiplayer.cannot_kick_host":
		"The host cannot remove themselves. Hand hosting to another player with `make_host()` and "
		+ "then `leave()`, or `end()` the session.",
	"multiplayer.max_players_below_seated":
		"A session's seat count cannot go below the number of players already seated in it (the "
		+ "message says how many). Remove players first with `FlockMultiplayerSession.kick()`, or "
		+ "pass `update()` a `max_players` at least that high.",
	"multiplayer.backfill_unavailable":
		"`FlockMultiplayerSession.find_replacement_players()` fills seats only in a session a "
		+ "matchmaking queue made, while that queue still exists; the message says which is missing. "
		+ "Bring players into any other session with its join code, or make it public "
		+ "(`update()`) for `browse_sessions()` and `quick_join()`. When two requests for the same "
		+ "session raced, the first is open (`replacement_search`) and nothing more is needed.",
	"multiplayer.no_open_seats":
		"The session already holds as many players as its matchmaking queue matches (the message "
		+ "says how many), so `find_replacement_players()` has no seat to fill and started nothing. "
		+ "Ask again once a player has left.",
	"multiplayer.backfill_not_found":
		"No search for replacement players is open for this session: it filled its seats, was "
		+ "stopped, ran out of time, ended with its session, or was never started "
		+ "(`FlockMultiplayerSession.replacement_search` says which). "
		+ "`stop_finding_replacement_players()` counts this as stopped; nothing more to do.",
	"multiplayer.mint_rate_limited":
		"Relay credentials were asked for too often (by default at most 12 a minute per player). Ask "
		+ "once per session and reuse them until they expire.",
	"multiplayer.seat_mint_limit":
		"This player's seat has drawn the most relay credentials one seat may (the message says how "
		+ "many), usually from "
		+ "starting the game's networking again and again in one session. Nothing more is given for "
		+ "this seat, even after leaving and rejoining it; another session gives a seat of its own.",
	"multiplayer.join_code_unavailable":
		"The server found no free join code at that moment. It passes: make the same call again "
		+ "(`host_session()`, `quick_join()`, `FlockParty.host_session()` or `new_join_code()`).",
	"multiplayer.already_in_session":
		"Two requests tried to seat this player at the same moment, and a player holds one seat per "
		+ "game. Nothing from this call was kept: make the same call again (`host_session()`, "
		+ "`join_session()`, `join_session_by_id()`, `quick_join()` or `FlockParty.host_session()`).",

	# ── Parties ─────────────────────────────────────────────────────────────
	"party.not_found":
		"No open party has that id: it was disbanded. Read the player's current party again with "
		+ "`get_my_party()`. On `create_party()` "
		+ "(a 500), the server found no free invite code at that moment: create it again.",
	"party.not_party_leader":
		"Only the party leader can do this, and leadership may have moved to another member. Check "
		+ "`FlockParty.is_leader()` (or `leader_player_id`) and make the call from the leader's game.",
	"party.already_in_party":
		"The signed-in player is already in a party in this game, and a player is in one at a time. "
		+ "Call `leave()` on the party `get_my_party()` returns before `create_party()` or "
		+ "`join_party()`.",
	"party.invalid_invite_code":
		"No open party has that invite code. Codes are not case sensitive; ask the party leader for "
		+ "the current one (`FlockParty.invite_code`).",
	"party.full":
		"The party has no free places, or `FlockParty.update()` set its size below the number of "
		+ "players already in it. Join another party, or remove members with `kick()` before making "
		+ "it smaller.",
	"party.not_a_member":
		"The signed-in player is not in that party, so there is nothing to leave. Nothing more to "
		+ "do: `FlockParty.leave()` counts this, and a party that is gone, as left.",
	"party.cannot_kick_leader":
		"The leader cannot remove themselves. Hand leadership to another member with "
		+ "`FlockParty.make_leader()` and then `leave()`, or `disband()` the party.",
	"party.target_not_a_member":
		"That player is not in the party, so `kick()` and `make_leader()` cannot act on them. Use a "
		+ "player_id from `FlockParty.members`, which the SDK keeps up to date.",

	# ── Matchmaking ─────────────────────────────────────────────────────────
	"matchmaking.queue_not_found":
		"No matchmaking queue by that name or id in this game. Queues are made in the Flock "
		+ "dashboard; check the name there, letter case included, and `FlockConfig.api_key`.",
	"matchmaking.ticket_not_found":
		"No search by that id for the signed-in player: a player reads or cancels only their own "
		+ "searches. `FlockMatchSearch.cancel()` counts this as cancelled; search again with "
		+ "`find_match()`.",
	"matchmaking.match_not_found":
		"No match by that id has the signed-in player in it; only the players in a match can read "
		+ "it.",
	"matchmaking.already_queued":
		"A player in this search is already searching, and a player searches once at a time per "
		+ "game. `find_match()` replaces a search left from an earlier launch by itself; a search "
		+ "this game holds is cancelled with `FlockMatchSearch.cancel()` first, and a party's is "
		+ "followed through `FlockParty.search_started` instead. When the message names another "
		+ "member of the party, that member's game cancels its own search first.",
	"matchmaking.not_party_leader":
		"Only the party leader can put the party in a queue (`FlockParty.find_match()`), and "
		+ "leadership may have moved: check `FlockParty.is_leader()`. A member's game follows the "
		+ "leader's search through `FlockParty.search_started`.",
	"matchmaking.player_not_eligible":
		"A player in this search is outside the player segments the queue allows. Check the queue's "
		+ "allowed segments in the Flock dashboard.",
	"matchmaking.party_too_large":
		"The party has more players than the queue matches, or than one of its teams holds. Raise "
		+ "the queue's player count or team size in the Flock dashboard, or search with a smaller "
		+ "party.",
	"matchmaking.search_input_required":
		"This queue matches players by region or skill (its rules in the Flock dashboard), and the "
		+ "search carried no value for the player the message names. Pass a `FlockMatchRules` with "
		+ "`region` (or `skill`) set to `find_match()`, for every player: in "
		+ "`FlockParty.find_match()` the leader's values count for every member, and "
		+ "`set_for_member()` gives a member their own. If the game has no such value, turn off "
		+ "\"Same region only\" (or \"Similar skill only\") on the queue in the Flock dashboard.",
	"matchmaking.version_mismatch":
		"A party member runs another game version than the leader, or has not reported one yet (a "
		+ "member's game reports it on signing in, or on reading the party), and this queue matches "
		+ "one build at a time. Put every member on the same build (`FlockConfig.game_version_id`), "
		+ "signed in, or turn off "
		+ "\"Same game version only\" on the queue in the Flock dashboard.",
	"matchmaking.queue_has_open_tickets":
		"A matchmaking queue with players still searching cannot be deleted; only the dashboard's queue deletion "
		+ "sends this, never a game's call. Wait for the searches to end or run out, then delete the queue.",
	"matchmaking.ticket_not_cancelable":
		"That search has already ended: matched, cancelled or out of time. "
		+ "`FlockMatchSearch.cancel()` handles this by itself (a match gives its seat up); the "
		+ "search's `ended` signal says which.",

	# ── Background updates ──────────────────────────────────────────────────
	"live_updates.disabled":
		"The server has background updates switched off for a while (300 seconds by default). "
		+ "Nothing needs doing: until then Flock reads the party, search and session again at "
		+ "intervals by itself, then goes back to background updates.",

	# ── Write races ─────────────────────────────────────────────────────────
	# The server's code for two writes it could not tell apart (no feature prefix).
	"conflict":
		"Two requests raced on something the server keeps one of: the same player creating or "
		+ "joining two parties at once, or two new parties drawing the same invite code. Read the "
		+ "player's party again, then make the call again if it is still needed.",
}


## The next step when a sign-in answers `player.invalid_login_credentials`, which
## means something different for each way in: "register this device first" for a
## device, "wrong email or password" for an email. [param method] is a
## [FlockAuthInfo] method.
static func for_sign_in(method: String) -> String:
	match method:
		FlockAuthInfo.METHOD_DEVICE:
			return "No player has this device id yet. Call `register_with_device()` once, on the same " \
				+ "`auth` and with the same id you signed in with (none for this device's own id), to create " \
				+ "the account; then `sign_in_with_device()` with that id on later launches."
		FlockAuthInfo.METHOD_EMAIL:
			return "Wrong email or password. If the account does not exist yet, call " \
				+ "`Flock.auth.register_with_email(email, password)` first: signing in never creates one. " \
				+ "The answer is the same for an unknown email as for a wrong password, on purpose, so do " \
				+ "not tell the player which it was."
		FlockAuthInfo.METHOD_GOOGLE, FlockAuthInfo.METHOD_APPLE, FlockAuthInfo.METHOD_STEAM:
			return ("No Flock account is linked to that %s identity yet. Call " \
				+ "`Flock.auth.register_with_%s()` once, or link it to the signed-in player with " \
				+ "`Flock.auth.link_oauth(\"%s\", token)`.") % [method.capitalize(), method, method]
	return for_code("player.invalid_login_credentials")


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
