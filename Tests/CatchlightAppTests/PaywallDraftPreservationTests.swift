//
//  PaywallDraftPreservationTests.swift
//  CatchlightAppTests — 2026-07-01 mid-point review remediation (owner decision)
//
//  A typed draft whose save is interrupted by the paywall is HELD, not
//  destroyed: saved if the user subscribes while the paywall is up, dropped if
//  the paywall closes without an active subscription. Previously all three
//  interrupted save paths (locked capture, timeline inline edit, Storyboard
//  edit) silently discarded the text the moment the paywall appeared.
//
//  Also first coverage for the CaptureRouting App-Group hand-off (URL
//  round-trip and set/read/clear), flagged untested in the review.
//
//  iOS-only — gated on `canImport(Catchlight)`. Uses the DEBUG-only
//  `forceStatusForTesting` seam; test builds are always Debug.
//

#if canImport(Catchlight)
import SwiftUI
import XCTest
@testable import Catchlight
@testable import CatchlightCore

private func testUnlockKeys() throws -> KeyHierarchy {
    KeyHierarchy(masterKeyBytes: Data(repeating: 7, count: 32))
}

/// Tiny lock-guarded flag: the injected `unlockKeys` closure runs OFF the main
/// actor, so the "was Face ID prompted?" signal needs explicit synchronisation.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

@MainActor
final class PaywallDraftPreservationTests: XCTestCase {

    /// An unlocked, onboarded AppModel over an in-memory store, with the
    /// subscription pinned to `status`.
    private func makeUnlocked(status: SubscriptionStatus) async -> (AppModel, InMemoryTakeStore) {
        let store = InMemoryTakeStore()
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(status)
        let app = AppModel(
            needsOnboarding: false,
            initialStore: InMemoryTakeStore(),
            session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: testUnlockKeys,
            lockState: .locked,
            subscription: subscription
        )
        await app.attemptUnlock()
        XCTAssertEqual(app.lockState, .unlocked)
        return (app, store)
    }

