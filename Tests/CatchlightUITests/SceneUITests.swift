//
//  SceneUITests.swift
//  CatchlightUITests
//
//  Choosing a Scene in Settings applies it the moment it is chosen: the open Settings
//  sheet repaints in the new Scene's ground and stays open. Measured on screen, by the
//  colour of a pixel in the sheet's margin, in both directions, so a stale or a cached
//  colour cannot pass.
//

import XCTest

final class SceneUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testChoosingAScene_repaintsTheOpenSettingsSheet_andKeepsItOpen() {
        let app = XCUIApplication()
        // Dark, from the argument domain, so the expected grounds are the Dark ones.
        app.launchArguments = ["--uitesting", "-appearanceMode", "night"]
        app.launch()

        swipeUpWhenReady(app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch)
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Settings did not open")

        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Scene")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "No Scene row in Settings")

        choose("Jade", from: picker, in: app)
        XCTAssertTrue(sheet.exists, "Settings closed when the Scene changed")
        XCTAssertEqual(picker.value as? String, "Jade")
        assertMarginIs(0x0C1511, "Jade Dark ground", in: app, sheet: sheet)

        choose("Cobalt", from: picker, in: app)
        XCTAssertTrue(sheet.exists, "Settings closed when the Scene changed")
        XCTAssertEqual(picker.value as? String, "Cobalt")
        assertMarginIs(0x0B0E2A, "Cobalt Dark ground", in: app, sheet: sheet)
    }

    /// Ten switches in one launch, cycling every Scene twice, with no pause beyond the
    /// colour check: each must repaint the open sheet. Every miss is listed, not only the first.
    /// Ten, not thirty: the first cycle shows each Scene repaints and the second shows a repeat
    /// switch does too, and the last twenty switches took 80 s of every CI run to say the same.
    func testManySwitches_eachRepaintsTheOpenSheet() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "night"]
        app.launch()

        swipeUpWhenReady(app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch)
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Settings did not open")
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Scene")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "No Scene row in Settings")

        let grounds: [(String, UInt32)] = [("Jade", 0x0C1511), ("Cobalt", 0x0B0E2A), ("Onyx", 0x05070A),
                                           ("Graphite", 0x111214), ("Tanzanite", 0x101028)]
        var misses: [String] = []
        for i in 0..<10 {
            let (name, ground) = grounds[i % grounds.count]
            choose(name, from: picker, in: app)
            if let miss = marginMismatch(ground, sheet: sheet) {
                misses.append("switch \(i + 1) to \(name): \(miss)")
            }
        }
        choose("Cobalt", from: picker, in: app)
        XCTAssertTrue(misses.isEmpty, "\(misses.count) of 10 switches left the sheet stale:\n" + misses.joined(separator: "\n"))
    }

    /// The editor's keyboard toolbar draws the chosen Scene, including after a switch made
    /// while a toolbar built for an earlier Scene already exists.
    func testEditorToolbar_drawsTheSceneChosenBeforeOpening() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "night"]
        app.launch()

        chooseFromClosedSettings("Jade", in: app)
        assertToolbarGround(0x0C1511, "Jade Dark ground", in: app)
        tapSaveCatcher(in: app, above: app.textViews["take-edit-body"])
        XCTAssertTrue(anyElement(in: app, id: "reminder-button").waitForNonExistence(timeout: 5), "editor stayed open")

        chooseFromClosedSettings("Onyx", in: app)
        assertToolbarGround(0x05070A, "Onyx Dark ground", in: app)
    }

    // MARK: - The phone's Light and Dark switch

    func testSystemMode_openSettingsFollowsThePhoneFromLightToDark() {
        let (app, sheet) = openSettings(mode: "system", phone: .light)
        assertMarginIs(0xF4F5FA, "Cobalt Light ground", in: app, sheet: sheet)

        XCUIDevice.shared.appearance = .dark
        assertMarginIs(0x0B0E2A, "Cobalt Dark ground after the phone went Dark", in: app, sheet: sheet)
    }

    func testSystemMode_openSettingsFollowsThePhoneFromDarkToLight() {
        let (app, sheet) = openSettings(mode: "system", phone: .dark)
        assertMarginIs(0x0B0E2A, "Cobalt Dark ground", in: app, sheet: sheet)

        XCUIDevice.shared.appearance = .light
        assertMarginIs(0xF4F5FA, "Cobalt Light ground after the phone went Light", in: app, sheet: sheet)
    }

    func testDarkMode_openSettingsStaysDarkWhenThePhoneGoesLight() {
        let (app, sheet) = openSettings(mode: "night", phone: .dark)
        XCUIDevice.shared.appearance = .light
        // The check below passes on its first look, so give the switch time to land first.
        Thread.sleep(forTimeInterval: 1)
        assertMarginIs(0x0B0E2A, "Cobalt Dark ground", in: app, sheet: sheet)
    }

}

