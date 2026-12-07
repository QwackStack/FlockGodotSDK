"""The facade generator's own gates, each broken once to prove it refuses.

    python -m unittest Tooling/test_generate_facade.py
"""
import contextlib
import importlib
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import generate_facade  # noqa: E402


def strict(mutate=None, after_build=None):
    """Runs --strict against a fresh copy of the generator; answers its exit code and output."""
    g = importlib.reload(generate_facade)
    if mutate:
        mutate(g)
    if after_build:
        build = g.build

        def build_then():
            files, report = build()
            after_build(g)
            return files, report
        g.build = build_then
    out = io.StringIO()
    argv, sys.argv = sys.argv, ["generate_facade.py", "--strict"]
    try:
        with contextlib.redirect_stdout(out):
            code = g.main()
    finally:
        sys.argv = argv
    return code, out.getvalue()


class StrictGate(unittest.TestCase):
    def test_the_real_tree_passes(self):
        code, out = strict()
        self.assertEqual(code, 0, out)

    def test_a_32_bit_number_is_refused(self):
        for gd, narrow in (("int", ("int", "AsInt32()")), ("float", ("float", "AsSingle()"))):
            with self.subTest(gd):
                code, out = strict(lambda g: g.SCALARS.__setitem__(gd, narrow))
                self.assertEqual(code, 1)
                self.assertIn("32-bit", out)

    def test_the_word_float_inside_a_string_is_not_a_type(self):
        self.assertEqual(generate_facade.narrow_numbers(
            {"A.g.cs": 'public const string FIELD_TYPE_FLOAT = "float";'}), [])

    def test_a_default_on_a_class_csharp_lacks_is_refused(self):
        code, out = strict(after_build=lambda g: g.params_of("reason: String = FlockNoSuchClass.REASON", {}))
        self.assertEqual(code, 1)
        self.assertIn("FlockNoSuchClass.REASON", out)

    def test_a_default_on_a_class_csharp_names_stays_dotted(self):
        code, out = strict(after_build=lambda g: g.params_of("window: String = FlockLeaderboardWindow.LIVE", {}))
        self.assertEqual(code, 0, out)
        files, _ = importlib.reload(generate_facade).build()
        self.assertIn("= FlockLeaderboardWindow.LIVE", files["FlockLeaderboardProvider.g.cs"])

    def test_a_default_csharp_cannot_compile_is_refused(self):
        for raw in ("kind: int = FlockLeaderboard.Kind.SCORE", "limit: float = INF", "limit: float = 5."):
            with self.subTest(raw):
                code, out = strict(after_build=lambda g: g.params_of(raw, {}))
                self.assertEqual(code, 1, out)

    def test_a_float_constant_written_whole_stays_a_double(self):
        self.assertEqual(generate_facade.const_literal("float", "30"), ("double", "30"))

    def test_a_public_static_csharp_cannot_express_is_refused(self):
        code, out = strict(lambda g: g.CONSTRUCTOR_STATICS.discard("plain"))
        self.assertEqual(code, 1)
        self.assertIn("static func plain", out)

    def test_a_hand_written_32_bit_number_is_refused(self):
        self.assertTrue(generate_facade.narrow_numbers({"FlockResult.cs": "public int Status { get; }"}))
        self.assertTrue(generate_facade.narrow_numbers({"A.cs": "x = v.AsInt32Array();"}))

    def test_statics_are_csharp_statics(self):
        files, _ = importlib.reload(generate_facade).build()
        self.assertIn("public static string PlatformOfThisDevice", files["FlockDeviceToken.g.cs"])
        self.assertIn("public static string ThisDeviceId", files["FlockAuthProvider.g.cs"])

    def test_a_lowercase_type_in_a_doc_is_named_as_csharp_sees_it(self):
        g = importlib.reload(generate_facade)
        block = g.doc_block("An [int], or null when unsent. A [float] too. See [FlockAsset].")
        self.assertIn("<c>long</c>", block)
        self.assertIn("<c>double</c>", block)
        self.assertNotIn("[int]", block)
        self.assertIn('<see cref="FlockAsset"/>', block, "the counter-case: a Flock type stays a reference")

    def test_the_csharp_error_codes_are_the_gdscript_ones(self):
        import re
        here = os.path.dirname(os.path.abspath(__file__))
        addon = os.path.join(here, "..", "addons", "flock")
        # The SDK's own codes and the server's, every string constant FlockError has.
        gd = re.findall(r'^const ([A-Z][A-Z0-9_]*) := "([A-Za-z0-9_.]+)"',
                        open(os.path.join(addon, "core", "errors.gd"), encoding="utf-8").read(), re.M)
        cs = re.findall(r'public const string ([A-Z][A-Z0-9_]*) = "([A-Za-z0-9_.]+)";',
                        open(os.path.join(addon, "bindings", "csharp", "FlockResult.cs"), encoding="utf-8").read())
        self.assertTrue(gd, "the counter-case: errors.gd's codes were found at all")
        self.assertIn(("MULTIPLAYER_SESSION_FULL", "multiplayer.session_full"), gd,
                      "the counter-case: the server's codes were found, not only the SDK's")
        self.assertEqual(sorted(cs), sorted(gd), "FlockError's codes in C# drifted from core/errors.gd")

    def test_a_call_that_builds_a_list_completes_with_a_list(self):
        # A list typed as one model reached C# as a null value on every success.
        g = importlib.reload(generate_facade)
        body = "\treturn FlockResult.success(FlockLinkedAccount.list_from(rows))"
        completion = g.resolve("list_things", "", body, {})
        self.assertEqual((completion.kind, completion.element), ("Array", "FlockLinkedAccount"))
        files, _ = g.build()
        self.assertIn("Task<FlockResult<FlockLinkedAccount[]>> ListLinkedAccountsAsync",
                      files["FlockAuthProvider.g.cs"])
        self.assertEqual(g.resolve("one", "", "FlockLinkedAccount.from_dict(row)", {}).kind,
                         "FlockLinkedAccount", "the counter-case: one row is one model")


    def test_a_signal_payload_csharp_sees_as_variant_is_refused(self):
        real_read = generate_facade.read

        def untyped(g):
            def read(path):
                text = real_read(path)
                if path.endswith("events.gd"):
                    text = text.replace("signal signed_in(info: FlockAuthInfo)", "signal signed_in(info)")
                return text
            g.read = read
        code, out = strict(untyped)
        self.assertEqual(code, 1, out)
        self.assertIn("signed_in(info: (untyped))", out)

    def test_signals_carry_their_declared_types(self):
        files, _ = importlib.reload(generate_facade).build()
        events = files["FlockEvents.g.cs"]
        self.assertIn("public event Action<FlockAuthInfo> SignedIn;", events)
        self.assertIn("public event Action<FlockSessionSummary> SessionEnded;", events)
        self.assertIn("public event Action<string> AccountLinked;", events)
        self.assertNotIn("Action<Variant>", events, "the counter-case: no payload is left a bare Variant")

    def test_a_number_the_server_may_leave_out_is_nullable(self):
        g = importlib.reload(generate_facade)
        files, _ = g.build()
        self.assertIn("public long? Count { get; }", files["FlockAnalyticsAck.g.cs"])
        self.assertIn('Count = FlockConvert.NullableLong(handle.Get("count"));', files["FlockAnalyticsAck.g.cs"])
        self.assertIn("public long? RetryAfterSeconds { get; }", files["FlockLeaderboardRefusal.g.cs"])
        self.assertIn("public double? AverageFps { get; }", files["FlockSessionSummary.g.cs"])
        self.assertTrue(g.NULLABLE_NUMBER.match("An [int], or null when the server did not say."))
        self.assertFalse(g.NULLABLE_NUMBER.match("The value, or null when there is none."),
                         "the counter-case: only a doc naming the number makes it one")

    def test_a_call_on_a_model_is_awaited_like_a_providers(self):
        files, _ = importlib.reload(generate_facade).build()
        party = files["FlockParty.g.cs"]
        self.assertIn("public async Task<FlockResult<FlockParty>> LeaveAsync(CancellationToken cancellationToken = default)", party)
        self.assertIn("public async Task<FlockResult<FlockParty>> KickAsync(string playerId, CancellationToken", party)
        for name, text in files.items():
            self.assertNotIn("new FlockRequest(", text, f"{name}: C# has no FlockRequest type")

    def test_a_call_on_a_model_with_no_completion_type_is_refused(self):
        def strip_completion(g):
            read = g.read
            g.read = lambda path: read(path).replace("Completes with this [FlockParty]", "Then done")                 if path.endswith("party.gd") else read(path)
        code, out = strict(strip_completion)
        self.assertEqual(code, 1)
        self.assertIn("func leave", out)

    def test_a_conversion_is_a_method_and_a_reader_a_property(self):
        files, _ = importlib.reload(generate_facade).build()
        data = files["FlockStructuredData.g.cs"]
        self.assertIn("public Godot.Collections.Dictionary ToDictionary() =>", data)
        self.assertIn("public bool IsEmpty =>", data, "the counter-case: a zero-argument reader stays a property")

    def test_an_empty_string_list_default_reaches_gdscript_as_one(self):
        files, _ = importlib.reload(generate_facade).build()
        notifications = files["FlockNotificationProvider.g.cs"]
        self.assertIn("string[] channels = null", notifications)
        self.assertIn("channels ?? System.Array.Empty<string>()", notifications)

    def test_the_command_provider_is_internal_and_its_calls_are_the_players(self):
        g = importlib.reload(generate_facade)
        files, _ = g.build()
        self.assertNotIn("FlockCommandProvider.g.cs", files)
        self.assertIn("commands.gd", g.UNLISTED_PROVIDERS)
        self.assertIn("AddGameFundsAsync", files["FlockPlayerProvider.g.cs"])
        self.assertIn("Task<FlockResult<FlockFlushResult>> FlushPendingWritesAsync",
                      files["FlockPlayerProvider.g.cs"])


if __name__ == "__main__":
    unittest.main()
