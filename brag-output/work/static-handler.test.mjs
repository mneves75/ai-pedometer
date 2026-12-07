import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { createStaticHandler } from "./static-handler.mjs";

const base = fs.mkdtempSync(path.join(os.tmpdir(), "render-handler-"));
const root = path.join(base, "work");
const sibling = path.join(base, "work-private");
fs.mkdirSync(root);
fs.mkdirSync(sibling);
fs.writeFileSync(path.join(root, "index.html"), "synthetic page");
fs.writeFileSync(path.join(root, "with space.html"), "encoded page");
fs.writeFileSync(path.join(root, "app.css"), "body{}");
fs.writeFileSync(path.join(root, "hero.webp"), Buffer.from([0x52, 0x49, 0x46, 0x46]));
fs.writeFileSync(path.join(root, "icon.PNG"), Buffer.from([0x89, 0x50, 0x4e, 0x47]));
fs.writeFileSync(path.join(sibling, "sentinel.txt"), "outside root");
fs.symlinkSync(path.join(sibling, "sentinel.txt"), path.join(root, "link.txt"));
fs.symlinkSync(path.join(root, "index.html"), path.join(root, "inside.html"));
after(() => fs.rmSync(base, { recursive: true }));

const handler = createStaticHandler(root);
const server = http.createServer(handler);
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
after(() => new Promise((resolve) => server.close(resolve)));

async function request(url, { method = "GET", headers = {} } = {}) {
  return await new Promise((resolve, reject) => {
    const req = http.request(
      { hostname: "127.0.0.1", port: server.address().port, path: url, method, headers },
      (res) => {
        let body = "";
        res.on("data", (chunk) => { body += chunk; });
        res.on("end", () => resolve({
          code: res.statusCode,
          body,
          type: res.headers["content-type"],
          nosniff: res.headers["x-content-type-options"],
          cache: res.headers["cache-control"],
          allow: res.headers.allow,
        }));
      }
    );
    req.on("error", reject);
    req.end();
  });
}

for (const url of ["/%2e%2e%2fwork-private/sentinel.txt", "/link.txt", "/missing", "/"]) {
  test(`rejects outside or absent file: ${url}`, async () => {
    const res = await request(url);
    assert.equal(res.code, 404);
    assert.equal(res.nosniff, "nosniff");
  });
}
for (const url of ["/%", "/%ZZ", "/%00"]) {
  test(`invalid path returns 400: ${url}`, async () => {
    assert.equal((await request(url)).code, 400);
    assert.equal((await request("/index.html")).code, 200);
  });
}
test("serves a valid encoded file with charset and security headers", async () => {
  const res = await request("/with%20space.html?cache=1");
  assert.equal(res.code, 200);
  assert.equal(res.body, "encoded page");
  assert.equal(res.type, "text/html; charset=utf-8");
  assert.equal(res.nosniff, "nosniff");
  assert.equal(res.cache, "no-store");
});
test("permits a symlink whose target stays inside root", async () => {
  assert.equal((await request("/inside.html")).body, "synthetic page");
});
test("serves .css, .webp, and uppercase .PNG with accurate MIME types", async () => {
  assert.equal((await request("/app.css")).type, "text/css; charset=utf-8");
  assert.equal((await request("/hero.webp")).type, "image/webp");
  assert.equal((await request("/icon.PNG")).type, "image/png");
});
test("supports HEAD without body and rejects non-GET/HEAD methods with 405", async () => {
  const head = await request("/index.html", { method: "HEAD" });
  assert.equal(head.code, 200);
  assert.equal(head.body, "");
  assert.equal(head.nosniff, "nosniff");
  const post = await request("/index.html", { method: "POST" });
  assert.equal(post.code, 405);
  assert.equal(post.allow, "GET, HEAD");
});
test("rejects oversized URLs above 2048 bytes with 414", async () => {
  const res = await request("/" + "a".repeat(2049));
  assert.equal(res.code, 414);
});
test("rejects non-loopback Host header (DNS-rebinding defense)", async () => {
  const res = await request("/index.html", { headers: { host: "evil.example:8080" } });
  assert.equal(res.code, 403);
});
test("rejects missing Host header", () => {
  let status = null;
  const res = {
    writeHead(code) { status = code; return this; },
    end() {},
  };
  handler({ method: "GET", url: "/index.html", headers: {} }, res);
  assert.equal(status, 403);
});
