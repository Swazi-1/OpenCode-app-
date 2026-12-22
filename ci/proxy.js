#!/usr/bin/env node
// Serves the OpenCode web UI from disk on the LAN port and proxies API traffic to the
// OpenCode server on loopback. The upstream still enforces Basic auth; after a successful
// Basic login this proxy hands the browser a long-lived cookie and adds the credential
// upstream itself, so the browser does not ask again after it is closed and reopened.
const http = require("http")
const https = require("https")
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
// Browsers let a page use the graphics chip only over https. Over http the processor draws it, and
// a phone manages about 8 pictures a second. So while the outside address works, a paired phone at
// home is sent there too: this door doesn't say "I'm home", and the app takes the other one.
// `?plain=1` means the app already tried that address and it failed.
const reach = { at: 0, ok: false }
function outsideWorks() {
  const url = outsideUrl()
  if (!url || !url.startsWith("https://")) return Promise.resolve(false)
  if (Date.now() - reach.at < (reach.ok ? 60000 : 5000)) return Promise.resolve(reach.ok)
  const check = checkOutside(url)
  // It worked last time: don't let the phone wait, the new answer counts from the next start on.
  return reach.ok ? Promise.resolve(true) : check
}
function checkOutside(url) {
  return new Promise((resolve) => {
    const done = (ok) => {
      reach.at = Date.now()
      reach.ok = ok
      resolve(ok)
    }
    // Without a key our own outside door answers exactly this.
    const check = https.get(url, { agent: false, timeout: 2000 }, (up) => {
      let text = ""
      up.on("data", (d) => (text += String(d).slice(0, 100)))
      up.on("end", () => done(up.statusCode === 404 && text === "Not Found"))
    })
    check.on("timeout", () => check.destroy(new Error("slow")))
    check.on("error", () => done(false))
  })
}
// id -> when it was sent to the outside address and has not shown up there yet
const sent = {}
const plainUntil = {}
async function sendOutside(id) {
  const now = Date.now()
  if (plainUntil[id] > now) return false
  // Sent there before but never arrived: something is in the way for this phone, so let it in here.
  if (sent[id] && now - sent[id] > 8000) {
    delete sent[id]
    plainUntil[id] = now + 10 * 60 * 1000
    return false
  }
  if (!(await outsideWorks())) return false
  sent[id] ||= now
  return true
}

// How fast the page is on the phone, written to a small file here. No chat text, no names.
const SPEED_FILE = path.join(process.env.HOME, ".opencode", "speed.log")
const SPEED_JS = `(() => {
  const send = (kind, data) => navigator.sendBeacon("/_app/speed", JSON.stringify({ kind, secure: isSecureContext, ...data }))
  const ms = Math.round
  let shown = 0
  document.addEventListener("runepresent", () => { shown = performance.now() }, { once: true })
  addEventListener("load", () => setTimeout(async () => {
    let gpu = false
    try { gpu = !!(await navigator.gpu?.requestAdapter()) } catch {}
    const files = performance.getEntriesByType("resource").map((e) => ({
      name: new URL(e.name).pathname.replace(/[a-z]{3}_[A-Za-z0-9]{12,}/g, "ID").slice(-60), start: ms(e.startTime), first: ms(e.responseStart), end: ms(e.responseEnd), sent: e.transferSize, size: e.decodedBodySize }))
    const nav = performance.getEntriesByType("navigation")[0]
    send("start", { gpu, shown: ms(shown), html: ms(nav?.responseEnd || 0), count: files.length, slow: files.sort((a, b) => (b.end - b.start) - (a.end - a.start)).slice(0, 25) })
  }, 8000), { once: true })
  let last = 0, gaps = [], until = 0
  const tick = (t) => {
    if (last) gaps.push(t - last)
    last = t
    if (performance.now() < until) return requestAnimationFrame(tick)
    const all = gaps.sort((a, b) => a - b), sum = all.reduce((a, b) => a + b, 0)
    gaps = []; last = 0; until = 0
    if (all.length > 5) send("scroll", { fps: ms(all.length * 1000 / sum), middle: ms(all[all.length >> 1]), slowest: ms(all.at(-1)), ms: ms(sum) })
  }
  addEventListener("pointermove", (e) => {
    if (e.pointerType !== "touch") return
    const running = until
    until = performance.now() + 500
    if (!running) requestAnimationFrame(tick)
  }, { capture: true, passive: true })
})()
`

