//
//  CoreFlowsUITests.swift
//  CatchlightUITests
//
//  Workplan §7.4 — XCUITest for the six core user flows. Each flow asserts the
//  two-tap rule structurally via `assertReachableInTwoInteractions`; the
//  standalone one-tap regression anchor lives in TwoTapRegressionTests.swift.
//
//  Resting state for every test: app open, Dailies tab visible, two seeded
//  Takes in the in-memory store ("Buy film for the weekend shoot" and "Call the
//  framer back"). See Wiring.makeAppModel for how `--uitesting` is consumed.
//

import XCTest

final class CoreFlowsUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: - Flow 1 — Create a Take

    /// Tap Add (1) → editor opens DIRECTLY (dock redesign 2026-06-10 — the old
    /// "New Take"/"New Sequence" bloom is gone). Type body text, dismiss →
    /// the new Take appears in the Dailies list. Capture is genuinely two taps
    /// including the typing commit.
    func testFlow1_createTake_opensEditorInOneTap_andAppearsInList() {
        let app = launchAppForUITesting()

        let addButton = app.buttons["add-button"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 3), "Dock did not load")

        assertReachableInOneInteraction(
            "Flow 1: create Take",
            interaction: { addButton.tap() },
            expectedElement: app.textViews["take-edit-body"]
        )

        let body = app.textViews["take-edit-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 2), "Editor body field did not appear")
        body.tap()
        let phrase = "Pick up Brutalist proofs"
        body.typeText(phrase)

        // Edit-in-place Phase 2 (2026-06-17): a new Take is created + edited IN PLACE
        // on the timeline (no top-anchored overlay, no `editor-done`). Commit by
        // tapping a masked area near the top, clear of the focused card + keyboard.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        let newRow = takeRow(in: app, withLabelStarting: phrase)
        XCTAssertTrue(newRow.waitForExistence(timeout: 3), "Newly created Take is not visible in Dailies")
    }

    // MARK: - Flow 2 — Shape a Take (Focus row)

    /// Tap a Take's Iris (1) → Focus row opens → tap a mark (2) → tap the dim
    /// overlay to commit + close. The Take's row should now advertise the new
    /// Task state via its composed accessibility label.
    ///
    /// History: prior to the post-7.4 fix, `FocusRowView`'s dim-tap called
    /// `retractAndDismiss()` with the default `commit: false`, silently
    /// dropping every Focus row edit. The dim-tap is now the commit gesture
    /// (`commit: true`), wired through `onCommit → applyActivityTypes`.
    func testFlow2_shapeTake_focusRowEditsCommitToTheRow() {
        let app = launchAppForUITesting()

        // Dailies sorts newest-first, so the second upsert ("Call the framer back")
        // is the top row and the first Iris on screen.
        let seed = "Call the framer back"
        XCTAssertTrue(
            takeRow(in: app, withLabelStarting: seed).waitForExistence(timeout: 3),
            "Seeded Take row not visible"
        )

        let firstIris = app.descendants(matching: .any).matching(identifier: "take-iris").firstMatch
        XCTAssertTrue(firstIris.waitForExistence(timeout: 3), "No Iris found on Dailies")

        assertReachableInTwoInteractions(
            "Flow 2: open Focus row",
            firstInteraction: { firstIris.tap() },
            expectedElement: app.buttons["focus-row-mark-task"]
        )

        // Tap 2 (counted toward the two-tap rule): toggle Task on. The accessibility
        // value flips to "active" — fan-internal sanity check.
        let taskMark = app.buttons["focus-row-mark-task"]
        let before = taskMark.value as? String ?? ""
        taskMark.tap()
        XCTAssertNotEqual(taskMark.value as? String ?? "", before,
                          "Task mark accessibility value did not flip on tap")

        // Dismiss via the dim overlay — this is the commit gesture and does NOT
        // count toward the two-tap rule. The dim is a full-screen Color with an
        // onTapGesture; we synthesise a touch at a screen corner that's far from
        // any mark so the dim handles it (element-based `.tap()` is unreliable
        // for full-bleed gesture targets without a hosting Button).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.12)).tap()

        // After the commit + close, the Focus row should be gone and the row's
        // composed label should now mention Task. Wait for the mark to vanish
        // first so we know retractAndDismiss completed (it animates over ~0.4s
        // then fires onCommit on the main queue).
        XCTAssertTrue(
            app.buttons["focus-row-mark-task"].waitForNonExistence(timeout: 3),
            "Focus row did not close after dim tap"
        )

        let predicate = NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@ AND label CONTAINS %@",
            "take-row", seed, "Task"
        )
        let updatedRow = app.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertTrue(
            updatedRow.waitForExistence(timeout: 3),
            "Take row did not reflect Task state after Focus row commit"
        )
    }

    // MARK: - Flow 3 — Edit a Take

    /// Tap a Take's body text (1) → editor opens. Edit the text, dismiss (2) →
    /// updated text visible in Dailies.
    func testFlow3_editTake_isReachableInTwoTaps_andUpdatesList() {
        let app = launchAppForUITesting()

        let seedRow = takeRow(in: app, withLabelStarting: "Buy film for the weekend shoot")
        XCTAssertTrue(seedRow.waitForExistence(timeout: 3), "Seeded Take not visible")

        assertReachableInTwoInteractions(
            "Flow 3: edit Take",
            firstInteraction: { seedRow.tap() },
            expectedElement: app.textViews["take-edit-body"]
        )

        let body = app.textViews["take-edit-body"]
        // Replace existing text. Edit-in-place (2026-06-17): editing happens in the
        // timeline row, not a top-anchored overlay — there is no `editor-done`;
        // tapping a masked area commits. A long-press on the body would now raise the
        // inline edit menu (Discard/Delete), so drive the clear with deletes from the
        // caret (which lands at the document end on focus).
        body.tap()
        let seedLength = "Buy film for the weekend shoot".count
        for _ in 0..<seedLength { body.typeText(XCUIKeyboardKey.delete.rawValue) }
        let updated = "Buy black-and-white film"
        body.typeText(updated)

        // Commit by tapping a masked area near the top of the screen (clear of both
        // the focused card and the keyboard) — the "tap anywhere off the Take to
        // save" gesture.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        let updatedRow = takeRow(in: app, withLabelStarting: updated)
        XCTAssertTrue(updatedRow.waitForExistence(timeout: 3), "Updated Take text not visible in Dailies")
    }

    // MARK: - Flow 4 — Obie a Take

    /// Long-press a Take's Iris (1) → Take is designated as Obie. With no
    /// pre-existing Obie there's no confirmation alert (designateObie commits
    /// directly), so the row visibly moves to the pinned position and the Iris
    /// label includes "Obie: your pinned Take".
    func testFlow4_obieTake_longPressDesignatesAndPinsToTop() throws {
        let app = launchAppForUITesting()

        let secondTake = takeRow(in: app, withLabelStarting: "Call the framer back")
        XCTAssertTrue(secondTake.waitForExistence(timeout: 3))

        // Find the Iris belonging to the second seeded Take. otherElements
        // matching "take-iris" yields all Irises in document order; we long-press
        // the second.
        let irises = app.descendants(matching: .any).matching(identifier: "take-iris")
        XCTAssertGreaterThanOrEqual(irises.count, 2, "Expected at least two Irises on Dailies")
        let secondIris = irises.element(boundBy: 1)

        // Long-press counts as ONE interaction for the two-tap rule. 0.45s is the
        // gesture threshold in TakeRowView — go well above it so the test isn't
        // flaky if XCUITest's press is briefly preempted by hit-testing.
        secondIris.press(forDuration: 1.2)

        // Pinned Obie's row label should now contain the "Obie" sentence. We
        // poll by label predicate against the take-row identifier — the Iris
        // and the row both carry status, but the row's composed label is the
        // most reliable read.
        let obieRowPredicate = NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                           "take-row", "Obie")
        let obieRow = app.descendants(matching: .any).matching(obieRowPredicate).firstMatch
        if !obieRow.waitForExistence(timeout: 3) {
            // KNOWN RUNTIME LIMITATION (2026-06-10, iOS 26.3 simulator):
            // synthesized long presses at the leading-edge Iris position are
            // swallowed by the system before reaching the app — verified
            // empirically: a TAP through the very same UIKit recognizer opens
            // the Focus row (so touch delivery to the view is fine), an identical
            // UILongPressGestureRecognizer fires ~30pt to the right (the row's
            // context menu), and SwiftUI/Button/UIKit long-press variants all
            // fail only at this position. Real-finger behaviour is on the
            // pre-TestFlight on-device checklist; the designation logic itself
            // is unit-tested (DailiesViewModel/store setObie paths).
            throw XCTSkip("Synthesized leading-edge long-press not delivered on this simulator runtime; designation covered by unit tests + on-device QA.")
        }
    }

    // MARK: - Flow 5 — Search

    /// Tap Search (1): the search row comes up on the keyboard. Type a term (2):
    /// the timeline narrows live to the match. Then Cancel (search-cancel) returns
    /// the toolbar to RESTING (sequence-tab visible again).
    func testFlow5_search_isReachableInTwoTaps_andReturnsMatches() {
        let app = launchAppForUITesting()

        let searchTab = app.buttons["search-tab"]
        XCTAssertTrue(searchTab.waitForExistence(timeout: 3))

        assertReachableInTwoInteractions(
            "Flow 5: Search",
            firstInteraction: { searchTab.tap() },
            expectedElement: app.textFields["search-field"]
        )

        // Do NOT tap the field and type via the APP, not the element
        // (2026-06-10): the dock's search field auto-focuses on appear, and
        // both `field.tap()` and `field.typeText` first perform an AX
        // scroll-to-visible that deterministically fails on CI simulators
        // (kAXErrorCannotComplete — runs 27280916290 / 27282283829 /
        // 27283050148). `app.typeText` sends keys to the already-focused
        // responder and skips that step entirely.
        let field = app.textFields["search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        // Give the auto-focus + keyboard a beat to settle before typing.
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        app.typeText("framer")

        XCTAssertTrue(
            takeRow(in: app, withLabelStarting: "Call the framer back").waitForExistence(timeout: 2),
            "Live search did not narrow the timeline to the seeded match for 'framer'"
        )

        // Lower the keyboard with Return first (its job in this state): the query and
        // results stay, and the toolbar shows the query and Cancel.
        app.typeText("\n")
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
        XCTAssertTrue(app.buttons["search-resume"].waitForExistence(timeout: 3),
                      "With the keyboard lowered, the toolbar should hold the search row")

        // Cancel leaves search and clears the query: the resting toolbar returns.
        tapWhenReady(app.buttons["search-cancel"])
        XCTAssertTrue(
            app.buttons["sequence-tab"].waitForExistence(timeout: 3),
            "Cancelling search did not return the toolbar to its resting state"
        )
    }

    /// Sequence opens the filter chips ABOVE the toolbar, which stays (as drawn in the
    /// redesign); tapping Sequence again closes them.
    func testSequence_opensChipsAboveTheToolbar_andClosesOnASecondTap() {
        let app = launchAppForUITesting()
        tapWhenReady(app.buttons["sequence-tab"])
        XCTAssertTrue(app.buttons["filter-tasks"].waitForExistence(timeout: 3), "The filter chips did not open")
        for id in ["add-button", "angle-tab", "search-tab"] {
            XCTAssertTrue(app.buttons[id].exists, "\(id) should stay in the toolbar while the filters show")
        }
        XCTAssertLessThan(app.buttons["filter-tasks"].frame.maxY, app.buttons["sequence-tab"].frame.minY,
                          "The chips should sit above the toolbar")
        tapWhenReady(app.buttons["sequence-tab"])
        XCTAssertTrue(app.buttons["filter-tasks"].waitForNonExistence(timeout: 3),
                      "A second tap on Sequence should close the filter chips")
    }

    // MARK: - Flow 6 — Open Settings

    /// Swipe up on the dock (1) → Settings sheet appears (owner redesign
    /// 2026-06-11 — replaces the long-press on Dailies).
    /// Settings is reachable in a single interaction from Dailies.
    func testFlow6_openSettings_isReachableInOneSwipe() {
        let app = launchAppForUITesting()

        let dailiesTab = app.buttons["angle-tab"]
        XCTAssertTrue(dailiesTab.waitForExistence(timeout: 3))

        // The "Settings" title now scrolls with the list (owner 2026-06-22), so the
        // nav bar is gone — the `settings-sheet` identifier on the List is the
        // structural marker now. Copy-independent, so a title tweak doesn't churn
        // this test.
        let settingsSheet = app.descendants(matching: .any)
            .matching(identifier: "settings-sheet").firstMatch
        assertReachableInOneInteraction(
            "Flow 6: Settings",
            interaction: { dailiesTab.swipeUp() },
            expectedElement: settingsSheet
        )

        XCTAssertTrue(
            settingsSheet.exists,
            "Settings sheet appeared but is not present"
        )
    }

    // A swipe that starts on a toolbar button opens Settings and nothing else: the button
    // under the finger must not act as well, behind the sheet or after it closes.

    func testSwipeUpFromAdd_opensOnlySettings() {
        assertSwipeOpensOnlySettings(from: "add-button") { $0.textViews["take-edit-body"] }
    }

    func testSwipeUpFromStoryboard_opensOnlySettings() {
        assertSwipeOpensOnlySettings(from: "angle-tab") { $0.buttons["storyboard-close"] }
    }

    func testSwipeUpFromSequence_opensOnlySettings() {
        assertSwipeOpensOnlySettings(from: "sequence-tab") { $0.buttons["filter-tasks"] }
    }

    func testSwipeUpFromSearch_opensOnlySettings() {
        assertSwipeOpensOnlySettings(from: "search-tab") { $0.buttons["search-cancel"] }
    }

    private func assertSwipeOpensOnlySettings(from button: String,
                                              buttonResult: (XCUIApplication) -> XCUIElement,
                                              file: StaticString = #filePath, line: UInt = #line) {
        let app = launchAppForUITesting()
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch

        swipeUpWhenReady(app.buttons[button])
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Settings did not open", file: file, line: line)
        sheet.swipeDown(velocity: .fast)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Settings stayed open", file: file, line: line)

        XCTAssertFalse(buttonResult(app).waitForExistence(timeout: 2),
                       "The swipe also pressed \(button)", file: file, line: line)
    }
}
