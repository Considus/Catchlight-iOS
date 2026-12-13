//
//  OnboardingScrollUITests.swift
//  CatchlightUITests
//
//  At the largest accessibility text size an onboarding step is taller than the screen. Its
//  content scrolls under the pinned buttons, so the last of it can always be brought fully into
//  view above them. Measured on "A few things worth knowing": unscrolled, its last point sits
//  below the screen, and scrolling brings it clear of Next.
//

import XCTest

private let largest = "UICTContentSizeCategoryAccessibilityXXXL"

/// Three of the cases here only look, and scroll, at the largest text size: the last point of each
/// page, the heading and the logo, and every tile against the dock. They share one walk. Each
/// check is recorded against its own case, and the case reports what its checks found, so a
/// broken value still fails the case that owns it. The wrong-guess case taps words, so it keeps
/// a walk of its own.
private enum ScrollWalk {
    enum Case { case lastPoint, heading, everyTile }

    struct Outcome {
        var failures = [Case: [String]]()
        var checked = [Case: [OnboardingStep]]()
        var visited = [OnboardingStep]()
        mutating func expect(_ owner: Case, _ holds: Bool, _ message: @autoclosure () -> String) {
            if !holds { failures[owner, default: []].append(message()) }
        }
    }

    private static var cached: Outcome?

    static func outcome(file: StaticString = #filePath, line: UInt = #line) -> Outcome {
        if let cached { return cached }
        var out = Outcome()
        walkOnboarding(contentSize: largest, file: file, line: line) { step, app in
            out.visited.append(step)
            // The heading and logo case reads the top of the page, so it goes before the
            // scrolling of the other two moves the page.
            checkHeading(step, app, &out)
            checkLastPoint(step, app, &out)
            checkEveryTile(step, app, &out)
        }
        // A walk that stopped early is not kept: the next case walks again and reports for itself.
        if out.visited.count == OnboardingStep.allCases.count { cached = out }
        return out
    }

    static func mark(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Catchlight'")).firstMatch
    }

    private static func checkHeading(_ step: OnboardingStep, _ app: XCUIApplication, _ out: inout Outcome) {
        out.expect(.heading, !mark(in: app).exists, "\(step): the logo and wordmark are still there")
        guard step == .basics else { return }
        let heading = app.staticTexts["A few things worth knowing"]
        out.expect(.heading, heading.exists, "the heading is missing")
        out.expect(.heading, heading.frame.height > 150, "the heading did not scale: \(heading.frame.height)pt high")
        out.checked[.heading, default: []].append(step)
    }

    private static func checkLastPoint(_ step: OnboardingStep, _ app: XCUIApplication, _ out: inout Outcome) {
        let lastSentence: [OnboardingStep: (text: String, button: String)] = [
            .basics: ("Tap the square in the corner of any Take to make it a task, set a reminder, or make it important.", "Next"),
            .basicsMore: ("Simply swipe up from the toolbar.", "Got it"),
        ]
        guard let last = lastSentence[step] else { return }
        let body = app.staticTexts[last.text]
        let button = app.buttons[last.button]
        out.expect(.lastPoint, body.exists && button.exists, "\(step): the last point or its button is missing")
        for _ in 0..<8 where body.frame.maxY > button.frame.minY { app.swipeUp() }
        let screen = app.frame
        out.expect(.lastPoint, body.frame.minY >= screen.minY, "\(step): the last point starts above the screen")
        out.expect(.lastPoint, body.frame.maxY <= button.frame.minY + 0.5,
                   "\(step): the last point is \(body.frame.maxY) down, behind the button at \(button.frame.minY)")
        out.checked[.lastPoint, default: []].append(step)
    }

    /// At the largest size the content scrolls under the pinned dock buttons. Scrolled to the end,
    /// every tile must lie fully above the dock, and each must be tappable by scrolling alone.
    private static func checkEveryTile(_ step: OnboardingStep, _ app: XCUIApplication, _ out: inout Outcome) {
        let dockLabel: String
        let tiles: () -> [XCUIElement]
        switch step {
        case .reveal:
            dockLabel = "I've written them down"
            tiles = { app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Word ' AND label CONTAINS ': '")).allElementsBoundByIndex }
        case .confirm:
            dockLabel = "Show my words once more"
            tiles = { app.buttons.allElementsBoundByIndex.filter {
                $0.label != dockLabel && !$0.label.isEmpty && !$0.label.hasPrefix("Word ") && $0.label != "Back" } }
        default: return
        }
        let dock = app.buttons[dockLabel]
        out.expect(.everyTile, dock.exists, "\(step): no dock button \(dockLabel)")
        for _ in 0..<14 { app.swipeUp() }
        let all = tiles().filter { $0.exists }
        out.expect(.everyTile, all.count >= 3, "\(step): found \(all.count) tiles")
        for tile in all {
            out.expect(.everyTile, tile.frame.maxY <= dock.frame.minY + 0.5,
                       "\(step): tile '\(tile.label)' ends at \(tile.frame.maxY), behind the dock at \(dock.frame.minY)")
        }
        for tile in all {
            out.expect(.everyTile, scrollToHittable(tile, in: app),
                       "\(step): tile '\(tile.label)' can't be scrolled into a tappable place: \(tile.frame)")
        }
        out.checked[.everyTile, default: []].append(step)
    }
}

final class OnboardingScrollUITests: XCTestCase {

