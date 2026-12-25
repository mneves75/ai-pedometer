// Checks the public site (docs/) in headless Chrome: cold cache, throttled network, four widths, both themes.
//   PLAYWRIGHT_MODULE=/absolute/path/to/playwright/index.mjs \
//   PLAYWRIGHT_EXECUTABLE_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" node Scripts/check-site.mjs
// Exits nonzero on a stale CSP hash, any layout shift (with or without recent input), any element that moves
// or changes size when it should not, a console error, a failed or third-party request, or horizontal overflow.
// SITE_SHOTS=/some/dir also saves a full-page screenshot of every width and theme.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer } from "node:http";
import { extname } from "node:path";
import { gzipSync } from "node:zlib";

const docs = new URL("../docs/", import.meta.url);
const published = /^\/docs\/(index\.html|privacy\.html|favicon\.png|site\.webmanifest|assets\/product\/[\w-]+\.(?:avif|png))$/;
const mime = {
  ".avif": "image/avif", ".html": "text/html; charset=utf-8", ".png": "image/png", ".webmanifest": "application/manifest+json",
};
const privacyPolicy = "https://www.conhecendotudo.com.br/en/apps/privacy/aipedometer/";
const textColor = { light: "rgb(12, 29, 22)", dark: "rgb(244, 248, 245)" };
const scenarios = [[320, 568], [390, 844], [768, 900], [1440, 900]]
  .flatMap(([width, height]) => ["light", "dark"].map(scheme => ({ width, height, scheme })));
const servers = [];

// The pages allow their inline style and script by hash. A hash that no longer matches makes the browser
// drop the block without any visible error in the source, so the expected value is recomputed here.
function staleHashes(file) {
  const html = readFileSync(new URL(file, docs), "utf8");
  const policy = /http-equiv="Content-Security-Policy" content="([^"]*)"/.exec(html)?.[1] ?? "";
  return ["style", "script"].flatMap(tag => {
    const expected = [...html.matchAll(new RegExp(`<${tag}>([^]*?)</${tag}>`, "g"))]
      .map(block => `'sha256-${createHash("sha256").update(block[1]).digest("base64")}'`).join(" ");
    const actual = new RegExp(`${tag}-src ([^;]*)`).exec(policy)?.[1] ?? "";
    return expected === actual ? [] : [`${file}: ${tag}-src is "${actual}" but its inline ${tag} needs "${expected}"`];
  });
}

