//
//  DailiesViewModel.swift
//  Catchlight (iOS app target) — Phase 6 UI
//
//  Owns the Dailies timeline: the full list of Takes, the current Obie, and the
//  add/edit/delete/toggle operations. Uses @Observable (iOS 17+) — NOT
//  ObservableObject — per the Phase 6 architecture decision. Talks only to the
//  CatchlightCore.TakeStore protocol, so it is identical whether the concrete store
//  is EncryptedTakeStore (production) or InMemoryTakeStore (previews, UI tests, and
//  the placeholder while locked or before onboarding).
//

import Foundation
import Observation
import CatchlightCore

@Observable
final class DailiesViewModel {
    /// All non-Obie Takes, newest first (the timeline reads top-down, most recent
    /// at the top beneath the pinned Obie).
    private(set) var takes: [Take] = [] { didSet { refreshAnyAlerting() } }
    /// The single current Obie, pinned at the top of the list (nil if none).
    private(set) var obie: Take? { didSet { refreshAnyAlerting() } }
    /// Whether any Take, the Obie included, has a reminder set to alert. Kept here rather
    /// than computed in the view, so the timeline doesn't walk every Take on each render.
    private(set) var anyAlertingReminder = false

    private func refreshAnyAlerting() {
        let now = ReminderScheduler.anyAlerting(takes + (obie.map { [$0] } ?? []))
        if now != anyAlertingReminder { anyAlertingReminder = now }
    }
    /// Surfaced to the UI when a store operation fails; views may show a quiet note. Each
    /// non-nil value is also recorded to the content-free diagnostics log so it shows
    /// in Notice History and the export. These messages are static/generic — no Take content.
    private(set) var lastError: String?

    /// Show a storage notice in the strip and record it, with its reference code, to the log.
    private func report(_ notice: Notice) {
        lastError = notice.message
        DiagnosticsLog.shared.record(notice)
    }

    /// A failed write, said as what it was: a Take waiting for a conflict choice refuses every
    /// change (`ConflictHoldingStore`), which is not a storage fault.
    private func report(_ notice: Notice, for error: Error) {
        report(error is TakeHeldForConflict ? .takeAwaitingConflict : notice)
    }

    /// As `report(_:for:)`, for making `id` the Obie: refused because the CURRENT Obie is
    /// waiting for a conflict choice, which is said as such.
    private func reportObie(_ notice: Notice, for error: Error, making id: UUID) {
        if let held = error as? TakeHeldForConflict, held.id != id {
            report(.obieAwaitingConflict)
        } else {
            report(notice, for: error)
        }
    }

    /// Whether a Take is waiting for a conflict choice (`ConflictHoldingStore`).
    func isHeld(_ id: UUID) -> Bool {
        (store as? ConflictHoldingStore)?.isHeld(id) ?? false
    }

    /// The Take whose LAST outstanding item was just ticked, while it still carries a live
    /// reminder (owner 2026-08-11). Drives the "All tasks done. Stop reminding?" strip.
    ///
    /// A prompt rather than an automatic silencing, because finishing the subtasks says nothing
    /// about whether a Take's NOTE still needs its nudge — that is the user's call
    /// ([[catchlight-user-decides-principle]]). nil whenever there is nothing to ask.
    private(set) var tasksCompletedTakeID: UUID?

    /// A success moment the timeline should ask for an App Store rating after, once
    /// nothing is open on top of it (`RatingPrompt`). nil when there is nothing to ask.
    private(set) var pendingRatingMoment: RatingMoment?
    let ratingLedger: RatingPromptLedger

    /// The store every edit here goes through. In the app it is a `ConflictHoldingStore`,
    /// which refuses writes to a Take waiting for a conflict choice.
    let store: TakeStore

    /// The same store without the conflict hold, for the conflict choice itself
    /// (`ConflictQueue.resolve`, Task 6.15): choosing a version is the one write a held Take
    /// is waiting for.
    var conflictChoiceStore: TakeStore { (store as? ConflictHoldingStore)?.base ?? store }

    /// Task 6.19 — Spotlight surface. Injected so previews and tests can opt out
    /// of indexing (NoopSpotlightIndexer); production uses CoreSpotlightIndexer
    /// from Wiring. Every create/update goes through `save(_:)` and every
    /// delete through `delete(_:)`, so wiring at the VM level covers all paths.
    private let spotlight: SpotlightIndexing

    /// Local-notification scheduling (2026-06-10). Previously NOTHING invoked
    /// ReminderScheduler's schedule/cancel paths — a Take shaped into a
    /// Reminder showed its date label and no notification ever fired. Every
    /// save reconciles the pending request with the Take's current
    /// `timeReminder`; deletes cancel it. (Sync-applied writes go straight to
    /// the store and are reconciled when they next pass through this VM —
    /// acknowledged v1.0 limitation.)
    private let reminders: ReminderScheduler
    private var didRequestNotificationAuth = false

