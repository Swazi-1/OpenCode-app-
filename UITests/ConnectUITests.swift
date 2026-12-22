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

    func testPage() {
        connect(address: env["SERVER"]!, password: env["PASSWORD"]!)
        XCTAssertTrue(app.buttons["menu"].waitForExistence(timeout: 40))
        XCTAssertTrue(app.staticTexts["connecting"].waitForNonExistence(timeout: 60))
        sleep(20)
        shot("03-page")
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.exists)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.84)).tap()
        sleep(3)
        shot("04-tapped-message-box")
        if app.keyboards.firstMatch.waitForExistence(timeout: 5) {
            app.typeText("hello from the phone")
            sleep(2)
            shot("05-typed")
        }
        // A long press must not select the hidden text layer.
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)).press(forDuration: 1.5)
        sleep(1)
        shot("05b-long-press")
        XCTAssertFalse(app.menuItems["Look Up"].exists)
        // Closing and opening the app must not ask for the login again.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["menu"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.textFields["address"].exists)
        sleep(15)
        shot("06-reopened")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        shot("07-landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["menu"].tap()
        sleep(1)
        shot("08-menu")
    }
}
