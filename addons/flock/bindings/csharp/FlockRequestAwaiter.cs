using Godot;
using System.Threading;
using System.Threading.Tasks;

namespace Flock
{
    /// <summary>
    /// Turns a GDScript <c>FlockRequest</c> handle into something C# can await.
    /// </summary>
    /// <remarks>
    /// <para>
    /// This is the whole reason the SDK returns a handle object per call instead of being written as
    /// bare GDScript coroutines. A coroutine that suspends returns a <c>GDScriptFunctionState</c>;
    /// one that returns before it ever awaits returns the bare value. From here those are two
    /// different types for the same method, decided at runtime by whether a cache was warm — and
    /// <c>ToSignal</c> throws on the second. The handle is the same object either way.
    /// </para>
    /// <para>
    /// <b>The handle never emits on the same frame it was created.</b> Completion is always deferred,
    /// which is what makes the pattern below safe: the await is registered before the signal can
    /// possibly fire, even for a call that failed a guard and was "done" before it returned. Do not
    /// insert an await between creating the handle and awaiting it.
    /// </para>
    /// </remarks>
    internal static class FlockRequestAwaiter
    {
        /// <summary>Waits for a handle to complete and hands back the raw GDScript FlockResult.</summary>
        /// <remarks>
        /// <para>
        /// <b>Cancelling asks the SDK to abandon the call; it does not undo anything.</b> A cancelled
        /// request completes with <c>flock.cancelled</c> like any other failure, so a caller has one
        /// shape to handle rather than a result and an exception. In-flight network work is not
        /// guaranteed to stop, and a mutation the server has already accepted still happened.
        /// </para>
        /// <para>
        /// The registration is disposed on the way out, so a long-lived token does not accumulate a
        /// callback per request made with it.
        /// </para>
        /// </remarks>
        internal static async Task<GodotObject> AwaitAsync(
            GodotObject handle, CancellationToken cancellationToken = default)
        {
            if (handle == null)
            {
                return null;
            }

            // Registered before the await, and safe to: the handle never emits on the frame it was
            // created, so cancelling here still reaches a request that has not completed.
            using CancellationTokenRegistration registration = cancellationToken.CanBeCanceled
                ? cancellationToken.Register(() =>
                {
                    // Deferred: a timed cancel (CancelAfter) runs this on a timer thread, and the
                    // handle may only be completed on the main thread.
                    if (GodotObject.IsInstanceValid(handle))
                    {
                        handle.CallDeferred("cancel");
                    }
                })
                : default;

            Variant[] emitted = await handle.ToSignal(handle, "completed");
            return emitted.Length > 0 ? emitted[0].AsGodotObject() : null;
        }
    }
}