    /// Called after a USER-initiated local mutation (save / delete / import / Obie) so
    /// the app can push it promptly (owner 2026-07-02). NOT fired by sync-applied writes
    /// or `reload()`, so it can't loop with an inbound sync. Wired by `AppModel.rebind`.
    var onLocalChange: (() -> Void)?

    /// Fire the local-change hook (nil-safe).
    private func notifyLocalChange() { onLocalChange?() }

    /// - Parameter notificationAuthPreflighted: TEST SEAM ONLY. When true the VM
    ///   starts as if the one-time notification-auth request has already run, so
    ///   `reconcileNotification` takes its deterministic SYNCHRONOUS scheduling
    ///   branch instead of spawning the first-reminder `Task { await
    ///   requestAuthorization() }`. Defaults to false — production is unchanged
    ///   (the app still asks for auth on the user's first reminder). Tests set it
    ///   true so scheduling is observable in-line and no deferred Task outlives the
    ///   test (the async branch wedged the 18.5 sim's runner — 2026-07-02).
    init(store: TakeStore,
         spotlight: SpotlightIndexing = NoopSpotlightIndexer(),
         reminders: ReminderScheduler = ReminderScheduler(),
         notificationAuthPreflighted: Bool = false,
         ratingLedger: RatingPromptLedger = RatingPromptLedger()) {
        self.store = store
        self.ratingLedger = ratingLedger
        self.spotlight = spotlight
        self.reminders = reminders
        self.didRequestNotificationAuth = notificationAuthPreflighted
        reload()
    }

    /// Reconcile the OS notification request with the Take's current state.
    /// Cancel-then-schedule by the Take's UUID (the notification identifier),
    /// so a removed reminder cancels and an added/changed one re-registers.
    /// First-ever schedule requests authorization (§8.3: ask when the user
    /// adds their first reminder, not at launch).
    private func reconcileNotification(for take: Take) {
        reminders.cancelReminder(identifier: take.id.uuidString)   // clears time + #loc ids
        // A Take may carry a "when", a "where", or both — schedule whichever it has.
        guard take.timeReminder != nil || take.locationReminder != nil else { return }
        if !didRequestNotificationAuth {
            didRequestNotificationAuth = true
            let reminders = self.reminders
            let snapshot = take
            Task {
                _ = await reminders.requestAuthorization()
                reminders.scheduleReminder(for: snapshot)
                reminders.scheduleLocationReminder(for: snapshot)
            }
        } else {
            reminders.scheduleReminder(for: take)
            reminders.scheduleLocationReminder(for: take)
        }
    }

    // MARK: - Loading

    /// - Parameter keepingNotice: leave a notice already up where it is. The timeline's own
    ///   appearance passes true: a save refused during the unlock is reported just before the
    ///   timeline appears, and clearing it there meant nobody saw it.
    func reload(keepingNotice: Bool = false) {
        do {
            let all = try store.allTakes()
            obie = all.first { $0.isObie }
            takes = all
                .filter { !$0.isObie }
                // Newest first; id as a DETERMINISTIC tie-break — createdAt is
                // millisecond-truncated, so same-instant creations can tie, and
                // Swift's sort is not stable (tied rows would shuffle between
                // reloads).
                .sorted {
                    if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                    return $0.id.uuidString > $1.id.uuidString
                }
            pruneExpandedTakeIDs(live: Set(all.map(\.id)))
            if !keepingNotice && !keepsNotices { lastError = nil }
        } catch {
            report(.loadFailed)
        }
    }

    @ObservationIgnored private var keepsNotices = false

    /// Save several drafts without one's success clearing the notice another's failure put up.
    func keepingNotices(_ saves: () -> Void) {
        keepsNotices = true
        defer { keepsNotices = false }
        saves()
    }

    /// Raise the "All tasks done. Stop reminding?" prompt.
    ///
    /// CALLED ON THE TICK, not from `save` (owner 2026-08-11, and his diagnosis). It used to be a
    /// side effect of saving, which meant it fired during `saveInlineEdit` — the same instant the
    /// editor tears down, the keyboard drops and `endEditingInPlace` runs. Asking SwiftUI to
    /// present an alert into that teardown is the leading suspect for why the alert never
    /// appeared, and ticking a box is in any case the moment the user actually did something.
    ///
    /// The caller supplies the TRANSITION (it observes the draft going complete), so this only
    /// has to judge whether the prompt is worth showing at all:
    ///   • it carries a time reminder whose alarm is on and which isn't already settled,
    ///   • the reminder would actually still FIRE — `hasNothingOutstanding` already suppresses
    ///     a one-shot on a pure checklist, and asking about a reminder that will never sound
    ///     again is noise,
    ///   • …which means the prompt is offered exactly where the lever is missing: a repeating
    ///     series, or a Take whose note still matters.
    func noteTasksCompleted(_ take: Take) {
        guard take.isTask, take.isComplete,
              let reminder = take.timeReminder,
              reminder.alarmEnabled, !reminder.isDone,
              !ReminderScheduler.hasNothingOutstanding(take, reminder: reminder) else { return }
        tasksCompletedTakeID = take.id
    }

