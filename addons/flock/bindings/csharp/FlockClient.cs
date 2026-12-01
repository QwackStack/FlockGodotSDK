using Godot;

namespace Flock
{
    /// <summary>
    /// The C# way into the SDK.
    /// </summary>
    /// <remarks>
    /// <para>
    /// <b>A facade over the one GDScript client, not a second client.</b> There is exactly one session,
    /// one token store, one cache and one offline queue in the process, and they live on the
    /// <c>Flock</c> autoload. A native C# client would mean two of each — two bearer tokens, two
    /// answers to "who is the player", two writers at the same cache paths — which is a correctness
    /// problem rather than duplication. A Godot C# project is almost never pure C# anyway: plugins and
    /// tool scripts are GDScript, so both languages share one process.
    /// </para>
    /// <para>
    /// The autoload initializes itself from <c>res://flock_config.tres</c>; to do it by hand, call
    /// <c>FlockClient.Initialize()</c> or <c>FlockClient.Initialize(config)</c>. The provider properties
    /// live in the generated half of this class.
    /// </para>
    /// <code>
    /// FlockResult&lt;FlockAuthInfo&gt; signedIn = await FlockClient.Auth.SignInWithEmailAsync(email, password);
    /// if (!signedIn.Ok)
    ///     GD.PrintErr(signedIn.Error);
    /// </code>
    /// </remarks>
    public static partial class FlockClient
    {
        private const string AutoloadPath = "/root/Flock";

        private static GodotObject _cached;

        /// <summary>Clears the cached provider facades. Generated, because it has to name every one.</summary>
        private static partial void ResetProviders();

        /// <summary>
        /// The autoload, or null when the plugin is not enabled.
        /// </summary>
        /// <remarks>
        /// Re-resolved whenever the cached reference has been freed, so this survives a scene reload
        /// and the editor stopping and restarting the game. The provider facades are dropped with it —
        /// each holds a reference to a provider object that went away too.
        /// </remarks>
        private static GodotObject Node
        {
            get
            {
                if (GodotObject.IsInstanceValid(_cached))
                {
                    return _cached;
                }

                ResetProviders();

                if (Engine.GetMainLoop() is not SceneTree tree || tree.Root == null)
                {
                    return null;
                }
                _cached = tree.Root.GetNodeOrNull(AutoloadPath);
                return _cached;
            }
        }

        /// <summary>True when the plugin's autoload is present and <c>initialize()</c> has succeeded.</summary>
        public static bool IsInitialized =>
            Node != null && Node.Call("is_initialized").AsBool();

        /// <summary>The plugin version, or empty when the autoload is not there.</summary>
        public static string SdkVersion =>
            Node == null ? string.Empty : Node.Call("sdk_version").AsString();

        /// <summary>Where a project's config resource lives, and what the editor tooling writes.</summary>
        public const string ConfigPath = "res://flock_config.tres";

        /// <summary>The autoload, or a named failure rather than a null reference.</summary>
        private static GodotObject Client() =>
            Node ?? throw new System.InvalidOperationException(
                "The Flock autoload is not present. Enable the plugin in Project Settings > Plugins.");

        /// <summary>The events hub. Present before initialize(), unlike the providers.</summary>
        private static GodotObject Hub()
        {
            GodotObject hub = Client().Get("events").AsGodotObject();
            return hub ?? throw new System.InvalidOperationException(
                "Flock.events is missing; the plugin is present but did not load correctly.");
        }

        private static GodotObject Provider(string name)
        {
            GodotObject provider = Client().Get(name).AsGodotObject();
            return provider
                ?? throw new System.InvalidOperationException(
                    $"Flock.{name} does not exist yet. Call FlockClient.Initialize() first, or let the autoload initialize from res://flock_config.tres.");
        }
    }
}
