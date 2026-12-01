using Godot;

namespace Flock
{
    /// <summary>A failed call, as C# sees it.</summary>
    /// <remarks>
    /// A snapshot rather than a live wrapper: the values are read once, when the result is built, so
    /// nothing here depends on the GDScript object still being alive.
    /// </remarks>
    public sealed class FlockError
    {
        /// <summary>The coded error — <c>shop.insufficient_funds</c>, or one of the SDK's own <c>flock.*</c>.</summary>
        public string Code { get; }

        /// <summary>Text safe to log. Not safe to show a player verbatim.</summary>
        public string Message { get; }

        /// <summary>HTTP status, or 0 when the request never reached the server.</summary>
        public long Status { get; }

        /// <summary>What to do about it. Never empty for a failure the SDK reports, where a code with no advice of its own gets the advice for its kind; a failure the C# layer makes itself (no config resource) carries its fix in <see cref="Message"/>.</summary>
        public string Hint { get; }

        /// <summary>A failure composed on this side of the boundary.</summary>
        internal FlockError(string code, string message)
        {
            Code = code;
            Message = message;
            Hint = string.Empty;
        }

        internal FlockError(GodotObject error)
        {
            if (error == null)
            {
                Code = "flock.unknown";
                Message = "The call failed and reported no error.";
                Hint = string.Empty;
                return;
            }

            Code = error.Get("code").AsString();
            Message = error.Get("message").AsString();
            Status = error.Get("status").AsInt64();
            Hint = error.Call("hint").AsString();
        }

        public override string ToString()
        {
            string head = Status > 0 ? $"FlockError({Code}, status={Status}): {Message}"
                                     : $"FlockError({Code}): {Message}";
            return string.IsNullOrEmpty(Hint) ? head : $"{head}\nFix: {Hint}";
        }
    }

    /// <summary>The outcome of a call that carries no value of its own.</summary>
    /// <remarks>
    /// <b>Results, not exceptions.</b> The GDScript surface answers a result for every call and never
    /// raises, so the facade keeps that contract rather than inventing a second one — a failure that
    /// arrives as a return value on one side and a throw on the other is the kind of asymmetry that
    /// makes a mixed-language project hard to reason about. <see cref="Ok"/> is the only success test.
    /// </remarks>
    public class FlockResult
    {
        public bool Ok { get; }

        /// <summary>Null when <see cref="Ok"/> is true.</summary>
        public FlockError Error { get; }

        /// <summary>The error's code, or empty on success. Safe to compare without a null check.</summary>
        public string ErrorCode => Error?.Code ?? string.Empty;

        internal FlockResult(GodotObject result)
        {
            if (result == null)
            {
                Ok = false;
                Error = new FlockError(null);
                return;
            }

            Ok = result.Get("ok").AsBool();
            if (!Ok)
            {
                Error = new FlockError(result.Get("error").AsGodotObject());
            }
        }

        /// <summary>A failure the facade raised itself, without a call having been made.</summary>
        /// <remarks>
        /// Kept as a result rather than an exception for the same reason every other failure is: a
        /// caller has one thing to check, whichever side the problem came from.
        /// </remarks>
        internal static FlockResult Failed(string code, string message) =>
            new FlockResult(code, message);

        private FlockResult(string code, string message)
        {
            Ok = false;
            Error = new FlockError(code, message);
        }

        /// <summary>The same outcome, for a result that carries another value.</summary>
        private protected FlockResult(FlockResult source)
        {
            Ok = source.Ok;
            Error = source.Error;
        }

        public override string ToString() => Ok ? "FlockResult(ok)" : $"FlockResult({Error})";
    }

    /// <summary>The outcome of a call that answers a value.</summary>
    public sealed class FlockResult<T> : FlockResult
    {
        /// <summary>The value, or <c>default</c> when the call failed.</summary>
        /// <remarks>
        /// Check <see cref="FlockResult.Ok"/> first. A routine "there is nothing there" — no row for
        /// this player yet, no ban — is a <i>success</i> carrying null on this SDK, not a failure, so
        /// a null value with <c>Ok == true</c> is an answer rather than a fault.
        /// </remarks>
        public T Value { get; }

        internal FlockResult(GodotObject result, System.Func<Variant, T> convert) : base(result)
        {
            if (Ok && result != null && convert != null)
            {
                Value = convert(result.Get("value"));
            }
        }

        /// <summary><paramref name="source"/>'s outcome carrying <paramref name="value"/>: what generated content classes answer.</summary>
        internal FlockResult(FlockResult source, T value) : base(source)
        {
            Value = Ok ? value : default;
        }
    }
}
