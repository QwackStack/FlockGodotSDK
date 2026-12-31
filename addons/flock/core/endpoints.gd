class_name FlockEndpoints
extends RefCounted

## The API surface.
##
## [b]Hand-maintained.[/b] Add or amend entries here as a feature branch needs
## them — this file was seeded from the OpenAPI spec, but it is edited by hand
## from now on.
##
## [b]Read `shape` off the spec; never guess it.[/b] Which response shape a
## route uses does not follow its path, so the value belongs here rather than
## being decided at the call site. To look one up for a route you are adding:
## [codeblock]
## python Tooling/generate_endpoints.py --show /v1/your/route
## [/codeblock]
##
## 123 rows — 122 distinct `/v1` operations plus the one documented alias row
## (`get_config_patches`, which no provider names). By shape:
## EMPTY 0, ENVELOPED 71, ENVELOPED_NULLABLE 2, PAGINATED 7, ROOT 43.
##
## [b]These numbers are asserted against the table itself[/b] by the analytics
## suite. They were prose until 2026-09-09 and had already drifted: the line
## claimed 32 ROOT when there were 33, and nothing could see it.
##
## [b]Routes the spec gained later are added by the feature that calls them[/b],
## never seeded as rows nothing uses: `GET /v1/notification/schedule` with
## scheduled notifications, `GET /v1/game_config/me/by-name/{name}` with the
## signed-in player's configs. `generate_endpoints.py --diff` lists the rest.
##
## [b]`shape` is the point of this table.[/b] Which response shape a route
## uses is a property of that route and does not follow the path prefix, so
## reading it from here rather than guessing is what keeps the decoder honest.
## Picking the wrong shape passes every fixture and fails only against a real
## backend.

## Payload is wrapped in `{error, response, result}`; the model is under `result`.
const SHAPE_ENVELOPED := "ENVELOPED"
## Enveloped, but `result` may legitimately be null ("no party", "no ban").
const SHAPE_ENVELOPED_NULLABLE := "ENVELOPED_NULLABLE"
## The body is the model itself, with no wrapper.
const SHAPE_ROOT := "ROOT"
## A pagination wrapper at the root, not inside an envelope.
const SHAPE_PAGINATED := "PAGINATED"
## No declared schema — an empty body is a successful response.
const SHAPE_EMPTY := "EMPTY"

## Every shape name, so a check can tell one from an arbitrary word without
## hardcoding the list a second time.
const ALL_SHAPES := [
	SHAPE_ENVELOPED, SHAPE_ENVELOPED_NULLABLE, SHAPE_ROOT, SHAPE_PAGINATED, SHAPE_EMPTY,
]

