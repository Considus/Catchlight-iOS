//
//  ForceSubscribedSwitchTests.swift
//  CatchlightAppTests
//
//  The Debug-only switch that treats an install as subscribed while it keeps its real
//  library, sync and Keychain. Each "launch" is a new manager over the same saved settings.
//

#if canImport(Catchlight)
import XCTest
@testable import Catchlight
import CatchlightCore

@MainActor
final class ForceSubscribedSwitchTests: XCTestCase {

    private var suite = ""
    private var defaults: UserDefaults!
    private var logURL: URL!
    private var log: DiagnosticsLog!

    private let forcedLine =
        "[CCIOS-929] Subscription status FORCED to subscribed by the test switch (not a purchase)"

    override func setUp() async throws {
        suite = "catchlight.tests.forceSubscribed.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("force-subscribed-\(UUID().uuidString).json")
        log = DiagnosticsLog(fileURL: logURL)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: logURL)
    }

    /// The app's launch order: the switch, then the Launch line, then the forced line.
    private func launch(_ arguments: String...) -> SubscriptionManager {
        let manager = SubscriptionManager(defaults: defaults)
        manager.applyForceSubscribedSwitch(arguments: ["Catchlight"] + arguments)
        log.recordLaunch(defaults: defaults, build: "1.0 (test)", systemVersion: "18.0", deviceModel: "test")
        manager.recordForceSubscribedSwitch(log: log)
        return manager
    }

    /// The log's Launch and forced lines, oldest first. Anything else is left out.
    private var launchAndForcedLines: [String] {
        log.entries().map(\.message).compactMap { message in
            if message.hasPrefix("Launch ") { return "Launch" }
            return message == forcedLine ? message : nil
        }
    }

    private func assertNotForced(_ manager: SubscriptionManager, line: UInt = #line) {
        // `.unknown` is the launch placeholder: the real status is read next, unpinned.
        XCTAssertEqual(manager.status, .unknown, line: line)
        XCTAssertFalse(manager.statusIsForcedForTesting, line: line)
    }

    func testDefault_isOff() {
        assertNotForced(launch())
        XCTAssertEqual(launchAndForcedLines, ["Launch"])
    }

    /// `--uitesting` pins a status too, but the forced line is only about the saved switch.
    func testStatusForcedByAUITest_isNotLoggedAsTheSwitch() {
        let manager = SubscriptionManager(defaults: defaults)
        manager.forceStatusForTesting(.subscribed)
        manager.recordForceSubscribedSwitch(log: log)
        XCTAssertEqual(launchAndForcedLines, [])
    }

    func testOn_isSubscribed_andTheRealStatusReadCannotUndoIt() async {
        let manager = launch("--force-subscribed")
        XCTAssertEqual(manager.status, .subscribed)
        await manager.refreshEntitlements()
        XCTAssertEqual(manager.status, .subscribed)
    }

    /// Each forced line sits under its own Launch line, so a log shows which runs were forced.
    func testOn_survivesARelaunchWithNoArguments_andIsLoggedUnderEveryLaunch() {
        _ = launch("--force-subscribed")
        XCTAssertEqual(launch().status, .subscribed)
        XCTAssertEqual(launchAndForcedLines, ["Launch", forcedLine, "Launch", forcedLine])
    }

    func testOff_returnsToTheRealStatus_andStaysOff() {
        XCTAssertEqual(launch("--force-subscribed").status, .subscribed)
        assertNotForced(launch("--clear-force-subscribed"))
        assertNotForced(launch())
        XCTAssertEqual(launchAndForcedLines, ["Launch", forcedLine, "Launch", "Launch"])
    }

    func testBothArguments_offWins() {
        assertNotForced(launch("--force-subscribed", "--clear-force-subscribed"))
        assertNotForced(launch())
    }

    /// The switch must not leave the "has ever been entitled" fact a purchase leaves.
    func testOn_doesNotRecordAPurchase() async {
        await launch("--force-subscribed").refreshEntitlements()
        XCTAssertFalse(defaults.bool(forKey: "catchlight.subscription.everEntitled"))
    }
}
#endif
