// Sends what the app sends to a real OpenCode server, and checks what comes back.
// SERVER and PASSWORD say where. RECORD=<file> keeps the live events for the Swift tests.
import assert from "node:assert/strict"
import fs from "node:fs"
import test from "node:test"

const { SERVER, PASSWORD, RECORD } = process.env
const headers = { authorization: "Basic " + Buffer.from("opencode:" + PASSWORD).toString("base64"), "x-opencode-capabilities": "experimental-media-uri" }
const source = fs.readFileSync(new URL("../App/Server/API.swift", import.meta.url), "utf8")
const types = [...source.slice(source.indexOf("static let types")).matchAll(/"([a-z.]+)"/g)].map((m) => m[1])

async function call(method, path, body, wanted = 200) {
  const res = await fetch(`http://${SERVER}/${path}`, { method, headers: { ...headers, ...(body && { "content-type": "application/json" }) }, body: body && JSON.stringify(body) })
  const text = await res.text()
  assert.equal(res.status, wanted, `${method} ${path}: ${res.status} ${text.slice(0, 300)}`)
  return text ? JSON.parse(text) : null
}
const id = () => "msg_" + ((BigInt(Date.now()) * 0x1000n + 1n) & 0xffffffffffffn).toString(16).padStart(12, "0") + Array.from({ length: 14 }, () => "abcXYZ0189"[Math.floor(Math.random() * 10)]).join("")

const events = []
async function listen(signal) {
  const res = await fetch(`http://${SERVER}/api/event?` + types.map((t) => "types=" + encodeURIComponent(t)).join("&"), { headers, signal })
  assert.equal(res.status, 200, "event stream with the app's list of types")
  ;(async () => {
    let rest = ""
    for await (const part of res.body.pipeThrough(new TextDecoderStream())) {
      const lines = (rest + part).split("\n")
      rest = lines.pop()
      for (const line of lines) if (line.startsWith("data:")) events.push(JSON.parse(line.slice(5)))
    }
  })().catch(() => {})
}
async function until(what, check, ms = 60000) {
  const end = Date.now() + ms
  while (Date.now() < end) {
    const found = await check()
    if (found) return found
    await new Promise((done) => setTimeout(done, 100))
  }
  assert.fail("waited in vain for " + what)
}

