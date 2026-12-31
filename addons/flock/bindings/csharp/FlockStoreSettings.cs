#nullable enable annotations

using System;
using Godot;

namespace Flock
{
    /// <summary>
    /// How <see cref="FlockStoreProvider.StartAsync"/> takes real money on a web page. Every setting can be left as it
    /// is, and none changes anything on Android, where the player pays in Google Play.
    /// </summary>
    /// <remarks>
    /// <code>
    /// await FlockClient.Store.StartAsync(new FlockStoreSettings { ReturnUrl = "https://example.com/thanks" });
    /// </code>
    /// <para>Hand-written rather than generated: the game builds it, where every generated model arrives
    /// in an answer. Mirrors <c>addons/flock/models/store_settings.gd</c>; keep the two in step.</para>
    /// </remarks>
    public sealed class FlockStoreSettings
    {
        /// <summary>The web gateway to pay through (<see cref="FlockShopItem.PAYMENT_PROVIDER_STRIPE"/>,
        /// <see cref="FlockShopItem.PAYMENT_PROVIDER_TAP"/> or <see cref="FlockShopItem.PAYMENT_PROVIDER_MOYASAR"/>).
        /// Empty uses the game's one active gateway; name one when several are active.</summary>
        public string PaymentProvider { get; set; } = "";

        /// <summary>Where the player's browser goes after paying. Set a page of your own: empty sends the player to
        /// Flock's dashboard site.</summary>
        public string ReturnUrl { get; set; } = "";

        /// <summary>Where the player's browser goes after giving up. Empty uses <see cref="ReturnUrl"/>, and Tap always does.</summary>
        public string CancelUrl { get; set; } = "";

        /// <summary>Opens the payment page, given its address. Null opens it in the player's browser. In a Web game the browser
        /// blocks a page opened too long after the player's click: show a button that opens it instead.</summary>
        public Action<string>? OpenPaymentPage { get; set; }

        /// <summary>How often the checkout of a waiting purchase call is read in its first hour, in seconds. Zero or
        /// less reads every 3 seconds. One no call waits for is read once a minute.</summary>
        public double CheckEverySeconds { get; set; } = 3.0;

        /// <summary>The GDScript settings these hold; null stays null.</summary>
        internal static Variant ToVariant(FlockStoreSettings? settings)
        {
            if (settings == null)
            {
                return default;
            }
            GodotObject made = GD.Load<GDScript>("res://addons/flock/models/store_settings.gd").New().AsGodotObject();
            made.Set("payment_provider", settings.PaymentProvider ?? "");
            made.Set("return_url", settings.ReturnUrl ?? "");
            made.Set("cancel_url", settings.CancelUrl ?? "");
            made.Set("check_every_seconds", settings.CheckEverySeconds);
            if (settings.OpenPaymentPage != null)
            {
                made.Set("open_payment_page", Callable.From(settings.OpenPaymentPage));
            }
            return made;
        }
    }

    public sealed partial class FlockStoreProvider
    {
        /// <summary>The price of <paramref name="item"/> to show the player: "SAR 4.59" for real money, which
        /// <see cref="FlockShopItem.Price"/> counts in the currency's smallest unit, and "250 Gold" for a game
        /// currency. Empty for null. On Android a real-money price is Google Play's own, empty until Google Play answered.</summary>
        // Written by hand: a generated parameter cannot take one of the SDK's own models.
        public string GetPriceText(FlockShopItem? item) =>
            item == null ? "" : _provider.Call("get_price_text", item.Handle).AsString();
    }
}
