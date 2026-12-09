using Godot;
using System;
using System.Threading;

namespace Flock
{
    /// <summary>
    /// The conversions every generated accessor needs.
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

        /// <summary>
        /// A signal handler that raises <paramref name="raise"/> on <paramref name="owner"/> while it lives,
        /// and never keeps it alive.
        /// </summary>
        /// <remarks>
        /// A long-lived object's signal holds its handler. A handler holding the wrapper, which holds the
        /// object, is a loop the garbage collector cannot see across: the object would never be freed,
        /// and a session the game dropped would keep its seat. GDScript signals do not keep their object
        /// alive either.
        /// </remarks>
        internal static Callable Weakly<T>(T owner, Action<T> raise) where T : class
        {
            WeakReference<T> weak = new WeakReference<T>(owner);
            return Callable.From(() =>
            {
                if (weak.TryGetTarget(out T target))
                {
                    raise(target);
                }
            });
        }

        /// <summary>
        /// Raises an event's handlers one at a time, as Godot runs each connection of a signal: a handler that
        /// throws is logged and the others still run, and a handler that is a method of a node (or another Godot
        /// object) that was freed is dropped from the event for good.
        /// </summary>
        /// <remarks>
        /// The SDK's objects outlive scenes: a lobby screen's handler would otherwise run on a freed node, throw,
        /// and stop every handler after it. Godot drops a freed object's methods from its own signals the same way.
        /// </remarks>
        internal static void Raise<T>(ref T handlers, Action<T> call) where T : Delegate
        {
            T original = handlers;
            if (original == null)
            {
                return;
            }
            Delegate live = original;
            foreach (Delegate handler in original.GetInvocationList())
            {
                if (handler.Target is GodotObject target && !GodotObject.IsInstanceValid(target))
                {
                    live = Delegate.Remove(live, handler);
                    continue;
                }
                try
                {
                    call((T)handler);
                }
                catch (Exception exception)
                {
                    GD.PushError(exception.ToString());
                }
            }
            if (!ReferenceEquals(live, original))
            {
                // As `-=` does, so a handler added meanwhile on another thread is kept.
                Interlocked.CompareExchange(ref handlers, (T)live, original);
            }
        }

        /// <summary>As <see cref="Weakly{T}(T, Action{T})"/>, for a signal carrying one value.</summary>
        internal static Callable Weakly<T>(T owner, Action<T, Variant> raise) where T : class
        {
            WeakReference<T> weak = new WeakReference<T>(owner);
            return Callable.From((Variant value) =>
            {
                if (weak.TryGetTarget(out T target))
                {
                    raise(target, value);
                }
            });
        }
    }
}