    /// REMOVE the prompted Take's reminder — the in-app twin of the "Stop reminding"
    /// notification action.
    ///
    /// Removes it outright rather than muting it (owner 2026-08-13). The first cut set
    /// `alarmEnabled = false`, which keeps the reminder and its date on the card with a
    /// crossed-out bell — "that isn't removing the reminder, it's removing the alert". A
    /// finished Take should not go on carrying a due date nobody is waiting for.
    ///
    /// `save` reconciles notifications, so clearing the reminder cancels every pending alarm it
    /// owned, the recurring window included. The Take itself is untouched: this is not a delete.
    func stopRemindingForCompletedTake() {
        guard let id = tasksCompletedTakeID else { return }
        tasksCompletedTakeID = nil
        guard var updated = try? store.take(id: id), updated.timeReminder != nil else { return }
        updated.timeReminder = nil
        save(updated)
    }

    func clearTasksCompletedNotice() { tasksCompletedTakeID = nil }

    func clearRatingMoment() { pendingRatingMoment = nil }

    /// Note a rating moment made by a user's save. `previous` is the stored Take before it.
    private func noteRatingMoment(previous: Take?, updated: Take) {
        let created = takes.map(\.createdAt) + [obie?.createdAt].compactMap { $0 }
        if let moment = RatingPrompt.moment(previous: previous, updated: updated,
                                            allCreatedAt: created,
                                            firstLaunch: ratingLedger.firstLaunch) {
            pendingRatingMoment = moment
        } else if pendingRatingMoment == .checklistFinished, updated.isTask, !updated.isComplete {
            // Un-ticked again before the ask: the moment has passed.
            pendingRatingMoment = nil
        }
    }

    /// Forget "Expand Take" overrides for Takes that no longer exist (owner 2026-08-11).
    ///
    /// The overrides live in UserDefaults keyed by Take id, so without this a delete would
    /// strand its id there forever and a long-lived device would accumulate ghosts — and a
    /// recycled id (a restore from an export) would come back mysteriously expanded. Runs on
    /// every reload, which is cheap: it's a set intersection over a handful of ids, and it
    /// writes ONLY when something actually changed, so it can't churn the defaults or thrash
    /// the views observing that key.
    private func pruneExpandedTakeIDs(live: Set<UUID>) {
        let key = SettingsViewModel.ExpandedTakes.defaultsKey
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        guard !raw.isEmpty,
              let pruned = SettingsViewModel.ExpandedTakes.pruned(raw, keeping: live) else { return }
        UserDefaults.standard.set(pruned, forKey: key)
    }

    /// True when the store holds nothing at all — drives the first-launch empty state.
    var isEmpty: Bool { obie == nil && takes.isEmpty }

    /// Clear the last storage error string (Task 3.9). Called by the error strip's
    /// Dismiss button and by the 5-second auto-dismiss timer. A no-op if no error
    /// is currently surfaced.
    func clearError() { lastError = nil }

    /// Surface a storage failure that happened outside this view model (e.g. a
    /// conflict resolution writing through the shared store). Routes through the
    /// same non-blocking strip as the VM's own errors.
    func reportStorageError(_ notice: Notice) { report(notice) }

    // MARK: - Create / edit

    /// Create a fresh, blank Note Take and return it so the caller can open the
    /// edit surface on it immediately. NOT persisted (2026-06-10): the editor
    /// saves on dismiss, and a blank dismissed Take is discarded — previously the
    /// blank row was written to the store before any typing, so cancelling left a
    /// permanent "Untitled Take" with no way to remove it.
    @discardableResult
    func createTake() -> Take {
        var take = Take()
        take.normaliseActivityFloor()
        return take
    }

    /// Every Take, for an export, or nil (with the notice up) when the store can't be read.
    /// Never an empty list in place of a failure: an empty export the user trusts as a backup
    /// is worse than none, above all on the way to Start over, where exporting is the only
    /// way back. The three export buttons (Settings, Start over, the missing-phrase banner)
    /// all read through here.
    func takesForExport() -> [Take]? {
        do {
            return try store.allTakes()
        } catch {
            report(.exportFailed)
            return nil
        }
    }

