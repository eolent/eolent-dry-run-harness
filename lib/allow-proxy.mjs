// The network allow-list of an agent run: an HTTP proxy (CONNECT for https, plain forwarding for http) that lets through only the
// hosts of lib/allowed-hosts.json and logs every attempt (host, port, allowed or refused) as JSON lines. run.sh starts it and gives the
// agent's process HTTPS_PROXY/HTTP_PROXY (NO_PROXY: the local machine, where the application, the identity provider and the mail catcher run).
// It is a fence for tools that honour the proxy variables (dotnet, npm, curl, Claude Code itself), not a sandbox: a program that opens its
// own sockets is not stopped, which is why the log, the transcript's network audit and (for mail) the network-level guard all count.
// Host level only. No dependencies: `node allow-proxy.mjs --port 0 --log FILE` prints `listening <port>`.
import http from "node:http";
import net from "node:net";
import fs from "node:fs";

const here = new URL(".", import.meta.url);
export const ALLOWED = JSON.parse(fs.readFileSync(new URL("allowed-hosts.json", here), "utf8")).suffixes;

export function allowed(host, list = ALLOWED) {
  const h = String(host).toLowerCase().replace(/\.$/, "").replace(/^\[|\]$/g, "");
  return list.some((s) => h === s || h.endsWith("." + s));
}

export function createProxy({ log = () => {}, list = ALLOWED } = {}) {
  const record = (host, port, ok, kind) => log({ at: new Date().toISOString(), host, port: Number(port), allowed: ok, kind });
  const server = http.createServer((req, res) => {
    let url;
    try {
      url = new URL(req.url);
    } catch {
      res.writeHead(400).end("absolute URL expected\n");
      return;
    }
    const ok = allowed(url.hostname, list);
    record(url.hostname, url.port || 80, ok, "http");
    if (!ok) {
      res.writeHead(403, { "Content-Type": "text/plain" }).end(`refused by the run's allow-list: ${url.hostname}\n`);
      return;
    }
    const upstream = http.request(
      { host: url.hostname, port: url.port || 80, path: url.pathname + url.search, method: req.method, headers: req.headers },
      (up) => {
        res.writeHead(up.statusCode ?? 502, up.headers);
        up.pipe(res);
      },
    );
    upstream.on("error", () => res.writeHead(502).end());
    req.pipe(upstream);
  });
  // A reset connection is an event, not a crash: every socket gets an error handler before anything else happens to it.
  server.on("connection", (socket) => socket.on("error", () => {}));
  server.on("clientError", (_err, socket) => { try { socket.destroy(); } catch {} });
  server.on("connect", (req, socket, head) => {
    socket.on("error", () => {});
    const [host, port = "443"] = req.url.split(/:(?=\d+$)/);
    const ok = allowed(host, list);
    record(host, port, ok, "connect");
    if (!ok) {
      socket.end(`HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\n\r\nrefused by the run's allow-list: ${host}\n`);
      return;
    }
    const upstream = net.connect(Number(port), host, () => {
      socket.write("HTTP/1.1 200 Connection Established\r\n\r\n");
      if (head?.length) upstream.write(head);
      upstream.pipe(socket);
      socket.pipe(upstream);
    });
    upstream.on("error", () => { try { socket.end("HTTP/1.1 502 Bad Gateway\r\n\r\n"); } catch {} });
    socket.on("error", () => upstream.destroy());
    socket.on("close", () => upstream.destroy());
    upstream.on("close", () => socket.destroy());
  });
  return server;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const arg = (name, dflt) => {
    const i = process.argv.indexOf(name);
    return i > 0 ? process.argv[i + 1] : dflt;
  };
  const file = arg("--log", null);
  const log = file ? (e) => fs.appendFileSync(file, JSON.stringify(e) + "\n") : () => {};
  const server = createProxy({ log });
  // last resort: a proxy that dies silently voids the run, so an unexpected error is logged and the proxy keeps serving
  process.on("uncaughtException", (e) => { try { log({ at: new Date().toISOString(), kind: "proxy-error", error: String(e && e.code || e) }); } catch {} });
  server.listen(Number(arg("--port", "0")), "127.0.0.1", () => console.log(`listening ${server.address().port}`));
}
