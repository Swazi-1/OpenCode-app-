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

    func testChat() async throws {
        connect(address: env["SERVER"]!, password: env["PASSWORD"]!)
        let box = app.descendants(matching: .any)["message"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 40))
        XCTAssertEqual(app.webViews.count, 0)
        sleep(4)
        shot("03-new-chat")

        // Pick a model
        app.buttons["model"].tap()
        XCTAssertTrue(app.staticTexts["Other 2"].firstMatch.waitForExistence(timeout: 20))
        shot("04-models")
        app.staticTexts["Other 2"].firstMatch.tap()

        // Send and get an answer
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.typeText("hello from the phone")
        shot("05-typed")
        app.buttons["send"].tap()
        XCTAssertTrue(has("Hello from the test model"))
        XCTAssertTrue(app.otherElements["working"].waitForNonExistence(timeout: 40))
        sleep(2)
        shot("06-answer")

        // The website has the same chat
        let list = try await server("GET", "api/session?limit=1&order=desc&parentID=null")
        let id = try XCTUnwrap(((list["data"] as? [[String: Any]])?.first)?["id"] as? String)
        let messages = try await server("GET", "api/session/\(id)/message")["data"] as? [[String: Any]] ?? []
        XCTAssertEqual(messages.filter { $0["type"] as? String == "user" }.map { $0["text"] as? String }, ["hello from the phone"])
        let answer = try XCTUnwrap(messages.first { $0["type"] as? String == "assistant" })
        XCTAssertEqual((answer["model"] as? [String: Any])?["id"] as? String, "other")

        // What is written on the website shows up here
        _ = try await server("POST", "api/session/\(id)/prompt", ["text": "use tools from the website"])
        XCTAssertTrue(has("Say that it works") || has("Ran a command", 20))
        XCTAssertTrue(has("Ran a command"))
        sleep(4)
        shot("07-from-the-website")

        // The chat list
        app.buttons["chats"].tap()
        XCTAssertTrue(app.buttons["chat"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        shot("08-chat-list")
        app.buttons["settings"].tap()
        sleep(1)
        shot("09-settings")
        app.buttons["Done"].tap()

        // Closing and opening the app keeps the login, and the chat is still there
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["chats"].waitForExistence(timeout: 30))
        app.buttons["chats"].tap()
        XCTAssertTrue(app.buttons["chat"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["chat"].firstMatch.tap()
        XCTAssertTrue(has("Hello from the test model"))
        sleep(1)
        shot("10-reopened")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("11-landscape")
        XCUIDevice.shared.orientation = .portrait
    }
}
