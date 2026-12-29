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

    private func launch(_ arguments: String...) -> SubscriptionManager {
        let manager = SubscriptionManager(defaults: defaults)
        manager.applyForceSubscribedSwitch(arguments: ["Catchlight"] + arguments, log: log)
        return manager
    }

    private func assertNotForced(_ manager: SubscriptionManager, line: UInt = #line) {
        // `.unknown` is the launch placeholder: the real status is read next, unpinned.
        XCTAssertEqual(manager.status, .unknown, line: line)
        XCTAssertFalse(manager.statusIsForcedForTesting, line: line)
    }

    func testDefault_isOff() {
        assertNotForced(launch())
        XCTAssertEqual(log.entries().map(\.message), [])
    }

    func testOn_isSubscribed_andTheRealStatusReadCannotUndoIt() async {
        let manager = launch("--force-subscribed")
        XCTAssertEqual(manager.status, .subscribed)
        await manager.refreshEntitlements()
        XCTAssertEqual(manager.status, .subscribed)
    }

    func testOn_survivesARelaunchWithNoArguments_andIsLoggedEveryLaunch() {
        _ = launch("--force-subscribed")
        XCTAssertEqual(launch().status, .subscribed)
        XCTAssertEqual(log.entries().map(\.message), [forcedLine, forcedLine])
    }

    func testOff_returnsToTheRealStatus_andStaysOff() {
        XCTAssertEqual(launch("--force-subscribed").status, .subscribed)
        assertNotForced(launch("--clear-force-subscribed"))
        assertNotForced(launch())
        XCTAssertEqual(log.entries().map(\.message), [forcedLine])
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
