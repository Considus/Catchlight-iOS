//
//  ImportFolderWordingTests.swift
//  CatchlightTests (app module)
//
//  Files a person puts in the Import folder aren't encrypted by Catchlight, so the Start over
//  wording speaks only of the Takes' cloud copies and says the Import files stay readable.
//  The tests read the source file and the catalog, so they hold the wording the screen draws.
//

import XCTest

final class ImportFolderWordingTests: XCTestCase {

    private let note = "Erases every Take here and creates a new Privacy phrase. Cloud copies of your Takes become unreadable too. Export first, it is the only way back."
    private let exportOffer = "Export Takes now. This is the only way to preserve them. This will make cloud copies of your Takes unreadable."
    private let confirmation = "This deletes every Take on this device and the Privacy phrase that unlocks them. Takes in your cloud folder will be unreadable. Files in the Import folder stay readable. This cannot be undone."

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .resolvingSymlinksInPath()
    }

    private func catalog() throws -> [String: Any] {
        let url = repoRoot.appendingPathComponent("Catchlight/Resources/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(json?["strings"] as? [String: Any])
    }

    private func translations(of key: String) throws -> [String: String] {
        let entry = try XCTUnwrap(try catalog()[key] as? [String: Any], "the catalog has no key: \(key)")
        let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
        return localizations.compactMapValues {
            (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
    }

    func testStartOverDrawsTheNewWording() throws {
        let source = try String(contentsOf: repoRoot.appendingPathComponent("Catchlight/UI/Settings/SettingsView.swift"),
                                encoding: .utf8)
        for sentence in [note, exportOffer, confirmation] {
            XCTAssertTrue(source.contains("\"\(sentence)\""), "Settings does not draw: \(sentence)")
        }
    }

    func testTheNewWordingIsTranslatedIntoEveryLanguage() throws {
        for key in [note, exportOffer, confirmation] {
            let translated = try translations(of: key).filter { $0.key != "en" }
            XCTAssertEqual(translated.count, 18, key)
            XCTAssertFalse(translated.values.contains(""), key)
        }
    }

    func testEveryTranslationOfTheConfirmationNamesTheImportFolder() throws {
        for (language, value) in try translations(of: confirmation) {
            XCTAssertTrue(value.contains("Import"), "\(language) does not name the Import folder")
        }
    }
}
