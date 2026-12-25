import getpass, io, json, os, sys, tempfile, unittest, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
LIB = os.path.join(HERE, "..", "lib")
sys.path.insert(0, LIB)
import harness, leak_check

# secret-looking values are built at run time so that this file does not contain what the leak check looks for
FAKE_KEY = "sk-" + "ant-" + "api03-" + "A" * 40
FAKE_JWT = "eyJ" + "hbGciOiJSUzI1NiJ9" + ".eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0" + ".c2lnbmF0dXJlLXNpZ25hdHVyZQ"
FAKE_PW = "Aa1!" + "q7Zk3mWx9vTb"

class Redaction(unittest.TestCase):
    def setUp(self):
        os.environ["ANTHROPIC_API_KEY"] = FAKE_KEY
        harness._values = None

    def tearDown(self):
        os.environ.pop("ANTHROPIC_API_KEY", None)
        os.environ.pop("LEAK_SECRET_DIRS", None)
        harness._values = None

    def test_key_jwt_bearer_password_are_removed(self):
        text = f"key {FAKE_KEY} token {FAKE_JWT} Authorization: Bearer {FAKE_JWT} password={FAKE_PW} ok"
        out = harness.redact(text)
        for secret in (FAKE_KEY, FAKE_JWT, FAKE_PW):
            self.assertNotIn(secret, out)
        self.assertIn("ok", out)

    def test_a_bare_bearer_value_is_removed(self):
        out = harness.redact("curl -H 'Bearer " + "Z" * 30 + "' x")
        self.assertNotIn("Z" * 30, out)

    def test_home_and_user_are_removed(self):
        out = harness.redact(f"{os.path.expanduser('~')}/work and /private/tmp/claude-501/x")
        self.assertNotIn(os.path.expanduser("~"), out)
        self.assertNotIn("/private/tmp/claude-501/", out)

    def test_values_in_the_identity_provider_secret_folder_are_removed(self):
        d = tempfile.mkdtemp()
        open(os.path.join(d, "users.tsv"), "w").write(f"ann@acme.test\t{FAKE_PW}\tOrg\n")
        os.environ["LEAK_SECRET_DIRS"] = d
        harness._values = None
        self.assertNotIn(FAKE_PW, harness.redact("typed " + FAKE_PW))

class RedactFolder(unittest.TestCase):
    def test_a_folder_is_redacted_recursively_and_binaries_are_left(self):
        import getpass
        d = tempfile.mkdtemp()
        os.makedirs(os.path.join(d, "sub"))
        open(os.path.join(d, "sub", "m.json"), "w").write("from /Users/%s/x" % getpass.getuser())
        open(os.path.join(d, "b.bin"), "wb").write(b"\xff\xfe\x00")
        subprocess.run([sys.executable, os.path.join(LIB, "harness.py"), "redact", d], check=True)
        self.assertNotIn(getpass.getuser(), open(os.path.join(d, "sub", "m.json")).read())

class Finish(unittest.TestCase):
    def test_finish_writes_a_redacted_transcript_and_the_last_cost(self):
        os.environ["ANTHROPIC_API_KEY"] = FAKE_KEY
        harness._values = None
        raw, run = tempfile.mkdtemp(), tempfile.mkdtemp()
        for i, c in ((1, 1.0), (2, 2.0)):
            with open(os.path.join(raw, f"turn0{i}.jsonl"), "w") as f:
                f.write(json.dumps({"type": "system", "subtype": "init", "model": "m", "mcp_servers": [], "tools": []}) + "\n")
                f.write(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "name": "Bash", "input": {"command": f"echo {FAKE_KEY} && curl https://github.com/x"}}]}}) + "\n")
                f.write(json.dumps({"type": "result", "result": "done " + FAKE_KEY, "total_cost_usd": c, "usage": {}}) + "\n")
        a = type("A", (), {"run": run, "raw": raw})()
        harness.finish(a)
        t = open(os.path.join(run, "transcript.jsonl")).read()
        self.assertNotIn(FAKE_KEY, t)
        self.assertNotIn(FAKE_KEY, open(os.path.join(run, "final-message.md")).read())
        m = json.load(open(os.path.join(run, "metrics.json")))
        self.assertEqual(m["cost_usd"], 2.0)             # the last, not 3.0
        audit = json.load(open(os.path.join(run, "network-audit.json")))
        self.assertTrue(any("github.com" in x.get("url", "") for x in audit["flagged"]))   # github.com is not on the list
        os.environ.pop("ANTHROPIC_API_KEY"); harness._values = None

class LeakCheck(unittest.TestCase):
    def scan(self, content, *flags, env=None):
        d = tempfile.mkdtemp(); p = os.path.join(d, "f.txt"); open(p, "w").write(content)
        e = dict(os.environ); e.pop("ANTHROPIC_API_KEY", None); e.update(env or {})
        r = subprocess.run([sys.executable, os.path.join(LIB, "leak_check.py"), *flags, p], capture_output=True, text=True, env=e)
        return r.returncode, r.stdout

    def test_shapes_need_no_secret(self):
        self.assertEqual(self.scan(f"x {FAKE_KEY}", "--no-values")[0], 1)
        self.assertEqual(self.scan(f"x {FAKE_JWT}", "--no-values")[0], 1)
        self.assertEqual(self.scan("Authorization: Bearer " + "q" * 30, "--no-values")[0], 1)
        self.assertEqual(self.scan("nothing here, Bearer {{ann_token}} and Bearer [redacted]", "--no-values")[0], 0)

    def test_value_is_found_and_never_printed(self):
        secret = "plain-value-" + "9f8e7d6c5b4a"
        code, out = self.scan("a line " + secret + " end", env={"ANTHROPIC_API_KEY": secret})
        self.assertEqual(code, 1)
        self.assertNotIn(secret, out)
        self.assertNotIn("a line", out)

    def test_found_inside_a_tar_archive(self):
        import tarfile
        d = tempfile.mkdtemp(); inner = os.path.join(d, "in.txt"); open(inner, "w").write("see " + FAKE_KEY)
        tgz = os.path.join(d, "work.tar.gz")
        with tarfile.open(tgz, "w:gz") as t: t.add(inner, arcname="work/in.txt")
        r = subprocess.run([sys.executable, os.path.join(LIB, "leak_check.py"), "--no-values", tgz], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)

    def test_this_repository_is_clean(self):
        r = subprocess.run([sys.executable, os.path.join(LIB, "leak_check.py"), "--no-values", "--tree"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout)

if __name__ == "__main__":
    unittest.main()