// One server per scenario, so each counts its own HTTP/1.1 bytes: headers included, TCP excluded, text gzipped.
async function serve() {
  const log = [];
  const read = new WeakMap();
  const server = createServer((req, res) => {
    const file = published.exec(req.url)?.[1];
    if (!file) return res.writeHead(404).end();
    const type = mime[extname(file)];
    const compress = !type.startsWith("image/");
    const data = readFileSync(new URL(file, docs));
    const body = compress ? gzipSync(data) : data;
    const { socket } = req;
    const sent = socket.bytesRead - (read.get(socket) ?? 0);
    read.set(socket, socket.bytesRead);
    const before = socket.bytesWritten;
    if (compress) res.setHeader("Content-Encoding", "gzip");
    res.writeHead(200, { "Content-Type": type, "Content-Length": body.length, "Cache-Control": "no-store" });
    res.end(body);
    log.push({ path: file, sent, received: socket.bytesWritten - before });
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  servers.push(server);
  return { log, origin: `http://127.0.0.1:${server.address().port}` };
}

function bytes(log) {
  const sum = key => log.reduce((total, entry) => total + entry[key], 0);
  return { requests: log.length, sent: sum("sent"), received: sum("received"), total: sum("sent") + sum("received") };
}

// Runs in the page before any of its own code.
function observe() {
  const name = el => el.localName + (el.id ? "#" + el.id : "") + (el.classList[0] ? "." + el.classList[0] : "");
  const path = el => {
    const parts = [];
    for (let node = el; node && node !== document.body; node = node.parentElement) {
      parts.unshift(`${name(node)}[${[...node.parentElement.children].indexOf(node)}]`);
    }
    return parts.join(" > ");
  };
  window.__path = path;
  window.__shifts = [];
  new PerformanceObserver(list => {
    for (const entry of list.getEntries()) {
      window.__shifts.push({
        ms: Math.round(entry.startTime), value: Number(entry.value.toFixed(5)), input: entry.hadRecentInput,
        nodes: entry.sources.map(source => (source.node?.nodeType === 1 ? path(source.node) : "(text or removed node)")),
      });
    }
  }).observe({ type: "layout-shift", buffered: true });
  // The box of every element that has one. The Layout Instability API misses a box that changes size without
  // moving a neighbor. Hidden elements are left out: they report an empty box at the viewport origin, which
  // would look like a move as soon as the page scrolls.
  const rects = () => {
    const boxes = {};
    for (const el of document.body.querySelectorAll("*")) {
      if (!el.getClientRects().length) continue;
      const pinned = el.closest("header, .skip-link");
      const box = el.getBoundingClientRect();
      boxes[path(el)] = [box.x + (pinned ? 0 : scrollX), box.y + (pinned ? 0 : scrollY), box.width, box.height]
        .map(value => Math.round(value * 10) / 10);
    }
    return boxes;
  };
  // Measured only at rest: press feedback has finished and a scroll (focus or anchor) has stopped.
  window.__rest = async () => {
    await Promise.all(document.getAnimations().map(animation => animation.finished.catch(() => {})));
    for (let last, same = 0; same < 3; same = scrollY === last ? same + 1 : 0, last = scrollY) {
      await new Promise(requestAnimationFrame);
    }
  };
  window.__rects = async () => (await window.__rest(), rects());
  new PerformanceObserver((list, observer) => {
    observer.disconnect();
    window.__painted = { rects: rects(), color: getComputedStyle(document.body).color };
  }).observe({ type: "paint", buffered: true });
}

function moved(before, after) {
  return Object.keys(before)
    .filter(key => after[key] && before[key].some((value, i) => Math.abs(value - after[key][i]) > 0.5))
    .map(key => `${key} [${before[key]}] -> [${after[key]}]`);
}

async function open(browser, { width, height, scheme }) {
  const site = await serve();
  const mobile = width < 768;
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: mobile ? 2 : 1, isMobile: mobile, hasTouch: mobile, colorScheme: scheme,
  });
  context.setDefaultTimeout(120_000);
  const page = await context.newPage();
  const problems = [];
  const expected = [];
  const report = message => { if (!expected.some(text => message.includes(text))) problems.push(message); };
  page.on("pageerror", error => report(`page error: ${error.message}`));
  page.on("console", message => { if (message.type() === "error") report(`console: ${message.text()}`); });
  // With the cache disabled, Chrome fetches the favicon again after an anchor jump, and a reload cancels that
  // fetch. That is this harness's doing, not the site's, so a cancelled favicon is not a failure.
  page.on("requestfailed", request => {
    const reason = request.failure()?.errorText;
    if (!(reason === "net::ERR_ABORTED" && request.url().endsWith("/favicon.png"))) report(`failed: ${request.url()} ${reason}`);
  });
  page.on("response", response => { if (!response.ok()) report(`${response.status()}: ${response.url()}`); });
  page.on("request", request => { if (!request.url().startsWith(site.origin)) report(`third party: ${request.url()}`); });
  const devtools = await context.newCDPSession(page);
  await devtools.send("Network.enable");
  await devtools.send("Network.setCacheDisabled", { cacheDisabled: true });
  await devtools.send("Network.emulateNetworkConditions", {
    offline: false, latency: 150, downloadThroughput: 200_000, uploadThroughput: 93_750, connectionType: "cellular3g",
  });
  await page.addInitScript(observe);

  let still;
  const rects = () => page.evaluate(() => window.__rects());
  return {
    page, site, problems, expected,
    // Waits for the first paint and for the network to go quiet, then compares the two.
    async loaded() {
      await page.waitForLoadState("networkidle");
      const painted = await (await page.waitForFunction(() => window.__painted)).jsonValue();
      still = await rects();
      problems.push(...moved(painted.rects, still).map(change => `between first paint and load: ${change}`));
      return painted;
    },
    // Nothing may have moved or changed size since the page finished loading.
    async expectStill(step) {
      problems.push(...moved(still, await rects()).map(change => `${step}: ${change}`));
    },
    // Shift entries die with their document, so collect them before a reload and at the end.
    async collectShifts(step) {
      const shifts = await page.evaluate(() => window.__shifts.splice(0));
      problems.push(...shifts.map(shift => `layout shift ${step}: ${JSON.stringify(shift)}`));
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      if (overflow > 0) problems.push(`${step}: page is ${overflow}px wider than the viewport`);
    },
    close: () => context.close(),
  };
}

