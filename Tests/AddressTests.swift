import XCTest
@testable import OpenCodePi

final class AddressTests: XCTestCase {
    private func urls(_ text: String) -> [String] { Address.candidates(text).map(\.absoluteString) }

    func testHomeAddress() {
        XCTAssertEqual(urls("192.168.2.148").first, "http://192.168.2.148:645/")
        XCTAssertEqual(urls(" 192.168.2.148:645 ").first, "http://192.168.2.148:645/")
        XCTAssertEqual(urls("raspberrypi.local").first, "http://raspberrypi.local:645/")
        XCTAssertEqual(urls("http://192.168.2.148:645/?session=x#y"), ["http://192.168.2.148:645/"])
    }

    func testPublicAddressPrefersEncryption() {
        XCTAssertEqual(urls("pi.example.com").first, "https://pi.example.com/")
        XCTAssertEqual(urls("pi.example.com:8443").first, "https://pi.example.com:8443/")
        XCTAssertEqual(urls("https://pi.example.com/code").first, "https://pi.example.com/code/")
    }

    func testBadInput() {
        for text in ["", "   ", "two words", "ftp://x", "http://"] { XCTAssertEqual(urls(text), [], text) }
    }

    func testDropsLoginFromAddress() {
        XCTAssertEqual(urls("http://me:secret@192.168.2.148:645"), ["http://192.168.2.148:645/"])
    }

    func testPrivateHosts() {
        for host in ["10.0.0.2", "172.16.0.1", "172.31.9.9", "192.168.2.148", "100.64.0.1", "100.127.1.1", "localhost", "pi.tail1234.ts.net", "[fd7a::1]"] {
            XCTAssertTrue(Address.isPrivate(host), host)
        }
        for host in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.1.1", "example.com", "192.168.2.148.evil.com", "2001:db8::1"] {
            XCTAssertFalse(Address.isPrivate(host), host)
        }
    }

    func testExposed() {
        XCTAssertTrue(Address.isExposed(URL(string: "http://example.com/")!))
        XCTAssertFalse(Address.isExposed(URL(string: "https://example.com/")!))
        XCTAssertFalse(Address.isExposed(URL(string: "http://192.168.2.148:645/")!))
    }

    func testKeepsOpenChatWhenSwitchingAddress() {
        let home = URL(string: "http://192.168.2.148:645/")!, away = URL(string: "https://pi.example.com/")!
        XCTAssertEqual(Address.move(URL(string: "http://192.168.2.148:645/?session=ses_1"), from: home, to: away).absoluteString, "https://pi.example.com/?session=ses_1")
        XCTAssertEqual(Address.move(URL(string: "https://other.com/?a=b"), from: home, to: away), away)
        XCTAssertEqual(Address.move(nil, from: nil, to: away), away)
    }

    func testAnswers() {
        XCTAssertNil(Connection.judge(status: 200, type: "application/json", body: Data()))
        XCTAssertEqual(Connection.judge(status: 401, type: nil, body: Data()), .wrongPassword)
        XCTAssertEqual(Connection.judge(status: 502, type: nil, body: Data()), .serverDown)
        XCTAssertEqual(Connection.judge(status: 200, type: "text/html", body: Data()), .notOpenCode)
        // Only a refused login waits for the user. A restart must be tried again.
        XCTAssertTrue(ConnectError.wrongPassword.needsUser)
        XCTAssertTrue(ConnectError.locked.needsUser)
        XCTAssertFalse(ConnectError.serverDown.needsUser)
    }

    func testKeychain() {
        Keychain.password = "pä$$ 1"
        XCTAssertEqual(Keychain.password, "pä$$ 1")
        Keychain.password = "2"
        XCTAssertEqual(Keychain.password, "2")
        Keychain.password = nil
        XCTAssertNil(Keychain.password)
    }

    /// The expected values come from the server's own code (Node).
    func testProofMatchesServer() {
        let pass = OutsidePass(key: String(repeating: "a", count: 43), url: nil)
        XCTAssertEqual(pass.id, "66d34fba71f8f450")
        XCTAssertEqual(pass.proof(for: String(repeating: "ab", count: 16)), "97a14c18fe43b491273a783e4e091e4a63f46384f418355e438f10b926417d35")
    }

    func testOutsideKeyIsSaved() {
        let pass = OutsidePass(key: "k", url: URL(string: "https://pi.example.com/"))
        Keychain.outside = pass
        XCTAssertEqual(Keychain.outside, pass)
        Keychain.clear()
        XCTAssertNil(Keychain.outside)
    }

    // MARK: Which address

    private let homeURL = Connected(url: URL(string: "http://192.168.2.148:645/")!, cookies: [])
    private let secureURL = Connected(url: URL(string: "https://pi.example.com/")!, cookies: [])

    func testEncryptedAddressFirst() async throws {
        let found = try await Connection.choose(stay: false, secure: { _ in self.secureURL }, home: { self.homeURL })
        XCTAssertEqual(found.url, secureURL.url)
    }

    func testHomeWhenInternetIsDownOrKeyWasRemoved() async throws {
        for problem in [ConnectError.unreachable(local: false), .awayRefused, .serverDown, .notOpenCode] {
            let found = try await Connection.choose(stay: false, secure: { _ in throw problem }, home: { self.homeURL })
            XCTAssertEqual(found.url, homeURL.url)
        }
        let old = try await Connection.choose(stay: false, secure: nil, home: { self.homeURL })
        XCTAssertEqual(old.url, homeURL.url)
    }

    func testOpenHomePageStaysThere() async throws {
        let found = try await Connection.choose(stay: true, secure: { _ in self.secureURL }, home: { self.homeURL })
        XCTAssertEqual(found.url, homeURL.url)
        let left = try await Connection.choose(stay: true, secure: { _ in self.secureURL }, home: { nil })
        XCTAssertEqual(left.url, secureURL.url)
    }

    func testSlowMobileNetworkGetsMoreTime() async throws {
        let found = try await Connection.choose(stay: false, secure: {
            if $0 < 10 { throw ConnectError.unreachable(local: false) }
            return self.secureURL
        }, home: { nil })
        XCTAssertEqual(found.url, secureURL.url)
    }

    func testWrongPasswordIsNotTriedTwice() async {
        do {
            _ = try await Connection.choose(stay: false, secure: { _ in throw ConnectError.wrongPassword }, home: { XCTFail("asked home"); return nil })
            XCTFail("should fail")
        } catch { XCTAssertEqual(error as? ConnectError, .wrongPassword) }
    }

    func testRefusedAwayFromHomeSaysSo() async {
        do {
            _ = try await Connection.choose(stay: false, secure: { _ in throw ConnectError.awayRefused }, home: { nil })
            XCTFail("should fail")
        } catch { XCTAssertEqual(error as? ConnectError, .awayRefused) }
    }
}
