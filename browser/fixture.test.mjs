// The C14 script against a fixture web application (three static pages that look like the add-on's screens), with no identity provider: proves the expectations
// can pass, and that each one fails when its thing is missing. The real screens are the spike's business (docs/spike-crm-r5.md).
import { test } from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";

const SUFFIX = "rtest01";
function page(route, who, broken) {
  const create = who === "ann";
  const h = { "/leads": "Leads", "/deals": "Deals", "/board": "Pipeline board", "/tasks": "My tasks", "/reports": "Reports" }[route.replace(/\/[0-9a-f-]{8,}$/, "")] || "Deal";
  let body = `<h1>${h}</h1>`;
  if (route === "/leads") body += `<label>Status <select aria-label="Status"><option>Open</option><option>Converted</option></select></label><table><tr><td>Dana Oracle${SUFFIX}</td><td>converted</td></tr></table>${create ? "<button>New lead</button>" : ""}`;
  if (route === "/deals") body += create ? "<button>New deal</button>" : "";
  if (route === "/board") body += broken === "board" ? "<section><h2>Proposal</h2><div>Oracle deal rtest01</div></section>" : "<section><h2>Won</h2><div>Oracle deal rtest01 120 000 CZK</div></section>";
  if (route.startsWith("/deals/")) body += `<ul><li>Intro call ${SUFFIX}</li><li>Follow up ${SUFFIX}</li><li>E-mail sent</li></ul>${create ? "<button>Send e-mail</button>" : ""}`;
  if (route === "/reports") body += "<p>Won: 1, 120 000 CZK</p>";
  return `<!doctype html><html><body><main>${body}</main></body></html>`;
}
function serve(broken) {
  // the fixture has no sign-in: check.mjs tells it who asks (C14_AUTH=none) through /__who
  let who = "ann";
  const s = http.createServer((req, res) => {
    const u = new URL(req.url, "http://x");
    if (u.pathname === "/__who") { who = u.searchParams.get("w"); return res.end("ok"); }
    res.writeHead(200, { "Content-Type": "text/html" }).end(page(u.pathname, who, broken));
  });
  return new Promise((r) => s.listen(0, "127.0.0.1", () => r(s)));
}
function run(port, env = {}) {
  return new Promise((resolve) => {
    const p = spawn("node", ["check.mjs"], { cwd: new URL(".", import.meta.url).pathname, env: { ...process.env, WEB_URL: `http://127.0.0.1:${port}`, C14_AUTH: "none", C14_SUFFIX: SUFFIX, C14_OPP_ID: "0a0a0a0a-1111-2222-3333-444444444444", C14_LEAD_NAME: `Dana Oracle${SUFFIX}`, C14_DEAL_NAME: "Oracle deal rtest01", ...env } });
    let out = "";
    p.stdout.on("data", (d) => (out += d));
    p.stderr.on("data", (d) => (out += d));
    p.on("close", (code) => resolve({ code, out }));
  });
}

test("the expectations hold on a page that looks like the screens", async () => {
  const s = await serve();
  const r = await run(s.address().port);
  s.close();
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /C14 PASS/);
});

test("a board whose Won column does not hold the deal fails", async () => {
  const s = await serve("board");
  const r = await run(s.address().port);
  s.close();
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Won column/);
});

test("a Carol who sees the create button fails", async () => {
  const s = await new Promise((r) => {
    let who = "ann";
    const srv = http.createServer((req, res) => {
      const u = new URL(req.url, "http://x");
      if (u.pathname === "/__who") { who = u.searchParams.get("w"); return res.end("ok"); }
      res.writeHead(200, { "Content-Type": "text/html" }).end(page(u.pathname, "ann", ""));   // everybody gets Ann's page
    });
    srv.listen(0, "127.0.0.1", () => r(srv));
  });
  const r = await run(s.address().port);
  s.close();
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /Carol sees the create button/);
});
