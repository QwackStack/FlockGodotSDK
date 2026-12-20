"""The error-code check, each rule broken once to prove it refuses.

    python -m unittest Tooling/test_check_error_codes.py
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_error_codes as c  # noqa: E402


def real():
    sources = {str(p): p.read_text(encoding="utf-8") for p in c.SOURCE_DIR.rglob("*.gd")}
    return (c.CODES_FILE.read_text(encoding="utf-8"), c.HINTS_FILE.read_text(encoding="utf-8"),
            c.ENDPOINTS_FILE.read_text(encoding="utf-8"), sources)


ENDPOINTS = (
    '\t"perform_transaction": {"method": "POST", "path": "/v1/shop/transaction", "bearer": false},\n'
    '\t"consume_inventory_entry": {"method": "POST", "path": "/v1/player_inventory/{inventory_id}/consume"},\n'
    '\t"create_ticket": {"method": "POST", "path": "/v1/matchmaking/ticket"},\n'
)
SOURCES = {"shop.gd": '_send("perform_transaction", {})\n_send(\n\t"consume_inventory_entry", null)\n'}
CODES = (
    "[documented]\n"
    "shop.item_not_for_sale POST /v1/shop/transaction\n"
    "player_inventory.already_used POST /v1/player_inventory/{inventory_id}/consume\n"
    "matchmaking.already_queued POST /v1/matchmaking/ticket\n"
    "[undocumented]\n"
    "game_version.game_version_not_found *\n"
    "[not received by this SDK]\n"
)
HINTS = '\t"shop.item_not_for_sale":\n\t\t"x",\n\t"player_inventory.already_used":\n\t\t"x",\n' \
        '\t"game_version.game_version_not_found":\n\t\t"x",\n'


def run(codes=CODES, hints=HINTS, endpoints=ENDPOINTS, sources=None):
    return c.check(codes, hints, endpoints, SOURCES if sources is None else sources)


class TheCheck(unittest.TestCase):
    def test_the_real_tree_passes(self):
        self.assertEqual(c.check(*real()), [])

    def test_the_real_tree_reads_every_endpoint_and_call(self):
        # The positive control for the readers: a reader that matches nothing passes everything.
        _, _, endpoints, sources = real()
        self.assertGreaterEqual(len(c.read_endpoints(endpoints)), 94)
        self.assertGreaterEqual(len(c.read_called(sources, c.read_endpoints(endpoints))), 76)
        self.assertGreaterEqual(len(c.read_hinted(real()[1])), 80)

    def test_a_consistent_list_passes(self):
        self.assertEqual(run(), [])

    def test_a_missing_hint_on_a_called_route_fails(self):
        failures = run(hints=HINTS.replace('\t"shop.item_not_for_sale":', '\t# gone'))
        self.assertEqual(len(failures), 1)
        self.assertIn("shop.item_not_for_sale has no hint", failures[0])
        self.assertIn("POST /v1/shop/transaction", failures[0])

    def test_a_path_with_braces_is_read(self):
        # A row read only to its first `}` loses every route with an id in its path.
        failures = run(hints=HINTS.replace('\t"player_inventory.already_used":', '\t# gone'))
        self.assertEqual(len(failures), 1)
        self.assertIn("player_inventory.already_used", failures[0])

    def test_a_name_is_matched_whole_wherever_it_is_written(self):
        names = c.read_endpoints(ENDPOINTS)
        self.assertEqual(c.read_called({"a.gd": 'var e := "x" if k else "create_ticket"'}, names), {"create_ticket"})
        self.assertEqual(c.read_called({"a.gd": '_send("create_tickets")'}, names), set())
        # The table names every endpoint; it is not a call.
        self.assertEqual(c.read_called({str(c.ENDPOINTS_FILE): ENDPOINTS}, names), set())

    def test_a_route_this_sdk_does_not_call_needs_no_hint(self):
        self.assertNotIn("matchmaking", " ".join(run()))

    def test_starting_to_call_a_route_asks_for_its_codes(self):
        sources = {**SOURCES, "matchmaking.gd": '_send_queueable("create_ticket", {})'}
        failures = run(sources=sources)
        self.assertEqual(len(failures), 1)
        self.assertIn("matchmaking.already_queued has no hint", failures[0])

    def test_a_code_on_every_route_needs_a_hint(self):
        failures = run(hints=HINTS.replace('\t"game_version.game_version_not_found":', '\t# gone'))
        self.assertEqual(len(failures), 1)
        self.assertIn("every route", failures[0])

    def test_a_code_listed_as_not_received_needs_no_hint(self):
        codes = CODES + "shop.item_not_for_sale never sent here\n"
        self.assertEqual(run(codes=codes, hints=HINTS.replace('\t"shop.item_not_for_sale":', '\t# gone')), [])

    def test_a_not_received_code_no_route_sends_fails(self):
        failures = run(codes=CODES + "shop.long_gone a reason\n")
        self.assertEqual(len(failures), 1)
        self.assertIn("shop.long_gone", failures[0])

    def test_readers_that_match_nothing_fail(self):
        self.assertIn("No endpoint read", run(endpoints="")[0])
        self.assertIn("No endpoint name read", run(sources={"x.gd": "pass"})[0])

    def test_an_endpoint_row_ending_in_a_comment_is_read(self):
        endpoints = ENDPOINTS.replace('"bearer": false},', '"bearer": false},  # money: never retried')
        self.assertIn("perform_transaction", c.read_endpoints(endpoints))
        failures = run(endpoints=endpoints, hints=HINTS.replace('\t"shop.item_not_for_sale":', '\t# gone'))
        self.assertEqual(len(failures), 1)

    def test_a_hand_written_route_nobody_has_fails(self):
        failures = run(codes=CODES.replace("game_version.game_version_not_found *",
                                           "game_version.game_version_not_found POST /v1/shop/transactions"))
        self.assertEqual(len(failures), 1)
        self.assertIn("POST /v1/shop/transactions", failures[0])

    def test_a_reason_may_hold_a_hash(self):
        codes = CODES + "shop.item_not_for_sale the C# facade never sends it\n"
        self.assertEqual(c.read_codes_file(codes)[c.NOT_RECEIVED]["shop.item_not_for_sale"],
                         "the C# facade never sends it")

    def test_hand_written_routes_add_to_documented_ones(self):
        # matchmaking.already_queued is documented on a route nobody calls; a hand-written called route adds to it.
        codes = CODES.replace("[not received by this SDK]\n",
                              "matchmaking.already_queued POST /v1/shop/transaction\n[not received by this SDK]\n")
        failures = run(codes=codes)
        self.assertEqual(len(failures), 1)
        self.assertIn("matchmaking.already_queued has no hint", failures[0])

    def test_a_quota_code_in_capitals_is_a_code(self):
        codes = CODES.replace("[not received by this SDK]\n", "API_CALLS_LIMIT_EXCEEDED *\n[not received by this SDK]\n")
        self.assertIn("API_CALLS_LIMIT_EXCEEDED has no hint", run(codes=codes)[0])
        self.assertEqual(run(codes=codes, hints=HINTS + '\t"API_CALLS_LIMIT_EXCEEDED":\n\t\t"x",\n'), [])

    def test_a_malformed_line_fails(self):
        self.assertIn("expected", run(codes=CODES + "not-a-code\n")[0])
        self.assertIn("unknown section", run(codes="[mystery]\n")[0])


ERRORS = 'const UNKNOWN := "flock.unknown"\nconst SHOP_ITEM_NOT_FOR_SALE := "shop.item_not_for_sale"\n' \
         'const PLAYER_INVENTORY_ALREADY_USED := "player_inventory.already_used"\n' \
         'const GAME_VERSION_GAME_VERSION_NOT_FOUND := "game_version.game_version_not_found"\n'


class TheConstants(unittest.TestCase):
    def test_the_real_tree_passes(self):
        errors = c.ERRORS_FILE.read_text(encoding="utf-8")
        self.assertEqual(c.constant_failures(real()[1], errors), [])
        # The positive control: a reader that matched nothing would pass everything.
        self.assertGreaterEqual(errors.count('const MULTIPLAYER_'), 19)

    def test_consistent_constants_pass(self):
        self.assertEqual(c.constant_failures(HINTS, ERRORS), [])

    def test_a_hinted_code_with_no_constant_fails(self):
        failures = c.constant_failures(HINTS, ERRORS.replace("const SHOP_ITEM_NOT_FOR_SALE", "# gone"))
        self.assertEqual(len(failures), 1)
        self.assertIn('const SHOP_ITEM_NOT_FOR_SALE := "shop.item_not_for_sale"', failures[0])

    def test_a_constant_with_no_hint_fails(self):
        failures = c.constant_failures(HINTS.replace('\t"shop.item_not_for_sale":', '\t# gone'), ERRORS)
        self.assertEqual(len(failures), 1)
        self.assertIn("FlockError.SHOP_ITEM_NOT_FOR_SALE names shop.item_not_for_sale, which has no hint", failures[0])

    def test_a_constant_named_off_the_rule_fails(self):
        failures = c.constant_failures(HINTS, ERRORS.replace("SHOP_ITEM_NOT_FOR_SALE", "NOT_FOR_SALE"))
        self.assertEqual(len(failures), 1)
        self.assertIn("rename it SHOP_ITEM_NOT_FOR_SALE", failures[0])

    def test_a_reader_that_matches_nothing_fails(self):
        self.assertIn("No server code constant read", c.constant_failures(HINTS, "")[0])

    def codes_on_routes(self, prefixes):
        """Every code the list says a route under these path prefixes sends, and the hinted and waived codes."""
        sections = c.read_codes_file(real()[0])
        routes = {}
        for section in (c.DOCUMENTED, c.UNDOCUMENTED):
            for code, rest in sections[section].items():
                routes.setdefault(code, set()).update(c.routes_of(rest))
        on_these_routes = {code for code, rs in routes.items()
                           if any(r.split(" ", 1)[-1].startswith(prefixes) for r in rs)}
        return on_these_routes, c.read_hinted(real()[1]) | sections[c.NOT_RECEIVED].keys()

    def test_the_multiplayer_codes_are_written_before_their_calls(self):
        # The hints were written ahead of these routes' calls. The calls exist now, so the check above asks for
        # their codes too; this also holds a route the addon stops calling to a fix.
        on_these_routes, answered = self.codes_on_routes(
            ("/v1/multiplayer/", "/v1/party", "/v1/matchmaking/", "/v1/live/"))
        self.assertIn("multiplayer.kicked", on_these_routes, "the counter-case: the prefixes match the real rows")
        self.assertEqual(sorted(on_these_routes - answered), [])

    def test_the_payment_codes_are_written_before_their_calls(self):
        # The same for the payment routes, which the payment tickets start calling one at a time.
        on_these_routes, answered = self.codes_on_routes(
            ("/v1/shop/validate-receipt", "/v1/shop/checkout", "/v1/shop/purchases", "/v1/shop/account-token"))
        self.assertIn("payment_provider.receipt_pending", on_these_routes, "the counter-case: the prefixes match")
        self.assertEqual(sorted(on_these_routes - answered), [])

SPEC = {"paths": {
    "/v1/shop/transaction": {"post": {"responses": {"409": {"content": {"application/json": {
        "example": {"detail": {"code": "shop.item_not_for_sale"}}}}}}}},
    "/v1/player_inventory/{inventory_id}/consume": {"post": {"responses": {"409": {
        "example": {"detail": {"code": "player_inventory.already_used"}}}}}},
    "/v1/matchmaking/ticket": {"post": {"responses": {"409": {
        "example": {"detail": {"code": "matchmaking.already_queued"}}}}}},
    "/dashboard/only": {"post": {"responses": {"409": {"example": {"detail": {"code": "dashboard.secret"}}}}}},
}}


class TheSpecComparison(unittest.TestCase):
    def test_a_matching_spec_has_no_differences(self):
        self.assertEqual(c.spec_differences(CODES, SPEC), [])

    def test_a_new_code_in_the_spec_is_reported(self):
        spec = {"paths": {**SPEC["paths"], "/v1/shop": {"get": {"responses": {"404": {
            "example": {"detail": {"code": "shop.brand_new"}}}}}}}}
        self.assertEqual(c.spec_differences(CODES, spec), ["shop.brand_new is in the spec, not in [documented]"])

    def test_a_code_gone_from_the_spec_is_reported(self):
        spec = {"paths": {k: v for k, v in SPEC["paths"].items() if k != "/v1/matchmaking/ticket"}}
        self.assertIn("no longer in the spec", c.spec_differences(CODES, spec)[0])

    def test_a_code_on_a_new_route_is_reported(self):
        spec = {"paths": {**SPEC["paths"], "/v1/shop/checkout": {"post": {"responses": {"409": {
            "example": {"detail": {"code": "shop.item_not_for_sale"}}}}}}}}
        self.assertIn("routes differ", c.spec_differences(CODES, spec)[0])

    def test_rewriting_matches_the_spec_and_keeps_the_rest(self):
        codes = "# a comment kept\n" + CODES.replace("matchmaking.already_queued", "matchmaking.stale")
        rewritten = c.rewrite_documented(codes, SPEC)
        self.assertEqual(c.spec_differences(rewritten, SPEC), [])
        self.assertTrue(rewritten.startswith("# a comment kept\n"))
        self.assertIn("game_version.game_version_not_found *", rewritten)
        self.assertNotIn("dashboard.secret", rewritten)


if __name__ == "__main__":
    unittest.main()
