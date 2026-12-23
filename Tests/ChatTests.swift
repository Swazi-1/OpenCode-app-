import XCTest
@testable import OpenCodePi

@MainActor
final class ChatTests: XCTestCase {
    /// Recorded from a real OpenCode server by ci/wire.test.mjs.
    private func record() throws -> JSON {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "record", withExtension: "json"))
        return try JSON(data: Data(contentsOf: url))
    }

    private func event(_ type: String, _ data: JSON, at time: Double = 1) -> LiveEvent { LiveEvent(type: type, created: time, data: data) }

    // MARK: A whole chat

    func testLiveChatLooksLikeTheSavedOne() throws {
        let record = try record()
        var live = Timeline()
        for event in record["events"].array.compactMap(LiveEvent.init(json:)) { _ = live.apply(event) }
        var saved = Timeline()
        saved.load(record["messages"].array.compactMap(Message.init(json:)), next: nil, waiting: [])
        XCTAssertFalse(live.running)
        XCTAssertEqual(live.rows, saved.rows)

        guard case let .user(_, text, files, waiting) = saved.rows[0] else { return XCTFail("\(saved.rows[0])") }
        XCTAssertEqual(text, "hello from the phone")
        XCTAssertTrue(files.isEmpty)
        XCTAssertFalse(waiting)
        guard case let .text(_, answer, _) = saved.rows[1] else { return XCTFail("\(saved.rows[1])") }
        XCTAssertTrue(answer.contains("You said: **hello from the phone**"))
        guard case let .end(_, _, model) = saved.rows[2] else { return XCTFail("\(saved.rows[2])") }
        XCTAssertEqual(model?.id, "other")
        guard case let .user(_, _, pictures, _) = saved.rows[3] else { return XCTFail("\(saved.rows[3])") }
        XCTAssertEqual(pictures.map(\.name), ["photo.png"])
        guard case let .work(_, steps, _) = saved.rows[4], case let .tool(call)? = steps.first else { return XCTFail("\(saved.rows[4])") }
        XCTAssertEqual(call.title, "Say that it works")
        XCTAssertEqual(call.status, .done)
        XCTAssertEqual(call.output, "it works\n")
        XCTAssertEqual(WorkView.summary(steps), "Ran a command")
    }

    /// Reading the chat again at any moment must never lose or double anything.
    func testReadingAgainInTheMiddle() throws {
        let record = try record()
        let events = record["events"].array.compactMap(LiveEvent.init(json:))
        let all = record["messages"].array.compactMap(Message.init(json:))
        var expected = Timeline()
        expected.load(all, next: nil, waiting: [])
        for stop in stride(from: 0, to: events.count, by: 3) {
            var chat = Timeline()
            for event in events[..<stop] { _ = chat.apply(event) }
            chat.load(all, next: nil, waiting: [])
            for event in events[stop...] { _ = chat.apply(event) }
            XCTAssertEqual(chat.rows, expected.rows, "read again after event \(stop)")
        }
    }

    // MARK: Sending

    func testSentMessageShowsOnce() {
        var chat = Timeline()
        chat.sent(Message(id: "msg_1", created: 5, kind: .user(text: "hi", files: [])))
        XCTAssertEqual(chat.rows, [.user(id: "msg_1", text: "hi", files: [], waiting: true)])
        // A page from before the server had it doesn't take it away.
        chat.load([], next: nil, waiting: [])
        XCTAssertEqual(chat.rows.count, 1)
        let item: JSON = ["inboxID": "msg_1", "item": ["type": "user", "payload": ["text": "hi"]]]
        XCTAssertTrue(chat.apply(event("session.inbox.enqueued", item)))
        XCTAssertEqual(chat.rows.count, 1)
        XCTAssertTrue(chat.apply(event("session.inbox.delivered", item)))
        XCTAssertEqual(chat.rows, [.user(id: "msg_1", text: "hi", files: [], waiting: false)])
        chat.load([Message(id: "msg_1", created: 5, kind: .user(text: "hi", files: []))], next: nil, waiting: [])
        XCTAssertEqual(chat.rows.count, 1)
    }

    func testUnsent() {
        var chat = Timeline()
        chat.sent(Message(id: "msg_1", created: 5, kind: .user(text: "hi", files: [])))
        chat.unsend("msg_1")
        XCTAssertTrue(chat.rows.isEmpty)
    }

    func testMessageIDsSortByTime() {
        let early = MessageID.make(at: Date(timeIntervalSince1970: 1_798_000_000)), late = MessageID.make(at: Date(timeIntervalSince1970: 1_798_000_001))
        XCTAssertLessThan(early, late)
        XCTAssertEqual(early.count, 30)
        XCTAssertTrue(early.hasPrefix("msg_"))
        // From the server's own code for the same moment.
        XCTAssertEqual(MessageID.make(at: Date(timeIntervalSince1970: 1_798_045_124.154)).prefix(12), "msg_2a3d7463")
    }

    // MARK: Live details

    func testHalfWrittenTextWaitsForItsEnd() {
        var chat = Timeline()
        let ids: [String: JSON] = ["assistantMessageID": "m", "ordinal": .number(0)]
        // Opened in the middle: the server has only an empty text so far.
        chat.load([Message(json: ["id": "m", "type": "assistant", "time": ["created": .number(1)], "content": [["type": "text", "text": ""]]])!], next: nil, waiting: [])
        _ = chat.apply(event("session.text.delta", .object(ids.merging(["delta": "half"]) { $1 })))
        XCTAssertTrue(chat.rows.isEmpty)
        XCTAssertTrue(chat.apply(event("session.text.ended", .object(ids.merging(["text": "first half"]) { $1 }))))
        XCTAssertEqual(chat.rows.first, .text(id: "m-0", "first half", typing: true))
    }

    func testMissedEventsAskForReading() {
        var chat = Timeline()
        XCTAssertFalse(chat.apply(event("session.tool.called", ["assistantMessageID": "x", "id": "c"])))
        XCTAssertFalse(chat.apply(event("session.text.ended", ["assistantMessageID": "x", "ordinal": .number(0), "text": "a"])))
        XCTAssertFalse(chat.apply(event("session.synthetic", ["text": "a"])))
        XCTAssertTrue(chat.apply(event("something.new", ["text": "a"])))
    }

    func testEarlierMessagesStay() {
        func user(_ number: Int) -> Message { Message(id: "msg_\(number)", created: Double(number), kind: .user(text: "\(number)", files: [])) }
        var chat = Timeline()
        chat.load([user(3), user(4)], next: "older", waiting: [])
        chat.prepend([user(1), user(2)], next: nil)
        chat.load([user(4), user(5)], next: "other", waiting: [])
        XCTAssertEqual(chat.messages.map(\.id), ["msg_1", "msg_2", "msg_3", "msg_4", "msg_5"])
        XCTAssertNil(chat.earlier)
    }

    func testErrorsShowOnce() {
        var chat = Timeline()
        let error: JSON = ["message": "No credit"]
        chat.load([
            Message(json: ["id": "a", "type": "assistant", "time": ["created": .number(1), "completed": .number(2)], "content": [], "error": error])!,
            Message(json: ["id": "b", "type": "idle", "time": ["created": .number(2)], "outcome": "failed", "error": error])!,
        ], next: nil, waiting: [])
        XCTAssertEqual(chat.rows, [.failure(id: "a-error", Problem(text: "No credit"))])
    }

    func testUsedUpModelIsExplained() {
        let problem = Problem(json: ["type": "provider.go-active", "message": "OpenCode Go is active. Switch to an OpenCode Go model to keep going."])
        XCTAssertEqual(problem?.needsModel, true)
        XCTAssertTrue(problem?.text.hasPrefix("This free model has reached its limit.") == true)
        XCTAssertEqual(Problem(json: ["type": "unknown", "message": "x"]), Problem(text: "x"))
        XCTAssertNil(Problem(json: .null))
    }

    // MARK: The page

    func testLastQuestionStandsOnTop() {
        func user(_ id: String, waiting: Bool = false) -> Row { .user(id: id, text: id, files: [], waiting: waiting) }
        func text(_ id: String) -> Row { .text(id: id, id, typing: false) }
        func split(_ rows: [Row], running: Bool = false) -> [[String]] {
            let parts = rows.turn(isRunning: running, limit: 4)
            return [parts.before.map(\.id), parts.turn.map(\.id)]
        }
        XCTAssertEqual(split([user("a"), text("b"), user("c"), text("d")]), [["a", "b"], ["c", "d"]])
        // A new question starts a page of its own at once, but not in the middle of an answer.
        XCTAssertEqual(split([user("a"), text("b"), user("c", waiting: true)]), [["a", "b"], ["c"]])
        XCTAssertEqual(split([user("a"), text("b"), user("c", waiting: true)], running: true), [[], ["a", "b", "c"]])
        XCTAssertEqual(split([user("a"), text("b"), text("c"), text("d"), text("e")]), [["a"], ["b", "c", "d", "e"]])
        XCTAssertEqual(split([text("a"), text("b")]), [[], ["a", "b"]])
        XCTAssertEqual(split([]), [[], []])
    }

    func testGreeting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let noon = Date(timeIntervalSince1970: 43_200)
        XCTAssertEqual(ChatPage.greeting(noon, calendar: calendar), "Good afternoon")
        XCTAssertEqual(ChatPage.greeting(noon, name: " Sam ", calendar: calendar), "Afternoon, Sam")
    }

    // MARK: Commands, questions, lists

    func testCommands() {
        let known = [Command(json: ["name": "persist"])!, Command(json: ["name": "swarm"])!]
        let found = ChatModel.command(in: "/persist 2h fix it", of: known)
        XCTAssertEqual(found?.name, "persist")
        XCTAssertEqual(found?.text, "2h fix it")
        XCTAssertEqual(ChatModel.command(in: "/swarm", of: known)?.text, "")
        XCTAssertNil(ChatModel.command(in: "/home/swazi is a folder", of: known))
        XCTAssertNil(ChatModel.command(in: "use /persist", of: known))
    }

    func testForm() throws {
        let form = try XCTUnwrap(AskForm(json: ["id": "f", "sessionID": "s", "title": "Pick", "fields": [
            ["key": "color", "type": "string", "required": true, "options": [["value": "r", "label": "Red"], ["value": "b", "label": "Blue"]]],
            ["key": "why", "type": "string", "required": true, "when": [["key": "color", "op": "eq", "value": "r"]]],
            ["key": "many", "type": "multiselect", "options": [["value": "1", "label": "One"]]],
        ]]))
        XCTAssertFalse(form.isComplete([:]))
        XCTAssertEqual(form.shown(["color": "b"]).map(\.key), ["color", "many"])
        XCTAssertTrue(form.isComplete(["color": "b"]))
        XCTAssertFalse(form.isComplete(["color": "r"]))
        XCTAssertEqual(form.reply(["color": "b", "why": "hidden", "many": []]), ["color": "b"])
    }

    func testChatGroups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = Date(timeIntervalSince1970: 1_798_045_200)
        let chats = [0, 1, 3, 20, 400].map { days in
            Chat(json: ["id": .string("ses_\(days)"), "time": ["updated": .number((now.timeIntervalSince1970 - Double(days) * 86400) * 1000)]])!
        }
        XCTAssertEqual(Sidebar.groups(chats, now: now, calendar: calendar).map(\.name), ["Today", "Yesterday", "Last 7 days", "Last 30 days", "Older"])
    }

    func testModels() {
        XCTAssertEqual(ModelRef(json: ["id": "a", "providerID": "p", "variant": "default"]), ModelRef(provider: "p", id: "a"))
        XCTAssertEqual(ModelRef(provider: "p", id: "a", effort: "high").json, ["id": "a", "providerID": "p", "variant": "high"])
        XCTAssertNil(AIModel(json: ["id": "a", "providerID": "p", "name": "A", "enabled": false], providers: [:]))
    }

    func testJSONKeepsNumbersAndFlags() throws {
        let json = try JSON(data: Data(#"{"a":1,"b":true,"c":null,"d":1.5,"e":["x"],"f":1798045124111}"#.utf8))
        XCTAssertEqual(json["a"], .number(1))
        XCTAssertEqual(json["b"], .bool(true))
        XCTAssertTrue(json["c"].isNull)
        XCTAssertTrue(String(decoding: json.data, as: UTF8.self).contains("1798045124111"))
        XCTAssertEqual(try JSON(data: json.data), json)
    }

    // MARK: Formatting

    func testBlocks() {
        let text = """
        # Title
        Some **words**
        on two lines

        - one
          goes on
        - two
          - deeper
        3. three
        - [x] done

        ```swift
        let a = 1

        # not a title
        ```
        | A | B |
        |---|---|
        | 1 | `x\\|y` |

        > quote
        ---
        """
        XCTAssertEqual(Block.parse(text), [
            .heading(1, "Title"), .paragraph("Some **words**\non two lines"),
            .item(depth: 0, mark: "•", "one\ngoes on"), .item(depth: 0, mark: "•", "two"), .item(depth: 1, mark: "•", "deeper"),
            .item(depth: 0, mark: "3.", "three"), .item(depth: 0, mark: "☑", "done"),
            .code(language: "swift", "let a = 1\n\n# not a title"),
            .table([["A", "B"], ["1", "`x|y`"]]), .quote("quote"), .rule,
        ])
    }

    func testUnfinishedCodeIsCode() {
        XCTAssertEqual(Block.parse("Look:\n```js\nlet a"), [.paragraph("Look:"), .code(language: "js", "let a")])
        XCTAssertEqual(Block.parse("#hashtag and 2.5 is a number"), [.paragraph("#hashtag and 2.5 is a number")])
    }

    func testPathsAreNotLinks() {
        XCTAssertNil(Block.inline("[file](/home/swazi/a.txt)").runs.first?.link)
        XCTAssertNotNil(Block.inline("[web](https://example.com)").runs.first?.link)
    }

    func testPictureIsMadeSmaller() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let big = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 1000), format: format).image { $0.fill(CGRect(x: 0, y: 0, width: 4000, height: 1000)) }
        let upload = try XCTUnwrap(Upload(picture: big))
        let small = try XCTUnwrap(UIImage(data: upload.data))
        XCTAssertEqual(small.size.width * small.scale, 2000)
        XCTAssertEqual(small.size.height * small.scale, 500)
    }
}
