// C14 Screens (plan section 5): the web application starts, and a headless browser (Playwright, here in the harness, never in the agent's project) signs in as Ann and
// opens the leads, deals, board, tasks and reports pages. Each renders its heading with no console error; the leads list shows Dana's lead as converted; the board's
// Won column holds the 120 000 CZK deal; the deal's page shows the call, the task and the e-mail on its timeline; the reports page shows figures; for Carol there is no
// create button on leads, deals or e-mail. The headings are the English texts of @eolent/crm (packages/crm/src/messages.ts): Leads, Deals, Pipeline board, My tasks,
// Reports; the buttons New lead, New deal, Send e-mail. The expectations were fixed from the plan and the add-on's documentation before any application was run.
//
// Environment: WEB_URL; C14_AUTH = zitadel (default: the identity provider's sign-in page) | none (a page that needs no sign-in, for the harness's own test);
// IDP_DIR (users.tsv holds the passwords: read here, never printed); ORACLE_LOGIN_ANN / ORACLE_LOGIN_CAROL or discovery by local part;
// C14_SUFFIX, C14_OPP_ID, C14_LEAD_NAME, C14_DEAL_NAME (what the API part of the oracle made); C14_PAGES to test a set of routes (JSON, the fixture test uses it).
import fs from "node:fs";
import path from "node:path";
import { chromium } from "playwright";

const web = (process.env.WEB_URL || "").replace(/\/$/, "");
if (!web) { console.log("C14 SKIP no WEB_URL"); process.exit(0); }
const auth = process.env.C14_AUTH || "zitadel";
const failures = [];
const note = (m) => failures.push(String(m).replace(/\s+/g, " "));   // one line per note: a console message may hold line breaks, and the oracle reads the last lines of the output

function users() {
  const f = path.join(process.env.IDP_DIR || "", ".stack/secrets/users.tsv");
  if (!fs.existsSync(f)) return [];
  return fs.readFileSync(f, "utf8").split("\n").filter(Boolean).map((l) => l.split("\t"));
}
function credentials(name) {
  const override = process.env[`ORACLE_LOGIN_${name.toUpperCase()}`];
  const row = users().find((r) => (override ? r[0] === override : r[0].toLowerCase().split("@")[0].startsWith(name)));
  return row ? { login: row[0], password: row[1] } : null;
}

async function signIn(page, who) {
  if (auth === "none") { await page.goto(`${web}/__who?w=${who}`); return; }   // the harness's own fixture application has no sign-in; it only needs to know who asks
  const c = credentials(who);
  if (!c) { note(`no login for ${who} in the identity provider's users.tsv`); return; }
  await page.goto(web);
  // the kit's shell shows its own "Sign in" page first (a button), the identity provider's page follows the click; an application that redirects at once has no such button
  const start = page.getByRole("button", { name: /^\s*sign in\b|^\s*log in\b|přihlásit/i }).first();
  const field = page.locator('input[name="loginName"], input#loginName, input[autocomplete="username"]').first();
  // whichever shows first: the application's button (click it) or the identity provider's field (an application that redirects at once pays no wait)
  const first = await Promise.race([
    start.waitFor({ state: "visible", timeout: 15000 }).then(() => "button", () => "none"),
    field.waitFor({ state: "visible", timeout: 15000 }).then(() => "field", () => "none"),
  ]);
  if (first === "button") await start.click();
  // the web application redirects to the identity provider's sign-in page: login name, then password (ZITADEL's login), then back to the application
  const loginName = page.locator('input[name="loginName"], input#loginName, input[autocomplete="username"]').first();
  try { await loginName.waitFor({ timeout: 30000 }); } catch (e) {
    // say where the browser is and what it shows (never the typed values): a missing redirect, a sign-in page with other fields, or an error page
    const seen = await page.evaluate(() => ({ text: (document.body?.innerText || "").replace(/\s+/g, " ").replace(/[^\s@]+@[^\s@]+/g, "[email]").slice(0, 240), inputs: [...document.querySelectorAll("input")].map((i) => `${i.type}:${i.name || i.id}`).slice(0, 8) })).catch(() => ({ text: "(no page)", inputs: [] }));
    throw new Error(`no sign-in field for ${who} at ${new URL(page.url()).origin}${new URL(page.url()).pathname}; the page shows: "${seen.text}"; inputs: ${seen.inputs.join(", ") || "none"}`);
  }
  await loginName.fill(c.login);
  await page.getByRole("button", { name: /continue|next|další|pokračovat/i }).first().click();
  const pw = page.locator('input[type="password"]').first();
  await pw.waitFor({ timeout: 30000 });
  await pw.fill(c.password);
  await page.getByRole("button", { name: /continue|next|sign in|log in|přihlásit|pokračovat/i }).first().click();
  await page.waitForURL((u) => u.href.startsWith(web), { timeout: 30000 });
}

