// A pretend AI for the tests. It speaks the OpenAI format, costs nothing and always says the same.
// "tools" in the question makes it run a command first.
import http from "node:http"

const ANSWER = `## Hello from the test model

You said: **{said}**

1. First point with \`code\`
2. Second point

\`\`\`swift
let answer = 42 // the usual
print("Hello \\(answer)")
\`\`\`

| Thing | State |
| --- | --- |
| Chat | works |
| Table | works |

> A quote to finish.`

const wait = (ms) => new Promise((done) => setTimeout(done, ms))

http
  .createServer(async (req, res) => {
    let body = ""
    for await (const part of req) body += part
    if (req.method !== "POST") return res.end(JSON.stringify({ object: "list", data: [{ id: "tiny", object: "model" }] }))
    const { messages = [], tools = [], stream, model } = JSON.parse(body || "{}")
    if (model === "used-up") {
      res.writeHead(429, { "content-type": "application/json", "retry-after": "3900" })
      return res.end(JSON.stringify({ type: "error", error: { type: "FreeLimitGoActiveError", message: "Free usage limit reached. This workspace has OpenCode Go." }, metadata: { workspace: "org_test", reason: "go_active" } }))
    }
    const words = (m) => (typeof m?.content === "string" ? m.content : (m?.content ?? []).map((p) => p.text ?? "").join(" "))
    const said = words(messages.findLast((m) => m.role === "user")).trim()
    const ran = messages.at(-1)?.role === "tool"
    const shell = tools.find((t) => ["shell", "bash"].includes(t.function?.name))?.function.name
    const base = { id: "test", object: "chat.completion.chunk", created: 1, model: "tiny" }
    // Without tools OpenCode asks for a title.
    const text = tools.length ? ANSWER.replace("{said}", said.slice(0, 200)) : "Test chat title"
    if (!stream) return res.end(JSON.stringify({ ...base, object: "chat.completion", choices: [{ index: 0, finish_reason: "stop", message: { role: "assistant", content: text } }], usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } }))
    res.writeHead(200, { "content-type": "text/event-stream" })
    const send = (delta, finish_reason = null) => res.write(`data: ${JSON.stringify({ ...base, choices: [{ index: 0, delta, finish_reason }] })}\n\n`)
    if (said.includes("tools") && shell && !ran) {
      send({ role: "assistant", tool_calls: [{ index: 0, id: "call_1", type: "function", function: { name: shell, arguments: JSON.stringify({ command: "echo it works", description: "Say that it works" }) } }] })
      send({}, "tool_calls")
    } else {
      send({ role: "assistant", content: "" })
      for (const piece of text.match(/[\s\S]{1,12}/g)) {
        send({ content: piece })
        await wait(tools.length ? 40 : 0)
      }
      send({}, "stop")
    }
    res.write(`data: ${JSON.stringify({ ...base, choices: [], usage: { prompt_tokens: 10, completion_tokens: 10, total_tokens: 20 } })}\n\n`)
    res.end("data: [DONE]\n\n")
  })
  .listen(Number(process.env.PORT || 6470), "127.0.0.1")
