// Break-in tests for the outside door. Run: node --test ci/door.test.mjs
import test from "node:test"
import assert from "node:assert/strict"
import http from "node:http"
import https from "node:https"
import net from "node:net"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"
import crypto from "node:crypto"
import { spawn, spawnSync } from "node:child_process"

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "door-"))
fs.mkdirSync(path.join(dir, ".opencode"))
fs.writeFileSync(path.join(dir, ".opencode", "outside-url"), "https://pi.example/\n")
// Stands in for the web server in front of the outside door.
const made = spawnSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "k.pem", "-out", "c.pem", "-days", "2", "-subj", "/CN=pi", "-addext", "subjectAltName=IP:127.0.0.1"], { cwd: dir, env: { ...process.env, MSYS_NO_PATHCONV: "1" } })
assert.equal(made.status, 0, String(made.stderr))
const front = https.createServer({ key: fs.readFileSync(path.join(dir, "k.pem")), cert: fs.readFileSync(path.join(dir, "c.pem")) }, (req, res) => { res.writeHead(404); res.end("Not Found") })
await new Promise((ok) => front.listen(17456, "127.0.0.1", ok))
const file = path.join(import.meta.dirname, "proxy.js")
const good = "Basic " + Buffer.from("opencode:right").toString("base64")
const bad = "Basic " + Buffer.from("opencode:wrong").toString("base64")
let last
const stub = http.createServer((req, res) => {
  last = req.headers
  if (req.url === "/" || req.url.startsWith("/?")) {
    res.writeHead(200, { "content-type": "text/html", etag: "x" })
    return res.end("<html><title>OpenCode</title>")
  }
  const open = !/^\/(api|auth)/.test(req.url)
  res.writeHead(open || req.headers.authorization === good ? 200 : 401, { "content-type": "application/json" })
  res.end("{}")
})
stub.on("upgrade", (req, s) => { last = req.headers; s.end("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n") })
await new Promise((ok) => stub.listen(17460, "127.0.0.1", ok))
const env = { ...process.env, HOME: dir, OPENCODE_UPSTREAM: "http://127.0.0.1:17460", OPENCODE_WEBUI_PORT: "17450", OPENCODE_WEBUI_HOST: "127.0.0.1", OPENCODE_OUTSIDE_PORT: "17455", NODE_EXTRA_CA_CERTS: path.join(dir, "c.pem") }
const child = spawn(process.execPath, [file], { env, stdio: ["ignore", "pipe", "inherit"] })
await new Promise((ok) => child.stdout.once("data", ok))
test.after(() => { child.kill(); front.close(); front.closeAllConnections(); stub.close(); stub.closeAllConnections() })

const call = (port, url, headers = {}, method = "GET") =>
  new Promise((ok, no) => {
    http.request({ host: "127.0.0.1", port, path: url, method, headers, agent: false }, (res) => {
      let text = ""
      res.on("data", (d) => (text += d)).on("end", () => ok({ status: res.statusCode, headers: res.headers, text, json: (() => { try { return JSON.parse(text) } catch {} })() }))
    }).on("error", no).end()
  })
const home = (...a) => call(17450, ...a)
const out = (...a) => call(17455, ...a)
const socket = (headers) =>
  new Promise((ok) => {
    const s = net.connect(17455, "127.0.0.1", () => s.write(`GET /api/x HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n${headers}\r\n`))
    s.once("data", (d) => { ok(String(d).split("\r\n")[0]); s.destroy() })
  })
let key, id