## Every operation, keyed by a stable name.
##
## `retryable` is false wherever a re-send could apply a mutation the server has
## already accepted; the retry policy must honour it even for an otherwise
## transient failure. The one exception is `retry_after_429`, for a route whose 429 is
## always answered before anything is done. `bearer` records whether the route declares an
## Authorization header.
##
## [b]"Money mutation" is too narrow a test, and reading it that way already got
## one route wrong.[/b] The linking writes are not money, but a link that timed
## out after the server applied it comes back from a retry as an already-linked
## conflict — reporting failure for an operation that in fact succeeded. The
## question to ask is [i]"would a second identical send mean something different
## to the server than the first?"[/i], not "does this move currency". Reads are
## always retryable; a write is retryable only when re-sending it is genuinely a
## no-op.
##
## `strip_nulls` defaults to true and is the wire convention that optional
## members are omitted rather than sent empty. [b]A route carrying
## author-supplied data has to opt out[/b], because there a null is the value
## being written rather than an absence. Measured against the running backend on
## the two player-data writes: sending `update_player_data_key` without `value`
## answers `request.validation_failed` ("body.value: Field required"), and
## leaving a nullable field out of `update_player_data`'s `data` answers
## `game_command.template_validation_failed` — [b]every field a template
## declares is required, nullable ones included[/b]. So stripping would make a
## row holding an authored null impossible to write at all.
##
## [b]The six analytics and log_event routes are ROOT: the spec declares each
## 200 body as an inline object of any members, not a named model.[/b] The table
## was first seeded as EMPTY from them, because the seeding read only a named
## model, so it is recorded here. Measured against the running backend on
## 2026-09-09, every one of them answers a real body:
## [codeblock]
## POST /v1/analytics/events         -> {"ok": true, "count": 1}
## POST /v1/analytics/events/single  -> {"ok": true, "count": 1}
## PATCH /v1/analytics/sessions/{id} -> {"ok": true}
## POST /v1/analytics/transactions   -> {"ok": true, "transaction_id": "01M22V…"}
## POST /v1/log_event                -> {"ok": true, "count": 1}
## POST /v1/log_event/single         -> {"ok": true, "count": 1}
## [/codeblock]
## `transaction_id` is the one that matters: it is server-issued and a game
## cannot derive it, so discarding it means a purchase has nothing to reconcile a
## receipt against. Reading these as ROOT costs nothing when the body is absent,
## because [FlockAnalyticsAck] treats a missing body as a plain success — which
## keeps the spec's "an empty body is a legitimate success" true as well.
##
## [b]So no route uses [constant SHAPE_EMPTY] any more, and the suite asserts
## that.[/b] The shape and its decoder branch stay, because a route that really
## does declare no schema is still a thing the API can add; the assertion exists
## so the next one is added deliberately instead of drifting back in.
##
## `python Tooling/generate_endpoints.py --diff` reads such an inline body as
## ROOT, so it agrees with the table on these six.
const ALL := {
	"add_game_funds": {"method": "POST", "path": "/v1/game_command/add_game_funds", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	# A list read: metered, and limited per player (30 a minute by default; request.rate_limited past it).
	"browse_multiplayer_sessions": {"method": "GET", "path": "/v1/multiplayer/sessions", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": true},
	"cancel_scheduled_notification": {"method": "DELETE", "path": "/v1/notification/schedule/{scheduled_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"cancel_ticket": {"method": "DELETE", "path": "/v1/matchmaking/ticket/{ticket_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"create_log_event": {"method": "POST", "path": "/v1/log_event/single", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"create_log_events": {"method": "POST", "path": "/v1/log_event", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	# Not retryable: a second send hosts a second session and ends the first (measured).
	"create_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true, "strip_nulls": false},
	"create_party": {"method": "POST", "path": "/v1/party", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	"create_ticket": {"method": "POST", "path": "/v1/matchmaking/ticket", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Not retryable: consuming grants currency, so a re-send after an ambiguous
	# failure can spend a row the server already used. Same double-spend risk as
	# a purchase, and the server answers a second consume with a 409 rather than
	# repeating the first one's result.
	"consume_inventory_entry": {"method": "POST", "path": "/v1/player_inventory/{inventory_id}/consume", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"disband_party": {"method": "DELETE", "path": "/v1/party/{party_id}", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	# Not retryable: a second send after the first worked is refused (multiplayer.session_not_found).
	"end_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/end", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	"end_session": {"method": "PATCH", "path": "/v1/analytics/sessions/{session_id}", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	# Retryable: asking while a search for replacement players is open answers the session unchanged.
	"find_session_replacement_players": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/backfill", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_account_token": {"method": "GET", "path": "/v1/shop/account-token", "shape": SHAPE_ROOT, "retryable": true, "bearer": true},
	"get_around_me": {"method": "GET", "path": "/v1/leaderboard/by-name/{name}/around-me", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_asset": {"method": "GET", "path": "/v1/asset/{asset_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_assets": {"method": "GET", "path": "/v1/asset", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	# 404 multiplayer.session_not_found when the player is seated nowhere: an answer, not a failure.
	"get_current_multiplayer_session": {"method": "GET", "path": "/v1/multiplayer/sessions/current", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_feature_config_by_player": {"method": "GET", "path": "/v1/game_config/player/{player_id}/features", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game": {"method": "GET", "path": "/v1/game", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_config": {"method": "GET", "path": "/v1/game_config/{game_config_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_config_by_name": {"method": "GET", "path": "/v1/game_config/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_config_patches": {"method": "GET", "path": "/v1/game_config/{game_config_id}/patches", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_configs": {"method": "GET", "path": "/v1/game_config", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_configs_by_version": {"method": "GET", "path": "/v1/game_config/version", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_patch": {"method": "GET", "path": "/v1/game_patch/{patch_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_patches": {"method": "GET", "path": "/v1/game_patch", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_patches_by_config": {"method": "GET", "path": "/v1/game_patch/config/{game_config_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_version": {"method": "GET", "path": "/v1/game_version", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_game_version_by_name": {"method": "GET", "path": "/v1/game_version/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_leaderboard_by_name": {"method": "GET", "path": "/v1/leaderboard/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_current_ticket": {"method": "GET", "path": "/v1/matchmaking/ticket/current", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_match": {"method": "GET", "path": "/v1/matchmaking/match/{match_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_multiplayer_session": {"method": "GET", "path": "/v1/multiplayer/sessions/{session_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_my_party": {"method": "GET", "path": "/v1/party/me", "shape": SHAPE_ENVELOPED_NULLABLE, "retryable": true, "bearer": true},
	"get_my_rank": {"method": "GET", "path": "/v1/leaderboard/by-name/{name}/me", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_notification_template_by_name": {"method": "GET", "path": "/v1/notification_template/by-name", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_notification_templates": {"method": "GET", "path": "/v1/notification_template", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_party": {"method": "GET", "path": "/v1/party/{party_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_player_ban": {"method": "GET", "path": "/v1/player-ban", "shape": SHAPE_ENVELOPED_NULLABLE, "retryable": true, "bearer": false},
	"get_player_data": {"method": "GET", "path": "/v1/player_data/{player_data_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_player_game_config_by_name": {"method": "GET", "path": "/v1/game_config/me/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_player_inventory_by_player": {"method": "GET", "path": "/v1/player_inventory/player/{player_id}", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": false},
	"get_player_notification_summary": {"method": "GET", "path": "/v1/notification/summary", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_player_notifications": {"method": "GET", "path": "/v1/notification", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": true},
	"get_player_template": {"method": "GET", "path": "/v1/player_template/{player_template_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_player_template_by_name": {"method": "GET", "path": "/v1/player_template/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_player_template_player_data": {"method": "GET", "path": "/v1/player_template/{player_template_id}/player-data", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_player_templates": {"method": "GET", "path": "/v1/player_template", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_purchase": {"method": "GET", "path": "/v1/shop/purchases/{purchase_id}", "shape": SHAPE_ROOT, "retryable": true, "bearer": true},
	"get_purchases": {"method": "GET", "path": "/v1/shop/purchases", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": true},
	"get_player_unread_count": {"method": "GET", "path": "/v1/notification/unread_count", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"get_shop": {"method": "GET", "path": "/v1/shop/{shop_id}", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"get_shop_by_name": {"method": "GET", "path": "/v1/shop/by-name/{name}", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"get_shop_item": {"method": "GET", "path": "/v1/shop_item/{shop_item_id}", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"get_shop_items": {"method": "GET", "path": "/v1/shop_item/shop/{shop_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_shops": {"method": "GET", "path": "/v1/shop", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": false},
	"get_standings": {"method": "GET", "path": "/v1/leaderboard/by-name/{name}/standings", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_queue_by_name": {"method": "GET", "path": "/v1/matchmaking/queues/by-name/{name}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	"get_ticket": {"method": "GET", "path": "/v1/matchmaking/ticket/{ticket_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"heartbeat_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/heartbeat", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Retryable: joining the session the player sits in answers it again (measured).
	"join_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions/join", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Retryable: joining the session the player sits in answers it again, with no change.
	"join_multiplayer_session_by_id": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/join", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"join_party": {"method": "POST", "path": "/v1/party/join", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Not retryable: a second send after the first worked is refused (multiplayer.target_not_a_participant).
	"kick_multiplayer_session_player": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/kick", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	"kick_party_member": {"method": "POST", "path": "/v1/party/{party_id}/kick", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	# Retryable: a second send answers multiplayer.not_a_participant, which the SDK counts as left.
	"leave_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/leave", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"leave_party": {"method": "POST", "path": "/v1/party/{party_id}/leave", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"list_player_data": {"method": "GET", "path": "/v1/player_data", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": false},
	"list_queues": {"method": "GET", "path": "/v1/matchmaking/queues", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": false},
	# The page sits at the ROOT, like the inbox — measured `{items,total,page,limit}`.
	"list_scheduled_notifications": {"method": "GET", "path": "/v1/notification/schedule", "shape": SHAPE_PAGINATED, "retryable": true, "bearer": true},
	"login_player_with_apple_route": {"method": "POST", "path": "/v1/player/login/apple", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"login_player_with_device_id": {"method": "POST", "path": "/v1/player/login/device", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"login_player_with_email_password": {"method": "POST", "path": "/v1/player/login", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"login_player_with_google_route": {"method": "POST", "path": "/v1/player/login/google", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"login_player_with_steam_route": {"method": "POST", "path": "/v1/player/login/steam", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"mark_all_player_notifications_read": {"method": "POST", "path": "/v1/notification/read_all", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"mark_player_notification_read": {"method": "POST", "path": "/v1/notification/{notification_id}/read", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"mint_join_token": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/join-token", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"mint_relay_credentials": {"method": "POST", "path": "/v1/multiplayer/relay-credentials", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Retryable: a second send issues yet another code, which its answer carries; the first one stops either way.
	"new_multiplayer_session_join_code": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/join-code", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"perform_transaction": {"method": "POST", "path": "/v1/shop/transaction", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"player_auth_test": {"method": "GET", "path": "/v1/player/auth-test", "shape": SHAPE_ROOT, "retryable": true, "bearer": true},
	"player_link_device": {"method": "POST", "path": "/v1/player/link/device", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	"player_link_email": {"method": "POST", "path": "/v1/player/link/email", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	"player_link_oauth": {"method": "POST", "path": "/v1/player/link/oauth/{provider}", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	"player_list_accounts": {"method": "GET", "path": "/v1/player/accounts", "shape": SHAPE_ROOT, "retryable": true, "bearer": true},
	"player_name_available": {"method": "GET", "path": "/v1/player/name-available", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	# The four email-code routes are not retryable. Asking for a code mails a new
	# one that replaces the code before it, so a re-send after a lost reply leaves the
	# player holding a code that no longer works. Using a code spends it, so a
	# re-send answers that the code is wrong although the first send worked.
	"player_password_forgot": {"method": "POST", "path": "/v1/player/password/forgot", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"player_password_reset": {"method": "POST", "path": "/v1/player/password/reset", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"player_send_email_verification": {"method": "POST", "path": "/v1/player/email/send-verification", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	"player_unlink": {"method": "POST", "path": "/v1/player/unlink/{provider}", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	# Retryable: a second send replaces the first with the same values (measured; players read the connection again).
	"publish_multiplayer_session_connection": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/connection-info", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Retryable for the same reason: a seated player's second send replaces its first.
	"publish_seat_connection_info": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/participants/me/connection-info", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"player_verify_email": {"method": "POST", "path": "/v1/player/email/verify", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	# Not retryable: the first send may have seated the player in a session that is now full, which is then no
	# longer a candidate, so a second send would move them out of it into another.
	"quick_join_multiplayer_session": {"method": "POST", "path": "/v1/multiplayer/sessions/quick-join", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true, "strip_nulls": false},
	# Not retryable: every send records a transaction, so a re-send after a reply
	# lost in transit records one purchase twice. A 429 is answered before anything is
	# recorded, so after one it is sent again.
	"record_transaction": {"method": "POST", "path": "/v1/analytics/transactions", "shape": SHAPE_ROOT, "retryable": false, "retry_after_429": true, "bearer": false},
	# Never retried: the server rotates both tokens as it answers, so a second
	# attempt after a lost reply carries a refresh token that is already dead and
	# is refused — which would end a sign-in that was never in trouble. This flag
	# only stops the transport retrying it; what keeps one token from being spent
	# twice by two callers is FlockSession's register of renewals on their way.
	"refresh_player_token": {"method": "POST", "path": "/v1/player/token/refresh", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"register_device_token": {"method": "POST", "path": "/v1/device_token/register", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Not retryable: a registration that made the account and lost its reply comes
	# back from a re-send as already registered, reporting failure for an account
	# that exists.
	"register_player_with_apple_route": {"method": "POST", "path": "/v1/player/register/apple", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"register_player_with_device_id": {"method": "POST", "path": "/v1/player/register/device", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"register_player_with_email_password": {"method": "POST", "path": "/v1/player/register", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"register_player_with_google_route": {"method": "POST", "path": "/v1/player/register/google", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"register_player_with_steam_route": {"method": "POST", "path": "/v1/player/register/steam", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	"revoke_player_token": {"method": "POST", "path": "/v1/player/token/revoke", "shape": SHAPE_ROOT, "retryable": true, "bearer": true},
	# Not retryable: every send creates a row, so a re-send after a reply lost in
	# transit is a second reminder — and the game only ever learns one id to cancel.
	"schedule_notification": {"method": "POST", "path": "/v1/notification/schedule", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	# Not retryable: a second send opens a second checkout, and the player could pay both.
	"start_checkout": {"method": "POST", "path": "/v1/shop/checkout", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	# Not retryable: each start the server takes opens a session, so a re-send after a
	# lost reply counts one play twice. The analytics provider tries a failed start
	# again on its send interval, waiting longer after each one that may have reached
	# the server. shortcut: such a later try can still open a second session after a
	# lost reply; a start the server can recognise when sent again would end it.
	"start_session": {"method": "POST", "path": "/v1/analytics/sessions", "shape": SHAPE_ROOT, "retryable": false, "bearer": false},
	# Retryable: a second send is refused as multiplayer.backfill_not_found, which the SDK counts as stopped.
	"stop_finding_session_replacement_players": {"method": "DELETE", "path": "/v1/multiplayer/sessions/{session_id}/backfill", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	"track_event": {"method": "POST", "path": "/v1/analytics/events/single", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"track_events": {"method": "POST", "path": "/v1/analytics/events", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"transfer_party_leadership": {"method": "POST", "path": "/v1/party/{party_id}/transfer", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	# Not retryable: a second send after the first worked is refused (multiplayer.not_host).
	"transfer_session_host": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/host", "shape": SHAPE_ENVELOPED, "retryable": false, "bearer": true},
	"unlock_achievement": {"method": "POST", "path": "/v1/game_command/unlock_achievement", "shape": SHAPE_ROOT, "retryable": true, "bearer": false},
	"unregister_device_token": {"method": "POST", "path": "/v1/device_token/unregister", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Retryable: the same values again change nothing. strip_nulls off on the three
	# that carry `data` (with create and quick join): a null in it is the game's own value.
	"update_multiplayer_session": {"method": "PATCH", "path": "/v1/multiplayer/sessions/{session_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true, "strip_nulls": false},
	"update_party": {"method": "PATCH", "path": "/v1/party/{party_id}", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# strip_nulls off on both: `data`'s members and `value` are the player's own
	# saved values, where a null is what the field holds rather than a member the
	# caller left out. See the note on this table for what the server answers
	# when either is dropped.
	"update_player_data": {"method": "POST", "path": "/v1/game_command/update_player_data", "shape": SHAPE_ROOT, "retryable": true, "bearer": false, "strip_nulls": false},
	"update_player_data_key": {"method": "POST", "path": "/v1/game_command/update_player_data_key", "shape": SHAPE_ROOT, "retryable": true, "bearer": false, "strip_nulls": false},
	# Safe to send again, as one store purchase is delivered once; the shop does that, not the transport.
	"validate_receipt": {"method": "POST", "path": "/v1/shop/validate-receipt", "shape": SHAPE_ROOT, "retryable": false, "bearer": true},
	"verify_join_token": {"method": "POST", "path": "/v1/multiplayer/sessions/{session_id}/verify-join-token", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
	# Held by the server until something changes. Sent only by FlockLiveUpdates, on its own
	# HTTPRequest and never through the transport, so `retryable` is never read: the loop
	# holds again itself, after an answer or a pause.
	"wait_for_updates": {"method": "GET", "path": "/v1/live/updates", "shape": SHAPE_ENVELOPED, "retryable": true, "bearer": true},
}


## The endpoint registered under [param key], or an empty Dictionary when
## there is none. An unknown key is a programming error, not a runtime
## condition, so callers should treat an empty result as a bug.
static func get_endpoint(key: String) -> Dictionary:
	return ALL.get(key, {})


static func has_endpoint(key: String) -> bool:
	return ALL.has(key)


## Fills `{placeholders}` in a path template from [param params].
##
## Values are percent-encoded, so a leaderboard or template name containing a
## space or a slash cannot silently change which route is called.
static func build_path(template: String, params: Dictionary = {}) -> String:
	var path := template
	for name in params:
		path = path.replace(
			"{%s}" % [name], str(params[name]).uri_encode())
	return path
