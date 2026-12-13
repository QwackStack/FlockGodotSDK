#nullable enable annotations

using Godot;

namespace Flock
{
    /// <summary>
    /// How a session is set up: whether anyone may find and join it, whether it takes new players,
    /// the two labels players filter on, its seats and the game's own data. Passed to
    /// <see cref="FlockMultiplayerProvider.HostSessionAsync"/>, <see cref="FlockMultiplayerProvider.QuickJoinAsync"/>,
    /// <see cref="FlockParty.HostSessionAsync"/> and the host's <see cref="FlockMultiplayerSession.UpdateAsync"/>.
    /// </summary>
    /// <remarks>
    /// <para><b>Every member starts as null</b>, which means "the server's default" when hosting and
    /// "unchanged" in <see cref="FlockMultiplayerSession.UpdateAsync"/>: set only what the call should change.</para>
    /// <code>
    /// var settings = new FlockMultiplayerSessionSettings { Public = true, Mode = "duel", Map = "dunes", MaxPlayers = 4 };
    /// var result = await FlockClient.MultiplayerService.HostSessionAsync(settings);
    /// </code>
    /// <para>Hand-written rather than generated: the game builds it, where every generated model arrives
    /// in an answer. Mirrors <c>addons/flock/models/multiplayer_session_settings.gd</c>; keep the two in step.</para>
    /// </remarks>
    public sealed class FlockMultiplayerSessionSettings
    {
        /// <summary>True lists the session in <see cref="FlockMultiplayerProvider.BrowseSessionsAsync"/>, lets any
        /// player join it by its id or with <see cref="FlockMultiplayerProvider.QuickJoinAsync"/>, and lets every
        /// seated player read its join code. False keeps it private (the default when hosting).</summary>
        public bool? Public { get; set; }

        /// <summary>False closes the session to new players: no one joins it by code, by id or with quick join.
        /// True opens it again (the default when hosting).</summary>
        public bool? OpenToNewPlayers { get; set; }

        /// <summary>Up to 32 characters: a label players filter on, such as the game's mode. Spaces around it
        /// are dropped; an empty one clears it in an update.</summary>
        public string? Mode { get; set; }

        /// <summary>Up to 64 characters: a second label players filter on, such as the map's name. Spaces
        /// around it are dropped; an empty one clears it in an update.</summary>
        public string? Map { get; set; }

        /// <summary>How many players the session seats, 2 to 16. An update cannot set it below the players
        /// already seated.</summary>
        public long? MaxPlayers { get; set; }

        /// <summary>The game's own data on the session (comfortably under 4 KB as JSON). In an update it
        /// replaces all of the old data; an empty one clears it.</summary>
        public Godot.Collections.Dictionary? Data { get; set; }

        /// <summary>When hosting or quick-joining only: true (the default) keeps out players on another game version;
        /// false lets every version join. An update refuses it: a session keeps the choice it was hosted with.</summary>
        public bool? SameVersionOnly { get; set; }

        /// <summary>The GDScript settings these hold, with only the members set; null stays null.</summary>
        internal static Variant ToVariant(FlockMultiplayerSessionSettings? settings)
        {
            if (settings == null)
            {
                return default;
            }
            GodotObject made = GD.Load<GDScript>("res://addons/flock/models/multiplayer_session_settings.gd").New().AsGodotObject();
            if (settings.Public.HasValue)
            {
                made.Set("public", settings.Public.Value);
            }
            if (settings.OpenToNewPlayers.HasValue)
            {
                made.Set("open_to_new_players", settings.OpenToNewPlayers.Value);
            }
            if (settings.Mode != null)
            {
                made.Set("mode", settings.Mode);
            }
            if (settings.Map != null)
            {
                made.Set("map", settings.Map);
            }
            if (settings.MaxPlayers.HasValue)
            {
                made.Set("max_players", settings.MaxPlayers.Value);
            }
            if (settings.Data != null)
            {
                made.Set("data", settings.Data);
            }
            if (settings.SameVersionOnly.HasValue)
            {
                made.Set("same_version_only", settings.SameVersionOnly.Value);
            }
            return made;
        }
    }
}
