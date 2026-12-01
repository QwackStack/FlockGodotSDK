using Godot;
using System;

namespace Flock
{
    /// <summary>
    /// The two conversions every generated accessor needs.
    /// </summary>
    /// <remarks>
    /// Hand-written on purpose: the generator emits call sites, not policy, and what "absent" means is
    /// policy. Keeping it here means a change to that rule lands in one place rather than in several
    /// hundred generated lines.
    /// </remarks>
    internal static class FlockConvert
    {
        /// <summary>
        /// Wraps a model a call answered, or null when there is genuinely nothing there.
        /// </summary>
        /// <remarks>
        /// <b>Null is an answer on this SDK, not a fault.</b> A player with no row against a template,
        /// a player with no ban — both are ordinary states the server reports as a successful null. A
        /// wrapper built around nothing would report empty strings and zeroes as though they were data,
        /// which is the one reading a caller must never be given.
        /// </remarks>
        internal static T Model<T>(Variant value, Func<GodotObject, T> build) where T : class
        {
            GodotObject handle = value.AsGodotObject();
            return handle == null ? null : build(handle);
        }

        /// <summary>A whole number the server may leave out: null when it did.</summary>
        internal static long? NullableLong(Variant value) =>
            value.VariantType == Variant.Type.Nil ? null : value.AsInt64();

        /// <summary>A number the server may leave out: null when it did.</summary>
        internal static double? NullableDouble(Variant value) =>
            value.VariantType == Variant.Type.Nil ? null : value.AsDouble();

        /// <summary>Wraps every element of an array a call answered. Never null; empty when there is nothing.</summary>
        internal static T[] Array<T>(Variant value, Func<GodotObject, T> build) where T : class
        {
            Godot.Collections.Array items = value.AsGodotArray();
            if (items == null)
            {
                return System.Array.Empty<T>();
            }

            T[] output = new T[items.Count];
            for (int i = 0; i < items.Count; i++)
            {
                GodotObject handle = items[i].AsGodotObject();
                output[i] = handle == null ? null : build(handle);
            }
            return output;
        }
    }
}
