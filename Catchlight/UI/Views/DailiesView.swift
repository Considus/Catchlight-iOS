//
//  DailiesView.swift
//  Catchlight (iOS app target) — Phase 6 UI
//
//  The homepage timeline — the ONE surface (toolbar redesign 2026-06-10). A vertical
//  scroll of Take cards, each with its Iris in the card's top-left.
//  The Obie (if any) is pinned at the top with a small gap before the regular
//  list — ALWAYS, even when it doesn't match the active filter. A persistent
//  month divider (label + hairline) separates Takes by creation month. First-launch
//  empty state is a single Fog line.
//
//  Live filtering (2026-06-10): the toolbar's FILTERING toggles and SEARCHING query
//  produce `ui.activeTimelineFilter`; the non-Obie rows are narrowed through
//  `SequenceFilter.matches` before month-grouping. When a filter is active but
//  nothing matches, a quiet "Nothing here yet." line replaces the grouped list.
//  In FILTERING, tapping empty timeline background (not rows/Irises) exits to
//  RESTING and clears all filters.
//
//  Focus row and edit surfaces are presented by the parent RootView via the shared
//  UIState, so this view stays focused on layout.
//
//  Task 3.9: Error and edge-case states — three quiet, non-blocking strips are
//  inserted above the timeline via `.safeAreaInset(edge: .top)`: storage error,
//  sync error, and quarantine notice. All share the conflict-banner geometry at the
//  default text size (44pt, 16pt horizontal pad, same font); above it the error and
//  quarantine strips wrap their message, and stack at accessibility sizes.
//

import SwiftUI
import StoreKit
import CatchlightCore

struct DailiesView: View {
    @Environment(DailiesViewModel.self) private var vm
    @Environment(UIState.self) private var ui
    /// M1 (audit 2026-08): gates the fan/editor fade and the new-Take bloom, the
    /// same way StoryboardView gates the identical transitions.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var app
    @Environment(ConflictQueue.self) private var conflicts
    @Environment(\.colorScheme) private var scheme
    @Environment(\.requestReview) private var requestReview

    /// Measured height of the heading block (title + its paddings, INCLUDING `deviceTopInset`).
    @State private var headingBlockHeight: CGFloat = 0
    /// Where the heading block starts on SCREEN. 0 normally; a notice strip (sync error,
    /// quarantine, conflict) inserted above the page pushes it, and the heading's fade, down.
    @State private var headingBlockScreenY: CGFloat = 0

    /// Audit 2026-08, V44: the Take to hand the VoiceOver cursor back to once the
    /// in-place editor has closed. One-shot — the timeline clears it through
    /// `onFocusHandled` as soon as it has acted, so a later re-edit re-targets.
    /// Set on the two paths that CLOSE the editor over a Take that still exists;
    /// deliberately not set by `deleteTake`, where the row is gone and there is
    /// nothing to return to.
    @State private var focusReturnTakeID: UUID?


    /// The heading's clearance (owner device report 2026-09-04, item 5).
    ///
    /// `CatchlightLayout.headingClearance` was a constant tuned for the then 24pt heading, but
    /// the heading grows with the text size (now 34pt relative to Large Title, capped at AX1),
    /// so above Large the heading came down into the pinned Obie and the two overlapped.
    ///
    /// Round 2 first tried SCALING the constant on `.title3`, and it overshot badly: the whole
    /// 68 scaled, including the fixed gap below the text, leaving a large empty band at max
    /// size (owner: "the header mask is too low"). Only the TEXT grows, so the fix measures the
    /// heading rather than reasoning about it — clearance is whatever the heading actually
    /// occupies plus a constant gap. `max` with the original keeps the default size at exactly
    /// its tuned value, so nothing moves below Large.
    private var headingClearance: CGFloat {
        guard headingBlockHeight > 0 else { return CatchlightLayout.headingClearance }
        return max(CatchlightLayout.headingClearance,
                   headingBlockHeight - deviceTopInset + CatchlightLayout.headingBelowGap)
    }

    @Environment(\.dynamicTypeSize) private var dynamicSize

    /// Container width, captured by the background GeometryReader on the body
    /// ZStack; drives `addColumnX`.
    @State private var containerWidth: CGFloat = 0

    /// Container height, from the same reader. Bounds the pinned Obie so it can never
    /// take the whole viewport (owner device report 2026-09-04, item 6).
    @State private var containerHeight: CGFloat = 0


    /// The toolbar's Add button centre, from `CatchlightLayout.addColumnX(containerWidth:)`
    /// (the same four-equal-columns formula DailiesToolbar lays out with). Every
    /// card's Iris is centred on it (`CatchlightLayout.irisLeadingInset`). The screen width stands in
    /// before the first layout pass so the cards don't flash at a wrong x.
    private var addColumnX: CGFloat {
        CatchlightLayout.addColumnX(
            containerWidth: containerWidth > 0 ? containerWidth : UIScreen.main.bounds.width
        )
    }

    /// Left edge of the Take TEXT column — the card's left edge (`cardMargin`) plus the
    /// card's internal leading pad. The DAILIES heading and
    /// the ghosted month markers align to this so they sit directly above the body
    /// text (owner 2026-06-16; was `addColumnX + 22`, which floated them right of the text).
    private var textColumnLeading: CGFloat {
        CatchlightLayout.cardMargin
            + CatchlightLayout.cardTextLeadingPad(irisLeadingInset: CatchlightLayout.irisLeadingInset(addColumnX: addColumnX))
    }

    /// Reads the user's timeline-density choice live. `cardGap` turns it into the
    /// visible card-to-card gap.
    @AppStorage(SettingsViewModel.TakeSpacing.defaultsKey)
    private var takeSpacingRaw: String = SettingsViewModel.TakeSpacing.default.rawValue
    private var takeSpacing: SettingsViewModel.TakeSpacing {
        SettingsViewModel.TakeSpacing(rawValue: takeSpacingRaw) ?? .default
    }
    /// The visible gap between two cards for the user's spacing setting.
    private var cardGap: CGFloat { CatchlightLayout.visibleCardGap(for: takeSpacing.gap) }

    /// Timeline order (owner 2026-06-16). Default Oldest first: oldest at the top,
    /// newer Takes accrue below. The Obie stays pinned above the list regardless.
    @AppStorage(SettingsViewModel.TakeSort.defaultsKey)
    private var takeSortRaw: String = SettingsViewModel.TakeSort.default.rawValue
    private var takeSort: SettingsViewModel.TakeSort {
        SettingsViewModel.TakeSort(rawValue: takeSortRaw) ?? .default
    }
    @AppStorage(SettingsViewModel.TimelineArrangement.defaultsKey)
    private var arrangementRaw: String = SettingsViewModel.TimelineArrangement.default.rawValue
    private var arrangement: SettingsViewModel.TimelineArrangement {
        SettingsViewModel.TimelineArrangement(rawValue: arrangementRaw) ?? .default
    }
    /// Drag-to-reorder is live only when the timeline shows EVERYTHING. A filtered or
    /// searched timeline hides rows between the two you can see, so "drop it here" has
    /// no single honest answer — the moved Take would land somewhere unpredictable
    /// relative to the hidden neighbours, and you'd only find out on clearing the filter.
    private var canReorder: Bool {
        arrangement == .manual && ui.toolbarMode == .resting && activeFilter.isEmpty
    }

    /// The row currently showing its swipe actions (Delete / Mark done), if any.
    /// Shared across rows so opening one closes the rest (`SwipeActionRow`).
    @State private var openSwipeRowID: UUID?
    /// The Obie's NATURAL height — measured inside its scroll, so it is the row's
    /// own height and never the capped frame's (no feedback loop). 0 ⇒ no Obie / not measured.
    @State private var pinnedObieNaturalHeight: CGFloat = 0

    /// The notice strips' NATURAL height, measured the same way (see `topStripsZoneHeight`).
    @State private var topStripsNaturalHeight: CGFloat = 0

    /// Height the pinned Obie actually OCCUPIES, and so the inset the timeline sits below.
    ///
    /// Owner device report 2026-09-04, item 6: expanding the Obie at max text size made it
    /// taller than the screen. The Obie is pinned OUTSIDE the scroll and the timeline's top
    /// inset is derived from its height, so the whole timeline was pushed out of the viewport
    /// and Dailies could not be scrolled at all. The cap keeps at least half the viewport for
    /// the timeline; an Obie past it scrolls WITHIN its own zone, so nothing is lost or clipped
    /// — the expanded text is still all there, it just no longer evicts everything else.
    private var pinnedObieZoneHeight: CGFloat {
        guard pinnedObieNaturalHeight > 0 else { return 0 }
        guard containerHeight > 0 else { return pinnedObieNaturalHeight }
        return min(pinnedObieNaturalHeight, containerHeight * 0.5)
    }

    /// Height the notice strips may OCCUPY (see `topStripsZoneHeight`).
    ///
    /// On a 375pt-wide phone at the largest accessibility size the two banners measured 372pt
    /// of a 667pt screen: the heading and the toolbar took the rest, and no Take could be seen
    /// and tapped whole. So the stack gets only what is left after the heading, the toolbar and
    /// one Take's worth of timeline; past that it scrolls within its own zone, exactly as the
    /// pinned Obie does above — no message is lost, it just no longer evicts everything else.
    /// Below the cap (every ordinary stack, at every text size on a normal phone) the stack is
    /// plain and unframed, so nothing moves.
    ///
    /// Deliberately not derived from `containerHeight`: the stack is a top `.safeAreaInset`, so
    /// the container shrinks when the cap is applied, and a cap read off it would feed itself.
    private var topStripsZoneHeight: CGFloat {
        guard topStripsNaturalHeight > 0 else { return 0 }
        let timelineRoomWanted = deviceTopInset + headingClearance
            + CatchlightLayout.toolbarClearance + deviceBottomInset
            + Self.stripsTimelineReserve
        let available = UIScreen.main.bounds.height - timelineRoomWanted
        return min(topStripsNaturalHeight, max(Self.stripsZoneFloor, available))
    }

    /// Timeline the notice stack must leave for ONE Take to be seen and tapped whole.
    private static let stripsTimelineReserve: CGFloat = 150
    /// Never squeeze the notices below this: a stack this short is unreadable in its own right,
    /// and the strips' buttons must stay reachable inside it.
    private static let stripsZoneFloor: CGFloat = 140

    // MARK: - Edit-in-place (2026-06-17)
    /// The live draft of the Take being edited in position, and which of its blocks
    /// holds the keyboard. `ui.editingTakeID` is the matching focus flag (shared so
    /// RootView can mask the toolbar). Both clear on save/discard. The draft is committed
    /// through the same `vm.save` chokepoint the top-anchored editor uses.
    /// Gates the plaintext-export confirmation on the missing-phrase banner.
    @State private var showMissingPhraseExportConfirm = false
    @State private var editDraft: Take?
    @State private var editFocusedBlockID: UUID?
    /// Where the keyboard goes back to after the Focus row. Opening the ring over a
    /// live editor drops the keyboard — the ring is a decision you stop to make (owner) — and
    /// this holds the focused block so closing the ring returns the edit. A COMMIT consumes it
    /// in `applyInlineFanCommand` (which may prefer a freshly-added task entry); a plain
    /// DISMISS restores it via the `isFocusRowPresented` watcher. The caret OFFSET is not
    /// held here: `BlockEditorViewController` captures it at resign and restores it when focus
    /// returns to the same block.
    @State private var ringReturnFocus: UUID?
    /// DEBUG A/B: render the timeline with the new recycling UIKit `UICollectionView`
    /// (Pillar 2) instead of the SwiftUI `ScrollView`+`VStack`. Default off (old ships);
    /// toggled in Settings › Debug. Read-only for now — gestures + edit come on top.
    /// Drives the "Make this your Obie?" confirmation when the editing long-press menu's
    /// "Make Obie" is chosen while another Obie already exists (owner 2026-07-06). The same
    /// warning the timeline long-press uses, but targeting the draft — the existing Obie is
    /// demoted by the store's single-Obie upsert when this draft saves.
    @State private var pendingInlineObieConfirm = false
    /// Drives the reminder picker opened from the editor keyboard's slot-2 Reminder
    /// button (owner 2026-06-21) — edits the editing draft's reminder in place. The
    /// keyboard is dropped before it presents (the established overlay-vs-keyboard
    /// pattern, [[catchlight-edit-in-place]]).
    @State private var editingReminder = false
    /// The block to re-focus when the reminder picker closes — so editing returns to a
    /// clean keyboard-up state rather than a focus-desynced one (owner 2026-06-21 ghost
    /// toolbar). Captured when the picker opens.
    @State private var reminderReturnFocus: UUID?
    /// The repeating-reminder Take awaiting a Delete choice (owner 2026-06-21). Swiping
    /// Delete on a recurring reminder asks "this occurrence" vs "the whole series"
    /// rather than deleting outright; nil when no such prompt is up.
    @State private var pendingRecurringDelete: Take?
    /// The Take a delete confirmation is currently asking about (owner 2026-08-16) — nil
    /// when no alert is up. See `requestDelete`.
    @State private var pendingDeleteConfirm: Take?
    @AppStorage(SettingsViewModel.ConfirmBeforeDelete.defaultsKey)
    private var confirmBeforeDelete: Bool = SettingsViewModel.ConfirmBeforeDelete.default
    /// Bloom progress (0→1) for the in-place NEW Take's "appear". Driven explicitly
    /// (scale+opacity on the row) rather than via a LazyVStack insertion transition,
    /// which doesn't animate reliably. 1 at rest so existing rows are unaffected.
    @State private var newTakeBloom: Double = 1
    /// Whether the full-screen Angle is presented over the in-place editor. INTERIM
    /// (2026-06-18) — the Angle's eventual entry point is the right-side selector ring;
    /// this keeps it reachable for review until that's built. Bound to the live
    /// `editDraft` so its ticks / reorders / deletes ride the inline save.
    @State private var anglePresented = false


