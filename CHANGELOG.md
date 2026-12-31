# Changelog

All notable changes to this plugin will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](http://semver.org/spec/v2.0.0.html).

## [1.25.1] - 2026-12-31

### Fixed

- **A player who signs out is no longer told their sign-in expired.** When the server refused a token renewal while
  `sign_out()` was still under way, `sign_in_expired` was raised as well as `signed_out`, and `renew_sign_in()` answered
  `player.invalid_refresh_token`. Now no expiry is raised, and the renewal answers `flock.not_signed_in`.
- A Web game that quit with a call or a download still under way printed "Error calling deferred method: 'GDScript::':
  Instance is null".

## [1.25.0] - 2026-12-30

A shop screen to copy from, for wallet items and real money alike.

### Added

- **A shop sample**, in the repository's `samples/shop/` (not part of the addon download, so a game installs nothing new):
  one scene that signs in, lists the items of the game's shops with their prices and what the player holds, buys them from
  the wallet, in Google Play or on a payment page, uses consumables, restores purchases and checks the store's setup. An
  item the player cannot buy now says why. Copy the folder to `res://samples/shop/` in a project that has the addon
  enabled and Flock initialized (the scene finds its script there).

### Fixed

- **A Google Play purchase whose answer was lost now ends.** When Google Play took the payment but never told the game, the
  item was delivered at the next return to the game while `Flock.shop.purchase()` waited for good and every later real-money
  purchase was refused. The purchase found then answers the call: bought, or `flock.payment_pending` when it is still to be paid.
- The shop page no longer asks for the **Internet** permission in the Android export preset, which the addon turns on by itself,
  and says that `flock.payment_declined` also answers for a refunded payment.

## [1.24.0] - 2026-12-30

Android games can sell for real money in Google Play with the same calls as on desktop: `Flock.store.start()`, then
`Flock.shop.purchase()`.

### Added

- `Flock.store.start()` on Android: the player pays in Google Play, Flock delivers the item, and only then is the purchase
  finished in Google Play. The game installs the GodotGooglePlayBilling plugin (3.3.0 or later); without it the start is
  refused and says so. When Google Play or Flock cannot be reached, it is tried again every 30 seconds.
- A purchase cut off by a crash, a lost connection or a sign-out is sent again by itself, and `purchase_completed` reports
  it. `purchase_not_delivered` is now raised, for a paid Google Play purchase Flock could not deliver.
- `Flock.store.get_price_text(item)` shows Google Play's own price on Android, `restore()` brings back one-time items the
  player bought before, and `check_setup()` looks every real-money item up in Google Play and checks that
  Flock's server can ask Google about a purchase.
- `FlockPurchaseResult.status`: `refunded` when a store purchase is sent again after its money went back.
- Error codes `flock.payment_pending` (cash or a parent's approval still to come), `flock.item_already_owned` and
  `flock.product_not_in_store`.
- Analytics event `store_purchase`, one of the SDK's own: a payment in Google Play the player closed, that failed, or that
  waits to be paid.

### Changed

- The fixes for `flock.store_not_available` and `shop.real_currency_needs_checkout` name Google Play.

## [1.23.0] - 2026-12-29

Desktop and Web games can sell for real money: the player pays on a web page, and Flock delivers the item.

### Added

- `Flock.store.start()`: after it, `Flock.shop.purchase()` buys real-money items too. It opens the payment page of the game's
  gateway (Stripe, Moyasar or Tap) and completes once the player paid. `FlockStoreSettings` names the gateway, the
  pages the browser returns to, and another way to show the page. On Android and iOS it is refused, as a phone's
  payments go through its own store.
- A checkout still open when the game closed is found again at the player's next sign-in, or with `Flock.store.restore()`.
- Event `purchase_completed`, for a web checkout paid while the game runs, one found still open included. Event
  `purchase_not_delivered` is for phone stores, and is not raised yet.
- `Flock.store.get_price_text(item)`: an item's price as text to show, such as `SAR 4.59` or `250 Gold`.
- `Flock.store.check_setup()`, `stop()`, `is_started()` and `is_web_checkout()`.
- `Flock.shop.start_checkout()`, `get_purchase()` and `get_purchases()`, for a game that shows the payment page itself.
- Error codes `flock.store_not_available`, `flock.payment_declined` and `flock.checkout_expired`.

### Changed

- The fix for `shop.real_currency_needs_checkout` names `Flock.store.start()`.

## [1.22.0] - 2026-12-29

A game can sell in Google Play and the App Store: Flock checks the purchase with the store and delivers the item.

### Added

- `Flock.shop.redeem_google_play_purchase()` and `Flock.shop.redeem_app_store_purchase()`: deliver a shop item the player
  paid for in the store, from the ids the store gave the game. They work with any store plugin. One store purchase is
  delivered once, so they are safe to call again, and are sent again by themselves when no answer came.
- `Flock.shop.get_store_account_token()`: the value to attach to a store purchase before the player pays, so it is
  delivered to no other player.

### Changed

- The fixes for store purchase failures, and for `shop.real_currency_needs_checkout`, name the calls to use.

### Fixed

- `purchase()` called after Flock's node was freed now answers with a failure instead of never answering.

## [1.21.1] - 2026-12-28

### Fixed

- Errors captured before the player gave consent are no longer reported once it is given, and errors captured before
  `clear_local_data()` are no longer reported after it. That includes the summary of an error's repeats, which could follow up to
  `analytics_exception_repeat_window_seconds` later.
- Frame times measured before `clear_local_data()` are left out of the next `performance_window`.
- `record_transaction()` is sent again after a 429 (too many requests), up to `FlockConfig.max_attempts` sends, so a
  short burst of traffic no longer loses the record. After any other failure it is still never sent again, so a purchase is not counted twice.
- A transaction the game cancels before it is sent is no longer sent, nor is a record `Flock.shop` makes by itself once consent is
  withdrawn or the local data erased.
- A save made offline while an older one was still being sent again waited in memory, and was lost if the game closed before its
  turn. It is now saved on the device at once, with any still waiting, and sent after the older one.
- A save made right after `clear_pending_writes()` no longer lands before a queued one that was being sent again, and one made
  after the same player signs in again waits for their save still being sent.
- Queued saves of one player no longer wait until the last player's have been sent, and saves whose sending stopped while their player
  signed in again are sent by themselves.
- While several saves of one record were queued, the answer to the first hid the newer ones from the game's reads until they were sent.
- An `end_session()` stopped by a withdrawal of consent or by `clear_local_data()` now says so, instead of "The game cancelled
  this call".

## [1.21.0] - 2026-12-28

What a shop screen needs in one call each, and a purchase whose answer is lost is no longer left unknown.

### Added

- `Flock.player.get_wallet()`: the player's balances by currency code, as a `FlockWallet` with `game_currencies`,
  `real_currencies`, `balance_of()`, `holds()` and `can_afford()`. Read once per launch and kept current by this game's
  purchases, consumes and grants of funds. A player with no wallet is `shop.wallet_not_found`.
- `Flock.shop.get_owned_item_counts()` and `Flock.shop.owns()`: how many unused entries of each shop item the player
  holds, from every page of the inventory.
- `Flock.shop.consume_one()`: uses up one entry of a shop item without reading the inventory first. An entry used
  meanwhile on another device is passed over for the next. With none left it answers the new
  `FlockError.ITEM_NOT_OWNED` (`flock.item_not_owned`).
- `balances` on `FlockPurchaseResult` and `FlockConsumeResult`: the wallet they report, by currency code.
- `FlockError.outcome_unknown` (`OutcomeUnknown` in C#): true when a purchase, a consume or a grant of funds failed but
  may have gone through, one the game cancelled after it was sent included.
- `FlockPlayerInventory.STATUS_REVOKED`: an entry taken back by a refund.

### Changed

- **A purchase that gets no answer, or meets a server failure, is sent again, and the player is charged once.** Each `Flock.shop.purchase()` carries
  a key, and the server answers a repeat with the purchase it already made. It used to be sent once and
  reported as unknown. Up to `FlockConfig.max_attempts` sends are made, so with the default settings a
  purchase nothing answers can take about two minutes to fail. This needs a server that knows purchase keys; Flock's own
  does. A consume and a grant of funds are still never sent again after a failure that may have gone through.
- A purchase or consume answered with a success that names no purchase or entry is a failure with an unknown outcome
  (`flock.invalid_response`). It used to be a success with empty fields.
- The fixes for `shop.insufficient_funds` and `shop.idempotency_key_reused`, and for a purchase, consume or grant whose
  outcome is unknown, name the new calls.

### Fixed

- `Flock.player.get_my_data_by_template()` and `get_my_data_by_tag()` answer `flock.cancelled` when the player signs out or
  changes while they read. They could answer the previous player's row, or the next player's.
- **A call no longer waits for ever when Flock's node leaves the scene tree while the game runs.** Calls and asset downloads
  under way, and any made while it is out of the tree, end with `flock.cancelled` and a fix. A purchase, consume or grant that was
  already sent has `outcome_unknown`. A game that quits is told nothing, as before.
- Push notifications for a player who left without signing out no longer reach the next player on the device: signing in
  as another player unregisters the earlier player's push tokens.
- Two sign-ins as the same player whose answers arrive out of order (a double tap on a sign-in button, say) no longer end the
  sign-in at its next renewal, in this launch or a later one.
- A sign-in answered after `Flock.initialize()` ran again, for the player whose sign-in is saved, no longer makes the saved sign-in fail
  on the next launch.
- Local players: one ended by the main player signing in as them, or by `Flock.initialize()`, raises `signed_out` on its own events; a
  sign-in answered while the local player is being removed no longer signs them in; and a removed local player's reads fail as
  documented even right after the server was unreachable.
- The playtest feedback sample stops telling Protokite a session ended after 30 refusals of the API key (`401`), and warns what to check.

## [1.20.2] - 2026-12-28

A session's end is no longer lost when the next launch cannot send it.

### Fixed

- **A session's end that a launch could not send is kept on disk** until the server takes it or refuses it for good. The
  launch after a crash or a quit used to hold it in memory only, so if that launch was offline and closed too, the end
  was lost and the session stayed open on the server. An end of the running launch that is not delivered
  before the next session starts is kept the same way. `clear_local_data()` and withdrawing consent erase the ends that wait.
- **Withdrawing consent or calling `clear_local_data()` also stops what was already being sent**: an analytics request
  waiting for its retry or for a free connection used to go out all the same. Transactions are still sent: consent does
  not gate them.

### Changed

- Session ends that wait are sent one at a time, and the rest wait after a failure. A re-initialize of the
  same game tries them again without waiting for the server to be reachable again.

## [1.20.1] - 2026-12-28

A game version that belongs to another game no longer costs a player their queued saves.

### Fixed

- **A queued save, analytics event or log entry spends none of its 50 tries while the server refuses the game version**
  (`game_version.game_version_not_found`, when `FlockConfig.game_version_id` belongs to another game than the API key).
  Each such answer used to spend one, so the entry was dropped after 50; now it is sent once the version is right. The
  same holds for every `game.*` and `game_version.*` code; a refused API key (a 401) already spent none. The analytics
  flush still waits longer after each refused version.

### Changed

- The fix for `matchmaking.search_input_required` also says which queue setting to turn off in the dashboard
  when the game has no region or no skill to send.

## [1.20.0] - 2026-12-28

### Added

- `FlockShopItem.is_real_money`: whether an item is paid with real money instead of the player's wallet, as the
  server says. False when the server does not say (an older one). In C#, `IsRealMoney`.
- `FlockShopItem.store_product_ids`: the item's product id in each store, by store name, as entered in the dashboard. In
  C#, `StoreProductIds`, a dictionary of string to string.
- Constants on `FlockShopItem` for the payment providers (`PAYMENT_PROVIDER_APPLE_APP_STORE`,
  `PAYMENT_PROVIDER_GOOGLE_PLAY`, `PAYMENT_PROVIDER_STRIPE`, `PAYMENT_PROVIDER_TAP`, `PAYMENT_PROVIDER_MOYASAR`) and for
  the third item kind, `ITEM_TYPE_CONSUMABLE`.

The new fields and constants only describe an item. No call buys a real-money item yet, and `Flock.shop.purchase()` is
still refused with `shop.real_currency_needs_checkout` for one.

### Changed

- The fix for `shop.real_currency_needs_checkout` says to check `FlockShopItem.is_real_money` before calling
  `Flock.shop.purchase()`. That refusal also drops the cached shops, as `shop.item_not_for_sale` does, so the next read
  carries the item's current `is_real_money`.
- `FlockShopItem.price` is documented with its unit: whole units for a game currency, the currency's smallest unit for
  real money (199 in USD is $1.99). It said whole units for both.

## [1.19.0] - 2026-12-14

### Added

- The payment codes have constants on `FlockError` (GDScript and C#) and a fix each, written ahead of the payment calls
  that will receive them:
  - from redeeming a store receipt: `PAYMENT_PROVIDER_RECEIPT_INVALID`, `PAYMENT_PROVIDER_RECEIPT_PENDING`,
    `PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH`, `PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER`,
    `PAYMENT_PROVIDER_STORE_UNAVAILABLE`, `PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED` and
    `PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE`;
  - from a store receipt or a web checkout: `PAYMENT_PROVIDER_PROVIDER_NOT_FOUND` and
    `PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE`;
  - from a web checkout: `PAYMENT_PROVIDER_CHECKOUT_FAILED`, `SHOP_NOT_A_REAL_CURRENCY_ITEM`,
    `SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE` and `SHOP_WEBHOOK_PROVIDER_UNKNOWN`;
  - from reading a player's purchases: `SHOP_PURCHASE_NOT_FOUND` and `SHOP_INVALID_PURCHASE_STATUS`;
  - `SHOP_IDEMPOTENCY_KEY_REUSED`, from a wallet purchase sent with an idempotency key, which no call sends yet.

  Each fix tells apart the causes one code covers, by the server's own reason in the message. A store that is busy,
  or a payment still pending, says to leave the store's purchase unfinished and redeem the same receipt again later;
  a receipt that is another player's, or a store refusing the game's own keys, is not fixed by sending it again.

### Changed

- When a failure came from redeeming a store receipt, the fixes for `shop.wallet_not_found`,
  `shop.currency_template_not_found`, `shop.reward_currency_not_held`, `shop.malformed_reward`,
  `shop.pack_grants_nothing`, `shop.player_not_found` and `shop.item_not_found` add that the player has already paid
  the store: leave the store's purchase unfinished, and the same receipt redeems once the setup is fixed, within the
  three days after which Google Play refunds an unfinished purchase. `shop.pack_grants_nothing` now says nothing was
  spent from the wallet, rather than that nothing was charged.
- `shop.wallet_not_found` and `shop.currency_template_not_found` now say what the server does: a wallet moves to a
  new game version when the player signs in again (not on a restored session), and a player who registered before
  the version had a currency template is never given one. The fix said to register the player again, which makes a
  new player.
- `is_transient()` (`IsTransient` in C#) is false for `PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE` and
  `SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE`, server settings no attempt clears; `is_permanently_refused()`
  (`IsPermanentlyRefused`) is false for `PAYMENT_PROVIDER_RECEIPT_PENDING`,
  `PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED` and `PAYMENT_PROVIDER_PROVIDER_NOT_FOUND`, after which the same
  receipt redeems. No call reaches these codes yet.

## [1.18.1] - 2026-12-20

The playtest feedback sample lets the game choose when the session timer starts. Only the sample changes.

### Added

- **`start_session_timer_automatically`** (on by default, so nothing changes for a game that leaves it), beside
  `session_length_minutes`: on, the session timer starts at the player's answer to the question, as before; off,
  nothing counts until the game calls `start_session_timer()`.
- **`start_session_timer()`** starts the session timer: at once if the question has been answered, otherwise as soon as
  it is, never before. It returns false, with a warning saying why and what to do, when `session_length_minutes` is not
  above 0 (`NAN` and `INF` included), when the timer already started or ran out, or when the session already ended this launch; true otherwise, meaning the call is taken: the timer starts once allowed, and never in a launch whose playtest is turned off.

### Changed

- The sample's comments and the 1.18.0 entry describe Flock's one playtest look and approved wording without naming
  other engines; a test fails if the sample's source names one.

## [1.18.0] - 2026-12-17

A playtest feedback sample for a game with a playtest on Protokite: the consent question, a session timer the player
sees, the feedback form with a switch between English and Arabic, and a session-ended screen in one node, in Flock's
one playtest look.

### Added

- **A playtest feedback sample**, in the repository's `samples/playtest_feedback/` (not part of the addon download, so a
  game installs nothing new): one node for the game's first scene. Once Flock has started it loads the game's playtest
  from Protokite (`protokite_api_url`, with the API key and game version id of the game's `FlockConfig`), asks the
  player whether to help the developers (every launch, nothing saved; `ask_for_consent`), with a link to a pop-up
  saying what is collected, and starts a playtest session on yes. With `session_length_minutes` set (0, the default,
  is no timer), the feedback form opens when the time is up, counted in real time from the player's answer, whatever
  the answer, through a pause, the time scale and scene changes; when the form closes, sent or not, the session ends
  and a "Thanks for playing" screen covers the paused, dimmed game until the game is closed. `open_form()` opens the
  form at any other time. The form is drawn from the questions published on Protokite (text, long text, rating, one of
  several options, checkbox) and checked by Protokite's rules before it is sent; `pause_game_while_form_is_open` pauses
  the game under it. Answers Protokite could not be reached for are kept under `user://playtest_feedback/` and sent at
  the next launch. Protokite keeps one response for a session, so in a session the form opens again holding what was
  sent. A session is ended at time up only: with no timer, or a game closed earlier, Protokite lists it as abandoned.
  No video is recorded.
- **The time left on screen**: while the session timer counts, from the player's answer until the form opens at time up,
  the time left shows over the game as minutes and seconds (`5:00` for five minutes, `75:00` past the hour), in Western
  digits and the same in both languages. It takes no click, key or focus, pauses nothing and goes on over a paused
  game; a form the game opens before time up is drawn over it. Five settings sit beside `session_length_minutes`:
  `show_session_timer` (on), `session_timer_position` (a corner or the middle of the top or bottom edge, top centre by
  default), `session_timer_size` (Small, Medium, the form title's size and the default, or Large),
  `session_timer_opacity` (0.2 to 1, default 1) and `session_timer_hide_key` (none by default; the key hides and shows
  the timer for the rest of the launch, nothing is saved, and the game still gets the key). The digits are the panels'
  light text colour with a thin dark outline, with no box.
- **A language switch on the form**: a small button at the far end of the form's title row names the other language in
  its own letters (`العربية`, `English`) and redraws the form in it, its layout direction included, with the answers
  and any notes already shown. The player's choice holds for the rest of the launch (the form opened again, the
  session-ended screen) and is not saved. The consent question and its pop-up carry no switch.
- The sample's words are Flock's approved playtest wording, and `language` picks the language every panel starts
  in at each launch, English (the default) or Arabic, whatever the machine's language: in Arabic the panels read right
  to left. What the studio wrote on Protokite is drawn as written, and a game's own translations change neither these
  words nor the timer's. The panels follow Flock's playtest look (cards, colours, type sizes, buttons), sized by the
  screen's height. The type is the machine's own sans-serif, so no font ships with the sample; the three images in the
  folder are the marks the panels carry.
- Copy the folder to `res://samples/playtest_feedback/` in a project that has the addon enabled and Flock initialized,
  and attach `playtest_feedback.gd` to a Node in the first scene.

## [1.17.2] - 2026-12-13

### Fixed

- The fix shown for `multiplayer.version_mismatch` named `host_session(max_players, data, false)`, the form from
  before 1.17.0. It now says to set `same_version_only` to false on the `FlockMultiplayerSessionSettings` passed to
  `host_session(settings)`. A unit test now checks that every call a failure's fix shows exists and takes the
  arguments shown.

## [1.17.1] - 2026-12-13

### Changed

- `FlockMatchSearch`'s `id`, `queue_id`, `party_id` and `session` are read-only, like the session's and the party's
  members the server sets: assigning one changes nothing and logs an error saying the search changes only with
  `cancel()`. Code that assigned them needs the line removed; reading them is unchanged.

## [1.17.0] - 2026-12-13

The multiplayer calls take one settings object each, the party and the session use the same words, and a game can stop
its networking and find a player's peer in one call. Multiplayer has not been on a released version before, so these
changes break no released game; code written against the multiplayer versions before this one needs the changes below.

### Changed (breaking for code written against the earlier multiplayer versions)

- `host_session()` and `FlockParty.host_session()` take one `FlockMultiplayerSessionSettings`: the seats
  (`max_players`), the game's data (`data`) and `same_version_only` moved into it, so nothing is set in two places.
  `quick_join()` sends `same_version_only` too; `update()` refuses it, as a session keeps the choice it was hosted with.
- `find_match()` and `FlockParty.find_match()` take the queue's name and one `FlockMatchRules`: the game's own data on
  the search moved into `FlockMatchRules.attributes`. A member's own rules carrying attributes are refused.
- `FlockSessionSettings`, `FlockSessionListing` and `FlockSessionListPage` are now `FlockMultiplayerSessionSettings`,
  `FlockMultiplayerSessionListing` and `FlockMultiplayerSessionListPage`, so "session" names one thing in multiplayer.
- A party uses the session's words: `FlockParty.max_size` is `max_players`, `FlockParty.settings` is `data`, and
  `create_party()` and `FlockParty.update()` take `max_players` and `data`.
- What the server sets on a session and a party is read-only: assigning `session.public` or `party.members`, say,
  changes nothing and logs an error saying how to change it, and the data, players, members and connection they hand
  out are read-only in place (`duplicate()` one to send it changed).
- `use_relay` and its `RELAY_` constants are `relay_mode`, a `FlockMultiplayerSession.RelayMode` enum
  (`WHEN_NEEDED`, `ALWAYS`, `NEVER`); in C#, `FlockRelayMode`.
- C#: `ApproveJoiningPlayer` is a typed function that may await, as the GDScript check can: it answers null to let the
  player in or a reason to refuse. `FlockMatchRules.Pings` is an `IDictionary<string, long>`. The generated code marks
  what can be null, for games that turn nullable warnings on, and its documentation names the C# members.

### Added

- `FlockMultiplayerSession.stop_multiplayer()`: closes the peer `start_multiplayer()` started, puts Godot's offline peer
  and the API's own authentication settings back and gives the relay back; the seat stays. A game restarts its networking
  after hosting moves with `stop_multiplayer()`, then `start_multiplayer()`.
- `FlockMultiplayerSession.peer_id_of_player()`: the peer of a Flock player, for `rpc_id()`.

## [1.16.1] - 2026-12-13

A Web export downloads assets again, and the tests import on Godot 4.4.

### Fixed

- **Assets on the Web**: every download failed as `flock.invalid_response` ("The download reported success but wrote no
  file"), because Godot's `HTTPRequest.download_file` receives the bytes and writes no file in a Web export (measured on
  Godot 4.7.1). On the Web the bytes now arrive in memory and the SDK writes them itself; elsewhere downloads still stream
  to disk.
- The unit tests failed to import on Godot 4.4, which cannot make a constant from a formatted string; the addon itself
  was not affected.

## [1.16.0] - 2026-12-12

Matchmaking by region and skill, teams on each seat, and replacement players: the host of a session a match made has
Flock fill its free seats from the same queue.

### Added

- **`FlockMatchRules`**: a search's `region`, `skill` and `pings`, for a queue that matches by region or skill; only what
  is set is sent. `find_match()` and `FlockParty.find_match()` take it as a third argument; on a party's search the
  leader's values count for every member and `set_for_member(player_id, rules)` gives a member their own. A value the
  server would refuse (a region over 32 characters, a skill beyond 1,000,000,000 either way or not finite, more than 32
  pings, a ping that is not a whole number of milliseconds from 0 to 60,000), rules for other players on a search alone,
  and rules for more than 16 members are refused before sending.
- **`FlockMultiplayerSessionPlayer.team`**: the team a queue with teams put the player on, from 1; 0 without teams.
- **`FlockMultiplayerSession.find_replacement_players(time_limit_seconds)`** and **`stop_finding_replacement_players()`**,
  host only, on a session a match made: Flock fills its free seats with players searching in the same queue, for 15 to
  3600 seconds (0 takes the queue's search timeout). Stopping a search that already ended counts as stopped. The
  session's **`replacement_search`** (`FlockReplacementSearch`: `status`, `seats_open`, `seats_filled`, `expires_at`) is
  its newest search, kept up to date with the session; **`replacement_search_changed(search)`** says when it opened,
  filled a seat, filled, stopped, ran out or ended.
- A searching player picked as a replacement ends their search matched, and `matched(session)` hands over the running
  session, as for a new match.
- The C# surface carries all of it; `FlockMatchRules` is a plain C# object
  (`new FlockMatchRules { Region = "eu-west", Skill = 1450 }`, `SetForMember()` for a party).

### Changed

- The hint for `matchmaking.search_input_required` says to pass `FlockMatchRules` for every player; the hints for
  `multiplayer.backfill_unavailable`, `no_open_seats`, `backfill_not_found`, `session_closed` and `not_host` name the
  replacement calls.
- **C#, a break:** `FindMatchAsync()` on `Flock.MultiplayerService` and on `FlockParty` takes `rules` before its
  `CancellationToken`. A call that passed the token by position names it instead (`cancellationToken: token`).

## [1.15.0] - 2026-12-12

Public sessions: the host sets how a session is found and joined, players list the public ones, join one by its id or
let quick join pick, and a party's leader hosts a session for the whole party.

### Added

- **`FlockSessionSettings`**: whether a session is `public`, `open_to_new_players`, its `mode` and `map` labels, its
  `max_players` and `data`; every member starts as `null`. `host_session()` takes it as a fourth argument, and a member
  it sets wins over the argument. Sessions stay private unless it makes them public.
- **`Flock.multiplayer_service.browse_sessions(mode, map, page, limit)`**: the public sessions open to new players with a
  free seat, on a game version this player may join, newest first, as a `FlockSessionListPage` of
  `FlockSessionListing`. The server limits a player to 30 lists a minute by default (`request.rate_limited`).
- **`join_session_by_id(session_id)`**, for a listed session (or a private one the player held a seat in and lost), and
  **`quick_join(settings)`**: the fullest public session whose labels match, or a new public one the player hosts.
  Both hand back the same kept session object as `join_session()`, with its heartbeats.
- **`FlockParty.host_session(...)`**: the party's leader hosts, every member is seated at once and a queued search is
  cancelled. A member's game that holds the party, or a session, picks the new session up in the background, and
  **`FlockParty.session_hosted(session)`** is raised in every member's game, the leader's too.
- **The host's `update(settings)`, `kick(player_id)` and `new_join_code()`** on `FlockMultiplayerSession`, each
  completing with the session up to date. `update()` sends only the members set; an empty `mode` or `map` clears it,
  and `data` replaces all of the old data.
- **`public`, `open_to_new_players`, `mode` and `map` on `FlockMultiplayerSession`**, read from every answer and kept up to
  date when the host changes them, with **`settings_changed`** (also for `max_players`, `data` and the join code). A
  public session's `join_code` reaches every seated player.
- `kick()` also disconnects the removed player from the host's running game (`start_multiplayer()`), so a game that
  ignores `END_KICKED` cannot keep playing.
- The C# surface carries all of it; `FlockSessionSettings` is a plain C# object
  (`new FlockSessionSettings { Public = true }`).

### Changed

- The hints for `multiplayer.session_not_found`, `not_host`, `kicked`, `session_full`, `session_closed`,
  `max_players_below_seated`, `cannot_kick_host`, `version_mismatch`, `invalid_join_code`, `join_code_unavailable`,
  `already_in_session` and `request.rate_limited` name the new calls where they apply: a closed session is opened again
  with `update()`, a full one given more seats with it, a party too large for its seats is named.
- The host's `start_multiplayer()` makes room for 15 other players (the most a session seats) whatever `max_players`
  is, so raising it with `update()` needs no restart; only seated players are let in, as before.
- **C#, a break:** `HostSessionAsync()` takes `settings` before its `CancellationToken`. A call that passed the token by
  position names it instead (`cancellationToken: token`).

### Fixed

- A `null` inside a session's `data` is sent as the game's own value when hosting; it was dropped before.

## [1.14.0] - 2026-12-12

A multiplayer sample; a session that ends while its host start is under way lets its port go at once.

### Added

- **A multiplayer sample**, in the repository's `samples/multiplayer/` (not part of the addon download, so a game installs
  nothing new): one scene that signs in, hosts a session and shows its join code, joins with a friend's code, finds a
  match in one of the game's queues, waves to every player through Godot's own multiplayer (naming the sender by the
  player Flock verified for that connection) and leaves. It starts again when hosting moves or the relay stops (a player
  the host dropped reconnects once the host publishes again), gives its seat up when a start fails, and cancels a
  search with Leave. Copy the folder to `res://samples/multiplayer/` in a project that has the addon enabled and Flock
  initialized (the scene finds its script there).

### Fixed

- **A session that ends while its host's `start_multiplayer()` is under way lets the UDP port go at once.** Before, the
  port stayed held until the start's address lookup or relay answered (seconds), so hosting another session at once on
  the same port failed as `flock.could_not_start`. The start still completes with `flock.could_not_start` ("The
  session ended while its networking started").
- **`FlockMultiplayerSession.connection`'s documentation** said `start_multiplayer()` publishes mode `"direct"`. Since
  1.11.0 it publishes `"relay"` whenever the host holds an address on Flock's relay (with its direct addresses too,
  unless `use_relay` is `RELAY_ALWAYS`), and `"direct"` only when it holds none, as with `RELAY_NEVER`. No behaviour
  changed.

## [1.13.0] - 2026-12-11

Direct paths for relayed players: a player that reached the host through Flock's relay moves its packets to a direct path
once the two reach each other, and back to the relay when that path goes quiet.

### Added

- **Moving off the relay**: when the host and a player it let in through the relay both use `RELAY_WHEN_NEEDED` (the
  default), the two offer each other their addresses through the relay (their LAN addresses, and their internet address
  as a public server Flock lists sees it), send small test messages to the other's, and once an end's test message is
  answered, its game packets go directly. The relay stays open, and the direct path lasts only while it does; when the
  direct path hears nothing for 4 seconds, the packets go through the relay again for the rest of that connection. The
  game's `ENetMultiplayerPeer` carries on through both, so no game code changes. Players on one network usually end up
  direct; across networks it depends on the routers between them. Each move prints one line, and so does an attempt
  that finds no direct path. No new API: `RELAY_ALWAYS` never moves, on either end, as it keeps the device's addresses
  hidden, and an end on an earlier version stays on the relay (Godot's networking drops the other end's offers without
  a word). A host opens one UDP port for every player's direct path, so the relay thread checks one port however many
  players went direct (measured with 64: idle, about as much work as 64 players on the relay alone).

### Fixed

- While background updates wait out a pause the server asked for, a listener is read again when its interval comes
  due. Before, a timer ending a frame early could miss it, and the listener was not read again until the pause ended.

## [1.12.0] - 2026-12-11

A host change through Flock's relay: when the host leaves or its game stops, the player seated longest hosts on a relay
address of its own, and the other players reach it, through the relay or directly, as on the first start.

### Fixed

- **Starting again on `host_changed` while a start is still under way**: `start_multiplayer()` refused the call with
  `flock.invalid_argument` ("already starting") until the earlier start had finished, which could take as long as that
  start's request to Flock or to the relay. A start begun before hosting moved now ends at once, with
  `flock.could_not_start` (it was the host's) or `flock.could_not_connect` and "Hosting moved" in its message, and the new
  start goes ahead: a host start lets its port go at once and does not send its addresses again, and a player's start
  stops opening its relay and does not send its seat's relay address again.
  A second start under the same host is still refused, and so is a call made before the game closed its peer (which
  leaves the earlier start running).

### Changed

- The multiplayer guide shows the game's part when hosting moves (close the peer, call `start_multiplayer()` again), says
  that a host whose game stopped without leaving is replaced about a minute later (the game's host timeout), and
  that a start made before then goes to the old host and fails with `flock.could_not_connect`.

## [1.11.0] - 2026-12-10

Playing through Flock's relay: `start_multiplayer()` reaches a host on another network through Flock's relay, so
players on different networks play together with no port forwarded, and the game's networking code is the same as for
a direct connection.

### Added

- **Godot's networking through the relay**: the game's `ENetMultiplayerPeer` talks to sockets on the player's own device,
  and the SDK carries their packets through the player's address on Flock's relay (over UDP, TCP or TLS, whichever the
  network allows). `@rpc`, `MultiplayerSpawner`, `MultiplayerSynchronizer` and `player_id_of_peer()` work as for a
  direct connection, and a relayed player is held until Flock has verified its join token, like anyone else. The host
  keeps up to 64 relay addresses at once, counting ones it never let in; one never let in gives its place up after 30
  seconds once that is full. A player's game receives packets from the host's relay address alone.
- **`FlockMultiplayerSession.use_relay`** (C# `UseRelay`), set before `start_multiplayer()`:
  - `RELAY_WHEN_NEEDED` (the default): the host publishes its direct addresses and its relay address; a player on the
    host's network tries its LAN address, and the relay when the host does not answer there within 3 seconds, and a
    player on another network goes through the relay, or, when its own relay cannot open, to the host's public address
    (failing with the relay's code, naming that address, when it does not answer either). A host whose relay cannot
    open hosts directly, with a warning (none when the relay is off for the game).
  - `RELAY_ALWAYS`: the host listens on its own device alone and publishes its relay address only; a player goes through
    the relay, and is refused with `flock.relay_not_offered` when the host published none.
  - `RELAY_NEVER`: direct only, as before; a player is refused with `flock.could_not_connect` when the host is reached
    through the relay alone.
- **`relay_lost(error)`** on the session (C# `RelayLost`): the relay stopped working mid-game, once per start,
  with `flock.relay_lost` saying why. A relay that stops while a player is still joining fails its `start_multiplayer()`
  with `flock.relay_lost` instead.
- A player going through the relay publishes its relay address on its seat, and the host lets it in through its own
  relay (a relay may give each player an address of its own).

### Changed

- **`start_multiplayer()` opens the relay by default**: a host now also asks Flock for its relay logins and publishes
  mode `relay`, and a player on another network connects through the relay rather than to the host's public address.
  Set `use_relay` to `RELAY_NEVER` for the earlier behaviour. Every player going through the relay runs 1.11.0 or later,
  the host included; an earlier player connects to a 1.11.0 host's public address as before (which needs the host's
  port forwarded across networks), and cannot reach a `RELAY_ALWAYS` host.
- The relay address is given back when the session ends, hosting moves, or the game closes or replaces its peer.

### Fixed

- A wrong relay login on a relay that answers it with 400 (where others answer 401) now reads as the login refused,
  with the fix to start again for a fresh login, rather than "refused an address (400)". A 400 before the relay's
  challenge still reads as an address refused.
- A relay that stops while a player joins fails `start_multiplayer()` with `flock.relay_lost` only; the session no
  longer also raises `relay_lost`. Over TLS, the relay keeps up with a busy host (it read one TLS record per pass).
- A party member who left or was removed from the party's last match no longer hears it again when the party's search
  is read again, and a search reading asked for just as another player signed in is still sent.
- A host whose public address cannot be found is warned correctly: with `RELAY_NEVER` only players on its own network
  can join. A relay answer the SDK cannot read fails with `flock.invalid_response` and a fix, rather than reading as
  the relay switched off.
- Cancelling a host's `start_multiplayer()` while its relay opens frees the port at once.
- Through the relay: a player the host dropped who comes back is heard at once, not after up to ten minutes; a host stops
  keeping the relay open for players who left; an address the relay reserved but answered too late for is given back;
  a player's bridge carries only the game's own networking socket.
- `restore_sign_in()` answers true when the saved token has expired and the server cannot be reached: the player plays
  offline and the token is renewed later. Only the server refusing the token answers false (it answered false before
  while leaving the player signed in).
- `sign_out()` deletes the saved sign-in before anything else, so a game that quits right after signing out starts
  signed out on the next launch.
- A 403 on a token renewal (from a proxy or a firewall) no longer signs the player out; the token is kept and renewed later.
- A redirect is no longer followed, so the player's token and the API key never go to another address: the call fails
  with the new code `flock.redirected`, naming the address, and the fix says to set `api_url` to the final https address.
- A player's saves (`update_player_data`, `update_player_data_field`, `unlock_achievement`) go out one at a time, so a
  retried older save can no longer overwrite a newer one.
- `Flock.set_token_store(null)` after initializing goes back to the default saved sign-in instead of leaving none.
- Reading your own player data while an update, a shop purchase or a player-data cache clear lands no longer keeps the
  old value for the rest of the launch.
- An asset bigger than the whole asset cache budget is still downloaded and readable; `get_file_path` answered a path
  that had already been deleted.
- After a read served from the cache while offline, notifications already announced are not raised again through
  `notification_received` once back online.
- A 200 or 204 with an empty body (from a proxy) no longer deletes queued analytics events or a session end; they are
  kept and sent again.
- A session end recovered from an earlier launch the same day now counts in the tracking-health pending counts.
- Content code: a dashboard name carrying an invisible text-direction mark (common in Arabic names) no longer breaks
  the generated GDScript, and a name starting with an Arabic-Indic digit makes a valid class or constant name.
  `--check` reports generated files the dashboard no longer has, and renaming only a name's capitals no longer leaves
  the old C# file on a case-sensitive disk.
- In the Flock window, changing the API address, the API key or the game version name clears the resolved game and version and looks
  them up again at once; until then the checklist, Play and export say the version is not resolved. Open-ended number
  settings (the hitch threshold) accept values past their usual maximum, and the Generated code path field no longer
  suggests leaving it empty.

## [1.10.0] - 2026-12-10

The relay client: the SDK reaches Flock's relay (a TURN relay) and keeps an address on it, the part that lets players on
different networks play together. A game cannot use it yet: the next version starts Godot's own networking through it.

### Added

- **An address on Flock's relay for a player's seat**: the SDK asks Flock for the relay logins of the player's seat in the
  session, looks up the relay's name, reserves the address and keeps it on a thread of its own (the relay is asked every
  15 seconds, the address renewed at half its lifetime and at least every 4 minutes, openings and channels renewed
  before they lapse), and gives it back when it is closed. A session that ends while the relay opens gives its address
  back at once. Packets to and from other players' relay addresses go through it.
- **Every way in to the relay Flock lists is tried**: UDP over IPv4, then over IPv6, then TCP and TLS over IPv4, then over
  IPv6, each starting once the one before it failed or has had 2 seconds (half a second for another port of the same
  transport and family), so a network that blocks UDP (some phone
  hotspots, offices and schools) still gets in. The first way that opens is kept and every other given back. When it is
  not UDP over IPv4, one line says which way it took.
- **Four error codes** on `FlockError` (and `FlockError` in C#), each with its fix:
  - `flock.relay_not_offered`: Flock lists no relay for the game (switched off in the dashboard, or paused for the bill);
  - `flock.relay_unreachable`: no way in answered, naming every way tried and why each failed;
  - `flock.relay_refused`: the relay said no (the login, no room, an address it would not let in, or a code of its own);
  - `flock.relay_lost`: the relay, having answered, answered nothing for 45 seconds; it closed the connection; or it let
    the address go.

## [1.9.0] - 2026-12-09

The C# surface for multiplayer: a C# game hosts, joins, hears every change and plays, with the same objects a GDScript
game has.

### Added

- **The party's, session's and search's signals are C# events**: `FlockParty.MembersChanged`, `LeaderChanged`,
  `SettingsChanged`, `Ended` and `SearchStarted`; `FlockMultiplayerSession.PlayersChanged`, `HostChanged`,
  `ConnectionChanged` and `Ended`; `FlockMatchSearch.Matched` and `Ended`. A handler does not keep its object alive,
  as in GDScript, and a handler that is a method of a node that was freed is dropped, as Godot does for its own signals.
- **A C# handler that throws no longer stops the others**, on these events and on `FlockClient.Events`: each handler
  runs on its own, as each connection of a GDScript signal does, and the exception is logged. Before, the first handler
  that threw (one left behind by a scene that was freed, for example) kept every handler after it from running.
- Every C# model now carries its class description in its documentation comment; the description of 43 of them was
  missing.

### Changed

- **In C#, a party, a session and a search are one object each**: every call that answers one (`HostSessionAsync`,
  `GetMySessionAsync`, `MakeHostAsync`, a search's `Matched`) answers the same C# object, so a handler attached once
  hears every change. Before, each answer was a new C# object.
- **Their properties read the object as it is now.** Before, they held what the call answered, so a session's
  `HostPlayerId` stayed the old host after hosting moved. Every other model still holds what its call answered.

## [1.8.0] - 2026-12-09

Join verification: only the session's players get into the host's game, each checked by Flock and then by the game.

### Added

- **`start_multiplayer()` lets only the session's players in.** A player asks Flock for a join token (it lasts 60
  seconds) and sends it in Godot's authentication step; the host holds the player there until Flock has verified the
  token, then lets it in. Anyone else (no token, a made-up or expired one, one for another session, a player no longer
  seated, the same player connected twice) is told why and dropped before `peer_connected` fires, so none of its
  traffic reaches the game. A host that cannot get Flock's answer within 8 seconds refuses the player rather than let
  it in unchecked, and logs a warning for each player it refuses because Flock could not check the token.
- **`FlockMultiplayerSession.approve_joining_player`**, the host game's own check, run once Flock has verified a
  player: called with the peer id and the Flock player id, it returns `true` to let the player in, or `false` or a
  reason to refuse, which the player reads. It may `await`, for up to 9 seconds from the player connecting; a check
  that has not answered by then, answers something else, or whose object was freed refuses the player, with a
  warning on the host.
- **`FlockMultiplayerSession.player_id_of_peer(peer_id)`**, the Flock player of a peer while the started peer runs:
  peer 1 is the host, this device's own peer is the signed-in player, and on the host every peer it let in.
- The error code **`flock.join_refused`**, with its fix: a refused player's `start_multiplayer()` completes with it,
  its message saying why the host refused (the game's own reason quoted) and its fix what to do.

### Changed

- `start_multiplayer()` needs a `SceneMultiplayer` with no `auth_callback` of the game's own: it sets that callback,
  and `auth_timeout` to 10 seconds (Godot's 3 seconds can be too short for Flock's check on a slow network), until its
  peer stops running there, then puts back what the game had. Another `MultiplayerAPI`, or a game's own
  `auth_callback`, is refused with `flock.invalid_argument`; for a game's own callback, the fix names
  `approve_joining_player`.
- A player and its host must both run 1.8.0 or later: a host before it never answers the player's join token, so the
  player is refused once Godot's 10 seconds pass.

## [1.7.0] - 2026-12-08

Connecting players: one call starts Godot's own networking for a session, the host listening and every other player
connecting to it.

### Added

- **`FlockMultiplayerSession.start_multiplayer(port = 7777, multiplayer_api = null, wait_for_host_seconds = 60.0)`**
  completes with the `ENetMultiplayerPeer` it set on `multiplayer_api` (the scene tree's when `null`). The host listens
  on the port (UDP) and publishes its addresses on its own network (LAN) and its public internet address, which it
  learns from a public server Flock lists (a STUN server); a player waits for that, connects to the host's LAN address
  when the two share a public address (the one nearest its own when the host has several) and to its public address
  otherwise, and completes once the connection is up. When no STUN server answers, the host publishes its LAN addresses
  alone, which only players on its network reach. Once it has completed, the game closes the peer after `host_changed`
  or `ended`: the SDK leaves it to the game.
- **`FlockMultiplayerSession.connection`**, how to reach the host as the host published it, and the signal
  **`connection_changed`**, raised when the host publishes again or hosting moves and the old host's way is gone.
- **`FlockMultiplayerSession.publish_connection(values)`**, for a connection the game makes itself (Steam, a WebSocket
  server, a web build): the host publishes values with a `mode` of the game's own naming (anything but `direct` and
  `relay`, which are Flock's own), and every player reads them from `connection`.
- Three error codes, each with its fix: **`flock.host_never_published`** (the host published nothing in time, the
  session ended first, or hosting moved to this player), **`flock.could_not_start`** (the port is taken, the device has
  no network address, the session ended while the host started, or a web build) and **`flock.could_not_connect`** (the
  host did not answer at the address it published, which names the firewall or the port forwarding it needs, or the
  host published no usable address or a connection of the game's own). A start is also refused while another start
  of the session runs, or while a peer already runs on the API, and it stops (closing its peer and putting Godot's
  offline peer back) when the session ends, hosting moves, the host publishes anew or the game sets another peer.
- In C#: `Connection`, `StartMultiplayerAsync()` completing with the `ENetMultiplayerPeer`, and
  `PublishConnectionAsync()`.

### Changed

- The fix for `multiplayer.not_host` also names `publish_connection()`.
- The guide, now [Multiplayer: parties, sessions, matchmaking and playing together](addons/flock/docs/multiplayer.md),
  has a section on playing together.

## [1.6.0] - 2026-12-08

Matchmaking: a player searches a queue alone or with their party, and the match hands back its session.

### Added

- **`Flock.multiplayer_service.find_match(queue_name, attributes)`** searches the queue named in the Flock dashboard
  (letter case included; spaces around the name are dropped), carrying the game's own `attributes`, and completes with
  a **`FlockMatchSearch`** once the server has queued it. A player searches once at a time per game: a search left from
  an earlier launch is cancelled and this one made in its place, and another running search is refused with
  `matchmaking.already_queued` at once, without sending, so a search the server matched a moment before keeps its match.
- **A party searches as one**: its leader calls `FlockParty.find_match(queue_name, attributes)`, and every member's game,
  the leader's too, hears the search through the new `FlockParty.search_started(search)` signal and follows it to the
  same match.
- **`FlockMatchSearch`**: `id`, `queue_id`, `party_id`, `session`, `has_ended()`, `end_reason()` and `cancel()`, with the
  signals `matched(session)` and `ended(reason)`. The reason is one of `END_MATCHED`, `END_CANCELLED`, `END_EXPIRED`,
  `END_PARTY_CHANGED` or `END_SIGNED_OUT`, or a reason the server added.
- **The match hands back its session**: `matched` carries the `FlockMultiplayerSession` the SDK keeps (the one
  `get_my_session()` answers), kept up to date and seated from then on. A game whose multiplayer settings create no
  session on a match gets `ended(END_MATCHED)` alone, with `session` null.
- **The server's search is cancelled when the player goes**: signing out sends the cancel first (the search ends as
  `END_SIGNED_OUT`); quitting sends it as the game
  closes, waiting at most one second (a Web export cannot send it; the server lets the search run out instead). Any member's
  `cancel()` stops a party's search for the whole party, and the party changing (a player joining, leaving or removed,
  or the party disbanded) ends it as `END_PARTY_CHANGED`.
- **A party member's game follows a search that matched before it read it**, and a failed reading of the search or of
  the match's session is read again after `FlockConfig.multiplayer_read_again_seconds`, so one failed reading does not lose the match.
- **`cancel()` always wins here**: a match the server formed a moment before the cancel gives its seat up, so a player
  who cancelled is not put in a game, and `matched` is not raised (if giving the seat up fails, a warning is logged
  and the server frees it after the game's timeout).
- In C#: `FindMatchAsync()` on the provider and on the party, and on the search `CancelAsync()`, each completing with
  the `FlockMatchSearch`.

### Changed

- A search whose answer was lost is sent again: the server refuses the second as `matchmaking.already_queued`, and
  `find_match()` cancels the search the first one made and makes it once more, so no search is left running unheld.
  A second `find_match()` while one is still on its way is refused before sending.
- The fixes for the matchmaking error codes now name the calls they are about (`find_match()`,
  `FlockMatchSearch.cancel()`, `FlockParty.search_started`, `FlockParty.is_leader()`).
- The background updates also follow the player's search, and `FlockConfig.multiplayer_read_again_seconds` reads it
  again as it does the party and the session.
- The guide, now [Multiplayer: parties, sessions and matchmaking](addons/flock/docs/multiplayer.md).

## [1.5.0] - 2026-12-07

Sessions: a host seats up to 16 players, who join by a code only the host reads, and every seated game hears each change.

### Added

- **Sessions on `Flock.multiplayer_service`**: `host_session(max_players, data, same_version_only)` opens one the player
  hosts (2 to 16 seats, `0` for the game's default; the game's own `data`; players on another game version kept out by
  default), `join_session(join_code)` takes a seat by its code in any letter case, and `get_my_session()` finds the
  player's seat after a restart (or answers `null`). A player holds one seat at a time per game.
- **Sessions are private**: only the host reads `join_code`; every other player reads it empty. A player who becomes the
  host reads it from then on.
- **`FlockMultiplayerSession`**, the player's session, kept up to date while the seat is theirs: `players`
  (`FlockMultiplayerSessionPlayer`, longest seated first), `host_player_id` and `is_host()`, `join_code`, `max_players`
  and the game's own `data`. Its calls: `leave()`, and for the host `end()` and `make_host(player_id)`. The SDK keeps it:
  the three calls above hand back the same object for as long as the player sits in it.
- **Heartbeats keep the seat**: the first as soon as the session is held (after a restart too), then one per interval
  the server sets (20 seconds with the default timeouts), each sent once. A failing
  heartbeat logs one warning for the run of failures, and the heartbeats carry on. Quitting does not leave the session,
  so a restart finds the seat; the server gives up a silent seat after the game's timeout (90 seconds by default).
- **Signals for each change**, whoever made it: `players_changed`, `host_changed` and `ended(reason)`, with the reason one
  of `END_LEFT`, `END_ENDED_BY_HOST`, `END_HOST_LEFT`, `END_EMPTY`, `END_EXPIRED`, `END_DROPPED`, `END_KICKED`,
  `END_MOVED_TO_ANOTHER_SESSION` or `END_SIGNED_OUT`, or a reason the server added. When the host leaves or goes silent,
  the player seated longest hosts.
- The guide, now [Multiplayer: parties and sessions](addons/flock/docs/multiplayer.md).
- In C#: `HostSessionAsync()`, `JoinSessionAsync()`, `GetMySessionAsync()`, and on the session `LeaveAsync()`,
  `EndAsync()` and `MakeHostAsync()`, each completing with the `FlockMultiplayerSession`.

### Changed

- The fixes for the session error codes now name the calls they are about (`get_my_session()`, `join_session()`,
  `host_session()`, `FlockMultiplayerSession.leave()`, `end()` and `make_host()`).
- The background updates now also run while the player holds a session, and
  `FlockConfig.multiplayer_read_again_seconds` reads the held session again as it does the party.
- Hosting, ending and handing hosting over are never sent a second time after a lost answer: measured against the
  server, a second host opens a second session and ends the first, and a second end or hand-over is refused.
- `join_party()` drops spaces and line breaks around the invite code before sending it, as `join_session()` does with
  the join code: a code pasted from a chat window with a trailing line break was refused as not found.
- A party call answered after the player made or joined another party no longer makes the new party's readings wait for
  the next change.

## [1.4.0] - 2026-12-07

Parties: players group up by invite code, and every player's game hears each change.

### Added

- **Parties on `Flock.multiplayer_service`**: `create_party(max_size, settings)` makes one the player leads,
  `join_party(invite_code)` joins one by its code in any letter case, and `get_my_party()` finds the player's party after
  a restart (or answers `null`). A player is in one party at a time per game.
- **`FlockParty`**, the player's party, kept up to date while it is theirs: `members` (`FlockPartyMember`, in the order
  they joined), `leader_player_id` and `is_leader()`, `invite_code`, `max_size` and the game's own `settings`. Its calls:
  `leave()`, and for the leader `kick(player_id)`, `make_leader(player_id)`, `update(max_size, settings)` and
  `disband()`. The SDK keeps it: the three calls above hand back the same object for as long as the player is in it.
- **Signals for each change**, whoever made it: `members_changed`, `leader_changed`, `settings_changed` and
  `ended(reason)`, with the reason one of `FlockParty.END_LEFT`, `END_DISBANDED`, `END_KICKED`, `END_REMOVED` or
  `END_SIGNED_OUT`. Changes arrive through the background updates of 1.3.0, which now run while the player holds a party.
- Settings are the game's own JSON: values JSON cannot carry (a `Vector2`, an infinite number) are refused before
  sending, with `flock.invalid_argument` and a fix.
- **`FlockConfig.multiplayer_read_again_seconds`** (10 by default): how often the party is read again while the server
  cannot send its changes. `0` never reads at intervals.
- A guide, [Multiplayer: parties](addons/flock/docs/multiplayer.md).
- In C#, the party's calls are awaitable like every other call: `LeaveAsync()`, `KickAsync()`, `MakeLeaderAsync()`,
  `UpdateAsync()` and `DisbandAsync()`, each completing with the `FlockParty`.

### Changed

- The fixes for the party error codes now name the calls they are about (`get_my_party()`, `FlockParty.leave()`,
  `make_leader()`, `kick()` and `update()`).
- Creating a party, removing a player, handing over leadership and disbanding are never sent a second time after a lost
  answer: measured against the server, a second send after the first one worked is refused.

## [1.3.0] - 2026-12-06

Multiplayer setup: `Flock.multiplayer_service`, and the background updates parties, sessions and searches will use.

### Added

- **`Flock.multiplayer_service`** (C#: `Flock.MultiplayerService`), where parties, sessions and matchmaking will live.
  It is not called `Flock.multiplayer` because every Godot node, the `Flock` autoload included, already has the
  engine's own `multiplayer` property. It has no calls of its own in this version.
- **Background updates**: while the player holds a party, a search or a session, the SDK hears their changes through
  one call the server holds until something changes (under 0.1 s, measured, from another player joining the party
  to the change reaching this game). Nothing is sent while the player holds none of them. A quiet hold never marks the game offline. When the
  server switches background updates off (`live_updates.disabled`) or answers too many calls a minute, the SDK reads
  the party, search or session again at intervals until the server's `Retry-After`, then goes back. A sign-out,
  another player signing in, `Flock.initialize()` and the SDK's teardown stop it, and an answer that arrives after one
  of them is dropped. No call in this version holds a party, a search or a session yet.

### Changed

- The fix for `live_updates.disabled` now says nothing needs doing: the SDK reads again at intervals by itself.

## [1.2.0] - 2026-12-06

Error codes as named constants, and the fixes for the multiplayer, party and matchmaking codes ahead of those features.

### Added

- **Every feature code the server sends that this SDK knows is a constant on `FlockError`**, in GDScript and C#, named after the code:
  `multiplayer.session_full` is `FlockError.MULTIPLAYER_SESSION_FULL`, `player.invalid_login_credentials` is
  `FlockError.PLAYER_INVALID_LOGIN_CREDENTIALS`. Compare `error_code()` (`ErrorCode`) with these instead of a typed
  string. Comparing strings still works; a code newer than the SDK has no constant and arrives as the server's string.
- **A fix for each code the session, party, matchmaking and background-update routes can send**: 19 session codes
  (among them `multiplayer.kicked`, `multiplayer.session_closed`, `multiplayer.cannot_kick_host`,
  `multiplayer.max_players_below_seated` and the three requests for replacement players), 8 party codes, 11
  matchmaking codes and `live_updates.disabled`, plus `conflict`, the server's code for two requests racing on one thing. `conflict` has no constant: compare it as
  `"conflict"`, since `FlockError.CONFLICT` is the SDK's own code for a 409 that carried no code.
  No call in this version reaches these routes yet.

## [1.1.0] - 2026-12-02

Analytics: the session record, the default events and their parameters, the tracking plan, performance windows and
the game's own errors. **It has breaking changes**, listed under Breaking.

### Added

- **Launch events**: `app_open` on every launch, `first_launch` on a device that never played the game (not on one
  with a session number or consent answer saved by an earlier launch), and `app_update` with `previous_app_version`
  when `application/config/version` changed. All three wait for consent.
- **The `flock_` parameters on every event**: `flock_platform` (`windows`, `macos`, `linux`, `android`, `ios`, `web`),
  `flock_os`, `flock_device_model`, `flock_language` (a tag such as `en-US`), `flock_app_version`, `flock_sdk_version`
  and, during a session, `flock_session_number`. A value the device cannot give is left out; a key the game sets
  itself keeps the game's value.
- **`analytics_send_default_events`** (on): off, the SDK records none of its own events (the performance events
  excepted, which have their own setting), while the session still starts and ends on the server.
- **The tracking plan**: `record_level_start`, `record_level_complete`, `record_level_fail`, `record_checkpoint`,
  `record_tutorial_step`, `record_settings_change`, `record_match_start` and `record_match_complete`, with
  `MATCH_RESULT_WIN`, `MATCH_RESULT_LOSS` and `MATCH_RESULT_DRAW`. Every argument is optional and an argument left
  out is not sent.
- **Performance windows**: with `analytics_track_performance` on (off by default), `performance_window` every ten
  seconds of play (frame time median, 95th and 99th percentile, hitches of `analytics_hitch_frame_time_ms` or more,
  60 by default, memory, the scene as `map`) and `level_loaded` on each scene change, both under the category
  `playtest`. Frames while the game is paused count.
- **The game's own errors, reported on Godot 4.5 and later**: script errors, `push_error()` and engine errors from
  any thread arrive as exception log entries with their stack trace. A repeat inside
  `analytics_exception_repeat_window_seconds` (60) is counted and sent once as a summary; a launch reports at most
  100 different faults. `analytics_capture_exceptions` (on) turns it off. On 4.4 nothing is captured, and the SDK
  says so in the console and, once per build, with a debug entry `exception_capture_limited`.
- **A crashed session gets its `session_end`** on the next launch, with reason `unexpected_exit`, under the session
  that crashed and dated when it was last alive. Its `app_termination` now carries `app_version` and
  `unhandled_exception_count`, the errors reported for that session.
- The session start tells the server the SDK version and what earlier launches left unsent (left out when nothing
  waits). A start whose answer timed out waits longer before it is tried again, as it may have opened a session.
- `record_event()` refuses the names the SDK sends itself (`FlockAnalyticsProvider.RESERVED_EVENT_NAMES`), with a
  warning.

### Breaking

- **The session-end reasons are the words every Flock client sends**: `ended_by_the_game`, `quit`, `sign_out`,
  `player_changed`, `timeout`, `restarted` and `unexpected_exit`, sent as `reason` (was `end_reason`). An end the
  game asks for defaults to `ended_by_the_game`; another player signing in ends the session as `player_changed`.
  The constants `REASON_MANUAL` and `REASON_LOGOUT` still compile and now hold `ended_by_the_game` and `sign_out`;
  a dashboard filter on the old words needs the new ones.
- **`screen_view`** carries `screen_name` (was `screen`) under the category `screen` (was `navigation`).
  `CATEGORY_NAVIGATION` still compiles and holds `screen`. A screen name of only spaces records nothing.
- **`session_end`** no longer carries `max_fps` or a `session_id` property: the event's own session says which.
  `average_fps` and `min_fps` are rounded to one decimal.
- **The heartbeat records no `sdk_heartbeat` event**; it only keeps the crash marker current. A game may record an
  event of that name itself.
- **`app_termination` is a debug log entry, read on Diagnostics**, no longer an analytics event, and is sent only
  for a crash or an OS kill (`classification` `abnormal` or `background_kill`), never after a quit. Its details
  are the entry's `extra_data`; it no longer carries `session_number` or the `flock_` parameters. A launch that
  crashes with no session running (before sign-in, or between two sessions) is now reported too, without
  `previous_session_id`.
  `analytics_send_default_events` does not stop it, and a game may record an event of that name itself.
- **A session start is not sent again after a lost reply**, which could open a second session on the server.
- Every event now carries the `flock_` parameters, so an event's properties hold more keys than the game set.

## [1.0.0] - 2026-12-01

The first release. The public API is now stable: from here on, a change that breaks a caller waits for 2.0.

### What 1.0.0 is

- **Sign-in**: device, email, Google, Apple and Steam sign-in, account linking, password reset and email
  verification, local players, and a saved sign-in that is encrypted, tied to its API key and restored on the next
  launch with `restore_sign_in()`.
- **Game and remote config**: game and version metadata, dashboard config, patches and per-player features, with
  answers kept on disk for when the server cannot be reached.
- **Player data**: templates, rows and bans; writes, with a queue that keeps them through a lost connection and a
  restart. Money is never re-sent after an unclear failure and never queued.
- **Shop and inventory**: the catalogue, purchases, consuming and inventory.
- **Leaderboards**: boards, standings, rank and the players around you.
- **Notifications**: the inbox, unread counts, templates, scheduled reminders and push token registration.
- **Assets**: the library, downloads, textures, audio and a cache on disk.
- **Analytics**: sessions, events, transactions, crash reports and logs. Everything but transactions is sent in
  batches and kept on disk across a quit or a crash; a transaction is sent at once. With
  `analytics_require_explicit_consent` on, nothing is recorded until the player agrees (transactions excepted, as
  part of the purchase record).
- **GDScript and C#**: every call, signal and class from either language, with typed results.
- **The editor**: the setup window with its checklist, the game version lookup, the play guard, and typed
  GDScript and C# content code generated from your dashboard, with a drift check for CI.
- **Every failure says what is wrong and how to fix it**, with the server's own reason when it gives one.
- **Godot 4.4.1 to 4.7.2**, standard and .NET, with 4.4.1, 4.5.2, 4.6.3 and 4.7.2 tested on every change; exported
  games tested on Windows, Linux, Android and the Web (the Web in the standard build).

### Fixed

- **Initializing again at a new `api_url` is online at once.** A failure at the old address no longer keeps the
  new one's reads refused as offline for `offline_grace_seconds`. `Flock.events.offline_changed` reports `false`
  when that happens. Initializing again at the same address keeps the wait.
- **An error page that is not UTF-8 no longer prints "Unicode parsing error"** in the game's console. A proxy's
  Latin-1 page, an asset storage error page and the editor's answers (the version lookup, content code) are read
  as Latin-1 when they are not UTF-8; the failure is the same as before.

### Removed (breaking)

- `Flock.is_beta()` and `FlockVersion.IS_BETA_VERSION`. They only marked the releases before this one.

## [0.29.1] - 2026-12-01

The download is the addon folder and nothing else, ready for Godot's Asset Library.

### Changed

- **A release archive holds only `addons/flock/`**: the addon, its licence, a short README and the guides. Extract it
  into your project's folder; to update, delete `addons/flock/` and extract the new release in its place. Your
  settings (`res://flock_config.tres`) and generated content code live outside it. The archive no longer carries the
  full README and the CHANGELOG, which stay on the repository page.
- **The guides live in `addons/flock/docs/`** in the repository too, so a checkout and an install have them in the
  same place. **Project → Tools → Flock → Setup guide** looks there, and says to install the whole folder again
  when the guide is missing.
- The licence names Qwacks as the copyright holder.

## [0.29.0] - 2026-12-01

The public API as it will be at 1.0, and every defect a review of the whole SDK found before it.

### Changed (breaking)

- **One word for signing in.** `login_with_*` is `sign_in_with_*`; `refresh_token()` is `renew_sign_in()`;
  `try_restore_session()` is `restore_sign_in()`; `auth_test()` is `check_sign_in_with_server()`, which completes with
  the player id the server sees. The signals are `signed_in`, `signed_out`, `sign_in_expired`, `sign_in_renewed` and
  `sign_in_restored`. `FlockConfig.persist_session` and `session_file_path` are `persist_sign_in` and
  `sign_in_file_path`. "Session" now means only the analytics play session.
- **Signing in or registering completes with a `FlockAuthInfo`**, the same one `signed_in` carries. No tokens reach
  the game.
- **Every signal is typed.** `session_ended` carries a `FlockSessionSummary`, and `session_summary()` returns one, or
  null when there is no session.
- **Player-data writes are on `Flock.player`** (`update_player_data`, `update_player_data_field`, `add_game_funds`,
  `unlock_achievement`, `flush_pending_writes`, `pending_write_count`, `clear_pending_writes`); `Flock.commands` is gone.
  `flush_pending_writes()` completes with a `FlockFlushResult`, and a call made while one runs joins it.
- **"Me" or a named player:** `get_my_data()` and `get_player_data(player_id)`, `get_my_ban()` and
  `get_player_ban(player_id)`, `get_my_inventory()` and `get_player_inventory(player_id)`, `purchase(item)` and
  `purchase_for_player(item, player_id)`. No call takes an empty id to mean the signed-in player.
- **Analytics:** `track_event()` is `record_event()`; `spooled_count()` is `waiting_event_count()`.
  `record_transaction(amount, currency_code, details)` needs the currency, and its other fields go in `details`; a key
  it does not know fails with `flock.invalid_argument`, naming it.
- **`add_game_funds()` is refused while earlier writes are waiting**, with `flock.invalid_argument` and a fix that
  says to call `flush_pending_writes()` first: sent past them, the grant would reach the server before them.
- **An analytics provider kept from before `initialize()`** answers `flush()` and `end_session()` with the
  `flock.not_signed_in` failure that says it belongs to an earlier client, as its other calls already did.
  `log_logic_error()` starts with the same arguments as `log_exception()`.
- **Settings:** `enable_offline_cache` and `enable_asset_cache` are `offline_cache_enabled` and `asset_cache_enabled`;
  `offline_latch_seconds` is `offline_grace_seconds`; `asset_download_retry_count` is `asset_download_max_attempts`,
  which counts every attempt (default 4). `asset_download_timeout_seconds` now defaults to 30 and is the time a
  download may go without receiving anything; before, a stalled download never ended.
- `FlockConfigProvider` is `FlockGameConfigProvider`. `FlockAnalyticsAck.ok` is gone; its `count`, and
  `FlockLeaderboardRefusal.retry_after_seconds`, are null when the server did not send them. Every listing's first
  page is 1. Lists of names are `PackedStringArray`. `get_dict()` is `get_dictionary()`, `is_apns_token()` is
  `is_apple_push_token()`, and `FlockAuthInfo.METHOD_SESSION_RESTORE` is `METHOD_SIGN_IN_RESTORE`.
- **Calls a game must not make are internal now:** `Flock.http()`, `cache()` and `session()` are gone, and the
  analytics provider's shutdown, `FlockEvents.raise()`, `FlockRequest.complete()` and its siblings are no longer public.
- C#: the error codes are constants on `FlockError`, beside `ServerMessage`, `ReachedServer`, `IsTransient`,
  `IsPermanentlyRefused` and `Describe()`; `FlockResult<T>.ValueOr()`; `ToDictionary()` is a method.

### Changed

- `get_items_by_shop()` takes an optional `patch_id`.
- **A purchase, consume or fund grant refused for an expired token renews the sign-in and is sent once more**: the
  server refuses it before doing anything. Any other failure is still never sent again.
- **A purchase, consume or fund grant whose outcome is unknown** (no answer, a server failure, an answer that cannot be
  read) says so, and says to read the wallet or inventory before offering it again.
- **A player-data write made while nobody is signed in is refused** with `flock.not_signed_in`, rather than queued
  where nothing would ever send it.
- Registering, recording a transaction, and the password-reset and email-verification calls are not retried after a
  failure: a second send would change what the first did.
- `FlockError.server_message` holds the server's own message.
- A re-initialize ends the analytics session as `restarted`. `clear_local_data()` starts a new session for a signed-in
  player; the erased one stays open on the server. A close request the game may decline, and an Android back press,
  end the session only when the engine will really quit on them. `sdk_heartbeat` carries the pause count.

### Fixed

- **Signing out could sign out a player who signed in meanwhile**, delete their saved sign-in and revoke their token
  on the server. A sign-out now ends only the sign-in it was asked for, and the revoke renews an expired token so it
  reaches the server.
- **A write made while earlier writes were queued went out first**, so an older value landed on the server last.
- **Player-data writes, achievements and the template read never renewed an expired token**, so every save failed
  once a sign-in was older than its token.
- **One player's template rows were served to the next player.** `clear_pending_writes()` left the discarded values
  showing.
- **Requests froze while the scene tree was paused**, and retries froze at `Engine.time_scale` 0. A retry went out
  with the sign-in of whoever had signed in since; a request waiting for a connection was sent after a re-initialize
  to the old address with the new key; a request cancelled while waiting to retry was sent anyway, and so was a
  purchase, fund grant or write cancelled while it waited for a free connection.
- **Cancelling a call several callers shared ended it for all of them** (sign-out, flush, every shared read), and a
  call that writes, cancelled while its token was renewed, was still sent. A timed cancel from C# ran off the main thread.
- **A call sent again after its token was renewed could go out as the next player** when their sign-in answered on
  the same frame: a sign-out's revoke ended their sign-in, and a template read kept their rows as the first player's.
- **A write queued offline was dropped after a few minutes of the server answering 503** while the game kept saving;
  a 5xx, 408 or 429 no longer counts toward its 50 attempts. An achievement cancelled while its row was read was still
  unlocked, and a fund grant or achievement whose player signed out or changed during that read went out, or was
  queued, as the next player; it completes with `flock.cancelled`.
- **An asset download was cut off as a timeout after the game stopped running** for longer than the limit; its timeout
  now says how to raise or remove the limit.
- Whole numbers from 2^63 in a waiting event are sent as read, rather than 9223372036854775807 wrapping negative.
- **Withdrawing consent did not stop a send already running**, a withdrawal in one copy of the game did not reach
  another, and a re-initialized client's old analytics kept sending, so events went out twice.
- **A purchase the game cancelled while its sign-in was renewed was recorded as a failed transaction.** It records
  none now. A session end that failed after a re-initialize of the same game was dropped; the new client sends it
  once the server is reachable.
- **A session that failed to start was never tried again.** A session found at start-up was reported with the
  report's time instead of the time it ended, sent once only, never counted as a bounce after a crash, and named the
  reporting launch's SDK version.
- **Whole numbers in events sent on a later launch arrived as decimals** (`1310.0`). They are read back whole,
  including from files earlier versions saved.
- **A renewal refused after its player signed out** answered with the server's refusal; it answers
  `flock.not_signed_in`. A late renewal after a re-initialize no longer deletes the new key's saved sign-in, a sign-in
  answered after a re-initialize says so, and a replaced notifications provider no longer writes its push-token list
  into another backend's file.
- With the asset cache off, a second reader of the same asset on one frame failed.
- Five C# linked-account calls always answered null, and C# kept the old providers after a re-initialize.

## [0.28.2] - 2026-12-01

Whose an analytics session is, and what happens to its end.

### Changed

- **An expired sign-in ends the analytics session, as signing out does**. Before, a session
  whose sign-in could no longer be renewed carried on for nobody, and the next player's events joined it.
- **Another player signing in without a sign-out ends the previous player's session** the same way, and the new
  player gets a session of their own. Before, the new player's events joined the old session.
- The session summary (`session_summary()`, `session_ended`) carries the session's `player_id`.

### Fixed

- **A session's `session_end` event was counted for the next player** after a sign-out or a re-initialize: it was
  recorded after the sign-in was cleared, so it carried no player and went to whoever signed in next. It now
  carries the session's own player, and so does the `app_termination` the next launch records for it.
- **An ended session whose end had not reached the server was lost when the next session started**: the next
  session's crash marker took its place. The same end request, with the time the session really ended, is now
  sent again before the marker is replaced, or as soon as its own send fails if a newer session already holds the
  marker. An end still being sent is not sent twice, and one erased by `clear_local_data()` or a withdrawal is not
  sent at all.
- **A session whose start was still on its way was treated as live**: ending it did not stop it, heartbeats and
  crash notes were recorded for it, pause and resume could be announced unpaired, and coming back after a long
  absence adopted it rather than starting afresh. Now ending it means it never goes live, heartbeats and crash
  notes wait for a live session, a pause during the start is counted but neither it nor its resume is announced,
  and a long absence starts a new one.

## [0.28.1] - 2026-12-01

When an analytics session starts and ends, made safe against answers that land late.

### Fixed

- **Withdrawing and agreeing again while a session start was on its way left no session.** The second start was
  refused as "already being started", and the first one's answer was then dropped. A start's answer now belongs to
  the session it was sent for: agreeing again sends a start of its own, and the earlier answer changes nothing.
- **The late answer to one session's end cleared the next session's crash marker**, so a crash during that next
  session was not reported. The answer now clears the marker only while it is still the ended session's.
- **Signing out while a session start was on its way left a live session after the sign-out**, and events recorded
  under it were later counted for whoever signed in next. Signing out now drops a start still on its way.
- **A quit or a re-initialize during a session start wrote an end with no session id** over an earlier session's
  undelivered end, so that session was never closed. A start still on its way is now dropped instead.
- A start dropped while on its way (by a withdrawal, a sign-out, a quit or a newer start) now answers
  `flock.cancelled`. Before, it answered success with an id that was not the live session's.

## [0.28.0] - 2026-12-01

What a quit, a consent answer and an unknown sign-in do, made to match what they say.

### Added

- **`Flock.analytics.has_consent_answer()`** (`HasConsentAnswer` in C#): true once the player has granted or
  withdrawn on this device, so a game asks its consent question only while it is false. `requires_consent()`
  still reports the setting alone.

### Changed

- **`analytics_persist_session` off now turns quit and crash tracking off too**. Before, it only
  stopped the session number being kept. Off, no marker is kept, so the next launch
  reports nothing, and **a session ended by a quit or a crash stays open on the server**.
- **`player.invalid_login_credentials` names the call for the way in.** A device is told to call
  `register_with_device()` once, an email that the email or password is wrong (or to register first), and a
  Google, Apple or Steam identity to register or `link_oauth()` it. Before, every sign-in got the email advice.

### Fixed

- **With `analytics_auto_end_on_quit` off, a quit was reported as a crash** on the next launch: the session's
  marker stayed armed. The game closing now clears it and sends nothing, so the session stays open on the
  server, as the setting says. A close request the game declines, a re-initialize and a crash are unchanged.
- **Agreeing to collection while signed in starts the session** the sign-in could not start without consent
  (with `analytics_auto_start_session` on).
  Before, a player who signed in first and agreed second had no session until their next sign-in.
- The SDK's own docs and comments, where they disagreed with the code: a session starts on sign-in, not at
  start-up; the spool is not sent at session end; `app_termination` follows a quit as well as a crash;
  `record_screen()` returns nothing; a player's own row list is kept in memory only; the offline window
  (`offline_latch_seconds`) answers from disk without asking; turning the offline cache off also stops analytics
  recording and the saved consent; the C# `FlockError` has no `Describe()` (use `ToString()`); the setup
  window's menu item is **Open Flock setup**, and a new project starts with **Create config**;
  `player.game_version_id_required` now says a proxy dropped the header, since the SDK always sends it.
- Samples that would not run: `get_game_version()` takes no id, `get_player_features()` needs the player's
  id, the C# leaderboard sample read a `board` it never fetched, and a `:=` on an awaited value could not
  infer its type. `get_my_data()` reads one page (the docs said it walked every page), `unlock_achievement()`
  takes the achievement's name, template reads need no sign-in, and the README no longer offers a git
  submodule install, which put the plugin a folder too deep.

## [0.27.0] - 2026-12-01

A signed-in player reads their own config values, and the two editor settings do what they say.

### Added

- **Config for the signed-in player.** With a player signed in, `Flock.game_config.resolve_config_data()` (and a
  generated config class's `fetch()`) answers a `gameplay` or `feature` config as the server resolves it for that
  player: the newest patch, then the overrides of the segments they are in, then their own. The answer is kept for
  the sign-in and saved for that player; offline, or for 30 seconds after the server gave no answer, the saved copy
  answers. Where the player's read cannot answer (no game version for the player, no config by that name) the
  game's values answer for the rest of the sign-in, and a missing game version is warned about once a sign-in.
  Nobody signed in, or another tag: unchanged.
- **An export reports a game version it cannot use**, on every platform: `flock_config.tres` with no game version,
  or another version than the content code was generated for, ends the export with an error naming the fix. Godot
  gives an addon no way to stop an export, so the files are still written. `fail_export_if_version_unresolved`
  turns it off.

### Changed

- The play guard follows `play_mode_guard_enabled` on `flock_config.tres` (the **Advanced** tab of the setup
  window). The project setting `flock/editor/guard_on_play` and the checklist's **Warn me before running with an
  incomplete setup** box are gone; a project that had turned the guard off there turns it off on the config.

## [0.26.0] - 2026-11-30

A game gets typed classes made from its own dashboard content, in GDScript and, in a C# project, in C#.

### Added

- **Project > Tools > Flock > Generate content code** reads the game version's configs, player templates and shops
  with the API key in `flock_config.tres` (no player sign-in) and writes into `generated_code_path`
  (`res://flock/generated` by default):
  - a class per config, with a typed member per field and `fetch()`, which reads the config (its patch when there is
    one): `var result: FlockResult = await GameplayTestConfig.fetch().completed`;
  - a class per player template, with `fetch_mine()`, which reads the signed-in player's row, and `save()`, which
    writes every member back to that row;
  - `FlockShopItemId`, `FlockCurrencyId` and `FlockAchievementId`, constants to pass to `Flock.shop.purchase()`,
    `Flock.commands.add_game_funds()` and `Flock.commands.unlock_achievement()`;
  - `FlockContent`, which records the game version and a hash of everything generated.
  
  A nested object becomes a nested class, a list or dictionary of them a typed `Array` or `Dictionary`, and a field
  the dashboard allows to be null (`integer?`, `list?`) holds null or its value. A type the SDK does not know is
  kept as it arrived, so `save()` still sends it. In a project with a `.csproj`, the same classes are written in C#
  (namespace `Flock.Generated`, `FetchAsync`, `FetchMineAsync`, `SaveAsync`); build the project afterwards.
- **A drift check for CI**: `godot --headless --path . --script res://addons/flock/editor/content_code.gd -- --check`
  exits 0 when the generated files match the dashboard, 2 when they do not (generate again, also after a generated
  file was edited or deleted by hand) and 1 when it could not tell (no config, server unreachable). Import the
  project first (`godot --headless --path . --import`) on a fresh checkout. `-- --write` generates without the editor.
- The generator replaces and removes only the files it wrote (each starts with a "Generated by Flock content code"
  line). A run that would overwrite one of the game's own files, take the name of a class the project or Godot
  already has, or write into `addons/` stops without changing anything, and says which. A game version with no
  content at all (an id typed wrong reads that way) is refused rather than deleting what was generated before.

### Changed

- The config's **Codegen** group in the Inspector and the setup window is now **Content Code**; its one setting,
  `generated_code_path`, is unchanged.

## [0.25.0] - 2026-11-30

The SDK is checked in exported games on Windows, Linux, Android and the Web, and an Android export can always
reach the server.

### Added

- **An Android export gets the INTERNET permission without a setup step**. Godot's
  Android export leaves the permission off, and without it every call fails as if the player were offline. While
  the addon is enabled, its export plugin turns the permission on for every Android export; the export dialog
  shows it as set by a plugin.

### Changed

- **A request that got no answer says why.** The message named only Godot's result number ("Transport
  failure (5)"); it now names the cause, for example "No answer from the server: the TLS handshake failed: the
  address uses https on a port that does not speak TLS, or the server's certificate is not trusted (expired,
  self-signed, issued for another host, or the device clock is wrong)". The code is unchanged
  (`flock.network_unreachable`, or `flock.timeout`), so a game handles it as before. Asset downloads and the
  setup window's version lookup word their failures the same way.

### Fixed

- **An error page that is not JSON no longer prints an engine error.** A proxy's, a CDN's or a wrong address's
  HTML page printed `ERROR: Parse JSON failed` in the game's console beside the SDK's own failure. (A page that
  is not UTF-8 still prints Godot's own "Unicode parsing error".)
- **On the Web, starting the SDK no longer prints an engine error.** The session store asked Godot for the device
  id, which the Web does not have, and Godot printed `ERROR: OS::get_unique_id() is not available on the Web
  platform` each time. `FlockAuthProvider.this_device_id()` now answers "" there without asking.
- **An asset download that cannot write its file fails with its own code, `flock.asset_not_saved`, and is not
  downloaded again**. A full disk or a folder that cannot be written read as
  `flock.network_unreachable` ("could not reach the storage", with a fix about storage), so a game treated it as
  the player being offline, and the download was repeated up to three more times only to fail the same write. It
  now says "Could not save the downloaded asset", its fix names the disk and the folder, and it fails at once.

### Documentation

- **A logged exception has no stack trace in a release export** unless the game turns on Godot's Always Track
  Call Stacks setting, which exists from Godot 4.5; on Godot 4.4 a release export never has one.
  `docs/diagnostics.md` says so.

## [0.24.2] - 2026-11-29

The supported Godot versions are stated, and every pull request tests them.

### Added

- **Supported Godot versions: 4.4.1 to 4.7.2**, the standard and the .NET build. Every pull request runs the unit
  suite and the import check on 4.4.1, 4.5.2, 4.6.3 and 4.7.2 in both builds, and on the .NET build also builds the
  C# bindings against that version's `Godot.NET.Sdk`. Godot 4.3 and older are not supported: MP3 and WAV assets are
  loaded with `load_from_buffer`, which Godot added in 4.4.

## [0.24.1] - 2026-11-29

A purchase whose item cannot be read is no longer sent.

### Changed

- **`Flock.shop.purchase()` stops when its item read fails**. A purchase reads the item
  first, for the price and currency its analytics records carry. When that read failed, the purchase was sent anyway.
  Now nothing is sent, no `Started` or `Failed` record is written, and the read's failure is the answer. So an id no
  item has completes with `shop_item.shop_item_not_found` (it was `shop.item_not_found`, from the purchase), and a
  server that cannot be reached, with no copy of the item kept, completes with that network failure without a
  purchase request whose outcome is unknown. An item set to Inactive in the dashboard still reads by id, so buying
  it still answers `shop.item_not_for_sale`; an item read earlier and deleted since still answers
  `shop.item_not_found` from the purchase.

### Fixed

- **A purchase cancelled while its item was being read is no longer sent.** The game was told the purchase was
  cancelled, yet it went out once the read answered, and could charge the player.
- **A purchase for the signed-in player is no longer sent when that player signs out or changes while its item is
  read**. It went out naming the player who left, and the server bought for them. It now
  completes with `flock.cancelled`. A purchase that names its `player_id` is sent as named.
- **The analytics docs say that a purchase's automatic records wait for consent.** They said every transaction record
  was exempt; only a `Flock.analytics.record_transaction()` call made by the game is.

## [0.24.0] - 2026-11-29

An answer served offline no longer lasts for the rest of the launch.

### Fixed

- **Game content read while the server could not be reached is read again once it can be.** The game and its
  versions, remote config and patches, player templates and their rows, the shop catalogue, a leaderboard's settings
  and asset records are kept in memory for the launch. An answer the offline snapshot served was kept the same way,
  so after one offline read a game showed that copy until it restarted. It is now kept only until the server can be
  reached again (a request completes, or the offline window runs out); the next read then asks the server. While
  offline it still answers, so a record read from a list offline (an asset's bytes by its id, say) keeps working.
- **A read that lands after `clear_cache()` is not kept** on the game, remote config, player, leaderboard and asset
  providers: its caller gets the answer, but neither memory nor the snapshot keeps it, so the next read asks the
  server. The shop already did this.
- **A player-data row a write changed is snapshotted whole.** The snapshot kept only the row's values, so an offline
  read of that row afterwards answered a row with no id, template or player. A change a write queued offline also
  stays what the row shows when the server comes back, until the write is sent.
- **An answer of the wrong shape is not left in the offline snapshot.** The read already failed with
  `flock.invalid_response`, but the answer stayed on disk, so every offline read of it failed the same way until
  `clear_cache()`.
- **The offline window runs out in real time while the game is paused** (`Engine.time_scale = 0`), so
  `Flock.events.offline_changed(false)` and everything waiting on it (replaying queued writes, sending spooled events)
  no longer wait for the game to resume.

### Changed

- `Flock.assets.get_all()` and `get_by_id()` fail with `flock.invalid_response` when the server's answer is not a
  list or an object. Before, `get_by_id()` answered success with a null value and `get_all()`
  an empty list.
- Two `Flock.game` reads of the same thing started on the same frame share one request, as the other providers'
  reads already did.

## [0.23.1] - 2026-11-29

A saved sign-in belongs to the API key it was made with.

### Fixed

- **A saved sign-in is restored only under the API key it was made with, whatever store holds it.** The default
  encrypted file already could not be read under another key; a game's own `FlockTokenStore` could hand another
  game's player back, and every call then went out as a player that game does not have (analytics events were
  refused and dropped). The saved sign-in now carries a hash of the key (`FlockTokenStore.KEY_API_KEY_HASH`; never the
  key itself), and `Flock.auth.try_restore_session()` completes with `false` and a warning under any other key, so
  rotating a game's key signs its players in once more (as the default store already did). A new `api_url` with the
  same key restores it. A sign-in saved by an earlier version carries no key hash and is not restored: players sign in
  once after updating. A custom `FlockTokenStore` must save the dictionary it is given whole; one that drops the hash
  is told so in the warning.

## [0.23.0] - 2026-11-29

Every error code the server can send to this SDK's calls now comes with its own fix.

### Added

- **Fixes for 35 more server codes**, read off where the server raises each one: `shop.item_not_for_sale` (the item
  or its shop is set to Inactive in the dashboard), `shop.player_mismatch` (a `player_id` naming someone other than the
  signed-in player), the purchase and consume refusals (`shop.malformed_reward`, `shop.pack_grants_nothing`,
  `player_inventory.*`), every command refusal (`game_command.*`), sign-in, registration, linking and email codes
  (`player.*`), and the analytics, game, version and log codes. Before, `FlockError.hint()` answered these with "this
  version has no advice for the code".
- `game_version.game_version_not_found` says the version may belong to another game than `FlockConfig.api_key`: the
  server refuses such a pair on every call.
- Fixes for the studio's plan limits, `API_CALLS_LIMIT_EXCEEDED` (any call) and `ANALYTICS_EVENTS_LIMIT_EXCEEDED`
  (analytics events), and `shop.shop_not_found` / `shop_item.shop_not_found` now name a shop set to Inactive.

### Changed

- **A purchase refused with `shop.item_not_for_sale` drops the cached shops**, in memory and on disk, so the next read
  lists what is sold now instead of the item that was switched off. A shop read already on its way when that happens
  still answers its caller, but is not kept.
- **A purchase refused with `shop.insufficient_funds` or `shop.currency_not_held` drops the cached player data**, so the
  balance a game reads before offering the item comes from the server, not from before a spend on another device.
- **A refusal of the game's setup keeps queued writes**: `game.*` and `game_version.*` codes (a wrong API key, a version
  of another game) and a 404 no Flock route answered. `FlockError.is_permanently_refused()` now answers false for them,
  so the offline write queue keeps the player's writes for a build with the setup fixed, as the analytics queue
  already did. Before, the write queue dropped every queued write on the first such answer.
- **A sign-in answered `player.game_jwk_not_configured` is sent once.** The server answers it with a 500 until the
  game's signing key is issued, so the retries could never help.

### Fixed

- `FlockPlayerInventory`'s example offered a row taken back by a refund before it was consumed (status `revoked`, no
  consumption time) as one to consume. It now checks `status == FlockPlayerInventory.STATUS_UNUSED`, and `is_used()` says it is not the same
  as "can still be consumed".

## [0.22.0] - 2026-11-29

C# reads numbers at their full width, and GDScript statics are C# statics.

### Changed

- **Every C# number is 64-bit.** A GDScript `int` reaches C# as `long` and a `float` as `double`: model
  properties, results (`FlockResult<long>` from `GetUnreadCountAsync`, `MarkAllReadAsync`,
  `CancelAllScheduledAsync`, `FlushPendingWritesAsync`), the `UnreadCountChanged` event, constants, `FlockConfig`
  settings, parameters, and `FlockError.Status`. Before, C# got 32-bit `int` and `float`, so
  `FlockAsset.SizeBytes` wrapped past 2 GB and a `float` rounded past seven digits. Passing arguments is
  unchanged. What stops compiling: reading one of these into an `int` or `float` (cast it, or use `long` or
  `double`), a variable declared `FlockResult<int>`, and an `UnreadCountChanged` handler taking an `int`.
- **GDScript `static func` helpers are C# `static` members**, called on the class with no instance:
  `FlockAuthProvider.ThisDeviceId` and `DeviceType` (were `FlockClient.Auth.ThisDeviceId`),
  `FlockDeviceToken.PlatformOfThisDevice` and `IsApnsToken`, `FlockStructuredData.BaseType` and `IsNullable`.
  The instance spellings are gone, so `FlockClient.Auth.ThisDeviceId` no longer compiles. Before, a caller had
  to hold a device token to ask which platform the device is.

### Fixed

- **The facade generator's `--strict` now fails on a parameter default that names a class C# does not have.**
  It printed the problem and passed. A default on a class C# does name (`FlockLeaderboardWindow.LIVE`) stays
  allowed. `--strict` also fails when a generated line still carries a 32-bit `int` or `float`, and
  `Tooling/test_generate_facade.py` breaks each gate once in CI to prove it refuses.

## [0.21.0] - 2026-11-24

The analytics queue keeps what the server would take.

### Changed

- **`Flock.analytics.flush()` completes with a `FlockFlushResult`** instead of a number: `sent` (the entries the
  server took), `refused` (the entries dropped because the server refused them for good, or after 50 answered
  failures), `first_refusal` (why the first went, with the server's error code) and `nothing_lost()`. C#'s
  `FlushAsync` returns `FlockResult<FlockFlushResult>`. Before, a flush that dropped entries reported only what it
  sent, as if nothing was lost. A `flush()` asked while another is running completes with that one's result; it
  completed at once with nothing before.
- **`track_event()` refuses an event name over 200 characters or a category over 100** (`MAX_EVENT_NAME_LENGTH`,
  `MAX_EVENT_CATEGORY_LENGTH`): it returns `false` and logs a warning naming the limits. The server cannot store
  such an event and answered 500 for the whole batch it was in, which was then sent again until its sends ran out.

### Fixed

- **A batch the server refuses for what it holds (400, 409, 413, 422) is sent again one entry at a time**, and
  only an entry refused alone is dropped. Before, one malformed entry cost every entry sent with it. An entry
  erased meanwhile (`clear_local_data()`) is not sent.
- **A refusal of the request rather than its entries keeps the queue**: the game's version or key refused
  (`game_version.*`, `game.*`) or an address the server does not have (a 404 with no code of its own). Before,
  each such refusal dropped the batch, so the first drain after a setup mistake emptied the queue.
- **One player's events are never sent with another's.** The server refuses a whole batch for one event whose
  player it cannot find, so a deleted player's events cost every other player's queued beside them.
- **A server outage no longer empties the queue in minutes.** The interval flush waits twice as long after each
  failure the server answers (a 5xx, a 408, a 429), up to 15 minutes, and goes back to the interval after any
  delivery or once the queue is empty. Before, it sent every 10 seconds, and each failure counted toward an
  entry's 50 sends, so about eight minutes of outage dropped everything queued; now it takes about eleven hours.
- **A 401, a 403 with no code of its own and a success that cannot be read** (a captive portal's page) no
  longer count toward an entry's 50 sends or lengthen the wait: none of them says the server is failing.
- **Nothing queued is sent while consent is withdrawn.** Withdrawing still erases nothing; the entries are
  sent once consent is given again, or erased by `clear_local_data()`.
- **Entries waiting for a player no longer hold back the ones queued behind them.**
- **Off Windows, a game that calls `Flock.initialize()` before the `Flock` node is in the scene tree** (from another
  autoload's `_init()`, say) now keeps its launch folder alive: the refresh timer starts once the node enters the tree.
  Before, it never started, and after two minutes another copy of the game could take the running launch's folder over.

## [0.20.2] - 2026-11-17

### Changed

- **The main player signing in as a player a local player holds now ends that local player.** The main sign-in goes
  through; the local player is ended (not signed out on the server, whose one sign-in for that player is now the main
  player's), and every later call through them says so, with a fix naming `Flock.auth`. Before, both were let in, the
  local player's renewal then failed, and the two could overwrite each other's offline writes.

## [0.20.1] - 2026-11-17

### Fixed

- **A local player removed while signing in as a player already signed in here no longer leaves that sign-in on a
  dead token.** The server had already replaced the player's sign-in, so the sign-in already here is now handed the new
  tokens even when the answer lands after the local player was removed.
- **A renewal on its way while a sign-in is handed new tokens no longer reports the sign-in as ended.** Taking over the
  tokens is not a new sign-in, and a renewal answered afterwards no longer overwrites the newer tokens.
- **`Flock.initialize()` during a local player's removal** ends that player with the re-initialize cause, rather than
  later with the removal's.

## [0.20.0] - 2026-11-17

Several players can be signed in at once on one machine, for couch and booth games.

### Added

- **Local players.** `Flock.add_local_player()` returns a `FlockLocalPlayer` with its own `auth`, `player`,
  `commands` and `leaderboard`, the same four surfaces `Flock` offers under those names, over a sign-in and a connection of the player's
  own. Players sign in and play at the same time without one changing who another's calls act for, and the player
  signed in through `Flock.auth` is not affected. A local player's sign-in is kept in memory only, and their
  sign-ins and sign-outs are raised on `FlockLocalPlayer.events`, not on `Flock.events`, so analytics stays with
  the main player. `Flock.remove_local_player()` signs a player out and ends them: every later call through them
  fails with `flock.not_signed_in` and says to add a new one (a board's configuration already read is still
  answered from memory). `Flock.initialize()` ends every
  local player. In C#: `FlockClient.AddLocalPlayer()` and `FlockClient.RemoveLocalPlayerAsync()`.

- **Why it matters for games that sign players in turn.** With one signed-in player, a game signing two players
  one after the other could have the first player's "my data" read sent after the second player had signed in, so
  the first player's score was read from and written to the second player's row. Signing each player in as a local
  player avoids it.
- **One sign-in per player on a machine.** A local player signing in as a player already signed in here, as the
  main player or as another local player, is refused with `flock.player_already_signed_in` and its fix. The
  sign-in already here keeps working: the server keeps one sign-in per player, so the SDK hands it the new
  tokens the refused attempt was given.

### Fixed

- **Code samples that did not compile.** Every documentation sample of the form
  `var result := await Flock....completed` failed with "Cannot infer the type", because an awaited signal has no
  static type. They now read `var result: FlockResult = await ...`, in the README, `docs/` and the doc comments.

## [0.19.0] - 2026-11-16

Two copies of one game on one machine no longer damage each other's analytics or files.

### Fixed

- **A second copy of the game no longer reports the first, still running, as crashed.** Two copies running at
  once — two windows side by side, the editor's Play beside an exported build — shared one termination marker and
  one spool. The second copy read the first's live session as a crash, reported it and closed it on the server,
  and the two wrote over each other's spool, so one copy's unsent events were lost. Each launch now keeps its
  spool and marker in a folder of its own, `_state/analytics/<game key>/launches/<UTC time>-<8 hex>/`, and a
  launch takes another's folder over only once that launch has ended: its lost session is reported once, and its
  unsent events join the new launch's spool. On Windows a launch counts as running while its process lives. On
  other desktop systems it writes a heartbeat every 30 seconds and counts as ended after two minutes without one;
  a launch that quit normally is taken over at once. On Android and iOS, where only one copy can run, every other
  launch has ended and is taken over at once. What 0.18.0 and earlier kept is taken over by the first launch after
  the update.
- **Two copies writing the same file no longer share a temporary file.** Every save went through a temporary file
  named after its destination (`session.dat.tmp`), so two copies saving at once could rename each other's
  half-written bytes into place or delete them mid-write. The session file, snapshots, the asset cache and its
  index, and asset downloads now write to `<destination>.<32 hex>.tmp` (`.part` for downloads), a file of their
  own. Temporary files a crash left behind are deleted once they are over a minute old; signing out deletes the
  session's temporary files whatever their age.
- **A session ended by calling `initialize()` again is now delivered.** The shutdown before a re-initialize leaves
  the session's end on disk for a later launch to send; the new session then wrote over it, and the session stayed
  open on the server. The launch the re-initialize starts now delivers it, as a clean end.

## [0.18.0] - 2026-11-15

A correctness release for signing in, signing out and renewing tokens. Several of these could hand one player's
tokens to another, or sign a player out who had done nothing wrong.

### Fixed

- **A token renewal answered after the player it was sent for has gone is discarded.** A renewal is sent for one
  signed-in player, and its answer can arrive after that player has signed out, been replaced by another player, or
  been replaced by a restored session. Until now the answer was applied whatever had happened in between: a
  successful one signed the earlier player back in over whoever was signed in by then — in memory, on the transport
  and in the saved session on disk — and a refused one signed the player who was there out and raised
  `Flock.events.auth_expired` at them, for a token that was never theirs. A renewal now remembers the sign-in it was
  sent for, and an answer that outlives it takes no tokens, clears nothing and raises nothing. The caller is told
  `FlockError.NOT_SIGNED_IN`, with a fix that says nothing needs doing — a call that was being retried after a
  rejection instead reports the rejection it actually got.
- **A call rejected after another player signed in is no longer sent again as that player.** When the server
  rejects a call's token, the SDK renews and sends the call once more. If a different player had signed in while the
  call was in flight, that second send went out as them — reading or writing their data under a call the game made
  for somebody else, on every route that identifies the player by their token alone. Such a call is no longer sent
  again; its caller is told what its own call was answered.
- **A 401 about the game's own API key no longer signs every player out and deletes their saved sign-in.** The
  server checks the API key before it reaches the renewal handler, and answers 401 for a missing or wrong one with
  the player's token never looked at. That 401 was read as the player's refresh token being dead: a build shipped
  with a stale key, or a key rotated while players were in the game, signed out everyone on the device and erased
  the sign-in saved on disk — and putting the key back could not bring them back, because the file was gone. Which
  answers retire a refresh token is now decided by the code the server sent, not by the status, and a call refused
  for the API key is no longer followed by a renewal that cannot help.
- **One refresh token is never spent twice, even across `initialize()`.** Calling `initialize()` again builds a new
  session over the same saved file, so it read the pair the previous one was at that moment renewing and sent the
  same refresh token a second time. The server rotates both tokens on the first answer and refuses the second, and
  that refusal ended a sign-in nothing was wrong with — after the SDK had already written a working pair to disk,
  which the refusal then deleted. A renewal whose token is already on its way now waits for that answer and carries
  on with the pair it saved. And a refusal never throws away a saved sign-in that has moved on: if the save holds a
  pair newer than the one refused, the player carries on with it instead of being signed out.
- **A renewal that was never answered says so.** Once the player it was sent for had signed out, every outcome was
  reported as `flock.not_signed_in` with a fix saying nothing needs doing — including a timeout, a 500 and a request
  that never left the device. The real failure is reported now, so an outage during a sign-out is visible instead of
  looking like the ordinary race.
- **A renewal answering for a different player than it was sent for is refused.** Nothing checked, so a crossed or
  cached answer would have changed who the SDK thought was signed in, with no sign-in raised, and written that
  player's pair into the first player's saved sign-in.
- **Only the server refusing a renewal ends a sign-in.** Any answer at all used to retire the tokens and raise
  `Flock.events.auth_expired`: a 500, 502 or 503 from a server restarting or a gateway, a 429 rate limit, a 404, or
  a captive portal answering a sign-in page with a 200. A backend deploy could therefore sign out every player whose
  access token had lapsed, throwing away refresh tokens that were still good. Now only a 401 or a 403 — the answers
  that mean the token will never work again — end the sign-in. Everything else keeps it, and the call can be made
  again.
- **A token renewal is sent once and never retried.** The server replaces both tokens as it answers, so a second
  attempt after a lost reply carried a refresh token that was already dead, was refused, and ended a sign-in that
  nothing was wrong with.
- **Restoring the saved sign-in a session is already on no longer sends the same refresh token twice.** Calling
  `try_restore_session()` while a renewal was on its way made the next caller open a second exchange with the same
  refresh token. The server answers one of the two and refuses the other, and that refusal signed the player out and
  deleted their saved sign-in. Restoring the pair a session already holds is now understood to be the same sign-in;
  restoring anybody else's is still a sign-in of its own.
- **A session the SDK replaces is told its sign-in is over.** Calling `initialize()` again, or swapping the token
  store, builds a new session over the same transport and the same saved sign-in. A renewal still on its way for the
  session being dropped used to answer into those: it put the previous player's token back on the transport and
  their pair back on disk while the SDK reported nobody signed in, and a refused one signed out whatever the new
  initialization had done.
- **A renewal discarded after its sign-in ended saves the pair that works, where the dead one is still saved.**
  The server replaces both tokens as it answers, so the pair that was sent stops working. Where the saved sign-in
  still holds exactly that pair — a session replaced by a new initialization, say — the next launch would restore
  it, be refused, and ask the player to sign in again. The live pair is written there instead. A saved sign-in that
  was cleared or taken over by another player is left exactly as it is.
- **A call made through a provider kept from before `initialize()` now says which client it belongs to.**
  Calling `initialize()` again builds the SDK over, which ends the sign-in the previous one held. A game holding
  `Flock.notifications`, `Flock.player` or any other provider in a variable across that call was told its call
  "needs a signed-in player. Sign in first." — the one piece of advice that cannot help, because the player is
  signed in on the client that replaced it, and signing in again leaves the kept provider refusing exactly as
  before. The refusal now names the re-initialization, says to read the provider off `Flock` again, and says the
  saved sign-in was left alone so `Flock.auth.try_restore_session()` picks the player straight back up. The same
  answer now comes back from a renewal, a sign-out and a restore made through a kept provider, which each used to
  mislead in their own way: the renewal said "sign in before refreshing", the sign-out reported the player signed
  out while they were still signed in on the current client, and the restore answered "nothing was saved" — while
  actually putting the earlier environment's token on the transport the current client is using, so every later
  call went out as the earlier player.
- **Cancelling a renewal you asked for no longer cancels everyone else's.** `Flock.auth.refresh_token()` hands back
  a handle a game may cancel. That handle used to be the exchange itself, so cancelling it completed the renewal
  every other caller was waiting on, and a recovery from a rejected call happening at the same time read its renewal
  as cancelled and gave up. Every caller now gets a handle of its own.

### Changed

- **`FlockSession.generation()` is gone.** The session keeps two counters now — one for every token change, one for
  the sign-in — and both are read through methods marked for the SDK's own use rather than exposed on the class.
  Nothing in the documented API returned or took the old value; a game that reached through `Flock.session()` for it
  is the only thing affected.

## [0.17.2] - 2026-10-18

### Fixed

- **The analytics spool is kept per game.** Every game a project ever ran shared one spool, one crash marker and one
  session counter, so a project whose `api_url` or `api_key` changed sent the previous game's unsent events and log
  entries, and its lost session, to the new game's backend, which refused them (`analytics.player_not_found`) and they
  were dropped. Each game's state is now kept at `_state/analytics/<game key>` and only ever sent to the game it was
  recorded for. The game key is the first 16 hex characters of the SHA-256 of the API URL (trimmed, without trailing
  slashes, lowercased) and the API key (trimmed), `FlockConfig.game_key()`; the key itself never reaches the disk.
- **Consent stays one decision for the whole install**, whichever game runs: it is the player's privacy decision on
  this device, so a backend change cannot opt a player back in.
- **What an earlier build left is taken over once** by the first game that starts after the update (nearly every
  project only ever had one game): moved into that game's place only where the game has none of its own yet, and
  removed from the old place either way, so a second game never receives it.
- `clear_local_data()` erases the spool and crash marker of every game on the install, not only the running game's.
- The analytics docs no longer say withdrawing consent clears what was spooled: it stops collection, and erasing is
  `clear_local_data()`.

## [0.17.1] - 2026-10-15

Every failure says what is wrong and how to fix it.

### Changed

- **`FlockError.hint()` is never empty**: the code's advice, or the advice for its kind of failure when the code has
  none (`FlockErrorHints.for_failure`): an answer without a Flock code (a proxy, a captive portal, an `api_url` pointing
  elsewhere), a code newer than this SDK (named in the fix), a server failure, a failure the SDK found itself.
  `describe()` always ends with its `Fix:` line.
- **A failed download of an asset's file** names the storage that serves it and storage's own fix (a missing file is
  uploaded again, an expired link read again), rather than calling storage's answer a wrong `api_url`. A failure can
  carry a fix from where it was made (`FlockError.with_fix()`), which `hint()` prefers.
- **A status without a reason reads as what it means** (`The server found nothing at this address`) instead of
  `HTTP 404`; a bare 403 is a refusal.
- The hint for an unreadable answer (`flock.invalid_response`) names the captive portal or wrong `api_url` that sends
  one, rather than calling it an SDK bug. `request.not_found` names both its causes: no route at that address (a bare
  `Not Found`, as when `api_url` ends in `/v1`), or a record the route did not find.

### Added

- Hints for the shop's codes, which had none: a purchase given the wrong id (`shop.item_not_found`,
  `shop_item.shop_item_not_found`) says it takes `FlockShopItem.id`, read from the shop, not the item's name or the
  shop's id; the wallet codes say a wallet is made when the player registers, from the game version's currency
  template. Also `game_command.currency_not_found`, `request.method_not_allowed`, `request.unauthorized`,
  `request.forbidden`, `request.payload_too_large`, `request.rate_limited`, `request.failed`, and the SDK's own
  `flock.invalid_argument` and `flock.cancelled`.

## [0.17.0] - 2026-09-13

### Added

- **Notification templates, scheduling and push tokens on `Flock.notifications`.**
  `get_templates()`, `get_template_by_name()`, `schedule_in()`, `schedule_at()`, `get_scheduled()`,
  `cancel_scheduled()`, `cancel_all_scheduled()`, `register_device_token()` and
  `unregister_device_token()`, with `FlockNotificationTemplate`, `FlockScheduledNotification`,
  `FlockScheduledNotificationPage` and `FlockDeviceToken`. Reachable from C#.
- **Schedules live on the server and nothing about them is cached**, so a reinstall or a second
  device sees the same reminders. A schedule is resolved by template name before anything is sent, is
  never re-sent after an ambiguous failure, and is never queued offline.
- **Signing out unregisters the push tokens the SDK registered for that player**, before the session
  is revoked, so the next player on a shared device is not sent the last one's pushes. The tokens are
  remembered in the offline cache's state, so this survives a restart and a build shipping a new game
  version; a token another player has since registered is never retired by the first player's
  sign-out. Sign-out waits for every registration still in flight, refuses a new one while it runs, and
  remembers tokens per backend and API key, so switching environment never sends one environment's
  tokens to another.
- **An iOS token that is not hex is refused locally**, and so is a token carrying any whitespace. An
  FCM token filed under iOS, or a token with a stray newline, is accepted by the server and then never
  delivers, with nothing to show why.
- **Variables JSON cannot carry are refused locally** — an object, a vector, a number that is not
  finite — rather than reaching the template as text nobody asked for.
- **Templates read while offline are served from the snapshot but never kept**, so the first read after
  reconnecting asks the server.
- **`cancel_all_scheduled()`** works from the server's own list, reads again while the server reports
  more, skips a schedule no longer pending, and stops if the player changes part-way.
- Hints for `notification_template.not_found`, `request.conflict` and `flock.rate_limited`.
- The C# facade maps `PackedStringArray` to `string[]`.

### Changed

- **Scheduling a notification is no longer retried by the transport** — a re-send after a lost reply
  would be a second reminder the game could never cancel.
- **A second `Flock.auth.sign_out()` while one is under way joins it** instead of revoking twice and
  raising `logged_out` twice. A session that expires part-way through a sign-out still raises
  `logged_out`, since the player did ask to sign out.
- The integral-float normalization shared by player-data writes and analytics now lives once, in
  `FlockProviderBase`. Behaviour is unchanged.

## [0.16.0] - 2026-09-12

### Added

- **`Flock.notifications` — the player's notification inbox.** `get_inbox()`, `get_unread_count()`,
  `get_summary()`, `mark_read()` and `mark_all_read()`, with `FlockNotification`,
  `FlockNotificationPage` and `FlockNotificationSummary`. All five need a signed-in player and refuse
  locally without one. Reachable from C# as `FlockClient.Notifications`.
- **`unread_count_changed` and `notification_received` now fire.** Both ride the reads the game
  makes — nothing polls, because the routes are metered. The count is edge-triggered per player; a
  notification is announced once, oldest first, and a player's first read is silent so waiting mail
  does not arrive as a burst. `notification_received` is typed as `FlockNotification` in C#.
- **`FlockNotificationWatermark`** — how far a player's inbox has been announced, kept as state that
  survives a cache clear, a sign-out and a build shipping a new game version (with the offline cache
  on). Internal: it is not part of the C# facade.
- **Typed `data` reads** on `FlockNotification`: `get_data_int()`, `get_data_float()`,
  `get_data_string()`, `get_data_bool()` and `has_data()`. A whole JSON number reads as an int; a
  genuine fraction is never truncated into one.
- **A hint for `request.not_found`**, which is what an unknown notification id answers.
- `docs/notifications.md`.

### Fixed

- **`Flock.set_token_store()` after `initialize()` left every provider but `auth` on the old
  session**, so a read on any of them refused a player `auth` had just signed in, as
  `flock.not_signed_in`. Every provider now moves to the new session, and the transport stops carrying
  the previous session's token.
- **`Flock.leaderboard.get_my_rank()` and `get_around_me()` could answer one player's call with
  another player's placement.** Both share one request between identical calls made while it is in
  flight, and the key they shared left out the player — so a call made straight after a player switch
  joined the previous player's request and completed with their rank. Requests in flight are now shared
  per player in every provider, rather than each provider remembering to add the player to its keys.
- **A request sent before re-initializing could take the new configuration offline.** Re-initializing
  keeps the transport, and a request still on its way — a spooled analytics drain, a retry — carried the
  previous address. Its failures armed the offline latch for the new configuration, so reads were served
  from cache without being attempted, and its retries kept probing the old address. An exchange now
  speaks only for the configuration it was sent under, and a retry is never sent to an address the SDK
  has moved away from.
- **A read settling after `clear_cache()` released the request that replaced it**, so the next identical
  call sent a second request instead of sharing the one already on its way.
- **A count or summary already on its way when `mark_read()` or `mark_all_read()` landed was raised and
  cached anyway**, repainting a badge the player had just cleared. Its caller still gets the answer, but
  it predates the write, so it is neither raised nor cached, and a call made after the write starts a
  fresh read.
- **A burst of notifications larger than one read lost the rows past the page.** The watermark moved to
  the newest row of any read, so notifications between the old cutoff and the page's oldest row were
  never announced. The cutoff now moves only on a read that reaches back to it; the rows a shorter read
  announces are remembered, and the rest arrive when a read reaches them.
- **An unread count missing from the server's answer was reported as 0**, clearing the badge.
  `get_unread_count()` and `get_summary()` now fail with `flock.invalid_response`, and
  `mark_all_read()` still clears the badge but reports its missing count the same way.
- **Five working signals were reported as inert.** `session_started`, `session_ended`,
  `session_paused`, `session_resumed` and `consent_changed` have fired since 0.13.0, but stayed listed
  in `FlockEvents.PENDING_EMITTERS`, so `check_inert_subscribers()` warned any game connecting to them
  that nothing would ever emit them. Every declared signal now has an emitter and the map is empty.

### Changed

- **C#: reward and item lists are typed.** `FlockShop.ShopItems`, `FlockShopItem.Rewards`,
  `FlockPlayerInventory.Rewards`, `FlockPurchaseResult.Granted` and `FlockConsumeResult.Granted` were an
  untyped `Godot.Collections.Array`, so C# could count what a purchase granted but not read any of it.
  They are now `FlockShopItem[]` and `FlockShopItemReward[]`. **Breaking for C# code that read them as
  a Godot array.** In GDScript they are now typed arrays, so appending anything else to one is an error.
- **C#: `FlockPendingCommand` and `FlockSpooledEvent` are no longer generated.** Both are internal queue
  entries that were published as C# types nothing could ever hand out. `PendingWriteCount` and
  `SpooledCount` remain the way to read the queues.

### Notes

- **Only a read that can see the newest notifications may start the watermark.** Starting it from an
  unread-only page, a later page or an empty summary would leave no cutoff, and the next full read
  would announce the player's entire history.
- **Novelty is decided to the microsecond, and by id at a tie.** The engine's own timestamp parser
  drops fractional seconds, so a second notification in the same second would otherwise be missed,
  and a campaign stamps every row it writes with one time.
- `page` and `limit` below 1 are refused locally: the server answers `page=0` with a 500, and
  `limit=0` with an empty page that reads exactly like an empty inbox.
- Reads are cached per player and served only while the server is unreachable. Marking read is never
  cached or queued — a read receipt replayed later would mark mail the player never saw.
- A count answered from the offline cache is returned but not raised through
  `unread_count_changed`: it is an old answer, and raising it would repaint a badge with mail that may
  no longer exist.
- Marking read drops the cached count and summaries it has made wrong; `mark_all_read()` also caches a
  count of `0`. Signing out or an expired session drops the departing player's cached inbox,
  including a read that lands afterwards.
- A first read that comes back full, with every row stamped at the same instant, does not start the
  watermark: more rows at that instant may lie past the page.
- Scheduling, the template catalog and push device-token registration are not part of this release.

## [0.15.0] - 2026-09-12

### Added

- **`session_end` — a new automatic event, recorded on every path that ends a session.** The session
  route accepts four fields (duration, screens viewed, bounce, end time), so the reason a session
  ended, the pause count, the frame-rate range and which session it was for that player had nowhere
  to travel: all of it was accounted for during play and discarded. It now reaches the dashboard.
  Fires on a manual end, on sign-out, on a timeout rotation and on quit.
- **`app_termination` — the crash classification is now reported rather than printed.** The SDK
  already worked out whether the previous run died in the foreground (`abnormal`), was reclaimed by
  the OS while backgrounded (`background_kill`), or quit cleanly with an undelivered end (`clean`) —
  and wrote the answer to the console. The session PATCH that followed was identical in all three
  cases, so a game had no crash rate anywhere.
- **Event categories on everything the SDK fires by itself** — `system`, `session` and `navigation`,
  so a game can filter out events it never asked for as a group.
- **`FlockAnalyticsSession.end_event_properties()`**, the pure builder behind the new event, and five
  new constants on `FlockAnalyticsProvider` (`EVENT_SESSION_END`, `EVENT_APP_TERMINATION`,
  `CATEGORY_SYSTEM`, `CATEGORY_SESSION`, `CATEGORY_NAVIGATION`), all reachable from C#.

### Changed

- **`docs/analytics.md` documents what the SDK records by itself**: the four automatic events, what
  each carries, which setting turns it off, the signals to subscribe to, and what the SDK cannot know
  and you must call. The session timeout now says what it actually measures — backgrounded time,
  checked on return, not idle time during play — and what a value of `0` costs.

### Notes

- `screen_names` is deliberately **not** on the new event: every screen is already its own
  `screen_view` event, so repeating the list would send the same data twice, the second time as a
  hundred-element array.
- The frame-rate keys are **absent** rather than zero when nothing was sampled. A reported `0` fps and
  a session that never sampled are different facts.
- `last_alive_at` is derived from the start time plus the duration the crash marker last recorded,
  and is documented as the approximation it is.

## [0.14.0] - 2026-09-11

### Added

- **`docs/analytics.md` and `docs/diagnostics.md` — the two surfaces on `Flock.analytics`, documented
  apart.** `Flock.analytics` carries two families that answer different questions, travel over
  different routes and are read on different dashboards: analytics (`/v1/analytics/*` — sessions,
  screens, gameplay events, transactions) on **Dashboards → Game Metrics**, and log events
  (`/v1/log_event` — debug, logic errors, exceptions) on **Diagnostics → Events** and
  **Diagnostics → Errors**. They had no documentation page at all, and nothing in the SDK said they
  were different things. Recording a level-complete as a debug entry puts a game's telemetry in the
  engineering diagnostics stream, where nobody building a retention chart will find it.
- **A surface label on every recording method's documentation.** Each of the eight naming which
  family it belongs to and which dashboard the entry lands on, carried through to the C# XML docs.
  The class documentation states the split before any method is reached.

### Changed

- **`FlockAnalyticsProvider`'s class documentation leads with the two surfaces** rather than
  describing one blended one. No API change: the methods, their names and their behaviour are
  unchanged, and both families continue to share the collection gate, the spool and the flush
  schedule.

### Notes

- The classification is enforced by a source scan in the analytics suite rather than by convention.
  Every public `log_*` method must carry the log_event label, so a category added later fails the
  suite until it is classified, and non-recording methods are asserted to carry no label at all — a
  scan that matched everything would classify nothing.
- The comparison table that opens both documentation pages is pinned the same way. It is duplicated
  on purpose — a reader arriving at either page needs the whole split — and the suite asserts the
  shared rows stay identical, that analytics stays the first column on both (which is what makes the
  rows comparable at all), and that the dashboard destinations still match the ones named in the
  provider's own documentation.

## [0.13.0] - 2026-09-09

### Added

- **Analytics — `Flock.analytics`.** Sessions, events, transactions and crash reports, over all
  seven `/v1` analytics and log_event routes.

  - **Recording is local; sending is separate.** `track_event()`, `record_screen()` and the three
    log calls write to an on-disk spool and return immediately — safe on a hot path, safe while the
    server is unreachable, and safe before anyone has signed in. Draining happens on an interval, on
    reconnect, on authentication and at session end.
  - **Sessions.** `start_session()` / `end_session()`, with duration that does not accrue while the
    game is backgrounded, screen counts, pause counts, frame-rate min/max/mean, and bounce
    classification. A session number persists across launches.
  - **A session interrupted by a crash is still reported.** A marker on disk records the live
    session; a launch that finds one knows the previous process never reached its quit path, and
    reports that session before starting a new one.
  - **Transactions** answer a server-issued `transaction_id`, so a purchase has something to
    reconcile a receipt against.
  - **Consent.** `grant_consent()` / `withdraw_consent()` / `is_collecting()`. With
    `analytics_require_explicit_consent` on, nothing is collected — including to disk — until the
    player agrees. Withdrawing deletes what was already spooled, under either policy.
  - **`FlockAnalyticsAck`**, **`FlockSpooledEvent`**, and the pure `FlockAnalyticsSession`.
  - All 14 `analytics_*` settings in `FlockConfig` are now consumed; the five analytics signals on
    `Flock.events` (`session_started`, `session_ended`, `session_paused`, `session_resumed`,
    `consent_changed`) are raised.

- **`FlockError.is_permanently_refused()`** — whether the server authoritatively refused a request,
  as opposed to whether another attempt is worth making. The offline write queue and the analytics
  spool both need that verdict, and a second copy of the reasoning would drift.

### Changed

- **A shop purchase now reports itself to analytics** — `Started` before the transaction, `Purchased`
  after it, `Failed` on the error path. Each is fire-and-forget and individually guarded, so
  analytics being unavailable, refused or switched off can never make a purchase fail. The item is
  read first for its price and currency, which is what those records carry.
  `FlockAnalyticsProvider.TRANSACTION_PURCHASE` and `STATUS_STARTED`/`_PURCHASED`/`_FAILED` name the
  values, so one kind of transaction always arrives under one name and a dashboard does not show it
  twice.

- **Signing out now ends the analytics session**, so a session cannot outlive the player it belongs
  to and attribute the next player's play to them.
- **A session end carries why it ended** — manual, logout, timeout, quit or restarted.
- **An app killed by the OS while backgrounded is reported as `background_kill`, not a crash.**
  Reclaiming a backgrounded process is routine on mobile, and counting it as a fault inflates a
  crash rate with events nobody can act on.
- **Withdrawing consent stops collection but no longer deletes what was already collected.** Those
  are two different requests; `clear_local_data()` is the erasure.
- **Recording a transaction is no longer gated on analytics consent.** A transaction record is part
  of the commercial record of a purchase rather than behavioural telemetry. The master switch
  (`analytics_enabled`) still applies.
- **`record_transaction()` gained `status`, `payment_provider`, `external_transaction_id` and
  `currency_id`**, and refuses a negative amount.
- **`log_exception()` accepts a caller-supplied stack trace**, and both log methods now take
  `error_data` and `extra_data` separately rather than folding them into one.

- **The six analytics and log_event routes now read their response body.** The spec declares no 200
  schema for them; the server answers `{"ok": true, …}` on every one, and
  `/v1/analytics/transactions` adds a `transaction_id` a game cannot derive. An absent body is still
  a plain success, so the spec's position stays true. No route uses the EMPTY shape any more.

### Fixed

- **A crash marker left armed by re-initializing** made the next launch report a crash that never
  happened. `initialize()` now ends a live session before replacing the provider.
- **A marker written by the running process** could be read back as a crash by a second provider over
  the same files.
- **A session end that failed to send was lost entirely.** The crash marker was cleared before the
  request rather than after it, so a transient failure left the session recorded nowhere. It is now
  kept until the server has taken it, and delivered on the next launch if it never was.
- **Nothing was flushed when the game was backgrounded**, so a mobile app killed while in the
  background lost everything recorded since the last interval tick.


## [0.12.0] - 2026-09-08

### Added

- **A setup window, under `Project > Tools > Flock`.** One submenu holding every edit-time action —
  open the window, resolve the game version, test the connection, open the guide. Three tabs inside:

  - **Setup** — the first-run checklist and the buttons that satisfy it: create the config, resolve
    the game version, test the connection.
  - **Configuration** — the settings a project must get right: Connection, HTTP, Initialization.
  - **Advanced** — offline cache, assets, analytics, codegen, editor and diagnostics.

- **The game your API key opens is resolved and checked.** Type your game's name into **Game** and
  press **Resolve version** — one action settles both names: the **Game id** row fills in, then the
  version is looked up. The game is read first, and a disagreement stops there, because a version id
  resolved out of a game you did not name is what the check exists to prevent.

  There is no by-name game lookup on this API, because the key already identifies exactly one game.
  So the name is not a search: it is a **claim, and the resolve checks it**. Type nothing and it is
  filled in from the server; type the game the key opens and the id is saved; type a different one
  and neither field is written, because **an API key from the wrong game is otherwise completely
  silent** — every call succeeds, against the wrong project, and neither the key nor the version id
  tells you which game it belongs to.

- **Test connection reads that same game**, which needs only the API URL and key. It therefore tests
  exactly what it claims to and works before you know a version name; the proof is the server naming
  your game rather than a status code, and a refused key reports the server's own words instead of
  "HTTP 401".

- **Every `FlockConfig` setting is editable in the window**, grouped exactly as the resource declares
  them, so you no longer have to find the `.tres` in the filesystem dock to change a timeout. The
  fields are **generated from the resource**, so a setting added to the SDK appears without anyone
  having to remember it — and cannot silently go missing. Edits save as you make them.

  The two **resolved** values are the exception. `game_version_id` is shown but not typeable, and
  `game_id` is not offered at all — it is simply the answer to the game name. An id edited by hand
  no longer matches the name beside it, and nothing can report that: a config cannot see the
  dashboard.

- **The Setup tab's credentials are the Connection settings, not copies of them.** They commit as you
  leave each field — there is no Save button anywhere in the window — and a change on either tab
  appears on the other immediately. Previously they only reached the resource when a button happened
  to be pressed, so typing a key and switching tab left the Connection row looking empty: two views
  of one setting, disagreeing, with nothing to say which one the SDK would use.

- **The game version is resolved for you.** `game_version_id` is required and is a ULID nobody can
  type from memory — previously you read it off the dashboard and pasted it in. Now you type the
  version *name*, press **Resolve version**, and the id is looked up and written into your config.

  The lookup happens in the editor and the answer is baked into the resource. **Starting the game
  still contacts no server** — that has always been true and stays true.

- **A checklist that says what is missing and what to do about it.** Six rows, each either done, a
  hard blocker, advisory, or waiting on you:

  | Row | Blocks the SDK? |
  |---|---|
  | Flock autoload registered | yes — every `Flock.` call would be null |
  | Config resource | yes |
  | API URL and key | yes |
  | Game version | yes — `initialize()` refuses without it |
  | Connection | no — untested is an unknown, not a failure |
  | Initialization | no — calling `initialize()` yourself is fine |

  An unresolved version no longer also reports your API key as wrong. The two fail validation
  together but are fixed in completely different ways, and sending you to check a key that was fine
  wastes the time this panel exists to save.

- **A warning before running with an incomplete setup.** Pressing Play with no resolved version used
  to start a game whose SDK refused to initialize, and several routes answer a misleading "not
  found" rather than saying what is missing — so the debugging went to the wrong question. The
  editor now says so first, with the panel one click away.

  It blocks only where the SDK provably cannot start, warns where it can, and does neither when you
  turn it off. Untick **Warn me before running with an incomplete setup** in the panel; the setting
  is per project, so a team shares the decision.

### Changed

- **The `game_version_id` error now names the window that fixes it** rather than telling you to go
  to the dashboard.

- **`FlockConfig` is a `@tool` script.** The editor has to be able to read a resource it is showing,
  and a resource whose script is not tool-mode reaches the editor as a *placeholder* — its
  properties readable, its methods not callable at all. Without this the setup window could not
  validate your config.

## [0.11.0] - 2026-09-08

### Added

- **Assets — `Flock.assets`.** The game's uploaded files: list the library, read one record, and
  fetch the bytes.

  ```gdscript
  var listing := await Flock.assets.get_all().completed
  for asset in listing.value:
      print(asset.name, " ", asset.size_bytes)

  var icon := await Flock.assets.get_texture(asset_id).completed
  if icon.ok:
      $Sprite2D.texture = icon.value
  ```

  Neither read needs a signed-in player — the API key identifies the game, so a title screen can
  fetch its own artwork before anyone signs in.

- **`get_bytes()`, `get_texture()` and `get_audio_stream()`.** Bytes as a `PackedByteArray`, images
  as an `ImageTexture`, and audio as an `AudioStream`.

  The format is worked out from the file's own leading bytes first, because the server's
  `extension_type` is optional and can be absent — so `jpg`, `png`, `webp`, `bmp`, `mp3`, `ogg` and
  `wav` all decode with no help. `tga`, `dds`, `ktx` and `svg` carry no signature the SDK
  recognises, so those four need the server to have reported an extension.

  Asking for the wrong kind fails with `flock.asset_decode_failed` rather than returning a blank
  texture, and a corrupt image fails rather than decoding to an empty one.

- **`FlockAssetProvider.IMAGE_EXTENSIONS` and `AUDIO_EXTENSIONS`**, so a game can check what is worth
  asking for before it asks. Compare against `FlockAsset.normalized_extension()`.

- **`get_file_path()`**, for handing an asset to something that reads files itself instead of
  pulling the bytes through memory.

- **Downloads stream to disk.** A large asset costs a file handle rather than its own size in RAM,
  and lands directly in the cache so nothing is written twice.

- **A binary cache with a size budget.** Asset bytes are kept on disk under
  `FlockConfig.asset_cache_directory`, capped by `asset_cache_max_size_mb` (100 MB by default, `0`
  for unlimited), and the least recently used entries are evicted at the cap. It is a separate store
  from the offline snapshot cache, which holds JSON and is unbudgeted.

  Entries are keyed by asset id **and** its `updated_at`, so replacing a file in the dashboard makes
  the old bytes unreachable rather than stale — there is no invalidation step to remember.

- **A cached asset is available with no connection.** The cache is consulted before the network, so a
  file downloaded once opens again offline. An asset never downloaded on that device still fails,
  which is the honest answer.

- **An expired download link is handled for you.** Links are signed for about eight minutes, which is
  easily shorter than the gap between listing assets and downloading one. When storage refuses an
  expired link the SDK re-reads the record for a freshly signed URL and retries once.

- **`clear_cache(keep_bytes := false)`**, plus `cached_bytes()`, `cached_count()`,
  `cache_budget_bytes()`, `cache_directory()` and `is_caching()` — enough to build a "clear
  downloaded content" screen. Clearing metadata and clearing the bytes are separable, so refreshing
  the library does not force a re-download.

- **`FlockAsset`**, with `has_extension_type()` and `has_size()` naming the two members the server may
  send as null. A size of `0` and a size that was never reported are different things, and only
  `has_size()` can tell them apart.

- **Two error codes with hints**: `flock.asset_url_expired` and `flock.asset_decode_failed`.

- **The C# facade covers all of it** — `FlockClient.Assets`, with `byte[]`, `ImageTexture` and
  `AudioStream` crossing the language boundary as themselves.

### Changed

- **All six `Assets` settings on `FlockConfig` now do something.** They were declared ahead of this
  feature and documented as inert; `enable_asset_cache`, `asset_cache_directory`,
  `asset_cache_max_size_mb`, `asset_download_timeout_seconds`, `asset_download_retry_count` and
  `asset_max_concurrent_downloads` are all wired and tested.

  `asset_download_timeout_seconds` defaults to `0`, meaning no timeout, so a large asset on a slow
  connection is not cut off by a limit meant for API calls.

- **A page's `items` is now typed.** `FlockStandings`, `FlockPlayerDataPage`, `FlockShopPage` and
  `FlockPlayerInventoryPage` declare `Array[FlockStandingEntry]` and friends rather than a bare
  `Array`, so GDScript type-checks a loop over them and **C# gets `FlockStandingEntry[]` instead of
  an untyped array**. The C# side was effectively unusable before: the row type's constructor is
  internal, so there was no way to get a typed entry out of a page.

### Fixed

- **`UpdatePlayerDataAsync` and `UpdatePlayerDataFieldAsync` reported the wrong C# type.** Both were
  generated as `FlockResult<FlockError>` instead of `FlockResult<FlockCommandResult>`, so a C#
  caller could not reach the row the write produced, or the leaderboard refusals it carried. The
  GDScript side was always correct.

- **README examples called methods that do not exist.** Nine of them, left behind by the 0.8.0
  rename — `sign_in_with_email`, `restore_session`, `check_name_available` and others. Every code
  sample in the documentation is now checked against the real surface.

### Documentation

- **Per-topic guides under `docs/`.** The README keeps installation, configuration, the quick start
  and how calls work; everything else moved to its own guide — authentication, events, game and
  remote config, player data, shop, leaderboards, assets, error handling, working offline, and the
  GDScript/C# layer. The README links to all of them from a Feature guides table.

- **Every feature is documented in both languages**, with paired GDScript and C# examples, plus a
  guide describing how the two share one client and how names map between them.

- **The docs, README, CHANGELOG and licence now ship inside the release archive**, under
  `addons/flock/`, so they are available offline after an install rather than only on the repo
  page. They are nested inside the addon deliberately: the archive unpacks over your project, and a
  top-level `README.md` would overwrite yours.

## [0.10.0] - 2026-09-06

### Fixed

- **Shipping a build with a new game version no longer discards the player's queued offline writes.**
  A write made with no reachable server is kept on disk and replayed when one comes back — but the
  queue was stored under the game version, and the SDK deletes every *other* version's stored data at
  startup. So a player who saved on a plane and then took an app update lost those writes: no error, no
  log, nothing to look at. The queue now lives outside the version-scoped tree, where that cleanup
  cannot reach it.

  **A queue written by an older build is moved for you, once, on the next start** — nothing is lost by
  upgrading.

  A write queued against an older version still routes correctly and still addresses the right row. If
  the row's template changed underneath it in the meantime, the server refuses the replay and the queue
  reports that and drops it — which is a far better outcome than deleting the write unasked.

### Added

- **`FlockSnapshotStore.STATE_SCOPE`**, the reserved place for things that are not re-fetchable. The
  offline cache is scoped by game version and pruned when that version changes, which is right for a
  cached response and wrong for anything the server has never seen. Anything written under this scope
  survives a version change. `FlockCommandProvider.STATE_LEAF` names the queue's own segment.

### Notes

- **Cached answers still behave exactly as before**: a new game version drops the previous one's
  snapshots, so a running build picks up dashboard changes rather than serving stale content.

## [0.9.0] - 2026-09-06

### Added

- **Leaderboards.** `Flock.leaderboard` covers the four read routes: `get_by_name()` for a board's
  configuration, `get_standings()` for a page of it, `get_my_rank()` for where the signed-in player
  stands, and `get_around_me()` for the entries either side of them.

  ```gdscript
  var page := await Flock.leaderboard.get_standings("HighScores").completed
  for entry in page.value.items:
      print(entry.rank, " ", entry.player_id, " ", entry.score)
  ```

  **Boards are addressed by name, and only by name** — this API has no id-addressed read.
- **`FlockLeaderboard`**, a board's configuration: what its scores measure, which end of the scale
  wins, how repeated writes fold into one score, how it buckets over time and whether it ranks
  globally or per country. `is_higher_better()` for labelling and sorting, and `has_known_direction()`
  so a direction added after your build shipped can be told from a genuine "lower is better".
- **`FlockLeaderboard.format_score()`**, which is where the SDK's knowledge of what a score *means*
  lives. Every JSON number arrives as a float, so an integer board's 42 renders as "42" rather than
  "42.0"; a duration board's scores are in seconds, which nothing on the wire says, and render as a
  clock (`1:31.500`). A score that is not there renders as nothing rather than as zero, so an unranked
  player's score can be passed straight in.
- **`FlockStandings`**, a slice of a board for one window: the entries, the window the server
  actually served, and `total` — the board's full size, not the size of the page. `has_more()` and
  `seen()` for paging, `is_paged()` because an around-me read is not a page, and `contains_player()`
  for finding yourself in a list.
- **`FlockStandingEntry`**, one row: rank, player, score, country and when it was set.
  `has_player_name()` and `has_country()` name the two documented-absent cases rather than leaving a
  caller to test for an empty string.
- **`FlockPlayerRank`**, where one player stands. **`is_ranked()` is the only test** — a player with no
  entry is the ordinary state of anyone new, not an error, and neither the rank nor the score can carry
  its own absence (a score of exactly 0 is legitimate on any board, and a negative one is legitimate
  on a lower-is-better board).
- **`FlockLeaderboardWindow`**, which builds the `window` key a read is scoped to: `LIVE` for the
  board's current window, `season()` for a finished season and `period()` for a raw key. Worth using
  rather than typing the key: a window the board has nothing under answers an empty board rather than
  an error, so a typo reads as "nobody has scored yet".
- **A hint for `leaderboard.not_found`**, which also names the failure that does *not* look like this
  one — a wrong window, which answers an empty board instead.

### Notes

- **Only a board's configuration is cached.** It is authored in the dashboard, so it is kept in memory
  for the launch and snapshotted for offline reads, exactly like the shop catalogue. Standings and
  placements are never cached at either layer: they change continuously through other players, so a
  stored copy is not a slightly old version of the truth but a picture of a race that has since moved
  on. **Reading standings while the server is unreachable fails** rather than answering a stale board,
  and `clear_cache()` is for a dashboard edit rather than for signing out — nothing it holds belongs
  to a player.
- **There is no write here.** A score is written by writing the player-data field the board projects
  over, through `Flock.commands`; a board that then turns the update away reports it on that write, as
  a `FlockLeaderboardRefusal`. **That refusal is the only client-visible part of a board's anti-cheat**
  — score bounds, the rolling gain window and shadow-blocks are all decided server-side and no read
  exposes them. It is now verified against a real board with a real gain limit: the write succeeds, the
  refusal names the board and the reason, and a climb larger than the board's whole allowance reports
  `retryable` false with no wait, because waiting could not help.
- **Pages are numbered from 1, and the SDK enforces it.** `page = 0` is refused locally rather than
  sent.
- **The C# bindings cover the new surface**, generated from the GDScript as usual: `Leaderboard` on
  the client, with `GetByNameAsync`, `GetStandingsAsync`, `GetMyRankAsync` and `GetAroundMeAsync`.
  `FlockLeaderboardWindow` is hand-written rather than generated — it is a namespace of static helpers
  with no instance behind it, which the generated wrapper shape cannot express.

## [0.8.0] - 2026-09-05

### Added

- **A C# API.** The SDK can now be used from C# without reaching for `Call("method_name", …)` and
  unpacking a `Variant`:

  ```csharp
  FlockResult signedIn = await FlockClient.Auth.SignInWithEmailAsync(email, password);
  if (!signedIn.Ok)
      GD.PrintErr(signedIn.Error);

  FlockResult<FlockPlayerData> row = await FlockClient.Player.GetMyDataByTagAsync("currency");
  int gold = row.Value.Data.GetInt("game_currencies.Gold");
  ```

  Every provider, every model, and both result shapes are covered. Nothing to install and nothing to
  run: enable the plugin in a .NET project and the bindings compile with it.
- **`FlockResult` and `FlockResult<T>`**, with `Ok` as the only success test and `ErrorCode` safe to
  compare without a null check. **Failures are results, not exceptions**, matching the GDScript surface —
  a wrong password is `Ok == false` with a code, not a throw.
- **`FlockError`** carrying the code, message, HTTP status and the hint that names the fix.
- **Events.** All 17 of them as C# events, plus `WhenInitialized` / `WhenInitializationFailed`:

  ```csharp
  FlockClient.Events.AuthExpired += () => ShowSignInScreen();
  FlockClient.Events.OfflineChanged += offline => _banner.Visible = offline;
  ```

  **Prefer `WhenInitialized` over the `Initialized` event.** The SDK's autoload runs before any other
  node, so under auto-initialization it is already up before your first `_Ready` — an ordinary
  subscription would attach too late and never fire. `WhenInitialized` replays.
- **`FlockConfig` and `FlockClient.Initialize()`.** Configure and start the SDK from C#:

  ```csharp
  FlockResult started = FlockClient.Initialize();          // reads flock_config.tres
  ```

  It wraps the config resource rather than copying it, so the file the inspector edits is the file C#
  reads. `FlockConfig.Create()` is there for projects that would rather configure in code.
- **The wire vocabularies**, as constants: `FlockShopItem.ITEM_TYPE_CURRENCY_PACK`,
  `FlockAuthInfo.METHOD_EMAIL`, `FlockLeaderboardRefusal.REASON_GAIN_LIMIT` and the rest. They keep
  their GDScript names so the same identifier works in both languages, and so a value the server can
  widen never has to be typed out as a bare string.
- **Cancellation.** Every async method takes an optional `CancellationToken`:

  ```csharp
  FlockResult<FlockPlayerData> row =
      await FlockClient.Player.GetMyDataByTagAsync("currency", token);
  ```

  A cancelled call comes back as a failed result with `flock.cancelled`, not an exception — the same
  shape as any other failure. It asks the SDK to abandon the call; it does not undo anything the
  server already accepted, and a call that has already answered stays answered.

### Changed

- **Sixteen methods renamed for one consistent naming convention.** `sign_in_with_email` is now
  `login_with_email` (and the same for device, Google, Apple and Steam), `restore_session` is
  `try_restore_session`, `request_password_reset` is `forgot_password`, `check_name_available` is
  `is_name_available`, `Flock.player.get_data` is `get_data_by_id`, and the shop's redundant
  `get_shop` / `get_shops` / `get_shop_by_name` / `get_shop_item` / `get_shop_items` are `get_by_id`,
  `get_all`, `get_by_name`, `get_item` and `get_items_by_shop`. `update_player_data_key` is
  `update_player_data_field`.

  **Why:** a studio arriving from another Flock SDK had to relearn a different verb for the same call
  on the first screen they built. Most of these read better here too — `shop.get_by_id()` says what
  `shop.get_shop()` was trying to. **`sign_out` is deliberately unchanged**: it revokes the token *and*
  clears the local session, which is two operations elsewhere, so borrowing that name would promise
  something narrower than it does.
- **Several methods now document what they answer.** Around two dozen said only what they did, not what
  came back. Each now names it — "Completes with a `FlockPlayerData`", "Completes with an `Array` of
  `FlockShopItem`" — which is also what lets the C# signatures be typed rather than handing back an
  untyped result.

### Notes

- **A null value is an answer, not a failure.** A player with no row against a template, a player with
  no ban: both are successes carrying null. Check `Ok` first, then the value.
- **The C# side is a facade over the one GDScript client, not a second client.** One session, one token
  store, one cache and one offline queue, whichever language you call from — which is what makes a mixed
  C#/GDScript project behave.
- **GDScript-only projects are unaffected.** Verified on the standard (non-.NET) Godot build: the C# files are not merely tolerated, they are never looked at.

## [0.7.0] - 2026-09-05

### Added

- **Writing player data, granting currency and unlocking achievements.** `Flock.commands` covers the
  four game commands: `update_player_data()`, `update_player_data_field()`, `add_game_funds()` and
  `unlock_achievement()`. The two that name a row take it directly; the two that do not resolve the
  player's own wallet or achievements row for you, from the player template tagged `currency` or
  `achievement`.
- **An offline write queue.** A write made with no reachable server is kept on disk and replayed when
  one comes back, so a game can keep saving through a tunnel. `flush_pending_writes()`,
  `pending_write_count()` and `clear_pending_writes()` are there for a game that wants to drive or
  show it; the replay happens on its own when the transport reports it is no longer offline and when a
  player signs in. Queued writes are scoped per player and survive a relaunch.
- **`FlockCommandResult`**, what all four commands answer with: the row as it now stands,
  `has_refusals()` for boards that turned the write away, and `was_queued` — which is the only way to
  tell a write the server accepted from one still waiting to be sent.
- **`FlockLeaderboardRefusal`.** Writing a player-data field can feed a leaderboard, and the board can
  refuse the update while the write itself succeeds. That refusal is now surfaced rather than
  discarded, carrying which board, why, whether it is worth retrying and how long to wait.
- **Write-through to `Flock.player`.** A command the server accepts replaces the row that surface is
  holding, so a read straight after a write no longer answers with what the row held before it. A
  queued write shows the same way, overlaid locally until the real one lands.

### Fixed

- **A balance read after a purchase reported the balance before it.** Buying and consuming both move
  currency and both report the wallet afterwards, but that wallet was being dropped — while
  `Flock.player` went on serving its cached copy. Both now hand it over, so the two agree. A purchase
  that moved no currency still reports no wallet, and that absence changes nothing.

### Changed

- **`Flock.commands` is registered on the client**, alongside `Flock.player`, `Flock.shop`,
  `Flock.game` and `Flock.game_config`.
- **A route may now keep the null members in its request body.** The API is told about optional
  members by leaving them out, so bodies drop their nulls — but the two player-data writes carry the
  player's own saved values, where a null is what a field holds rather than a member the caller
  omitted. Those two now send them. Without this, clearing a nullable field was impossible and any row
  holding one could not be written at all.
- **Whole numbers are sent as whole numbers.** Every JSON number reaches GDScript as a float, so a row
  read from the server and written back would have turned each of its integer fields into a float —
  which the server accepts and stores. Command bodies now normalize those back.

### Notes

- **`add_game_funds()` is never queued and never retried.** A grant that failed ambiguously may
  already have been applied, so with no reachable server it fails rather than promising to deliver
  later. The other three commands queue.
- **`update_player_data()` replaces the whole row.** Every field the template declares is required,
  nullable ones included — a partial object is a rejected write, not a partial update. Build the
  dictionary from `row.data.to_dictionary()` and change what you mean to change, or use
  `update_player_data_field()` for a single field.
- **A write is queued only when the SDK already knows it cannot reach the server.** The first write
  after a connection drops is attempted and reported as a failure; the ones after it queue. Queueing
  that first one would mean queueing a request that may have reached the server and been applied.

## [0.6.0] - 2026-09-05

### Added

- **Shops, what they sell, buying it, consuming it and what a player owns.** `Flock.shop` covers the
  surface in nine calls: `get_all()`, `get_by_id()`, `get_by_name()`, `get_items_by_shop()`,
  `get_item()`, `purchase()`, `consume()`, `get_player_inventory()` and `get_my_inventory()`, plus
  `FlockShop`, `FlockShopData`, `FlockShopItem`, `FlockShopItemReward`, `FlockPlayerInventory`,
  `FlockPurchaseResult`, `FlockConsumeResult`, `FlockShopPage` and `FlockPlayerInventoryPage`.
- **`purchase()` answers what the purchase actually produced**, not just a row: the inventory entry it
  created, whatever it granted outright, and the wallet afterwards. Which of those are present depends
  on what was bought, so `has_inventory_row()`, `has_wallet()` and `has_grants()` are on the type
  rather than left as emptiness checks at each call site.
- **An item that hands its contents over outright creates no inventory row, and that is a success.**
  The server answers with the row set to null; the SDK reads that as "no row" and
  `has_inventory_row()` is the test. Treating the null as a malformed response — or as a row — is the
  failure this shape exists to prevent.
- **`consume()` grants what an owned item carries** and answers the updated row, which comes back
  marked used and stamped with a time rather than removed. Its inventory entry is always present,
  unlike a purchase's.
- **Reward kinds and item types are string constants, not enums.** `FlockShopItemReward.REWARD_TYPE_*`
  and `FlockShopItem.ITEM_TYPE_*` name the values seen in practice; an unfamiliar value passes through
  verbatim. The server's reward vocabulary is already wider than this field currently sends, so an
  enum would reject or silently collapse the first reward of a new kind.
- **Both listings page, and the SDK says so on the type.** `FlockShopPage` and
  `FlockPlayerInventoryPage` carry `page`, `limit`, `total`, `has_more()` and `seen()`. The server's
  own default page is 10, so a caller that reads the first page and stops would see a fraction with no
  error at all; `has_more()` counts against the total rather than asking whether a page came back full.
- **`get_by_name()` resolves against `FlockConfig.game_version_id`.** Shop names are unique per
  game version rather than per game. Without the header the server answers the *same* "not found" it
  gives a name that does not exist — which is why that field became a requirement of `initialize()`
  rather than something this route checks for itself. See **Changed**.
- **The catalogue is cached; the player's side never is.** Shops and items are kept in memory for the
  launch and snapshotted for offline reads. Inventory, purchases and consumes always reach the server:
  a stale "you own this" is the one answer this surface must never give.
- **Buying and consuming are never retried.** Both move currency, so a re-send after a failure the SDK
  could not classify may charge or spend twice. An ambiguous failure is surfaced rather than repeated,
  and concurrent purchases are deliberately not coalesced — two purchases are two purchases.

### Changed

- **BREAKING: `FlockConfig.game_version_id` is now required.** `initialize()` refuses a config without
  one, and `X-Game-Version-ID` is sent on every request rather than only when set. A project without a
  resolved game version will no longer start — resolve it from the dashboard and bake it into your
  `FlockConfig`.

  The header was previously treated as optional because the API spec describes it that way. The server
  does not behave that way: OAuth sign-in fails outright without it, and the by-name lookups for
  configs, player templates and shops each answer the *same* "not found" they give a name that does not
  exist — so a missing setting was indistinguishable from missing content, on three separate surfaces.
  Requiring it once is what makes every route honest, including the ones added later.

- **The per-route game-version guards are gone**, replaced by that single requirement.
  `get_config_by_name()`, `get_configs_for_version()` and `get_template_by_name()` no longer refuse
  locally, because the state they were guarding against can no longer exist.

### Fixed

- **`get_all()` now has an in-memory layer like every other catalogue read.** It was the only one
  without one, so a repeat listing — the call a game makes on a loading screen — went back to the
  network every time.

## [0.5.0] - 2026-09-05

### Added

- **Player data, the templates behind it, and the ban lookup.** `Flock.player` reads the records a
  player accumulates: `get_templates()`, `get_template()`, `get_template_by_name()`,
  `get_template_by_tag()`, `get_template_player_data()`, `get_data_by_id()`, `get_all_data()`,
  `get_my_data()`, `get_my_data_by_template()`, `get_my_data_by_tag()` and `get_ban()`, plus
  `FlockPlayerTemplate`, `FlockPlayerData`, `FlockPlayerDataPage`, `FlockPlayerBan` and
  `FlockFeatureBan`.
- **`get_my_data_by_template()` is the call most games want**, and the one code generation will build
  on. It answers the signed-in player's row for one template, walking that player's pages once and
  keeping them for the launch, so asking for a second template costs nothing.
- **A player with no row yet answers null, not a failure.** Rows are created the first time something
  writes one, so their absence is the ordinary state of a new player rather than an error.
- **The listing pages, and the SDK says so on the type.** `FlockPlayerDataPage` carries `page`,
  `limit`, `total`, `has_more()` and `seen()`. The server's own default page is 10 rows, so a caller
  that reads the first page and stops would see a fraction of what exists with no error at all —
  `has_more()` is what makes that visible, and it counts against the total rather than asking whether
  a page came back full, so a final page that happens to be exactly full is not mistaken for more.
- **The SDK asks for a larger page than the server's default** so the common case is one request,
  without pretending paging has gone away.
- **`get_ban()` treats "not banned" as the success it is.** The server answers a clean 200 carrying a
  null result for a player with no ban; that becomes an empty `FlockPlayerBan` and
  `is_banned()` is the only test. `is_banned_from(feature)` answers the narrower question, because a
  player can be banned from one feature and not others. The ban carries a required `player_id` that
  defaults to the signed-in player.
- **The ban is never cached, in memory or on disk.** It is security state the server can change at any
  moment, and a stale "not banned" is the one answer this surface must never give.
- **`get_template_by_name()` refuses locally without `FlockConfig.game_version_id`.** Template names
  are unique per game version, so the server resolves the lookup against the version — and without one
  it answers "not found by name", which is indistinguishable from a genuinely wrong name. The other
  template reads are unaffected and work with no version configured.
- **Two cache layers, and they promise different things.** Templates are memoized per launch and the
  full list is snapshotted, so an unreachable server still answers it. **A player's own rows are never
  written to disk** — one player's save is not game-wide content, and the next player to sign in on
  the device must never be served it. `clear_player_data_cache()` drops the rows and keeps the
  templates, for sign-out; `clear_cache()` drops everything.
- **Concurrent reads of the same thing share one exchange**, including the paged walk — the costliest
  read here, where two callers on the same frame would otherwise each walk every page.
- **Error hints for the four coded failures this surface can return**, each probed against a running
  server rather than read off the spec.

### Changed

- **`FlockConfigData` is now `FlockStructuredData`.** Player templates, player rows, game configs and
  patches all carry the identical typed-field shape, so they all read through one handle — the name
  had to stop saying "config". Nothing else about it changed: the flatten, the typed getters, the
  nullable-marker handling and the null-is-data rule are as they were. **Rename the type at any call
  site that named it explicitly**; code that only reads `.data` off a model needs no change.

### Notes

- **Writing player data is not part of this release.** The two update routes live under the
  game-command surface, and they arrive with it — together with the offline queue and the retry rules
  that make a queued write safe to replay.

## [0.4.0] - 2026-09-02

### Added

- **Remote config, patches and per-player features.** `Flock.game_config` reads the configs authored in
  the dashboard: `get_configs()`, `get_configs_for_version()`, `get_config()`, `get_config_by_name()`,
  `get_player_features()`, `get_patches()`, `get_patch()` and `get_patches_for_config()`, plus
  `FlockGameConfig`, `FlockGamePatch` and `FlockConfigData`.
- **`resolve_config_data()` is the call most games want.** It answers a config's values as they stand
  right now — patched where a patch applies — in one call, so reading a value does not depend on the
  caller knowing whether a patch exists. A patch read that *fails* is reported rather than quietly
  answered from the base config, because silently serving unpatched values is the outcome patches exist
  to prevent and it would look like success.
- **`FlockConfigData` hides a wire shape that is not a dictionary.** The server sends a flattened list
  of typed fields, each carrying its own type, name and value and recursing for lists, dicts and
  objects; older configs still answer with a plain key/value dictionary. Both are flattened once at
  parse and read the same way — `data.get_int("Enemy.damage", 10)` — so a call site never learns which
  one it got.
- **Reads never fail.** A missing field and a field of the wrong type both answer the fallback the
  caller supplied, because a value nobody has authored yet must not break a running game. The fallback
  lives at the call site: a schema can say a field may be absent, but only the game knows what to use
  instead.
- **Typed getters absorb an engine detail.** Godot parses every JSON number as a float, so an `integer`
  field arrives as `1.0`; `get_int()` is where that is resolved rather than at every call site.
- **A stored null is data, not an absence.** Nullable fields are declared nullable on purpose, so
  `has_field()` reports true for one, `get_value()` answers the null itself, and a typed getter answers
  its fallback. Nothing in the flatten or the path walk uses `Dictionary.get(key, default)`, which
  returns the stored null when the key exists.
- **Nothing is renamed, at any depth.** Field names are authored in the dashboard and follow no
  convention — a real config carries `Level` and `QuestModel` beside `download_url` and `size_bytes` —
  and a dictionary's keys are author data sitting one level from an object's field names in the same
  payload. There is no casing rule to normalize toward, so no transform is applied.
- **Tags and field types are string constants, not enums**, the same open-set reasoning already applied
  to login types and release types: the server can add a value, and an unfamiliar one passes through
  verbatim rather than being rejected or collapsed onto a known one.
- **Answers are cached twice**, as elsewhere in the SDK: an in-memory copy per launch, and a snapshot
  that serves only while the server is unreachable. `Flock.game_config.clear_cache()` drops both.
  **A player's resolved features are memoized but never written to disk** — they gate access, and
  serving a stale answer would grant or withhold it on the strength of an old decision.
- **`FlockGameConfig.schema` is kept verbatim and unparsed.** Nothing reads it today; it is what code
  generation will consume, and normalizing it would rename author-chosen fields and destroy the only
  description of them there is.
- **Two of the routes require `FlockConfig.game_version_id`, and the SDK refuses them locally when it
  is unset.** Config names are unique per game version rather than per game, so the server resolves
  `get_config_by_name()` against the version — and without one it answers "config not found", which is
  indistinguishable from a genuinely wrong name. `get_configs_for_version()` is worse: it answers 200
  with an empty list, a silent "this game has no configs" that is really a missing setting. Both now
  fail immediately with an error naming the field instead of spending a request on a misleading answer.
  The other six routes are unaffected and work with no version configured.
- **Concurrent reads of the same thing share one exchange.** The in-memory copy is written when a read
  completes, so two callers starting on the same frame would both miss it and both send — a loading
  screen resolving several configs at once is exactly that shape. A read already in flight is joined
  instead, and the entry is released when it settles.
- **Error hints for the seven coded failures this surface can return**, each probed against a running
  server rather than read off the spec.

## [0.3.0] - 2026-09-02

### Added

- **The game and its versions.** `Flock.game` gains `get_game()`, `get_game_version()` and
  `get_game_version_by_name()`, over the three `/v1/game` and `/v1/game_version` routes, plus
  `FlockGame` and `FlockGameVersion`.
- **None of it needs a signed-in player.** These routes are identified by the API key rather than by a
  bearer, so a loading screen can read them before anyone signs in — which is most of the point.
- **`get_game_version()` answers the server's view of the configured version**, not the config's. The
  config holds an id; this is how a build learns the name, environment and release type behind it,
  which is what a game actually branches on. `FlockGameVersion.is_production()` is deliberately not
  "not dev" — `preprod` is neither, and an inverted check would ship a debug menu to players.
- **Release types and environments are string constants, not enums**, the same open-set reasoning the
  SDK already applies to login types: the server can add a value, and an enum would either throw or
  silently collapse it onto a wrong one. An unfamiliar value passes through verbatim.
- **Answers are cached twice, and the layers promise different things.** An in-memory copy makes every
  repeat read in a launch free. The snapshot underneath is **not** a freshness cache — it serves a read
  only while the server is unreachable, so a running game stays current with a dashboard edit.
  `Flock.game.clear_cache()` drops both, for a build that wants to pick up an edit without restarting.

### Fixed

- **Every successful enveloped response was being reported as an error.** The live API sends
  `{"error": {"code": null}, …}` on success, and the decoder read that present-but-null `code` as a
  real one — `Dictionary.get(key, default)` returns the stored null when the key exists rather than the
  default, and `str(null)` is the non-empty string `"<null>"`. Callers saw a failure whose code and
  message both read `<null>` on a 200. The same slip affected `response.message`.
  **This affected all 48 enveloped routes**; it went unnoticed because every surface built before this
  one is root-shaped, and the decoder's fixtures used the two shapes we had guessed (`{}` and `null`)
  rather than the one the server sends. The fixtures now mirror a response copied off the wire.

## [0.2.0] - 2026-09-02

**Player authentication is complete.** Everything under `Flock.auth` — email, device and provider
sign-in, session persistence and refresh, account linking, and account recovery — is implemented,
unit-tested, and exercised against a real server. The version marks that surface being finished
rather than any single feature; the SDK is still pre-release (`IS_BETA_VERSION` is true) and no
engine support range is claimed.

### Added

- **Account recovery.** `Flock.auth` gains `is_name_available()`, `forgot_password()`,
  `reset_password()`, `send_email_verification()` and `verify_email()`, over the five
  `/v1/player/{name-available,password/*,email/*}` routes.
- **`is_name_available()` answers a plain `bool`**, so a sign-up form can check a display name
  before spending a registration on it. Names are unique per game. The answer is a snapshot rather
  than a reservation — nothing holds the name in between — so keep handling the conflict on register.
- **Password reset is a two-step flow.** `forgot_password(email)` has the server email a code;
  `reset_password(email, code, new_password)` completes it. **Expect success even for an address with
  no account** — answering otherwise would turn the route into a way to discover which emails are
  registered, so never use the result to tell a player whether their address was recognised.
- **Completing a password reset signs the player out everywhere else.** The server clears the stored
  refresh token, so other devices keep working only until their access token lapses and then cannot
  refresh. That is the point of a reset, but it means the player may have to sign in again on devices
  they still hold.
- **The email routes carry no client-side signed-in guard**, deliberately. The bearer rides along when
  there is one and the server answers 401 when there is not; a guard here would reject calls the
  server would have accepted.
- **Provider credentials are now checked locally before a request is spent.** A Google or Apple token
  that is not a JWT, or that has already expired, fails immediately with a message naming the cause
  instead of costing a round trip that returns a generic rejection. A Steam session ticket is opaque
  and is deliberately not validated, and a provider the SDK does not recognise is passed through
  untouched — the provider set is open. A token whose expiry cannot be read is **sent**, not refused:
  blocking a sign-in the server would have accepted is the worse mistake.
- **`FlockErrorHints` — a code-to-next-step table**, surfaced as `FlockError.hint()` and
  `FlockError.describe()`. An error code names what went wrong and never what to do about it;
  `player.oauth_failed` alone covers a malformed token, an expired one, a wrong audience, an
  unconfigured provider and a server-side fault. `FlockError.message` is unchanged — the hint is
  additive, so existing code that logs or compares the message keeps working.
- **`account_linked` and `account_unlinked` are now raised** by the linking calls. They were declared
  in the events hub and left without an emitter when linking shipped.

- **Account linking.** `Flock.auth` gains `link_email()`, `link_device()`, `link_oauth()`,
  `list_linked_accounts()` and `unlink()`, over the five `/v1/player/{link,unlink,accounts}` routes. A
  player who started anonymously on a device can add an email or a provider account later and keep the
  same player id — one account, several ways in.
- **Every linking call answers with the player's whole credential list**, so a link or an unlink
  doubles as a re-read and there is no follow-up call to discover what the account now looks like.
  Each completes with an `Array[FlockLinkedAccount]`.
- **`FlockLinkedAccount`** — `provider`, `provider_user_id`, `email`, `email_verified`, and
  `has_email()`. A device credential carries no email at all, so the emptiness has a name on the type
  rather than being a bare `== ""` check at every call site.
- **The OAuth link body is a bare `token`, which is not the field name sign-in uses.** Signing in sends
  `id_token`, `identity_token` or `session_ticket` depending on the provider; linking sends `token`
  whichever provider it came from. Pass `link_oauth()` the same value you would pass the matching
  sign-in call — only the name on the wire differs. Both directions are pinned by the unit suite and
  verified live.
- **The four linking writes are never re-sent after an ambiguous failure.** A link is not idempotent:
  a retry after a timeout the server had already applied can come back as an already-linked conflict,
  reporting failure for an operation that succeeded. (Measured: re-linking a device that belongs to
  another player conflicts; re-linking your own email is a no-op success — so the risk is real on some
  of these routes and absent on others, and the safe rule covers all four.) Listing accounts is a read
  and stays retryable.
- **`unlink()` names a provider, not one credential**, and it does not end the session: the access
  token stays valid until it expires or is revoked. What changes is how the player gets back in next
  time, so removing the last remaining credential takes away the only route to the account.
- **`provider` is a plain string, not an enum** — the API's own `device_id`, `email`, `google`,
  `apple`, `facebook`, `steam`, `discord` vocabulary, with `FlockAuthInfo.METHOD_*` carrying the ones
  that also have sign-in routes. The SDK does not check the value against a fixed list, so a provider
  the server learns about later works without waiting for a release.
- **Every linking call needs a signed-in player** and is refused locally without spending a request
  when there is none. The bearer is what says which account to link to, so there is nothing a server
  could do with the call otherwise.
- **What is proven against a real server.** All five routes are exercised live every sweep, including a
  link-then-unlink cycle that leaves the account exactly as it found it. The three OAuth link routes are
  covered by a wire check that sends a deliberately invalid credential and needs no secret: the server
  answers `player.oauth_failed`, having understood the request and rejected only the token — where a
  wrong field name would answer 422 instead. Linking with a genuine provider token has a hand-run
  button and is deliberately out of the automated sweep.

- **OAuth sign-in and registration for Google, Apple and Steam.** `Flock.auth` gains
  `login_with_google()` / `register_with_google()` and the Apple and Steam equivalents, over the six
  `/v1/player/{login,register}/{google,apple,steam}` routes. A successful call produces exactly the
  same session as email or device sign-in, so everything downstream is unchanged.
- **The SDK carries a provider credential; it does not acquire one.** Godot ships no Google, Apple or
  Steam sign-in, so the game obtains the token from whichever platform integration it already uses and
  passes it in. Acquiring one would mean a native plugin per platform, and this plugin ships no
  binaries — the same boundary the SDK draws for push tokens.
- **Each provider's credential travels under its own name** — Google `id_token`, Apple
  `identity_token`, Steam `session_ticket` — and the parameters mirror what each platform hands the
  caller, so there is nothing to translate at the call site.
- **All six OAuth routes require a configured `game_version_id`, and they are the only routes that
  do.** The API declares `X-Game-Version-ID` optional everywhere, so email and device sign-in work
  without it while these fail. The server names the cause (`player.game_version_id_required`) rather
  than reporting a generic rejection, and `FlockConfig.game_version_id` is what supplies it.
- **The provider must also be configured for your game in the dashboard** — a client ID for Google and
  Apple, a Web API key and App ID for Steam. Without it the server has nothing to verify a credential
  against and rejects every token, so configure the provider before wiring up a sign-in button.
- **What is proven against a real server, stated exactly.** Routing, per-provider field names, headers
  and error handling for all six routes are verified live by a wire check that sends a deliberately
  invalid credential: the server answers `player.oauth_failed`, having understood the request and
  rejected only the token. What is **not** proven live is the final step — that a genuine provider
  token yields a session — because that needs real Google, Apple and Steam credentials that no
  automated run can hold. Those paths are unit-tested and have hand-run tester buttons, and they are
  deliberately left out of the automated sweep.

- **Sessions now survive a restart.** `FlockEncryptedTokenStore` keeps the signed-in session in an
  encrypted file under `user://`, and it is the default — a player who signed in last launch is still
  signed in this one, which is what makes `try_restore_session()` worth calling.
- **What the encryption actually protects against, stated plainly.** The file is real ciphertext, and
  the key is derived from the device and the game, so a copied file is undecryptable on another
  machine and two Flock games on one device cannot read each other's session. It does **not** protect
  a session from someone able to run code on the device, who can derive the same key the same way.
  This is protection against casual inspection and file theft, not a secure enclave.
- **It is not platform-secure storage, and the docs say so rather than implying otherwise.** Keychain,
  Keystore and DPAPI all need native bindings Godot does not ship and this SDK deliberately does not
  add. A short-lived access token and a server-revocable refresh token are what keep the trade
  acceptable.
- **`FlockConfig.persist_session`** (default on) and **`session_file_path`** (default
  `user://flock/session.dat`). The session file sits outside both caches on purpose: a session is
  state, not cache, so clearing cached responses must never sign a player out.
- **Every unusable session file is simply "no session".** Missing, corrupt, truncated, wrong key, or
  written by a future format all mean the player sees a login screen, and the file is removed so the
  next launch does not pay for it again.
- Session writes go through the same `.tmp`-then-rename dance as snapshots, so a crash mid-write
  cannot leave a half-encrypted file that silently signs the player out.
- The token store is now rebuilt from config on each `initialize()` unless the game injected its own —
  the encrypted store derives its key from the API key, so a store kept across an environment switch
  would read and write the wrong environment's session.

- **`Flock.auth`** — the first feature provider. Email and device sign-in and registration, explicit
  token refresh, sign-out, `auth_test()`, and session restore. Every method returns a `FlockRequest`,
  including the ones that fail without sending anything, so a guard failure and a network failure
  reach the caller by the same route.
- **Expired access tokens are invisible to callers.** `FlockProviderBase` sends, and if the server
  rejects the token, refreshes once and sends again. A provider method never has to think about token
  lifetime. Refresh is **reactive rather than scheduled**: the login response carries no expiry, and a
  token can also stop working for reasons a clock cannot predict — revoked, rotated, invalidated
  server-side — so a 401 is the only signal true in all of those cases.
- **Only a 401 triggers a refresh.** A 403 means the token was understood and the player is not
  allowed; refreshing changes nothing and retrying would hide a permissions bug behind a second
  identical failure. Calls on routes that take no bearer never refresh either, so a wrong password
  reports a wrong password.
- **Refresh is single-flight.** Concurrent callers share one exchange rather than each starting their
  own. No lock is involved — GDScript cannot interleave two callers between the check and the
  assignment.
- **A refresh that never reached the server does not end the session.** Only an answer from the server
  retires the tokens; a transport failure leaves the session intact, because the request may never
  have arrived and signing a player out for walking into a lift is the worse mistake.
- **`FlockJwt`** — reads the `exp` claim, used in exactly one place: deciding whether to refresh a
  restored session before declaring it good. It is **not** verification and cannot be — the client has
  no key. An unreadable expiry reports "not expired", because letting a token through costs one
  rejected request while assuming expiry burns a refresh on every unreadable token.
- **`FlockTokenStore`** — the persistence seam, with an in-memory default that keeps nothing. A game
  that has not been told where the SDK may write never gets a credential on disk. It reports
  `is_persistent()` so the SDK can say plainly that a restore will find nothing.
- **Session restore reports `true`/`false` as a success, not an error.** No stored session is the
  normal state of a first launch, so a game branches on the value rather than on `ok`.
- **Sign-out clears the local session even when the revoke call fails.** A player who pressed sign out
  ends up signed out on this device; an unreachable server does not get to veto that. The result still
  reports what the server said.
- **`FlockAuthInfo`** — the payload `authenticated` now carries. The signal's parameter was declared
  untyped precisely so this could arrive as an addition rather than a signature change, and it did:
  no subscriber signature changed.
- Five signals moved from declared-but-inert to wired — `authenticated`, `token_refreshed`,
  `auth_expired`, `logged_out`, `session_restored` — and their pending-emitter entries were deleted in
  the same change.
- Device sign-in **fails loudly where the platform has no device id** (`OS.get_unique_id()` is
  unsupported on web and iOS), naming the limitation and what to do instead, rather than sending a
  blank id that would either collide every player onto one account or fail with an unrelated error.

### Fixed

- **The offline latch could rarely arm, leaving the offline path mostly unreachable in production.**
  The transport deliberately did not latch on a timeout, on the reasoning that a slow server is not a
  dead network. That reasoning holds where a connection error surfaces promptly; here it usually does
  not. Godot *does* report `RESULT_CANT_CONNECT`, but only once the OS abandons the TCP connect —
  about 30s on Windows loopback — while `HTTPRequest.timeout` runs a parallel clock. With
  `request_timeout_seconds` at its 30s default the two race and the timer generally wins, so an
  unreachable server arrives as `RESULT_TIMEOUT`. Measured both ways: the same port reports
  `CANT_CONNECT` after ~30s with no timeout set, and `TIMEOUT` at the deadline with one. Every
  transport failure now latches, and `FlockError.reached_server()` owns the distinction so it cannot be
  got wrong per-call-site. The self-expiring window bounds a false offline.
- **The snapshot cache would not have served stale data for the commonest real failure.** It fell back
  only on `NETWORK_UNREACHABLE`, which the above means a dead server rarely produces. It now falls
  back on anything that never reached the server, timeouts included.

- **A request handle could be collected before its own completion signal fired.** A `Signal`
  connection stores an object id rather than a strong reference, and `call_deferred` does not keep its
  target alive either — so an intermediate handle referenced only by the code that connected to it was
  freed the moment the creating method returned, and `completed` was delivered to nobody. The symptom
  was an `await` that hung forever with no error. `FlockRequest` now holds itself alive across the
  deferred emit. This affected every internal handle chain, including the snapshot cache's read-through
  fetch, where it was latent because the existing tests only used pre-resolved handles.

- **`FlockSnapshotStore`** — on-disk snapshots of read-only API responses, so a game that has been
  online once still has something to show when the server cannot be reached. Purely a disk layer: it
  knows nothing about the network or about which provider owns a key.
- **Every read failure is the same failure.** A missing file, an unreadable one, malformed JSON, an
  envelope from another version, or a missing payload all evict the file and report a miss. A cache
  that cannot answer is a cache miss, never an error a caller has to handle. Parsing goes through
  `JSON.new().parse()` rather than `JSON.parse_string()`, which pushes an engine error on malformed
  input and would put a red line in the console for what is an ordinary miss.
- **Writes are atomic.** Content goes to a `.tmp` file which is then renamed over the destination, so
  a crash cannot leave the previous snapshot deleted-but-not-replaced. Godot's rename replaces an
  existing destination in one call, so the first write and an overwrite are the same code path.
  `write()` returns `false` when the snapshot did not reach disk, so a caller holding data that
  exists nowhere else can say so instead of reporting a success it did not get.
- **`FlockSnapshotResult`** — `found` is the only hit test, because two routes answer a nullable model
  and a stored `null` is data that was cached on purpose. Carries `stored_at_utc` so a caller can
  judge staleness itself; the store never expires or budgets anything.
- **`delete_scope_except()`** — the cache/state distinction. Some things a provider keeps on disk are
  not refetchable, and dropping them either replays history or silently swallows it; those keys
  survive a scope wipe while genuinely cached responses do not.
- **`prune_other_versions()`** — a build does not carry the previous game version's cached answers
  forward. Runs automatically on `initialize()` when a `game_version_id` is configured.
- **`FlockCache`** — decides when a snapshot may stand in for a call. `read_through(scope, key, fetch)`
  returns a `FlockRequest`, so it composes with the existing async shape rather than inventing a
  second one. Writes successful fetches through; serves cache when the server is unreachable.
- **An error status never falls back to cache.** A 500 means the server answered. Serving a snapshot
  there would hide a live backend fault behind stale data. Only a failure that never reached the
  server may fall back.
- **A disabled cache is a pass-through, not a null**, so a provider never branches on whether caching
  is switched on.

### Fixed

- **The offline latch could never clear once anything relied on it.** It was a sticky flag cleared
  only by a completed exchange — but the cache layer serves snapshots *without* making a call while
  offline, so no exchange would ever happen and the SDK would stay offline permanently after a single
  connection blip. The latch is now a timestamp that expires after `offline_latch_seconds` (default
  30) and is re-armed by each new failure, so a long outage keeps extending the window while a
  recovered one lets exactly one request through to re-probe.
- **A timeout no longer marks the client offline.** A slow server is not a dead network, and the two
  mistakes are not symmetric: a false offline serves stale data without ever attempting the network,
  while a false online costs one attempt and then falls back correctly. The latch under-reports
  offline on purpose.
- `FlockHttpClient.is_offline()` is now **`is_likely_offline()`**, named for what it can actually
  know.

### Added

- **`FlockEvents`** — the SDK's event hub, reached as `Flock.events`. Seventeen signals across
  lifecycle, connectivity, auth, analytics session and notifications, following the same
  declare-the-whole-surface-up-front approach as `FlockConfig`, so nothing has to be discovered
  mid-project.
- **Nothing is ever emitted synchronously.** Every raise goes through `raise()`, which defers to a
  later frame. This is not a style choice: an autoload's `_ready()` runs *before* every other node's,
  so a signal emitted inline during auto-initialization is missed by every script in the project —
  100% of the time rather than as a race. Deferring moves the emission past the main scene's
  `_ready()`, where handlers are actually connected. Verified in a consumer project against the real
  autoload, not only in unit tests.
- **`when_initialized()` / `when_initialization_failed()`** — replay for late subscribers. Deferral
  covers a subscriber that connects during the same startup; it cannot help a scene loaded frames
  later, which is what these are for. They fire even when the thing has already happened, and the
  callable is invoked deferred in both cases so a caller sees one behaviour rather than "synchronous
  when warm, next-frame when cold". **Plain `.connect()` on those same signals keeps ordinary,
  non-replaying Godot semantics**, so replay never happens behind a caller's back.
  Replay stops at latched state on purpose — handing an edge like `token_refreshed` to a late
  subscriber would report history as though it were happening now.
- **The initialization latch is written at emission time, not when a raise is queued.** Were it
  written at queue time, a `when_initialized()` call landing in the gap would both replay immediately
  *and* receive the queued emission, firing a one-shot handler twice.
- **`offline_changed(is_offline)`** — the transport's reachability latch, republished on the hub.
  The transport is internal, so without this a game had no supported way to hear that the server went
  away. Republishing rather than exposing the transport's own signal also brings it under the hub's
  deferral rule, which the transport itself does not follow. Connected once when the transport is
  built rather than per `initialize()`, so an environment switch cannot double every transition.
- **`check_inert_subscribers()`** — warns when a game connects to a signal whose feature is not built
  yet, naming both the signal and what it is waiting on. Declaring signals ahead of their emitters
  means such a connection would otherwise be a silent no-op; this makes it loud. The autoload runs the
  scan once at startup, deferred so it lands after scenes have done their connecting; each signal
  warns at most once, so re-running it from a later scene is safe and quiet.
- **`raise()` takes the `Signal` itself, never its name.** A misspelled name would be an emission
  nobody receives; a misspelled property access is a parse error at the call site. A signal belonging
  to another object is rejected outright rather than emitted where no hub subscriber is listening.
- **Signal payloads whose models do not exist yet are declared untyped**, deliberately — a typed model
  can then arrive as an addition rather than as a signature change every subscriber has to follow.
- **No subscriber-isolation wrapper and no `clear_all()`**, because the engine already provides both:
  a handler that hits a runtime error is logged while the remaining handlers still run, and
  connections are dropped automatically when either end is freed. Both verified on 4.7.1 and asserted
  in the suite rather than assumed.
- **`FlockConfig`** — SDK configuration as an inspector-editable `Resource`, saveable as `.tres` and
  swappable per build. Validates itself (`is_valid()` / `validation_error()`) before anything touches
  the network: a missing URL, a missing key, and a URL with no scheme are each reported specifically.
  `http://` is accepted, not just `https://`, so local dev backends work without special-casing.
  **39 fields across nine `@export_group()` sections**, declaring the full configuration surface the
  SDK will need rather than only what is wired today — connection, HTTP, offline cache, assets,
  analytics, codegen, editor, initialization and diagnostics. Most have no consumer yet, and that is
  deliberate: a project should not have to re-author its `.tres` each time a feature lands.
- **Identity fields are edit-time only, and do not gate initialization.** `game_id` and `game_version`
  exist for editor tooling to resolve `game_version_id`; **no API operation takes a game id**, so
  requiring them would block a project that only wants to make calls. Only the resolved
  `game_version_id` travels, as the optional `X-Game-Version-ID` header.
- **Retry policy is fully configurable**: `retry_use_jitter` (±25% spread, on by default so a fleet
  recovering from an outage does not retry in lockstep and recreate it), `retry_max_delay_seconds`,
  and `retry_backoff_multiplier`. `FlockHttpClient.compute_retry_delay()` is pure and public so the
  policy is asserted directly rather than inferred from timing, and the ceiling is applied **after**
  jitter so a jittered delay can never breach it.
- **`api_url` ships with a working default** rather than being empty; `api_key` cannot have one, so a
  fresh config reports the key as the missing piece.
- **`Flock.initialize(config)`** — wires a `FlockConfig` into an owned `FlockHttpClient` child,
  creating it on first call and reconfiguring it on every later call (an environment switch at runtime
  re-initializes cleanly rather than accumulating orphaned transport nodes). Clears any bearer the
  transport was holding on every call, so re-initializing never carries a session into a different
  environment. **Synchronous** — unlike every provider method to come, it returns a plain `FlockResult`
  with nothing to await, because nothing here touches the network.
- **Auto-initialization.** On entering the tree, the `Flock` autoload looks for a config resource at
  `res://flock_config.tres`; if present and its `auto_initialize` is true, it is applied automatically.
  No resource, or `auto_initialize = false` on one, leaves initialization to game code —
  offline-safe either way, since neither loading a config nor calling `initialize()` performs any
  network I/O. Neither this repo nor `flock-test` commits a resource at that path, so both projects'
  `Flock` autoload starts uninitialized by design; there is no committed example carrying a real key.
- **`FlockEndpoints`** — the whole `/v1` surface (92 operations), carrying each route's method, path,
  response shape, retry-safety and whether it declares a bearer. Hand-maintained; seeded from the
  OpenAPI spec so it starts complete. **The response shape belongs with the endpoint rather than being
  decided at each call site**, because which shape a route uses does not follow its path: 50 operations
  are enveloped and 42 return a root model, and those 42 are the `/v1/player/*` routes *plus seventeen
  others* spread across shop, game commands, analytics and event logging. Choosing wrongly passes every
  fixture and fails only against a real backend.
- **`FlockEnvelope`** — decodes all five shapes the API actually uses: enveloped, enveloped-nullable
  (where a null result means "no party" or "no ban"), root model, root pagination, and empty-body
  success. The shape is supplied by the endpoint table, never inferred. Error bodies are decoded from
  their real shapes too — coded errors under `detail`, validation failures where `detail` is an *array*,
  and plain-string details.
- **`FlockHttpClient`** — the transport. Sends `X-Flock-API-Key` on every request, `X-Game-Version-ID`
  when configured, and a bearer whenever one exists. Request bodies omit null members rather than
  sending them empty. Retries transient failures with exponential backoff and jitter, **never retries a
  route that could apply a money mutation twice**, caps concurrency with a queue, and tracks
  reachability with a latch that only a request which never arrived can set — any completed exchange
  clears it, error statuses included, because a 500 proves the server answered.
- **`Tooling/generate_endpoints.py`** — reference tool for the endpoint table. `--show` prints
  ready-to-paste entries for a route you are adding, `--diff` reports where the table and the spec
  disagree, and `--write` reseeds the file wholesale. Running it with no arguments does nothing
  destructive.
- **Live smoke test** (`tests/live_smoke.gd`), separately invoked. Needs no credentials: it proves the
  transport reaches a real backend and that the shapes the server genuinely sends decode correctly.
- **`FlockResult`** — what every call reports. `ok` / `value` / `error`, with `ok` as the only success
  test: several routes answer with no body and two answer a nullable model, so a null payload is
  meaningful data rather than a failure.
- **`FlockError`** — one failure shape for transport failures, HTTP error statuses and the server's own
  coded errors. SDK-raised codes are namespaced `flock.` so they can never collide with a server code.
  `is_transient()` drives retry, and the exclusions are the point: **402 (quota) and 409 (conflict) will
  refuse identically forever, and 422 means the SDK sent something malformed** — none of them are worth
  retrying.
- **`FlockRequest`** — the handle every call returns, carrying a single `completed(result)` signal.
  **Completion is always deferred, never synchronous**, so a caller that connects after the method
  returns still receives it. Includes `completed_with()` / `succeeded()` / `failed()` for paths that
  resolve without touching the network, and `cancel()`. Completing twice is ignored, so a late retry
  cannot overwrite a result the caller already holds. **The result is also retained on the handle**, so
  code that arrives after completion can read it — a signal fires once and is never replayed, and
  awaiting a handle that has already finished would otherwise wait forever.
- **Cancelling a queued request now drops it.** Previously it completed the handle but left the request
  in the queue, so it was still sent once a slot freed — spending a round trip on a result nothing
  could receive.
- **Test harness rebuilt** around asynchronous completion: the suite now runs from a deferred coroutine
  (`SceneTree._process` must return a bool synchronously and cannot await), with an `await_request`
  helper that **fails on a timeout instead of hanging**, and a suite registry.
- **Repository scaffolding.** The addon layout under `addons/flock/`, a development project at the
  repository root so the plugin can be opened and run in place, and the meta files (`.gitignore`,
  `.gitattributes`, `.editorconfig`, licence, changelog, readme).
- **Plugin integration.** `plugin.cfg` and an `EditorPlugin` that registers the `Flock` autoload, so
  enabling the plugin in Project Settings is the whole install — there is no separate "add the autoload
  yourself" step. Registration is persisted on a deferred frame, because the editor applies autoload
  changes after `add_autoload_singleton` returns and saving immediately would write a file that does not
  contain the autoload yet.
- **Version pair.** `plugin.cfg`'s `version=` is the source of truth and `FlockVersion.SDK_VERSION`
  mirrors it, bumped by hand in the same commit. **The pair is asserted by the test suite, which CI
  runs on every pull request**, so the two cannot drift apart unnoticed; `release.yml` separately
  refuses to publish a tag that does not match `plugin.cfg`.
- **Headless test harness** and the CI workflows that run it.

### Notes

- **No feature provider is implemented yet.** The wire layer and initialization are complete and
  tested; `Flock` can be configured and reach the transport, but nothing under `providers/` exists —
  auth is next. Each feature lands on its own branch, with its own tests, one at a time.
- **No engine support range is claimed.** Developed against Godot **4.7.1**. The floor and ceiling stay
  unstated until CI has actually run against every version in a proposed range — a range is a test
  result, not an intention.
