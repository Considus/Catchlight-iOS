//
//  PhraseEntryGridTests.swift
//  CatchlightAppTests
//
//  The 12 Privacy phrase boxes must keep every letter however fast it arrives. "The keyboard"
//  here is whichever box is first responder at the moment of each keystroke, as it is for a
//  real one.
//

import SwiftUI
import UIKit
import XCTest
@testable import Catchlight

@MainActor
final class PhraseEntryGridTests: XCTestCase {
    private let words = ["abandon", "ability", "able", "about", "above", "absent",
                         "absorb", "abstract", "absurd", "abuse", "access", "accident"]

    private final class Entry { var fields: [String] = [] }

    private struct Host: View {
        let entry: Entry
        @State private var fields = Array(repeating: "", count: 12)
        var body: some View {
            ScrollView { PhraseEntryGrid(fields: $fields) }
                .onChange(of: fields) { _, new in entry.fields = new }
        }
    }

    private var window: UIWindow!
    private var entry: Entry!

    override func setUp() async throws {
        entry = Entry()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(entry: entry))
        window.makeKeyAndVisible()
        settle(0.5)
        XCTAssertTrue(try box(1).becomeFirstResponder())
        settle(0.3)
    }

    override func tearDown() async throws {
        window.endEditing(true)
        window.isHidden = true
        window = nil
    }

    /// A guard: this one passed before the fix too. The six-millisecond test reproduces the fault.
    func testKeysArrivingWithNoPauseAllLandInTheirBoxes() throws {
        try type(words.joined(separator: " "), pause: 0)
        XCTAssertEqual(entry.fields, words)
    }

    func testKeysArrivingSixMillisecondsApartAllLandInTheirBoxes() throws {
        try type(words.joined(separator: " "), pause: 0.006)
        XCTAssertEqual(entry.fields, words)
    }

    func testReturnThenKeysWithNoPauseLandInTheNextBox() throws {
        for (i, word) in words.enumerated() {
            try type(word, pause: 0)
            if i < 11 {
                let current = try focused()
                _ = current.delegate?.textFieldShouldReturn?(current)
            }
        }
        settle(0.5)
        XCTAssertEqual(entry.fields, words)
    }

    func testPastingTheWholePhraseFillsEveryBox() throws {
        UIPasteboard.general.string = words.joined(separator: " ")
        defer { UIPasteboard.general.items = [] }
        try box(1).paste(nil)
        settle(0.5)
        XCTAssertEqual(entry.fields, words)
    }

    /// Autofill, dictation and text replacement hand the field the whole string at once.
    func testAWholeNumberedPhraseInsertedAtOnceFillsEveryBox() throws {
        let numbered = words.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: " ")
        try focused().insertText(numbered)
        settle(0.5)
        XCTAssertEqual(entry.fields, words)
    }

    /// The keyboard moves to box 12 within the insert, so box 12 must already show its word or
    /// the next key replaces it.
    func testALetterStraightAfterAWholePhraseIsAddedToTheLastWord() throws {
        try focused().insertText(words.joined(separator: " "))
        try focused().insertText("x")
        settle(0.5)
        XCTAssertEqual(entry.fields, words.dropLast() + ["accidentx"])
    }

    func testASpaceStraightAfterAWholePhraseKeepsTheLastWord() throws {
        try focused().insertText(words.joined(separator: " "))
        try focused().insertText(" ")
        settle(0.5)
        XCTAssertEqual(entry.fields, words)
    }

    /// Very large text puts the boxes in one column, where the lower ones are not built yet.
    func testTypingAtTheLargestTextSizeFillsEveryBox() throws {
        window.endEditing(true)
        window.rootViewController = UIHostingController(
            rootView: Host(entry: entry).environment(\.dynamicTypeSize, .accessibility5))
        settle(0.5)
        XCTAssertTrue(try box(1).becomeFirstResponder())
        settle(0.3)
        try type(words.joined(separator: " "), pause: 0.05)
        XCTAssertEqual(entry.fields, words)
    }

    // MARK: - Driving the boxes

    private func type(_ text: String, pause: TimeInterval) throws {
        for character in text {
            try focused().insertText(String(character))
            if pause > 0 { settle(pause) }
        }
        settle(0.5)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private var boxes: [UITextField] {
        func find(_ view: UIView) -> [UITextField] {
            if let field = view as? UITextField { return [field] }
            return view.subviews.flatMap(find)
        }
        return find(window)
    }

    private func box(_ number: Int) throws -> UITextField {
        try XCTUnwrap(boxes.first { $0.accessibilityIdentifier == "restore-word-\(number)" })
    }

    private func focused() throws -> UITextField {
        try XCTUnwrap(boxes.first(where: \.isFirstResponder), "no box has the keyboard")
    }
}