test("without a key every outside request is Not Found", async () => {
  for (const [url, h, m] of [["/"], ["/api/health"], ["/api/health", { authorization: good }], ["/_app/pair", { authorization: good }, "POST"], ["/_app/hello?id=x"], ["//evil/", {}],
    ["/", { "x-opencode-device": "" }], ["/", { "x-opencode-device": "a".repeat(43) }], ["/", { "x-opencode-device": "__proto__" }], ["/", { cookie: "__Host-oc_device=" + "b".repeat(43) }], ["/", { "x-forwarded-for": "192.168.2.5" }]]) {
    const r = await out(url, h, m)
    assert.equal(r.status, 404, url)
    assert.equal(r.text, "Not Found")
    assert.equal(r.headers["www-authenticate"], undefined)
  }
  assert.match(await socket(""), /404/)
})
test("pairing needs the password and is not open to web pages", async () => {
  assert.equal((await home("/_app/pair", {}, "POST")).status, 401)
  assert.equal((await home("/_app/pair", { authorization: bad }, "POST")).status, 401)
  assert.equal((await home("/_app/pair", { authorization: good, origin: "http://evil" }, "POST")).status, 404)
  assert.equal((await home("/_app/pair", { authorization: good })).status, 404)
  const r = await home("/_app/pair", { authorization: good, "x-opencode-name": "iPhone<script>" }, "POST")
  assert.equal(r.status, 200)
  assert.equal(r.json.url, "https://pi.example/")
  assert.match(r.json.key, /^[\w-]{43}$/)
  key = r.json.key
  const saved = fs.readFileSync(path.join(dir, ".opencode", "devices.json"), "utf8")
  assert.ok(!saved.includes(key), "key must not be stored")
  id = Object.keys(JSON.parse(saved))[0]
  const again = await home("/_app/pair", { authorization: good, "x-opencode-device": key }, "POST")
  assert.deepEqual(again.json, { url: "https://pi.example/" })
})
test("server can prove itself", async () => {
  const nonce = "ab".repeat(16)
  const r = await home(`/_app/hello?id=${id}&nonce=${nonce}`)
  const hash = crypto.createHash("sha256").update(key).digest("hex")
  assert.equal(r.json.proof, crypto.createHmac("sha256", hash).update("opencode-home:" + nonce).digest("hex"))
  assert.equal((await home(`/_app/hello?id=__proto__&nonce=${nonce}`)).status, 404)
})
test("paired phone gets in, but still needs the password", async () => {
  const h = { "x-opencode-device": key }
  assert.equal((await out("/", h)).status, 200)
  assert.equal((await out("/api/health", h)).status, 401)
  const r = await out("/api/health", { ...h, authorization: good })
  assert.equal(r.status, 200)
  assert.equal(r.headers["set-cookie"].length, 2)
  for (const c of r.headers["set-cookie"]) assert.match(c, /HttpOnly.*Secure|Secure.*HttpOnly/)
  const cookie = r.headers["set-cookie"].map((c) => c.split(";")[0]).join("; ")
  assert.equal((await out("/api/health", { cookie })).status, 200)
  assert.ok(!JSON.stringify(last).includes(key), "key must not be passed on")
  assert.match(await socket(`Cookie: ${cookie}\r\n`), /101/)
  assert.ok(!JSON.stringify(last).includes(key))
  assert.match(await socket(`Cookie: __Host-oc_device=${key}\r\n`), /404/)
  assert.equal((await out("/_app/pair", { ...h, authorization: good }, "POST")).status, 404)
})
test("a phone at home is sent to the encrypted address, unless that fails", async () => {
  const nonce = "cd".repeat(16), hello = `/_app/hello?id=${id}&nonce=${nonce}`
  const url = path.join(dir, ".opencode", "outside-url"), before = fs.readFileSync(url)
  fs.writeFileSync(url, "https://127.0.0.1:17456/")
  await new Promise((ok) => setTimeout(ok, 5100))
  assert.equal((await home(hello)).status, 404)
  assert.equal((await home(hello + "&plain=1")).status, 200, "the app says the outside address failed")
  // It arrives there, so the next time it is sent there again.
  assert.equal((await out("/", { "x-opencode-device": key })).status, 200)
  assert.equal((await home(hello)).status, 404)
  // It never arrives: after a while it is let in at home.
  await new Promise((ok) => setTimeout(ok, 8100))
  assert.equal((await home(hello)).status, 200)
  assert.equal((await home(hello)).status, 200)
  fs.writeFileSync(url, before)
})
test("versioned files stay on the phone, everything else is checked", async () => {
  for (const [url, keep] of [["/app.wasm?v=482a0fcaea30", true], ["/app.wasm", false], ["/api/x?v=482a0fcaea30", false], ["/?v=482a0fcaea30", false]]) {
    const r = await home(url, { authorization: good })
    assert.equal(/immutable/.test(r.headers["cache-control"] || ""), keep, url)
  }
})
test("speed numbers only from a logged-in page", async () => {
  const page = await home("/?session=x")
  assert.match(page.text, /speed\.js/)
  assert.equal(page.headers.etag, undefined)
  assert.equal(Number(page.headers["content-length"]), page.text.length)
  assert.equal((await out("/_app/speed.js")).status, 404)
  assert.equal((await home("/_app/speed", {}, "POST")).status, 404)
  assert.equal((await out("/_app/speed", { "x-opencode-device": key }, "POST")).status, 404)
  const cookie = (await home("/api/x", { authorization: good })).headers["set-cookie"][0].split(";")[0]
  assert.equal((await home("/_app/speed", { cookie }, "POST")).status, 400)
})
test("home still works as before", async () => {
  assert.equal((await home("/")).status, 200)
  assert.equal((await home("/api/health")).status, 401)
  const a = await home("/api/health", { authorization: good }), b = await home("/api/health", { authorization: good })
  assert.equal(a.status, 200)
  assert.equal(a.headers["set-cookie"][0], b.headers["set-cookie"][0])
})
test("guessing passwords gets locked, a logged-in phone keeps working", async () => {
  const h = { "x-opencode-device": key }
  const cookie = (await out("/api/health", { ...h, authorization: good })).headers["set-cookie"].map((c) => c.split(";")[0]).join("; ")
  for (let i = 0; i < 10; i++) assert.equal((await out("/api/health", { ...h, authorization: bad })).status, 401)
  assert.equal((await out("/api/health", { ...h, authorization: good })).status, 429)
  assert.equal((await out("/api/health", { cookie })).status, 200)
})
test("a removed phone is locked out at once", async () => {
  spawnSync(process.execPath, [file, "devices", "remove", id], { env })
  assert.equal((await out("/", { "x-opencode-device": key })).status, 404)
  fs.writeFileSync(path.join(dir, ".opencode", "devices.json"), "broken")
  assert.equal((await out("/", { "x-opencode-device": key })).status, 404)
})
