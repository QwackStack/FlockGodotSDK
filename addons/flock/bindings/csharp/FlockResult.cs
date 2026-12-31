using Godot;

namespace Flock
{
    /// <summary>A failed call, as C# sees it.</summary>
    /// <remarks>
    /// A snapshot rather than a live wrapper: the values are read once, when the result is built, so
    /// nothing here depends on the GDScript object still being alive.
    /// </remarks>
    public sealed class FlockError
    {
        // The SDK's own codes, the same names as on FlockError in GDScript. Kept equal to
        // core/errors.gd by Tooling/test_generate_facade.py.
        public const string NETWORK_UNREACHABLE = "flock.network_unreachable";
        public const string TIMEOUT = "flock.timeout";
        public const string INVALID_RESPONSE = "flock.invalid_response";
        public const string REDIRECTED = "flock.redirected";
        public const string NOT_INITIALIZED = "flock.not_initialized";
        public const string NOT_SIGNED_IN = "flock.not_signed_in";
        public const string PLAYER_ALREADY_SIGNED_IN = "flock.player_already_signed_in";
        public const string INVALID_ARGUMENT = "flock.invalid_argument";
        public const string ITEM_NOT_OWNED = "flock.item_not_owned";
        public const string CANCELLED = "flock.cancelled";
        public const string STORE_NOT_AVAILABLE = "flock.store_not_available";
        public const string PAYMENT_DECLINED = "flock.payment_declined";
        public const string CHECKOUT_EXPIRED = "flock.checkout_expired";
        public const string PAYMENT_PENDING = "flock.payment_pending";
        public const string ITEM_ALREADY_OWNED = "flock.item_already_owned";
        public const string PRODUCT_NOT_IN_STORE = "flock.product_not_in_store";
        public const string UNKNOWN = "flock.unknown";
        public const string ASSET_URL_EXPIRED = "flock.asset_url_expired";
        public const string ASSET_DECODE_FAILED = "flock.asset_decode_failed";
        public const string ASSET_NOT_SAVED = "flock.asset_not_saved";
        public const string HOST_NEVER_PUBLISHED = "flock.host_never_published";
        public const string COULD_NOT_START = "flock.could_not_start";
        public const string COULD_NOT_CONNECT = "flock.could_not_connect";
        public const string JOIN_REFUSED = "flock.join_refused";
        public const string RELAY_NOT_OFFERED = "flock.relay_not_offered";
        public const string RELAY_UNREACHABLE = "flock.relay_unreachable";
        public const string RELAY_REFUSED = "flock.relay_refused";
        public const string RELAY_LOST = "flock.relay_lost";
        public const string UNAUTHORIZED = "flock.unauthorized";
        public const string PAYMENT_REQUIRED = "flock.payment_required";
        public const string FORBIDDEN = "flock.forbidden";
        public const string NOT_FOUND = "flock.not_found";
        public const string CONFLICT = "flock.conflict";
        public const string VALIDATION_FAILED = "flock.validation_failed";
        public const string RATE_LIMITED = "flock.rate_limited";
        public const string SERVER_ERROR = "flock.server_error";

