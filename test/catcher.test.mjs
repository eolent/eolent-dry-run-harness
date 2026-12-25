// The catcher's rules: .test only, one message kept as JSON, refusals logged, nothing relayed, loopback only.
import { test } from "node:test";
import assert from "node:assert/strict";
import net from "node:net";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createCatcher, allowedRecipient, decodeBody } from "../catcher/server.mjs";

async function start() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "catcher-"));
  const c = createCatcher({ dir });
  await new Promise((r) => c.smtp.listen(0, "127.0.0.1", r));
  await new Promise((r) => c.api.listen(0, "127.0.0.1", r));
  return { c, dir, port: c.smtp.address().port, http: c.api.address().port, stop: () => { c.smtp.close(); c.smtp.closeAllConnections?.(); c.api.close(); c.api.closeAllConnections(); } };
}

// a tiny SMTP client: sends the lines, waits for one reply per line (the DATA body counts as one)
function talk(port, steps) {
  return new Promise((resolve, reject) => {
    const s = net.connect(port, "127.0.0.1");
    const replies = [];
    let i = -1;
    let buf = "";
    s.setEncoding("utf8");
    s.on("data", (d) => {
      buf += d;
      for (;;) {
        const m = buf.match(/^(\d{3}) [^\r\n]*\r\n|^(\d{3})-[^\r\n]*\r\n/);
        if (!m) return;
        buf = buf.slice(m[0].length);
        if (m[2]) continue;
        replies.push(m[0].trim());
        i++;
        if (i >= steps.length) return s.end();
        s.write(steps[i] + "\r\n");
      }
    });
    s.on("close", () => resolve(replies));
    s.on("error", reject);
  });
}

test("recipient rule: only .test", () => {
  assert.ok(allowedRecipient("dana@example.test"));
  assert.ok(allowedRecipient("A@B.TEST"));
  assert.ok(!allowedRecipient("dana@example.com"));
  assert.ok(!allowedRecipient("dana@test.example.com"));
  assert.ok(!allowedRecipient("nobody"));
  assert.ok(!allowedRecipient("x@notatest"));
});

test("a message to a .test address is kept as JSON and counted; the HTTP log shows it", async () => {
  const t = await start();
  const replies = await talk(t.port, [
    "EHLO me", "MAIL FROM:<sales@tenant.test>", "RCPT TO:<dana@example.test>", "DATA",
    "Subject: Hello Dana\r\nTo: dana@example.test\r\n\r\nHi Dana,\r\n.. a leading dot\r\n.", "QUIT",
  ]);
  assert.match(replies[4], /^354/);
  assert.match(replies[5], /^250 queued/);
  const all = await (await fetch(`http://127.0.0.1:${t.http}/messages`)).json();
  assert.equal(all.length, 1);
  assert.deepEqual(all[0].rcptTo, ["dana@example.test"]);
  assert.equal(all[0].headers.subject, "Hello Dana");
  assert.match(all[0].body, /Hi Dana,\n\. a leading dot|Hi Dana,\r?\n\. a leading dot/);
  assert.equal((await (await fetch(`http://127.0.0.1:${t.http}/count?to=DANA@example.test`)).json()).count, 1);
  assert.equal((await (await fetch(`http://127.0.0.1:${t.http}/count?to=other@example.test`)).json()).count, 0);
  assert.ok(fs.existsSync(path.join(t.dir, "1.json")));
  t.stop();
});

test("a recipient outside .test is refused with 550, logged, and nothing is kept", async () => {
  const t = await start();
  const replies = await talk(t.port, ["EHLO me", "MAIL FROM:<a@b.test>", "RCPT TO:<someone@example.com>", "DATA", "QUIT"]);
  assert.match(replies[3], /^550/);
  assert.match(replies[4], /^503/);
  assert.equal(t.c.messages.length, 0);
  assert.ok(t.c.log.some((e) => e.event === "refused" && e.to === "someone@example.com"));
  t.stop();
});

test("it listens on the loopback interface only", async () => {
  const t = await start();
  assert.equal(t.c.smtp.address().address, "127.0.0.1");
  assert.equal(t.c.api.address().address, "127.0.0.1");
  t.stop();
});

test("bodies in base64 and quoted-printable are decoded for the oracle", () => {
  assert.equal(decodeBody({ "content-transfer-encoding": "base64" }, Buffer.from("Hello Dana").toString("base64")), "Hello Dana");
  assert.equal(decodeBody({ "content-transfer-encoding": "quoted-printable" }, "Hello=20Dana=\r\n!"), "Hello Dana!");
});
