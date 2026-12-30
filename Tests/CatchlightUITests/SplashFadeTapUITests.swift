//
//  SplashFadeTapUITests.swift
//  CatchlightUITests
//
//  A tap made while the launch splash is fading out reaches the screen underneath. The splash
//  stays on top until its fade ends, so unless it lets taps through, the first one is lost.
//

import XCTest

final class SplashFadeTapUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testRestoreLinkActsAsSoonAsItCanBeHit() {
        let app = XCUIApplication()
        app.launchArguments = ["-appearanceMode", "daylight"]
        for launch in 1...5 {
            app.launch()
            let link = app.buttons["onboarding-restore-link"]
            XCTAssertTrue(link.waitForExistence(timeout: 12), "onboarding did not appear")
            // No sleep: the tap has to land inside the splash's half-second fade.
            let end = Date().addingTimeInterval(10)
            while !link.isHittable, Date() < end {}
            link.tap()
            let first = app.descendants(matching: .any).matching(identifier: "restore-word-1").firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 8), "launch \(launch): the first tap was lost")
            app.terminate()
        }
    }
}
