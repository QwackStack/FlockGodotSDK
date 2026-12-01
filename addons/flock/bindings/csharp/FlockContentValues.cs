using Godot;
using System;
using System.Collections;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace Flock
{
    /// <summary>A class generated from the game's dashboard content.</summary>
    internal interface IFlockContent
    {
        Godot.Collections.Dictionary ToDictionary();
    }

    /// <summary>
    /// What the C# classes generated from a game's dashboard content call at runtime.
    /// </summary>
    /// <remarks>
    /// <para>A game does not call this itself: <b>Project &gt; Tools &gt; Flock &gt; Generate content code</b>
    /// writes the classes, and they read and write their members through here. Internal, because the
    /// generated classes compile into the game's own assembly, beside this file.</para>
    /// <para><b>Reads never fail.</b> A member that was not authored, or holds a value of another type, keeps
    /// its type's empty value (0, "", false), or null when the dashboard declares it may be null.</para>
    /// </remarks>
    internal static class FlockContentValues
    {
        internal static FlockResult<TOut> Map<TIn, TOut>(FlockResult<TIn> result, Func<TIn, TOut> convert)
            where TIn : class where TOut : class =>
            new FlockResult<TOut>(result, result.Ok && result.Value != null ? convert(result.Value) : null);

        /// <summary>Writes a whole row back. Every declared field goes out: the server refuses a write that leaves one out.</summary>
        internal static Task<FlockResult<FlockCommandResult>> SaveAsync(
            string playerDataId, Godot.Collections.Dictionary fields, CancellationToken cancellationToken)
        {
            if (string.IsNullOrEmpty(playerDataId))
            {
                return Task.FromResult(new FlockResult<FlockCommandResult>(FlockResult.Failed(
                    FlockError.INVALID_ARGUMENT,
                    "This has no player data row to save to.",
                    "Read it with FetchMineAsync() first, then change and save it."),
                    null));
            }
            return FlockClient.Player.UpdatePlayerDataAsync(playerDataId, fields, cancellationToken);
        }

        internal static Godot.Collections.Dictionary FieldsOf(Variant values) =>
            values.VariantType == Variant.Type.Dictionary ? values.AsGodotDictionary() : new Godot.Collections.Dictionary();

        internal static Variant Get(Godot.Collections.Dictionary fields, string name) =>
            fields.TryGetValue(name, out Variant value) ? value : default;

        // Every JSON number arrives as a float, so an integer field is read from either.
        internal static long? ToNullableLong(Variant value) => value.VariantType switch
        {
            Variant.Type.Int => value.AsInt64(),
            Variant.Type.Float => (long)value.AsDouble(),
            _ => null,
        };

        internal static long ToLong(Variant value) => ToNullableLong(value) ?? 0;

        internal static double? ToNullableDouble(Variant value) => value.VariantType switch
        {
            Variant.Type.Int => value.AsInt64(),
            Variant.Type.Float => value.AsDouble(),
            _ => null,
        };

        internal static double ToDouble(Variant value) => ToNullableDouble(value) ?? 0.0;

        internal static bool? ToNullableBool(Variant value) =>
            value.VariantType == Variant.Type.Bool ? value.AsBool() : null;

        internal static bool ToBool(Variant value) => ToNullableBool(value) ?? false;

        /// <summary>Text and dates. A date stays the text the server sent; nothing is parsed.</summary>
        internal static string ToNullableText(Variant value) =>
            value.VariantType == Variant.Type.String ? value.AsString() : null;

        internal static string ToText(Variant value) => ToNullableText(value) ?? string.Empty;

        internal static Variant AsReceived(Variant value) => value;

        internal static List<T> ToList<T>(Variant value, Func<Variant, T> readEntry)
        {
            var list = new List<T>();
            if (value.VariantType == Variant.Type.Array)
            {
                foreach (Variant entry in value.AsGodotArray())
                {
                    list.Add(readEntry(entry));
                }
            }
            return list;
        }

        /// <summary>A dictionary keyed by text. The keys are the author's own, kept exactly as written.</summary>
        internal static Dictionary<string, T> ToMap<T>(Variant value, Func<Variant, T> readEntry)
        {
            var map = new Dictionary<string, T>();
            if (value.VariantType == Variant.Type.Dictionary)
            {
                foreach (KeyValuePair<Variant, Variant> pair in value.AsGodotDictionary())
                {
                    map[pair.Key.AsString()] = readEntry(pair.Value);
                }
            }
            return map;
        }

        /// <summary><paramref name="read"/> applied to <paramref name="value"/>, or null when the dashboard sent null.</summary>
        internal static T OrNull<T>(Variant value, Func<Variant, T> read) where T : class =>
            value.VariantType == Variant.Type.Nil ? null : read(value);

        /// <summary>What a scalar member writes back: the member, unless the row held a value it could not read and
        /// the game has not changed it since.</summary>
        /// <remarks>A save then sends what the row held rather than the empty value read in its place, so a field
        /// whose type changed in the dashboard keeps the player's data.</remarks>
        internal static Variant Kept(object member, Variant received, string declared)
        {
            bool nullable = declared.Trim().EndsWith("?");
            string type = declared.Trim().TrimEnd('?').Trim().ToLowerInvariant();
            object empty = nullable ? null : type switch
            {
                "integer" or "int" => 0L,
                "float" => 0.0,
                "boolean" => false,
                _ => string.Empty,
            };
            bool readable = type switch
            {
                "integer" or "int" or "float" => received.VariantType is Variant.Type.Int or Variant.Type.Float,
                "boolean" => received.VariantType == Variant.Type.Bool,
                _ => received.VariantType == Variant.Type.String,
            };
            if (received.VariantType == Variant.Type.Nil || !Equals(member, empty) || readable)
            {
                return ToWire(member);
            }
            return received;
        }

        /// <summary>A member as the server takes it: a nested object becomes its fields, a list or dictionary is converted entry by entry.</summary>
        internal static Variant ToWire(object value)
        {
            switch (value)
            {
                case null:
                    return default;
                case Variant variant:
                    return variant;
                case IFlockContent content:
                    return content.ToDictionary();
                case string text:
                    return text;
                case long number:
                    return number;
                case double number:
                    return number;
                case bool flag:
                    return flag;
                case IDictionary map:
                    var dictionary = new Godot.Collections.Dictionary();
                    foreach (DictionaryEntry entry in map)
                    {
                        dictionary[(string)entry.Key] = ToWire(entry.Value);
                    }
                    return dictionary;
                case IEnumerable list:
                    var array = new Godot.Collections.Array();
                    foreach (object entry in list)
                    {
                        array.Add(ToWire(entry));
                    }
                    return array;
            }
            throw new ArgumentException($"A generated member holds a {value.GetType()}, which has no server form. "
                + "Keep members to the types the generated class declares: long, double, bool, string, a nested class, a List or a Dictionary.");
        }
    }
}
