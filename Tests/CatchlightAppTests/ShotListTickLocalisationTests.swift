//
//  ShotListTickLocalisationTests.swift
//  CatchlightAppTests
//
//  The Shot List tick's value and hint reach VoiceOver as `String`s, which are spoken as is
//  (a literal given straight to the modifier would be looked up in the string catalogue, a
//  `String` is not). These pin that the strings are looked up, in the language of the bundle.
//

#if canImport(Catchlight)
import XCTest
@testable import Catchlight

final class ShotListTickLocalisationTests: XCTestCase {

    private func bundle(_ language: String) -> Bundle {
        let path = Bundle.main.path(forResource: language, ofType: "lproj")
        return path.flatMap(Bundle.init(path:)) ?? .main
    }

    func testHint_isTranslated() {
        let tick = ShotListView.checkboxHint(isComplete: false, bundle: bundle("fr"))
        let untick = ShotListView.checkboxHint(isComplete: true, bundle: bundle("fr"))
        XCTAssertEqual(tick, "Double-cliquez pour cocher cet élément.")
        XCTAssertNotEqual(untick, "Double-tap to untick this item.")
        XCTAssertEqual(ShotListView.checkboxHint(isComplete: false, bundle: bundle("de")),
                       "Doppeltippen, um dieses Element abzuhaken.")
    }

    func testValue_isTranslated() {
        XCTAssertNotEqual(ShotListView.checkboxValue(isComplete: true, bundle: bundle("fr")), "checked")
        XCTAssertNotEqual(ShotListView.checkboxValue(isComplete: false, bundle: bundle("fr")), "unchecked")
    }

    func testEnglishStaysAsWritten() {
        let en = bundle("en")
        XCTAssertEqual(ShotListView.checkboxValue(isComplete: true, bundle: en), "checked")
        XCTAssertEqual(ShotListView.checkboxValue(isComplete: false, bundle: en), "unchecked")
        XCTAssertEqual(ShotListView.checkboxHint(isComplete: false, bundle: en), "Double-tap to tick this item.")
        XCTAssertEqual(ShotListView.checkboxHint(isComplete: true, bundle: en), "Double-tap to untick this item.")
    }
}
#endif
