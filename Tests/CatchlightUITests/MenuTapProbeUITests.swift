//
//  MenuTapProbeUITests.swift
//  CatchlightUITests
//
//  Throwaway probe, never merged: fresh launch, open Settings, open the Scene menu, tap
//  Jade once, the same steps as SceneUITests.testManySwitches. Records, it does not
//  assert: a lost tap is a PROBE line, a screenshot and one second tap.
//

import XCTest

final class MenuTapProbeUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    /// A clear window covers the app after the menu opens, so the tap MUST be recorded lost.
    func testControl_coveredTapIsRecordedLost() {
        var lost = 0
        for launch in 1...10 {
            if run(batch: "control", launch: launch, covered: true) == .lost { lost += 1 }
        }
        print("PROBE control lost=\(lost) of 10")
        XCTAssertEqual(lost, 10, "control: the logging did not record every covered tap as lost")
    }

    func testBatchA() { batch("A") }
    func testBatchB() { batch("B") }
    func testBatchC() { batch("C") }

    private enum Outcome { case closed, lost, setupFailed }

    private func batch(_ name: String) {
        var counts: [Outcome: Int] = [:]
        for launch in 1...50 {
            counts[run(batch: name, launch: launch, covered: false), default: 0] += 1
        }
        print("PROBE total batch=\(name) closed=\(counts[.closed, default: 0]) "
              + "lost=\(counts[.lost, default: 0]) setupFailed=\(counts[.setupFailed, default: 0])")
    }

    private func run(batch: String, launch: Int, covered: Bool) -> Outcome {
        let tag = "batch=\(batch) launch=\(launch) ios=\(UIDevice.current.systemVersion)"
        let log = NSTemporaryDirectory() + "menuprobe-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: log) }

        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "night"]
        if covered { app.launchArguments.append("--menuprobe-cover") }
        app.launchEnvironment["MENUPROBE_LOG"] = log
        app.launch()

        let tab = app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch
        swipeUpWhenReady(tab)
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Scene")).firstMatch
        guard sheet.waitForExistence(timeout: 3), picker.waitForExistence(timeout: 5),
              waitUntilHittable(picker) else {
            print("PROBE \(tag) result=setup-failed step=settings")
            return .setupFailed
        }
        picker.tap()
        let item = app.buttons["Jade"]
        let ready: Bool
        if covered {
            // A covered item is not hittable, so the control taps its centre once it exists.
            ready = item.waitForExistence(timeout: slowRunnerTimeout)
            Thread.sleep(forTimeInterval: 1.5)
        } else {
            ready = waitUntilHittable(item)
        }
        guard ready else {
            print("PROBE \(tag) result=setup-failed step=menu-did-not-open")
            lines(of: log).forEach { print("PROBE \(tag) app \($0)") }
            attach("\(tag) menu did not open")
            return .setupFailed
        }

        let before = lines(of: log).count
        if covered {
            let frame = item.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        } else {
            item.tap()
        }
        let closed = item.waitForNonExistence(timeout: slowRunnerTimeout)

        let all = lines(of: log)
        let after = Array(all.dropFirst(before))
        let began = after.first { $0.contains("touch phase=began before") }
        let selected = after.contains { $0.contains("select Jade") }
        let summary = "touchReachedApp=\(began != nil) selected=\(selected) closed=\(closed) "
            + "pickerValue=\(picker.value as? String ?? "?") "
            + "window=\(field("window", in: began)) point=\(field("point", in: began)) "
            + "cell=\(field("cell", in: began))"
        print("PROBE \(tag) result=\(closed ? "closed" : "LOST") \(summary)")
        // The first launch of each batch in full, to show what a good tap looks like.
        if launch == 1 || !closed || !selected {
            all.forEach { print("PROBE \(tag) app \($0)") }
        }
        if closed { return .closed }

        attach("\(tag) lost tap")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        print("PROBE \(tag) lost appAlerts=\(app.alerts.count) systemAlerts=\(springboard.alerts.count) "
              + "itemExists=\(item.exists) itemHittable=\(item.exists && item.isHittable) "
              + "itemFrame=\(item.exists ? "\(item.frame)" : "-")")
        if item.exists {
            let mark = all.count
            item.tap()
            let secondClosed = item.waitForNonExistence(timeout: 5)
            let second = Array(lines(of: log).dropFirst(mark))
            print("PROBE \(tag) secondTap closed=\(secondClosed) "
                  + "touchReachedApp=\(second.contains { $0.contains("touch phase=began") }) "
                  + "selected=\(second.contains { $0.contains("select Jade") })")
            second.forEach { print("PROBE \(tag) app2 \($0)") }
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
