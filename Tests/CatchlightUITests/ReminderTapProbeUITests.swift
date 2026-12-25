//
//  ReminderTapProbeUITests.swift
//  CatchlightUITests
//
//  Throwaway probe, never merged: the first steps of NotificationsOffNoteUITests (fresh launch,
//  Add, then Remind on the keyboard bar), with the same helpers. Records, it does not assert:
//  a lost tap is a PROBE line, a screenshot and one second tap.
//

import XCTest

final class ReminderTapProbeUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    /// A clear window covers the app after Add, so the Remind tap MUST be recorded lost.
    func testControl_coveredTapIsRecordedLost() {
        var lost = 0
        for launch in 1...5 {
            if run(batch: "control", launch: launch, covered: true) == .lost { lost += 1 }
        }
        print("PROBE control lost=\(lost) of 5")
        XCTAssertEqual(lost, 5, "control: the logging did not record every covered tap as lost")
    }

    func testBatchA() { batch("A") }
    func testBatchB() { batch("B") }
    func testBatchC() { batch("C") }

    /// Three launches, to check the logging before a long run.
    func testSmoke() { batch("smoke", launches: 3) }

    private enum Outcome { case opened, lost, setupFailed }

    private func batch(_ name: String, launches: Int = 50) {
        var counts: [Outcome: Int] = [:]
        for launch in 1...launches {
            counts[run(batch: name, launch: launch, covered: false), default: 0] += 1
        }
        print("PROBE total batch=\(name) opened=\(counts[.opened, default: 0]) "
              + "lost=\(counts[.lost, default: 0]) setupFailed=\(counts[.setupFailed, default: 0])")
    }

    private func run(batch: String, launch: Int, covered: Bool) -> Outcome {
        let tag = "batch=\(batch) launch=\(launch) ios=\(UIDevice.current.systemVersion)"
        let log = NSTemporaryDirectory() + "tapprobe-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: log) }

        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-notifications-off"]
        if covered { app.launchArguments.append("--tapprobe-cover") }
        app.launchEnvironment["TAPPROBE_LOG"] = log
        app.launch()

        let button = app.buttons["reminder-button"]
        if covered {
            // Not `tapUntil`: it may tap Add twice, and the cover goes up after the first tap.
            tapWhenReady(app.buttons["add-button"])
        } else {
            tapUntil(app.buttons["add-button"], appears: app.textViews["take-edit-body"])
        }
        let before = lines(of: log).count
        if covered {
            guard button.waitForExistence(timeout: 5) else {
                print("PROBE \(tag) result=setup-failed step=no-reminder-button")
                lines(of: log).forEach { print("PROBE \(tag) app \($0)") }
                attach("\(tag) no reminder button")
                return .setupFailed
            }
            // A covered button is not hittable, so the control taps its centre.
            Thread.sleep(forTimeInterval: 1.5)
            let frame = button.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        } else {
            // One wait only, as in the real test: a second wait here made every tap of the first
            // run about a second later than the tap that was lost.
            tapWhenReady(button)
        }
        let opened = anyElement(in: app, id: "reminder-alarm-toggle").waitForExistence(timeout: 5)

        let all = lines(of: log)
        let after = Array(all.dropFirst(before))
        let began = after.firstIndex { $0.contains("touch phase=began before") }
        let ended = after.firstIndex { $0.contains("touch phase=ended before") }
        let refreshes: Int
        if let began, let ended, began < ended {
            refreshes = after[began...ended].filter { $0.contains("bar refresh") }.count
        } else {
            refreshes = 0
        }
        let touch = began.map { after[$0] }
        print("PROBE \(tag) result=\(opened ? "opened" : "LOST") touchReachedApp=\(began != nil) "
              + "touchEnded=\(ended != nil) cancelled=\(after.contains { $0.contains("phase=cancelled") }) "
              + "refreshesDuringTouch=\(refreshes) "
              + "actionRan=\(after.contains { $0.contains("present reminder editor") }) "
              + "window=\(field("window", in: touch)) point=\(field("point", in: touch))")
        // The first launch of each batch in full, to show what a good tap looks like.
        if launch == 1 || !opened { all.forEach { print("PROBE \(tag) app \($0)") } }
        if opened { return .opened }

        attach("\(tag) lost tap")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        print("PROBE \(tag) lost appAlerts=\(app.alerts.count) systemAlerts=\(springboard.alerts.count) "
              + "buttonExists=\(button.exists) hittable=\(button.exists && button.isHittable) "
              + "buttonFrame=\(button.exists ? "\(button.frame)" : "-") "
              + "keyboardFrame=\(app.keyboards.firstMatch.exists ? "\(app.keyboards.firstMatch.frame)" : "-")")
        if !covered, button.exists {
            let mark = lines(of: log).count
            button.tap()
            let second = anyElement(in: app, id: "reminder-alarm-toggle").waitForExistence(timeout: 5)
            print("PROBE \(tag) secondTap opened=\(second)")
            lines(of: log).dropFirst(mark).forEach { print("PROBE \(tag) app2 \($0)") }
        }
        return .lost
    }

    private func lines(of path: String) -> [String] {
        ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private func field(_ name: String, in line: String?) -> String {
        guard let line, let start = line.range(of: " \(name)=") else { return "-" }
        return String(line[start.upperBound...].prefix { $0 != " " })
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