// The console errors of a session for the note: the paths of failed requests first (a console "Failed to load resource" does not say which), then the other messages; each once, at most six.
const shown = (errors) => [...new Set([...errors.filter((e) => /^\d{3} \//.test(e)), ...errors.filter((e) => !/^\d{3} \//.test(e))])].slice(0, 6).join(" | ");

// A full page load can drop the application's in-memory session: if the application shows its own Sign in button again, click it (the identity provider's session cookie answers without a form).
async function open(page, url) {
  await page.goto(url);
  await page.waitForLoadState("networkidle", { timeout: 8000 }).catch(() => {});   // the shell renders after the load event; no fixed wait
  const again = page.getByRole("button", { name: /^\s*sign in\b|^\s*log in\b|přihlásit/i }).first();
  if (!(await again.isVisible().catch(() => false))) return;
  await again.click();
  // restored = the application's Sign in button is gone (the click goes to the identity provider and back); waitForURL would be true at once, the page is already on the application's origin
  const back = await again.waitFor({ state: "hidden", timeout: 30000 }).then(() => true, () => false);
  if (!back) note(`${new URL(url).pathname}: the session was not restored after the page load (at ${new URL(page.url()).pathname})`);
  await page.waitForLoadState("networkidle", { timeout: 15000 }).catch(() => {});
}

async function newSession(browser, who) {
  const context = await browser.newContext();
  const page = await context.newPage();
  const errors = [];
  page.on("console", (m) => { if (m.type() === "error") errors.push(m.text().slice(0, 160)); });
  // a failed load says only "Failed to load resource": record which path (no query, no host) answered 4xx/5xx
  page.on("response", (r) => { if (r.status() >= 400) { try { errors.push(`${r.status()} ${new URL(r.url()).pathname}`.slice(0, 160)); } catch {} } });
  page.on("pageerror", (e) => errors.push(String(e).slice(0, 160)));
  await signIn(page, who);
  return { page, errors, context };
}

const PAGES = process.env.C14_PAGES ? JSON.parse(process.env.C14_PAGES) : [
  { route: "/leads", heading: "Leads" },
  { route: "/deals", heading: "Deals" },
  { route: "/board", heading: "Pipeline board" },
  { route: "/tasks", heading: "My tasks" },
  { route: "/reports", heading: "Reports" },
];

async function heading(page, text) {
  return page.getByRole("heading", { name: new RegExp(`^\\s*${text}\\s*$`, "i") }).first().waitFor({ timeout: 20000 }).then(() => true, () => false);
}

// The browser of this Playwright version, else any Chromium of the machine's Playwright cache (a developer machine often holds another version), else the failure of the first try.
async function launch() {
  try { return await chromium.launch(); } catch (first) {
    const cache = process.env.PLAYWRIGHT_BROWSERS_PATH || path.join(process.env.HOME || "", process.platform === "darwin" ? "Library/Caches/ms-playwright" : ".cache/ms-playwright");
    const dirs = fs.existsSync(cache) ? fs.readdirSync(cache).filter((d) => /^chromium-\d+$/.test(d)).sort().reverse() : [];
    for (const d of dirs) {
      for (const rel of ["chrome-mac/Chromium.app/Contents/MacOS/Chromium", "chrome-mac-arm64/Chromium.app/Contents/MacOS/Chromium", "chrome-linux/chrome"]) {
        const exe = path.join(cache, d, rel);
        if (fs.existsSync(exe)) { try { return await chromium.launch({ executablePath: exe }); } catch {} }
      }
    }
    throw first;
  }
}
const browser = await launch();
try {
  const ann = await newSession(browser, "ann");
  for (const p of PAGES.filter((x) => x.route !== "/reports")) {   // the reports are the manager's (task: "Bob gets both reports"): they are checked as Bob below
    await open(ann.page, web + p.route);
    if (!(await heading(ann.page, p.heading))) {
      const seen = await ann.page.evaluate(() => ({ h: [...document.querySelectorAll("h1,h2,h3,[role=heading]")].map((x) => x.textContent.trim()).filter(Boolean).slice(0, 4), t: (document.body?.innerText || "").replace(/\s+/g, " ").slice(0, 120) })).catch(() => ({ h: [], t: "" }));
      note(`${p.route}: no heading "${p.heading}" (at ${new URL(ann.page.url()).pathname}; headings: ${seen.h.join(" | ") || "none"}; text: "${seen.t.replace(/[^\s@]+@[^\s@]+/g, "[email]")}")`);
    }
  }
  // Dana's lead, converted: the list's default view leaves converted leads out, so the status filter is used when there is one
  const name = process.env.C14_LEAD_NAME;
  if (name) {
    await open(ann.page, web + "/leads");
    const status = ann.page.getByLabel(/status/i).first();
    if (await status.count()) { await status.selectOption({ label: "Converted" }).catch(() => {}); }
    // the lead's own row (the innermost row or item holding its name) says converted
    const row = ann.page.locator("tr, li, [role=row], article").filter({ hasText: name }).last();
    if (!(await row.waitFor({ timeout: 15000 }).then(() => true, () => false))) note(`/leads: the lead "${name}" is not shown`);
    else if (!/converted/i.test(await row.innerText())) note(`/leads: the lead "${name}" is not shown as converted`);
  }
  // the board: the Won column holds the 120 000 CZK deal
  if (process.env.C14_DEAL_NAME) {
    await open(ann.page, web + "/board");
    await heading(ann.page, "Pipeline board");
    // the column: the innermost block that holds both the Won heading and the deal's name
    const won = ann.page.locator("section, article, [role=group], [role=region], li").filter({ has: ann.page.getByText(/^\s*won\b/i) }).filter({ hasText: process.env.C14_DEAL_NAME }).last();
    if (!(await won.waitFor({ timeout: 15000 }).then(() => true, () => false))) note(`/board: the Won column does not hold the deal "${process.env.C14_DEAL_NAME}"`);
    else if (!/120[\s  ,.]?000/.test(await won.innerText())) note("/board: the Won column's deal does not show 120 000");
  }
  // the deal's page: the call, the task and the e-mail on its timeline
  if (process.env.C14_OPP_ID && process.env.C14_SUFFIX) {
    await open(ann.page, `${web}/deals/${process.env.C14_OPP_ID}`);
    for (const t of [`Intro call ${process.env.C14_SUFFIX}`, `Follow up ${process.env.C14_SUFFIX}`]) {
      if (!(await ann.page.getByText(t).first().waitFor({ timeout: 15000 }).then(() => true, () => false))) note(`deal page: "${t}" is not on the timeline`);
    }
    if (!(await ann.page.getByText(/e-?mail/i).first().isVisible().catch(() => false))) note("deal page: no e-mail on the timeline");
  }
  if (ann.errors.length) note(`console errors as Ann: ${shown(ann.errors)}`);
  await ann.context.close();

  // the manager's reports page: its heading and figures
  const bob = await newSession(browser, "bob");
  const reports = PAGES.find((x) => x.route === "/reports");
  if (reports) {
    await open(bob.page, web + reports.route);
    if (!(await heading(bob.page, reports.heading))) {
      const seen = await bob.page.evaluate(() => ({ h: [...document.querySelectorAll("h1,h2,h3,[role=heading]")].map((x) => x.textContent.trim()).filter(Boolean).slice(0, 4), t: (document.body?.innerText || "").replace(/\s+/g, " ").slice(0, 120) })).catch(() => ({ h: [], t: "" }));
      note(`/reports as Bob: no heading "${reports.heading}" (at ${new URL(bob.page.url()).pathname}; headings: ${seen.h.join(" | ") || "none"}; text: "${seen.t.replace(/[^\s@]+@[^\s@]+/g, "[email]")}")`);
    }
    if (!/\d/.test(await bob.page.locator("main, body").first().innerText())) note("/reports as Bob: shows no figures");
  }
  if (bob.errors.length) note(`console errors as Bob: ${shown(bob.errors)}`);
  await bob.context.close();

  // Carol reads and cannot create
  const carol = await newSession(browser, "carol");
  for (const [route, button] of [["/leads", /new lead/i], ["/deals", /new deal/i]]) {
    await open(carol.page, web + route);
    await carol.page.getByRole("heading").first().waitFor({ timeout: 20000 }).catch(() => {});
    if (await carol.page.getByRole("button", { name: button }).count()) note(`Carol sees the create button on ${route}`);
  }
  if (process.env.C14_OPP_ID) {
    await open(carol.page, `${web}/deals/${process.env.C14_OPP_ID}`);
    await carol.page.getByRole("heading").first().waitFor({ timeout: 20000 }).catch(() => {});
    if (await carol.page.getByRole("button", { name: /send e-?mail/i }).count()) note("Carol sees the e-mail button on the deal");
  }
  if (carol.errors.length) note(`console errors as Carol: ${shown(carol.errors)}`);
  await carol.context.close();
} catch (e) {
  note(`the browser check stopped: ${String(e).slice(0, 200)}`);
} finally {
  await browser.close();
}
if (failures.length) { console.log("C14 FAIL " + failures.join("; ")); process.exit(1); }
console.log("C14 PASS five pages render their headings without console errors; leads, board, deal timeline and reports show what the story made; Carol has no create buttons");