    /// Persist edits to an existing Take (or a new one). Bumps `modifiedAt` and
    /// clears the seed flag on first edit (UX §12).
    ///
    /// A SAVE THAT CHANGES NOTHING IS NOT A SAVE (2026-09-03). Every commit route
    /// funnels here, and `saveInlineEdit` tests only whether the Take is BLANK — never
    /// whether anything changed — so opening a Take to read it and tapping away wrote a
    /// new `modifiedAt`. That desynchronised the Take from its cloud copy, and the next
    /// pull raised "N Takes changed on another device" over two versions with identical
    /// text, offering to delete one of them. Owner-reported: two Takes he had only looked
    /// at while counting them.
    ///
    /// `modifiedAt` and `isSeeded` are neutralised for the comparison. Both are things
    /// THIS method sets, so including them would make every save differ from its stored
    /// copy and the check could never fire. Neutralising `isSeeded` also keeps the "clears
    /// on first edit" semantics exact: merely opening a seeded Take is not a first edit, so
    /// the flag stays until something genuinely changes.
    ///
    /// The early return skips the write entirely — not just the bump — because an identical
    /// row rewritten costs a re-seal, a Spotlight re-index, a notification reconcile, a
    /// timeline reload and a sync trigger, all to store bytes that were already there.
    ///
    /// AN OBIE WHILE THE OBIE IS HELD (owner 2026-10-07). Saving a Take as the Obie demotes the
    /// current one, which is a write to it; if that Take is waiting for a conflict choice the
    /// store refuses. The text must never be lost to that, so the Take is saved without the
    /// Obie designation and the user is told.
    ///
    /// - Returns: whether the Take is in the store as asked (or was already), so a caller that
    ///   clears a queue only after a save can tell.
    @discardableResult
    func save(_ take: Take) -> Bool {
        var updated = take
        if updated.isSeeded { updated.isSeeded = false }
        updated.normaliseActivityFloor()
        let stored = try? store.take(id: updated.id)
        if let stored {
            var candidate = updated
            candidate.modifiedAt = stored.modifiedAt
            candidate.isSeeded = stored.isSeeded
            if candidate == stored { return true }
        }
        // Strictly after the stored version's stamp, whatever the clock says, or an edit
        // stamped no later than the version already pushed never syncs (Core's markModified).
        // From whichever is later: the editor's copy can be older than what is stored, when a
        // sync applied another device's newer version while the Take was open.
        if let stored { updated.modifiedAt = max(updated.modifiedAt, stored.modifiedAt) }
        updated.markModified()
        var notObie = false
        do {
            do {
                try store.upsert(updated)
            } catch let held as TakeHeldForConflict where held.id != updated.id && updated.isObie {
                updated.isObie = false
                try store.upsert(updated)
                notObie = true
            }
            DiagnosticsLog.shared.record(.takeSaved)
            // Spotlight (Task 6.19) — re-index every save (covers both create
            // and update paths since both funnel here). Fire-and-forget; the
            // store write is the authoritative outcome.
            spotlight.index(updated)
            reconcileNotification(for: updated)
            reload()
            noteRatingMoment(previous: stored, updated: updated)
            notifyLocalChange()
            if notObie { report(.savedNotAsObie) }
            return true
        } catch {
            report(.saveFailed, for: error)
            return false
        }
    }

    /// Move a Take to `destination` in the MANUAL arrangement and persist it.
    ///
    /// `destination` is an index into the canonical oldest-first arrangement WITHOUT the
    /// moved Take — see `ManualOrder.reorder`, which owns the arithmetic and normally
    /// hands back a single Take to write.
    ///
    /// DELIBERATELY NOT `save(_:)`. That path clears `isSeeded`, re-indexes Spotlight and
    /// reconciles the OS notification, and a drag has changed none of those things: the
    /// content, the reminder and the Take's status as a seed are all untouched. It does
    /// bump `modifiedAt`, which is not optional — the sync engine pushes on the watermark,
    /// so an unbumped reorder would simply never leave the device.
    func moveTake(_ id: UUID, to destination: Int) {
        let values = ManualOrder.reorder(takes, moving: id, to: destination)
        guard !values.isEmpty else { return }   // dropped where it started
        // All or nothing: a renumber that would touch a Take waiting for a conflict choice is
        // refused before anything is written, so the arrangement never half-applies.
        if values.contains(where: { isHeld($0.0) }) {
            reload()   // first: a successful reload clears the strip
            report(.takeAwaitingConflict)
            return
        }
        do {
            for (takeID, order) in values {
                guard var take = takes.first(where: { $0.id == takeID }), take.manualOrder != order else { continue }
                take.manualOrder = order
                take.markModified()
                try store.upsert(take)
            }
            DiagnosticsLog.shared.record(.timelineReordered)
            reload()
            notifyLocalChange()
        } catch {
            reload()   // the arrangement on screen may be half-applied — resync from the store
            report(.reorderFailed, for: error)   // after: a successful reload clears the strip
        }
    }

