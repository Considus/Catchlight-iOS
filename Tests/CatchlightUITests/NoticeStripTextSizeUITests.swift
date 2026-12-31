//
//  NoticeStripTextSizeUITests.swift
//  CatchlightUITests
//
//  A notice strip above Dailies shows its whole message at large text sizes: its × or
//  Dismiss removes the notice, so a message cut off there is one the user never gets to read.
//  The accessibility label carries the full string even when the drawing is cut, and Apple's
//  clipped-text audit missed one of the two cut messages, so the check reads the screen itself.
//

import XCTest
import Vision

final class NoticeStripTextSizeUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    func testStripMessages_canBeReadInFull_atMaxTextSize() throws {
        try assertMessagesReadInFull(size: "UICTContentSizeCategoryAccessibilityXXXL")
    }

    /// The largest size below the accessibility range, where the strips stay up while typing.
    func testStripMessages_canBeReadInFull_atLargestStandardSize() throws {
        try assertMessagesReadInFull(size: "UICTContentSizeCategoryXXXL")
    }

    /// With both strips up at the largest size, a Take below them can still be scrolled fully
    /// into view and tapped. The drag starts just above the toolbar, on the timeline: a swipe
    /// from the middle of the screen lands on the heading, which does not scroll.
    func testTakeBelowStrips_canBeScrolledIntoView_atMaxTextSize() throws {
        let app = launch(size: "UICTContentSizeCategoryAccessibilityXXXL")
        let add = app.buttons["add-button"]
        waitUntilStill(app.buttons["Dismiss quarantine notice"])
        attach(XCUIScreen.main.screenshot(), name: "strips-rest")

        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: add.frame.midX, dy: add.frame.minY - 6))
        // The FIRST Take: on a 375pt-wide phone the stacked banners leave room for one row, not
        // two, and a row that is never vended cannot be scrolled to.
        let row = takeRow(in: app, withLabelStarting: "Call the framer")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no Take is on Dailies")
        // Short drags, as a thumb would: stop as soon as the Take is clear of the toolbar.
        for drag in 1...10 where row.frame.maxY > add.frame.minY {
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -60)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            attach(XCUIScreen.main.screenshot(), name: "strips-scrolled-\(drag)")
        }
        XCTAssertGreaterThan(row.frame.minY, 0, "the Take is off the top of the screen")
        XCTAssertLessThanOrEqual(row.frame.maxY, add.frame.minY, "the Take is under the toolbar")
        XCTAssertTrue(row.isHittable, "the Take cannot be tapped")
    }

    private func assertMessagesReadInFull(size: String) throws {
        let app = launch(size: size)
        let turnOn = anyElement(in: app, id: "reminders-silenced-turn-on")
        let dismiss = app.buttons["Dismiss quarantine notice"]
        waitUntilStill(dismiss) // the strips slide in

        attach(XCUIScreen.main.screenshot(), name: "notice-strips-\(size)")

        for message in ["Enable notifications", "1 Take couldn't be verified and was skipped."] {
            // Read only the message's own box: beside a button, the lines of a whole-screen
            // read come back interleaved with the button's title.
            let element = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", message)).firstMatch
            XCTAssertTrue(element.exists, "no element carries \"\(message)\"")
            // An over-tall stack scrolls inside its own zone (topStripsZoneHeight), so a
            // message can start below the zone's edge. Read it where it is fully inside.
            XCTAssertTrue(scrollStripIntoView(element, app: app), "\"\(message)\" cannot be brought into view")
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let scale = CGFloat(image.width) / app.windows.firstMatch.frame.width
            let box = element.frame.insetBy(dx: -2, dy: -2)
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            let onScreen = try lettersAndDigits(readText(in: XCTUnwrap(image.cropping(to: box))))
            XCTAssertTrue(onScreen.contains(lettersAndDigits(message)),
                          "\"\(message)\" is not shown in full. Read from the screen: \(onScreen)")
        }

        // The strips are taller: their controls and Add must still be reachable.
        XCTAssertTrue(turnOn.isHittable, "Turn on")
        XCTAssertTrue(app.buttons["reminders-silenced-dismiss"].isHittable, "the notifications strip's x")
        XCTAssertTrue(dismiss.isHittable, "Dismiss")
        XCTAssertTrue(app.buttons["add-button"].isHittable, "Add")
    }

    /// Drag the notice stack until the message sits wholly inside its zone. A plain (uncapped)
    /// stack has no scroll to drag and is already on screen.
    private func scrollStripIntoView(_ element: XCUIElement, app: XCUIApplication) -> Bool {
        let zone = app.scrollViews["notice-strips"]
        guard zone.exists else { return element.exists }
        for _ in 0..<4 {
            if element.frame.minY >= zone.frame.minY - 1 && element.frame.maxY <= zone.frame.maxY + 1 {
                return true
            }
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: zone.frame.midX, dy: zone.frame.maxY - 8))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -50)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        return false
    }

    /// Dailies with both the notifications strip and the quarantine strip up.
    private func launch(size: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-notice", "--uitesting-notifications-off",
                               "-UIPreferredContentSizeCategoryName", size,
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(anyElement(in: app, id: "reminders-silenced-turn-on").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dismiss quarantine notice"].exists, "the quarantine strip is missing")
        return app
    }

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func readText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func lettersAndDigits(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}