/// Diagnostic only, never merged: in a class every pull request runs.
extension CoreFlowsUITests {
    @MainActor
    func testProbe_background() {
        XCUIDevice.shared.appearance = .light
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "system"]
        app.launch()
        let tab = app.buttons["angle-tab"]
        let sheet = app.descendants(matching: .any)["settings-sheet"]
        func sample(_ step: String) {
            Thread.sleep(forTimeInterval: 4)
            let shot = XCUIScreen.main.screenshot()
            let image = shot.image
            let drawn = [0.3, 0.6, 0.9].map { fraction -> String in
                "\(SceneUITests().pixel(at: CGPoint(x: 4, y: image.size.height * fraction), of: image))"
            }.joined(separator: " ")
            print("PROBE \(step): sheet=\(sheet.exists) \(drawn)")
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = step
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func away(_ appearance: XCUIDevice.Appearance, _ step: String) {
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 2)
            XCUIDevice.shared.appearance = appearance
            Thread.sleep(forTimeInterval: 2)
            app.activate()
            sample(step)
        }
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        sample("1 light at launch")
        away(.dark, "2 no sheet, back after going dark")
        away(.light, "3 no sheet, back after going light")
        swipeUpWhenReady(tab)
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        away(.dark, "4 sheet was open, back after going dark")
        func describe(_ step: String) {
            let texts = app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label)
            let buttons = app.buttons.allElementsBoundByIndex.prefix(8).map(\.label)
            print("PROBE \(step): tabHittable=\(tab.isHittable) sheet=\(sheet.exists) collections=\(app.collectionViews.count) texts=\(texts) buttons=\(buttons)")
        }
        describe("4a what is on screen")
        sample("4b a few seconds later")
        app.swipeDown(velocity: .fast)
        sample("4c after swiping down")
        describe("4d what is on screen")
        app.terminate()
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        sample("5 relaunched with the phone dark")
        away(.light, "6 back after going light")
        away(.dark, "7 no sheet since relaunch, back after going dark")
        away(.light, "8 back after going light")
        swipeUpWhenReady(tab)
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.swipeDown(velocity: .fast)
        sample("9 sheet opened and swiped away")
        away(.dark, "10 after swiping it away, back after going dark")
    }

    /// What the phone, the app and the sheet each report.
    func testDiagnostic_appearance() {
        let before = XCUIDevice.shared.appearance
        addTeardownBlock { XCUIDevice.shared.appearance = before }
        print("DIAGRUN before=\(before.rawValue)")
        XCUIDevice.shared.appearance = .dark
        print("DIAGRUN after-set-dark readback=\(XCUIDevice.shared.appearance.rawValue)")

        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", "system"]
        app.launch()
        let tab = app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 3)
        func dailies() -> String {
            let image = XCUIScreen.main.screenshot().image
            return [CGFloat(0.3), 0.5, 0.7].map { "\(SceneUITests().pixel(at: CGPoint(x: 4, y: image.size.height * $0), of: image))" }
                .joined(separator: " ")
        }
        print("DIAGRUN dailies, set dark before launch: \(dailies())")

        swipeUpWhenReady(tab)
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        func report(_ step: String) {
            Thread.sleep(forTimeInterval: 4)
            let diag = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'DIAG'")).firstMatch
            let margin = SceneUITests().pixel(at: CGPoint(x: sheet.frame.minX + 6, y: sheet.frame.minY + sheet.frame.height / 3),
                                              of: XCUIScreen.main.screenshot().image)
            print("DIAGRUN \(step): readback=\(XCUIDevice.shared.appearance.rawValue) margin=\(margin) "
                  + (diag.exists ? diag.label : "no diag label"))
        }
        report("sheet open, phone dark")
        XCUIDevice.shared.appearance = .light
        report("switched light")
        XCUIDevice.shared.appearance = .dark
        report("switched dark")
        // Does the switch a person would use, in the simulator's Settings app, reach the app?
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        func flip(_ step: String) {
            settings.activate()
            let toggle = settings.switches["Dark Appearance"].firstMatch
            if !toggle.waitForExistence(timeout: 3) {
                let developer = settings.staticTexts["Developer"].firstMatch
                for _ in 0..<10 where !(developer.exists && developer.isHittable) { settings.swipeUp() }
                developer.tap()
            }
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), "DIAGRUN no toggle: \(settings.debugDescription)")
            let was = toggle.value as? String ?? "?"
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 2)
            print("DIAGRUN \(step): toggle \(was) -> \(toggle.value as? String ?? "?")")
            // Does another app, Apple's own, draw Dark when the toggle says Dark?
            let shot = XCUIScreen.main.screenshot().image
            let drawn = [0.3, 0.6, 0.9].map { fraction -> String in
                "\(SceneUITests().pixel(at: CGPoint(x: 4, y: shot.size.height * fraction), of: shot))"
            }.joined(separator: " ")
            print("DIAGRUN \(step): Apple's Settings draws \(drawn)")
            app.activate()
            Thread.sleep(forTimeInterval: 4)
            print("DIAGRUN \(step): back in app, sheet=\(sheet.exists) dailies \(dailies())")
        }
        flip("first Settings flip")
        flip("second Settings flip")
        flip("third Settings flip")

        // Having used Settings once, does the test's own switch now reach an open sheet?
        app.terminate()
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        swipeUpWhenReady(tab)
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCUIDevice.shared.appearance = .light
        report("XCUIDevice light after using Settings")
        XCUIDevice.shared.appearance = .dark
        report("XCUIDevice dark after using Settings")
    }
}