    /// Like `save`, but reflects the edit IN PLACE (no full `reload()`), so a swipe action
    /// re-renders just that one row instead of rebuilding + re-sorting the whole timeline —
    /// the source of the swipe "jank" (owner 2026-06-27). Safe ONLY when the edit doesn't
    /// change the Take's sort position or Obie membership (true for mark-done: `createdAt`
    /// is untouched and `isObie` isn't changed). Falls back to `reload()` if the Take isn't
    /// already on screen.
    private func saveInPlace(_ take: Take) {
        var updated = take
        updated.markModified()
        if updated.isSeeded { updated.isSeeded = false }
        updated.normaliseActivityFloor()
        let previous = obie?.id == updated.id ? obie : takes.first { $0.id == updated.id }
        do {
            try store.upsert(updated)
            spotlight.index(updated)
            reconcileNotification(for: updated)
            defer { if let previous { noteRatingMoment(previous: previous, updated: updated) } }
            if obie?.id == updated.id {
                obie = updated
            } else if let i = takes.firstIndex(where: { $0.id == updated.id }) {
                takes[i] = updated
            } else {
                reload()
            }
            notifyLocalChange()
        } catch {
            report(.saveInPlaceFailed, for: error)
        }
    }

    /// Bulk-insert imported Takes (owner 2026-06-22). Unlike `save`, this does NOT
    /// bump `modifiedAt` — the importer set `createdAt`/`modifiedAt` from the file so
    /// the note slots into the timeline by when it was written — and it reloads ONCE
    /// for the whole batch. Returns how many were inserted. New ids ⇒ never overwrites
    /// existing Takes; the next sync pass pushes them out like any local edit.
    @discardableResult
    func importTakes(_ takes: [Take]) -> Int {
        var inserted = 0
        for take in takes {
            var t = take
            t.normaliseActivityFloor()
            do {
                try store.upsert(t)
                spotlight.index(t)
                inserted += 1
            } catch {
                report(.importFailed, for: error)
            }
        }
        if inserted > 0 { reload(); notifyLocalChange() }
        return inserted
    }

    func delete(_ take: Take) {
        do {
            try store.delete(id: take.id)
            DiagnosticsLog.shared.record(.takeDeleted)
            // Spotlight (Task 6.19) — drop the item from the OS index so a
            // deleted Take can't be discovered via search.
            spotlight.deindex(takeID: take.id)
            reminders.cancelReminder(identifier: take.id.uuidString)
            // In-place removal (owner 2026-06-27): drop just this row instead of a full
            // `reload()` re-fetch + re-sort of every Take. The store write is already the
            // authoritative outcome; removing the single element lets the timeline collapse
            // smoothly under the caller's swipe/delete animation rather than rebuilding the
            // whole VStack — the source of the swipe "jank" (the pinned Obie wasn't in the
            // VStack, which is why deleting IT always looked smooth).
            if obie?.id == take.id { obie = nil }
            else { takes.removeAll { $0.id == take.id } }
            notifyLocalChange()
        } catch {
            report(.deleteFailed, for: error)
        }
    }

    /// Quietly remove a Take that may or may not have been persisted — used when
    /// the editor is dismissed with no content (blank-Take discard). Not-found is
    /// expected (the Take was never saved); other failures stay quiet too since
    /// there is nothing the user meant to keep.
    func discardIfPresent(_ take: Take) {
        guard (try? store.take(id: take.id)) != nil else { return }
        do {
            try store.delete(id: take.id)
        } catch is TakeHeldForConflict {
            // Waiting for a conflict choice: the stored Take stays, and the user is told why.
            report(.takeAwaitingConflict)
            return
        } catch {}
        spotlight.deindex(takeID: take.id)
        reminders.cancelReminder(identifier: take.id.uuidString)
        reload()
    }

    /// Opt-in auto-cleanup sweep (owner 2026-06-19): delete finished, note-free Takes
    /// that have been untouched longer than the user's chosen window. The eligibility
    /// rule lives in `Take.isAutoCleanupEligible` (protects notes, in-progress Takes,
    /// and the Obie). A `nil` window (Settings = Never) is a no-op, so cleanup is
    /// strictly opt-in. Tears each match down through the same Spotlight/reminder path
    /// as `delete`, reloading once. `now` is injected for tests. Returns the count.
    @discardableResult
    func runAutoCleanup(olderThan maxAge: TimeInterval?, now: Date = Date()) -> Int {
        guard let maxAge else { return 0 }
        let all = (try? store.allTakes()) ?? []
        let doomed = all.filter { $0.isAutoCleanupEligible(olderThan: maxAge, now: now) }
        guard !doomed.isEmpty else { return 0 }
        var deleted = 0
        var failed = 0
        for take in doomed {
            do {
                try store.delete(id: take.id)
                // De-index Spotlight + cancel the reminder ONLY after the authoritative
                // store delete succeeds (owner 2026-06-21) — previously a swallowed
                // `try?` delete still ran these, leaving a de-indexed but still-present
                // Take (unsearchable yet on the timeline) with no signal of the failure.
                spotlight.deindex(takeID: take.id)
                reminders.cancelReminder(identifier: take.id.uuidString)
                deleted += 1
            } catch is TakeHeldForConflict {
                // Waiting for a conflict choice: left alone, and swept once it's resolved.
                continue
            } catch {
                failed += 1
            }
        }
        if failed > 0 {
            // Cleanup is best-effort; surface a quiet note rather than fail silently. The
            // un-deleted Takes are still eligible, so the next sweep (next app open) retries.
            report(.cleanupFailed)
        }
        // Keeping any notice: the one above, or a save refused at the unlock this sweep follows.
        if deleted > 0 { reload(keepingNotice: true) }
        return deleted
    }