async function checkIndex(tab, { width, scheme }) {
  const other = scheme === "dark" ? "light" : "dark";
  const { page, site, expectStill } = tab;
  const bodyColor = () => page.evaluate(() => getComputedStyle(document.body).color);
  const theme = page.getByRole("button", { name: "Switch color theme" });
  const menu = page.getByRole("button", { name: "Menu" });
  const nav = page.getByRole("navigation", { name: "Primary" });
  const step = name => page.getByRole("radio", { name: new RegExp(`^${name}`) });
  const shotLoaded = key => page.waitForFunction(value => {
    const shot = document.querySelector(`.device-frame .${value}`);
    return shot.checkVisibility() && shot.complete && shot.naturalWidth > 0;
  }, key);
  const jump = async link => {
    const hash = new URL(await link.getAttribute("href"), page.url()).hash;
    await link.click();
    assert.equal(new URL(page.url()).hash, hash);
    await page.evaluate(() => window.__rest());
    const offset = await page.evaluate(() => (location.hash === "#top" ? scrollY
      : document.querySelector(location.hash).getBoundingClientRect().top - document.querySelector("header").offsetHeight));
    if (offset < -1 || offset > 16) tab.problems.push(`jump to ${hash}: the target is ${offset}px from the bottom of the header`);
    await expectStill(`jump to ${hash}`);
  };

  await page.goto(`${site.origin}/docs/index.html`);
  const painted = await tab.loaded();
  assert.equal(painted.color, textColor[scheme], "first paint used the wrong theme");
  await page.waitForFunction(() => [...document.querySelectorAll(".phone")].every(phone => !phone.checkVisibility() || phone.complete));
  await expect(() => site.log.some(entry => entry.path === "favicon.png"), "the favicon was never requested");
  const firstLoad = bytes(site.log);
  // The two phones behind the hero card are only there when the window is wide enough to see them.
  const phones = width > 640 ? ["assets/product/active-workout.avif", "assets/product/badges.avif"] : [];
  assert.deepEqual(site.log.map(entry => entry.path).sort(), [...phones, "favicon.png", "index.html"], "first-load requests");
  // Only an image in the first viewport may load eagerly, and every image reserves its box.
  tab.problems.push(...await page.evaluate(() => [...document.images].flatMap(img => [
    img.loading !== "lazy" && img.getBoundingClientRect().top >= innerHeight ? `eager image below the first viewport: ${img.src}` : [],
    img.getAttribute("width") && img.getAttribute("height") ? [] : `image without width and height: ${img.src}`,
  ].flat())));
  const hasMenu = await menu.isVisible();
  assert.equal(hasMenu, width < 1056);

  // The transfer sample is the same walkthrough as before: both themes, the menu, four anchors, four steps.
  for (const expected of [other, scheme]) {
    await theme.click();
    assert.equal(await bodyColor(), textColor[expected]);
    assert.equal(await page.evaluate(() => localStorage.getItem("aip-theme")), expected === scheme ? null : expected);
    await expectStill(`theme switched to ${expected}`);
  }
  // A message from another tab only says that the theme changed. It can arrive after a newer choice in this tab,
  // so what is saved decides, not the value in the message.
  for (const [saved, message, expected] of [[other, other, other], [null, null, scheme], [null, other, scheme]]) {
    await page.evaluate(([value, newValue]) => {
      value ? localStorage.setItem("aip-theme", value) : localStorage.removeItem("aip-theme");
      dispatchEvent(new StorageEvent("storage", { key: "aip-theme", newValue }));
    }, [saved, message]);
    assert.equal(await bodyColor(), textColor[expected], `another tab said ${message} while ${saved} is saved`);
  }
  if (hasMenu) {
    await menu.click();
    await nav.waitFor();
    await expectStill("menu opened");
    await page.keyboard.press("Escape");
    await nav.waitFor({ state: "hidden" });
    assert.ok(await menu.evaluate(el => el === document.activeElement), "Escape did not return focus to Menu");
    await expectStill("menu closed");
  }
  for (const name of ["Flow", "Why", "Features", "Privacy"]) {
    if (hasMenu) await menu.click();
    await jump(nav.getByRole("link", { name }));
    if (hasMenu) await nav.waitFor({ state: "hidden" });
    if (name !== "Flow") continue;
    for (const [label, key, tag] of [["Track", "track", "Daily context"], ["Train", "train", "Focused tracking"],
      ["Progress", "progress", "Milestones"], ["Start", "start", "First step"]]) {
      await step(label).click();
      await shotLoaded(key);
      assert.equal(await page.locator("#flow :checked").count(), 1);
      assert.deepEqual(await page.locator(".flow-captions .tag").filter({ visible: true }).allTextContents(), [tag]);
      assert.equal(await page.locator(".device-frame img").filter({ visible: true }).count(), 1);
      await expectStill(`step ${label}`);
    }
  }
  const walkthrough = bytes(site.log);
  const paths = site.log.map(entry => entry.path);
  assert.equal(paths.filter(path => path.endsWith(".avif")).length, 4, `each screenshot loads once: ${paths}`);
  // With the cache disabled, Chrome fetches the favicon again after an anchor jump. A visitor's browser
  // would not, so those repeats are reported apart from the page's own transfer.
  const faviconRepeats = bytes(site.log.filter(entry => entry.path === "favicon.png").slice(1));

  // Everything below is outside the transfer sample.
  await jump(page.getByRole("link", { name: "See the app" }));
  await jump(page.getByRole("link", { name: "AIPedometer home" }));
  await tab.collectShifts("on load and through the walkthrough");

  // A screenshot that fails: the step still changes, nothing moves, and choosing it again retries.
  tab.expected.push("dashboard.avif", "net::ERR_FAILED");
  await page.route("**/dashboard.avif", route => route.abort(), { times: 1 });
  await page.reload();
  await tab.loaded();
  const failure = page.waitForEvent("requestfailed");
  await step("Track").click();
  await failure;
  await page.waitForFunction(() => document.querySelector(".device-frame .track").complete);
  assert.ok(await step("Track").isChecked());
  await expectStill("screenshot failed to load");
  await step("Start").click();
  await step("Track").click();
  await shotLoaded("track");
  await expectStill("screenshot retried");
  await step("Start").click();

  // A saved theme is applied before first paint. The address loses its fragment first, because a fragment
  // would start keyboard navigation at its target instead of at the top of the page.
  await theme.click();
  await tab.collectShifts("around the failed screenshot");
  await page.evaluate(() => history.replaceState(null, "", location.pathname));
  await page.reload();
  assert.equal((await tab.loaded()).color, textColor[other], "saved theme flashed on reload");

  // Keyboard: every tab stop shows a focus ring, is on screen and clear of the sticky header.
  const stops = await page.evaluate(() => [...document.querySelectorAll("a[href], button, input:checked")]
    .filter(el => el.checkVisibility()).length);
  const visited = new Set();
  for (let i = 0; i < stops; i += 1) {
    await page.keyboard.press("Tab");
    const focus = await page.evaluate(async () => {
      await window.__rest();
      const el = document.activeElement;
      const box = el.getBoundingClientRect();
      const style = getComputedStyle(el);
      return {
        path: window.__path(el), top: box.top, bottom: box.bottom, viewport: innerHeight,
        ring: style.outlineStyle !== "none" && parseFloat(style.outlineWidth) >= 2,
        clear: el.closest("header, .skip-link") ? 0 : document.querySelector("header").getBoundingClientRect().bottom,
      };
    });
    visited.add(focus.path);
    if (i === 0) assert.match(focus.path, /skip-link/, "the skip link is not the first tab stop");
    if (!focus.ring) tab.problems.push(`keyboard: no focus ring on ${focus.path}`);
    if (focus.top < focus.clear - 1 || focus.bottom > focus.viewport + 1) {
      tab.problems.push(`keyboard: ${focus.path} is focused out of view or under the header ${JSON.stringify(focus)}`);
    }
  }
  assert.equal(visited.size, stops, `Tab reached ${visited.size} of ${stops} controls`);
  await expectStill("keyboard tab pass");
  await page.locator(".skip-link").focus();
  await page.keyboard.press("Enter");
  assert.equal(new URL(page.url()).hash, "#content");
  await page.keyboard.press("Tab");
  assert.ok(await page.evaluate(() => Boolean(document.activeElement.closest("main"))), "the skip link did not move focus into main");
  await step("Start").focus();
  await page.keyboard.press("ArrowDown");
  assert.ok(await step("Track").isChecked(), "arrow keys do not move between steps");
  await shotLoaded("track");
  await expectStill("step chosen with arrow keys");
  await page.keyboard.press("ArrowUp");
  if (hasMenu) {
    await menu.focus();
    await page.keyboard.press("Enter");
    await nav.waitFor();
    await page.keyboard.press("Tab");
    assert.equal(await page.evaluate(() => document.activeElement.textContent), "Why");
    await page.keyboard.press("Enter");
    await nav.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, "#why");
  }
  await theme.click();
  assert.equal(await bodyColor(), textColor[scheme]);
  await expectStill("after the keyboard pass");
  await tab.collectShifts("after reloading with a saved theme");

  // Reduced motion: nothing is left that animates.
  await page.emulateMedia({ reducedMotion: "reduce" });
  tab.problems.push(...await page.evaluate(() => [...document.querySelectorAll("*")]
    .filter(el => /[1-9]/.test(getComputedStyle(el).transitionDuration + getComputedStyle(el).animationDuration))
    .map(el => `reduced motion: ${window.__path(el)} still animates`)));

  const shot = async name => {
    if (!process.env.SITE_SHOTS) return;
    await page.evaluate(() => scrollTo(0, 0));
    await page.screenshot({ path: `${process.env.SITE_SHOTS}/index-${width}-${name}.jpg`, fullPage: true, quality: 80 });
  };
  for (const mode of [scheme, other]) {
    await shot(mode);
    await theme.click();
  }
  // Twice the size: nothing runs off the side. A wide window is zoomed to 200%, which halves its width in
  // CSS pixels. A phone cannot get narrower, so there the text alone doubles.
  if (width < 640) await page.evaluate(() => { document.documentElement.style.fontSize = "200%"; });
  else await page.setViewportSize({ width: width / 2, height: 450 });
  const overflow = await page.evaluate(async () => (await window.__rest(), document.documentElement.scrollWidth - innerWidth));
  if (overflow > 0) tab.problems.push(`at 200%: page is ${overflow}px wider than the viewport`);
  await shot(`${scheme}-200`);
  return { firstLoad, walkthrough, faviconRepeats };
}

