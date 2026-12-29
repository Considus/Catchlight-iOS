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

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catchlight/Resources/Catchlight.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        conflictDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("paywall-approval-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        session?.resetToDefaultState()   // Ask to Buy off for whoever runs next
        session?.clearTransactions()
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

        try session.approveAskToBuyTransaction(identifier: try pendingIdentifier())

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
        try session.approveAskToBuyTransaction(identifier: try pendingIdentifier())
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
        try session.approveAskToBuyTransaction(identifier: try pendingIdentifier())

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

    // MARK: - Temporary probe, never merged

    /// Sorts first ("a0" before "approved"), so cycle 1 runs on the cold test store.
    func testA0Probe_approvalArriving() async throws {
        var failures = 0
        // A plain thread asks the main thread for a turn twice a second and logs any wait.
        let heartbeat = Thread {
            while !Thread.current.isCancelled {
                let asked = Date()
                DispatchQueue.main.async {
                    let lag = Date().timeIntervalSince(asked)
                    if lag > 0.25 { probeT("main thread late by \(String(format: "%.3f", lag))") }
                }
                Thread.sleep(forTimeInterval: 0.5)
                let gap = Date().timeIntervalSince(asked)
                if gap > 1 { probeT("heartbeat thread itself late, gap \(String(format: "%.3f", gap))") }
            }
        }
        heartbeat.start()
        defer { heartbeat.cancel() }
        for i in 1...3 {
            if i > 1 { try await setUp() }
            let (app, store, _) = try await openPaywallHoldingADraft()
            await dump("cycle \(i) before purchase", app)
            try await requestPurchase(app)
            try await Task.sleep(for: .seconds(1))
            let id = try pendingIdentifier()
            print("PROBE cycle \(i) manager \(ObjectIdentifier(app.subscription)) approving \(id) at \(Date())")
            probeT("approve begin cycle \(i)")
            try session.approveAskToBuyTransaction(identifier: id)
            probeT("approve end cycle \(i)")
            // No reads of our own while waiting, so only the app's are timed.
            var second = 0
            while (sheetIsUp || (try? store.allTakes().isEmpty) == true) && second < 60 {
                try await Task.sleep(for: .seconds(1))
                second += 1
            }
            await dump("cycle \(i) end after \(second) s", app)
            if sheetIsUp {
                failures += 1
                await app.subscription.refreshEntitlements()
                try await Task.sleep(for: .seconds(2))
                await dump("cycle \(i) after a manual refresh", app)
            }
            try await tearDown()
        }
        print("PROBE approval failures \(failures) of 3")
        try await setUp()
    }

    private func dump(_ label: String, _ app: AppModel) async {
        var current: [String] = []
        for await r in Transaction.currentEntitlements {
            let t = r.unsafePayloadValue
            if case .verified = r { current.append("\(t.id)") } else { current.append("\(t.id) unverified") }
        }
        let held = session.allTransactions().map {
            "\($0.identifier) pending \($0.pendingAskToBuyConfirmation) state \($0.state.rawValue) expires \(String(describing: $0.expirationDate))"
        }
        print("PROBE \(label) at \(Date()): current \(current) session \(held) status \(app.subscription.status) sheet \(sheetIsUp)")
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
        print("PROBE step loadProduct at \(Date())")
        await manager.loadProduct()
        print("PROBE step refreshEntitlements at \(Date())")
        await manager.refreshEntitlements()
        print("PROBE step hosted at \(Date()), product \(manager.annual != nil)")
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
        print("PROBE step purchase at \(Date())")
        let closes = await app.subscription.purchase()
        print("PROBE step purchase returned \(closes) at \(Date())")
        XCTAssertFalse(closes)
        XCTAssertEqual(app.subscription.lastError,
                       "Your purchase is awaiting approval. You'll get access as soon as it's confirmed.")
    }

    private func pendingIdentifier() throws -> UInt {
        try XCTUnwrap(session.allTransactions().first { $0.pendingAskToBuyConfirmation },
                      "StoreKit holds no purchase awaiting approval").identifier
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }
}
#endif