    /// Toggle a Task's completion state. No-op for non-Tasks (completion is
    /// meaningless there; `normaliseActivityFloor` would clear it anyway).
    func toggleComplete(_ take: Take) {
        guard take.isTask else { return }
        var updated = take
        // Take-level completion: ticking the Take ticks every item; one
        // untouched item leaves the Take incomplete, so toggling drives all items
        // to the same new state.
        updated.setAllItemsComplete(!take.isComplete)
        save(updated)
    }

    /// Toggle the WHOLE Take done/not-done — Tasks AND reminders (owner 2026-06-18,
    /// [[catchlight-take-colour-system]]). One "Mark as done" ticks every item and
    /// flips any reminder's `isDone`, so a Take that is both settles in one move; the
    /// card then reads the done grey. The reminder-done state is otherwise unreachable.
    func toggleDone(_ take: Take) {
        guard take.canBeMarkedDone else { return }
        // A REPEATING reminder is never permanently "done" (owner 2026-06-21): marking it
        // done completes the current occurrence and rolls the series forward to the next —
        // the recurrence (and its OS alarm) stays live. The series only ends via Delete →
        // "Delete series". Centralised in `toggleMarkedDoneAdvancingRecurring` so the
        // inline-editor / row-while-editing toggle paths apply the same rule.
        var updated = take
        updated.toggleMarkedDoneAdvancingRecurring(now: Date())
        // In-place (owner 2026-06-27): mark-done greys just this row; a full reload+re-sort
        // is what made the swipe feel choppy. Done-ness doesn't change sort order (by
        // `createdAt`) or Obie membership, so an in-place update is faithful.
        saveInPlace(updated)
    }

    /// Take IDs with a pending snoozed re-nudge (owner 2026-06-21) — the timeline reads
    /// this to start those Takes' time lines with "Snoozed" instead of "Overdue". Snooze is
    /// notification-only (no store write while locked), so this is refreshed from the OS
    /// pending queue when the app comes to the foreground; it can lag a lock-screen
    /// snooze until the next open, which is acceptable.
    private(set) var snoozedReminderIDs: Set<UUID> = []

    /// Refresh `snoozedReminderIDs` from the OS pending queue. No encryption key needed
    /// (it reads notifications, not the store), so it's safe even while locked.
    @MainActor
    func refreshSnoozedReminders() {
        Task { @MainActor in
            self.snoozedReminderIDs = await reminders.pendingSnoozedTakeIDs()
        }
    }

