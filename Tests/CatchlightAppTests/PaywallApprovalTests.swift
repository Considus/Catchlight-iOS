//
//  PaywallApprovalTests.swift
//
//  A purchase that needs approval (Ask to Buy, a bank check) is approved while the paywall
//  is up: the sheet closes and the held draft is saved. The real `RootView` is hosted, so
//  "the sheet" is the one UIKit presents, and the purchase goes through a StoreKit testing
//  session (the app's Catchlight.storekit).
//
//  On the first run after a simulator is created or erased, StoreKit isn't connected to
//  the testing session (see RefundRequestTests). With no product, that fails on CI and
//  skips on a Mac.
//
//  A testing session's first approval can be slow: on CI's iOS 18.5 simulator the app
//  heard about it 22 seconds late. So one approval is run through before the first test,
//  and each test leaves the store empty with the trial on offer again.
//

#if canImport(Catchlight)
import XCTest
import SwiftUI
import StoreKit
import StoreKitTest
@testable import Catchlight
@testable import CatchlightCore

@MainActor
final class PaywallApprovalTests: XCTestCase {

    private var session: SKTestSession!
    private var window: UIWindow?
    private var conflictDirectory: URL!
    private var approvedAPurchase = false
    private static var storeIsWarm = false

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catchlight/Resources/Catchlight.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        await emptyTheStore()
        conflictDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("paywall-approval-\(UUID().uuidString)", isDirectory: true)
        approvedAPurchase = false
        if !Self.storeIsWarm { try await warmTheStore() }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        // An approval still on its way would otherwise land in the next test.
        if approvedAPurchase {
            await waitForStore("the store holds the approved purchase") { await self.storeHoldsAPurchase() }
        }
        session?.resetToDefaultState()   // Ask to Buy off for whoever runs next
        await emptyTheStore()
        session = nil
        try? FileManager.default.removeItem(at: conflictDirectory)
    }

    func testApproved_whilePaywallOpen_closesTheSheet_andSavesTheHeldDraft() async throws {
        let (app, store, draft) = try await openPaywallHoldingADraft()
        try await requestPurchase(app)

        // Still pending: the sheet stays as it is.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(sheetIsUp, "a pending purchase must leave the paywall open")
        XCTAssertTrue(try store.allTakes().isEmpty)

        try approvePendingPurchase()

        try await wait("the approved purchase closes the paywall (\(state(of: app)))") { !sheetIsUp }
        try await wait("the held draft is saved") { (try? store.allTakes().map(\.id)) == [draft.id] }
        XCTAssertFalse(app.ui.isPaywallPresented)
        XCTAssertNil(app.subscription.lastError, "the waiting message must not be there next time")
    }

    func testStillPending_leavesTheSheetAndTheHeldDraft() async throws {
        let (app, store, draft) = try await openPaywallHoldingADraft()
        try await requestPurchase(app)

        await app.subscription.refreshEntitlements()
        try await Task.sleep(for: .seconds(1))

        XCTAssertTrue(sheetIsUp, "a pending purchase must leave the paywall open")
        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id)
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    func testDeclined_leavesTheSheetAndTheHeldDraft() async throws {
        // From iOS 27.2 the testing session records an active purchase when it declines
        // one (Apple Developer Forums thread 856406), so only older systems can test this.
        // Recheck when CI's newest simulator reaches iOS 27.2: this then skips everywhere.
        if #available(iOS 27.2, *) {
            throw XCTSkip("StoreKit testing grants a declined purchase from iOS 27.2")
        }
        let (app, store, draft) = try await openPaywallHoldingADraft()
        try await requestPurchase(app)

        try session.declineAskToBuyTransaction(identifier: try pendingIdentifier())
        await app.subscription.refreshEntitlements()
        try await Task.sleep(for: .seconds(1))

        XCTAssertTrue(sheetIsUp, "a declined purchase must leave the paywall open")
        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id)
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    /// The approval can take hours, so the phone has usually locked in the meantime.
    /// The lock screen replaces the paywall. The unlock must not bring it back, so the
    /// unlock is what saves the held draft.
    func testApproved_whileTheAppIsLocked_savesTheDraftAtUnlock_andNoPaywallReturns() async throws {
        let (app, store, draft) = try await openPaywallHoldingADraft()
        try await requestPurchase(app)
        // Let the splash finish: its own unlock would otherwise race the lock below.
        try await Task.sleep(for: .seconds(4))

        app.relock()
        try await wait("the lock screen replaces the paywall") { !sheetIsUp }
        try approvePendingPurchase()
        try await wait("approval reaches the locked app") { app.subscription.status == .trial }

        await app.attemptUnlock()
        XCTAssertEqual(app.lockState, .unlocked)
        try await Task.sleep(for: .seconds(2))

        XCTAssertFalse(sheetIsUp, "the paywall must not come back")
        XCTAssertFalse(app.ui.isPaywallPresented)
        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id], "the held draft is saved")
        XCTAssertNil(app.subscription.lastError)
    }

    /// An edit committed in the Storyboard asks for the paywall behind it. If the approval
    /// lands before the Storyboard closes, there is no sheet to dismiss.
    func testApproved_whileTheStoryboardCoversThePaywall_savesTheDraft() async throws {
        let (app, store) = try await hostLapsedApp()
        app.ui.isPaywallPresented = false
        try await wait("the launch paywall is closed") { !sheetIsUp }
        app.ui.isStoryboardPresented = true
        try await wait("the Storyboard is up") { sheetIsUp }

        let draft = Take(blocks: [.textLine("typed while the trial ran out")])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        try await requestPurchase(app)
        try approvePendingPurchase()

        try await wait("the held draft is saved") { (try? store.allTakes().map(\.id)) == [draft.id] }
        XCTAssertNil(app.pendingEntitledSave)

        app.ui.isStoryboardPresented = false
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(sheetIsUp, "no paywall once the Storyboard closes (\(state(of: app)))")
    }

    /// Without an approval, the paywall asked for behind the Storyboard still follows it.
    func testNotApproved_paywallFollowsTheStoryboard_andKeepsTheDraft() async throws {
        let (app, store) = try await hostLapsedApp()
        app.ui.isPaywallPresented = false
        try await wait("the launch paywall is closed") { !sheetIsUp }
        app.ui.isStoryboardPresented = true
        try await wait("the Storyboard is up") { sheetIsUp }

        let draft = Take(blocks: [.textLine("typed while the trial ran out")])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        app.ui.isStoryboardPresented = false
        try await Task.sleep(for: .seconds(2))

        XCTAssertTrue(sheetIsUp, "the paywall follows the Storyboard (\(state(of: app)))")
        XCTAssertTrue(app.ui.isPaywallPresented)
        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id)
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    // MARK: - Helpers

    private var sheetIsUp: Bool { window?.rootViewController?.presentedViewController != nil }

    /// For failure messages: what is on screen, and whether the approval has arrived.
    private func state(of app: AppModel) -> String {
        let shown = window?.rootViewController?.presentedViewController
        let what = shown.map { "style \($0.modalPresentationStyle.rawValue), closing \($0.isBeingDismissed)" }
        return "presented: \(what ?? "nothing"), paywall flag: \(app.ui.isPaywallPresented), "
            + "status: \(app.subscription.status), Storyboard flag: \(app.ui.isStoryboardPresented)"
    }

    /// A lapsed, unlocked app on screen, its paywall up over an interrupted save.
    private func openPaywallHoldingADraft() async throws -> (AppModel, InMemoryTakeStore, Take) {
        let (app, store) = try await hostLapsedApp()
        let draft = Take(blocks: [.textLine("typed while the trial ran out")])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        return (app, store, draft)
    }

    /// A lapsed, unlocked app on screen, with the paywall a lapsed launch raises by itself.
    private func hostLapsedApp() async throws -> (AppModel, InMemoryTakeStore) {
        session.askToBuyEnabled = true
        let name = "catchlight.tests.approval.\(UUID().uuidString)"
        let manager = SubscriptionManager(defaults: UserDefaults(suiteName: name)!)
        await manager.loadProduct()
        await manager.refreshEntitlements()
        try XCTSkipIf(manager.annual == nil && ProcessInfo.processInfo.environment["CI"] != "true",
                      "StoreKit returned no product from the testing session. Run again.")
        XCTAssertNotNil(manager.annual, "StoreKit returned no product from the testing session")
        XCTAssertEqual(manager.status, .lapsed)
        manager.startObservingUpdates()

        let store = InMemoryTakeStore()
        let app = AppModel(needsOnboarding: false, initialStore: InMemoryTakeStore(), session: SessionController(),
                           makeStoreFromKeys: { _ in store },
                           unlockKeys: { KeyHierarchy(masterKeyBytes: Data(repeating: 7, count: 32)) },
                           lockState: .locked, subscription: manager, conflictDirectory: conflictDirectory)
        await app.attemptUnlock()

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView()
            .environment(app).environment(app.ui).environment(app.conflictQueue))
        window.makeKeyAndVisible()
        self.window = window

        try await wait("the paywall is up") { sheetIsUp }
        return (app, store)
    }

    private func requestPurchase(_ app: AppModel) async throws {
        let closes = await app.subscription.purchase()
        XCTAssertFalse(closes)
        XCTAssertEqual(app.subscription.lastError,
                       "Your purchase is awaiting approval. You'll get access as soon as it's confirmed.")
    }

    private func pendingIdentifier() throws -> UInt {
        try XCTUnwrap(session.allTransactions().first { $0.pendingAskToBuyConfirmation },
                      "StoreKit holds no purchase awaiting approval").identifier
    }

    private func approvePendingPurchase() throws {
        try session.approveAskToBuyTransaction(identifier: try pendingIdentifier())
        approvedAPurchase = true
    }

    /// The message is built after the wait, so it shows the state that failed.
    private func wait(_ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        let began = Date()
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(100))
        }
        let inTime = condition()
        print("PROBE wait line \(line): \(Date().timeIntervalSince(began)) s, met in time \(inTime)")
        while !condition(), Date().timeIntervalSince(began) < 90 {
            try await Task.sleep(for: .milliseconds(100))
        }
        if !inTime { print("PROBE late line \(line): met \(condition()) after \(Date().timeIntervalSince(began)) s") }
        XCTAssertTrue(inTime, what(), file: file, line: line)
    }

    // MARK: - The testing store

    /// One approval from start to finish, through the app's own manager, with far longer
    /// allowed than a test gives. It asserts nothing about the app: the tests do that.
    private func warmTheStore() async throws {
        session.askToBuyEnabled = true
        let name = "catchlight.tests.warm.\(UUID().uuidString)"
        let manager = SubscriptionManager(defaults: UserDefaults(suiteName: name)!)
        await manager.loadProduct()
        guard manager.annual != nil else { return }   // Not connected: `hostLapsedApp` fails or skips.
        // Read the store first: `.unknown` counts as entitled, so it can't be waited on.
        await manager.refreshEntitlements()
        XCTAssertEqual(manager.status, .lapsed)
        manager.startObservingUpdates()
        await manager.purchase()
        let began = Date()
        try session.approveAskToBuyTransaction(identifier: try pendingIdentifier())
        await waitForStore("the warm-up approval reaches the app", seconds: 120) { manager.status == .trial }
        print("warm-up approval reached the app after \(Int(Date().timeIntervalSince(began))) s")
        await emptyTheStore()
        session.askToBuyEnabled = false
        Self.storeIsWarm = true
    }

    /// `clearTransactions()` can return before the store has caught up.
    private func emptyTheStore() async {
        session?.clearTransactions()
        await waitForStore("the store is empty, with the trial on offer") {
            if await self.storeHoldsAPurchase() { return false }
            let product = try? await Product.products(for: [SubscriptionManager.annualProductID]).first
            guard let subscription = product?.subscription else { return true }   // Not connected.
            return await subscription.isEligibleForIntroOffer
        }
    }

    private func storeHoldsAPurchase() async -> Bool {
        for await _ in Transaction.currentEntitlements { return true }
        return false
    }

    private func waitForStore(_ what: String, seconds: TimeInterval = 60, file: StaticString = #filePath,
                              line: UInt = #line, until condition: () async -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        var met = await condition()
        while !met && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            met = await condition()
        }
        XCTAssertTrue(met, what, file: file, line: line)
    }
}
#endif