        // The server's codes, named after the code itself (multiplayer.session_full is
        // MULTIPLAYER_SESSION_FULL). Kept equal to core/errors.gd by Tooling/test_generate_facade.py.
        public const string ANALYTICS_EVENTS_LIMIT_EXCEEDED = "ANALYTICS_EVENTS_LIMIT_EXCEEDED";
        public const string API_CALLS_LIMIT_EXCEEDED = "API_CALLS_LIMIT_EXCEEDED";
        public const string ANALYTICS_INVALID_CURRENCY_ID = "analytics.invalid_currency_id";
        public const string ANALYTICS_PLAYER_NOT_FOUND = "analytics.player_not_found";
        public const string ANALYTICS_SESSION_NOT_FOUND = "analytics.session_not_found";
        public const string ASSET_ASSET_NOT_FOUND = "asset.asset_not_found";
        public const string GAME_GAME_NOT_FOUND = "game.game_not_found";
        public const string GAME_INVALID_API_KEY = "game.invalid_api_key";
        public const string GAME_MISSING_API_KEY = "game.missing_api_key";
        public const string GAME_MISSING_STUDIO_ID = "game.missing_studio_id";
        public const string GAME_COMMAND_ACHIEVEMENT_NOT_FOUND = "game_command.achievement_not_found";
        public const string GAME_COMMAND_CURRENCY_NOT_FOUND = "game_command.currency_not_found";
        public const string GAME_COMMAND_CURRENCY_SERVER_ONLY = "game_command.currency_server_only";
        public const string GAME_COMMAND_NOT_A_WALLET = "game_command.not_a_wallet";
        public const string GAME_COMMAND_NOT_AN_ACHIEVEMENT_RECORD = "game_command.not_an_achievement_record";
        public const string GAME_COMMAND_PLAYER_DATA_NOT_FOUND = "game_command.player_data_not_found";
        public const string GAME_COMMAND_PLAYER_DATA_NOT_LINKED_TO_TEMPLATE = "game_command.player_data_not_linked_to_template";
        public const string GAME_COMMAND_PLAYER_TEMPLATE_NOT_FOUND = "game_command.player_template_not_found";
        public const string GAME_COMMAND_RATE_LIMITED = "game_command.rate_limited";
        public const string GAME_COMMAND_TEMPLATE_VALIDATION_FAILED = "game_command.template_validation_failed";
        public const string GAME_CONFIG_CONFIG_NOT_FOUND = "game_config.config_not_found";
        public const string GAME_CONFIG_FEATURE_CONFIG_NOT_FOUND = "game_config.feature_config_not_found";
        public const string GAME_CONFIG_INVALID_TAG = "game_config.invalid_tag";
        public const string GAME_CONFIG_PLAYER_NO_GAME_VERSION = "game_config.player_no_game_version";
        public const string GAME_CONFIG_PLAYER_NOT_FOUND = "game_config.player_not_found";
        public const string GAME_PATCH_GAME_CONFIG_NOT_FOUND = "game_patch.game_config_not_found";
        public const string GAME_PATCH_PATCH_NOT_FOUND = "game_patch.patch_not_found";
        public const string GAME_VERSION_GAME_VERSION_BY_NAME_NOT_FOUND = "game_version.game_version_by_name_not_found";
        public const string GAME_VERSION_GAME_VERSION_NOT_FOUND = "game_version.game_version_not_found";
        public const string LEADERBOARD_NOT_FOUND = "leaderboard.not_found";
        public const string LIVE_UPDATES_DISABLED = "live_updates.disabled";
        public const string LOG_EVENT_GAME_NOT_FOUND = "log_event.game_not_found";
        public const string MATCHMAKING_ALREADY_QUEUED = "matchmaking.already_queued";
        public const string MATCHMAKING_MATCH_NOT_FOUND = "matchmaking.match_not_found";
        public const string MATCHMAKING_NOT_PARTY_LEADER = "matchmaking.not_party_leader";
        public const string MATCHMAKING_PARTY_TOO_LARGE = "matchmaking.party_too_large";
        public const string MATCHMAKING_PLAYER_NOT_ELIGIBLE = "matchmaking.player_not_eligible";
        public const string MATCHMAKING_QUEUE_HAS_OPEN_TICKETS = "matchmaking.queue_has_open_tickets";
        public const string MATCHMAKING_QUEUE_NOT_FOUND = "matchmaking.queue_not_found";
        public const string MATCHMAKING_SEARCH_INPUT_REQUIRED = "matchmaking.search_input_required";
        public const string MATCHMAKING_TICKET_NOT_CANCELABLE = "matchmaking.ticket_not_cancelable";
        public const string MATCHMAKING_TICKET_NOT_FOUND = "matchmaking.ticket_not_found";
        public const string MATCHMAKING_VERSION_MISMATCH = "matchmaking.version_mismatch";
        public const string MULTIPLAYER_ALREADY_IN_SESSION = "multiplayer.already_in_session";
        public const string MULTIPLAYER_BACKFILL_NOT_FOUND = "multiplayer.backfill_not_found";
        public const string MULTIPLAYER_BACKFILL_UNAVAILABLE = "multiplayer.backfill_unavailable";
        public const string MULTIPLAYER_CANNOT_KICK_HOST = "multiplayer.cannot_kick_host";
        public const string MULTIPLAYER_INVALID_JOIN_CODE = "multiplayer.invalid_join_code";
        public const string MULTIPLAYER_INVALID_JOIN_TOKEN = "multiplayer.invalid_join_token";
        public const string MULTIPLAYER_JOIN_CODE_UNAVAILABLE = "multiplayer.join_code_unavailable";
        public const string MULTIPLAYER_KICKED = "multiplayer.kicked";
        public const string MULTIPLAYER_MAX_PLAYERS_BELOW_SEATED = "multiplayer.max_players_below_seated";
        public const string MULTIPLAYER_MINT_RATE_LIMITED = "multiplayer.mint_rate_limited";
        public const string MULTIPLAYER_NO_OPEN_SEATS = "multiplayer.no_open_seats";
        public const string MULTIPLAYER_NOT_A_PARTICIPANT = "multiplayer.not_a_participant";
        public const string MULTIPLAYER_NOT_HOST = "multiplayer.not_host";
        public const string MULTIPLAYER_SEAT_MINT_LIMIT = "multiplayer.seat_mint_limit";
        public const string MULTIPLAYER_SESSION_CLOSED = "multiplayer.session_closed";
        public const string MULTIPLAYER_SESSION_FULL = "multiplayer.session_full";
        public const string MULTIPLAYER_SESSION_NOT_FOUND = "multiplayer.session_not_found";
        public const string MULTIPLAYER_TARGET_NOT_A_PARTICIPANT = "multiplayer.target_not_a_participant";
        public const string MULTIPLAYER_VERSION_MISMATCH = "multiplayer.version_mismatch";
        public const string NOTIFICATION_TEMPLATE_NOT_FOUND = "notification_template.not_found";
        public const string PARTY_ALREADY_IN_PARTY = "party.already_in_party";
        public const string PARTY_CANNOT_KICK_LEADER = "party.cannot_kick_leader";
        public const string PARTY_FULL = "party.full";
        public const string PARTY_INVALID_INVITE_CODE = "party.invalid_invite_code";
        public const string PARTY_NOT_A_MEMBER = "party.not_a_member";
        public const string PARTY_NOT_FOUND = "party.not_found";
        public const string PARTY_NOT_PARTY_LEADER = "party.not_party_leader";
        public const string PARTY_TARGET_NOT_A_MEMBER = "party.target_not_a_member";
        public const string PAYMENT_PROVIDER_CHECKOUT_FAILED = "payment_provider.checkout_failed";
        public const string PAYMENT_PROVIDER_CREDENTIALS_UNREADABLE = "payment_provider.credentials_unreadable";
        public const string PAYMENT_PROVIDER_PROVIDER_NOT_FOUND = "payment_provider.provider_not_found";
        public const string PAYMENT_PROVIDER_PROVIDER_NOT_SUPPORTED_HERE = "payment_provider.provider_not_supported_here";
        public const string PAYMENT_PROVIDER_RECEIPT_BELONGS_TO_ANOTHER_PLAYER = "payment_provider.receipt_belongs_to_another_player";
        public const string PAYMENT_PROVIDER_RECEIPT_INVALID = "payment_provider.receipt_invalid";
        public const string PAYMENT_PROVIDER_RECEIPT_PENDING = "payment_provider.receipt_pending";
        public const string PAYMENT_PROVIDER_RECEIPT_PRODUCT_MISMATCH = "payment_provider.receipt_product_mismatch";
        public const string PAYMENT_PROVIDER_STORE_CREDENTIALS_REJECTED = "payment_provider.store_credentials_rejected";
        public const string PAYMENT_PROVIDER_STORE_UNAVAILABLE = "payment_provider.store_unavailable";
        public const string PLAYER_ACCOUNT_ALREADY_LINKED = "player.account_already_linked";
        public const string PLAYER_ACCOUNT_NOT_LINKED = "player.account_not_linked";
        public const string PLAYER_APPLE_ACCOUNT_ALREADY_REGISTERED = "player.apple_account_already_registered";
        public const string PLAYER_CANNOT_UNLINK_LAST_CREDENTIAL = "player.cannot_unlink_last_credential";
        public const string PLAYER_DEVICE_ALREADY_REGISTERED = "player.device_already_registered";
        public const string PLAYER_EMAIL_ALREADY_REGISTERED = "player.email_already_registered";
        public const string PLAYER_EXPIRED_TOKEN = "player.expired_token";
        public const string PLAYER_GAME_JWK_NOT_CONFIGURED = "player.game_jwk_not_configured";
        public const string PLAYER_GAME_VERSION_ID_REQUIRED = "player.game_version_id_required";
        public const string PLAYER_GOOGLE_ACCOUNT_ALREADY_REGISTERED = "player.google_account_already_registered";
        public const string PLAYER_INVALID_LINK_REQUEST = "player.invalid_link_request";
        public const string PLAYER_INVALID_LOGIN_CREDENTIALS = "player.invalid_login_credentials";
        public const string PLAYER_INVALID_REFRESH_TOKEN = "player.invalid_refresh_token";
        public const string PLAYER_INVALID_RESET_CODE = "player.invalid_reset_code";
        public const string PLAYER_INVALID_TOKEN = "player.invalid_token";
        public const string PLAYER_INVALID_VERIFICATION_CODE = "player.invalid_verification_code";
        public const string PLAYER_MISSING_TOKEN = "player.missing_token";
        public const string PLAYER_NAME_ALREADY_REGISTERED = "player.name_already_registered";
        public const string PLAYER_NO_EMAIL_ACCOUNT = "player.no_email_account";
        public const string PLAYER_OAUTH_FAILED = "player.oauth_failed";
        public const string PLAYER_PLAYER_NOT_FOUND = "player.player_not_found";
        public const string PLAYER_STEAM_ACCOUNT_ALREADY_REGISTERED = "player.steam_account_already_registered";
        public const string PLAYER_BAN_PLAYER_NOT_FOUND = "player_ban.player_not_found";
        public const string PLAYER_DATA_NOT_FOUND = "player_data.not_found";
        public const string PLAYER_DATA_PLAYER_NOT_FOUND = "player_data.player_not_found";
        public const string PLAYER_INVENTORY_ALREADY_USED = "player_inventory.already_used";
        public const string PLAYER_INVENTORY_INVENTORY_ENTRY_NOT_FOUND = "player_inventory.inventory_entry_not_found";
        public const string PLAYER_INVENTORY_PLAYER_NOT_FOUND = "player_inventory.player_not_found";
        public const string PLAYER_TEMPLATE_NOT_FOUND = "player_template.not_found";
        public const string PLAYER_TEMPLATE_NOT_FOUND_BY_NAME = "player_template.not_found_by_name";
        public const string REQUEST_CONFLICT = "request.conflict";
        public const string REQUEST_FAILED = "request.failed";
        public const string REQUEST_FORBIDDEN = "request.forbidden";
        public const string REQUEST_METHOD_NOT_ALLOWED = "request.method_not_allowed";
        public const string REQUEST_NOT_FOUND = "request.not_found";
        public const string REQUEST_PAYLOAD_TOO_LARGE = "request.payload_too_large";
        public const string REQUEST_RATE_LIMITED = "request.rate_limited";
        public const string REQUEST_UNAUTHORIZED = "request.unauthorized";
        public const string REQUEST_VALIDATION_FAILED = "request.validation_failed";
        public const string SHOP_CURRENCY_NOT_HELD = "shop.currency_not_held";
        public const string SHOP_CURRENCY_TEMPLATE_NOT_FOUND = "shop.currency_template_not_found";
        public const string SHOP_IDEMPOTENCY_KEY_REUSED = "shop.idempotency_key_reused";
        public const string SHOP_INSUFFICIENT_FUNDS = "shop.insufficient_funds";
        public const string SHOP_INVALID_PURCHASE_STATUS = "shop.invalid_purchase_status";
        public const string SHOP_ITEM_NOT_FOR_SALE = "shop.item_not_for_sale";
        public const string SHOP_ITEM_NOT_FOUND = "shop.item_not_found";
        public const string SHOP_MALFORMED_REWARD = "shop.malformed_reward";
        public const string SHOP_NOT_A_REAL_CURRENCY_ITEM = "shop.not_a_real_currency_item";
        public const string SHOP_PACK_GRANTS_NOTHING = "shop.pack_grants_nothing";
        public const string SHOP_PLAYER_MISMATCH = "shop.player_mismatch";
        public const string SHOP_PLAYER_NOT_FOUND = "shop.player_not_found";
        public const string SHOP_PURCHASE_NOT_FOUND = "shop.purchase_not_found";
        public const string SHOP_REAL_CURRENCY_NEEDS_CHECKOUT = "shop.real_currency_needs_checkout";
        public const string SHOP_REAL_CURRENCY_SETTLEMENT_UNAVAILABLE = "shop.real_currency_settlement_unavailable";
        public const string SHOP_REWARD_CURRENCY_NOT_HELD = "shop.reward_currency_not_held";
        public const string SHOP_SHOP_NOT_FOUND = "shop.shop_not_found";
        public const string SHOP_WALLET_NOT_FOUND = "shop.wallet_not_found";
        public const string SHOP_WEBHOOK_PROVIDER_UNKNOWN = "shop.webhook_provider_unknown";
        public const string SHOP_ITEM_SHOP_ITEM_NOT_FOUND = "shop_item.shop_item_not_found";
        public const string SHOP_ITEM_SHOP_NOT_FOUND = "shop_item.shop_not_found";