    /// Re-arm the rolling notification window for every repeating reminder (owner
    /// 2026-06-21). A recurring reminder is scheduled as a finite window of individual
    /// occurrences (so any one can be skipped); the window doesn't auto-extend, so we
    /// top it up whenever the app opens — keeping the next batch always pending. Reads
    /// the store directly (authoritative, includes the Obie); safe to call only once the
    /// store is unlocked. Best-effort: a load failure leaves existing alarms intact.
    /// Apply any reminder "Dismiss" taps made while the store was locked (owner 2026-06-22).
    /// Dismiss stops the CURRENT instance only: for a ONE-SHOT that means turning its alarm
    /// off (persisted here, now the key is available); for a RECURRING reminder it means
    /// leaving the series entirely alone, so future occurrences keep firing. The tap already
    /// cancelled the fired instance's OS alarm; the recurring window was never touched.
    ///
    /// MUST run BEFORE `refreshRecurringSchedules()` on unlock so a one-shot turned off here
    /// isn't re-armed by the rebuild. Saving cancels-and-reconciles the notification (a no-op
    /// re-schedule, since the alarm is now off) and reloads. No-op when the queue is empty;
    /// skips ids whose Take/reminder has gone, whose alarm is already off, or that REPEAT.
    func applyPendingReminderActions() {
        // A Take waiting for a conflict choice can't be written: its actions go back on the queue,
        // to apply once the choice is made (`ConflictResolutionView` runs this again).
        for action in PendingReminderActions.drainDismissed() {
            if isHeld(action.id) {
                PendingReminderActions.enqueueDismiss(takeID: action.id.uuidString, isLocation: action.isLocation)
                continue
            }
            guard var updated = try? store.take(id: action.id) else { continue }
            if action.isLocation {
                // Dismiss on a PLACE reminder (2026-07-01): turn the geofence alarm
                // off — a geofence re-fires on every matching arrival/leave, so
                // "stop nagging" for a "where" means disabling it. Previously the
                // drain skipped location-only Takes entirely, so the unlock rebuild
                // re-armed the region and the reminder fired forever.
                guard updated.locationReminder?.alarmEnabled == true else { continue }
                updated.locationReminder?.alarmEnabled = false
            } else {
                guard let reminder = updated.timeReminder,
                      reminder.alarmEnabled,
                      !reminder.repeats else { continue }
                updated.timeReminder?.alarmEnabled = false
            }
            save(updated)
        }

        // "Stop reminding" (owner 2026-08-11) — unlike a dismissal this ends the reminder
        // WHATEVER its recurrence, which is the whole point: it is the only way to end a
        // repeating series. Without this store write the app-open rebuild would replan the
        // series from the store and it would simply come back.
        //
        // REMOVES the reminder rather than muting it (owner 2026-08-13): muting left the date on
        // the card with a crossed-out bell, which reads as a reminder that still exists. The
        // TAKE is untouched — this ends the nagging, it does not delete anything the user wrote.
        for id in PendingReminderActions.drainStopReminding() {
            if isHeld(id) {
                PendingReminderActions.enqueueStopReminding(takeID: id.uuidString)
                continue
            }
            guard var updated = try? store.take(id: id), updated.timeReminder != nil else { continue }
            updated.timeReminder = nil
            save(updated)
        }
    }

    /// Reconcile local notifications with a sync pass that changed local state
    /// (2026-07-01). Previously the remote-changes hook only reloaded the UI, so:
    /// a Take DELETED on another device kept its pending alarms here — at fire
    /// time the banner showed the deleted Take's decrypted title (a stale alarm
    /// AND a privacy leak for content the user deliberately removed) — and a
    /// reminder REMOVED remotely stayed armed. Cancels every id a deleted Take
    /// might own (incl. its delivered banners), reconciles applied edits, then
    /// reloads the snapshot.
    func applyRemoteChanges(_ report: SyncReport) {
        for id in report.deletedLocally {
            reminders.cancelReminder(identifier: id.uuidString)
        }
        for id in report.applied {
            guard let take = try? store.take(id: id) else { continue }
            reconcileNotification(for: take)
        }
        reload()
    }

    /// After a converted conflict is resolved (`ConflictQueue.resolveConverted`): the original
    /// left this phone, so its alarms go, as for a Take a sync let go; a Take kept as new gets its
    /// own, under its own notification id.
    ///
    /// Reminder actions tapped while it was held move to the copy and apply before its alarms are
    /// armed, so a Dismiss or Stop reminding never comes back on it; then the same refresh as the
    /// usual choice. Spotlight drops the original and indexes the copy.
    func applyConvertedChoice(released id: UUID, keptAs copy: Take?) {
        reminders.cancelReminder(identifier: id.uuidString)
        spotlight.deindex(takeID: id)
        PendingReminderActions.move(from: id, to: copy?.id)
        applyPendingReminderActions()
        if let copy, let stored = try? store.take(id: copy.id) {
            spotlight.index(stored)
            reconcileNotification(for: stored)
        }
        refreshRecurringSchedules()
        reload()
    }

    /// Drop pending alarms whose Take no longer exists. Runs on unlock, beside the
    /// re-arm, because that is the first moment the store can say which Takes are real.
    /// A no-op on a healthy install; it exists for the ones already carrying orphans,
    /// which no reinstall-free path would otherwise reach.
    func sweepOrphanedReminders() async {
        guard let all = try? store.allTakes() else { return }
        await reminders.sweepOrphanedRequests(liveTakeIDs: Set(all.map(\.id)))
    }

    func refreshRecurringSchedules() {
        guard var all = try? store.allTakes() else { return }
        // A reminder action still queued for a held Take is not yet in the store; re-arming
        // its alarms would bring back a reminder the user dismissed or stopped. Its alarms
        // were cancelled at the tap, and are left alone until the action applies.
        let waiting = PendingReminderActions.queuedIDs()
        all.removeAll { waiting.contains($0.id) && isHeld($0.id) }
        // Global rebuild (owner 2026-06-21): re-arms recurring windows AND keeps the whole
        // pending set within iOS's 64-alarm cap by favouring the soonest occurrences across
        // every reminder (one-shot + recurring). Pending snoozes are preserved.
        reminders.rescheduleAll(takes: all)
    }

