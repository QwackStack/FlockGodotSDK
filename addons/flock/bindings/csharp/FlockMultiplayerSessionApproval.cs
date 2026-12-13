#nullable enable

using Godot;
using System;
using System.Threading.Tasks;

namespace Flock
{
    public sealed partial class FlockMultiplayerSession
    {
        private Func<long, string, Task<string?>>? _approveJoiningPlayer;

        /// <summary>The host game's own check of a player joining through <see cref="StartMultiplayerAsync"/>, run once
        /// Flock has verified the player's join token: called with the player's peer id and Flock player id, it
        /// answers null to let the player in, or a reason to refuse (empty refuses without one), which the player's
        /// <see cref="StartMultiplayerAsync"/> quotes. It may await: the player is held meanwhile, for up to 9 seconds
        /// from connecting, after which the player is refused and the host logs a warning. A check that throws
        /// refuses, with a warning. Null lets every verified player in. Read on the host only; set it before
        /// <see cref="StartMultiplayerAsync"/>.</summary>
        /// <remarks>
        /// <code>
        /// session.ApproveJoiningPlayer = async (peerId, playerId) =>
        ///     await IsBannedAsync(playerId) ? "You are banned from this lobby." : null;
        /// </code>
        /// <para>Hand-written rather than generated: a Godot <c>Callable</c> answers at once, and this check may
        /// wait. The SDK awaits the signal it hands back.</para>
        /// </remarks>
        public Func<long, string, Task<string?>>? ApproveJoiningPlayer
        {
            get => _approveJoiningPlayer;
            set
            {
                _approveJoiningPlayer = value;
                Func<long, string, Task<string?>>? check = value;
                _handle?.Set("approve_joining_player", check == null
                    ? new Callable()
                    : Callable.From((long peerId, string playerId) => Ask(check, peerId, playerId)));
            }
        }

        // The SDK awaits what the check returns: a signal, raised once the C# check has answered.
        private static Variant Ask(Func<long, string, Task<string?>> check, long peerId, string playerId)
        {
            var waiter = new RefCounted();
            waiter.AddUserSignal("answered", new Godot.Collections.Array
            {
                new Godot.Collections.Dictionary { { "name", "answer" } },
            });
            Answer(check, peerId, playerId, waiter);
            return new Signal(waiter, "answered");
        }

        private static async void Answer(Func<long, string, Task<string?>> check, long peerId, string playerId, RefCounted waiter)
        {
            Variant answer;
            try
            {
                string? reason = await check(peerId, playerId);
                answer = reason == null ? Variant.From(true) : reason.Length == 0 ? Variant.From(false) : Variant.From(reason);
            }
            catch (Exception exception)
            {
                GD.PushWarning($"[Flock] ApproveJoiningPlayer threw ({exception.GetType().Name}: {exception.Message}), so the "
                    + "player was refused. Catch what the check can throw, and answer null to let the player in or a reason to refuse.");
                answer = new Variant(); // not an answer: refused as the host's check failing, not as the game's refusal
            }
            // Raised on a later frame: a check that answered at once would otherwise raise it before the SDK awaits it.
            Callable.From(() => waiter.EmitSignal("answered", answer)).CallDeferred();
        }
    }
}