test("a chat from the app, as the website sees it", { timeout: 120000 }, async () => {
  const stop = new AbortController()
  await listen(stop.signal)
  await until("the first event", () => events.some((e) => e.type === "server.connected"))

  const home = (await call("GET", "api/location")).directory
  assert.ok(home)
  const place = "location%5Bdirectory%5D=" + encodeURIComponent(home)
  const models = await until("models", async () => {
    const all = (await call("GET", "api/model?" + place)).data.filter((m) => m.providerID === "test")
    return all.length && all
  })
  assert.deepEqual(models.map((m) => m.name).sort(), ["Other 2", "Tiny 1", "Used up 3"])
  assert.equal((await call("GET", "api/model/default?" + place)).data?.id, "tiny")
  assert.ok(Array.isArray((await call("GET", "api/provider?" + place)).data))
  assert.ok(Array.isArray((await call("GET", "api/command?" + place)).data))
  assert.ok(Array.isArray(await call("GET", "api/project")))
  assert.ok(Array.isArray((await call("GET", "api/fs/list?" + place)).data))

  // New chat with a chosen model
  const chat = (await call("POST", "api/session", { location: { directory: home }, model: { id: "other", providerID: "test" } })).data
  assert.equal(chat.model.id, "other")
  const first = id()
  await call("POST", `api/session/${chat.id}/prompt`, { id: first, text: "hello from the phone" })
  // The answer got lost and the app tries again: still one message.
  await call("POST", `api/session/${chat.id}/prompt`, { id: first, text: "hello from the phone" })
  const done = (n) => () => events.filter((e) => e.data?.sessionID === chat.id && /^session\.execution\.(succeeded|failed)/.test(e.type)).length >= n
  await until("the first answer", done(1))

  // Another model, and a command to run
  await call("POST", `api/session/${chat.id}/model`, { model: { id: "tiny", providerID: "test" } }, 204)
  const red = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
  await call("POST", `api/session/${chat.id}/prompt`, { id: id(), text: "use tools please", files: [{ uri: "data:image/png;base64," + red, name: "photo.png" }] })
  await until("the second answer", done(2))

  // What the website reads
  const page = await call("GET", `api/session/${chat.id}/message?limit=60&order=desc`)
  const messages = page.data.reverse()
  const users = messages.filter((m) => m.type === "user")
  assert.deepEqual(users.map((m) => m.text), ["hello from the phone", "use tools please"])
  assert.equal(users[0].id, first)
  assert.equal(users[1].files.length, 1)
  const answers = messages.filter((m) => m.type === "assistant")
  assert.equal(answers[0].model.id, "other")
  assert.equal(answers.at(-1).model.id, "tiny")
  assert.match(answers[0].content.find((p) => p.type === "text").text, /You said: \*\*hello from the phone\*\*/)
  const tool = answers.flatMap((m) => m.content).find((p) => p.type === "tool")
  assert.equal(tool.state.status, "completed")
  assert.match(tool.state.content[0].text, /it works/)

  const list = await call("GET", "api/session?limit=50&order=desc&parentID=null&archived=false")
  assert.ok(list.data.some((s) => s.id === chat.id), "the chat is in the list")
  assert.ok((await call("GET", "api/session?limit=50&order=desc&parentID=null&archived=false&search=" + encodeURIComponent(list.data.find((s) => s.id === chat.id).title ?? ""))).data.length)
  await call("GET", "api/session/active")
  await call("GET", `api/session/${chat.id}/inbox`)
  await call("GET", `api/session/${chat.id}/permission`)
  await call("GET", `api/session/${chat.id}/form`)
  const info = (await call("GET", `api/session/${chat.id}`)).data
  await call("POST", `api/session/${chat.id}/view`, { idle: info.time.idle }, 204)

  // Ways of working, changes, context, limits and helpers
  const agents = (await call("GET", "api/agent?" + place)).data.filter((a) => !a.hidden && ["primary", "all"].includes(a.mode))
  assert.ok(agents.some((a) => a.id === "build") && agents.some((a) => a.id === "plan"), JSON.stringify(agents.map((a) => a.id)))
  await call("POST", `api/session/${chat.id}/agent`, { agent: "plan" }, 204)
  await until("the new way of working", () => events.some((e) => e.type === "session.agent.selected" && e.data.agent === "plan"))
  assert.equal((await call("GET", `api/session/${chat.id}`)).data.agent, "plan")
  const planned = (await call("POST", "api/session", { location: { directory: home }, agent: "plan" })).data
  assert.equal(planned.agent, "plan")
  await call("DELETE", `api/session/${planned.id}`, undefined, 204)
  const end = async (order) => (await call("GET", `api/session/${chat.id}/message?limit=1&order=${order}&type=user`)).data[0].id
  const [from, to] = [await end("asc"), await end("desc")]
  assert.equal(from, first)
  assert.notEqual(from, to)
  assert.ok(Array.isArray((await call("GET", `api/session/${chat.id}/diff?context=3`)).data))
  assert.ok(Array.isArray((await call("GET", `api/session/${chat.id}/diff?context=3&from=${from}&to=${to}`)).data))
  const use = (await call("GET", `api/experimental/session/${chat.id}/context/usage?topItems=1&includeText=false`)).data
  assert.ok(Number.isInteger(use.window.limit) && use.buckets.length)
  assert.ok("data" in (await call("GET", "api/experimental/usage/limits?" + place)))
  const helper = (await call("POST", "api/session", { parentID: chat.id, title: "Helper" })).data
  assert.deepEqual((await call("GET", `api/session?limit=50&order=desc&parentID=${chat.id}`)).data.map((s) => s.id), [helper.id])
  await call("GET", `api/fs/read/no/such/file.json?` + place, undefined, 404)
  // The same question again, with the picture it had
  const old = users[1]
  await call("POST", `api/session/${chat.id}/prompt`, { id: id(), text: old.text, files: old.files.map((f) => ({ uri: /^(media|data):/.test(f.data) ? f.data : `data:${f.mime};base64,${f.data}`, name: f.name })) })
  await until("the answer to the same question", done(3))

  // Pages of messages
  const newest = await call("GET", `api/session/${chat.id}/message?limit=2&order=desc`)
  const older = await call("GET", `api/session/${chat.id}/message?limit=2&cursor=` + encodeURIComponent(newest.cursor.next))
  assert.ok(older.data.length && !older.data.some((m) => newest.data.some((n) => n.id === m.id)))

  await call("PATCH", `api/session/${chat.id}`, { title: "Renamed" }, 204)
  await until("the new name", () => events.some((e) => e.type === "session.renamed" && e.data.title === "Renamed"))
  await call("POST", `api/session/${chat.id}/interrupt`)
  if (RECORD) {
    const mine = events.filter((e) => e.data?.sessionID === chat.id)
    fs.writeFileSync(RECORD, JSON.stringify({ chat: info, messages, events: mine.map(({ type, created, data }) => ({ type, created, data })) }))
  }
  await call("PATCH", `api/session/${chat.id}`, { archived: true }, 204)
  await call("DELETE", `api/session/${chat.id}`, undefined, 204)
  await until("the deletion", () => events.some((e) => e.type === "session.deleted"))
  stop.abort()
})

test("a wrong password is refused", async () => {
  const res = await fetch(`http://${SERVER}/api/session?limit=1`, { headers: { authorization: "Basic " + btoa("opencode:wrong") } })
  assert.equal(res.status, 401)
})
