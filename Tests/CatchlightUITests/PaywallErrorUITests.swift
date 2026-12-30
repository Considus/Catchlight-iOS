//
//  PaywallErrorUITests.swift
//
//  A purchase or restore that fails says so just above "Subscribe now", on the
//  first screen of the iPhone SE and the iPhone 17. Run on both phones.
//  `--uitesting-purchase-error` puts the message a failed purchase leaves on screen,
//  because a UI test cannot make the App Store refuse one.
//

import XCTest

final class PaywallErrorUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchPaywallWithError() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-lapsed", "--uitesting-purchase-error",
                               "-appearanceMode", "daylight"]
        app.launch()
        XCTAssertTrue(anyElement(in: app, id: "paywall-subscribe").waitForExistence(timeout: 10))
        return app
    }

    private func keepScreenshot(_ name: String, of app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPurchaseError_isJustAboveSubscribe_onTheFirstScreen() {
        let app = launchPaywallWithError()
        let subscribe = anyElement(in: app, id: "paywall-subscribe")
        let error = anyElement(in: app, id: "paywall-error")
        XCTAssertTrue(error.waitForExistence(timeout: 5), "no purchase error on the paywall")
        keepScreenshot("paywall-purchase-error", of: app)
        XCTAssertTrue(error.label.contains("Purchase couldn't complete"), "message was: \(error.label)")
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(error.frame.maxY, screen.height, "the error is below the first screen")
        XCTAssertLessThanOrEqual(error.frame.maxY, subscribe.frame.minY,
                                 "the error is not above Subscribe (error maxY \(error.frame.maxY), Subscribe minY \(subscribe.frame.minY))")
        XCTAssertLessThanOrEqual(subscribe.frame.minY - error.frame.maxY, 24, "the error is not just above Subscribe")
    }

    /// At the largest text size that place is more than a screen above Restore
    /// purchases, so the page has to scroll to a failure when it appears.
    func testFailedRestore_atLargestText_bringsTheErrorOnScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-lapsed", "--uitesting-restore-error",
                               "-appearanceMode", "daylight",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let sheet = anyElement(in: app, id: "paywall-sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        let restore = anyElement(in: app, id: "paywall-restore")
        for _ in 0..<20 where !(restore.exists && restore.isHittable) { app.swipeUp() }
        XCTAssertTrue(restore.isHittable)
        restore.tap()

        let error = anyElement(in: app, id: "paywall-error")
        XCTAssertTrue(error.waitForExistence(timeout: 5), "no error after the failed restore")
        let onScreen = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            error.frame.minY >= sheet.frame.minY && error.frame.maxY <= app.windows.firstMatch.frame.height
        }, object: nil)
        let result = XCTWaiter().wait(for: [onScreen], timeout: 5)
        keepScreenshot("paywall-restore-error-largest-text", of: app)
        XCTAssertEqual(result, .completed,
                       "the error is off screen (frame \(error.frame), sheet top \(sheet.frame.minY))")
        let dismiss = anyElement(in: app, id: "paywall-dismiss")
        XCTAssertTrue(dismiss.exists)
        XCTAssertFalse(error.frame.intersects(dismiss.frame),
                       "the close button covers the error (error \(error.frame), button \(dismiss.frame))")
    }

    /// Restore purchases is lower down and leaves its failure in the same place, so
    /// that place has to still be on screen after scrolling down to tap it.
    func testError_staysOnScreen_whenScrolledToRestorePurchases() {
        let app = launchPaywallWithError()
        let restore = anyElement(in: app, id: "paywall-restore")
        for _ in 0..<8 where !(restore.exists && restore.isHittable) { app.swipeUp() }
        XCTAssertTrue(restore.isHittable)
        let error = anyElement(in: app, id: "paywall-error")
        keepScreenshot("paywall-error-scrolled-to-restore", of: app)
        XCTAssertGreaterThanOrEqual(error.frame.minY, 0, "the error has scrolled off the top")
        XCTAssertLessThanOrEqual(error.frame.maxY, app.windows.firstMatch.frame.height, "the error is off the bottom")
    }
}