    /// "Creation date" setting — the in-place editor shows the stamp for `.editor` and
    /// `.always` (both include the editing surface), matching `InlineTakeEditCard`.
    @AppStorage(SettingsViewModel.CreationStamp.defaultsKey)
    private var creationStampRaw: String = SettingsViewModel.CreationStamp.default.rawValue
    private var creationStamp: SettingsViewModel.CreationStamp {
        SettingsViewModel.CreationStamp(rawValue: creationStampRaw) ?? .default
    }

    /// The keyboard's top edge in screen coordinates (incl. its docked toolbar — the
    /// keyboard frame reports the inputAccessoryView too). `.greatestFiniteMagnitude`
    /// when the keyboard is down, so the caret pin below never fires at rest.
    @State private var keyboardTopY: CGFloat = .greatestFiniteMagnitude
    /// The scroll's top inset. Without an Obie it's the plain heading clearance.
    /// With one, it clears the pinned Obie row AND leaves the same visible gap the
    /// "View" setting puts between two Takes — each card's 6pt top/bottom padding
    /// already accounts for ~12pt of that, so we add the remainder.
    private var timelineTopInset: CGFloat {
        let base = deviceTopInset + headingClearance
        guard vm.obie != nil, pinnedObieZoneHeight > 0 else { return base }
        return base + pinnedObieZoneHeight + max(0, cardGap - 12)
    }

    /// The NEW timeline's top inset. `timelineTopInset` is written for the OLD rows, which carry a
    /// flat 6pt top padding — but every UIKit cell carries a `cardGap/2` HALF-GAP on each edge (so
    /// two adjacent cards make a full `gap`). That means the FIRST cell already contributes
    /// `cardGap/2` above itself, stacking on the content inset and leaving the top Take sitting
    /// `cardGap/2 - 6` too low at the scroll origin (owner 2026-07-15). Subtract the difference so
    /// the first card lands exactly where the old timeline puts it.
    private var newTimelineTopInset: CGFloat {
        max(0, timelineTopInset + 6 - cardGap / 2)
    }

    var body: some View {
        // Publish the MEASURED clearance to everything below — the editor card positions itself
        // against the heading too, and must not use a different number (2026-09-04). The editor
        // measures from the top of the SCREEN, so the heading's own screen offset rides along: a
        // notice strip above the page moves the heading and its fade down, and the card has to
        // stop below where they actually are. 0 without a strip, so nothing moves.
        rootStack
            .environment(\.headingClearance, headingClearance + max(0, headingBlockScreenY))
    }

