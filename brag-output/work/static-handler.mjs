import fs from "node:fs";
import path from "node:path";

const MAX_URL_LENGTH = 2048;
const ALLOWED_METHODS = new Set(["GET", "HEAD"]);
const SECURITY_HEADERS = {
  "x-content-type-options": "nosniff",
  "cache-control": "no-store",
};

const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".png": "image/png",
  ".webp": "image/webp",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
};

const ALLOWED_HOST = /^(127\.0\.0\.1|localhost|\[::1\])(:\d{1,5})?$/i;

function respondError(res, status, extraHeaders = {}) {
  res.writeHead(status, { ...SECURITY_HEADERS, ...extraHeaders }).end();
}

export function createStaticHandler(rootDir) {
  const canonicalRoot = fs.realpathSync(rootDir);
  return (req, res) => {
    const method = (req.method || "GET").toUpperCase();
    if (!ALLOWED_METHODS.has(method)) {
      return respondError(res, 405, { allow: "GET, HEAD" });
    }
    if (!ALLOWED_HOST.test(req.headers?.host || "")) {
      return respondError(res, 403);
    }
    const rawUrl = req.url || "/";
    if (rawUrl.length > MAX_URL_LENGTH) {
      return respondError(res, 414);
    }

    let pathname;
    try {
      pathname = decodeURIComponent(new URL(rawUrl, "http://localhost").pathname);
    } catch {
      return respondError(res, 400);
    }
    if (pathname.includes("\0")) return respondError(res, 400);

    let file;
    try {
      file = fs.realpathSync(path.resolve(canonicalRoot, `.${pathname}`));
    } catch {
      return respondError(res, 404);
    }
    const rel = path.relative(canonicalRoot, file);
    if (!rel || rel.startsWith("..") || path.isAbsolute(rel)) return respondError(res, 404);

    let stat;
    try {
      stat = fs.statSync(file);
    } catch {
      return respondError(res, 404);
    }
    if (!stat.isFile()) return respondError(res, 404);

    const contentType = TYPES[path.extname(file).toLowerCase()] ?? "application/octet-stream";
    const headers = {
      ...SECURITY_HEADERS,
      "content-type": contentType,
      "content-length": String(stat.size),
    };

    if (method === "HEAD") {
      res.writeHead(200, headers).end();
      return;
    }

    const stream = fs.createReadStream(file);
    stream.on("open", () => {
      res.writeHead(200, headers);
      stream.pipe(res);
    });
    stream.on("error", () => {
      if (!res.headersSent) respondError(res, 404);
      else res.destroy();
    });
  };
}
