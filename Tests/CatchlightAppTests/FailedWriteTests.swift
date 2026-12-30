//
//  FailedWriteTests.swift
//  CatchlightAppTests
//
//  A write or read the store refuses must never cost the user what they typed or
//  hand them an export they would trust as a backup. Two paths used to:
//  - an in-place edit whose save failed closed the editor and dropped the draft;
//  - an export whose read failed shared an empty file, including on the way to
//    Start over, where the footer calls exporting "the only way back".
//
//  iOS-only — gated on `canImport(Catchlight)`.
//

#if canImport(Catchlight)
import SwiftUI
import XCTest
@testable import Catchlight
@testable import CatchlightCore

/// Forwards to an `InMemoryTakeStore`, failing Take writes or reads on cue.
private final class RefusingStore: TakeStore {
    let base = InMemoryTakeStore()
    var refuseWrites = false
    /// Refuses only this Take's writes.
    var refusedID: UUID?
    var refuseReads = false
    struct Refused: Error {}
    func upsert(_ take: Take) throws {
        if refuseWrites || take.id == refusedID { throw Refused() }
        try base.upsert(take)
    }
    func allTakes() throws -> [Take] {
        if refuseReads { throw Refused() }
        return try base.allTakes()
    }
    func delete(id: UUID) throws { try base.delete(id: id) }
    func take(id: UUID) throws -> Take? { try base.take(id: id) }
    func takesModified(since date: Date?) throws -> [Take] { try base.takesModified(since: date) }
    func search(_ query: String) throws -> [Take] { try base.search(query) }
    func upsert(_ sequence: CatchlightSequence) throws { try base.upsert(sequence) }
    func sequence(id: UUID) throws -> CatchlightSequence? { try base.sequence(id: id) }
    func allSequences() throws -> [CatchlightSequence] { try base.allSequences() }
    func deleteSequence(id: UUID) throws { try base.deleteSequence(id: id) }
    func currentObie() throws -> Take? { try base.currentObie() }
    func setObie(id: UUID, replaceExisting: Bool) throws { try base.setObie(id: id, replaceExisting: replaceExisting) }
    func lastSyncDate() -> Date? { base.lastSyncDate() }
    func setLastSyncDate(_ date: Date) { base.setLastSyncDate(date) }
    func syncRecord(id: UUID) throws -> SyncRecord? { try base.syncRecord(id: id) }
    func setSyncRecord(_ record: SyncRecord?, id: UUID) throws { try base.setSyncRecord(record, id: id) }
    func applyRemote(_ take: Take) throws -> Bool { try base.applyRemote(take) }
    func release(id: UUID, ifNotModifiedAfter cutoff: Date) throws -> Bool { try base.release(id: id, ifNotModifiedAfter: cutoff) }
    func tombstones() throws -> [Tombstone] { try base.tombstones() }
    func purgeTombstones(ids: [UUID]) throws { try base.purgeTombstones(ids: ids) }
}

@MainActor
final class FailedWriteTests: XCTestCase {

    private var conflictDirectory: URL!