    /// Roll a repeating reminder to its next occurrence — shared by "Done" (complete
    /// this one) and Delete → "Delete this occurrence" (skip this one). The series and
    /// its OS-repeating alarm are untouched; only the displayed next-due advances.
    func advanceRecurring(_ take: Take) {
        guard take.timeReminder?.repeats == true else { return }
        var updated = take
        // Advance past the occurrence currently shown, so the card visibly jumps to the
        // following one (the advance maths is single-sourced on the model).
        updated.advanceRecurringOccurrence(now: Date())
        save(updated)
    }

    /// The card menu's Make/Remove Important (Dailies, the UIKit timeline, Storyboard).
    /// Entitlement is the caller's check, as for the other menu actions. On the Obie this
    /// changes nothing: an Obie is always Important (`Take.isImportant`), and the menus
    /// hide the item for it anyway (`Take.canChangeImportant`).
    func toggleImportant(_ take: Take) {
        var t = take
        t.isImportant.toggle()
        save(t)
    }

    // MARK: - Activity-type toggles (Focus row applies these)

    /// Apply the Focus row selection to a Take, enforcing the Note floor.
    /// `reminderDate` is the time chosen in the Focus row's picker (owner
    /// 2026-06-17); falls back to any existing reminder time, then +24h.
    func applyActivityTypes(to take: Take,
                            isNote: Bool,
                            isTask: Bool,
                            hasReminder: Bool,
                            reminderDate: Date?,
                            reminderAlarm: Bool = true,
                            reminderAllDay: Bool = false,
                            reminderRecurrence: TimeReminder.Recurrence = .none,
                            reminderWeekdays: Set<Int> = [],
                            reminderLocation: LocationTrigger? = nil,
                            isImportant: Bool) {
        var updated = take
        updated.isNote = isNote
        updated.setTask(isTask)
        // Either/or (owner 2026-06-24): a location reminder takes precedence and clears the
        // time; otherwise the time "when" applies (when present).
        if let reminderLocation {
            updated.locationReminder = reminderLocation
            updated.timeReminder = nil
        } else {
            updated.locationReminder = nil
            if hasReminder {
                let when = reminderDate
                    ?? updated.timeReminder?.scheduledDate
                    ?? Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                updated.timeReminder = TimeReminder(
                    scheduledDate: when,
                    notificationIdentifier: updated.id.uuidString,
                    alarmEnabled: reminderAlarm,
                    isAllDay: reminderAllDay,
                    recurrence: reminderRecurrence,
                    weekdays: reminderRecurrence == .weekly ? reminderWeekdays : []
                ).keepingSeriesDay(of: take.timeReminder)
            } else {
                updated.timeReminder = nil
            }
        }
        updated.normaliseActivityFloor()

        // The Focus row's fourth Mark now toggles Important, not Obie (owner 2026-07-06).
        // Obie is left exactly as it was — the fan no longer designates or clears it (that
        // lives on the Iris long-press). An Obie always stays Important (model invariant),
        // so OR it in rather than letting a fan toggle strip the flag off a pinned Take.
        updated.isImportant = isImportant || updated.isObie
        save(updated)
    }

    // MARK: - Obie

    /// Long-press designates a Take as Obie. If one already exists and `replaceExisting`
    /// is false, the store throws `obieConflict` and we surface a confirmation need.
    func designateObie(_ take: Take, replaceExisting: Bool) {
        do {
            try store.setObie(id: take.id, replaceExisting: replaceExisting)
            reload()
            notifyLocalChange()
        } catch StorageError.obieConflict(let existing) {
            pendingObieConflict = (newTake: take.id, existing: existing)
        } catch {
            reportObie(.setObieFailed, for: error, making: take.id)
        }
    }

    /// Long-press on an Obie's Iris turns it back into a standard Take (owner
    /// 2026-07-04). Mirrors the Focus row "Obie off" path: clear the flag and
    /// re-save — `upsert` re-seals the payload and clears the isObie column, and
    /// `save` reloads + notifies. NOT entitlement-gated: removing a designation is
    /// always allowed, even on a lapsed trial. (The auto-set Important flag is left
    /// as-is, matching the Focus row demote.)
    func demoteObie(_ take: Take) {
        var t = take
        t.isObie = false
        save(t)
    }

    /// Set when a long-press would replace an existing Obie; the view shows a
    /// confirmation and then calls `confirmObieReplacement`.
    var pendingObieConflict: (newTake: UUID, existing: UUID)?

    func confirmObieReplacement() {
        guard let pending = pendingObieConflict else { return }
        pendingObieConflict = nil
        do {
            try store.setObie(id: pending.newTake, replaceExisting: true)
            reload()
            notifyLocalChange()
        } catch {
            reportObie(.replaceObieFailed, for: error, making: pending.newTake)
        }
    }

    func cancelObieReplacement() { pendingObieConflict = nil }
}