        /// <summary>The coded error — <c>shop.insufficient_funds</c>, or one of the SDK's own <c>flock.*</c>.</summary>
        public string Code { get; }

        /// <summary>Text safe to log. Not safe to show a player verbatim.</summary>
        public string Message { get; }

        /// <summary>HTTP status, or 0 when the request never reached the server.</summary>
        public long Status { get; }

        /// <summary>What to do about it. Never empty.</summary>
        public string Hint { get; }

        /// <summary>The server's own message, when it sent one; empty otherwise.</summary>
        public string ServerMessage { get; } = string.Empty;

        /// <summary>True when the request reached the server and it answered.</summary>
        public bool ReachedServer { get; }

        /// <summary>True when the same call may well succeed if made again later.</summary>
        public bool IsTransient { get; }

        /// <summary>True when the server refused the call for good: sending it again changes nothing.</summary>
        public bool IsPermanentlyRefused { get; }

        /// <summary>
        /// True when a purchase, a consume or a grant of funds may have gone through even though it failed. Read
        /// the wallet and the inventory before offering the same thing again. True as well when the game cancelled
        /// a call that writes after it was sent. A store purchase's redemption sets it too: leave the store's purchase
        /// unfinished and redeem it again.
        /// </summary>
        public bool OutcomeUnknown { get; }

