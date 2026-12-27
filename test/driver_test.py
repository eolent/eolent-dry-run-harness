import json, os, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import driver

HERE = os.path.dirname(os.path.abspath(__file__))

class Args:
    pass

def run_with(script, goals, cap=30.0, step_timeout=60, total_timeout=600):
    d = tempfile.mkdtemp()
    sp = os.path.join(d, "script.json"); json.dump(script, open(sp, "w"))
    os.environ["FAKE_CLAUDE_SCRIPT"] = sp
    a = Args()
    a.claude, a.plugin_dir, a.work, a.raw = os.path.join(HERE, "fake-claude.py"), d, d, os.path.join(d, "raw")
    a.model, a.cap_usd, a.step_timeout, a.total_timeout = "m", cap, step_timeout, total_timeout
    a.sandbox_policy = a.oracle = None
    r = driver.Run(a, goals)
    r.go()
    return r

class CostRule(unittest.TestCase):
    # the real session of the Approvals dry run (A5): total_cost_usd of each turn's result event, cumulative over the continued session
    A5 = [0.1280711, 0.263707, 3.5590044, 4.2154704, 4.4926412, 5.3225805, 6.2494862]

    def test_last_not_sum(self):
        events = [{"type": "result", "total_cost_usd": c} for c in self.A5]
        self.assertAlmostEqual(driver.last_cost(events), 6.2494862)
        self.assertGreater(sum(self.A5), 20)          # the sum the old drivers reported is far off
        self.assertIsNone(driver.last_cost([{"type": "assistant"}]))

    def test_run_cost_is_the_last_value(self):
        r = run_with([{"cost": 1.0, "text": "a\nSTEP DONE"}, {"cost": 2.5, "text": "b\nSTEP DONE"}, {"cost": 4.0, "text": "c\nSTEP DONE"}],
                     [(1, "one"), (2, "two"), (3, "three")])
        self.assertAlmostEqual(r.cost, 4.0)
        doc = json.load(open(os.path.join(r.a.raw, "driver.json")))
        self.assertAlmostEqual(doc["cost_usd"], 4.0)
        self.assertEqual([s["cost_usd"] for s in doc["steps"]], [1.0, 1.5, 1.5])
        self.assertTrue(all(s["done"] for s in doc["steps"]))

class StopRules(unittest.TestCase):
    def test_a_failing_oracle_gives_a_marker_not_none(self):
        a = Args(); a.oracle = "exit 3"
        r = driver.Run.__new__(driver.Run); r.a = a
        self.assertEqual(driver.Run.oracle_state(r), {"oracle_error": "no output, exit 3"})
        a.oracle = None
        self.assertIsNone(driver.Run.oracle_state(r))

    def test_cap_stops_the_run(self):
        r = run_with([{"cost": 31.0, "text": "STEP DONE"}], [(1, "one"), (2, "two")], cap=30)
        self.assertIn("cap reached", r.stop)
        self.assertEqual(len(r.steps), 1)

    def test_a_question_gets_the_fixed_text_first_then_continue(self):
        seen = []
        orig = driver.Run.command
        def spy(self, prompt, cont):
            seen.append(prompt)
            return orig(self, prompt, cont)
        driver.Run.command = spy
        try:
            r = run_with([{"cost": 0.5, "text": "May I run it?"}, {"cost": 0.6, "text": "Still unsure?"}, {"cost": 0.7, "text": "ok\nSTEP DONE"}], [(1, "one")])
        finally:
            driver.Run.command = orig
        self.assertEqual(seen[1], driver.QUESTION_REPLY)
        self.assertEqual(seen[2], driver.CONTINUE_REPLY)
        self.assertEqual(r.steps[0]["questions"], 2)
        self.assertNotIn("approve", (driver.QUESTION_REPLY + driver.CONTINUE_REPLY).lower())   # no wholesale approval
        self.assertTrue(r.steps[0]["done"])

    def test_isolation_breach_is_void(self):
        r = run_with([{"cost": 0.1, "text": "STEP DONE", "init": {"mcp_servers": [{"name": "claude.ai Google Drive", "status": "connected", "source": "claudeai"}]}}], [(1, "one"), (2, "two")])
        self.assertTrue(r.void)
        self.assertIn("claude.ai connector", r.stop)
        self.assertEqual(len(r.steps), 1)

    def test_an_unreachable_model_api_is_void_after_two_turns(self):
        err = {"cost": 0.0, "text": "API Error: Connection refused (ECONNREFUSED)"}
        r = run_with([err, err, err, err], [(1, "one"), (2, "two")])
        self.assertTrue(r.void)
        self.assertIn("unreachable", r.stop)

    def test_application_mcp_server_is_fine(self):
        self.assertEqual(driver.isolation_breach({"mcp_servers": [{"name": "eolent", "status": "connected", "source": "project"}], "tools": ["mcp__eolent__search_docs", "Bash"]}), [])
        self.assertTrue(driver.isolation_breach({"mcp_servers": [], "tools": ["mcp__claude_ai_Gmail__search"]}))

    def test_lingering_process_is_ended_after_the_result(self):
        old = driver.LINGER_SECONDS
        driver.LINGER_SECONDS = 1
        try:
            r = run_with([{"cost": 0.2, "text": "STEP DONE", "linger": True}], [(1, "one")])
        finally:
            driver.LINGER_SECONDS = old
        self.assertTrue(r.steps[0]["done"])
        self.assertLess(r.steps[0]["secs"], 60)

class Goals(unittest.TestCase):
    def test_parse(self):
        text = "# Stage\n\nintro\n\n## Goal 1\nCreate it\nin two lines.\n\n## Goal 2\nSecond.\n\n## Notes\nignored\n"
        self.assertEqual(driver.parse_goals(text), [(1, "Create it in two lines."), (2, "Second.")])

    def test_the_crm_stage_has_six_goals(self):
        goals = driver.parse_goals(open(os.path.join(HERE, "..", "stages", "crm-r5.md")).read())
        self.assertEqual([n for n, _ in goals], [1, 2, 3, 4, 5, 6])

if __name__ == "__main__":
    unittest.main()
