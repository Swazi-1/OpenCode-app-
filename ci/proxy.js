#!/usr/bin/env node
// Serves the OpenCode web UI from disk on the LAN port and proxies API traffic to the
// OpenCode server on loopback. The upstream still enforces Basic auth; after a successful
// Basic login this proxy hands the browser a long-lived cookie and adds the credential
// upstream itself, so the browser does not ask again after it is closed and reopened.
const http = require("http")
const fs = require("fs")
const path = require("path")
const crypto = require("crypto")

const ROOT = process.env.OPENCODE_WEBUI_ROOT || path.join(process.env.HOME, ".opencode", "webui")
const UPSTREAM = process.env.OPENCODE_UPSTREAM || "http://127.0.0.1:646"
const HOST = process.env.OPENCODE_WEBUI_HOST || "0.0.0.0"
const PORT = Number(process.env.OPENCODE_WEBUI_PORT || 645)
const SESSIONS_FILE = path.join(process.env.HOME, ".opencode", "webui-sessions.json")
const COOKIE = "oc_webui"
const MAX_AGE = 60 * 60 * 24 * 30 // 30 days

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ico": "image/x-icon",
  ".jpg": "image/jpeg",
  ".webp": "image/webp",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".webmanifest": "application/manifest+json",
  ".txt": "text/plain; charset=utf-8",
  ".xml": "application/xml",
  ".wasm": "application/wasm",
}

