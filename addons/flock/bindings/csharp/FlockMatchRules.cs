#nullable enable annotations

using Godot;
using System.Collections.Generic;

namespace Flock
{
    /// <summary>
    /// What a search is matched on, for a queue whose rules match players by region or skill (set on the
    /// queue in the Flock dashboard), and the game's own data on the search (<see cref="Attributes"/>). Passed to <see cref="FlockMultiplayerProvider.FindMatchAsync"/> and
    /// <see cref="FlockParty.FindMatchAsync"/>.
    /// </summary>
    /// <remarks>
    /// <para><b>Only what is set is sent.</b> A queue that matches by region needs a <see cref="Region"/> for every
    /// player, and one that matches by skill a <see cref="Skill"/>: a search without it is refused with
    /// <c>matchmaking.search_input_required</c>. A value out of range is refused before sending.</para>
    /// <code>
    /// var rules = new FlockMatchRules { Region = "eu-west", Skill = 1450 };
    /// rules.Pings = new Dictionary&lt;string, long&gt; { { "eu-west", 32 }, { "us-east", 95 } };
    /// var result = await FlockClient.MultiplayerService.FindMatchAsync("ranked", rules);
    /// </code>
    /// <para><b>A party.</b> The leader's values count for every member; <see cref="SetForMember"/> gives a member
    /// values of their own.</para>
    /// <para>Hand-written rather than generated: the game builds it, where every generated model arrives
    /// in an answer. Mirrors <c>addons/flock/models/match_rules.gd</c>; keep the two in step.</para>
    /// </remarks>
    public sealed class FlockMatchRules
    {
        private readonly Dictionary<string, FlockMatchRules> _members = new Dictionary<string, FlockMatchRules>();

        /// <summary>The player's region, as the game names it: up to 32 characters, letter case included (spaces
        /// around it are dropped). Null or empty sends none.</summary>
        public string? Region { get; set; }

        /// <summary>The player's skill on the game's own scale, within -1,000,000,000 to 1,000,000,000; null sends
        /// none. A party counts as its members' average.</summary>
        public double? Skill { get; set; }

        /// <summary>Region name to the round trip the game measured to that region, in whole milliseconds (0 to
        /// 60,000), for up to 32 regions. Null or empty sends none.</summary>
        public IDictionary<string, long>? Pings { get; set; }

        /// <summary>The game's own data on the search, which the server keeps with it and never reads (comfortably
        /// under 4 KB as JSON). Null or empty sends none. A party's search carries the leader's: a member's own rules
        /// carry none.</summary>
        public Godot.Collections.Dictionary? Attributes { get; set; }

        /// <summary>For a party's search: matches the member <paramref name="playerId"/> on <paramref name="rules"/>
        /// instead of these, value by value, so what <paramref name="rules"/> leaves unset stays this object's (the
        /// leader's). Null takes the member back to these values.</summary>
        public void SetForMember(string playerId, FlockMatchRules? rules)
        {
            if (rules == null)
            {
                _members.Remove(playerId);
            }
            else
            {
                _members[playerId] = rules;
            }
        }

        /// <summary>The GDScript rules these hold, with only the values set; null stays null.</summary>
        internal static Variant ToVariant(FlockMatchRules? rules) => ToVariant(rules, 0);

        // Two levels at most: a member's own members are refused by the SDK anyway, and rules
        // that hold themselves would otherwise never finish converting.
        private static Variant ToVariant(FlockMatchRules? rules, long depth)
        {
            if (rules == null)
            {
                return default;
            }
            GodotObject made = GD.Load<GDScript>("res://addons/flock/models/match_rules.gd").New().AsGodotObject();
            if (!string.IsNullOrEmpty(rules.Region))
            {
                made.Set("region", rules.Region);
            }
            if (rules.Skill.HasValue)
            {
                made.Set("skill", rules.Skill.Value);
            }
            if (rules.Pings != null)
            {
                var pings = new Godot.Collections.Dictionary();
                foreach (KeyValuePair<string, long> ping in rules.Pings)
                {
                    pings[ping.Key] = ping.Value;
                }
                made.Set("pings", pings);
            }
            if (rules.Attributes != null)
            {
                made.Set("attributes", rules.Attributes);
            }
            if (depth < 2)
            {
                foreach (KeyValuePair<string, FlockMatchRules> member in rules._members)
                {
                    made.Call("set_for_member", member.Key, ToVariant(member.Value, depth + 1));
                }
            }
            return made;
        }
    }
}