// privacy.html redirects at once to a page outside this repository. The redirect is stopped so the page's
// own layout can be checked, and its fallback links are compared with the target.
async function checkPrivacy(tab, { width, scheme }) {
  const { page, site } = tab;
  let redirect;
  tab.expected.push(privacyPolicy);
  await page.route(url => url.origin !== site.origin, route => {
    redirect = route.request().url();
    return route.abort("aborted");
  });
  await page.goto(`${site.origin}/docs/privacy.html`);
  const painted = await tab.loaded();
  await expect(() => redirect, "privacy.html did not redirect");
  assert.equal(redirect, privacyPolicy);
  assert.equal(painted.color, { light: "rgb(0, 0, 0)", dark: "rgb(255, 255, 255)" }[scheme]);
  assert.deepEqual(await page.getByRole("link").evaluateAll(links => links.map(link => link.href)),
    [privacyPolicy, "https://www.conhecendotudo.com.br/pt/apps/privacidade/aipedometer/"]);
  await page.keyboard.press("Tab");
  await tab.expectStill("first link focused");
  await tab.collectShifts("on load");
  await expect(() => site.log.some(entry => entry.path === "favicon.png"), "the favicon was never requested");
  if (process.env.SITE_SHOTS) await page.screenshot({ path: `${process.env.SITE_SHOTS}/privacy-${width}-${scheme}.jpg`, quality: 85 });
  return { firstLoad: bytes(site.log) };
}

