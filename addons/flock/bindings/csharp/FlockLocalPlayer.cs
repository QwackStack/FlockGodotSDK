#nullable disable

using Godot;
using System.Threading;
using System.Threading.Tasks;

namespace Flock
{
    /// <summary>
    /// One of several players signed in at the same time on this machine — for couch and booth games.
    /// Made with <see cref="FlockClient.AddLocalPlayer"/>.
    /// </summary>
    /// <remarks>
    /// <para>Each local player has a sign-in and a connection of their own, so one signing in never changes
    /// who another's calls act for, and the player signed in through <see cref="FlockClient.Auth"/> is not
    /// affected either. Kept in memory only. Their sign-ins are raised on <see cref="Events"/>, not on
    /// <see cref="FlockClient.Events"/>.</para>
    /// <code>
    /// FlockLocalPlayer sara = FlockClient.AddLocalPlayer();
    /// await sara.Auth.LoginWithDeviceAsync("typed-name:sara");
    /// await sara.Commands.UpdatePlayerDataFieldAsync(rowId, "Score", 1200);
    /// await FlockClient.RemoveLocalPlayerAsync(sara);
    /// </code>
    /// </remarks>
    public sealed class FlockLocalPlayer
    {
        internal readonly GodotObject Handle;

        internal FlockLocalPlayer(GodotObject handle)
        {
            Handle = handle;
            Auth = new FlockAuthProvider(handle.Get("auth").AsGodotObject());
            Player = new FlockPlayerProvider(handle.Get("player").AsGodotObject());
            Commands = new FlockCommandProvider(handle.Get("commands").AsGodotObject());
            Leaderboard = new FlockLeaderboardProvider(handle.Get("leaderboard").AsGodotObject());
            Events = new FlockEvents(handle.Get("events").AsGodotObject());
        }

        /// <summary>Signing in, registering, linking and signing out, for this player only.</summary>
        public FlockAuthProvider Auth { get; }

        /// <summary>This player's saved data.</summary>
        public FlockPlayerProvider Player { get; }

        /// <summary>Writing to this player's saved data.</summary>
        public FlockCommandProvider Commands { get; }

        /// <summary>Where this player stands on a board.</summary>
        public FlockLeaderboardProvider Leaderboard { get; }

        /// <summary>This player's own sign-in, sign-out and session events.</summary>
        public FlockEvents Events { get; }

        /// <summary>The signed-in player's id, or empty before they sign in.</summary>
        public string PlayerId => Handle.Call("player_id").AsString();

        /// <summary>Whether this local player is signed in.</summary>
        public bool IsSignedIn => Handle.Call("is_signed_in").AsBool();
    }

    public static partial class FlockClient
    {
        /// <summary>
        /// Adds a player who signs in beside the others on this machine. Sign them in through the returned
        /// player's <see cref="FlockLocalPlayer.Auth"/>. Null before <c>initialize()</c> has succeeded.
        /// </summary>
        public static FlockLocalPlayer AddLocalPlayer()
        {
            GodotObject handle = Client().Call("add_local_player").AsGodotObject();
            return handle == null ? null : new FlockLocalPlayer(handle);
        }

        /// <summary>
        /// Signs <paramref name="localPlayer"/> out and ends them; every later call through them fails with
        /// <c>flock.not_signed_in</c> and a fix. A player already removed is refused with <c>flock.invalid_argument</c>.
        /// </summary>
        public static async Task<FlockResult> RemoveLocalPlayerAsync(
            FlockLocalPlayer localPlayer, CancellationToken cancellationToken = default)
        {
            GodotObject handle = Client().Call("remove_local_player", localPlayer?.Handle).AsGodotObject();
            return new FlockResult(await FlockRequestAwaiter.AwaitAsync(handle, cancellationToken));
        }
    }
}