// Same policy the OpenCode server sends, with the inline theme script hashed.
function csp(hash = "") {
  return `default-src 'self'; script-src 'self' 'wasm-unsafe-eval'${hash ? ` 'sha256-${hash}'` : ""}; style-src 'self' 'unsafe-inline'; img-src 'self' data: https: blob:; font-src 'self' data:; media-src 'self' data: blob:; connect-src * data: blob:; worker-src 'self' blob:; frame-src 'self' blob:; object-src 'self' blob:`
}
function cspForHtml(body) {
  const match = body.match(
    /<script\b(?![^>]*\bsrc\s*=)[^>]*\bid=(["'])oc-theme-preload-script\1[^>]*>([\s\S]*?)<\/script>/i,
  )
  // The HTML parser normalizes CRLF to LF, so hash the text the browser actually runs.
  const script = match?.[2].replace(/\r\n/g, "\n")
  return csp(script ? crypto.createHash("sha256").update(script).digest("base64") : "")
}

const isApi = (p) => p === "/api" || p.startsWith("/api/") || p.startsWith("/auth/") || p === "/openapi.json"
const upstream = new URL(UPSTREAM)
const rootWithSep = path.resolve(ROOT) + path.sep

// token -> Authorization header value that the upstream accepted
let sessions = {}
try {
  sessions = JSON.parse(fs.readFileSync(SESSIONS_FILE, "utf8"))
} catch {}
function saveSessions() {
  fs.writeFileSync(SESSIONS_FILE, JSON.stringify(sessions), { mode: 0o600 })
}
function cookieToken(req) {
  const match = (req.headers.cookie || "").match(new RegExp(`(?:^|;\\s*)${COOKIE}=([A-Za-z0-9_-]+)`))
  return match ? match[1] : null
}
// Ask the upstream whether a Basic credential is accepted (anything but 401/5xx).
function checkAuth(authValue) {
  return new Promise((resolve) => {
    const check = http.request(
      { hostname: upstream.hostname, port: upstream.port, path: "/auth/session", method: "GET", headers: { authorization: authValue } },
      (up) => {
        up.resume()
        resolve(up.statusCode !== 401 && up.statusCode < 500)
      },
    )
    check.on("error", () => resolve(false))
    check.setTimeout(5000, () => {
      check.destroy()
      resolve(false)
    })
    check.end()
  })
}
// Returns { auth, setCookie } where auth is the credential to send upstream (or null).
async function resolveAuth(req) {
  const token = cookieToken(req)
  if (token && sessions[token]) return { auth: sessions[token], setCookie: null }
  const header = req.headers.authorization
  if (header && header.startsWith("Basic ") && (await checkAuth(header))) {
    const fresh = crypto.randomBytes(32).toString("base64url")
    sessions[fresh] = header
    saveSessions()
    return { auth: header, setCookie: `${COOKIE}=${fresh}; Path=/; Max-Age=${MAX_AGE}; HttpOnly; SameSite=Strict` }
  }
  return { auth: null, setCookie: null }
}

function serveStatic(req, res) {
  const key = decodeURIComponent(new URL(req.url, "http://local").pathname).replace(/^\//, "") || "index.html"
  let target = path.resolve(ROOT, key)
  if (target !== path.resolve(ROOT) && !target.startsWith(rootWithSep)) {
    res.writeHead(404)
    return res.end()
  }
  if (!fs.existsSync(target) || fs.statSync(target).isDirectory()) {
    if (key.startsWith("_assets/") || key.startsWith("icons/")) {
      res.writeHead(404, { "cache-control": "no-store" })
      return res.end()
    }
    target = path.join(ROOT, "index.html")
  }
  if (!fs.existsSync(target)) {
    res.writeHead(404)
    return res.end()
  }
  const html = target.endsWith("index.html")
  const revalidate = html || target.endsWith("sw.js") || target.endsWith("registerSW.js")
  const body = fs.readFileSync(target)
  const headers = {
    "content-type": MIME[path.extname(target)] || "application/octet-stream",
    "cache-control": revalidate ? "no-cache" : "public, max-age=31536000, immutable",
    "content-security-policy": html ? cspForHtml(body.toString()) : csp(),
    "x-content-type-options": "nosniff",
  }
  if (req.method === "HEAD") {
    res.writeHead(200, headers)
    return res.end()
  }
  if (req.method !== "GET") {
    res.writeHead(405)
    return res.end()
  }
  res.writeHead(200, headers)
  res.end(body)
}

function proxy(req, res, { auth, setCookie }) {
  const headers = { ...req.headers, host: upstream.host }
  if (auth) headers.authorization = auth
  const up = http.request(
    { hostname: upstream.hostname, port: upstream.port, path: req.url, method: req.method, headers },
    (upRes) => {
      const outHeaders = { ...upRes.headers }
      if (setCookie) outHeaders["set-cookie"] = [setCookie]
      res.writeHead(upRes.statusCode, outHeaders)
      upRes.pipe(res)
    },
  )
  up.on("error", (error) => {
    if (res.headersSent) return res.destroy()
    res.writeHead(502, { "content-type": "text/plain" })
    res.end(String(error))
  })
  // When the browser goes away, close the upstream request too. Otherwise event streams
  // stay open forever and OpenCode keeps buffering events for them.
  res.on("close", () => up.destroy())
  req.pipe(up)
}

const server = http.createServer(async (req, res) => {
  const p = new URL(req.url, "http://local").pathname
  if (isApi(p)) {
    let session
    try {
      session = await resolveAuth(req)
    } catch {
      session = { auth: null, setCookie: null }
    }
    return proxy(req, res, session)
  }
  // OpenCode 2.6+ serves its Rune web UI from the server itself; forward it so
  // the LAN proxy no longer pins the old static 2.5.1 bundle.
  proxy(req, res, { auth: null, setCookie: null })
})

server.on("upgrade", async (req, socket, head) => {
  let auth = null
  try {
    auth = (await resolveAuth(req)).auth
  } catch {}
  const headers = { ...req.headers, host: upstream.host }
  if (auth) headers.authorization = auth
  const up = http.request({
    hostname: upstream.hostname,
    port: upstream.port,
    path: req.url,
    method: req.method,
    headers,
  })
  up.on("upgrade", (upRes, upSocket, upHead) => {
    socket.write(`HTTP/1.1 101 Switching Protocols\r\n${Object.entries(upRes.headers)
      .map(([k, v]) => `${k}: ${v}`)
      .join("\r\n")}\r\n\r\n`)
    if (upHead?.length) socket.write(upHead)
    socket.pipe(upSocket).pipe(socket)
    // Close both sides together, for the same reason.
    socket.on("close", () => upSocket.destroy())
    upSocket.on("close", () => socket.destroy())
    upSocket.on("error", () => socket.destroy())
  })
  up.on("error", () => socket.destroy())
  socket.on("error", () => up.destroy())
  up.end()
})

server.listen(PORT, HOST, () => console.log(`webui http://${HOST}:${PORT} -> ${UPSTREAM} (root ${ROOT})`))
