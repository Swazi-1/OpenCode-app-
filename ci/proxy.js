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

// The way in from outside the home. HTTPS ends at the web server in front, which passes requests
// to this second port. Only phones that were paired at home get an answer there; everyone else
// sees "Not Found", so the login page is never shown to the internet.
const OUTSIDE_PORT = Number(process.env.OPENCODE_OUTSIDE_PORT || 6455)
const OUTSIDE_FILE = process.env.OPENCODE_OUTSIDE_FILE || path.join(process.env.HOME, ".opencode", "outside-url")
const DEVICES_FILE = process.env.OPENCODE_DEVICES_FILE || path.join(process.env.HOME, ".opencode", "devices.json")
const DEVICE_COOKIE = "__Host-oc_device"
const DEVICE_HEADER = "x-opencode-device"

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
const sha256 = (text) => crypto.createHash("sha256").update(text).digest("hex")
// id -> { hash, name, added, seen }. Only a hash of each key is stored.
let devices = {}
let devicesRead = 0
function loadDevices() {
  try {
    const changed = fs.statSync(DEVICES_FILE).mtimeMs
    if (changed !== devicesRead) {
      devices = JSON.parse(fs.readFileSync(DEVICES_FILE, "utf8"))
      devicesRead = changed
    }
  } catch (error) {
    // A missing or broken list lets nobody in.
    devices = {}
    devicesRead = 0
  }
  return devices
}
function saveDevices() {
  fs.writeFileSync(DEVICES_FILE + ".new", JSON.stringify(devices, null, 1), { mode: 0o600 })
  fs.renameSync(DEVICES_FILE + ".new", DEVICES_FILE)
}
function deviceKey(req) {
  const header = req.headers[DEVICE_HEADER]
  if (typeof header === "string") return header
  const match = (req.headers.cookie || "").match(new RegExp(`(?:^|;\\s*)${DEVICE_COOKIE}=([A-Za-z0-9_-]+)`))
  return match ? match[1] : null
}
function findDevice(req) {
  const key = deviceKey(req)
  if (!key || !/^[A-Za-z0-9_-]{43}$/.test(key)) return null
  const hash = sha256(key)
  const id = hash.slice(0, 16)
  const list = loadDevices()
  if (!Object.hasOwn(list, id) || !crypto.timingSafeEqual(Buffer.from(hash), Buffer.from(list[id].hash))) return null
  const today = new Date().toISOString().slice(0, 10)
  if (list[id].seen !== today) {
    list[id].seen = today
    saveDevices()
  }
  return { id, key }
}
// The key must not travel further than this program.
function hideDevice(req) {
  delete req.headers[DEVICE_HEADER]
  if (!req.headers.cookie) return
  const rest = req.headers.cookie.split(/;\s*/).filter((c) => !c.startsWith(DEVICE_COOKIE + "="))
  if (rest.length) req.headers.cookie = rest.join("; ")
  else delete req.headers.cookie
}
function outsideUrl() {
  try {
    return fs.readFileSync(OUTSIDE_FILE, "utf8").trim() || null
  } catch {
    return null
  }
}
function atHome(req) {
  const ip = (req.socket.remoteAddress || "").replace(/^::ffff:/, "")
  return /^(10\.|127\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(ip) || ip === "::1" || /^(fe80|f[cd])/i.test(ip)
}
// Wrong passwords: 10 in 15 minutes, then nobody can try for a while.
const LIMIT = 10
const WINDOW = 15 * 60 * 1000
const wrong = { pair: [], outside: [] }
const locked = (door) => (wrong[door] = wrong[door].filter((t) => Date.now() - t < WINDOW)).length >= LIMIT
function reply(res, status, body) {
  res.writeHead(status, { "content-type": "application/json", "cache-control": "no-store" })
  res.end(JSON.stringify(body))
}
// Home only. The app pairs once with the password and gets its own key and the outside address.
async function appRequest(req, res, url) {
  // A web page can't get in here: browsers always send Origin with a POST to another site.
  if (!atHome(req) || req.headers.origin) return reply(res, 404, {})
  if (url.pathname === "/_app/hello" && req.method === "GET") {
    // Proves to the phone that this is its own server before it sends the password.
    const id = url.searchParams.get("id") || ""
    const nonce = url.searchParams.get("nonce") || ""
    const list = loadDevices()
    if (!Object.hasOwn(list, id) || !/^[0-9a-f]{32,128}$/.test(nonce)) return reply(res, 404, {})
    return reply(res, 200, { proof: crypto.createHmac("sha256", list[id].hash).update("opencode-home:" + nonce).digest("hex") })
  }
  if (url.pathname === "/_app/pair" && req.method === "POST") {
    if (locked("pair")) return reply(res, 429, { error: "too many tries" })
    const header = req.headers.authorization || ""
    if (!header.startsWith("Basic ") || !(await checkAuth(header))) {
      wrong.pair.push(Date.now())
      return reply(res, 401, { error: "wrong password" })
    }
    if (findDevice(req)) return reply(res, 200, { url: outsideUrl() })
    const list = loadDevices()
    if (Object.keys(list).length >= 50) return reply(res, 409, { error: "too many devices" })
    const key = crypto.randomBytes(32).toString("base64url")
    const hash = sha256(key)
    const name = String(req.headers["x-opencode-name"] || "Phone").replace(/[^\w .-]/g, "").slice(0, 40)
    const today = new Date().toISOString().slice(0, 10)
    list[hash.slice(0, 16)] = { hash, name, added: today, seen: today }
    saveDevices()
    console.log(`paired ${name} ${hash.slice(0, 16)}`)
    return reply(res, 200, { key, url: outsideUrl() })
  }
  return reply(res, 404, {})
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
    // One cookie per password is enough, or every check by the app would add another.
    let fresh = Object.keys(sessions).find((t) => sessions[t] === header)
    if (!fresh) {
      fresh = crypto.randomBytes(32).toString("base64url")
      sessions[fresh] = header
      saveSessions()
    }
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
      if (setCookie) outHeaders["set-cookie"] = [].concat(setCookie)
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

async function handle(req, res) {
  let url
  try {
    url = new URL(req.url, "http://local")
  } catch {
    res.writeHead(400)
    return res.end()
  }
  if (url.pathname.startsWith("/_app/")) return appRequest(req, res, url)
  if (isApi(url.pathname)) {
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
}

function notFound(res) {
  res.writeHead(404, { "content-type": "text/plain" })
  res.end("Not Found")
}
async function handleOutside(req, res) {
  const device = findDevice(req)
  let url
  try {
    url = new URL(req.url, "http://local")
  } catch {}
  if (!device || !url || url.pathname.startsWith("/_app/")) return notFound(res)
  const fromHeader = Boolean(req.headers[DEVICE_HEADER])
  hideDevice(req)
  let session = { auth: null, setCookie: null }
  if (isApi(url.pathname)) {
    const known = cookieToken(req)
    const tries = Boolean(req.headers.authorization) && !(known && sessions[known])
    if (tries && locked("outside")) return reply(res, 429, { error: "too many tries" })
    try {
      session = await resolveAuth(req)
    } catch {}
    if (tries && !session.auth) {
      wrong.outside.push(Date.now())
      console.log(`outside: wrong password from device ${device.id}`)
      return reply(res, 401, { error: "wrong password" })
    }
  }
  const cookies = session.setCookie ? [session.setCookie + "; Secure"] : []
  if (fromHeader) cookies.push(`${DEVICE_COOKIE}=${device.key}; Path=/; Max-Age=${MAX_AGE * 12}; HttpOnly; Secure; SameSite=Strict`)
  proxy(req, res, { auth: session.auth, setCookie: cookies.length ? cookies : null })
}

async function upgrade(req, socket, head) {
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
}

if (process.argv[2] === "devices") {
  // node webui-server.js devices               list paired phones
  // node webui-server.js devices remove <id>   lock one out at once
  loadDevices()
  if (process.argv[3] === "remove" && Object.hasOwn(devices, process.argv[4] || "")) {
    delete devices[process.argv[4]]
    saveDevices()
  }
  for (const [id, d] of Object.entries(devices)) console.log(`${id}  ${d.name}  added ${d.added}  last used ${d.seen}`)
  process.exit()
}

const guard = (run) => (req, res) =>
  run(req, res).catch((error) => {
    console.error(error)
    if (!res.headersSent) res.writeHead(500)
    res.end()
  })
const server = http.createServer(guard(handle))
server.on("upgrade", upgrade)

const outside = http.createServer(guard(handleOutside))
outside.on("upgrade", (req, socket, head) => {
  const token = findDevice(req) && cookieToken(req)
  if (!token || !sessions[token]) return socket.end("HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n")
  hideDevice(req)
  return upgrade(req, socket, head)
})
// Never reachable directly, not even from the home network.
outside.on("error", (error) => console.error("outside door off:", error.message))
outside.listen(OUTSIDE_PORT, "127.0.0.1")

server.listen(PORT, HOST, () => console.log(`webui http://${HOST}:${PORT} -> ${UPSTREAM} (root ${ROOT})`))
