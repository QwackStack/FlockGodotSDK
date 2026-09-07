#nullable disable

namespace Flock
{
    /// <summary>Builds the <c>window</c> key a leaderboard read is scoped to.</summary>
    /// <remarks>
    /// <para>
    /// A window key is not a board's <c>WINDOW_TYPE_*</c>. Those describe how a board buckets its
    /// scores and are never sent; this is which bucket to read, and the two vocabularies share no
    /// values.
    /// </para>
    /// <para>
    /// Worth using rather than typing the key by hand: a window the board has never heard of answers
    /// 200 with an empty board rather than an error, so a typo reads as "nobody has scored yet" —
    /// plausible enough that nothing looks wrong.
    /// </para>
    /// <para>
    /// Hand-written rather than generated, and deliberately so. The generator wraps a model around
    /// the GodotObject a response carried and reaches its statics through that handle, which is right
    /// for every model that arrives on the wire. This one never does — it is a namespace, not a
    /// value — so a generated wrapper would expose methods no caller could ever obtain a handle for.
    /// It is also pure string logic, so hand-written costs no interop at all. Mirrors
    /// <c>addons/flock/models/leaderboard_window.gd</c>; keep the two in step.
    /// </para>
    /// </remarks>
    public static class FlockLeaderboardWindow
    {
        /// <summary>
        /// The board's live window: all-time, the current week, or the current season, depending on
        /// how the board buckets. Sent as nothing at all — the server resolves it and echoes what it
        /// chose back on <see cref="FlockStandings.Window"/>.
        /// </summary>
        public const string LIVE = "";

        /// <summary>One finished season on a seasonal board.</summary>
        /// <param name="seasonId">The season's id. Empty answers <see cref="LIVE"/> rather than the
        /// malformed <c>"season:"</c>, which would read as an empty board rather than as a mistake.</param>
        /// <remarks>The id has to come from outside this SDK: no client route exposes a season or lists
        /// them. Reading the live season needs no id at all — that is <see cref="LIVE"/>.</remarks>
        public static string Season(string seasonId) =>
            string.IsNullOrEmpty(seasonId) ? LIVE : "season:" + seasonId;

        /// <summary>A raw period key, sent verbatim — e.g. <c>"2026-W31"</c> on a weekly board.</summary>
        /// <remarks>For a key the SDK has no constructor for. The server's key space is open, so this
        /// is the escape hatch rather than a gap.</remarks>
        public static string Period(string periodKey) => periodKey;
    }
}