// OpenCode draws its own look first and loads the Claude look a moment later. This keeps the page's
// loading outline up, in Claude's colours, until the claude-look plugin says that it is drawn.
const LOOK_JS = `(() => {
  const KEY = "claude-look-on"
  const store = (on) => { try { on ? localStorage.setItem(KEY, "1") : localStorage.removeItem(KEY) } catch {} }
  // Each phone or browser keeps its own theme choice. Until the Claude look has been drawn here once,
  // choose it. After that the choice is the person's. OpenCode still asks before it runs the plugin.
  const PICKED = "claude-look-picked", SETTINGS = "opencode.global.dat:rune.settings"
  try {
    if (!localStorage.getItem(PICKED)) {
      const saved = JSON.parse(localStorage.getItem(SETTINGS) || "{}")
      if (saved && typeof saved === "object" && !Array.isArray(saved) && saved.theme !== "claude-look:claude") {
        localStorage.setItem(SETTINGS, JSON.stringify({ ...saved, theme: "claude-look:claude" }))
      }
    }
  } catch {}
  let was = false
  try { was = localStorage.getItem(KEY) === "1" } catch {}
  const ready = () => document.querySelector('[aria-label="Claude look"]')
  let cover = null, shown = 0, found = 0
  const drop = () => { cover?.remove(); cover = null }
  if (was) {
    const css = new CSSStyleSheet()
    const dark = "--bg-deep:#1f1f1f;--bg-surface:#191919;--border:#303030", light = "--bg-deep:#f5f4ef;--bg-surface:#fdfcf9"
    css.replaceSync(":root:root:root{" + light + "} @media (prefers-color-scheme:dark){:root:root:root:not([data-scheme=light]){" + dark + "}} :root:root:root[data-scheme=dark]{" + dark + "}")
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, css]
    document.addEventListener("DOMContentLoaded", () => {
      const outline = document.querySelector("#shell-skeleton")
      if (!outline) return
      cover = outline.cloneNode(true)
      cover.id = "claude-cover"
      cover.style.cssText = "position:fixed;inset:0;z-index:3;box-sizing:border-box;display:flex;background:var(--bg-deep);pointer-events:none;user-select:none;padding:" + getComputedStyle(outline).padding
      document.body.append(cover)
    }, { once: true })
  }
  document.addEventListener("runepresent", () => { shown = performance.now() }, { once: true })
  const start = performance.now()
  const timer = setInterval(() => {
    const now = performance.now()
    if (!found && ready()) { found = now; store(true); try { localStorage.setItem(PICKED, "1") } catch {} }
    if (cover) {
      const tokens = innerWidth < 768 || [...document.querySelectorAll("button,[role=button]")].some((e) => (e.getAttribute("aria-label") || e.textContent.trim()) === "Tokens")
      // Gone once the look and the menu are there, or as soon as the page needs the person or takes too long.
      if (found && (now - found > 600 || (tokens && now - found > 80))) drop()
      else if (document.querySelector('[role=dialog],[role=alertdialog],input[type=password]:not([inert]),#status[data-kind=error]')) drop()
      else if (shown && now - shown > 2500) { drop(); store(false) }
      else if (now - start > 60000) drop()
    }
    if (found && !cover || now - start > 60000) clearInterval(timer)
  }, 40)
})()
`
let speedLines = 0
function speed(req, res) {
  let text = ""
  req.on("data", (d) => {
    text += d
    if (text.length > 16384) req.destroy()
  })
  req.on("end", () => {
    let data
    try {
      data = JSON.parse(text)
    } catch {
      return reply(res, 400, {})
    }
    // Starts over once it gets long.
    const flag = speedLines++ % 2000 ? "a" : "w"
    fs.writeFile(SPEED_FILE, JSON.stringify({ at: new Date().toISOString(), ...data }) + "\n", { flag, mode: 0o600 }, () => {})
    reply(res, 200, {})
  })
}
function pageScript(res, text) {
  res.writeHead(200, { "content-type": MIME[".js"], "cache-control": "no-cache", "x-content-type-options": "nosniff" })
  res.end(text)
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
    if (!url.searchParams.has("plain") && (await sendOutside(id))) return reply(res, 404, {})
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
  const page = req.method === "GET" && /^\/(\?|$)/.test(req.url)
  // Files with their version in the address never change, so the phone needn't ask again.
  const versioned = !page && req.method === "GET" && !isApi(req.url.split("?")[0]) && /[?&]v=[0-9a-f]{8,}(&|$)/.test(req.url)
  if (page) for (const name of ["accept-encoding", "if-none-match", "if-modified-since"]) delete headers[name]
  const up = http.request(
    { hostname: upstream.hostname, port: upstream.port, path: req.url, method: req.method, headers },
    (upRes) => {
      const outHeaders = { ...upRes.headers }
      if (setCookie) outHeaders["set-cookie"] = [].concat(setCookie)
      if (versioned && [200, 304].includes(upRes.statusCode) && !upRes.headers["x-opencode-build-mismatch"]) {
        outHeaders["cache-control"] = "private, max-age=31536000, immutable"
      }
      if (page && upRes.statusCode === 200 && /text\/html/.test(upRes.headers["content-type"] || "")) {
        const parts = []
        upRes.on("data", (d) => parts.push(d))
        upRes.on("error", () => res.destroy())
        return upRes.on("end", () => {
          let html = Buffer.concat(parts).toString()
          // iPhones fetch and unpack the 29 MB program twice when it is also announced up here.
          if (/iPhone|iPad/.test(req.headers["user-agent"] || "")) html = html.replace(/<link rel="preload" href="app_bg\.wasm[^>]*>/, "")
          const body = html.replace("<title>", '<script src="/_app/look.js"></script>\n<script src="/_app/speed.js" async></script>\n<title>')
          delete outHeaders.etag
          delete outHeaders["transfer-encoding"]
          outHeaders["content-length"] = Buffer.byteLength(body)
          res.writeHead(200, outHeaders)
          res.end(body)
        })
      }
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
  if (url.pathname === "/_app/speed.js") return pageScript(res, SPEED_JS)
  if (url.pathname === "/_app/look.js") return pageScript(res, LOOK_JS)
  if (url.pathname === "/_app/speed" && req.method === "POST" && sessions[cookieToken(req)]) return speed(req, res)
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
  if (device) {
    delete sent[device.id]
    if (url?.pathname === "/_app/speed.js") return pageScript(res, SPEED_JS)
    if (url?.pathname === "/_app/look.js") return pageScript(res, LOOK_JS)
    if (url?.pathname === "/_app/speed" && req.method === "POST" && sessions[cookieToken(req)]) return speed(req, res)
  }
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
