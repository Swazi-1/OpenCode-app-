import XCTest
@testable import OpenCodePi

final class VoiceTests: XCTestCase {
    private func said(_ pieces: [(String, Bool)]) -> String {
        var spoken = Spoken()
        for (index, piece) in pieces.enumerated() {
            spoken.hear(piece.0, closes: piece.1, at: Date(timeIntervalSince1970: Double(index) * 0.2))
        }
        return spoken.text
    }

    func testKeepsWhatWasSaidBeforeAPause() {
        let first = "Hello, how are you doing, DeepSeek?"
        XCTAssertEqual(said([("Hello", false), (first, true), ("Hello", false)]), first + " Hello")
        XCTAssertEqual(said([("Hello", false), (first, false), ("Hello", false)]), first + " Hello")
        XCTAssertEqual(said([(first, true), ("What", false), ("What is new", true), ("Bye", false)]), first + " What is new Bye")
    }

    func testCorrectionsAreNotAddedTwice() {
        XCTAssertEqual(said([("I scream", false), ("Ice cream is", false), ("Ice cream is good", false)]), "Ice cream is good")
        XCTAssertEqual(said([("Hello there", true), ("Hello there.", true), ("Hello there. How are you", false)]), "Hello there. How are you")
        XCTAssertEqual(said([("Hello there", true), ("Hello there how is", false), ("Hello there who is it", false)]), "Hello there who is it")
        XCTAssertEqual(said([("Hello there", false), ("", true)]), "Hello there")
    }
}
