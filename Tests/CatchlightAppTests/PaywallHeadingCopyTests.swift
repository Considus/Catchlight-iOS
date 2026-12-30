//
//  PaywallHeadingCopyTests.swift
//  CatchlightTests (app module)
//
//  The paywall heading is three lines in English. A translation breaks its lines with a
//  line break, as the English does, never with a slash that would be drawn on screen.
//

import XCTest

final class PaywallHeadingCopyTests: XCTestCase {

    private let heading = "Start free,\nkeep your thoughts,\nprivately."

    func testEveryTranslationBreaksItsLinesWithLineBreaks_notSlashes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent("Catchlight/Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let entry = (catalog?["strings"] as? [String: Any])?[heading] as? [String: Any]
        let localizations = try XCTUnwrap(entry?["localizations"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(localizations.count, 18, "expected the heading to carry 18 translations")

        for (code, localization) in localizations {
            let unit = (localization as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = try XCTUnwrap(unit?["value"] as? String, "\(code) has no value")
            XCTAssertFalse(value.contains("/") || value.contains("／"), "\(code) draws a slash: \(value)")
            XCTAssertEqual(value.components(separatedBy: "\n").count, 3, "\(code) is not on three lines: \(value)")
        }
    }
}