extension SceneUITests {
    // MARK: - Helpers

    /// Set the phone's appearance (put back after the test), launch in `mode`, open Settings.
    private func openSettings(mode: String, phone: XCUIDevice.Appearance) -> (XCUIApplication, XCUIElement) {
        let before = XCUIDevice.shared.appearance
        addTeardownBlock { XCUIDevice.shared.appearance = before }
        XCUIDevice.shared.appearance = phone

        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-appearanceMode", mode]
        app.launch()

        swipeUpWhenReady(app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch)
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Settings did not open")
        return (app, sheet)
    }

    /// Open Settings with a swipe up from the dock's gap (a swipe on a button would also
    /// press it), choose `name`, and close the sheet.
    private func chooseFromClosedSettings(_ name: String, in app: XCUIApplication) {
        let tab = app.descendants(matching: .any).matching(identifier: "angle-tab").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "No dock")
        let gap = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: tab.frame.maxX + 20, dy: tab.frame.midY))
        gap.press(forDuration: 0.05, thenDragTo: gap.withOffset(CGVector(dx: 0, dy: -150)))
        let sheet = app.descendants(matching: .any).matching(identifier: "settings-sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), "Settings did not open")
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Scene")).firstMatch
        choose(name, from: picker, in: app)
        sheet.swipeDown(velocity: .fast)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Settings stayed open")
    }

    /// Open the seeded Take and read the toolbar's solid ground: 4pt in from the leading
    /// edge, 4pt below the Reminder button (the bar's last 8pt, past the fade).
    private func assertToolbarGround(_ expected: UInt32, _ label: String, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        tapWhenReady(takeRow(in: app, withLabelStarting: "Buy film for the weekend shoot"))
        let reminder = anyElement(in: app, id: "reminder-button")
        XCTAssertTrue(reminder.waitForExistence(timeout: 5), "No editor toolbar", file: file, line: line)
        let point = CGPoint(x: 4, y: reminder.frame.maxY + 4)
        let e = (Int(expected >> 16 & 0xFF), Int(expected >> 8 & 0xFF), Int(expected & 0xFF))
        let deadline = Date().addingTimeInterval(3)
        var shot = XCUIScreen.main.screenshot()
        var drawn = (0, 0, 0)
        repeat {
            shot = XCUIScreen.main.screenshot()
            drawn = pixel(at: point, of: shot.image)
            if abs(drawn.0 - e.0) <= 3 && abs(drawn.1 - e.1) <= 3 && abs(drawn.2 - e.2) <= 3 { return }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(label): toolbar drew \(drawn)"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail("\(label): the toolbar drew \(drawn), expected \(e)", file: file, line: line)
    }

    /// Open the Scene menu and pick `name`. Each step waits for the control to take a tap, and the
    /// last waits for the menu to close: the next switch otherwise taps a picker that is still
    /// dismissing, which opens nothing ("Failed to not hittable: Button 'Scene'").
    private func choose(_ name: String, from picker: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(waitUntilHittable(picker), "The Scene row was not hittable")
        picker.tap()
        let item = app.buttons[name]
        XCTAssertTrue(waitUntilHittable(item), "The Scene menu did not open with \(name)")
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: slowRunnerTimeout), "The Scene menu did not close after \(name)")
    }

    /// The pixel 6pt in from the sheet's leading edge, a third of the way down: the
    /// list's margin, where the sheet's ground shows.
    private func assertMarginIs(_ expected: UInt32, _ label: String, in app: XCUIApplication, sheet: XCUIElement,
                                file: StaticString = #filePath, line: UInt = #line) {
        if let miss = marginMismatch(expected, sheet: sheet) {
            XCTFail("\(label): \(miss)", file: file, line: line)
        }
    }

    /// Nil once the margin shows `expected` (polled for up to 3 s), else what it drew. A
    /// miss attaches the screen, so a failure can be read from the result bundle.
    private func marginMismatch(_ expected: UInt32, sheet: XCUIElement) -> String? {
        let deadline = Date().addingTimeInterval(3)
        var drawn = (0, 0, 0)
        var shot = XCUIScreen.main.screenshot()
        let e = (Int(expected >> 16 & 0xFF), Int(expected >> 8 & 0xFF), Int(expected & 0xFF))
        repeat {
            let point = CGPoint(x: sheet.frame.minX + 6, y: sheet.frame.minY + sheet.frame.height / 3)
            shot = XCUIScreen.main.screenshot()
            drawn = pixel(at: point, of: shot.image)
            if abs(drawn.0 - e.0) <= 3 && abs(drawn.1 - e.1) <= 3 && abs(drawn.2 - e.2) <= 3 { return nil }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "margin drew \(drawn), expected \(e)"
        attachment.lifetime = .keepAlways
        add(attachment)
        return "the sheet's margin drew \(drawn), expected \(e)"
    }

    fileprivate func pixel(at point: CGPoint, of image: UIImage) -> (Int, Int, Int) {
        guard let cg = image.cgImage else { return (-1, -1, -1) }
        var rgba = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let x = point.x * image.scale, y = point.y * image.scale
        context.draw(cg, in: CGRect(x: -x, y: y - CGFloat(cg.height) + 1,
                                    width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }
}
