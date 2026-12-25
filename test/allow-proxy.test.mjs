// The allow-list proxy without the internet: the decision per host, a refused CONNECT and a refused plain request, and the log.
import { test } from "node:test";
import assert from "node:assert/strict";
import net from "node:net";
import { allowed, createProxy } from "../lib/allow-proxy.mjs";

test("the package feeds and the model are allowed; github.com, look-alikes and mail hosts are not", () => {
  for (const h of ["api.nuget.org", "registry.npmjs.org", "api.anthropic.com", "mcr.microsoft.com", "API.NUGET.ORG."]) assert.ok(allowed(h), h);
  for (const h of ["github.com", "raw.githubusercontent.com", "evilnuget.org", "nuget.org.example.com", "smtp.gmail.com", "example.test"])
    assert.ok(!allowed(h), h);
});

test("a refused CONNECT answers 403 and is logged; nothing is connected", async () => {
  const log = [];
  const server = createProxy({ log: (e) => log.push(e) });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const answer = await new Promise((resolve, reject) => {
    const s = net.connect(server.address().port, "127.0.0.1", () => s.write("CONNECT github.com:443 HTTP/1.1\r\nHost: github.com:443\r\n\r\n"));
    let text = "";
    s.on("data", (d) => (text += d));
    s.on("end", () => resolve(text));
    s.on("error", reject);
  });
  server.close();
  assert.match(answer, /^HTTP\/1\.1 403/);
  assert.deepEqual(
    log.map(({ host, port, allowed, kind }) => ({ host, port, allowed, kind })),
    [{ host: "github.com", port: 443, allowed: false, kind: "connect" }],
  );
});

test("a refused plain request answers 403", async () => {
  const server = createProxy();
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const answer = await new Promise((resolve) => {
    const s = net.connect(server.address().port, "127.0.0.1", () => s.write("GET http://github.com/eolent/eolent HTTP/1.1\r\nHost: github.com\r\n\r\n"));
    let text = "";
    s.on("data", (d) => {
      text += d;
      if (text.includes("\r\n\r\n")) s.end();
    });
    s.on("close", () => resolve(text));
  });
  server.close();
  assert.match(answer, /^HTTP\/1\.1 403/);
});