    private var rootStack: some View {
        ZStack(alignment: .topLeading) {
            Color.ckBackground.ignoresSafeArea()
                // Track the keyboard top here (always present) — the old `timeline`'s copy
                // lives inside its ScrollView, which the NEW timeline doesn't render, so
                // `keyboardTopY` stayed off and the new-Take card collapsed to the very bottom
                // under the keyboard (invisible, 2026-07-14). This keeps it fed on BOTH timelines.
                .onReceive(NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                    guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    else { return }
                    keyboardTopY = frame.origin.y
                }

            // A first-launch-empty store shows the Fog line; but when a toolbar
            // filter is active the timeline (with its own filter-empty line)
            // always wins, so the background-tap exit remains available.
            if vm.isEmpty && activeFilter.isEmpty && inlineNewTake == nil {
                // A restore lands empty with the real Takes still in the cloud folder,
                // but that guidance is a full screen (RestoreFolderView, shown by RootView
                // while `restoreAwaitingFolder`), not an overlay here (owner 2026-07-02).
                emptyState
            } else {
                // AX-hidden while editing in place (audit 2026-08, RV-4/VC3): the rows
                // dim visually but stayed in the accessibility tree, so VoiceOver could
                // reach a background Take mid-edit and Voice Control still spoke its
                // name. Rows only — the editor and its `dailies-save` catcher are
                // siblings below and stay reachable. Returns when the edit closes.
                timeline
                    .accessibilityHidden(ui.isEditingInPlace)
            }

            // New-Take editor, anchored above the keyboard (owner 2026-06-22): it rises
            // with the keyboard as the veil falls, instead of being chased to a far
            // (often off-screen) sorted row. Placed under the heading so a tall card
            // dissolves beneath it like a timeline card. On save it drops into its
            // sorted place; existing-Take editing is unchanged.
            // Save catcher for the in-place editor, BOTH new-Take AND existing-Take edits
            // (M5a consistency pass, 2026-07-15). The timeline is faded + non-interactive while
            // editing, so a tap off the card lands here and commits (tap-away-to-save). Before
            // the card below, so the card stays editable above it.
            if ui.isEditingInPlace {
                // One wrapper around the catcher and the card — the SAME containment
                // mechanism the Focus row uses (`.isModal`, RootView). Both
                // children are full-size, so the ZStack is layout-neutral; it exists
                // so the modal trait covers the whole editing ensemble and nothing
                // outside it. See the fix-12 measurement before changing this.
                ZStack {
                    // Exposed as a real accessibility element (audit 2026-08, V2 — the
                    // pattern from LockedCaptureView): before this, the only
                    // VoiceOver save route was the accidental heading tap, which
                    // announces as a plain header. `.accessibilityElement()` must come
                    // first — a label on a bare `Color.clear` is a no-op without it.
                    // The negative sort priority keeps this full-screen catcher OUT of
                    // first place in the reading order, so the user reaches the editor
                    // before the save control. Label and identifier are contract
                    // (Voice Control + XCUITest). Drawn before the card below, so the
                    // card stays editable above it.
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { saveInlineEdit() }
                        .accessibilityElement()
                        // The DEFAULT activation must be bound to the synthesised element
                        // explicitly — the tap gesture below does not carry over, so the
                        // element announced but double-tap did nothing (owner device test
                        // 2026-08-21). Not a named custom action (V27 stands).
                        .accessibilityAction { saveInlineEdit() }
                        .accessibilityLabel("Save and close")
                        .accessibilityHint("Double-tap to save this Take.")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("dailies-save")
                        .accessibilitySortPriority(-1)

                    // BOTH new-Take and existing-Take edits ride the SAME bottom-anchored
                    // `TakeEditCard` that grows UP from the toolbar (owner consistency pass
                    // 2026-07-15), drawn BELOW the heading so its top dissolves under the
                    // heading fade and its bottom always sits above the toolbar (the
                    // top-anchored editPanel ran its bottom off-screen under the keyboard
                    // — "the edit-Take card has no bottom").
                    newTakeBlockCard
                }
                // Modal to assistive technologies while editing (audit 2026-08, fix 12:
                // RV-4 toolbar half / VC3 / §15p). The `.accessibilityHidden` route was
                // MEASURED inert on this transition — the toolbar and the background rows
                // stayed in the tree through a keystroke re-vend — so containment uses
                // the fan's `.isModal` instead, which is the mechanism the runtime dump
                // proved seals (V5). Assistive tech stays inside the catcher + card.
                .accessibilityAddTraits(.isModal)
            }

            // Pinned page heading + top fade (cosmetic baseline 2026-06-11):
            // a plain overlay child, NOT .safeAreaInset — in this full-bleed
            // hierarchy (.ignoresSafeArea(.container) at the app root) a top
            // safeAreaInset here desynced hit-testing and killed the toolbar's
            // keyboard avoidance (Flow 5 regression, 2026-06-11). The heading
            // dodges the status bar itself via deviceTopInset. Takes scroll
            // under the solid block and dissolve beneath the heading fade.
            // While editing in place (owner 2026-06-17) the heading's page-coloured
            // top MASK stays opaque — so a focused Take scrolled up still dissolves
            // under it instead of running to the Dynamic Island — and only the title
            // TEXT dims (the dimming lives on `Text(headingTitle)` inside `heading`).
            heading

            // (Existing-Take edit-in-place rides the bottom-anchored card above — BELOW the
            // heading — as the M5a consistency pass. The top-anchored `newTimelineEditOverlay` /
            // `editPanel` path it replaced was deleted at M5b, along with this view's copy of the
            // card: it now lives in the shared `TakeEditCard`.)

            // The pinned Obie sits below the heading at the first-Take position, with
            // its own solid backing + fade; scrolling Takes pass behind it and dissolve.
            // Drawn after the heading so it owns its hit region (the heading is inert).
            pinnedObie
        }
        .background {
            // Capture the layout width (NOT UIScreen) so addColumnX matches the
            // toolbar, which is laid out in the same safe-area coordinate space —
            // and the remaining top safe-area inset for the pinned heading.
            GeometryReader { geo in
                Color.clear
                    .onAppear { containerWidth = geo.size.width; containerHeight = geo.size.height }
                    .onChange(of: geo.size.width) { _, width in containerWidth = width }
                    .onChange(of: geo.size.height) { _, height in containerHeight = height }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !topStripsStandDown { topStrips }
        }
        .animation(.easeInOut(duration: 0.2), value: conflicts.attentionCount == 0)
        .animation(.easeInOut(duration: 0.2), value: vm.lastError)
        .animation(.easeInOut(duration: 0.2), value: app.lastSyncError)
        .animation(.easeInOut(duration: 0.2), value: app.quarantinedCount)
        .onAppear {
            vm.reload(keepingNotice: true)
            // Opt-in auto-cleanup sweep on open (owner 2026-06-19): delete finished,
            // note-free Takes past the user's chosen retention window. No-op unless the
            // user turned it on (Settings default = Never); see DailiesViewModel.
            vm.runAutoCleanup(olderThan: SettingsViewModel.AutoCleanup.current().maxAge)
            // Trim the diagnostics log on the SAME sweep (owner 2026-07-16): reuse the retention
            // intent already expressed rather than add a setting for a log they never see. The log
            // takes the SHORTER of its own 30-day ceiling and this window — Auto-delete alone can't
            // govern it (it defaults to Never, which would leave the log unbounded in time, and
            // "keep my writing forever" isn't a wish to hoard technical logs).
            DiagnosticsLog.shared.enforceRetention(
                autoDeleteWindow: SettingsViewModel.AutoCleanup.current().maxAge)
            // Let AppModel.relock save a mid-edit Take through our save path before it
            // tears down the store (owner 2026-06-17 — lock auto-saves, never discards).
            ui.commitInlineEdit = { saveInlineEdit() }
            _ = vm.ratingLedger.firstLaunch   // starts the clock RatingPrompt waits on
        }
        .onDisappear { ui.commitInlineEdit = nil }
        // App Store rating (owner 2026-10-06): after a success moment, once the timeline is
        // back to rest with nothing open on top, and a short pause so the ask never lands
        // on the tap that made the moment. `RatingPrompt` decides whether to ask at all.
        .task(id: ratingPromptReady) {
            guard ratingPromptReady else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, ratingPromptReady else { return }
            vm.clearRatingMoment()
            let ledger = vm.ratingLedger
            let now = Date()
            let version = RatingPromptLedger.currentVersion
            guard RatingPrompt.shouldAsk(now: now, firstLaunch: ledger.firstLaunch,
                                         lastAsked: ledger.lastAsked,
                                         lastAskedVersion: ledger.lastAskedVersion,
                                         currentVersion: version,
                                         isEntitled: app.subscriptionStatus.isEntitled) else { return }
            ledger.recordAsked(at: now, version: version)
            requestReview()
        }
        // The Focus row committed while a Take is edited in place — apply it to the
        // live draft (edit-in-place 2026-06-17). Guarded on `editingTakeID` so the
        // (behind) timeline ignores commits meant for the top-anchored new-Take editor.
        .onChange(of: ui.inlineFanCommand) { _, command in
            guard let command, ui.editingTakeID != nil else { return }
            applyInlineFanCommand(command)
            ui.inlineFanCommand = nil
        }
        // The ring closed WITHOUT committing — give the keyboard back where it was.
        // Deferred one runloop turn on purpose: a COMMIT closes the fan and posts its command
        // in the same transaction, and `applyInlineFanCommand` (synchronous, above) consumes
        // `ringReturnFocus` before this block runs — so this only ever fires for a dismiss.
        .onChange(of: ui.isFocusRowPresented) { _, presented in
            guard !presented else { return }
            DispatchQueue.main.async {
                guard let back = ringReturnFocus, editDraft != nil else { return }
                ringReturnFocus = nil
                editFocusedBlockID = back
            }
        }
        // Toolbar + requested a new Take (Phase 2): create it in place at the
        // Order-appropriate end and focus it.
        // The first reminder set to alert while notifications are off raises the strip now.
        .onChange(of: vm.anyAlertingReminder) { _, _ in app.refreshRemindersSilencedOnset() }
        // `initial`: a Take handed back by the unlock is set before this timeline exists (#475).
        .onChange(of: ui.pendingInlineNewTake, initial: true) { _, take in
            guard let take else { return }
            ui.pendingInlineNewTake = nil
            guard editDraft != nil else { return beginNewInlineEdit(take) }
            // An edit is open (a widget's New Take can arrive mid-edit): save it, and the new
            // Take opens as it closes. A refused save keeps the typing in the editor instead.
            app.openAfterCurrentEdit(take)
            saveInlineEdit()
        }
        // Spotlight deep-link to the PINNED OBIE (Task 6.19, re-wired 2026-07-23):
        // the Obie is not a collection row, so the UIKit reveal path can't clear
        // its flash — rowContent's equality-based background pulses it; clear the
        // one-shot target here so the pulse ends and a re-tap re-targets. No
        // scroll needed: the pinned Obie is always visible.
        .onChange(of: ui.revealTargetTakeID) { _, target in
            guard let target, target == vm.obie?.id else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if ui.revealTargetTakeID == target { ui.revealTargetTakeID = nil }
            }
        }
        // Manual arrangement hides the month dividers, and the LIT divider is the
        // only way to clear a month filter from the resting timeline — `timelineBackgroundTap`
        // exits filtering and searching, not this. Switching to Manual with one set would
        // therefore strand the user in a filtered timeline with no affordance to leave it, so
        // the filter is dropped on the way in.
        .onChange(of: arrangement) { _, new in
            if new == .manual, ui.filterMonth != nil {
                withAnimation(.easeInOut(duration: 0.2)) { ui.filterMonth = nil }
            }
        }
        // "All tasks done" (owner 2026-08-11) — a real modal that must be ANSWERED, replacing
        // the top strip, which the owner disliked and which timed out on its own.
        //
        // A system `.alert` rather than a bespoke sheet: it is the confirmation idiom this app
        // already uses (Obie, Reset, Import), it cannot be tapped away, and it needs no new
        // chrome to style or maintain.
        //
        // Neither button is destructive-styled. Stopping a reminder deletes nothing — the Take
        // and its date stay on the timeline — so red would overstate it.
        // "All tasks done. Stop reminding?" — raised by TICKING the last item, not by saving.
        //
        // The transition is observed here rather than inside `vm.save` (owner 2026-08-11, and his
        // call). Both tick paths — the block editor's checkbox and the Angle's Shot List — mutate
        // this same `editDraft`, so one observer covers both, and it fires while the editor is
        // open and the view is settled. The old trigger ran during `saveInlineEdit`, i.e. through
        // the editor teardown, keyboard dismissal and `endEditingInPlace`; that is the leading
        // suspect for the alert never appearing, and it is being tested by this change.
        //
        // The alert itself is deliberately built EXACTLY like the Obie confirmation below — a
        // plain `.alert` on this same chain, no leaf-view trick — because if the trigger was the
        // problem then nothing else needs to be special, and if it still fails we have learned
        // something real instead of papering over it.
        .onChange(of: editDraft?.isComplete ?? false) { wasComplete, isComplete in
            guard !wasComplete, isComplete, let draft = editDraft else { return }
            vm.noteTasksCompleted(draft)
        }
        .alert("All tasks done.", isPresented: Binding(
            get: { vm.tasksCompletedTakeID != nil },
            set: { if !$0 { vm.clearTasksCompletedNotice() } })) {
            // Neither is destructive-styled: this silences a reminder, it deletes nothing.
            // Short labels (owner 2026-08-11) — which also lets iOS lay the buttons out
            // side by side, like the Obie confirmation, instead of stacking them.
            Button("Stop") { stopRemindingForPromptedTake() }
            Button("Ignore", role: .cancel) { vm.clearTasksCompletedNotice() }
        } message: {
            Text("Every task on this Take is ticked. Stop its reminder?")
        }
        // Inline Obie confirmation (owner 2026-06-17; re-homed to the editing long-press
        // menu 2026-07-06) — mirrors the timeline long-press warning, but targets the
        // draft (the existing Obie is demoted by the store on save).
        .alert("Make this your Obie?", isPresented: $pendingInlineObieConfirm) {
            Button("Make Obie") { confirmInlineObie() }
            Button("Cancel", role: .cancel) { cancelInlineObie() }
        } message: {
            Text("Your existing Obie returns to the timeline. Only one Take can be your Obie.")
        }
        // Confirm before deleting (owner 2026-08-16) — the shared alert, raised by
        // `requestDelete` when the setting is on and the Take is not a repeating reminder.
        .deleteConfirmation(pending: $pendingDeleteConfirm) { deleteTake($0) }
        // Recurring-reminder Delete (owner 2026-06-21): this occurrence vs the series.
        // "This occurrence" rolls the reminder forward (series + alarm stay live);
        // "Delete series" removes the whole Take like a normal delete.
        .confirmationDialog(
            "This is a repeating reminder.",
            isPresented: Binding(get: { pendingRecurringDelete != nil },
                                 set: { if !$0 { pendingRecurringDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete this occurrence") {
                if let t = pendingRecurringDelete {
                    // Exit the editor first if this Take is being edited — otherwise a
                    // later save of the stale draft would overwrite (undo) the advance.
                    if ui.editingTakeID == t.id { discardInlineEdit() }
                    vm.advanceRecurring(t)
                }
                pendingRecurringDelete = nil
            }
            Button("Delete series", role: .destructive) {
                if let t = pendingRecurringDelete { deleteTake(t) }
                pendingRecurringDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingRecurringDelete = nil }
        } message: {
            Text("Delete only the next occurrence, or the whole repeating series?")
        }
        // Interim Angle entry (2026-06-18): the full-screen list Angle, opened from the
        // editor's top-right affordance, bound to the live draft so ticks / reorders /
        // deletes ride the inline save. (Final entry point will be the selector ring.)
        .fullScreenCover(isPresented: $anglePresented) {
            angleCover
        }
        // Reminder editor from the keyboard's slot-2 button (owner 2026-06-21): edit a
        // reminder Take's time/cadence, or add one to a note, in place — the same picker
        // the Focus row uses, applied straight to the editing draft.
        .sheet(isPresented: $editingReminder) {
            reminderEditorSheet
        }
    }

    /// The in-editor reminder picker, seeded from the draft's current reminder (or the
    /// user's default timing when adding one). Save writes the draft's `timeReminder`;
    /// Cancel leaves it untouched (we only mutate on Save, so both paths are safe).
    @ViewBuilder
    private var reminderEditorSheet: some View {
        let existing = editDraft?.timeReminder
        ReminderPickerSheet(
            initialDate: existing?.scheduledDate ?? FocusRowView.defaultReminderDate,
            initialAlarm: existing?.alarmEnabled ?? true,
            initialAllDay: existing?.isAllDay ?? false,
            initialRecurrence: existing?.recurrence ?? .none,
            initialWeekdays: existing?.weekdays ?? [],
            initialLocation: editDraft?.locationReminder,
            onSave: { date, alarm, allDay, recurrence, weekdays, location in
                if var d = editDraft {
                    // Either/or (owner 2026-06-24): location takes precedence and clears the
                    // time; otherwise the time "when" applies.
                    if let location {
                        d.locationReminder = location
                        d.timeReminder = nil
                    } else {
                        d.locationReminder = nil
                        d.timeReminder = TimeReminder(
                            scheduledDate: date,
                            notificationIdentifier: d.id.uuidString,
                            alarmEnabled: alarm,
                            isAllDay: allDay,
                            recurrence: recurrence,
                            weekdays: recurrence == .weekly ? weekdays : [])
                            .keepingSeriesDay(of: d.timeReminder)
                    }
                    d.normaliseActivityFloor()
                    editDraft = d
                }
                closeReminderEditor()
            },
            onCancel: { closeReminderEditor() }
        )
    }

    /// Open the reminder editor for the focused draft: remember the focused block, drop
    /// the keyboard (the proven overlay-vs-keyboard ordering — owner lockup 2026-06-18),
    /// then present.
    private func presentReminderEditor() {
        reminderReturnFocus = editFocusedBlockID
        editFocusedBlockID = nil
        editingReminder = true
    }

    /// Dismiss the reminder editor and restore the editor's focus, so the keyboard
    /// returns and the editing state isn't left focus-desynced (owner 2026-06-21).
    private func closeReminderEditor() {
        editingReminder = false
        editFocusedBlockID = reminderReturnFocus
        reminderReturnFocus = nil
    }

    // MARK: - Heading

    /// The device's top safe-area inset, captured at the WINDOW ROOT in
    /// CatchlightApp and delivered via the environment. The app root runs
    /// full-bleed (`.ignoresSafeArea(.container)` — the toolbar design), so the
    /// local safe-area plumbing reports zero here and the heading must dodge
    /// the status bar / Dynamic Island itself.
    ///
    /// History (2026-06-11): do NOT read UIKit window state for this —
    /// `keyWindow` per-body flapped when the keyboard window became key
    /// (killed toolbar hit-testing + keyboard avoidance); a `static let`
    /// UIApplication read trapped in dispatch_once recursion (launch SIGILL).
    /// The root-GeometryReader environment value is the safe source.
    @Environment(\.deviceTopInset) private var deviceTopInset

    /// The device's BOTTOM safe-area inset (home-indicator zone), captured at the
    /// window root. Used to lift the timeline's last-row
    /// toolbar clearance so the final Take still clears the now-raised toolbar.
    @Environment(\.deviceBottomInset) private var deviceBottomInset

    /// The page title follows the activity: Dailies · SEQUENCE · SEARCH. Dailies draws its
    /// own heading (`DailiesHeading`); this names it for the crossfade's identity.
    private var headingTitle: String {
        switch ui.toolbarMode {
        case .resting:   return "Dailies"
        case .filtering: return String(localized: "Sequence")
        case .searching: return String(localized: "Search")
        }
    }

    /// Solid background behind the title, then the heading fade (`headingFade`, 24pt) hugging it (kept
    /// tight so the pinned Obie's circle is clear of it at rest).
    private var heading: some View {
        VStack(spacing: 0) {
            // The title crossfades on a toolbar-mode change (DAILIES → SEQUENCE → SEARCH), and the
            // ZStack is what keeps the MASK out of that crossfade. Without it the
            // `.background(Color.ckBackground)` below was applied to the very view carrying
            // `.id` + `.transition`, so the mask faded WITH the title — and two half-faded opaque
            // layers don't compose to opaque. For ~150ms the mask went see-through and whatever
            // sits behind it showed: the spine wire above the Obie, or a Take scrolled up under
            // the top (owner 2026-07-16; measured off a screen recording — the wire region dipped
            // to 195 luma mid-fade and returned).
            //
            // The ZStack has a stable identity, so only the Text inside it transitions; the mask
            // is a sibling that never fades. Keep it that way: anything that must stay opaque
            // during the title change belongs OUTSIDE the `.id`/`.transition` view.
            ZStack {
                Group {
                    if ui.toolbarMode == .resting {
                        // As drawn: "Dailies" on the left, today's date on the right.
                        DailiesHeading(horizontalInset: CatchlightLayout.dailiesHeadingInset(
                            containerWidth: containerWidth > 0 ? containerWidth : UIScreen.main.bounds.width))
                    } else {
                        // The shared page heading, drawn as the Dailies title.
                        PageHeading(verbatim: headingTitle)
                    }
                }
                    // Recede the title while editing in place; the mask stays opaque so
                    // scrolled-up content still dissolves under the top.
                    .opacity(ui.isEditingInPlace ? 0.12 : 1)
                    // Audit 2026-08, V12: SEQUENCE and SEARCH were modes a VoiceOver
                    // user could enter but not leave. Both sighted exits are invisible
                    // to it — the empty-timeline tap is a UIKit gesture recogniser
                    // rather than an element, and the month divider's strip is hidden —
                    // so the only route back to the full timeline was to guess.
                    //
                    // It hangs on the heading because that is the one element that is
                    // always present and always names the mode you are in, so the way
                    // out sits on the thing that says where you are. `exitToResting()`
                    // is the same call the background tap makes, so the sighted and
                    // spoken exits cannot drift apart.
                    //
                    // `accessibilityActions` (plural) rather than the singular form:
                    // it takes a ViewBuilder, so resting mode offers NO action at all
                    // instead of one that silently does nothing.
                    .accessibilityActions {
                        if ui.toolbarMode != .resting {
                            Button("Show all Takes") { ui.exitToResting() }
                        }
                    }
                    .id(headingTitle)
                    .transition(.opacity)
            }
            // Always the heading's own height. With an Obie pinned the frame below is a fixed
            // height and the page colour under the title is flexible, so the title, which may
            // shrink to fit, gave its height up to it and drew at about three quarters of its size (measured
            // 2026-11-11: 73.7 against 99.7pt wide on an iPhone 17).
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, deviceTopInset + 14)
            .padding(.bottom, 2)
            .background(Color.ckBackground)
            // Feeds `headingClearance` — everything below the heading is positioned off the
            // heading's REAL height, so a heading that grows pushes the Obie down with it.
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            headingBlockHeight = geo.size.height
                            headingBlockScreenY = geo.frame(in: .global).minY
                        }
                        .onChange(of: geo.size.height) { _, h in headingBlockHeight = h }
                        .onChange(of: geo.frame(in: .global).minY) { _, y in headingBlockScreenY = y }
                }
            )
            // Audit 2026-08, V32: the reading order STARTED on the Obie's Iris —
            // the pinned Obie vends before the heading in the flattened container
            // (the V30 dumps show the same order). The page heading reads first;
            // with the toolbar already last (V30), the order is heading → Obie →
            // Takes → toolbar, the owner's settled visual order.
            .accessibilitySortPriority(1)
            if vm.obie != nil && !ui.isEditingInPlace {
                // With a pinned Obie: SOLID right down to the Obie's card top (no fade
                // — the gradient is semi-transparent and lets a scrolling Take peek).
                // The opaque Obie card continues the mask below. Its own Iris is drawn
                // ON TOP of the heading, so this doesn't cover it (owner 2026-06-16).
                // (A 12pt fade was tried here 2026-07-04 to run the spine into the top
                // fade with an Obie, but it let a Take peek above the Obie — reverted.)
                Color.ckBackground
            } else {
                // No Obie — OR editing in place (owner 2026-06-17): use the natural
                // height + the heading fade (`headingFade`) so a grown focused Take dissolves under the
                // top, exactly like the no-Obie timeline, instead of vanishing at the
                // Obie heading's hard mid-screen edge. (The pinned Obie + insets stay
                // put, so the focused Take's position doesn't jump.)
                Self.headingFade()
            }
        }
        // ONLY when an Obie is pinned, the solid mask extends down to NEAR the Obie's
        // card BOTTOM edge (owner 2026-06-16) — not the top edge, because the card's
        // rounded top corners curve below it and leave a sliver where scrolling Takes
        // peeked. Anchoring to the bottom (measured, so it scales with a long Obie)
        // guarantees every corner is above the mask edge. The −12 pulls the mask edge
        // up 12px from the true bottom (owner 2026-06-17: a 6px nudge up from the prior
        // −6 to clear a small scroll-edge ugliness). Natural height when there's no Obie.
        .frame(height: (vm.obie != nil && !ui.isEditingInPlace)
                       ? deviceTopInset + headingClearance + max(0, pinnedObieZoneHeight - Self.obieMaskLift)
                       : nil,
               alignment: .top)
        // Below the pinned Obie, a barely-there fade (`obieFade`), starting right at the
        // Obie card's bottom edge, so a Take scrolling up fades away as it reaches the Obie
        // instead of showing its lower half sliced against it. It was the toolbar's fade, a card
        // gap deep, which read as harsh and too low (owner 2026-11-11). The mask stops
        // `obieMaskLift` above the Obie zone's bottom edge: the page colour carries on behind the
        // card to the card's own bottom edge, so nothing shows past its rounded corners, and the
        // fade starts there. It never reaches a resting Take: at the compact spacing the gap is 10, so it
        // stops there. It takes no touches.
        .overlay(alignment: .bottom) {
            if vm.obie != nil && !ui.isEditingInPlace {
                // The measured Obie zone includes the row's own space below its card, so the card's
                // bottom edge is `rowVerticalInset` above the zone's. The page colour runs to that
                // edge exactly and the fade starts there. Running it to the zone's edge drew a hard
                // line 6pt below the card once the fade was light (measured 2026-11-11).
                let solid = Self.obieMaskLift - Self.rowVerticalInset
                let depth = min(Self.obieFadeHeight, cardGap)
                VStack(spacing: 0) {
                    Color.ckBackground.frame(height: solid)
                    Self.obieFade(height: depth)
                }
                    .offset(y: solid + depth)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: headingTitle)
        // The mask zone ABSORBS taps and reads as timeline background (owner 2026-07-16). It was
        // `.allowsHitTesting(false)`, so a tap here fell through to whatever Take had scrolled up
        // UNDER the mask — selecting a card the user couldn't see. Now it's a way out instead:
        // exit a Sequence, or commit an open edit. That last part matters — the tap used to reach
        // the save-catcher below, and absorbing it here must not lose that (hence the shared
        // `timelineBackgroundTap`).
        //
        // The pinned Obie is drawn AFTER the heading in the ZStack, so it still owns its hit
        // region and keeps its taps + swipe, including where this frame extends down behind it.
        //
        // The mask leaking mid-crossfade (a Take, then the spine wire, flashing through) was NOT
        // this gesture — it was the title's `.background` riding the `.transition`, fixed with the
        // ZStack above and measured off a screen recording.
        .contentShape(Rectangle())
        .onTapGesture { timelineBackgroundTap() }
        // SEQUENCE and SEARCH read as one spoken heading. Dailies labels its own title and
        // date, so the override stays off there, or the date would be read as "Dailies".
        .accessibilityAddTraits(ui.toolbarMode == .resting ? [] : .isHeader)
        .accessibilityLabel(Text(headingTitle.capitalized), isEnabled: ui.toolbarMode != .resting)
    }

    /// The PINNED Obie (owner 2026-06-16) — a static element sitting at the SAME
    /// position a plain first Take would (`deviceTopInset + headingClearance`), so the
    /// top item is in the same place with or without an Obie. Scrolling Takes pass
    /// behind its solid background and dissolve under the fade below it. It keeps its
    /// swipe actions, so it stays interactive (the heading title/fade above do not).
    /// Whether the pinned Obie slot yields while an edit is open — ALWAYS, now. For another Take
    /// it would ghost over the faded timeline; for the Obie ITSELF the floating card is the editor,
    /// so a visible pinned slot is a duplicate (two live editors on one draft, device 2026-07-16).
    private func pinnedObieStandsDown(_ obie: Take) -> Bool { ui.isEditingInPlace }

    @ViewBuilder
    private var pinnedObie: some View {
        if let obie = vm.obie {
            // The Obie's own card is OPAQUE, so it alone hides Takes scrolling up
            // behind it — no solid backing and no fade (both read as a page-coloured
            // band obscuring the timeline; owner 2026-06-16).
            // A ScrollView is GREEDY: left unframed it takes the whole viewport, so "wrap it
            // but disable the scroll" is not a no-op. So the scroll must not EXIST unless the
            // Obie actually overflows the cap. Below the cap (every ordinary Obie, at every
            // text size) this is the plain view; only an over-tall Obie scrolls.
            let overflows = pinnedObieNaturalHeight > 0
                && pinnedObieZoneHeight > 0
                && pinnedObieNaturalHeight > pinnedObieZoneHeight + 0.5

            // Pin to natural height — the swipe fill is `maxHeight: .infinity`, which would
            // otherwise stretch this to fill the screen out here. Measured unconstrained (in
            // the scrolling branch the content still lays out naturally), so the measurement
            // never feeds back on the frame derived from it.
            let measuredRow = row(for: obie)
                .fixedSize(horizontal: false, vertical: true)
                .id(obie.id)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { pinnedObieNaturalHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in pinnedObieNaturalHeight = h }
                    }
                )

            // Grouped so the shared modifiers below apply to BOTH branches.
            Group {
                if overflows {
                    ScrollView {
                        measuredRow
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.hidden)
                    .frame(height: pinnedObieZoneHeight)
                } else {
                    measuredRow
                }
            }
                // Sit at the standard first-item position (matches a plain first Take).
                .padding(.top, deviceTopInset + headingClearance)
                // While editing ANOTHER Take, the pinned Obie goes fully invisible
                // (not just the row's 0.12 mask) — it sits ON TOP of the scroll, so at
                // 12% a focused Take scrolling behind it reads as a ghost (owner
                // 2026-06-17). Hidden, not removed, so it fades with the mask and its
                // measured height (the scroll inset) is preserved — no position jump.
                //
                // NEW timeline: the floating card is the editor for EVERY Take, so the pinned slot
                // must stand down for its own Take too — otherwise the read card sits at the top
                // while the editor floats below it: the SAME Obie twice (device 2026-07-16).
                .opacity(pinnedObieStandsDown(obie) ? 0 : 1)
                .allowsHitTesting(!pinnedObieStandsDown(obie))
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        Text("Your first Take is waiting.")
            .ckBody(.light, size: 17, relativeTo: .body)
            .foregroundStyle(Color.ckTextSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Your first Take is waiting.")
    }

    // MARK: - Timeline

    /// Stack of quiet, non-blocking notice strips inserted above the timeline.
    /// Order (top → bottom): conflicts (Task 6.15), storage error, sync error,
    /// quarantine notice (Task 3.9). All share the conflict banner's geometry at the default size.
    /// An over-tall stack (accessibility sizes) is capped and scrolls within its own zone —
    /// see `topStripsZoneHeight`.
    @ViewBuilder
    private var topStrips: some View {
        // Measured INSIDE the scroll, so the number is the stack's own height and never the
        // capped frame's — the same no-feedback-loop shape the pinned Obie uses.
        let measured = VStack(spacing: 0) {
            conflictBanner
            missingPhraseBanner
            lapseBanner
            remindersSilencedBanner
            storageErrorStrip
            syncErrorStrip
            quarantineNoticeStrip
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { topStripsNaturalHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in topStripsNaturalHeight = h }
            }
        )

        let overflows = topStripsNaturalHeight > 0
            && topStripsZoneHeight > 0
            && topStripsNaturalHeight > topStripsZoneHeight + 0.5

        Group {
            if overflows {
                ScrollView { measured }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.hidden)
                    .frame(height: topStripsZoneHeight)
                    // The XCUITest handle for the capped stack (NoticeStripTextSizeUITests):
                    // present only when the stack scrolls, so a test can tell the two apart.
                    .accessibilityIdentifier("notice-strips")
            } else {
                measured
            }
        }
        // Dodge the status bar / Dynamic Island (owner 2026-06-27). The app root is
        // full-bleed (`.ignoresSafeArea(.container)`), so this `.safeAreaInset(.top)`
        // has no top safe area to sit below and lands the strips UNDER the island, where
        // a sync/conflict/error notice is clipped and unreadable. Pad down by the same
        // `deviceTopInset` the heading uses to clear the bar — but ONLY when a strip is
        // actually showing, so an empty stack reserves no height and the timeline isn't
        // pushed down at rest.
        .padding(.top, hasTopStrip ? deviceTopInset : 0)
    }

    /// At accessibility text sizes a notice strip wraps to several large lines, and with the
    /// keyboard up there is no room for it AND the editor below the heading: the card's minimum
    /// height wins and it grows under the fade, hiding its Iris (measured: a 169pt strip
    /// leaving 42pt of room). So the strips stand down while typing at those sizes and return when
    /// the keyboard goes (owner's choice 2026-09-30). Default sizes keep them while typing.
    private var topStripsStandDown: Bool {
        ui.isEditingInPlace && dynamicSize.isAccessibilitySize
            && keyboardTopY < UIScreen.main.bounds.height
    }

    /// Whether ANY top notice strip is currently visible — gates the status-bar dodge
    /// above so the inset reserves space only when there's something to show. Mirrors the
    /// individual strips' own visibility conditions (conflict / lapse / storage / sync /
    /// quarantine); keep in sync if a strip's trigger changes.
    private var hasTopStrip: Bool {
        conflicts.attentionCount > 0
            || app.phraseMissing
            || app.subscriptionStatus == .lapsed
            || remindersSilenced
            || vm.lastError != nil
            || app.lastSyncError != nil
            || app.quarantinedCount > 0
    }

    /// This install holds a master key but NO privacy phrase, so its Takes
    /// cannot be recovered anywhere else. The app WORKS — the master key still
    /// decrypts everything — which is exactly why the state went unreported: nothing
    /// is broken to the eye, and `MnemonicKeychain.exists()` was consulted only in
    /// Settings → Privacy phrase. **The product defect
    /// is the SILENCE, not the missing phrase.**
    ///
    /// It offers Export because that is the ONLY mitigation that exists today, and it
    /// round-trips losslessly through Import. Export is deliberately behind a
    /// confirmation rather than one tap: the file is PLAINTEXT, which for an app whose
    /// proposition is that nobody else can read your notes should never be handed out
    /// silently; and an export is NOT a recovery phrase — importing re-creates Takes
    /// as new entries rather than restoring this account.
    ///
    /// ⚠️ COPY IS A DRAFT — the wording of the banner and of both truths in the
    /// confirmation is the owner's to settle.
    @ViewBuilder
    private var missingPhraseBanner: some View {
        if app.phraseMissing {
            // 🚨 Above Large the row STACKS (measured 2026-09-04). Side by side, the icon, the
            // text and the Export button share one line, and the text column narrows until the
            // banner read "No privacy phrase..." and nothing else at AX5 - the recovery route,
            // which is the entire point of the banner, was gone. Same `> .large` threshold as
            // the rest of the screen. Below it the row is unchanged.
            let stacked = dynamicSize > .large
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Image(systemName: "key.slash")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.ckRuby)
                    .accessibilityHidden(true)
                Text("No Privacy phrase on this device. Export now, then Settings > Start over.")
                    .ckBody(.regular, size: 14, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextPrimary)
                    // Stacked, the text owns the full width and must not be clipped: the
                    // instruction IS the banner. Side by side it stays capped so the button
                    // keeps its room.
                    .lineLimit(stacked ? nil : 3)
                    .fixedSize(horizontal: false, vertical: stacked)
                if !stacked { Spacer(minLength: 8) }
                Button { showMissingPhraseExportConfirm = true } label: {
                    Text("Export now")
                        .ckBody(.medium, size: 14, relativeTo: .body)
                        .foregroundStyle(Color.ckAccent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("missing-phrase-banner-export")
                .accessibilityLabel("Export your Takes")
                .accessibilityHint("Saves a readable copy. Not a Privacy phrase.")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .background(Color.ckRuby.opacity(NoticeStripBand.missingPhrase(dark: scheme == .dark)))
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .confirmationDialog("Export a readable copy?",
                                isPresented: $showMissingPhraseExportConfirm,
                                titleVisibility: .visible) {
                Button("Export anyway") {
                    guard let takes = vm.takesForExport() else { return }
                    ExportCoordinator.presentShareSheet(takes: takes)
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("The file is readable text and it does not contain a Privacy phrase. Use Start over and Import from a file to re-import your Takes. Delete the export once your Takes are back.")
            }
        }
    }

    /// Read-only banner shown while the user is `.lapsed` (Tasks 6.20 / 6.22).
    /// Offers two parallel actions: resubscribe (opens the paywall) and export
    /// (subscription-independent — never gated). This is the lapse-mode entry
    /// point the decisions doc §5 specifically calls out.
    @ViewBuilder
    private var lapseBanner: some View {
        if app.subscriptionStatus == .lapsed {
            HStack(spacing: 10) {
                Image(systemName: "lock")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.ckAccent)
                    .accessibilityHidden(true)
                Text("Read-only. Your Takes are still yours.")
                    .ckBody(.regular, size: 14, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    guard let takes = vm.takesForExport() else { return }
                    ExportCoordinator.presentShareSheet(takes: takes)
                } label: {
                    Text("Export")
                        .ckBody(.medium, size: 14, relativeTo: .body)
                        .foregroundStyle(Color.ckAccent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lapse-banner-export")
                .accessibilityLabel("Export your Takes")
                Button {
                    ui.isPaywallPresented = true
                } label: {
                    Text("Subscribe")
                        .ckBody(.medium, size: 14, relativeTo: .body)
                        .foregroundStyle(Color.ckAccent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lapse-banner-subscribe")
                .accessibilityLabel("Resubscribe to Catchlight")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .background(Color.ckAdd.opacity(NoticeStripBand.accent))
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    /// iOS notifications are off for Catchlight while a Take has a reminder set to alert, so
    /// that reminder will never show. Turning them off in iOS Settings used to stop every
    /// reminder with nothing said in the app (only the diagnostics log recorded it). The
    /// button opens Catchlight's page in iOS Settings, where notifications are turned on.
    /// Once the user closes the strip with its ×, it stays closed for good. The editors' own
    /// note still says when a reminder can't alert.
    @AppStorage(ReminderScheduler.silencedBannerDismissedKey) private var remindersSilencedDismissed = false

    private var remindersSilenced: Bool {
        !remindersSilencedDismissed && ReminderScheduler.remindersSilenced(status: app.notificationStatus,
                                            anyAlerting: vm.anyAlertingReminder)
    }

    @ViewBuilder
    private var remindersSilencedBanner: some View {
        if remindersSilenced {
            stripLayout {
                Image(systemName: "bell.slash")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.ckAccent)
                    .accessibilityHidden(true)
                Text("Enable notifications")
                    .ckBody(.regular, size: 14, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextPrimary)
                    .modifier(StripMessageLines(wraps: stripMessageWraps, padded: !stripsStack))
                if !stripsStack { Spacer(minLength: 8) }
                HStack(spacing: 10) {
                    Button {
                        NotificationSettings.open()
                    } label: {
                        Text("Turn on")
                            .ckBody(.medium, size: 14, relativeTo: .body)
                            .foregroundStyle(Color.ckAccent)
                            .frame(minWidth: CatchlightLayout.minTouchTarget, minHeight: CatchlightLayout.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reminders-silenced-turn-on")
                    .accessibilityLabel("Turn on notifications")
                    .accessibilityHint("Opens iOS Settings.")
                    Button {
                        withAnimation(reduceMotion ? nil : .default) { remindersSilencedDismissed = true }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.ckTextSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The 44pt hit area hangs into the strip's trailing padding, so the glyph sits
                    // where the padding would end and "Turn on" keeps its own hit area.
                    .padding(.trailing, -14)
                    .accessibilityIdentifier("reminders-silenced-dismiss")
                    .accessibilityLabel("Dismiss")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, stripsStack ? 8 : 0)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.ckAdd.opacity(NoticeStripBand.accent))
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    /// Quiet amber banner at the top of the timeline shown while conflicts await
    /// resolution. Inserted via `.safeAreaInset(edge: .top)` so the timeline rows
    /// shift down cleanly rather than overlapping. (Task 6.15)
    @ViewBuilder
    private var conflictBanner: some View {
        let count = conflicts.attentionCount
        // Two-version conflicts keep their wording; once an unverified copy is in the mix the
        // accurate thing to say is only that a choice is waiting (2026-09-30).
        // The count is a plural variation in the catalog, not English grammar built here.
        let message = conflicts.unverified.isEmpty
            ? String(localized: "\(count) Takes changed on another device.")
            : String(localized: "\(count) Takes need a decision.")
        if count > 0 {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.ckAccent)
                    .accessibilityHidden(true)
                Text(message)
                    .ckBody(.regular, size: 14, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextPrimary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    ui.isConflictSheetPresented = true
                } label: {
                    Text("Review")
                        .ckBody(.medium, size: 14, relativeTo: .body)
                        .foregroundStyle(Color.ckAccent)
                        .frame(minWidth: CatchlightLayout.minTouchTarget, minHeight: CatchlightLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(message) Double-tap to review.")
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .background(Color.ckAdd.opacity(NoticeStripBand.accent))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - Task 3.9 error strips

    /// Above the default text size the message wraps to as many lines as it needs. Cut off at
    /// two, Dismiss removed a notice the user never read.
    private var stripMessageWraps: Bool { dynamicSize > .large }

    /// At accessibility sizes the message also takes the full width, with the buttons under it.
    /// Only there: these are the sizes where the strips stand down while typing
    /// (`topStripsStandDown`). Stacked below them, two strips left the editor too little room
    /// and hid its Iris.
    private var stripsStack: Bool { dynamicSize.isAccessibilitySize }

    private var stripLayout: AnyLayout {
        stripsStack
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    /// Shared chrome for every non-blocking strip on the timeline. Identical
    /// geometry to the conflict banner at the default text size; only colour, icon
    /// and copy differ.
    private func noticeStrip(icon: String,
                             text: String,
                             tint: Color,
                             background: Color,
                             accessibilityLabel: String,
                             onDismiss: @escaping () -> Void) -> some View {
        stripLayout {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .ckBody(.regular, size: 14, relativeTo: .subheadline)
                .foregroundStyle(Color.ckTextPrimary)
                .modifier(StripMessageLines(wraps: stripMessageWraps, padded: !stripsStack))
                // Compose the message + Dismiss button into one VO element so the
                // user hears the full notice and then lands on the action, instead
                // of stepping through "exclamationmark, body text, Dismiss" hops.
                .accessibilityLabel("\(accessibilityLabel). \(text)")
                .accessibilityAddTraits(.isStaticText)
            if !stripsStack { Spacer(minLength: 8) }
            Button(action: onDismiss) {
                Text("Dismiss")
                    .ckBody(.medium, size: 14, relativeTo: .body)
                    .foregroundStyle(tint)
                    .padding(.horizontal, 4)
                    .frame(minHeight: CatchlightLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss \(accessibilityLabel)")
            .accessibilityHint("Double-tap to dismiss this notice.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, stripsStack ? 8 : 0)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// Storage-failure strip — fired by failures bubbled through `DailiesViewModel.lastError`.
    /// Auto-dismisses after 5 seconds.
    @ViewBuilder
    private var storageErrorStrip: some View {
        if let message = vm.lastError {
            noticeStrip(
                icon: "exclamationmark.circle",
                text: message,
                tint: Color.ckRuby,
                background: Color.ckRuby.opacity(NoticeStripBand.ruby),
                accessibilityLabel: "storage error",
                onDismiss: { vm.clearError() }
            )
            .task(id: message) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if vm.lastError == message { vm.clearError() }
            }
        }
    }

    /// Sync-failure strip — friendly summary set by `AppModel.reportSyncError`.
    /// Auto-dismisses after 8 seconds (longer than storage because the user has
    /// less context for what's happening in the background).
    @ViewBuilder
    private var syncErrorStrip: some View {
        if let message = app.lastSyncError {
            noticeStrip(
                icon: "exclamationmark.circle",
                text: message,
                tint: Color.ckRuby,
                background: Color.ckRuby.opacity(NoticeStripBand.ruby),
                accessibilityLabel: "sync error",
                onDismiss: { app.clearSyncError() }
            )
            .task(id: message) {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if app.lastSyncError == message { app.clearSyncError() }
            }
        }
    }

    /// Quarantine notice — surfaces when `pullInbound()` skipped one or more
    /// Takes due to HMAC failure. UUIDs are NOT exposed; only a count.
    @ViewBuilder
    private var quarantineNoticeStrip: some View {
        let count = app.quarantinedCount
        if count > 0 {
            let copy = String(localized: "\(count) Takes couldn't be verified and were skipped.")
            noticeStrip(
                icon: "lock.slash",
                text: copy,
                tint: Color.ckRuby,
                background: Color.ckRuby.opacity(NoticeStripBand.ruby),
                accessibilityLabel: "quarantine notice",
                onDismiss: { app.clearQuarantineNotice() }
            )
        }
    }

    /// THE timeline (Pillar 2, default since M7): the recycling UIKit collection, fed the real
    /// month groups, card column, density gap, and heading/toolbar insets. The pinned Obie and
    /// heading still come from the surrounding body.
    private var timeline: some View {
        UIKitTimeline(
            groups: monthGroups.map { TimelineMonthGroup(id: $0.key, title: $0.month, takes: $0.takes) },
            addColumnX: addColumnX,
            cardGap: cardGap,
            activeMonthKey: ui.filterMonth,
            onToggleMonthFilter: { key in
                withAnimation(.easeInOut(duration: 0.2)) { ui.toggleMonthFilter(key) }
            },
            // Snoozed overdue Takes start their time line with "Snoozed" rather than "Overdue".
            // Not derivable from the Take, so it has to be handed over.
            snoozedIDs: vm.snoozedReminderIDs,
            topInset: newTimelineTopInset,
            bottomInset: CatchlightLayout.toolbarClearance + deviceBottomInset
                + (ui.toolbarMode == .filtering ? DailiesToolbarMetrics.chipRowClearance : 0),
            onToggleDone: { take in
                guard app.ensureEditable(take.id) else { return }
                vm.toggleDone(take)
            },
            onDelete: { take in
                guard app.ensureEditable(take.id) else { return }
                requestDelete(take)
            },
            // Iris tap → bloom the Focus row at the tapped Iris (window coords
            // match RootView's full-screen overlay).
            onTapCircle: { take, cardFrame in
                // A Take waiting for a conflict choice is read-only: no Focus row.
                guard app.ensureNotHeld(take.id) else { return }
                ui.openFocusRow(for: take, cardFrame: cardFrame)
            },
            // Iris long-press toggles Obie (owner 2026-07-04): demote is not gated,
            // designate is. Mirrors DailiesView.rowContent's onLongPressCircle.
            onLongPressCircle: { take in
                if take.isObie {
                    guard app.ensureNotHeld(take.id) else { return }
                    vm.demoteObie(take); return
                }
                guard app.ensureEditable(take.id) else { return }
                vm.designateObie(take, replaceExisting: false)
            },
            // Card context-menu extras (resting-row set) — mirror rowContent. Mark-done
            // and Delete reuse onToggleDone/onDelete above.
            onSetImportant: { take in
                guard app.ensureEditable(take.id) else { return }
                vm.toggleImportant(take)
            },
            onMakeObie: { take in
                guard app.ensureEditable(take.id) else { return }
                vm.designateObie(take, replaceExisting: false)
            },
            onExport: { take in
                ExportCoordinator.presentShareSheet(takes: [take])
            },
            // M4.1 — tap a card begins edit-in-place, or commits an open edit when tapping
            // a DIFFERENT Take (mirrors rowContent.onTapText). New-Take is unaffected here;
            // it rides the keyboard-anchored `newTakeBlockCard` overlay.
            onTapText: { take in
                if ui.isEditingInPlace {
                    if ui.editingTakeID != take.id { saveInlineEdit() }
                    return
                }
                beginInlineEdit(take)
            },
            onTapBackground: { timelineBackgroundTap() },
            // M4.6 — fade + disable the collection while editing (cards recede, taps fall
            // through to the save catcher). Covers both existing-edit and new-Take.
            isEditing: ui.isEditingInPlace,
            // Rows leave the accessibility tree behind EITHER overlay (audit
            // 2026-08: RV-4/VC3 for the editor, V5 for the Focus row) —
            // set at the UIKit level, where the row elements are actually
            // vended; the SwiftUI wrapper modifier was measured not to reach them.
            axHidden: ui.isEditingInPlace || ui.isFocusRowPresented,
            // Task 6.19 (re-wired 2026-07-23): the Spotlight deep-link target. The
            // pinned Obie never enters the collection — its flash rides rowContent's
            // background and is cleared by the onChange below — so it's filtered out
            // here rather than left pending in the VC forever.
            revealTargetID: ui.revealTargetTakeID == vm.obie?.id ? nil : ui.revealTargetTakeID,
            onRevealHandled: { ui.revealTargetTakeID = nil },
            // V44: focus-only return after the editor closes (see `focusReturnTakeID`).
            focusTargetID: focusReturnTakeID,
            onFocusHandled: { focusReturnTakeID = nil },
            // Manual arrangement — the drag handle and interactive move.
            isReorderable: canReorder,
            onReorder: { movedID, displayOrder in
                guard app.ensureEditable(movedID) else { return }
                commitReorder(of: movedID, displayOrder: displayOrder)
            },
            onNudge: { take, delta in
                guard app.ensureEditable(take.id) else { return }
                nudge(take, by: delta)
            },
            focusGrowth: ui.focusRowGrowth
        )
    }

    /// The editing card for the new timeline. A NEW Take and an existing-Take edit are the
    /// SAME card (the M5a consistency pass, owner 2026-07-15 — a top-anchored editor ran its
    /// bottom off-screen under the keyboard, "the edit-Take card has no bottom").
    ///
    /// Everything about it — the keyboard anchoring, the caret descent, the downward drop, the
    /// grow-up and the cap — now lives in the shared `TakeEditCard`, which the Storyboard uses
    /// too (M5b, 2026-07-16), so the owner-tuned geometry has ONE home and cannot drift between
    /// the two screens. The old top-anchored `newTimelineEditOverlay` / `editPanel` path that
    /// the consistency pass retired is deleted with it.
    /// A tap on the timeline BACKGROUND — every part of the screen that isn't a Take. Three
    /// callers: the collection's empty space, a month divider's blank strip, and the heading
    /// mask zone. One home so they can't drift apart (they read as one surface to the user).
    ///
    /// The editing branch is what the heading needs: while editing, the mask zone used to fall
    /// through to the save-catcher, and the heading absorbing taps must not lose that. The
    /// collection never reaches that branch (the catcher sits above it), which is harmless.
    /// Persist a finished drag. The timeline hands back the new DISPLAY order, which is the
    /// canonical arrangement reversed under Newest first — reverse it back before handing it
    /// to `ManualOrder`, whose number line is always oldest-first.
    ///
    /// The moved Take's index in the canonical list IS the destination index into the list
    /// without it: removing it and re-inserting at that index reproduces exactly this order.
    private func commitReorder(of movedID: UUID, displayOrder: [UUID]) {
        let canonical = takeSort == .oldestFirst ? displayOrder : Array(displayOrder.reversed())
        guard let destination = canonical.firstIndex(of: movedID) else { return }
        vm.moveTake(movedID, to: destination)
    }

    /// VoiceOver's "Move up" / "Move down": one place in DISPLAY order, then through the same
    /// commit path as a drag, so both routes can't disagree about what a move means.
    private func nudge(_ take: Take, by delta: Int) {
        var ids = displayedTakes.map(\.id)
        guard let from = ids.firstIndex(of: take.id) else { return }
        let to = from + delta
        guard ids.indices.contains(to) else { return }   // already at an end
        ids.remove(at: from)
        ids.insert(take.id, at: to)
        commitReorder(of: take.id, displayOrder: ids)
    }

    /// The fade a Take goes into under the heading: the page colour to clear, 24pt deep, eased
    /// so neither end shows a line (owner 2026-11-11: "could it be a bit more gradual?"; values
    /// from the Art Director). 24 fits the clear space between the heading and a resting first
    /// Take, measured at 29pt on an iPhone 17 and an iPhone 16.
    static let headingFadeHeight: CGFloat = 24
    /// The page colour's strength down the heading fade, top to bottom, evenly spaced.
    static let headingFadeStops: [Double] = [1, 0.8, 0.45, 0.15, 0]

    /// The fade under the pinned Obie: barely there, so a Take only softens as it passes under
    /// the Obie's edge (owner 2026-11-11: "ever so subtle, just barely visible"). The opaque
    /// Obie card does the hiding; this only takes the hard edge off. Up to 16pt deep (never more
    /// than a card gap), starting at 30% of the page colour, on the same eased shape.
    static let obieFadeHeight: CGFloat = 16
    static let obieFadeStops: [Double] = [0.30, 0.22, 0.12, 0.04, 0]

    /// The heading fade, in `color` for a page that isn't the page colour (the Shot List's).
    /// Every page heading over scrolling content uses it (owner 2026-11-12).
    static func headingFade(height: CGFloat = headingFadeHeight, color: Color = .ckBackground) -> some View {
        pageFade(stops: headingFadeStops, height: height, color: color)
    }
    static func obieFade(height: CGFloat = obieFadeHeight) -> some View {
        pageFade(stops: obieFadeStops, height: height, color: .ckBackground)
    }
    /// `color` at each strength in `stops`, evenly spaced from top to bottom.
    private static func pageFade(stops: [Double], height: CGFloat, color: Color) -> some View {
        LinearGradient(stops: stops.enumerated().map { i, a in
                           .init(color: color.opacity(a),
                                 location: CGFloat(i) / CGFloat(max(stops.count - 1, 1)))
                       },
                       startPoint: .top, endPoint: .bottom)
            .frame(height: height)
    }

    /// How far above the pinned Obie card's bottom edge the solid mask stops (see the mask's
    /// frame), so its rounded corners are always covered.
    static let obieMaskLift: CGFloat = 12
    /// The space a timeline row keeps above and below its card (`SwipeActionRow`'s
    /// `contentVerticalInset`).
    static let rowVerticalInset: CGFloat = 6

    private func timelineBackgroundTap() {
        if ui.isEditingInPlace { saveInlineEdit(); return }
        if ui.toolbarMode == .filtering || ui.toolbarMode == .searching { ui.exitToResting() }
    }

    private var newTakeBlockCard: some View {
        KeyboardTakeEditor(
            draft: editDraftBinding,
            focusedBlockID: $editFocusedBlockID,
            leadingInset: CatchlightLayout.cardMargin,
            // Seal the UIKit text view while the fan is up (audit 2026-08, V31): the
            // fan's RootView-level hide covers this card's SwiftUI elements but does
            // not reach the UIKit-vended text, so VoiceOver focus landed on the text
            // behind the veil. Same channel as the timeline rows.
            axHidden: ui.isFocusRowPresented,
            holdsPlace: { [ui = ui] in ui.isFocusRowPresented },
            onOpenAngle: { editFocusedBlockID = nil; anglePresented = true },
            onEditReminder: { presentReminderEditor() },
            onDiscard: { discardInlineEdit() },
            // Iris tap → the Focus row, against the LIVE DRAFT so it reflects unsaved
            // shaping and its commit routes back through the draft rather than the store
            // (owner 2026-06-17; `RootView` keys that off `ui.editingTakeID`). Drop the keyboard
            // first, exactly as the old timeline's row does before blooming the fan: left up under
            // the row, it fought the overlay and the Remind picker (owner lockup 2026-06-18). The
            // commit gives it back to the block it was in (`applyInlineFanCommand`).
            onTapIris: { cardFrame in
                ringReturnFocus = editFocusedBlockID
                // No spotlight card — this IS the editor (owner 2026-07-16). The fan still blooms
                // at the Iris; it just doesn't redraw the Take as a read card over the veil.
                // The row opens BEFORE the keyboard drops: clearing the focus hides the keyboard
                // at once, and the card holds its place only if the row is already open by then
                // (measured: the hide arrived before the row opened, and the card followed it).
                ui.openFocusRow(for: editDraft ?? Take(), cardFrame: cardFrame, showsCard: false)
                editFocusedBlockID = nil
            }
        )
    }


    private func row(for take: Take) -> some View {
        // Swipe actions (2026-06-16): swipe LEFT → Delete (all rows), swipe RIGHT →
        // Mark done (Tasks only — `complete` has no meaning on a plain Note). The
        // same mutations stay on the long-press context menu as the VoiceOver /
        // fallback path; this is the discoverable, iOS-native promotion of them.
        //
        // The action band spans from the card's leading edge to the SCREEN's
        // trailing edge: only `.leading` padding is on the wrapper, while the card's
        // 20pt right margin moves INSIDE the content. That lets the Delete fill flush
        // to the screen edge on a full swipe (was stopping 20pt short), while the
        // card looks identical at rest. `contentVerticalInset: 6` matches
        // TakeRowView's `.padding(.vertical, 6)` so the reveal mirrors the card's
        // height exactly (it already tracks the card's content-driven growth).
        SwipeActionRow(
            id: take.id,
            // Done is offered for any settle-able Take — a Task OR a reminder (owner
            // 2026-06-21). Previously Task-only, so an overdue/future reminder had no
            // swipe-Done at all. Routes through `toggleDone` (the whole-Take settle the
            // long-press menu uses), so a reminder's `isDone` flips: the card greys and
            // an overdue reminder clears its ruby. `isMarkedDone` (not `isComplete`)
            // drives the label so a reminder reads correctly.
            leading: take.canBeMarkedDone
                ? SwipeAction(
                    title: take.isMarkedDone ? "Not done" : "Done",
                    systemImage: take.isMarkedDone ? "arrow.uturn.left" : "checkmark",
                    tint: .ckEmber,            // Task accent — owner to confirm on device
                    style: .standard,
                    perform: {
                        guard app.ensureEditable(take.id) else { return }
                        vm.toggleDone(take)
                    }
                )
                : nil,
            trailing: SwipeAction(
                title: "Delete",
                systemImage: "trash",
                tint: .ckRuby,                 // HiFi alert red — owner to confirm on device
                // A repeating reminder asks "this occurrence vs the series" first, so it
                // must NOT fly off on swipe (the row stays if "this occurrence" wins) —
                // `.standard` triggers the dialog; a normal Take keeps the destructive
                // slide-off (owner 2026-06-21).
                // Neither a repeating reminder NOR a confirmed delete may fly the row off
                // on the swipe: both put a question on screen first, and the row has to
                // still be there if the answer is no (owner 2026-06-21, extended to the
                // confirmation 2026-08-16). An unconfirmed delete keeps the destructive
                // slide-off.
                style: take.timeReminder?.repeats == true || confirmBeforeDelete
                    ? .standard : .destructive,
                isDelete: true,
                perform: {
                    guard app.ensureEditable(take.id) else { return }
                    requestDelete(take)
                }
            ),
            openRowID: $openSwipeRowID,
            leadingInset: CatchlightLayout.cardMargin,
            trailingInset: CatchlightLayout.cardMargin,
            contentVerticalInset: Self.rowVerticalInset
        ) { swipeOffset in
            // BOTH margins live inside the content so the wrapper spans the full
            // screen width — letting each action fill reach its screen edge. The
            // card's leading edge is `CatchlightLayout.cardMargin` in, like the toolbar's. `swipeOffset`
            // slides the card and the Iris inside it.
            rowContent(for: take, cardSwipeOffset: swipeOffset)
                .padding(.leading, CatchlightLayout.cardMargin)
                .padding(.trailing, CatchlightLayout.cardMargin)
        }
        // Edit-in-place (owner 2026-06-17): mask every row except the one under
        // focus — the "Iris-touch focus" applied to editing. The timeline still
        // scrolls (the focused row scrolls with it); masked rows stay tappable so a
        // tap on one commits the edit (see `rowContent`'s tap handlers).
        .opacity(ui.isEditingInPlace && ui.editingTakeID != take.id ? 0.12 : 1)
    }

    // MARK: - Edit-in-place actions

    /// A non-optional binding into `editDraft` for the inline editor. The fallback
    /// `Take()` is never reached in practice — `beginInlineEdit` sets `editDraft`
    /// before `editingTakeID`, so the editor only renders once the draft exists.
    /// The draft binding handed to the editor. The setter is GUARDED on the draft still existing:
    /// `BlockEditor` is UIKit-backed and its coordinator OUTLIVES the SwiftUI teardown, so a late
    /// write arriving after `saveInlineEdit`/`discardInlineEdit` cleared the draft would RESURRECT
    /// it through this setter and re-open the editor on an already-saved Take. The same shape (an
    /// unguarded binding into a long-lived UIKit coordinator) crashed `LockedCaptureView` on
    /// device, 2026-07-16. Safe because every begin-edit path assigns `editDraft` DIRECTLY —
    /// nothing starts an edit through this setter.
    private var editDraftBinding: Binding<Take> {
        Binding(get: { editDraft ?? Take() },
                set: { if editDraft != nil { editDraft = $0 } })
    }

    /// The applicable Angle's full-screen presentation, bound to the live `editDraft`.
    /// (Only the list Angle exists today; it applies whenever the draft has check items.)
    @ViewBuilder
    private var angleCover: some View {
        if let angle = AngleRegistry.applicable(to: editDraft ?? Take()).first {
            // Closing the Angle commits and EXITS the edit (owner 2026-06-19) —
            // otherwise it dropped back onto the keyboard-less focused Take (the
            // "dead screen"). The Angle's ticks rode the draft, so the save keeps them.
            angle.makePresentation(editDraftBinding) {
                anglePresented = false
                saveInlineEdit()
            }
        } else {
            // The draft stopped being a task mid-Angle (last check item deleted),
            // so no Angle applies. Route through the normal COMMIT (2026-07-01)
            // instead of just dropping the cover — the raw flag flip stranded the
            // user on a masked, keyboard-less editor, bypassing the blank check
            // until a mask tap later saved the emptied draft as a blank Note.
            Color.ckBackground.ignoresSafeArea().onAppear {
                anglePresented = false
                saveInlineEdit()
            }
        }
    }

    /// Focus a Take for in-place editing: seed the draft (a blank Take gets one empty
    /// prose row to type into) and drop the caret at the END of the content — the
    /// "continue / append" position (owner 2026-06-17). The caret's block is the
    /// text-entry row, and iOS keyboard avoidance keeps THAT row above the keyboard —
    /// so focusing the LAST block pulls the bottom of the Take clear of the keyboard
    /// (the obscured-bottom fix), and lands you ready to keep writing. (The editor's text view
    /// places the caret at the end of the focused block's text on becoming first
    /// responder.)
    private func beginInlineEdit(_ take: Take) {
        // Task 6.20: editing is gated for lapsed users — paywall opens instead. A Take
        // waiting for a conflict choice is read-only until the user chooses (owner 2026-10-07).
        guard app.ensureEditable(take.id) else { return }
        var t = take
        if t.blocks.isEmpty { t.blocks = [.text(TextBlock(text: ""))] }
        editDraft = t
        editFocusedBlockID = t.blocks.last?.id
        ui.beginEditingInPlace(take)
    }

    /// Create a NEW Take in place (Phase 2): seed the blank draft, inject it into the
    /// timeline at the Order-appropriate end (via `displayedTakes`), focus it, and
    /// scroll it into view (it may land off-screen at the bottom under Oldest-first).
    /// Not persisted until the inline save — a blank one dismissed leaves nothing.
    private func beginNewInlineEdit(_ take: Take) {
        var t = take
        if t.blocks.isEmpty { t.blocks = [.text(TextBlock(text: ""))] }
        editFocusedBlockID = t.blocks.first?.id
        // NO reveal scroll for a new Take (owner 2026-06-22): when the timeline was scrolled
        // to the far end from where the new Take inserts (e.g. top, under Oldest-first → the
        // new Take lands at the bottom), the long-distance reveal left a blank screen. It
        // needs none now — the editor rides the keyboard as its own card, wherever the row
        // ends up. (The caret-pin this once leaned on died with the old timeline at M7.)
        // Insert the row COLLAPSED (bloom 0.3 → scale 0.92) as the rest masks back, then
        // bloom it in explicitly so the "appear" is visible wherever it lands (owner
        // 2026-06-17 — should feel organic; LazyVStack swallows insertion transitions).
        // M1: under Reduce Motion the row simply appears at full size — no
        // bloom spring, no fade — matching StoryboardView's gating.
        newTakeBloom = reduceMotion ? 1 : 0
        editDraft = t
        withAnimation(reduceMotion ? nil : UIState.fanFade) { ui.editingTakeID = take.id }
        guard !reduceMotion else { return }
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) { newTakeBloom = 1 }
        }
    }

    /// Commit the in-place edit through the same path the old editor used: drop empty
    /// prose rows, then either discard a Take left with nothing in it — never typed into,
    /// or emptied out — or `vm.save`.
    /// Remove the prompted Take's reminder.
    ///
    /// Routes through the DRAFT when the prompted Take is the one open in the editor, because
    /// moving the prompt to the tick means it can now fire on a Take that has never been saved —
    /// a brand-new Take whose first checklist item is ticked before any tap-away. The view
    /// model's store-backed path finds nothing for such a Take and silently does nothing, which
    /// is exactly what the simulator showed: the alert appeared, "Stop reminding" was tapped, and
    /// the bell stayed lit.
    ///
    /// The draft change rides the normal inline save on tap-away, so there is no second write.
    private func stopRemindingForPromptedTake() {
        if var draft = editDraft, draft.id == vm.tasksCompletedTakeID {
            draft.timeReminder = nil
            editDraft = draft
            vm.clearTasksCompletedNotice()
            return
        }
        vm.stopRemindingForCompletedTake()
    }

    /// A rating moment is waiting and nothing is in the way: not editing, no sheet, no
    /// strip asking a question, the toolbar at rest, and not a UI-test run.
    private var ratingPromptReady: Bool {
        vm.pendingRatingMoment != nil
            && !ui.isEditingInPlace && ui.pendingInlineNewTake == nil
            && !ui.isSettingsPresented && !ui.isPaywallPresented
            && !ui.isConflictSheetPresented && !ui.isStoryboardPresented
            && !ui.isFocusRowPresented && ui.toolbarMode == .resting
            && vm.tasksCompletedTakeID == nil
            && !ProcessInfo.processInfo.arguments.contains("--uitesting")
    }

    private func saveInlineEdit() {
        editFocusedBlockID = nil            // release the keyboard first
        // V44: captured BEFORE the commit or the editing state can move it, so the cursor
        // returns to the Take that was edited rather than to whatever the closing card
        // happened to be covering.
        let editedTakeID = ui.editingTakeID
        // Blank → discard, otherwise save or hold for the paywall: `AppModel.commitEditedTake`.
        // A save the store refused leaves the editor open with the draft in it, so the typed
        // text survives and the user can try again; the save notice is already up. (At a
        // relock the model seals it for the unlock.)
        if let t = editDraft, app.commitEditedTake(t) == .failed { return }
        focusReturnTakeID = editedTakeID
        editDraft = nil
        ui.endEditingInPlace()
        openNextWaiting()
    }

    /// The editor has closed: open the next Take waiting for it, if any.
    private func openNextWaiting() {
        if let next = app.nextForEditor() { beginNewInlineEdit(next) }
    }

    /// Discard the edits (owner 2026-06-17 — via the row's long-press menu): drop the
    /// draft and leave the stored Take exactly as it was. A no-op revert, never a
    /// delete.
    private func discardInlineEdit() {
        editFocusedBlockID = nil
        editDraft = nil
        focusReturnTakeID = ui.editingTakeID
        ui.endEditingInPlace()
        openNextWaiting()
    }

    /// The way in to every delete on this screen (owner 2026-08-16). Decides WHETHER to
    /// ask, then hands over to `deleteTake`:
    ///
    ///   • a repeating reminder goes to its own "this occurrence or the series?" dialog,
    ///     which already asks — and asks something more specific than this would;
    ///   • otherwise the "Confirm before deleting" setting decides (default ON);
    ///   • with it off, the delete goes straight through, exactly as it always did.
    ///
    /// Deliberately in FRONT of `deleteTake` rather than inside it: "Delete Series" and the
    /// editor's own teardown path have already been confirmed by the time they call it, and
    /// putting the gate inside would ask them a second time.
    private func requestDelete(_ take: Take) {
        if take.timeReminder?.repeats == true { pendingRecurringDelete = take; return }
        if confirmBeforeDelete { pendingDeleteConfirm = take; return }
        deleteTake(take)
    }

    /// Delete a Take from ANY entry point (swipe, context menu, recurring "Delete series"),
    /// exiting the in-place editor FIRST when the deleted Take is the one being edited
    /// (owner 2026-06-21). Without this, deleting the focused Take left `isEditingInPlace`
    /// true — a masked "dead" screen with no card, keyboard, or controls — and a tap on the
    /// mask ran `saveInlineEdit`, which would `vm.save` the still-set draft and RESURRECT
    /// the Take. The single rule: a Take action must never strand the user on the edit mask.
    private func deleteTake(_ take: Take) {
        if ui.editingTakeID == take.id {
            let doomed = editDraft ?? take
            editFocusedBlockID = nil
            editDraft = nil
            ui.endEditingInPlace()
            // `discardIfPresent` deletes an existing Take but no-ops a NEW one never saved
            // (Phase 2) — no spurious not-found error if the editor held an unsaved Take.
            vm.discardIfPresent(doomed)
            openNextWaiting()
            return
        }
        vm.delete(take)
    }

    /// Apply a Focus row selection to the inline draft. The draft is the single
    /// source of truth while editing, so the selection rides the inline save (fixing
    /// the Obie revert: the
    /// fan used to write the store, then the stale draft overwrote it). The Task Mark
    /// reshapes the live blocks; Note/Reminder are flags; Obie warns-then-defers when
    /// one already exists, mirroring the timeline long-press.
    private func applyInlineFanCommand(_ command: UIState.EditorFanCommand) {
        guard var d = editDraft else { return }
        d.isNote = command.isNote

        var newTaskEntryID: UUID?
        if command.isTask && !d.isTask {
            newTaskEntryID = d.convertToChecklist()
        } else if !command.isTask && d.isTask {
            d.convertToProse()
        }

        // Either/or (owner 2026-06-24): a location reminder takes precedence and clears the
        // time; otherwise the time "when" applies (when present).
        if let location = command.reminderLocation {
            d.locationReminder = location
            d.timeReminder = nil
        } else {
            d.locationReminder = nil
            if command.hasReminder {
                let when = command.reminderDate
                    ?? d.timeReminder?.scheduledDate
                    ?? Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                d.timeReminder = TimeReminder(scheduledDate: when,
                                              notificationIdentifier: d.id.uuidString,
                                              alarmEnabled: command.reminderAlarm,
                                              isAllDay: command.reminderAllDay,
                                              recurrence: command.reminderRecurrence,
                                              weekdays: command.reminderRecurrence == .weekly ? command.reminderWeekdays : [])
                    .keepingSeriesDay(of: d.timeReminder)
            } else {
                d.timeReminder = nil
            }
        }

        // The fan's fourth Mark toggles Important now, not Obie (owner 2026-07-06). Apply
        // it straight to the draft — Important never conflicts (any number of Takes can be
        // Important), so there's no confirmation step. Obie is left untouched by the fan;
        // an Obie stays Important regardless, so OR it in.
        d.isImportant = command.isImportant || d.isObie

        d.normaliseActivityFloor()
        editDraft = d

        // Restore the editor keyboard after the ring (and its reminder picker): the
        // ring-open path dropped it, so re-assert it here. A freshly-added task
        // entry takes the caret (it's empty and wants its first character); otherwise the
        // block that held the keyboard when the ring opened takes it back, and the editor's
        // controller returns the caret to its saved offset within it. First block only as
        // a last resort (the return block can vanish if the commit reshaped it away).
        let returnBlock = ringReturnFocus.flatMap { r in
            d.blocks.contains(where: { $0.id == r }) ? r : nil
        }
        ringReturnFocus = nil                       // consumed — the dismiss watcher must not re-fire it
        let refocus = newTaskEntryID ?? returnBlock ?? d.blocks.first?.id
        editFocusedBlockID = nil
        if let refocus {
            DispatchQueue.main.async { editFocusedBlockID = refocus }
        }
    }

    /// "Make Obie" from the editing long-press menu (owner 2026-07-06 — replaced "Make
    /// Important" there; Important now lives on the Focus row). Applies to the live draft
    /// so it rides the inline save. If another Obie already exists, warn first — exactly
    /// like the timeline long-press — leaving the flag off until confirmed.
    private func makeInlineObie() {
        guard app.ensureEntitled() else { return }
        guard var d = editDraft else { return }
        if !d.isObie, let other = vm.obie, other.id != d.id {
            pendingInlineObieConfirm = true
        } else {
            d.isObie = true
            d.normaliseActivityFloor()
            editDraft = d
        }
    }

    private func confirmInlineObie() {
        pendingInlineObieConfirm = false
        guard var d = editDraft else { return }
        d.isObie = true
        d.normaliseActivityFloor()
        editDraft = d
    }

    private func cancelInlineObie() {
        pendingInlineObieConfirm = false   // draft.isObie was left off
    }

    /// The row's visual content (Iris + card). `cardSwipeOffset` slides the card
    /// (only) for its swipe actions, supplied live by the enclosing `SwipeActionRow`.
    private func rowContent(for take: Take, cardSwipeOffset: CGFloat = 0) -> some View {
        let isEditingThis = ui.editingTakeID == take.id
        let editingActive = ui.isEditingInPlace
        return TakeRowView(
            // While editing this row, the Iris reflects the LIVE draft (Obie ring,
            // reminder, task glyph update as you shape) — owner point 6, contextual
            // features stay live. Other rows render their stored state.
            take: isEditingThis ? (editDraft ?? take) : take,
            onTapCircle: { cardFrame in
                // While another Take is focused, any tap outside it commits and exits.
                if editingActive && !isEditingThis { saveInlineEdit(); return }
                // Release the editor's keyboard BEFORE the Focus row opens (owner
                // lockup 2026-06-18). Leaving the editor first-responder while the ring
                // + reminder picker sit on top made the keyboard fight the overlay:
                // Done re-raised it / needed a second tap. The ring owns the
                // interaction; the commit re-focuses (applyInlineFanCommand).
                // A Take waiting for a conflict choice is read-only: no Focus row.
                if !isEditingThis { guard app.ensureNotHeld(take.id) else { return } }
                if isEditingThis { ringReturnFocus = editFocusedBlockID; editFocusedBlockID = nil }
                // Section 8 — bloom the fan in place at the tapped Iris (window
                // coords match the full-screen overlay space). The .zero fallback
                // (screen centre) only survives as a last resort. While editing THIS
                // Take, the fan opens against the live draft so it reflects unsaved
                // shaping, and its commit routes back to the draft (owner 2026-06-17).
                // Spotlight card only when this row ISN'T the one being edited — editing makes the
                // editor the context, and the spotlight's READ card over it reads as the Take
                // shrinking (owner 2026-07-16; the new timeline's editing card behaves the same).
                ui.openFocusRow(for: isEditingThis ? (editDraft ?? take) : take,
                                    cardFrame: cardFrame, showsCard: !isEditingThis)
            },
            onLongPressCircle: {
                // Iris long-press is disabled during editing (discard moved to the
                // Take's long-press menu — owner 2026-06-17); a press on a masked row
                // just commits and exits.
                if editingActive { if !isEditingThis { saveInlineEdit() }; return }
                // Long-press now TOGGLES (owner 2026-07-04): a long-press on an Obie's
                // Iris turns it back into a standard Take. Demotion is NOT
                // entitlement-gated — removing a designation is always allowed, even on
                // a lapsed trial.
                if take.isObie {
                    guard app.ensureNotHeld(take.id) else { return }
                    vm.demoteObie(take); return
                }
                // Task 6.20: Obie designation is a mutation — gate it.
                guard app.ensureEditable(take.id) else { return }
                vm.designateObie(take, replaceExisting: false)
            },
            onTapText: {
                // Edit-in-place (2026-06-17): a Take is edited in position, not in a
                // top-anchored overlay. Tapping a masked row while editing commits.
                if editingActive {
                    if !isEditingThis { saveInlineEdit() }
                    return
                }
                beginInlineEdit(take)
            },
            // Delete / complete paths (2026-06-10). Previously `vm.delete` had
            // no UI caller at all and nothing ever set `isComplete` — rows could
            // only accumulate, and the strikethrough/"complete" rendering was
            // unreachable. The row exposes both via a context menu on its text
            // column (kept off the circle so the Obie long-press still wins).
            onToggleComplete: {
                // Unified "mark done" — Tasks AND reminders (2026-06-18). Settles the
                // whole Take; a REPEATING reminder advances to its next occurrence instead
                // of pinning done (owner 2026-06-21), the same rule the at-rest path uses.
                // While editing, apply to the live draft so it rides the save; at rest,
                // toggle through the store.
                if isEditingThis {
                    guard var d = editDraft else { return }
                    d.toggleMarkedDoneAdvancingRecurring(now: Date())
                    editDraft = d
                    return
                }
                guard app.ensureEditable(take.id) else { return }
                vm.toggleDone(take)
            },
            // Manual Important mark (owner 2026-06-19) — the RESTING timeline menu only.
            // While editing, this slot is given over to "Make Obie" instead (owner
            // 2026-07-06), so no onSetImportant is offered mid-edit.
            onSetImportant: isEditingThis ? nil : {
                guard app.ensureEditable(take.id) else { return }
                vm.toggleImportant(take)
            },
            // Make Obie from the card long-press. On a RESTING row this is the
            // accessibility path (owner 2026-06-19), same designation as the Iris
            // long-press. WHILE EDITING it replaces "Make Important" in the menu (owner
            // 2026-07-06) and applies to the live draft via `makeInlineObie` — both warn
            // on conflict. Hidden only when the Take is already the Obie (menu gate).
            onMakeObie: isEditingThis
                ? { makeInlineObie() }
                : {
                    guard app.ensureEditable(take.id) else { return }
                    vm.designateObie(take, replaceExisting: false)
                },
            onDelete: {
                guard app.ensureEditable(take.id) else { return }
                requestDelete(take)
            },
            // Export this one Take (owner 2026-06-27). Exports what's on screen — the live
            // draft while editing, otherwise the stored Take — through the share sheet.
            // Subscription-independent, like the bulk export ("your data is yours, always").
            onExport: {
                ExportCoordinator.presentShareSheet(takes: [isEditingThis ? (editDraft ?? take) : take])
            },
            onDiscard: isEditingThis ? { discardInlineEdit() } : nil,
            // The editing row's Iris is the shape control (tap = Focus row), so it
            // carries the retired editor's "editor-shape" id for tests + semantics.
            irisIdentifier: isEditingThis ? "editor-shape" : "take-iris",
            cardSwipeOffset: cardSwipeOffset,
            isSnoozed: vm.snoozedReminderIDs.contains(take.id),
            // Dimmed background rows during edit-in-place make their URLs inert, so a
            // save/discard tap can't open a link under the mask (owner 2026-06-27).
            linksInteractive: !(editingActive && !isEditingThis),
            // NO in-cell editor. Every edit rides the floating `TakeEditCard` (the M5a
            // consistency pass), and this row survives only to render the PINNED OBIE — building
            // an editor here gave two live editors on one draft: two Obies, and two UITextViews
            // fighting for first responder (device 2026-07-16). The seam stays on `TakeRowView`
            // for now; it is the last caller, so it can go with a `TakeRowView` trim.
            editingCard: nil
        )
        .background(
            // Task 6.19 — brief flash when this row is the Spotlight deep-link
            // target. Uses the ember accent at low opacity so it reads as a
            // gentle pulse, not a notification.
            CatchlightShape.surface
                .fill(Color.ckEmber.opacity(ui.revealTargetTakeID == take.id ? 0.18 : 0))
                .animation(.easeInOut(duration: 0.4), value: ui.revealTargetTakeID)
        )
    }

    // MARK: - Live filter (toolbar redesign 2026-06-10)

    /// The filter the toolbar's current state describes (empty in RESTING).
    private var activeFilter: SequenceFilter { ui.activeTimelineFilter }

    /// The non-Obie Takes in the user's chosen order. The VM hands them back
    /// newest-first (deterministic, with an id tie-break); Oldest first is its exact
    /// reverse, so the tie-break stays stable. The Obie is pinned separately.
    private var orderedTakes: [Take] {
        switch arrangement {
        case .date:
            return takeSort == .oldestFirst ? Array(vm.takes.reversed()) : vm.takes
        case .manual:
            // `ManualOrder.arranged` is canonically OLDEST-first, and Order reverses the
            // RENDER rather than the stored values — so flipping Order twice returns the
            // arrangement exactly (owner 2026-08-14). With nothing yet dragged every
            // `manualOrder` is nil and the sort falls back to `createdAt`, which makes
            // this identical to the date branch above in both directions: turning Manual
            // on changes nothing until a card actually moves.
            let canonical = ManualOrder.arranged(vm.takes)
            return takeSort == .oldestFirst ? canonical : canonical.reversed()
        }
    }

    /// `orderedTakes` narrowed through the live toolbar filter. The Obie is pinned
    /// separately and never filtered.
    private var filteredTakes: [Take] {
        let filter = activeFilter
        guard !filter.isEmpty else { return orderedTakes }
        return orderedTakes.filter { filter.matches($0) }
    }

    /// The new Take being created IN PLACE (Phase 2), if any: it lives in `editDraft`
    /// but is NOT yet in the store/`vm.takes` (or the Obie). nil when editing an
    /// existing Take or not editing.
    private var inlineNewTake: Take? {
        guard let id = ui.editingTakeID, let draft = editDraft, draft.id == id else { return nil }
        let known = vm.takes.contains { $0.id == id } || vm.obie?.id == id
        return known ? nil : draft
    }

    /// The Takes the TIMELINE renders. The focused Take is edited IN PLACE in the
    /// timeline's own ScrollView (owner-agreed re-engineer 2026-06-19), which keeps
    /// native keyboard avoidance — so it stays in the list; `row(for:)` swaps in the
    /// inline editor for the row under focus. The other rows dim to 0.12 (see `row`).
    ///
    /// A NEW Take being created (not yet in `vm.takes`) is injected at the
    /// Order-appropriate end — bottom for Oldest-first, top for Newest-first — both at
    /// rest and while editing it.
    private var displayedTakes: [Take] {
        // The new Take is NO LONGER injected as a row (owner 2026-06-22) — it renders in the
        // keyboard-anchored `newTakeBlockCard`, which removes the fragile "scroll to an
        // off-screen far row" path entirely. It joins the timeline list only once saved.
        filteredTakes
    }

    // MARK: - Month grouping

    private struct MonthGroup { let key: String; let month: String; let takes: [Take] }

    /// The single group manual mode emits. Deliberately not a "yyyy-MM" key so it can
    /// never collide with a real month and light up as the active filter.
    private static let manualGroupKey = "manual"

    /// Cached formatter — `DateFormatter` construction is expensive and this
    /// property is evaluated on every body pass.
    private static let monthFormatter: DateFormatter = {
        // A template, not a fixed format, so each language orders and spells it its own way.
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("LLLLyyyy")
        return f
    }()

    private var monthGroups: [MonthGroup] {
        // MANUAL mode hides the dividers entirely. They are derived from
        // `createdAt`, so the moment a Take is dragged out of its month a divider states
        // something untrue — and the owner chose hiding them over restricting drags to
        // within a month. One group, no title: `UIKitTimeline.apply` suppresses the first
        // group's divider, so a single group emits no divider row at all.
        if arrangement == .manual {
            return [MonthGroup(key: Self.manualGroupKey, month: "", takes: displayedTakes)]
        }
        // Key by the stable "yyyy-MM" bucket (the same key the month FILTER uses), in
        // first-seen order; the display string ("July 2026") is derived per group.
        var order: [String] = []
        var map: [String: [Take]] = [:]
        for take in displayedTakes {
            let key = SequenceFilter.monthKey(for: take.createdAt)
            if map[key] == nil { order.append(key); map[key] = [] }
            map[key]?.append(take)
        }
        return order.map { key in
            let display = Self.monthFormatter.string(from: (map[key]?.first?.createdAt) ?? Date())
            return MonthGroup(key: key, month: display, takes: map[key] ?? [])
        }
    }

}

// MARK: - Notice strip message

/// A notice strip's message: two lines, or with `wraps` as many as it needs. Beside its
/// buttons (`padded`) a wrapped message gets its own space above and below; a stacked strip
/// pads the whole column instead.
private struct StripMessageLines: ViewModifier {
    let wraps: Bool
    let padded: Bool

    func body(content: Content) -> some View {
        content
            .lineLimit(wraps ? nil : 2)
            .fixedSize(horizontal: false, vertical: wraps)
            .padding(.vertical, wraps && padded ? 4 : 0)
    }
}

// MARK: - UIScrollView capture (caret pin)

#Preview("Dailies — Night (populated)") {
    let store = InMemoryTakeStore()
    for t in SeedTakes.make() { try? store.upsert(t) }
    let app = AppModel.preview(store: store, onboarded: true)
    return DailiesView()
        .environment(app)
        .environment(app.dailiesVM)
        .environment(app.ui)
        .environment(app.conflictQueue)
        .preferredColorScheme(.dark)
}

#Preview("Dailies — Daylight (populated)") {
    let store = InMemoryTakeStore()
    for t in SeedTakes.make() { try? store.upsert(t) }
    let app = AppModel.preview(store: store, onboarded: true)
    return DailiesView()
        .environment(app)
        .environment(app.dailiesVM)
        .environment(app.ui)
        .environment(app.conflictQueue)
        .preferredColorScheme(.light)
}

#Preview("Dailies — empty") {
    let app = AppModel.preview(store: InMemoryTakeStore(), onboarded: true)
    return DailiesView()
        .environment(app)
        .environment(app.dailiesVM)
        .environment(app.ui)
        .environment(app.conflictQueue)
        .preferredColorScheme(.dark)
}

/// How strongly each Dailies strip's band is tinted over the page. `StripActionContrastTests`
/// measures every action word on these bands, so the strips and the test share one source.
enum NoticeStripBand {
    /// The storage, sync and quarantine error strips: ruby.
    static let ruby = 0.12
    /// The lapse, reminders-off and conflict strips: the Scene's accent.
    static let accent = 0.15
    /// The missing-phrase banner: ruby, a little stronger in Dark.
    static func missingPhrase(dark: Bool) -> Double { dark ? 0.16 : 0.12 }
}