    func testHeldDraft_savedOnPaywallDismiss_whenSubscribed() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine("typed at the paywall")])

        XCTAssertFalse(app.ensureEntitled(), "a lapsed user must hit the paywall")
        app.holdDraftForPaywall(draft)
        XCTAssertTrue(try store.allTakes().isEmpty, "nothing may be written while held")

        // The user subscribes from the paywall, then it dismisses.
        app.subscription.forceStatusForTesting(.subscribed)
        app.resolvePendingEntitledSave()

        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id],
                       "the held draft must be saved once entitled")
        XCTAssertNil(app.pendingEntitledSave)
    }

    func testHeldDraft_droppedOnPaywallDismiss_whenStillLapsed() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        app.holdDraftForPaywall(Take(blocks: [.textLine("never subscribed")]))

        app.resolvePendingEntitledSave()   // paywall closed, still lapsed

        XCTAssertTrue(try store.allTakes().isEmpty,
                      "no subscription → the held draft is dropped, not written")
        XCTAssertNil(app.pendingEntitledSave)
    }

    // MARK: - Access recovering on its own (an approved Ask to Buy, a bank check)

    /// The paywall was asked for but never appeared (another cover was up), so no
    /// `onDismiss` will run: recovery itself has to save the draft. No view is hosted here.
    func testRecoveredFromLapse_savesTheHeldDraft_withNoSheetToDismiss() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine("approved before the paywall showed")])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)

        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()

        XCTAssertFalse(app.ui.isPaywallPresented)
        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id])
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// While locked there is nowhere to save to, and resolving would drop the draft.
    func testRecoveredFromLapse_whileLocked_keepsTheHeldDraft() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine("still held")])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        app.relock()

        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()

        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id)
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    // MARK: - Across the app lock

    private let typed = "typed while the trial ran out"

    /// Whether `text` can be found anywhere in what the app holds for the paywall.
    private func heldDraft(of app: AppModel, contains text: String) -> Bool {
        var dumped = ""
        dump(app.pendingEntitledSave, to: &dumped)
        if dumped.contains(text) { return true }
        guard case .sealed(let held)? = app.pendingEntitledSave else { return false }
        return held.sealed.range(of: Data(text.utf8)) != nil
    }

    func testRelock_sealsTheHeldDraft() async throws {
        let (app, _) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine(typed)])
        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        XCTAssertTrue(heldDraft(of: app, contains: typed), "the check can't see readable text, so the test proves nothing")

        app.relock()

        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id, "the draft must still be held")
        XCTAssertFalse(heldDraft(of: app, contains: typed), "the held draft is readable while locked")
    }

    /// The lock itself commits the open editor, which is when a lapsed user's draft is held.
    func testRelock_sealsADraftHeldByTheLockItself() async throws {
        let (app, _) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine(typed)])
        app.ui.commitInlineEdit = { _ = app.commitEditedTake(draft) }

        app.relock()

        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id)
        XCTAssertFalse(heldDraft(of: app, contains: typed), "the held draft is readable while locked")
    }

    func testApprovedWhileLocked_theUnlockSavesTheSealedDraft_asTyped() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.relock()

        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()
        await app.attemptUnlock()

        XCTAssertEqual(try store.allTakes().map(\.plainText), [typed])
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// Still lapsed after two locks: the paywall is still up, and its outcome decides.
    func testStillLapsed_theDraftSurvivesTwoLocks_andIsSavedOnSubscribing() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        for _ in 1...2 {
            app.relock()
            XCTAssertFalse(heldDraft(of: app, contains: typed), "the held draft is readable while locked")
            await app.attemptUnlock()
        }
        XCTAssertTrue(app.ui.isPaywallPresented)
        XCTAssertTrue(try store.allTakes().isEmpty, "nothing may be written while held")

        app.subscription.forceStatusForTesting(.subscribed)
        app.resolvePendingEntitledSave()

        XCTAssertEqual(try store.allTakes().map(\.plainText), [typed])
    }

    /// Keys that can't open it: the draft is lost, and the user is told a save failed.
    func testUnlockWithOtherKeys_saysASaveFailed() async throws {
        let store = InMemoryTakeStore()
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(.lapsed)
        let otherKeys = LockedFlag()
        let app = AppModel(
            needsOnboarding: false, initialStore: InMemoryTakeStore(), session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: { KeyHierarchy(masterKeyBytes: Data(repeating: otherKeys.get() ? 8 : 7, count: 32)) },
            lockState: .locked, subscription: subscription)
        await app.attemptUnlock()
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.relock()

        otherKeys.set()
        await app.attemptUnlock()

        XCTAssertNil(app.pendingEntitledSave)
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    /// No keys to seal it with: the draft is dropped at the lock, never left readable, and the
    /// unlock says a save failed.
    func testRelockWithNoKeys_dropsTheDraft_andTheUnlockSaysASaveFailed() async throws {
        let store = InMemoryTakeStore()
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(.lapsed)
        // Unlocked from the start, so no unlock has bound any keys.
        let app = AppModel(
            needsOnboarding: false, initialStore: InMemoryTakeStore(), session: SessionController(),
            makeStoreFromKeys: { _ in store }, unlockKeys: testUnlockKeys,
            lockState: .unlocked, subscription: subscription)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)

        app.relock()

        XCTAssertEqual(app.lockState, .locked)
        XCTAssertNil(app.pendingEntitledSave, "a draft that can't be sealed must not stay readable")

        await app.attemptUnlock()
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    // MARK: - More than one draft held

    /// A is held for the paywall and the app locks. B is typed on the lock screen, and saving
    /// it unlocks into the same paywall. Subscribing must save both.
    func testASecondHeldDraft_keepsTheFirst_andSubscribingSavesBoth() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.relock()
        app.lockedCapture = Take(blocks: [.textLine("typed on the lock screen")])
        await app.saveLockedCapture()
        XCTAssertEqual(app.lockState, .unlocked)
        XCTAssertTrue(app.ui.isPaywallPresented)
        XCTAssertTrue(try store.allTakes().isEmpty, "nothing may be written while held")

        app.subscription.forceStatusForTesting(.subscribed)
        app.resolvePendingEntitledSave()

        XCTAssertEqual(Set(try store.allTakes().map(\.plainText)), [typed, "typed on the lock screen"])
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// The next lock seals both, and the unlock after an approval saves both.
    func testTwoHeldDrafts_areBothSealedAtTheLock() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        for text in ["first draft", "second draft"] {
            XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(text)])), .heldForPaywall)
        }
        XCTAssertTrue(readable("second draft", in: app), "the check can't see readable text, so the test proves nothing")

        app.relock()

        XCTAssertFalse(readable("first draft", in: app), "the first draft is readable while locked")
        XCTAssertFalse(readable("second draft", in: app), "the second draft is readable while locked")

        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()
        await app.attemptUnlock()
        XCTAssertEqual(Set(try store.allTakes().map(\.plainText)), ["first draft", "second draft"])
    }

    /// The paywall can finish closing just after the app locks. Nothing can be saved then, so
    /// the draft waits for the unlock.
    func testPaywallClosingWhileLocked_keepsTheHeldDraft() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.subscription.forceStatusForTesting(.subscribed)
        app.ui.isPaywallPresented = false
        app.relock()

        app.resolvePendingEntitledSave()
        await app.attemptUnlock()

        XCTAssertEqual(try store.allTakes().map(\.plainText), [typed])
    }

    /// The same, but the paywall closed without a subscription: the draft goes at the unlock,
    /// so subscribing later writes nothing the user had let go.
    func testPaywallClosedUnsubscribedWhileLocked_dropsTheHeldDraft_atTheUnlock() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.ui.isPaywallPresented = false
        app.relock()
        app.resolvePendingEntitledSave()            // the paywall's `onDismiss`, while locked

        await app.attemptUnlock()

        XCTAssertNil(app.pendingEntitledSave, "a draft is still held with no paywall to decide it")
        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()
        XCTAssertTrue(try store.allTakes().isEmpty, "subscribing later saved a draft the user had let go")
    }

    /// An edit held across the lock can bring the paywall up again as the unlock saves it.
    /// The draft of the paywall that already closed must not wait behind the new one.
    func testAClosedPaywallsDraft_isDropped_evenIfTheUnlockOpensAnotherPaywall() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine("let go")])), .heldForPaywall)
        app.ui.isPaywallPresented = false
        app.openAfterCurrentEdit(Take(blocks: [.textLine(typed)]))      // sealed by the lock
        app.relock()
        app.resolvePendingEntitledSave()
        await app.attemptUnlock()
        XCTAssertTrue(app.ui.isPaywallPresented)

        app.subscription.forceStatusForTesting(.subscribed)
        app.subscription.onRecoveredFromLapse?()

        XCTAssertEqual(try store.allTakes().map(\.plainText), [typed])
    }

    /// The paywall is on screen when the app locks, and the user hasn't answered it. The lock
    /// takes its sheet down with the timeline, which must not count as closing it.
    func testPaywallOnScreenAcrossALock_keepsTheHeldDraft() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView()
            .environment(app).environment(app.ui).environment(app.conflictQueue))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let paywallIsUp = { window.rootViewController?.presentedViewController != nil }
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        try await Task.sleep(for: .seconds(4))      // past the splash, which unlocks a locked app
        XCTAssertTrue(paywallIsUp(), "the paywall never appeared, so the test proves nothing")

        app.relock()
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(paywallIsUp(), "the paywall is over the lock screen")
        await app.attemptUnlock()
        try await Task.sleep(for: .seconds(2))

        XCTAssertNotNil(app.pendingEntitledSave, "the lock dropped a draft whose paywall was never answered")
        XCTAssertTrue(paywallIsUp(), "the paywall did not come back to be answered")
        app.subscription.forceStatusForTesting(.subscribed)
        app.ui.isPaywallPresented = false
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(try store.allTakes().map(\.plainText), [typed])
    }

    /// Whether `text` can be read anywhere in the app's model.
    private func readable(_ text: String, in app: AppModel) -> Bool {
        var dumped = ""
        dump(app, to: &dumped)
        return dumped.contains(text)
    }

    func testQuitting_dropsTheHeldDraft() async throws {
        let (app, _) = await makeUnlocked(status: .lapsed)
        XCTAssertEqual(app.commitEditedTake(Take(blocks: [.textLine(typed)])), .heldForPaywall)
        app.relock()
        NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// The manager owns the recovery hook, so the hook must not own the manager.
    func testRecoveryHook_doesNotKeepTheSubscriptionManagerAlive() {
        weak var released: SubscriptionManager?
        autoreleasepool {
            let subscription = SubscriptionManager()
            released = subscription
            _ = AppModel(needsOnboarding: false, initialStore: InMemoryTakeStore(),
                         session: SessionController(), makeStoreFromKeys: { _ in InMemoryTakeStore() },
                         unlockKeys: testUnlockKeys, lockState: .locked, subscription: subscription)
        }
        XCTAssertNil(released)
    }

    func testResolveWithNothingHeld_isANoOp() async throws {
        let (app, store) = await makeUnlocked(status: .subscribed)
        app.resolvePendingEntitledSave()
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    // MARK: - Committing an in-place edit (timeline and Storyboard)

    func testCommitEditedTake_lapsed_holdsTheTypedDraft_andWritesNothing() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let draft = Take(blocks: [.textLine("typed while the trial ran out")])

        XCTAssertEqual(app.commitEditedTake(draft), .heldForPaywall)
        XCTAssertTrue(try store.allTakes().isEmpty, "nothing may be written while held")
        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id, "the typed draft must be held, not dropped")
        XCTAssertTrue(app.ui.isPaywallPresented)

        app.subscription.forceStatusForTesting(.subscribed)
        app.resolvePendingEntitledSave()
        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id])
    }

    func testCommitEditedTake_entitled_saves() async throws {
        let (app, store) = await makeUnlocked(status: .subscribed)
        let draft = Take(blocks: [.textLine("an ordinary edit")])

        XCTAssertEqual(app.commitEditedTake(draft), .saved)
        XCTAssertEqual(try store.allTakes().map(\.plainText), ["an ordinary edit"])
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// Emptying a stored Take deletes it, and needs no entitlement: a lapsed user is not
    /// shown the paywall for throwing nothing away.
    func testCommitEditedTake_emptiedStoredTake_isDiscarded_evenWhenLapsed() async throws {
        let (app, store) = await makeUnlocked(status: .lapsed)
        let stored = Take(blocks: [.textLine("was here")])
        try store.upsert(stored)
        var emptied = stored
        emptied.blocks = [.textLine("   ")]

        XCTAssertEqual(app.commitEditedTake(emptied), .discarded)
        XCTAssertNil(try store.take(id: stored.id))
        XCTAssertFalse(app.ui.isPaywallPresented)
        XCTAssertNil(app.pendingEntitledSave)
    }

    /// A task keeps a Take with no prose alive.
    func testCommitEditedTake_taskWithNoProse_isSaved() async throws {
        let (app, store) = await makeUnlocked(status: .subscribed)
        let draft = Take(blocks: [.checkItem("")])

        XCTAssertEqual(app.commitEditedTake(draft), .saved)
        XCTAssertEqual(try store.allTakes().count, 1)
    }

    // MARK: - saveLockedCapture (direct coverage — 2026-07-02 audit follow-up)

    /// A locked AppModel with a pending locked-capture draft and injectable
    /// unlock, tracking whether the unlock (≈ the Face ID prompt) was invoked.
    private func makeLockedWithCapture(_ draft: Take, status: SubscriptionStatus)
        -> (app: AppModel, store: InMemoryTakeStore, unlockInvoked: () -> Bool) {
        let store = InMemoryTakeStore()
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(status)
        // The flag is read back on the main actor AFTER the async save completes,
        // so the cross-actor write is sequenced (the closure runs off-main).
        let box = LockedFlag()
        let app = AppModel(
            needsOnboarding: false,
            initialStore: InMemoryTakeStore(),
            session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: { box.set(); return try testUnlockKeys() },
            lockState: .locked,
            subscription: subscription
        )
        app.lockedCapture = draft
        return (app, store, { box.get() })
    }

    /// A blank locked capture is discarded WITHOUT ever prompting Face ID —
    /// the "tap-and-back-out never shows Face ID" contract.
    func testSaveLockedCapture_blankDraft_discardsWithoutUnlock() async throws {
        let blank = Take(blocks: [.text(TextBlock(text: ""))])
        let (app, store, unlockInvoked) = makeLockedWithCapture(blank, status: .subscribed)

        await app.saveLockedCapture()

        XCTAssertNil(app.lockedCapture)
        XCTAssertFalse(unlockInvoked(), "a blank discard must never prompt Face ID")
        XCTAssertEqual(app.lockState, .locked)
        XCTAssertTrue(try store.allTakes().isEmpty)
    }

    /// The happy path: typed draft → one unlock → saved to the real store.
    func testSaveLockedCapture_entitled_unlocksAndSaves() async throws {
        let draft = Take(blocks: [.textLine("typed while locked")])
        let (app, store, unlockInvoked) = makeLockedWithCapture(draft, status: .subscribed)

        await app.saveLockedCapture()

        XCTAssertTrue(unlockInvoked())
        XCTAssertEqual(app.lockState, .unlocked)
        XCTAssertNil(app.lockedCapture)
        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id])
    }

    /// Lapsed: the draft is HELD for the paywall (owner 2026-07-01 policy),
    /// not silently destroyed — then saved once the user subscribes.
    func testSaveLockedCapture_lapsed_holdsDraftForPaywall() async throws {
        let draft = Take(blocks: [.textLine("typed while locked")])
        let (app, store, _) = makeLockedWithCapture(draft, status: .lapsed)

        await app.saveLockedCapture()

        XCTAssertNil(app.lockedCapture)
        XCTAssertEqual(app.pendingEntitledSave?.id, draft.id,
                       "the typed draft must be held, not destroyed")
        XCTAssertTrue(try store.allTakes().isEmpty)

        app.subscription.forceStatusForTesting(.subscribed)
        app.resolvePendingEntitledSave()
        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id])
    }

    // MARK: - CaptureRouting hand-off (first coverage)

    func testCaptureURL_roundTripsEveryMode() {
        for mode in CaptureRouting.Mode.allCases {
            XCTAssertEqual(CaptureRouting.mode(from: CaptureRouting.captureURL(mode)), mode)
        }
    }

    func testPending_setReadClear_roundTrips() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: AppGroup.identifier))
        defer { CaptureRouting.clearPending(defaults: defaults) }

        let pending = CaptureRouting.Pending(mode: .obie, text: "dictated text")
        CaptureRouting.setPending(pending, defaults: defaults)
        XCTAssertEqual(CaptureRouting.pending(defaults: defaults), pending)

        CaptureRouting.clearPending(defaults: defaults)
        XCTAssertNil(CaptureRouting.pending(defaults: defaults))
    }

    func testPending_launcherWithoutText_readsBackNilText() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: AppGroup.identifier))
        defer { CaptureRouting.clearPending(defaults: defaults) }

        CaptureRouting.setPending(.init(mode: .text), defaults: defaults)
        let read = try XCTUnwrap(CaptureRouting.pending(defaults: defaults))
        XCTAssertEqual(read.mode, .text)
        XCTAssertNil(read.text)
    }
}
#endif
