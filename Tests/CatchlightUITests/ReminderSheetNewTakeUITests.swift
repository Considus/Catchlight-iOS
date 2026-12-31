//
//  ReminderSheetNewTakeUITests.swift
//  CatchlightUITests
//
//  A widget's New Take arrives while the editor's reminder sheet is open: the reminder still
//  goes on the Take the sheet was opened for, and the new Take opens after it.
//

import XCTest

final class ReminderSheetNewTakeUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private let title = "Call the framer back"

    func testDone_putsTheReminderOnTheTakeTheSheetWasOpenedFor() {
        let app = openSheetThenNewTake()
        tapWhenReady(anyElement(in: app, id: "Done"))
        assertNewTakeOpensThenDiscardIt(app)

        tapWhenReady(takeRow(in: app, withLabelStarting: title))
        let remind = anyElement(in: app, id: "reminder-button")
        XCTAssertTrue(remind.waitForExistence(timeout: 8))
        XCTAssertEqual(remind.label, "Edit reminder", "the reminder isn't on the Take the sheet was opened for")
    }

    func testCancel_stillOpensTheNewTake() {
        let app = openSheetThenNewTake()
        tapWhenReady(anyElement(in: app, id: "Cancel"))
        assertNewTakeOpensThenDiscardIt(app)

        tapWhenReady(takeRow(in: app, withLabelStarting: title))
        let remind = anyElement(in: app, id: "reminder-button")
        XCTAssertTrue(remind.waitForExistence(timeout: 8))
        XCTAssertEqual(remind.label, "Add reminder")
    }

    func testSwipingTheSheetAway_stillOpensTheNewTake() {
        let app = openSheetThenNewTake()
        let bar = app.navigationBars["Reminder"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(bar.waitForNonExistence(timeout: 8), "the swipe didn't close the sheet")
        assertNewTakeOpensThenDiscardIt(app)
    }

    private func openSheetThenNewTake() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        app.launch()
        // `tapUntil` also clears a new simulator's keyboard introduction, which covers the editor bar.
        tapUntil(takeRow(in: app, withLabelStarting: title), appears: app.textViews.firstMatch)
        let remind = anyElement(in: app, id: "reminder-button")
        XCTAssertTrue(waitUntilHittable(remind))
        XCTAssertEqual(remind.label, "Add reminder", "the Take already has a reminder, so the test proves nothing")
        remind.tap()
        XCTAssertTrue(app.navigationBars["Reminder"].waitForExistence(timeout: 8))
        // What the New Take widget opens.
        // Through the system, so the running app receives it (`app.open` would relaunch it).
        XCUIDevice.shared.system.open(URL(string: "catchlight://new?mode=note")!)
        sleep(3)
        XCTAssertTrue(app.navigationBars["Reminder"].exists,
                      "the sheet went away, so the test proves nothing\n\(app.debugDescription)")
        return app
    }

    /// The editor on the new, empty Take offers "Add reminder"; discard it to get back to the list.
    private func assertNewTakeOpensThenDiscardIt(_ app: XCUIApplication) {
        let remind = anyElement(in: app, id: "reminder-button")
        XCTAssertTrue(remind.waitForExistence(timeout: 8),
                      "no editor opened for the new Take\n\(app.debugDescription)")
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String ?? "", "", "the editor doesn't hold a new, empty Take")
        tapWhenReady(anyElement(in: app, id: "Discard changes"))
    }
}
