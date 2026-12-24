//
//  TapLossProbeUITests.swift
//  THROWAWAY probe, never to be merged: is the first tap on "I already use Catchlight" lost,
//  and where does it go? Every launch prints one "PROBE" line. The tests only fail if the probe
//  itself cannot measure.
//

import XCTest

final class TapLossProbeUITests: XCTestCase {
    private enum Mode {
        /// The real test's shape: wait for the link, sleep, one element tap.
        case afterFound(delay: Double)
        /// Control: a tap at the link's position while the splash is certainly up.
        case splashUp
        /// A tap at the link's position as soon as the app says the fade has started.
        case midFade
    }

    private var trials: Int {
        Int(ProcessInfo.processInfo.environment["PROBE_TRIALS"] ?? "") ?? 20
    }

    override func setUp() { continueAfterFailure = true }

    func testControlSplashUpDaylight() { run(.splashUp, "daylight", count: max(3, trials / 2)) }
    func testControlSplashUpNight() { run(.splashUp, "night", count: max(3, trials / 2)) }
    func testMidFadeDaylight() { run(.midFade, "daylight", count: trials) }
    func testMidFadeNight() { run(.midFade, "night", count: trials) }
    func testDelay000Daylight() { run(.afterFound(delay: 0), "daylight", count: trials) }
    func testDelay000Night() { run(.afterFound(delay: 0), "night", count: trials) }
    func testDelay025Daylight() { run(.afterFound(delay: 0.25), "daylight", count: trials) }
    func testDelay025Night() { run(.afterFound(delay: 0.25), "night", count: trials) }
    func testDelay050Daylight() { run(.afterFound(delay: 0.5), "daylight", count: trials) }
    func testDelay050Night() { run(.afterFound(delay: 0.5), "night", count: trials) }
    func testDelay100Daylight() { run(.afterFound(delay: 1), "daylight", count: trials) }
    func testDelay100Night() { run(.afterFound(delay: 1), "night", count: trials) }
    func testDelay150Daylight() { run(.afterFound(delay: 1.5), "daylight", count: trials) }
    func testDelay150Night() { run(.afterFound(delay: 1.5), "night", count: trials) }
    func testDelay200Daylight() { run(.afterFound(delay: 2), "daylight", count: trials) }
    func testDelay200Night() { run(.afterFound(delay: 2), "night", count: trials) }

    private func run(_ mode: Mode, _ appearance: String, count: Int) {
        let name: String
        switch mode {
        case .afterFound(let delay): name = "delay-\(delay)"
        case .splashUp: name = "control-splash-up"
        case .midFade: name = "mid-fade"
        }
        // Where the link sits, for the taps made while it is hidden from accessibility.
        var point = CGPoint.zero
        if case .afterFound = mode {} else {
            let app = XCUIApplication()
            app.launchArguments = ["-appearanceMode", appearance]
            app.launch()
            let link = app.buttons["onboarding-restore-link"]
            XCTAssertTrue(link.waitForExistence(timeout: 20), "calibration: no link")
            Thread.sleep(forTimeInterval: 2)
            point = CGPoint(x: link.frame.midX, y: link.frame.midY)
            app.terminate()
        }
        var rows: [String] = []
        for trial in 1...count {
            let row = oneLaunch(mode, name, appearance, trial, point)
            print(row)
            rows.append(row)
        }
        let table = XCTAttachment(string: rows.joined(separator: "\n"))
        table.name = "probe-\(name)-\(appearance)"
        table.lifetime = .keepAlways
        add(table)
    }

    private func oneLaunch(_ mode: Mode, _ name: String, _ appearance: String,
                           _ trial: Int, _ point: CGPoint) -> String {
        let logPath = "/tmp/tapprobe-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: logPath) }
        let app = XCUIApplication()
        app.launchArguments = ["-appearanceMode", appearance]
        app.launchEnvironment = ["TAP_PROBE_LOG": logPath]
        app.launch()
        let link = app.buttons["onboarding-restore-link"]
        var hittable = "-"
        var found = 0.0
        func coordinate() -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
        }
        switch mode {
        case .splashUp:
            coordinate().tap()
        case .midFade:
            // Resolve the coordinate before the fade, so the tap costs as little as it can.
            let target = coordinate()
            let end = Date().addingTimeInterval(15)
            while !events(logPath).contains(where: { $0.name == "fade-start" }), Date() < end {
                Thread.sleep(forTimeInterval: 0.01)
            }
            target.tap()
        case .afterFound(let delay):
            let end = Date().addingTimeInterval(20)
            while !link.exists, Date() < end {}
            found = Date().timeIntervalSince1970
            XCTAssertTrue(link.exists, "onboarding did not appear")
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            // Asking costs time, so only every other launch asks: the rest tap as the real test does.
            if trial % 2 == 0 { hittable = link.isHittable ? "yes" : "no" }
            link.tap()
        }
        let first = app.descendants(matching: .any).matching(identifier: "restore-word-1").firstMatch
        let opened = first.waitForExistence(timeout: 8)
        let firstTap = events(logPath)
        var second = "-"
        if !opened {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "lost-\(name)-\(appearance)-\(trial)"
            shot.lifetime = .keepAlways
            add(shot)
            if link.waitForExistence(timeout: 5) { link.tap() }
            second = first.waitForExistence(timeout: 8) ? "opened" : "failed"
        }
        XCTAssertTrue(firstTap.contains { $0.name == "watching" }, "no app log: the probe cannot measure")

        let fade = firstTap.first { $0.name == "fade-start" }?.time
        let gone = firstTap.first { $0.name == "splash-gone" }?.time
        let touch = firstTap.first { $0.name == "touch-began" }
        let action = firstTap.first { $0.name == "action" }
        func ms(_ a: Double?, _ b: Double?) -> String {
            guard let a, let b, b > 0 else { return "-" }
            return String(Int((a - b) * 1000))
        }
        let row = [
            "PROBE", name, appearance, "\(trial)",
            "opened=\(opened ? "yes" : "NO")",
            "action=\(action == nil ? "NO" : "yes")",
            "touch=\(touch == nil ? "NO" : "yes")",
            "splashUpAtTouch=\(touch.map { $0.splash ? "yes" : "no" } ?? "-")",
            "touchMsAfterFadeStart=\(ms(touch?.time, fade))",
            "touchMsAfterFound=\(ms(touch?.time, found))",
            "foundMsAfterFadeStart=\(found > 0 ? ms(found, fade) : "-")",
            "splashGoneMsAfterFadeStart=\(ms(gone, fade))",
            "hittable=\(hittable)",
            "secondTap=\(second)",
        ].joined(separator: " ")
        app.terminate()
        return row
    }

    private struct Event { let name: String; let time: Double; let splash: Bool }

    private func events(_ path: String) -> [Event] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 4, let time = Double(f[1]) else { return nil }
            return Event(name: String(f[0]), time: time, splash: f[2] == "1")
        }
    }
}
