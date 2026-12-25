//
//  BundleProofUITests.swift
//  CatchlightUITests
//
//  Throwaway, never merged: fails on purpose with the Scene menu open, the same place the
//  lost tap was seen, so the kept result bundle can be checked for a screenshot and the
//  element tree.
//

import XCTest

final class BundleProofUITests: XCTestCase {

    func testFailsOnPurposeWithTheSceneMenuOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "night"]
        app.launch()

        swipeUpWhenReady(app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch)
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Scene")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "No Scene row in Settings")
        picker.tap()
        let item = app.buttons["Jade"]
        XCTAssertTrue(waitUntilHittable(item), "The Scene menu did not open")
        // No tap: the menu stays open, as it did after the lost tap.
        XCTAssertTrue(item.waitForNonExistence(timeout: 3), "BUNDLE PROOF: failed on purpose")
    }
}