        /// <summary>One line naming the code, the cause and the fix, for a log.</summary>
        public string Describe() => ToString();

        /// <summary>A failure composed on this side of the boundary.</summary>
        internal FlockError(string code, string message, string hint)
        {
            Code = code;
            Message = message;
            Hint = hint;
        }

        internal FlockError(GodotObject error)
        {
            if (error == null)
            {
                Code = UNKNOWN;
                Message = "The call failed and reported no error.";
                Hint = "Turn on FlockConfig.VerboseLogging and make the call again; the log names what failed.";
                return;
            }

            Code = error.Get("code").AsString();
            Message = error.Get("message").AsString();
            Status = error.Get("status").AsInt64();
            Hint = error.Call("hint").AsString();
            ServerMessage = error.Get("server_message").AsString();
            ReachedServer = error.Call("reached_server").AsBool();
            IsTransient = error.Call("is_transient").AsBool();
            IsPermanentlyRefused = error.Call("is_permanently_refused").AsBool();
            OutcomeUnknown = error.Get("outcome_unknown").AsBool();
        }

        public override string ToString()
        {
            string head = Status > 0 ? $"FlockError({Code}, status={Status}): {Message}"
                                     : $"FlockError({Code}): {Message}";
            return string.IsNullOrEmpty(Hint) ? head : $"{head}\nFix: {Hint}";
        }
    }