    private func report(_ owner: ScrollWalk.Case, _ outcome: ScrollWalk.Outcome) {
        for message in outcome.failures[owner] ?? [] { XCTFail(message) }
    }

    func testWorthKnowing_atTheLargestSize_scrollsTheLastPointFullyAboveTheButton() {
        continueAfterFailure = true
        let outcome = ScrollWalk.outcome()
        report(.lastPoint, outcome)
        XCTAssertEqual(outcome.checked[.lastPoint]?.count ?? 0, 2, "both pages should have been checked")
    }

    /// The step heading grows with the text size, and the logo and wordmark give their room to the
    /// content. Measured by the heading's height on a page whose heading is two lines at the
    /// default size (about 61pt): a heading that scales is several times that at the largest size.
    func testAtTheLargestSize_theHeadingScales_andTheLogoAndWordmarkAreGone() {
        continueAfterFailure = true
        let defaults = XCUIApplication()
        defaults.launchArguments = ["-appearanceMode", "night"]
        defaults.launch()
        XCTAssertTrue(ScrollWalk.mark(in: defaults).waitForExistence(timeout: 12), "the mark is missing at the default size")
        defaults.terminate()

        let outcome = ScrollWalk.outcome()
        report(.heading, outcome)
        XCTAssertEqual(outcome.checked[.heading]?.count ?? 0, 1)
    }

    /// A wrong guess on Confirm shows its message between the top of the screen and the heading:
    /// below the status bar, above "Confirm three words", and inside the screen. At the largest
    /// size the message is several lines of large text, so it needs more room than the gap
    /// above the heading gives it.
    func testAtTheLargestSize_theWrongGuessMessage_sitsBelowTheStatusBarAndAboveTheHeading() {
        continueAfterFailure = true
        var checked = 0
        walkOnboarding(contentSize: largest) { step, app in
            guard step == .confirm else { return }
            for _ in 0..<3 {
                let tile = app.buttons.allElementsBoundByIndex.first {
                    $0.exists && $0.isEnabled && $0.label != "Show my words once more" && !$0.label.isEmpty && !$0.label.hasPrefix("Word ")
                }
                guard let tile else { XCTFail("no bank tile to tap"); return }
                scrollUntilHittable(tile, in: app)
                tile.tap()
            }
            let message = app.staticTexts["Those aren't quite right. Try again."]
            XCTAssertTrue(message.waitForExistence(timeout: 6), "no wrong-guess message; on screen: " + app.descendants(matching: .any).allElementsBoundByIndex.filter { $0.exists }.map { "\($0.elementType.rawValue):\($0.label)" }.joined(separator: " | "))
            for _ in 0..<8 { app.swipeDown() }
            let heading = app.staticTexts["Confirm three words"]
            // The status bar and Dynamic Island take the top 62pt on iPhone 17.
            let top: CGFloat = 62
            XCTAssertGreaterThanOrEqual(message.frame.minY, top, "the message is under the status bar: \(message.frame)")
            XCTAssertLessThanOrEqual(message.frame.maxY, heading.frame.minY + 0.5,
                                     "the message overlaps the heading: \(message.frame) against \(heading.frame)")
            XCTAssertLessThanOrEqual(message.frame.maxX, app.frame.maxX + 0.5, "the message is clipped on the right")
            XCTAssertGreaterThanOrEqual(message.frame.minX, app.frame.minX - 0.5, "the message is clipped on the left")
            checked += 1
        }
        XCTAssertEqual(checked, 1)
    }

    func testAtTheLargestSize_everyTile_scrollsClearOfTheDock() {
        continueAfterFailure = true
        let outcome = ScrollWalk.outcome()
        report(.everyTile, outcome)
        XCTAssertEqual(outcome.checked[.everyTile] ?? [], [.reveal, .confirm])
    }
}
