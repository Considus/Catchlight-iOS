//
//  PaywallHeadingFitTests.swift
//  CatchlightTests (app module)
//
//  The paywall heading draws at 38pt unless its first line would come within 5pt of the
//  close button, and only then smaller. The list of headings that do was measured from
//  simulator pictures of every language at these three widths.
//

import XCTest
@testable import Catchlight

final class PaywallHeadingFitTests: XCTestCase {

    private let widths: [CGFloat] = [375, 393, 440]
    private let keys = ["trial": "Start free,\nkeep your thoughts,\nprivately.",
                        "used": "Keep your thoughts,\nprivately."]

    /// Heading text by language, then by which heading it is.
    private func headings() throws -> [String: [String: String]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .appendingPathComponent("Catchlight/Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = try XCTUnwrap(catalog?["strings"] as? [String: Any])
        var result: [String: [String: String]] = [:]
        for (which, key) in keys {
            result["en", default: [:]][which] = key
            let entry = strings[key] as? [String: Any]
            let localizations = try XCTUnwrap(entry?["localizations"] as? [String: Any])
            for (code, localization) in localizations where code != "en" {
                let unit = (localization as? [String: Any])?["stringUnit"] as? [String: Any]
                result[code, default: [:]][which] = try XCTUnwrap(unit?["value"] as? String)
            }
        }
        return result
    }

    func testOnlyTheHeadingsThatReachTheCloseButtonShrink() throws {
        var shrunk: Set<String> = []
        var checked = 0
        for (language, byHeading) in try headings() {
            for (which, text) in byHeading {
                for width in widths {
                    let points = PaywallHeadingFit.points(for: text, width: width, language: language)
                    let name = "\(Int(width))-\(language)-\(which)"
                    checked += 1
                    XCTAssertGreaterThanOrEqual(points, 32, name)
                    XCTAssertLessThanOrEqual(points, 38, name)
                    if points < 38 {
                        shrunk.insert(name)
                        print("PAYWALL-HEADING-SHRUNK \(name) \(points)")
                    }
                }
            }
        }
        XCTAssertEqual(checked, 114)
        XCTAssertEqual(shrunk.sorted(), [
            // Touching the close button.
            "375-fi-used", "375-th-used", "375-tr-used", "393-pt-PT-used", "440-sv-used",
            // Within 4pt of it.
            "375-es-trial", "375-pt-BR-trial", "393-tr-used", "393-fi-used",
        ].sorted())
    }
}