    /// <summary>The outcome of a call that carries no value of its own.</summary>
    /// <remarks>
    /// <b>Results, not exceptions.</b> The GDScript surface answers a result for every call and never
    /// raises, so the facade keeps that contract rather than inventing a second one — a failure that
    /// arrives as a return value on one side and a throw on the other is the kind of asymmetry that
    /// makes a mixed-language project hard to reason about. <see cref="Ok"/> is the only success test.
    /// </remarks>
    public class FlockResult
    {
        public bool Ok { get; }

        /// <summary>Null when <see cref="Ok"/> is true.</summary>
        public FlockError Error { get; }

        /// <summary>The error's code, or empty on success. Safe to compare without a null check.</summary>
        public string ErrorCode => Error?.Code ?? string.Empty;

        internal FlockResult(GodotObject result)
        {
            if (result == null)
            {
                Ok = false;
                Error = new FlockError(null);
                return;
            }

            Ok = result.Get("ok").AsBool();
            if (!Ok)
            {
                Error = new FlockError(result.Get("error").AsGodotObject());
            }
        }

        /// <summary>A failure the facade raised itself, without a call having been made.</summary>
        /// <remarks>
        /// Kept as a result rather than an exception for the same reason every other failure is: a
        /// caller has one thing to check, whichever side the problem came from.
        /// </remarks>
        internal static FlockResult Failed(string code, string message, string hint) =>
            new FlockResult(code, message, hint);