    override func setUp() {
        super.setUp()
        conflictDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FailedWriteTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: conflictDirectory)
        super.tearDown()
    }

    /// An unlocked, onboarded, entitled AppModel over `store`, its conflict queue kept in
    /// this test's directory.
    private func makeUnlocked(_ store: RefusingStore) async -> AppModel {
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(.subscribed)
        let app = AppModel(
            needsOnboarding: false,
            initialStore: InMemoryTakeStore(),
            session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: { KeyHierarchy(masterKeyBytes: Data(repeating: 7, count: 32)) },
            lockState: .locked,
            subscription: subscription,
            conflictDirectory: conflictDirectory
        )
        await app.attemptUnlock()
        XCTAssertEqual(app.lockState, .unlocked)
        return app
    }

    // MARK: - Saving an in-place edit

    func testCommitEditedTake_refusedWrite_reportsFailed_andLeavesTheStoredTakeAlone() async throws {
        let store = RefusingStore()
        let stored = Take(blocks: [.textLine("before the edit")])
        try store.upsert(stored)
        let app = await makeUnlocked(store)
        var draft = stored
        draft.blocks = [.textLine("typed, then the save failed")]

        store.refuseWrites = true
        XCTAssertEqual(app.commitEditedTake(draft), .failed,
                       "a refused write must not be reported as saved, or the editor closes on the typing")
        XCTAssertEqual(try store.take(id: stored.id)?.plainText, "before the edit")
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
    }

    func testCommitEditedTake_writeAccepted_isSaved() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let draft = Take(blocks: [.textLine("an ordinary edit")])

        XCTAssertEqual(app.commitEditedTake(draft), .saved)
        XCTAssertEqual(try store.allTakes().map(\.plainText), ["an ordinary edit"])
    }

    /// The editor was open when a conflict arrived for its Take, so the edit is kept as a new
    /// Take. If that write is refused too, the editor must stay open on the typing, and the
    /// strip must not claim the edit was kept.
    func testCommitEditedTake_onAHeldTake_refusedCopy_reportsFailed() async throws {
        let store = RefusingStore()
        let stored = Take(blocks: [.textLine("original")])
        try store.upsert(stored)
        let app = await makeUnlocked(store)
        app.conflictQueue.enqueue([(local: stored, remote: Take(id: stored.id, blocks: [.textLine("from the other device")]))])
        var draft = stored
        draft.blocks = [.textLine("typed before the conflict arrived")]

        store.refuseWrites = true
        XCTAssertEqual(app.commitEditedTake(draft), .failed)
        XCTAssertEqual(try store.allTakes().map(\.plainText), ["original"])
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
    }

    // MARK: - A draft held for the paywall, and a capture typed while locked

    /// The user typed, hit the paywall, subscribed, and then the store refused the write.
    /// The typing goes back into the timeline's editor instead of being dropped with the
    /// paywall.
    func testPaywallHeldDraft_refusedSave_goesBackToTheEditor() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let draft = Take(blocks: [.textLine("typed when the trial had run out")])
        app.holdDraftForPaywall(draft)
        app.ui.isStoryboardPresented = true     // the edit came from the Storyboard

        store.refuseWrites = true
        app.resolvePendingEntitledSave()

        XCTAssertFalse(app.ui.isStoryboardPresented,
                       "the editor the draft goes back to must not sit hidden under the Storyboard")

        XCTAssertEqual(app.ui.pendingInlineNewTake?.id, draft.id,
                       "a held draft whose save failed must be handed back, not dropped")
        XCTAssertEqual(app.ui.pendingInlineNewTake?.plainText, "typed when the trial had run out")
        XCTAssertTrue(try store.allTakes().isEmpty)
        XCTAssertNil(app.pendingEntitledSave)
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
    }

    func testPaywallHeldDraft_acceptedSave_isSaved_andNothingIsHandedBack() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let draft = Take(blocks: [.textLine("typed when the trial had run out")])
        app.holdDraftForPaywall(draft)

        app.resolvePendingEntitledSave()

        XCTAssertEqual(try store.allTakes().map(\.id), [draft.id])
        XCTAssertNil(app.ui.pendingInlineNewTake)
    }

    /// Two drafts held for the paywall and both saves refused: the second waits its turn for
    /// the editor instead of taking the first one's place.
    func testTwoPaywallHeldDrafts_refusedSaves_bothComeBackToTheEditor() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        app.holdDraftForPaywall(Take(blocks: [.textLine("first draft")]))
        app.holdDraftForPaywall(Take(blocks: [.textLine("second draft")]))
        store.refuseWrites = true
        app.resolvePendingEntitledSave()
        let window = try host(DailiesView().environment(app.dailiesVM), app)
        defer { close(window) }

        try await wait("the first draft is in the editor") { shows("first draft", in: window) }
        store.refuseWrites = false
        app.ui.commitInlineEdit?()
        try await wait("the second draft follows it") { shows("second draft", in: window) }
        app.ui.commitInlineEdit?()

        XCTAssertEqual(Set(try store.allTakes().map(\.plainText)), ["first draft", "second draft"])
    }

    /// The app locks with one refused draft in the editor and another waiting behind it, and
    /// the store accepts writes again: neither goes with the timeline.
    func testLockWithADraftWaitingBehindTheEditor_keepsBoth() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        app.holdDraftForPaywall(Take(blocks: [.textLine("first draft")]))
        app.holdDraftForPaywall(Take(blocks: [.textLine("second draft")]))
        store.refuseWrites = true
        app.resolvePendingEntitledSave()
        let window = try host(DailiesView().environment(app.dailiesVM), app)
        defer { close(window) }
        try await wait("the first draft is in the editor") { shows("first draft", in: window) }

        store.refuseWrites = false
        app.relock()
        XCTAssertFalse(readable("second draft", in: app), "the waiting draft is readable while locked")
        await app.attemptUnlock()

        XCTAssertEqual(Set(try store.allTakes().map(\.plainText)), ["first draft", "second draft"])
    }

    /// Typed on the lock screen, unlocked, and the store refused the write. The unlocked app
    /// shows the timeline, so that is where the typing has to be, ready to save again.
    func testLockedCapture_refusedSave_isOnScreen_andCanBeSavedAgain() async throws {
        let store = RefusingStore()
        store.refuseWrites = true
        let app = makeLocked(store)
        app.lockedCapture = Take(blocks: [.textLine(captured)])
        let window = try host(RootView(), app)
        defer { close(window) }
        try await wait("the capture editor shows the typing") { shows(captured, in: window) }

        await app.saveLockedCapture()
        XCTAssertEqual(app.lockState, .unlocked)
        try await Task.sleep(for: .seconds(2))      // past the crossfade from the lock screen

        XCTAssertTrue(shows(captured, in: window), "the typing is not on screen after the refused save")
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")

        store.refuseWrites = false
        app.ui.commitInlineEdit?()                  // what tapping away runs
        XCTAssertEqual(try store.allTakes().map(\.plainText), [captured])
    }

    /// The same refused capture, and then the app locks: it can't be read until the unlock,
    /// which saves it.
    func testLockedCapture_refusedSave_isNotReadableAtTheNextLock() async throws {
        let store = RefusingStore()
        store.refuseWrites = true
        let app = makeLocked(store)
        app.lockedCapture = Take(blocks: [.textLine(captured)])
        let window = try host(RootView(), app)
        defer { close(window) }
        try await wait("the capture editor shows the typing") { shows(captured, in: window) }
        XCTAssertTrue(readable(captured, in: app), "the check can't see readable text, so the test proves nothing")
        await app.saveLockedCapture()
        try await Task.sleep(for: .seconds(2))

        app.relock()
        try await Task.sleep(for: .seconds(2))

        XCTAssertFalse(readable(captured, in: app), "the capture is readable while locked")
        XCTAssertFalse(shows(captured, in: window), "the capture is on screen while locked")

        store.refuseWrites = false
        await app.attemptUnlock()
        XCTAssertEqual(try store.allTakes().map(\.plainText), [captured])
    }

    /// The refused capture is back in the editor with its Focus row open, which holds its own
    /// copy of the draft. The lock closes the row, so that copy can't be read either.
    func testLockWithTheFocusRowOpen_leavesNoReadableCopy() async throws {
        let store = RefusingStore()
        store.refuseWrites = true
        let app = makeLocked(store)
        let draft = Take(blocks: [.textLine(captured)])
        app.lockedCapture = draft
        let window = try host(RootView(), app)
        defer { close(window) }
        await app.saveLockedCapture()
        try await wait("the capture is in the timeline's editor") { app.ui.editingTakeID == draft.id }
        app.ui.openFocusRow(for: draft, showsCard: false)      // what tapping the editor's Iris runs
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(app.ui.isFocusRowPresented)

        app.relock()
        try await Task.sleep(for: .seconds(1))

        XCTAssertFalse(readable(captured, in: app), "the Focus row's copy is readable while locked")
        XCTAssertFalse(shows(captured, in: window), "the capture is on screen while locked")
        store.refuseWrites = false
        await app.attemptUnlock()
        XCTAssertFalse(app.ui.isFocusRowPresented, "the row came back with the old text")
        XCTAssertEqual(try store.allTakes().map(\.plainText), [captured])
    }

    /// One held draft is refused and the next is saved. The save reloads the timeline, which
    /// must not take down the notice saying why the first is back in the editor.
    func testARefusedDraftThenASavedOne_keepsTheSaveNotice() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let refused = Take(blocks: [.textLine("first draft")])
        store.refusedID = refused.id
        app.holdDraftForPaywall(refused)
        app.holdDraftForPaywall(Take(blocks: [.textLine("second draft")]))

        app.resolvePendingEntitledSave()

        XCTAssertEqual(try store.allTakes().map(\.plainText), ["second draft"])
        XCTAssertEqual(app.ui.pendingInlineNewTake?.id, refused.id)
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
    }

    /// The same at an unlock, for edits held across the lock.
    func testARefusedEditThenASavedOne_atTheUnlock_keepsTheSaveNotice() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let refused = Take(blocks: [.textLine("first draft")])
        store.refuseWrites = true
        app.ui.commitInlineEdit = {
            _ = app.commitEditedTake(refused)
            _ = app.commitEditedTake(Take(blocks: [.textLine("second draft")]))
        }
        app.relock()
        app.ui.commitInlineEdit = nil
        store.refuseWrites = false
        store.refusedID = refused.id

        await app.attemptUnlock()

        XCTAssertEqual(try store.allTakes().map(\.plainText), ["second draft"])
        XCTAssertEqual(app.ui.pendingInlineNewTake?.id, refused.id)
        XCTAssertEqual(app.dailiesVM.lastError, "Couldn't save that Take.")
    }

    /// Several New Takes arriving behind an edit that won't save leave one blank Take waiting,
    /// not a queue of them.
    func testRepeatedNewTakes_leaveOneBlankWaiting() async throws {
        let app = await makeUnlocked(RefusingStore())
        let typed = Take(blocks: [.textLine("typed")])
        let latest = Take(blocks: [.textLine("")])
        app.openAfterCurrentEdit(typed)
        app.openAfterCurrentEdit(Take(blocks: [.textLine("")]))
        app.openAfterCurrentEdit(latest)

        XCTAssertEqual(app.nextForEditor()?.id, latest.id)
        XCTAssertEqual(app.nextForEditor()?.id, typed.id)
        XCTAssertNil(app.nextForEditor())
    }

    /// The lock comes before any editor has opened the typing that was handed back.
    func testLockBeforeTheEditorOpens_sealsWhatWasHandedBack() async throws {
        let store = RefusingStore()
        store.refuseWrites = true
        let app = makeLocked(store)
        app.lockedCapture = Take(blocks: [.textLine(captured)])
        await app.saveLockedCapture()

        app.relock()

        XCTAssertFalse(readable(captured, in: app), "the capture is readable while locked")
        store.refuseWrites = false
        await app.attemptUnlock()
        XCTAssertEqual(try store.allTakes().map(\.plainText), [captured])
    }

    /// An edit is held across the lock, and a capture typed on the lock screen is refused too.
    /// Neither takes the other's place, however many locks follow.
    func testAHeldEditAndARefusedCapture_areBothKept() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        store.refuseWrites = true
        app.ui.commitInlineEdit = { _ = app.commitEditedTake(Take(blocks: [.textLine("edited before the lock")])) }
        app.relock()
        app.ui.commitInlineEdit = nil               // the editor goes with the timeline
        app.lockedCapture = Take(blocks: [.textLine(captured)])
        await app.saveLockedCapture()
        app.relock()
        XCTAssertFalse(readable(captured, in: app), "the capture is readable while locked")
        XCTAssertFalse(readable("edited before the lock", in: app), "the edit is readable while locked")

        store.refuseWrites = false
        await app.attemptUnlock()

        XCTAssertEqual(Set(try store.allTakes().map(\.plainText)), ["edited before the lock", captured])
    }

    /// A widget's New Take arrives while another Take is open in the editor: the open one is
    /// saved, not replaced.
    func testANewTakeArrivingMidEdit_savesTheOpenOneFirst() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let window = try host(DailiesView().environment(app.dailiesVM), app)
        defer { close(window) }
        app.ui.pendingInlineNewTake = Take(blocks: [.textLine("half typed")])
        try await wait("the first Take is in the editor") { shows("half typed", in: window) }

        let newTake = Take(blocks: [.textLine("")])
        app.ui.pendingInlineNewTake = newTake
        try await wait("the new Take is in the editor") { app.ui.editingTakeID == newTake.id }

        XCTAssertEqual(try store.allTakes().map(\.plainText), ["half typed"])
    }

    /// As above, but the save is refused: the typing keeps the editor.
    func testANewTakeArrivingMidEdit_refusedSave_keepsTheTyping() async throws {
        let store = RefusingStore()
        let app = await makeUnlocked(store)
        let window = try host(DailiesView().environment(app.dailiesVM), app)
        defer { close(window) }
        app.ui.pendingInlineNewTake = Take(blocks: [.textLine("half typed")])
        try await wait("the first Take is in the editor") { shows("half typed", in: window) }

        store.refuseWrites = true
        app.ui.pendingInlineNewTake = Take(blocks: [.textLine("")])
        try await wait("the new Take was picked up") { app.ui.pendingInlineNewTake == nil }
        try await Task.sleep(for: .seconds(1))

        XCTAssertTrue(shows("half typed", in: window), "the typing was replaced by an empty Take")
    }

    // MARK: Helpers

    private let captured = "typed on the lock screen"

    private func makeLocked(_ store: RefusingStore) -> AppModel {
        let subscription = SubscriptionManager()
        subscription.forceStatusForTesting(.subscribed)
        return AppModel(
            needsOnboarding: false, initialStore: InMemoryTakeStore(), session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: { KeyHierarchy(masterKeyBytes: Data(repeating: 7, count: 32)) },
            lockState: .locked, subscription: subscription, conflictDirectory: conflictDirectory)
    }

    private func host(_ view: some View, _ app: AppModel) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view
            .environment(app).environment(app.ui).environment(app.conflictQueue))
        window.makeKeyAndVisible()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Whether an editor in `window` holds `text`.
    private func shows(_ text: String, in view: UIView) -> Bool {
        if let editor = view as? UITextView, editor.text.contains(text) { return true }
        return view.subviews.contains { shows(text, in: $0) }
    }

    /// Whether `text` can be read anywhere in the app's model.
    private func readable(_ text: String, in app: AppModel) -> Bool {
        var dumped = ""
        dump(app, to: &dumped)
        return dumped.contains(text)
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    // MARK: - Reading the Takes for an export

    func testTakesForExport_unreadableStore_givesNothingToExport_andSaysSo() async throws {
        let store = RefusingStore()
        try store.upsert(Take(blocks: [.textLine("a Take the user means to keep")]))
        let app = await makeUnlocked(store)

        store.refuseReads = true
        XCTAssertNil(app.dailiesVM.takesForExport(),
                     "an unreadable store must not become an empty export the user trusts as a backup")
        XCTAssertEqual(app.dailiesVM.lastError,
                       "Your Takes couldn't be read, so nothing was exported. Don't start over until an export works.")
    }

    func testTakesForExport_readableStore_givesEveryTake() async throws {
        let store = RefusingStore()
        try store.upsert(Take(createdAt: Date(timeIntervalSince1970: 1), blocks: [.textLine("first")]))
        try store.upsert(Take(createdAt: Date(timeIntervalSince1970: 2), blocks: [.textLine("second")]))
        let app = await makeUnlocked(store)

        XCTAssertEqual(app.dailiesVM.takesForExport()?.map(\.plainText), ["first", "second"])
        XCTAssertNil(app.dailiesVM.lastError)
    }
}
#endif
