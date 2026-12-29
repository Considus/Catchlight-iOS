//
//  SubscriptionStoreKitTests.swift
//
//  The subscription against a real StoreKit testing session (the app's
//  Catchlight.storekit): buy, restore, lapse, resubscribe, refund and Ask to Buy, each
//  through the calls the app itself makes. The paywall dismisses when `purchase()` or
//  `restore()` returns true, so those returns stand for "the paywall closes".
//
//  On the first run after a simulator is created or erased, StoreKit isn't connected to
//  the testing session (see RefundRequestTests). That fails on CI and skips on a Mac.
//

#if canImport(Catchlight)
import XCTest
import StoreKit
import StoreKitTest
@testable import Catchlight
@testable import CatchlightCore

private final class SpotlightSpy: SpotlightIndexing, @unchecked Sendable {
    var exposure: SpotlightExposure = .none
    var indexed: [UUID] = []
    var deindexAllCount = 0
    func index(_ take: Take) { indexed.append(take.id) }
    func deindex(takeID: UUID) {}
    func deindexAll() { deindexAllCount += 1 }
}

@MainActor
final class SubscriptionStoreKitTests: XCTestCase {

    private var session: SKTestSession!

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catchlight/Resources/Catchlight.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
    }

    // MARK: - S2 buy with the trial

    func testS2_buyWithTrial_isTrial_andThePaywallCloses() async throws {
        let manager = try await makeManager()
        XCTAssertTrue(manager.isEligibleForIntroOffer, "a first buyer is offered the trial")

        let closes = await manager.purchase()

        XCTAssertTrue(closes, "the paywall closes on a successful purchase: \(manager.lastError ?? "no error")")
        try await expect(manager, becomes: .trial)
    }

    // MARK: - S3 restore on a fresh install

    func testS3_freshInstall_isEntitledAtLaunch_andRestoreClosesThePaywall() async throws {
        try await buy(on: try await makeManager())

        // A fresh install: nothing remembered, and the launch calls the app makes.
        let relaunched = SubscriptionManager(defaults: isolatedDefaults())
        relaunched.startObservingUpdates()
        await relaunched.refreshEntitlements()
        XCTAssertEqual(relaunched.status, .trial, "entitled at launch without a tap")

        let closes = await relaunched.restore()
        XCTAssertTrue(closes, "Restore closes the paywall: \(relaunched.lastError ?? "no error")")
        XCTAssertNil(relaunched.lastError)
    }

    // MARK: - S4 restore with nothing bought

    func testS4_restoreWithNothingBought_saysSo_andThePaywallStays() async throws {
        let manager = try await makeManager()

        let closes = await manager.restore()

        XCTAssertFalse(closes, "the paywall stays")
        XCTAssertEqual(manager.lastError, "No active subscription was found for this Apple ID.")
        XCTAssertEqual(manager.status, .lapsed)
    }

    // MARK: - S5 lapse

    func testS5_lapse_isReadOnly_keepsEveryTake_andEmptiesSpotlight() async throws {
        let manager = try await makeManager()
        let (app, store, spotlight) = makeApp(manager)
        try await buy(on: manager)
        let take = Take(blocks: [.textLine("written during the trial")])
        XCTAssertEqual(app.commitEditedTake(take), .saved)
        let deindexedBefore = spotlight.deindexAllCount

        try await lapse(manager)

        XCTAssertEqual(spotlight.deindexAllCount, deindexedBefore + 1, "Spotlight is emptied")
        XCTAssertFalse(app.ensureEntitled(), "adding a Take is refused")
        XCTAssertTrue(app.ui.isPaywallPresented, "and opens the paywall")
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine("after the lapse")])), .heldForPaywall)
        XCTAssertEqual(app.dailiesVM.takesForExport()?.map(\.id), [take.id], "export still reads every Take")
        XCTAssertEqual(try store.allTakes().map(\.id), [take.id], "the Take count is unchanged")
    }

    // MARK: - S6 lapse and restore round trip

    func testS6_buyAgainAfterLapse_isEditable_andRebuildsSpotlight() async throws {
        let manager = try await makeManager()
        let (app, _, spotlight) = makeApp(manager)
        try await buy(on: manager)
        let take = Take(blocks: [.textLine("written during the trial")])
        XCTAssertEqual(app.commitEditedTake(take), .saved)
        try await lapse(manager)

        spotlight.indexed = []
        let closes = await manager.purchase()
        XCTAssertTrue(closes, "the paywall closes: \(manager.lastError ?? "no error")")
        try await expect(manager, becomes: .subscribed)
        XCTAssertTrue(app.ensureEntitled(), "editable again")
        XCTAssertEqual(spotlight.indexed, [take.id], "Spotlight is rebuilt")
    }

    /// The product is already loaded when the trial is bought, as on a running app.
    func testS6_trialUsedUp_isNotOfferedAgain() async throws {
        let manager = try await makeManager()
        try await buy(on: manager)
        try await lapse(manager)

        // The paywall loads the product again when it appears.
        await manager.loadProduct()

        XCTAssertFalse(manager.isEligibleForIntroOffer, "the trial is used up, so none is offered")
    }

    // MARK: - Paywall heading

    func testHeading_trialOnOffer_saysStartFree() async throws {
        let manager = try await makeManager()

        XCTAssertEqual(PaywallView.heading(for: manager), "Start free,\nkeep your thoughts,\nprivately.")
    }

    /// Named S6 so it runs after S2: XCTest orders by name, and a used-up trial can
    /// still read as used in the next test.
    func testS6_heading_trialUsedUp_dropsStartFree() async throws {
        let manager = try await makeManager()
        try await buy(on: manager)
        try await lapse(manager)
        await manager.loadProduct()

        XCTAssertEqual(PaywallView.heading(for: manager), "Keep your thoughts,\nprivately.")
    }

    /// Nothing is loaded yet, so no trial can be confirmed and none is offered.
    func testHeading_beforeTheProductLoads_dropsStartFree() {
        let manager = SubscriptionManager(defaults: isolatedDefaults())

        XCTAssertEqual(PaywallView.heading(for: manager), "Keep your thoughts,\nprivately.")
    }

    // MARK: - S7 refund

    func testS7_refundWhileRunning_lapsesThroughTransactionUpdates_deletingNothing() async throws {
        let manager = try await makeManager()
        manager.startObservingUpdates()
        let (app, store, _) = makeApp(manager)
        try await buy(on: manager)
        let take = Take(blocks: [.textLine("kept through a refund")])
        XCTAssertEqual(app.commitEditedTake(take), .saved)

        let bought = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: bought.identifier)

        // No refresh call: only the Transaction.updates listener may move the status.
        try await wait("a refund reaches the running app") { manager.status == .lapsed }
        XCTAssertFalse(app.ensureEntitled())
        XCTAssertEqual(try store.allTakes().map(\.id), [take.id], "nothing is deleted")
    }

    // MARK: - S8 Ask to Buy

    func testS8_askToBuy_waitsForApproval_thenEntitles() async throws {
        session.askToBuyEnabled = true
        let manager = try await makeManager()
        manager.startObservingUpdates()

        let closes = await manager.purchase()

        XCTAssertFalse(closes, "the paywall stays while approval is pending")
        XCTAssertEqual(manager.lastError,
                       "Your purchase is awaiting approval. You'll get access as soon as it's confirmed.")
        await manager.refreshEntitlements()
        XCTAssertEqual(manager.status, .lapsed, "not entitled before approval")

        let pending = try XCTUnwrap(session.allTransactions().first { $0.pendingAskToBuyConfirmation },
                                    "StoreKit holds no purchase awaiting approval")
        try session.approveAskToBuyTransaction(identifier: pending.identifier)

        try await wait("approval reaches the running app") { manager.status.isEntitled && manager.status != .unknown }
    }

    // MARK: - Helpers

    /// A manager with the product loaded, as the paywall has it, and nothing bought.
    private func makeManager() async throws -> SubscriptionManager {
        let manager = SubscriptionManager(defaults: isolatedDefaults())
        await manager.loadProduct()
        await manager.refreshEntitlements()
        try XCTSkipIf(manager.annual == nil && ProcessInfo.processInfo.environment["CI"] != "true",
                      "StoreKit returned no product from the testing session. Run again.")
        XCTAssertNotNil(manager.annual, "StoreKit returned no product from the testing session")
        return manager
    }

    private func makeApp(_ manager: SubscriptionManager) -> (AppModel, InMemoryTakeStore, SpotlightSpy) {
        let store = InMemoryTakeStore()
        let spotlight = SpotlightSpy()
        let app = AppModel(needsOnboarding: false,
                           initialStore: store,
                           session: SessionController(),
                           makeStoreFromKeys: { _ in store },
                           unlockKeys: { throw KeychainError.notFound },
                           subscription: manager,
                           spotlight: spotlight)
        return (app, store, spotlight)
    }

    /// Buys through the paywall's own call and waits until the app sees it.
    private func buy(on manager: SubscriptionManager) async throws {
        let bought = await manager.purchase()
        if !bought, ProcessInfo.processInfo.environment["CI"] != "true", manager.status == .lapsed {
            throw XCTSkip("StoreKit isn't connected to the testing session. Run again.")
        }
        XCTAssertTrue(bought, "purchase failed: \(manager.lastError ?? "no error")")
        try await expect(manager, becomes: .trial)
    }

    private func lapse(_ manager: SubscriptionManager) async throws {
        try session.expireSubscription(productIdentifier: SubscriptionManager.annualProductID)
        try await expect(manager, becomes: .lapsed)
    }

    /// Re-checks entitlements, as the app does on coming to the front, until `status` shows.
    private func expect(_ manager: SubscriptionManager, becomes status: Catchlight.SubscriptionStatus,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 where manager.status != status {
            try await Task.sleep(for: .milliseconds(100))
            await manager.refreshEntitlements()
        }
        XCTAssertEqual(manager.status, status, file: file, line: line)
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "catchlight.tests.storekit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
#endif
