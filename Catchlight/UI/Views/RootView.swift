//
//  RootView.swift
//  Catchlight (iOS app target) — Phase 6 UI
//
//  The top-level composition for the product UI. Decides onboarding vs. the main
//  app, hosts the ONE surface (the timeline: the toolbar changes mode instead of
//  tabs switching), the Dailies toolbar, and the modal overlays (Focus row, Take
//  editor). All view models arrive via the environment from Wiring; this view owns
//  no domain logic.
//
//  Card ↔ toolbar alignment: the Take cards hang off the centre of the toolbar's
//  first column, `CatchlightLayout.addColumnX(containerWidth:)`, the toolbar's
//  four-equal-columns formula.
//

import SwiftUI
import CatchlightCore

/// THROWAWAY probe logging, never to be merged. Does nothing unless the UI test passes
/// `TAP_PROBE_LOG`. Lines are: event, host time, splash on screen, splash fade started, detail.
@MainActor
enum TapProbe {
    static let path = ProcessInfo.processInfo.environment["TAP_PROBE_LOG"]
    static var splashOnScreen = false
    static var fadeStarted = false

    static func log(_ event: String, _ detail: String = "") {
        guard let path else { return }
        let line = "\(event)\t\(Date().timeIntervalSince1970)\t\(splashOnScreen ? 1 : 0)\t\(fadeStarted ? 1 : 0)\t\(detail)\n"
        let url = URL(fileURLWithPath: path)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    /// Logs every touch that reaches the window, without taking it from anything.
    static func watchTouches() {
        guard path != nil else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.addGestureRecognizer(TouchLogger()) }
        }
        log("watching")
    }

    private final class TouchLogger: UIGestureRecognizer {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let p = touches.first?.location(in: nil) { TapProbe.log("touch-began", "\(Int(p.x)),\(Int(p.y))") }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            TapProbe.log("touch-ended")
            state = .failed
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            TapProbe.log("touch-cancelled")
            state = .failed
        }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(UIState.self) private var ui
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.deviceBottomInset) private var deviceBottomInset

    /// The software keyboard's top edge in screen coordinates (off screen when it is down),
    /// so the Focus row, opened from the editor with the keyboard up, stays above it.
    @State private var keyboardTopY: CGFloat = .greatestFiniteMagnitude

    /// Branded splash shown on every cold launch (owner 2026-06-14). `.task` runs
    /// once per RootView lifetime, so warm resumes from the background don't
    /// re-show it.
    ///
    /// SUPPRESSED under `--uitesting`: the splash sits at `zIndex 100` over the
    /// timeline for ~2.5s, so an XCUITest that taps `add-button` at launch hits an
    /// OCCLUDED element ("Failed to scroll to visible … kAXErrorCannotComplete")
    /// before the curtain lifts — it mass-failed CoreFlows/BlockEditor/TwoTap on
    /// CI. Tests don't need the branding flourish, and skipping it also reclaims
    /// ~2.5s per launch across the suite. Same flag `Wiring.makeAppModel` reads.
    @State private var showSplash = !ProcessInfo.processInfo.arguments.contains("--uitesting")

    /// Cold-launch splash hold, tuned INDEPENDENTLY for the two destinations (owner
    /// 2026-06-18). The destination is known when the splash `.task` runs, keyed on
    /// `app.needsOnboarding`:
    ///  • onboarding — a first impression; hold long enough to read the tagline.
    ///  • onboarded app — a returning user; get them to the timeline sooner.
    /// Two knobs, easy to retune on device.
    private static let splashHoldOnboarding: TimeInterval = 2.5
    private static let splashHoldOnboarded: TimeInterval = 1.0

    /// Suppress the auto-presented Face ID while a capture is pending — zero-Face-ID
    /// capture lands in the locked editor instead (owner 2026-06-23). Covers the
    /// window BEFORE `drainPendingCapture` consumes the App-Group hand-off
    /// (`CaptureRouting.pending()`) AND after, when `app.lockedCapture` is set.
    private var capturePending: Bool {
        app.lockedCapture != nil || CaptureRouting.pending() != nil
    }

    var body: some View {
        // ZStack with a full-bleed background guarantees children receive a full-screen
        // size proposal. A bare Group inherits the parent's bounded proposal, which left
        // OnboardingView's StepScaffold with a partial-height frame (half-screen
        // background, mid-screen floating button, clipped ScrollView).
        ZStack {
            Color.ckBackground.ignoresSafeArea()
            // Wrapped in a Group so the WHOLE destination — whichever branch is
            // live — goes accessibility-hidden AND inert while the splash holds
            // (audit 2026-08, V6): the splash only sits visually on top (zIndex
            // 100), so VoiceOver could reach and ACT on the screen below it.
            // Conditional on `showSplash`, so everything returns at the crossfade.
            Group {
            // FIRST, and before everything: after a Start over there is no master key and no
            // store, so any other branch would be reading what has just been deleted. This is
            // terminal by design — there is no way back into the app from here.
            if app.awaitingRelaunchAfterReset {
                ResetCompleteView()
                    .transition(.opacity)
            } else if app.needsOnboarding {
                if let onboardingVM = app.onboardingVM {
                    OnboardingView()
                        .environment(onboardingVM)
                        .transition(.opacity)
                }
            } else if app.lockState != .unlocked {
                if let seed = app.lockedCapture {
                    // Zero-Face-ID capture (owner 2026-06-23): a widget/intent that
                    // arrived while locked lands HERE — the blank editor only, no
                    // timeline. The store is still the empty placeholder, so no
                    // decrypted content is on screen; the single Face ID is deferred
                    // to save. `.id` so a fresh capture replaces the editor cleanly.
                    LockedCaptureView()
                        .id(seed.id)
                        .transition(.opacity)
                } else if capturePending {
                    // A capture is incoming but not yet built (the App-Group hand-off
                    // is set; drainPendingCapture hasn't run). Hold the brand
                    // background — same as LockedCaptureView's — instead of flashing
                    // LockView for a sub-second before the editor appears (owner
                    // 2026-06-23). The editor's content then simply appears on it.
                    Color.ckBackground.ignoresSafeArea()
                } else {
                    // An onboarded-but-locked user sees the branded LockView
                    // INSTEAD of the timeline — so `mainApp`'s side effects (paywall
                    // .task, sync) don't run against the locked placeholder store, and
                    // the (empty) timeline is never visible or interactive.
                    LockView()
                        .transition(.opacity)
                }
            } else if app.restoreAwaitingFolder {
                // Post-restore: a full onboarding-style screen to connect the cloud folder
                // (owner 2026-07-02), replacing the main app until connected / dismissed.
                RestoreFolderView()
                    .transition(.opacity)
            } else {
                mainApp
                    .transition(.opacity)
            }
            }
            .accessibilityHidden(showSplash)
            .allowsHitTesting(!showSplash)

            if showSplash {
                // The splash shares the Welcome screen's exact layout (brand mark
                // + content slots), so dismissing it crossfades to onboarding's
                // Welcome with the brand mark appearing static — only the text
                // swaps (owner 2026-06-14). On the onboarded path it simply
                // crossfades to the timeline.
                WelcomeContent(mode: .splash)
                    .transition(.opacity)
                    .zIndex(100)   // above content + overlays while it holds
                    .onAppear { TapProbe.splashOnScreen = true; TapProbe.log("splash-appeared") }
                    .onDisappear { TapProbe.splashOnScreen = false; TapProbe.log("splash-gone") }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.4), value: app.needsOnboarding)
        .animation(.easeInOut(duration: 0.4), value: app.lockState)
        .animation(.easeInOut(duration: 0.4), value: app.restoreAwaitingFolder)
        // Audit 2026-08, V34: after an unlock VoiceOver focus landed on the LAST
        // Take — the lock screen's element died under focus and VO re-anchored at
        // the nearest surviving element, which is the bottom of the new screen.
        // `.screenChanged` re-anchors at the TOP of the new screen (with V32 that
        // is the page heading) and announces the transition — which also replaces
        // the clipped "Authenticating…" announcement (see LockView).
        .onChange(of: app.lockState) { old, new in
            if old != .unlocked && new == .unlocked {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
        .task {
            // Splash suppressed (UI testing): still drive the unlock if we somehow
            // launched locked, but skip the 2.5s branding hold entirely.
            guard showSplash else {
                if app.lockState == .locked && !capturePending { await app.attemptUnlock() }
                return
            }
            // Hold the launch-screen branding, independently per destination (owner
            // 2026-06-18): longer into onboarding (read the tagline), shorter into the
            // onboarded app (returning user). `needsOnboarding` is settled by now.
            TapProbe.watchTouches()
            let hold = app.needsOnboarding ? Self.splashHoldOnboarding : Self.splashHoldOnboarded
            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            // Keep the splash as the BACKDROP through the unlock so the happy path
            // never flashes the lock screen (owner 2026-06-16): splash → Face ID over
            // it → crossfade straight to the timeline on success. The lock screen is
            // revealed only if the user cancels (lockState becomes `.failed` behind
            // the splash, so the crossfade lands on LockView's "Try Again").
            if app.lockState == .locked && !capturePending { await app.attemptUnlock() }
            TapProbe.fadeStarted = true
            TapProbe.log("fade-start")
            withAnimation(.easeInOut(duration: 0.5)) { showSplash = false }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                // Start the time-away clock for the grace re-lock (option 1).
                app.noteEnteredBackground()
                // Return to Dailies on the next foreground (owner 2026-07-11): drop the
                // Settings sheet while we're OFF-SCREEN, so resuming never lands back in
                // Settings. Done on `.background` (a real backgrounding) rather than
                // `.inactive` so a transient interruption — Control Centre, a Face ID
                // sheet, the app switcher peek — never closes Settings under the user.
                ui.isSettingsPresented = false
            case .active:
                // Warm resume only — the splash `.task` handles cold launch. Re-lock
                // if we were away past the grace window (or the device-lock notice
                // already re-locked us), then auto-present the unlock now that we're
                // foreground (never prompt while backgrounded).
                guard !showSplash else { return }
                Task {
                    app.relockIfAwayTooLong()
                    if app.lockState == .locked && !capturePending { await app.attemptUnlock() }
                }
            default:
                break
            }
        }
    }

    private var mainApp: some View {
        @Bindable var ui = ui
        // The body is assembled from small computed properties (`timeline`,
        // `toolbar`) rather than a single large ZStack ViewBuilder — an inline
        // conditional + modifier chain produced a phantom "cannot convert Color
        // to Bool" diagnostic from SwiftUI's type-checker.
        return ZStack(alignment: .bottom) {
            Color.ckBackground.ignoresSafeArea()

            timeline   // full opacity behind the fan — the veil does the work

            toolbar

            // The search field rides the keyboard as a UIKit inputAccessoryView
            // (2026-06-20) — OS-positioned, so it sits correctly on device with no
            // manual frame math. Zero-size here; it only owns the keyboard accessory.
            // Active while searching with the keyboard raised.
            KeyboardSearchBar(
                query: $ui.searchQuery,
                isActive: ui.toolbarMode == .searching && ui.searchKeyboardUp,
                onCancel: { ui.exitToResting() },
                onSubmitDismiss: { ui.lowerSearchKeyboard() }
            )
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        // Opt the whole surface OUT of SwiftUI's automatic keyboard avoidance. Nothing
        // needs it: the search bar rides the keyboard as a UIKit inputAccessoryView
        // (OS-positioned) and the edit-in-place editor pins its caret by driving the
        // timeline scroll offset directly. Without this, native avoidance flung
        // the bottom-aligned resting toolbar up to the heading whenever it happened to be
        // showing while a keyboard was up — the stray-toolbar bug (owner 2026-06-20).
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            else { return }
            keyboardTopY = frame.origin.y
        }
        .overlay { focusRowOverlay }
        .sheet(isPresented: $ui.isSettingsPresented) {
            SettingsView()
        }
        .sheet(isPresented: $ui.isConflictSheetPresented) {
            ConflictResolutionView()
                .environment(app.dailiesVM)
        }
        .sheet(isPresented: $ui.isPaywallPresented,
               onDismiss: {
                   // Resolve a paywall-interrupted save (owner 2026-07-01): the
                   // held draft is written if the user subscribed while the
                   // paywall was up, dropped otherwise. Idempotent no-op when
                   // nothing is held.
                   app.resolvePendingEntitledSave()
               }) {
            PaywallView()
                .environment(app)
        }
        .fullScreenCover(isPresented: $ui.isStoryboardPresented) {
            StoryboardView(onClose: { ui.isStoryboardPresented = false })
                .environment(app.dailiesVM)
                .environment(ui)
                .environment(app)
        }
        .onChange(of: app.needsOnboarding) { _, isOnboarding in
            // Post-onboarding paywall trigger (Task 6.20). When the flag flips
            // false we've just exited onboarding; surface the paywall if the
            // user isn't entitled. Wrapped in a brief delay so the onboarding
            // dismiss animation finishes first.
            guard !isOnboarding else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                app.presentPaywallIfNeededAfterOnboarding()
            }
        }
        .task {
            // Lapsed COLD-LAUNCH paywall (2026-06-10): the onChange above only
            // fires on the onboarding → main transition; an already-onboarded
            // user launching while lapsed never saw the auto-present (only the
            // banner). Idempotent — no-ops when entitled or still onboarding;
            // launch-time `.unknown` is permissive so real users aren't flashed
            // a paywall before entitlements resolve. Same 400 ms grace as the
            // onChange path so the sheet never races an appearance transition.
            try? await Task.sleep(nanoseconds: 400_000_000)
            app.presentPaywallIfNeededAfterOnboarding()
        }
        .alert("Make this your Obie?",
               isPresented: Binding(
                get: { app.dailiesVM.pendingObieConflict != nil },
                set: { if !$0 { app.dailiesVM.cancelObieReplacement() } }
               )) {
            Button("Make Obie") {
                app.dailiesVM.confirmObieReplacement()
            }
            Button("Cancel", role: .cancel) {
                app.dailiesVM.cancelObieReplacement()
            }
        } message: {
            // Owner copy 2026-06-17: frame it as the existing Obie returning to the
            // timeline (not "replaced"), since nothing is lost — only one Take can be
            // the Obie at a time.
            Text("Your existing Obie returns to the timeline. Only one Take can be your Obie.")
        }
    }

    // MARK: - Surface & chrome
    //
    // These are split into separate computed properties (rather than inlined in the
    // `mainApp` ZStack) so each ViewBuilder stays simple enough for SwiftUI's
    // type-checker.

    /// Opacity for the TOOLBAR while a focus surface is up. Behind the Focus row the
    /// fan's own ckDim veil does the timeline recede; while editing in place the
    /// timeline masks itself (DailiesView), and the toolbar recedes + goes inert here so
    /// it can't start a competing action mid-edit (owner 2026-06-17).
    /// True while the search keyboard (and its docked search bar) is up. The bottom
    /// toolbar is redundant then — the search bar IS the UI — so hide + inert it, exactly
    /// as for editing. Leaving it live let its swipe-up-for-Settings gesture compete
    /// with the timeline scroll (owner 2026-06-20: scrolling opened Settings instead).
    private var searchKeyboardUp: Bool {
        ui.toolbarMode == .searching && ui.searchKeyboardUp
    }

    private var fanOpacity: Double {
        // Editing / search hide the toolbar OUTRIGHT — and this is checked BEFORE the fan
        // dim (owner 2026-06-21): a Focus row opened FROM the editor sets BOTH
        // `isEditingInPlace` and `isFocusRowPresented`, and if the fan check won the toolbar
        // re-appeared at 18% and the keyboard's safe-area avoidance shoved it mid-screen
        // — the "ghostly toolbar" bug. While editing, the keyboard toolbar replaces the
        // toolbar, so hide it outright regardless of the fan. (The original reason still
        // holds: even at low opacity the keyboard pushes a stray toolbar over the heading.)
        if ui.isEditingInPlace || searchKeyboardUp { return 0 }
        // The 0.18 dim is for a fan opened from the RESTING timeline (toolbar recedes
        // behind the veil but stays visible).
        if ui.isFocusRowPresented { return 0.18 }
        return 1
    }

    /// The ONE surface — the timeline. The toolbar's filtering/searching states
    /// narrow it live via `ui.activeTimelineFilter` (read inside DailiesView).
    ///
    /// AX-hidden while the Focus row is up (audit 2026-08, V5 — Blocker):
    /// the fan's veil only DIMS the surface, and neither opacity nor
    /// `allowsHitTesting(false)` removes it from the accessibility tree, so
    /// VoiceOver could escape the open row and create a Take underneath it.
    /// Conditional, so everything returns the moment the fan closes. The
    /// while-EDITING row hiding lives inside DailiesView (the editor and its
    /// save catcher are its children and must stay reachable — RV-4/VC3).
    private var timeline: some View {
        DailiesView().environment(app.dailiesVM)
            .accessibilityHidden(ui.isFocusRowPresented)
    }

    /// The Dailies toolbar (resting, filtering with its chips, or searching).
    private var toolbar: some View {
        DailiesToolbar(onNewTake: { newTake() })
            .environment(ui)
            // Measured 2026-11-11: while the search bar rides the keyboard this view's bottom
            // edge sits at the safe area (840 of 874), not the screen's, and after Cancel it
            // came back 0.4s after the keyboard had gone, so the toolbar stopped high and then
            // dropped. Reaching the screen edge in every state keeps it still.
            .ignoresSafeArea(.all, edges: .bottom)
            .opacity(fanOpacity)
            // Inert while editing in place (so a stray tap can't open a second editor)
            // AND while the search keyboard is up (so its swipe-up Settings gesture
            // doesn't hijack the timeline scroll — owner 2026-06-20).
            .allowsHitTesting(!ui.isEditingInPlace && !searchKeyboardUp)
            // AX-hidden behind BOTH overlays (V5 + RV-4/VC3): visually it dims to
            // 18% behind the fan and 0 while editing, but stayed fully present in
            // the accessibility tree — the escape hatch V5 walked through.
            .accessibilityHidden(ui.isFocusRowPresented || ui.isEditingInPlace)
            // 🚨 NO SORT PRIORITY ON THE TOOLBAR — deliberately, and do not add one back.
            //
            // V30 (`a8fd291`, 2026-08-27) added `.accessibilitySortPriority(-1)` here to
            // read the toolbar LAST. That was a mistake twice over. The owner had REPORTED
            // the order he was hearing — heading, Obie, toolbar, then the Takes — as an
            // observation; the decision to move the toolbar to the end was ours, justified
            // by "a screen's chrome should come before or after its content", and the
            // commit then attributed it to him. He has since confirmed he never asked
            // for it and that the pre-V30 order is the one he wants.
            //
            // It also introduced the V40 focus regression. With the priority on, focus
            // jumped out of toolbar elements to the timeline's FIRST CELL — the element that
            // followed the toolbar BEFORE the sort moved it. Measured across his captures:
            // 4 and 9 jumps with it on, 1 and 2 with it off, and swipes that actually
            // advanced went from 19 to 35.
            //
            // Without it the toolbar vends in its natural position, which is the order he
            // asked for: heading, Obie Iris, Obie card, Add, Storyboard, Sequence, Search,
            // then the Takes.
    }

    // MARK: - Overlays

    @ViewBuilder
    private var focusRowOverlay: some View {
        if let take = ui.focusRowTake {
            GeometryReader { geo in
                FocusRowView(
                    take: take,
                    // No card measured: the hub sits at the screen centre (a last resort).
                    cardFrame: ui.focusRowCardFrame == .zero
                        ? CGRect(x: geo.size.width / 2 - CatchlightLayout.circleDiameter / 2
                                     - CatchlightLayout.irisLeadingInset(
                                        addColumnX: CatchlightLayout.addColumnX(containerWidth: geo.size.width)),
                                 y: geo.size.height / 2 - FocusRowView.irisCentreInset,
                                 width: 0, height: CatchlightLayout.cardMinHeight)
                        : ui.focusRowCardFrame,
                    containerWidth: geo.size.width,
                    visibleBottom: focusRowVisibleBottom(screenHeight: geo.size.height),
                    // Lift the tapped Take lit above the veil only when the fan blooms from a
                    // TIMELINE Iris. Decided at the call site (`ui.openFocusRow`), not inferred
                    // from the origin: the editing card has a real Iris origin of its own since
                    // M5b, but the editor is already the context there — and the spotlight draws a
                    // READ card, so it read as the Take shrinking (owner 2026-07-16).
                    showsFocusCard: ui.focusRowShowsCard,
                    onCommit: { isNote, isTask, hasReminder, reminderDate, reminderAlarm, reminderAllDay, reminderRecurrence, reminderWeekdays, reminderLocation, isImportant in
                        // Task 6.20: Focus row commit is a mutation — gate it.
                        guard app.ensureEntitled() else {
                            ui.closeFocusRow()
                            return
                        }
                        // The row's Iris already morphed, so the card's switches under the fade
                        // (`IrisMorphHold`), held only once the change is going ahead.
                        if ui.editingTakeID == take.id {
                            IrisMorphHold.hold(take.id)
                            // Edit-in-place: the Take is being edited inline. Hand the
                            // selection to that editor's draft so it rides the inline
                            // save — routing to the store here lets the stale draft
                            // revert it on save (e.g. an Important change).
                            let command = UIState.EditorFanCommand(
                                token: UUID(),
                                isNote: isNote, isTask: isTask,
                                hasReminder: hasReminder, reminderDate: reminderDate,
                                reminderAlarm: reminderAlarm, reminderAllDay: reminderAllDay,
                                reminderRecurrence: reminderRecurrence,
                                reminderWeekdays: reminderWeekdays,
                                reminderLocation: reminderLocation,
                                isImportant: isImportant
                            )
                            // Remove the fan overlay INSTANTLY first, THEN trigger the
                            // command's card-grow/keyboard/caret relayout, so no fan
                            // removal transition runs through that relayout (which
                            // stranded the hub Iris as an orphan glyph, owner 2026-07-11).
                            ui.closeFocusRow(animated: false)
                            ui.inlineFanCommand = command
                        } else {
                            // A conflict may have arrived while the row was open.
                            guard app.ensureNotHeld(take.id) else {
                                ui.closeFocusRow()
                                return
                            }
                            IrisMorphHold.hold(take.id)
                            app.dailiesVM.applyActivityTypes(
                                to: take,
                                isNote: isNote, isTask: isTask,
                                hasReminder: hasReminder, reminderDate: reminderDate,
                                reminderAlarm: reminderAlarm, reminderAllDay: reminderAllDay,
                                reminderRecurrence: reminderRecurrence,
                                reminderWeekdays: reminderWeekdays,
                                reminderLocation: reminderLocation,
                                isImportant: isImportant
                            )
                            ui.closeFocusRow()
                        }
                    },
                    onDismiss: { ui.closeFocusRow() },
                    onCardGrowth: { grown, duration in
                        ui.focusRowGrowth.set(grown, for: take.id, duration: duration)
                    }
                )
            }
            .ignoresSafeArea()
            .transition(.opacity)
            // Modal to assistive technologies (V5): VoiceOver keeps focus inside
            // the open row instead of flicking out to the surface behind it.
            // Belt to the braces of the timeline/toolbar AX-hiding above.
            .accessibilityAddTraits(.isModal)
        }
    }

    /// The lowest the Focus row may reach. While editing, the toolbar is hidden and the keyboard
    /// (when up) is the limit. Otherwise the marks drop over the dimmed toolbar, just below the
    /// card as everywhere else, and lift only where they would reach the home bar (or, on a
    /// phone without one, the screen's edge) (owner 2026-11-10).
    private func focusRowVisibleBottom(screenHeight: CGFloat) -> CGFloat {
        if ui.isEditingInPlace {
            return min(keyboardTopY, screenHeight - deviceBottomInset)
        }
        return screenHeight - max(deviceBottomInset, FocusRowView.screenMargin)
    }

    // MARK: - New item actions

    /// Invoked directly by the toolbar's Add button (RESTING and FILTERING states —
    /// redesign 2026-06-10, no bloom). Creates a blank Take and opens the editor.
    private func newTake() {
        // Task 6.20: lapsed users hit the paywall instead of creating a Take.
        guard app.ensureEntitled() else { return }
        // Edit-in-place Phase 2 (2026-06-17): the new Take is created and edited IN
        // PLACE on the timeline (at the Order-appropriate end), not in the
        // top-anchored overlay. DailiesView picks this up and focuses it.
        ui.pendingInlineNewTake = app.dailiesVM.createTake()
    }
}

#Preview("Root — main (Night)") {
    let store = InMemoryTakeStore()
    for t in SeedTakes.make() { try? store.upsert(t) }
    let app = AppModel.preview(store: store, onboarded: true)
    return RootView()
        .environment(app)
        .environment(app.ui)
        .environment(app.conflictQueue)
        .preferredColorScheme(.dark)
}

#Preview("Root — onboarding") {
    let app = AppModel.preview(store: InMemoryTakeStore(), onboarded: false)
    return RootView()
        .environment(app)
        .environment(app.ui)
        .environment(app.conflictQueue)
        .preferredColorScheme(.dark)
}
