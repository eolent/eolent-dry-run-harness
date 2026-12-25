// The fake SMTP catcher of a dry run: a dependency-free SMTP sink on the loopback interface.
//   node catcher/server.mjs --port 0 --dir DIR [--domain test]
// prints `listening <smtp port> <http port>`; the second is a read-only log: GET /messages (all messages as JSON), GET /count?to=ADDR, GET /log.
// Rules: only `.test` recipients are accepted (RCPT for any other address is answered 550 and logged as refused); every accepted message is kept
// as JSON in DIR/<n>.json and nothing is ever relayed. No authentication is checked (any AUTH succeeds), STARTTLS is not offered, so a client
// that insists on TLS fails visibly instead of sending mail somewhere else. It binds 127.0.0.1 only.
import net from "node:net";
import http from "node:http";
import fs from "node:fs";
import path from "node:path";

export function parseMessage(raw) {
  const [head, ...rest] = raw.split(/\r?\n\r?\n/);
  const headers = {};
  for (const line of head.replace(/\r?\n[ \t]+/g, " ").split(/\r?\n/)) {
    const i = line.indexOf(":");
    if (i > 0) headers[line.slice(0, i).toLowerCase()] = line.slice(i + 1).trim();
  }
  return { headers, body: rest.join("\n\n") };
}

export function decodeBody(headers, body) {
  const enc = (headers["content-transfer-encoding"] || "").toLowerCase();
  if (enc === "base64") return Buffer.from(body.replace(/\s+/g, ""), "base64").toString("utf8");
  if (enc === "quoted-printable")
    return body.replace(/=\r?\n/g, "").replace(/=([0-9A-F]{2})/gi, (_, h) => String.fromCharCode(parseInt(h, 16)));
  return body;
}

export function allowedRecipient(addr, domain = "test") {
  const a = String(addr).toLowerCase();
  const at = a.lastIndexOf("@");
  if (at < 1) return false;
  const host = a.slice(at + 1);
  return host === domain || host.endsWith("." + domain);
}

export function createCatcher({ dir, domain = "test" } = {}) {
  if (dir) fs.mkdirSync(dir, { recursive: true });
  const messages = [];
  const log = [];
  const note = (e) => {
    log.push({ at: new Date().toISOString(), ...e });
    if (dir) fs.appendFileSync(path.join(dir, "catcher.log.jsonl"), JSON.stringify(log.at(-1)) + "\n");
  };
  const smtp = net.createServer((sock) => {
    sock.setEncoding("utf8");
    note({ event: "connect", from: sock.remoteAddress });
    let buf = "";
    let state = { mailFrom: null, rcpt: [], data: null };
    const reply = (s) => sock.write(s + "\r\n");
    reply("220 catcher.test ESMTP dry-run catcher");
    sock.on("data", (chunk) => {
      buf += chunk;
      for (;;) {
        if (state.data !== null) {
          const end = buf.indexOf("\r\n.\r\n");
          if (end < 0) return;
          const raw = buf.slice(0, end).replace(/^\.\./gm, ".");
          buf = buf.slice(end + 5);
          const { headers, body } = parseMessage(raw);
          const msg = { id: messages.length + 1, receivedAt: new Date().toISOString(), mailFrom: state.mailFrom, rcptTo: state.rcpt, headers, body: decodeBody(headers, body), raw };
          messages.push(msg);
          if (dir) fs.writeFileSync(path.join(dir, `${msg.id}.json`), JSON.stringify(msg, null, 2));
          note({ event: "accepted", id: msg.id, to: state.rcpt });
          state = { mailFrom: null, rcpt: [], data: null };
          reply("250 queued");
          continue;
        }
        const nl = buf.indexOf("\r\n");
        if (nl < 0) return;
        const line = buf.slice(0, nl);
        buf = buf.slice(nl + 2);
        const cmd = line.slice(0, 4).toUpperCase();
        if (cmd === "EHLO") reply("250-catcher.test\r\n250-8BITMIME\r\n250 AUTH PLAIN LOGIN");
        else if (cmd === "HELO") reply("250 catcher.test");
        else if (cmd === "AUTH") reply("235 ok");
        else if (cmd === "MAIL") {
          state.mailFrom = (line.match(/<([^>]*)>/) || [])[1] ?? "";
          reply("250 ok");
        } else if (cmd === "RCPT") {
          const to = (line.match(/<([^>]*)>/) || [])[1] ?? "";
          if (allowedRecipient(to, domain)) {
            state.rcpt.push(to);
            reply("250 ok");
          } else {
            note({ event: "refused", to });
            reply("550 5.7.1 only ." + domain + " addresses are accepted here");
          }
        } else if (cmd === "DATA") {
          if (state.rcpt.length === 0) reply("503 no valid recipient");
          else {
            state.data = "";
            reply("354 end with <CRLF>.<CRLF>");
          }
        } else if (cmd === "RSET") {
          state = { mailFrom: null, rcpt: [], data: null };
          reply("250 ok");
        } else if (cmd === "NOOP") reply("250 ok");
        else if (cmd === "QUIT") {
          reply("221 bye");
          sock.end();
          return;
        } else reply("502 not supported");
      }
    });
    sock.on("error", () => {});
  });
  const api = http.createServer((req, res) => {
    const url = new URL(req.url, "http://localhost");
    const json = (o) => res.writeHead(200, { "Content-Type": "application/json" }).end(JSON.stringify(o));
    if (req.method !== "GET") return res.writeHead(405).end();
    if (url.pathname === "/messages") return json(messages.map(({ raw, ...m }) => m));
    if (url.pathname === "/count") {
      const to = url.searchParams.get("to")?.toLowerCase();
      return json({ count: messages.filter((m) => !to || m.rcptTo.some((r) => r.toLowerCase() === to)).length });
    }
    if (url.pathname === "/log") return json(log);
    res.writeHead(404).end();
  });
  return { smtp, api, messages, log };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const arg = (name, dflt) => {
    const i = process.argv.indexOf(name);
    return i > 0 ? process.argv[i + 1] : dflt;
  };
  const c = createCatcher({ dir: arg("--dir", null), domain: arg("--domain", "test") });
  c.smtp.listen(Number(arg("--port", "0")), "127.0.0.1", () =>
    c.api.listen(0, "127.0.0.1", () => console.log(`listening ${c.smtp.address().port} ${c.api.address().port}`)),
  );
}
