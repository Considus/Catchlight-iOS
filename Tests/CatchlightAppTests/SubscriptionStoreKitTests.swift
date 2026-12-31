//
//  SubscriptionStoreKitTests.swift
//
//  The subscription against a real StoreKit testing session (the app's
//  Catchlight.storekit): buy, restore, lapse, resubscribe, refund and Ask to Buy, each
//  through the calls the app itself makes. The paywall dismisses when `purchase()` or
//  `restore()` returns true, so those returns stand for "the paywall closes".
//
//  On the first run after a simulator is created or erased, StoreKit isn't connected to
//  the testing session (see RefundRequestTests). That fails on CI. On a Mac, a test that
//  buys through `buy(on:)` skips; the others can fail, including those that call
//  `purchase()` themselves (S2, S8).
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
    private let couldNotComplete = "Purchase couldn't complete. Please try again."

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catchlight/Resources/Catchlight.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        print("store after clearing: \(await storeReads())")
        // StoreKit can report the last test's purchase after the store is cleared, and
        // then `purchase()` hands it back without selling anything.
        if let held = await leftoverPurchase(waiting: 30) {
            XCTFail("StoreKit still reports an earlier purchase: \(held)")
        }
    }

    override func tearDown() async throws {
        // Ask to Buy stays on in the simulator's test store unless it is reset.
        session?.resetToDefaultState()
        session?.clearTransactions()
        session = nil
    }

    // MARK: - A store that starts empty

    func testSetup_seesAPurchaseStoreKitStillHolds() async throws {
        try await buy(on: try await makeManager())

        let held = await leftoverPurchase(waiting: 0)
        XCTAssertNotNil(held, "a bought trial must be reported")

        session.clearTransactions()
        let cleared = await leftoverPurchase(waiting: 30)
        XCTAssertNil(cleared, "a cleared store has nothing to report")
    }

    // MARK: - Probe, never merge

    func testProbe_buyAgainThenHeading() async throws {
        for round in 1...150 {
            print("PROBE round \(round) buyAgain")
            do {
                try await testS6_buyAgainAfterLapse_isEditable_andRebuildsSpotlight()
                try await tearDown()
                try await setUp()
                print("PROBE round \(round) heading")
                try await testS6_heading_trialUsedUp_dropsStartFree()
                try await tearDown()
                try await setUp()
            } catch {
                print("PROBE round \(round) threw \(error)")
                try await tearDown()
                try await setUp()
            }
        }
    }

    // MARK: - The app hosting these tests

    /// A StoreKit call made before a testing session exists goes to Apple's sandbox, where
    /// a later test purchase waits on a sign-in that nobody answers.
    func testTheTestHostMakesNoStoreKitCallsOfItsOwn() async {
        let manager = SubscriptionManager(defaults: isolatedDefaults())

        await CatchlightApp.readStoreAtLaunch(manager)

        XCTAssertNil(manager.annual, "the app read the store while only hosting the tests")
    }

    // MARK: - S2 buy with the trial

    func testS2_buyWithTrial_isTrial_andThePaywallCloses() async throws {
        let manager = try await makeManager()
        try await waitForTrialOnOffer(manager)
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

        let before = await storeReads()
        let closes = await relaunched.restore()
        let reads = closes ? "" : "before the restore: \(before). \(await storeReadsNowAndLater())"
        XCTAssertTrue(closes, "Restore closes the paywall: \(describe(closes, relaunched, call: "restore()")) \(reads)")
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
        let closes = await buyAfterLapse(on: manager)
        XCTAssertTrue(closes, "the paywall closes: \(describe(closes, manager))")
        try await expect(manager, becomes: .subscribed)
        XCTAssertTrue(app.ensureEntitled(), "editable again: \(describe(closes, manager))")
        XCTAssertEqual(spotlight.indexed, [take.id], "Spotlight is rebuilt")
    }

    /// The product is already loaded when the trial is bought, as on a running app.
    func testS6_trialUsedUp_isNotOfferedAgain() async throws {
        let manager = try await makeManager()
        try await waitForTrialOnOffer(manager)
        XCTAssertTrue(manager.isEligibleForIntroOffer, "the trial is offered before it is used")
        try await buy(on: manager)
        try await lapse(manager)

        // The paywall loads the product again when it appears.
        await manager.loadProduct()

        XCTAssertFalse(manager.isEligibleForIntroOffer,
                       "the trial is used up, so none is offered. Transactions: \(session.allTransactions().count)")
    }

    // MARK: - Paywall heading

    func testHeading_trialOnOffer_saysStartFree() async throws {
        let manager = try await makeManager()
        try await waitForTrialOnOffer(manager)

        XCTAssertEqual(PaywallView.heading(for: manager), "Start free,\nkeep your thoughts,\nprivately.")
    }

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

    // MARK: - S9 refund the paid year, then buy again

    /// On iOS 27.3, Xcode's test store answers a purchase after a refund with "success" and
    /// the old, refunded transaction, so nothing new is bought. The paywall must say so.
    /// iOS 18.5 and 26.2 buy normally, so this passes there either way; the verification
    /// case below reaches "success, nothing active" on every version.
    func testS9_buyAgainAfterRefundOfThePaidYear_neverFailsSilently() async throws {
        let manager = try await makeManager()
        manager.startObservingUpdates()
        try await buy(on: manager)
        try await lapse(manager)

        let trialOnly = Set(session.allTransactions().map(\.identifier))
        let paid = await buyAfterLapse(on: manager)
        XCTAssertTrue(paid, "the paid year: \(describe(paid, manager))")
        try await expect(manager, becomes: .subscribed)

        let year = try XCTUnwrap(session.allTransactions().first { !trialOnly.contains($0.identifier) },
                                 "no paid year: \(describe(paid, manager))")
        try session.refundTransaction(identifier: year.identifier)
        try await wait("the refund reaches the running app") { manager.status == .lapsed }

        let again = await manager.purchase()

        let report = describe(again, manager)
        print("S9 buy again after refund: \(report)")
        XCTAssertEqual(again, manager.status.isEntitled, "the paywall closes only when entitled: \(report)")
        XCTAssertEqual(manager.lastError, again ? nil : couldNotComplete, "never silent: \(report)")
    }

    // MARK: - A purchase that succeeds with nothing to show for it

    func testPurchaseThatFailsVerification_saysSo_andThePaywallStays() async throws {
        let manager = try await makeManager()
        try await session.setSimulatedError(.verification(.invalidSignature), forAPI: .verification)

        let closes = await manager.purchase()

        XCTAssertFalse(closes, "the paywall stays: \(describe(closes, manager))")
        XCTAssertFalse(session.allTransactions().isEmpty, "the store reports a purchase, not an error")
        XCTAssertEqual(manager.status, .lapsed, "nothing unverified entitles")
        XCTAssertEqual(manager.lastError, couldNotComplete, "never silent: \(describe(closes, manager))")

        // The message above must come from a purchase that succeeded, not one that threw.
        // Cleared first: the store refuses to sell again while it holds that purchase.
        session.clearTransactions()
        let result = try await XCTUnwrap(manager.annual).purchase()
        guard case .success(.unverified) = result else {
            return XCTFail("the store no longer answers with an unverified success: \(result)")
        }
    }

    // MARK: - Helpers

    /// What a purchase or restore came to, for a failure message.
    private func describe(_ returned: Bool, _ manager: SubscriptionManager, call: String = "purchase()") -> String {
        let transactions = session.allTransactions()
            .sorted { $0.identifier < $1.identifier }
            .map { "[id \($0.identifier) bought \($0.purchaseDate) expires \(String(describing: $0.expirationDate)) cancelled \(String(describing: $0.cancelDate))]" }
            .joined(separator: " ")
        return "\(call) returned \(returned), status \(manager.status), "
            + "lastError \(manager.lastError ?? "none"), transactions \(transactions)"
    }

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

    /// Waits until the test store offers the trial again. On iOS 18.5 and 26.2 it can
    /// still read as used in the test after one that used it, although the transactions
    /// were cleared. `buy(on:)` calls this; call it in any other test that needs the trial.
    private func waitForTrialOnOffer(_ manager: SubscriptionManager,
                                     file: StaticString = #filePath, line: UInt = #line) async throws {
        var reads = 0
        while !manager.isEligibleForIntroOffer && reads < 300 {
            try await Task.sleep(for: .milliseconds(100))
            await manager.loadProduct()
            reads += 1
        }
        print("trial on offer: \(manager.isEligibleForIntroOffer) after \(reads) more reads")
        XCTAssertTrue(manager.isEligibleForIntroOffer,
                      "the test store still reads the trial as used. Transactions: \(session.allTransactions().count)",
                      file: file, line: line)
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
        // Without the trial on offer the purchase is a paid one, never `.trial`.
        try await waitForTrialOnOffer(manager)
        let bought = await manager.purchase()
        // Not connected: the session holds the purchase but the app never sees it.
        if !bought, ProcessInfo.processInfo.environment["CI"] != "true", manager.status == .lapsed,
           !session.allTransactions().isEmpty,
           await Transaction.latest(for: SubscriptionManager.annualProductID) == nil {
            throw XCTSkip("StoreKit isn't connected to the testing session. Run again.")
        }
        let reads = bought ? "" : await storeReadsNowAndLater()
        XCTAssertTrue(bought, "purchase failed: \(describe(bought, manager)) \(reads)")
        print("after the purchase: \(await storeReads())")
        try await expect(manager, becomes: .trial)
    }

    /// What StoreKit still reports as bought, once it has had `seconds` to forget it.
    private func leftoverPurchase(waiting seconds: Double) async -> String? {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            var entitled: [String] = []
            for await result in Transaction.currentEntitlements {
                entitled.append(summary(of: result))
            }
            let latest = await Transaction.latest(for: SubscriptionManager.annualProductID).map { summary(of: $0) }
            if entitled.isEmpty && latest == nil { return nil }
            if Date() >= deadline { return "currentEntitlements \(entitled), latest \(latest ?? "none")" }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// What StoreKit answers over the next few seconds, for a failure message. An answer
    /// that comes back was only late; one that stays empty is gone.
    private func storeReadsNowAndLater() async -> String {
        var reads: [String] = []
        var waited = 0.0
        for delay in [0.0, 0.5, 0.5, 1.0, 2.0] {
            try? await Task.sleep(for: .seconds(delay))
            waited += delay
            reads.append("after \(waited) s: \(await storeReads())")
        }
        return reads.joined(separator: "; ")
    }

    /// The test store's own record beside what StoreKit tells the app.
    private func storeReads() async -> String {
        var entitled: [String] = []
        for await result in Transaction.currentEntitlements {
            entitled.append(summary(of: result))
        }
        let latest = await Transaction.latest(for: SubscriptionManager.annualProductID).map { summary(of: $0) }
        let held = session.allTransactions().map(\.identifier)
        return "test store holds \(held), currentEntitlements \(entitled), latest \(latest ?? "none")"
    }

    private func summary(of result: VerificationResult<StoreKit.Transaction>) -> String {
        let transaction = result.unsafePayloadValue
        let verified = if case .verified = result { "verified" } else { "unverified" }
        return "id \(transaction.id) \(verified) bought \(transaction.purchaseDate) "
            + "expires \(String(describing: transaction.expirationDate)) "
            + "revoked \(String(describing: transaction.revocationDate))"
    }

    /// Buys again once the trial has expired. On iOS 27.3 the test store sometimes hands the
    /// expired trial back instead, so tap again, checking each failed tap says so.
    private func buyAfterLapse(on manager: SubscriptionManager) async -> Bool {
        for _ in 0..<3 {
            if await manager.purchase() {
                print("after buying again: \(await storeReads())")
                return true
            }
            XCTAssertEqual(manager.lastError, couldNotComplete, describe(false, manager))
        }
        return false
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
        let reads = manager.status == status ? "" : await storeReadsNowAndLater()
        XCTAssertEqual(manager.status, status, reads, file: file, line: line)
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
