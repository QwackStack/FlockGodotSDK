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


if __name__ == "__main__":
    unittest.main()
