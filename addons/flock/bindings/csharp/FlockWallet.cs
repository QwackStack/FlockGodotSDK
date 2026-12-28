#nullable enable annotations

using Godot;

namespace Flock
{
    public sealed partial class FlockWallet
    {
        /// <summary>True when <c>FlockShopProvider.PurchaseAsync</c> can pay for <paramref name="item"/> from this wallet. Always false for a real-money item, which no wallet pays for.</summary>
        // Written by hand: a generated parameter cannot take one of the SDK's own models.
        public bool CanAfford(FlockShopItem? item) =>
            item != null && _handle != null && _handle.Call("can_afford", item.Handle).AsBool();
    }

    public sealed partial class FlockShopItem
    {
        internal GodotObject Handle => _handle;
    }
}
