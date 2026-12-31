//
//  NoticeStripTextSizeUITests.swift
//  CatchlightUITests
//
//  A notice strip above Dailies shows its whole message at the largest text size: its × or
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
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-notice", "--uitesting-notifications-off",
                               "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityXXXL",
                               "-AppleLocale", "en_US", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(anyElement(in: app, id: "reminders-silenced-turn-on").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dismiss quarantine notice"].exists, "the quarantine strip is missing")
        Thread.sleep(forTimeInterval: 1) // the strips slide in

        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = "notice-strips-max-text"
        shot.lifetime = .keepAlways
        add(shot)

        let onScreen = try lettersAndDigits(readText(in: XCTUnwrap(screenshot.image.cgImage)))
        for message in ["Enable notifications", "1 Take couldn't be verified and was skipped."] {
            XCTAssertTrue(onScreen.contains(lettersAndDigits(message)),
                          "\"\(message)\" is not shown in full. Read from the screen: \(onScreen)")
        }

        // The strips are much taller now: their controls and Add must still be reachable.
        XCTAssertTrue(anyElement(in: app, id: "reminders-silenced-turn-on").isHittable, "Turn on")
        XCTAssertTrue(app.buttons["reminders-silenced-dismiss"].isHittable, "the notifications strip's x")
        XCTAssertTrue(app.buttons["Dismiss quarantine notice"].isHittable, "Dismiss")
        XCTAssertTrue(app.buttons["add-button"].isHittable, "Add")

        // And Dailies below them must still be usable: a Take shows and can be tapped.
        let row = takeRow(in: app, withLabelStarting: "Call the framer")
        XCTAssertTrue(row.exists, "no Take below the strips")
        print("STRIP-FRAMES dismissMaxY=\(app.buttons["Dismiss quarantine notice"].frame.maxY) "
            + "row=\(row.frame) add=\(app.buttons["add-button"].frame) window=\(app.windows.firstMatch.frame)")
        XCTAssertTrue(row.isHittable, "the first Take cannot be tapped")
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