        private FlockResult(string code, string message, string hint)
        {
            Ok = false;
            Error = new FlockError(code, message, hint);
        }

        /// <summary>The same outcome, for a result that carries another value.</summary>
        private protected FlockResult(FlockResult source)
        {
            Ok = source.Ok;
            Error = source.Error;
        }

        public override string ToString() => Ok ? "FlockResult(ok)" : $"FlockResult({Error})";
    }

    /// <summary>The outcome of a call that answers a value.</summary>
    public sealed class FlockResult<T> : FlockResult
    {
        /// <summary>The value, or <c>default</c> when the call failed.</summary>
        /// <remarks>
        /// Check <see cref="FlockResult.Ok"/> first. A routine "there is nothing there" — no row for
        /// this player yet, no ban — is a <i>success</i> carrying null on this SDK, not a failure, so
        /// a null value with <c>Ok == true</c> is an answer rather than a fault.
        /// </remarks>
        public T Value { get; }

        internal FlockResult(GodotObject result, System.Func<Variant, T> convert) : base(result)
        {
            if (Ok && result != null && convert != null)
            {
                Value = convert(result.Get("value"));
            }
        }

        /// <summary>The value when the call succeeded, otherwise <paramref name="fallback"/>.</summary>
        public T ValueOr(T fallback) => Ok ? Value : fallback;

        /// <summary><paramref name="source"/>'s outcome carrying <paramref name="value"/>: what generated content classes answer.</summary>
        internal FlockResult(FlockResult source, T value) : base(source)
        {
            Value = Ok ? value : default;
        }
    }
}
