//
//  TileTapProbeUITests.swift
//  CatchlightUITests
//
//  Throwaway probe, never merged: taps the word tiles on onboarding's Confirm step at the largest
//  text size, with the helpers the real walk uses. Records, it does not assert: a lost tap is a
//  PROBE line, a screenshot and one second tap. Only the control asserts.
//

import XCTest

final class TileTapProbeUITests: XCTestCase {

    private var log = ""
    private var taps = 0
    private var lost = 0

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        log = NSTemporaryDirectory() + "tapprobe-\(UUID().uuidString).log"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: log)
        super.tearDown()
    }

    /// A clear window covers the app after the first tile, so the second tap MUST be recorded lost.
    func testA_control_coveredTapIsRecordedLost() {
        var recorded = 0
        for launch in 1...3 {
            let (app, words) = reachConfirm(covered: true)
            let first = app.buttons[words[0]], second = app.buttons[words[1]]
            scrollUntilHittable(second, in: app, above: dockTop(app))
            scrollUntilHittable(first, in: app, above: dockTop(app))
            let frame = second.frame
            first.tap()
            _ = waitForLine("cover laid", from: 0, timeout: 3)
            let mark = lines().count
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            let ran = waitForLine("tile-action", from: mark, timeout: 1.5)
            let after = Array(lines().dropFirst(mark))
            let reached = after.contains { $0.contains("touch phase=began") }
            print("PROBE control launch=\(launch) actionRan=\(ran) touchReachedApp=\(reached)")
            after.forEach { print("PROBE control app \($0)") }
            if !ran && reached { recorded += 1 }
        }
        XCTAssertEqual(recorded, 3, "control: a covered tap was not recorded as lost")
    }

    /// The failing walk's own order: Confirm from a fresh shuffle, scroll, first word, second word.
    func testB_asTheWalkDoes() {
        let end = Date().addingTimeInterval(minutes("TAPPROBE_WALK_MINUTES", 1) * 60)
        var cycle = 0
        while Date() < end {
            let (app, words) = reachConfirm()
            for _ in 0..<15 where Date() < end {
                cycle += 1
                clearLog()
                let positions = promptPositions(app)
                guard positions.count == 3 else { print("PROBE walk setup-failed no prompt"); break }
                tapTile(words[positions[0] - 1], in: app, tag: "walk cycle=\(cycle) tap=1")
                tapTile(words[positions[1] - 1], in: app, tag: "walk cycle=\(cycle) tap=2")
                let written = app.buttons["I've written them down"]
                tapUntil(app.buttons["Show my words once more"], appears: written)
                Thread.sleep(forTimeInterval: 0.6)
                tapUntil(written, appears: prompt(app))
                Thread.sleep(forTimeInterval: 0.6)
            }
        }
        print("PROBE total mode=walk ios=\(UIDevice.current.systemVersion) taps=\(taps) lost=\(lost)")
    }

    /// Three tiles in a wrong order, which the step clears by itself after 0.6 s, over and over.
    func testC_rapid() {
        let end = Date().addingTimeInterval(minutes("TAPPROBE_RAPID_MINUTES", 1) * 60)
        var cycle = 0
        while Date() < end {
            let (app, words) = reachConfirm()
            let positions = promptPositions(app)
            guard positions.count == 3 else { print("PROBE rapid setup-failed no prompt"); continue }
            let expected = positions.map { words[$0 - 1] }
            scrollUntilHittable(app.buttons[words.randomElement()!], in: app, above: dockTop(app))
            let limit = dockTop(app)
            let onScreen = words.filter {
                app.buttons[$0].isHittable && app.buttons[$0].frame.maxY <= limit
            }.shuffled()
            var picked = Array((onScreen + words.filter { !onScreen.contains($0) }).prefix(3))
            if picked == expected { picked.reverse() }
            for _ in 0..<40 where Date() < end {
                cycle += 1
                clearLog()
                for (number, word) in picked.enumerated() {
                    tapTile(word, in: app, tag: "rapid cycle=\(cycle) tap=\(number + 1)")
                }
                if !waitForLine("reset", from: 0, timeout: 4) {
                    print("PROBE rapid cycle=\(cycle) no-reset")
                    lines().forEach { print("PROBE rapid app \($0)") }
                    break
                }
            }
        }
        print("PROBE total mode=rapid ios=\(UIDevice.current.systemVersion) taps=\(taps) lost=\(lost)")
    }

    // MARK: - One tap

    /// The walk's own two lines (scroll until ready, tap), then a look at what the app recorded.
    private func tapTile(_ word: String, in app: XCUIApplication, tag: String) {
        let tile = app.buttons[word]
        scrollUntilHittable(tile, in: app, above: app.buttons["Show my words once more"].frame.minY)
        let mark = lines().count
        tile.tap()
        taps += 1
        if waitForLine("tile-action placed=true", from: mark, timeout: 2) {
            if taps <= 3 { lines().dropFirst(mark).forEach { print("PROBE \(tag) good \($0)") } }
            return
        }
        lost += 1
        let after = Array(lines().dropFirst(mark))
        print("PROBE \(tag) LOST touchReachedApp=\(after.contains { $0.contains("phase=began before") }) "
              + "touchEnded=\(after.contains { $0.contains("phase=ended before") }) "
              + "cancelled=\(after.contains { $0.contains("phase=cancelled") }) "
              + "actionRan=\(after.contains { $0.contains("tile-action") }) "
              + "enabled=\(tile.isEnabled) hittable=\(tile.isHittable) frame=\(tile.frame) "
              + "dockTop=\(dockTop(app)) screen=\(app.frame)")
        lines().forEach { print("PROBE \(tag) app \($0)") }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(tag) lost"
        shot.lifetime = .keepAlways
        add(shot)
        let second = lines().count
        tile.tap()
        print("PROBE \(tag) secondTap placed=\(waitForLine("tile-action placed=true", from: second, timeout: 2))")
        lines().dropFirst(second).forEach { print("PROBE \(tag) app2 \($0)") }
    }

    // MARK: - Getting there

    /// The walk's own steps as far as Confirm. Returns the twelve words in order.
    private func reachConfirm(covered: Bool = false) -> (XCUIApplication, [String]) {
        clearLog()
        let app = XCUIApplication()
        app.launchArguments = ["-appearanceMode", "night", "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityXXXL"]
        if covered { app.launchArguments.append("--tapprobe-cover") }
        app.launchEnvironment["TAPPROBE_LOG"] = log
        app.launch()
        let settle = { Thread.sleep(forTimeInterval: 0.6) }

        let restoreLink = app.buttons["onboarding-restore-link"]
        XCTAssertTrue(restoreLink.waitForExistence(timeout: 12), "onboarding did not appear")
        settle()
        let back = app.buttons["Back"]
        tapUntil(restoreLink, appears: back)
        settle()
        let create = app.buttons["Create my Privacy phrase"]
        tapUntil(back, appears: create)
        settle()
        let local = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Local'")).firstMatch
        tapUntil(create, appears: local)
        settle()
        let risk = app.buttons["I know the risk"]
        tapUntil(local, appears: risk)
        settle()
        let written = app.buttons["I've written them down"]
        tapUntil(risk, appears: written)
        settle()
        var words = [String]()
        for position in 1...12 {
            let word = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", "Word \(position): ")).firstMatch
            words.append(word.label.replacingOccurrences(of: "Word \(position): ", with: ""))
        }
        tapUntil(written, appears: prompt(app))
        settle()
        return (app, words)
    }

    private func prompt(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Tap words'")).firstMatch
    }

    private func promptPositions(_ app: XCUIApplication) -> [Int] {
        prompt(app).label.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
    }

    private func dockTop(_ app: XCUIApplication) -> CGFloat {
        app.buttons["Show my words once more"].frame.minY
    }

    // MARK: - The app's log

    private func lines() -> [String] {
        ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func clearLog() {
        FileManager.default.createFile(atPath: log, contents: Data())
    }

    private func waitForLine(_ text: String, from mark: Int, timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if lines().dropFirst(mark).contains(where: { $0.contains(text) }) { return true }
            Thread.sleep(forTimeInterval: 0.02)
        } while Date() < end
        return false
    }

    private func minutes(_ name: String, _ standard: Double) -> Double {
        ProcessInfo.processInfo.environment[name].flatMap(Double.init) ?? standard
    }
}