async function expect(condition, message) {
  for (let waited = 0; !condition(); waited += 100) {
    assert.ok(waited < 60_000, message);
    await new Promise(resolve => setTimeout(resolve, 100));
  }
}

async function run(browser, check, scenario) {
  const tab = await open(browser, scenario);
  let result = {};
  let threw = false;
  try {
    result = await check(tab, scenario);
  } catch (error) {
    threw = true;
    tab.problems.push(`${error.name}: ${error.message}`.split("\n", 3).join(" | "));
  }
  await tab.close();
  const { width, height, scheme } = scenario;
  return { page: check === checkIndex ? "index.html" : "privacy.html", width, height, scheme, ...result, failures: tab.problems, threw };
}

const stale = ["index.html", "privacy.html"].flatMap(staleHashes);
for (const problem of stale) console.log(`  FAIL ${problem}`);
let failed = stale.length;
if (!failed) {
  const { chromium } = await import(process.env.PLAYWRIGHT_MODULE ?? "playwright");
  const browser = await chromium.launch({ executablePath: process.env.PLAYWRIGHT_EXECUTABLE_PATH });
  try {
    const jobs = scenarios.flatMap(scenario => [checkIndex, checkPrivacy].map(check => [check, scenario]));
    const results = await Promise.all(jobs.map(job => run(browser, ...job)));
    for (const [i, first] of results.entries()) {
      // A busy machine can starve a page past a timeout. A scenario that stopped that way runs once more,
      // alone; whatever it had already found (shifts, errors) still counts.
      const { threw, failures, ...result } = first.threw ? await run(browser, ...jobs[i]) : first;
      const kept = first.threw ? first.failures.slice(0, -1) : [];
      if (first.threw) result.retried = first.failures.at(-1);
      console.log(JSON.stringify(result));
      for (const failure of [...kept, ...failures]) console.log(`  FAIL ${failure}`);
      failed += kept.length + failures.length;
    }
  } finally {
    await browser.close();
    for (const server of servers) server.close();
  }
}
console.log(failed ? `${failed} problem(s) found` : `ok: ${scenarios.length} width and theme combinations on 2 pages, no shifts, errors or failed requests`);
process.exitCode = failed ? 1 : 0;
