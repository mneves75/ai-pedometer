// Run with the same Playwright installation as brag-output/work/render.mjs:
// PLAYWRIGHT_MODULE=/absolute/path/to/playwright/index.mjs node Scripts/check-site.mjs
// Set PLAYWRIGHT_EXECUTABLE_PATH for system Chrome. Repeat in fresh contexts for medians.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { extname } from "node:path";
import { gzipSync } from "node:zlib";

const { chromium } = await import(process.env.PLAYWRIGHT_MODULE ?? "playwright");
const files = new Map();
const mime = { ".css": "text/css", ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".png": "image/png", ".webp": "image/webp" };
for (const name of ["index.html", "app.js", "styles.css", "favicon.png", "assets/product/app-icon.png",
  ...["onboarding", "dashboard", "badges", "active-workout"].map(key => `assets/product/${key}.webp`)]) {
  files.set("/docs/" + name, readFileSync(new URL("../docs/" + name, import.meta.url)));
}

// Count HTTP/1.1 request and response bytes including headers, excluding TCP/TLS overhead.
const requests = [];
const previousReads = new WeakMap();
const server = createServer((req, res) => {
  const data = files.get(req.url);
  if (!data) return res.writeHead(404).end();
  const type = mime[extname(req.url)];
  const compress = type.startsWith("text/");
  const body = compress ? gzipSync(data) : data;
  const socket = req.socket;
  const sent = socket.bytesRead - (previousReads.get(socket) ?? 0);
  previousReads.set(socket, socket.bytesRead);
  const before = socket.bytesWritten;
  if (compress) res.setHeader("Content-Encoding", "gzip");
  res.writeHead(200, { "Content-Type": type, "Content-Length": body.length, "Cache-Control": "no-store" });
  res.end(body);
  requests.push({ path: req.url, sent, received: socket.bytesWritten - before });
});

async function check(browser, width) {
  requests.length = 0;
  const mobile = width === 390;
  const page = await browser.newPage({
    viewport: { width, height: mobile ? 844 : 900 },
    deviceScaleFactor: mobile ? 2 : 1, isMobile: mobile, hasTouch: mobile,
  });
  const errors = [];
  page.on("pageerror", error => errors.push(String(error)));
  page.on("response", response => { if (!response.ok()) errors.push(response.url()); });
  const devtools = await page.context().newCDPSession(page);
  await devtools.send("Network.enable");
  await devtools.send("Network.setCacheDisabled", { cacheDisabled: true });
  await devtools.send("Network.emulateNetworkConditions", {
    offline: false, latency: 150, downloadThroughput: 200000, uploadThroughput: 93750, connectionType: "cellular3g",
  });
  await page.addInitScript(() => {
    window.shifts = [];
    new PerformanceObserver(list => {
      for (const entry of list.getEntries()) {
        window.shifts.push({
          ms: entry.startTime, value: entry.value, input: entry.hadRecentInput,
          nodes: entry.sources.map(({ node }) => node?.id || node?.className || node?.nodeName),
        });
      }
    }).observe({ type: "layout-shift", buffered: true });
  });
  await page.goto(`http://127.0.0.1:${server.address().port}/docs/index.html`);
  await page.waitForLoadState("networkidle");
  const initialRequests = requests.length;
  const button = name => page.getByRole("button", { name });
  const menu = button("Toggle navigation menu");
  for (const mode of ["dark", "light"]) {
    await button(`Switch to ${mode} mode`).click();
    assert.equal(await page.locator("html").getAttribute("data-theme"), mode);
  }
  if (mobile) {
    await menu.click();
    await page.keyboard.press("Escape");
    assert.equal(await menu.getAttribute("aria-expanded"), "false");
    assert.ok(await menu.evaluate(el => el === document.activeElement));
  }
  for (const name of ["Flow", "Why", "Features", "Privacy"]) {
    if (mobile) await menu.click();
    await page.getByRole("navigation").getByRole("link", { name }).click();
    assert.equal(new URL(page.url()).hash, "#" + name.toLowerCase());
    await page.waitForFunction(() => Math.abs(document.querySelector(location.hash).getBoundingClientRect().top
      - document.querySelector("header").offsetHeight) < 2);
    if (name !== "Flow") continue;
    const features = await page.locator("#features").evaluate(el => el.offsetTop);
    for (const key of ["Track", "Train", "Progress", "Start"]) {
      const choice = button(new RegExp("^" + key + " "));
      await choice.click();
      await page.waitForFunction(k => document.querySelector("[data-flow][aria-pressed=true]")?.dataset.flow === k
        && document.querySelector("#flow-image").naturalWidth > 0, key.toLowerCase());
      assert.equal(await page.locator("[data-flow][aria-pressed=true]").count(), 1);
      assert.equal(await page.locator("#features").evaluate(el => el.offsetTop), features);
    }
  }
  const { load, shifts, overflow } = await page.evaluate(() => ({
    load: performance.getEntriesByType("navigation")[0].loadEventEnd,
    shifts: window.shifts, overflow: document.documentElement.scrollWidth - innerWidth,
  }));
  const sent = requests.reduce((n, r) => n + r.sent, 0);
  const received = requests.reduce((n, r) => n + r.received, 0);
  console.log(JSON.stringify({ width, load, initialRequests, requests: requests.length, sent, received, shifts, errors }));
  assert.equal(overflow, 0);
  assert.deepEqual(shifts, []);
  const previews = requests.filter(r => r.path.endsWith(".webp")).map(r => r.path);
  assert.equal(previews.length, 4);
  assert.equal(new Set(previews).size, 4);

  // Exercise a failed preview and retry separately from the transfer sample.
  if (mobile) {
    await page.route("**/dashboard.webp", route => route.abort(), { times: 1 });
    await page.reload();
    const track = button(/^Track /);
    const failed = page.waitForEvent("requestfailed", request => request.url().endsWith("/dashboard.webp"));
    await track.click();
    await failed;
    await page.locator(".device-frame[aria-busy]").waitFor({ state: "detached" });
    assert.equal(await button(/^Start /).getAttribute("aria-pressed"), "true");
    await track.click();
    await page.getByRole("button", { name: /^Track /, pressed: true }).waitFor();
    assert.equal(await page.locator("#flow-label").textContent(), "Daily context");
  }
  assert.deepEqual(errors, []);
  await page.close();
}

const browser = await chromium.launch({ executablePath: process.env.PLAYWRIGHT_EXECUTABLE_PATH });
try {
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  for (const width of [390, 1440]) await check(browser, width);
} finally {
  await browser.close();
  server.close();
}
