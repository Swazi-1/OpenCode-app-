import XCTest

/// Runs against a real OpenCode server; the build sets SERVER and PASSWORD.
final class ConnectUITests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(env["SERVER"] == nil, "No test server")
        app = XCUIApplication()
        app.launchArguments = ["-reset"]
        app.launch()
    }

    private func shot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(text)
    }

    private func connect(address: String, password: String) {
        fill(app.textFields["address"], address)
        fill(app.secureTextFields["password"], password + "\n")
    }

    func testWrongPassword() {
        shot("01-first-screen")
        connect(address: env["SERVER"]!, password: "wrong")
        let problem = app.staticTexts["problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 30))
        XCTAssertTrue(problem.label.contains("password is wrong"), problem.label)
        shot("02-wrong-password")
    }

    func testNoAnswer() {
        connect(address: "127.0.0.1:9", password: "x")
        XCTAssertTrue(app.staticTexts["problem"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts["problem"].label.contains("No answer"))
    }

    // MARK: Chatting

    private func has(_ text: String, _ time: TimeInterval = 40) -> Bool {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: time)
    }

    /// Asks the server itself, like the website does.
    private func server(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://\(env["SERVER"]!)/\(path)")!)
        request.httpMethod = method
        request.setValue("Basic " + Data("opencode:\(env["PASSWORD"]!)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func bubble(_ text: String) -> XCUIElement { app.descendants(matching: .any)["You: " + text].firstMatch }

    /// Really on the screen: below the bar on top and above the message box.
    private func assertOnScreen(_ element: XCUIElement, _ what: String, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), what, line: line)
        let box = app.descendants(matching: .any)["message"].firstMatch.frame, menu = app.buttons["chats"].frame
        XCTAssertGreaterThanOrEqual(element.frame.minY, menu.maxY - 2, "\(what) is hidden on top", line: line)
        XCTAssertLessThanOrEqual(element.frame.maxY, box.minY + 2, "\(what) is hidden behind the message box", line: line)
    }

    private func answer(_ text: String) -> XCUIElement { app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch }

    private func send(_ text: String) {
        let box = app.descendants(matching: .any)["message"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 20))
        box.tap()
        box.typeText(text)
        app.buttons["send"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8), "the keyboard goes away after sending")
    }

    private func pick(_ model: String) {
        XCTAssertTrue(app.staticTexts[model].firstMatch.waitForExistence(timeout: 20))
        app.staticTexts[model].firstMatch.tap()
    }

    @MainActor
    func testChat() async throws {
        connect(address: env["SERVER"]!, password: env["PASSWORD"]!)
        let box = app.descendants(matching: .any)["message"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 40))
        XCTAssertEqual(app.webViews.count, 0)
        sleep(3)
        shot("03-new-chat")

        app.buttons["model"].tap()
        XCTAssertTrue(app.staticTexts["Other 2"].firstMatch.waitForExistence(timeout: 20))
        shot("04-models")
        pick("Other 2")

        // Send and get an answer. Nothing may slip behind the message box, not while it is written and not after.
        send("hello from the phone")
        shot("05-sent")
        assertOnScreen(bubble("hello from the phone"), "the question")
        XCTAssertTrue(has("Hello from the test model"))
        XCTAssertTrue(app.descendants(matching: .any)["working"].firstMatch.waitForNonExistence(timeout: 40))
        assertOnScreen(answer("Hello from the test model"), "the finished answer")
        sleep(2)
        assertOnScreen(bubble("hello from the phone"), "the question after the answer")
        shot("06-answer")

        // The website has the same chat
        let list = try await server("GET", "api/session?limit=1&order=desc&parentID=null")
        let id = try XCTUnwrap(((list["data"] as? [[String: Any]])?.first)?["id"] as? String)
        let messages = try await server("GET", "api/session/\(id)/message")["data"] as? [[String: Any]] ?? []
        XCTAssertEqual(messages.filter { $0["type"] as? String == "user" }.map { $0["text"] as? String }, ["hello from the phone"])
        let reply = try XCTUnwrap(messages.first { $0["type"] as? String == "assistant" })
        XCTAssertEqual((reply["model"] as? [String: Any])?["id"] as? String, "other")

        // What is written on the website shows up here
        _ = try await server("POST", "api/session/\(id)/prompt", ["text": "use tools from the website"])
        XCTAssertTrue(has("Ran a command"))
        XCTAssertTrue(app.descendants(matching: .any)["working"].firstMatch.waitForNonExistence(timeout: 40))
        sleep(1)
        assertOnScreen(bubble("use tools from the website"), "the question from the website")
        shot("07-from-the-website")

        // A model whose free use is gone says so clearly, and another one can be picked right there
        app.buttons["chat-menu"].tap()
        app.buttons["Choose a model"].tap()
        pick("Used up 3")
        send("one more")
        let another = app.buttons["Choose another model"]
        XCTAssertTrue(another.waitForExistence(timeout: 30))
        XCTAssertTrue(has("This free model has reached its limit"))
        shot("08-limit")
        another.tap()
        pick("Tiny 1")
        sleep(2)
        let info = try await server("GET", "api/session/\(id)")["data"] as? [String: Any]
        XCTAssertEqual((info?["model"] as? [String: Any])?["id"] as? String, "tiny", "the server hears about the new model at once")

        // The chat list and the settings, light and dark
        app.buttons["chats"].tap()
        XCTAssertTrue(app.buttons["chat"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        shot("09-chat-list")
        app.buttons["settings"].tap()
        sleep(1)
        shot("10-settings")
        app.buttons["Automatic"].firstMatch.tap()
        app.buttons["Light"].firstMatch.tap()
        sleep(1)
        shot("11-settings-light")
        app.buttons["close"].firstMatch.tap()
        sleep(1)
        shot("12-chat-list-light")
        app.buttons["chat"].firstMatch.tap()
        sleep(1)
        shot("13-chat-light")
        app.buttons["chats"].tap()
        app.buttons["settings"].tap()
        app.buttons["Light"].firstMatch.tap()
        app.buttons["Dark"].firstMatch.tap()
        app.buttons["close"].firstMatch.tap()

        // Closing and opening the app keeps the login, and the chat is still there
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["chats"].waitForExistence(timeout: 30))
        app.buttons["chats"].tap()
        XCTAssertTrue(app.buttons["chat"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["chat"].firstMatch.tap()
        XCTAssertTrue(has("This free model has reached its limit"))
        sleep(1)
        shot("14-reopened")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("15-landscape")
        XCUIDevice.shared.orientation = .portrait
    }
}
