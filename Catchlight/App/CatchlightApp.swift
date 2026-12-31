//
//  CatchlightApp.swift
//  Catchlight (iOS app target)
//
//  Application entry point. Wires the architecture-level concerns:
//    • background-sync task registration (brief §7.8)
//    • scene-phase memory security + privacy overlay (brief §5.9, §12)
//    • jailbreak warning surface (brief §5.11)
//
//  Phase 6 adds the product UI: the AppModel (built by Wiring) is injected into the
//  environment and `RootView` renders onboarding or the one-surface timeline app
//  (dock redesign 2026-06-10 — the dock morphs; there are no separate screens).
//

import SwiftUI
import UIKit
import CoreSpotlight
import CatchlightCore

@main
struct CatchlightApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session: SessionController

    /// User-chosen appearance preference (Settings → Appearance → Mode). Drives the
    /// top-level `preferredColorScheme` override so the whole tree follows the user's
    /// choice immediately when the segmented control changes.
    @AppStorage(SettingsViewModel.appearanceDefaultsKey) private var appearanceModeRaw: String = SettingsViewModel.AppearanceMode.system.rawValue

    /// The Phase 6 application-scope model (UI state + feature view models),
    /// composed in the single composition root.
    @State private var app: AppModel
    /// The bottom inset with the keyboard left out (see `homeIndicatorInset`), read by a
    /// reader that ignores the keyboard. Reading the window's insets from the body instead
    /// hung the launch on the splash screen.
    @State private var homeIndicatorInset: CGFloat = 34

    private let backgroundSync: BackgroundSyncCoordinator

    init() {
        // Before anything is logged: Core's own diagnostics lines (launch, sync) carry this
        // app's platform code, `[CCIOS-952] …`, like the app's notices.
        DiagnosticsLog.shared.platformCode = Notice.platform
        // Create the crypto session first so it can be shared: AppModel drives
        // unlock through it imperatively, while this view observes its `isObscured`
        // for the privacy overlay (hence the @StateObject wrapper over the SAME
        // instance).
        let session = SessionController()
        let app = Wiring.makeAppModel(session: session)
        self._session = StateObject(wrappedValue: session)
        self._app = State(initialValue: app)
        // Background sync runs off the main thread; surfaced conflicts hop back to
        // the main actor and land in `AppModel.conflictQueue` for the UI to resolve.
        let backgroundSync = BackgroundSyncCoordinator(
            makeEngine: { Wiring.makeSyncEngine() },
            // Takes waiting for a conflict choice are held by every pass (owner 2026-10-07).
            heldTakes: app.conflictQueue.held,
            onConflicts: { conflicts in
                app.conflictQueue.enqueue(conflicts)
            },
            // 2026-09-30 — cloud copies that failed verification and need a choice.
            onUnverified: { items in
                app.conflictQueue.enqueueUnverified(items)
            },
            // Task 3.9 — non-blocking sync error strip.
            onSyncError: { error in
                app.reportSyncError(error)
            },
            // Task 3.9 — quarantine notice strip.
            onQuarantined: { ids in
                app.reportQuarantined(ids)
            },
            // Takes a push held back after a long time offline — sync strip (2026-10-04).
            onHeldBack: { count in
                app.reportHeldBack(count)
            },
            // Foreground sync (2026-06-10) — when a pass applied remote
            // changes, reconcile notifications AND refresh the timeline
            // snapshot (2026-07-01: previously reload-only, so a Take deleted
            // on another device kept its pending alarm here and fired a banner
            // with the deleted Take's decrypted title).
            onRemoteChanges: { report in
                // A Take that arrived normally no longer has an unverified-copy warning.
                app.conflictQueue.dropUnverified(ids: report.applied)
                app.dailiesVM.applyRemoteChanges(report)
            },
            // A held Take another device made a Script has left this device: its conflict goes.
            onReleased: { ids in
                app.conflictQueue.release(ids)
            },
            // A held Take another device made a Script (Catchlight-Core#29): its pair can only be
            // kept as a new Take or let go, never re-stamped into the Script.
            onHeldConverted: { ids in
                app.handleHeldConverted(ids)
            }
        )
        self.backgroundSync = backgroundSync
        // Manual "Sync Now" hook (owner 2026-06-21) — reuses the same coordinator
        // (and so the same conflict / remote-change callbacks) as automatic passes.
        app.performManualSync = { backgroundSync.syncNow(trigger: .manualButton) }
        // Sync-on-save hook (owner 2026-07-02) — debounced + SyncMode-gated in the coordinator.
        app.syncAfterSave = { backgroundSync.syncAfterSave() }
        // Must register before the app finishes launching.
        backgroundSync.registerLaunchHandler()
        // Present reminders in the foreground too (owner-reported 2026-06-18: a
        // reminder firing while the app was open showed nothing, then went overdue).
        // The delegate is weakly held by UNUserNotificationCenter, so this installs
        // a process-lifetime singleton — set early, before any delivery.
        NotificationPresenter.install()
        // The stored colour Scene goes onto each window scene as it connects, before its
        // first frame, so nobody who chose another Scene sees Cobalt flash first.
        SettingsViewModel.SceneChoice.applyOnConnect()
        // Hide scroll indicators app-wide (owner 2026-06-21). SwiftUI ScrollView and
        // List are both UIScrollView-backed, so the appearance proxy is the single
        // point that covers every current AND future scroll surface — no per-view
        // `.scrollIndicators(.hidden)` hunt, and nothing regresses when a screen is
        // added. The few explicit `.scrollIndicators(.hidden)` already in the tree
        // stay (harmless, and they document intent at those sites).
        UIScrollView.appearance().showsVerticalScrollIndicator = false
        UIScrollView.appearance().showsHorizontalScrollIndicator = false
        // UI tests: kill UIKit animations so XCUITest doesn't race the keyboard slide,
        // the UIKit pan/scroll coordination, or view transitions — a known flake source.
        // SwiftUI animations (the Focus row) are handled separately by forcing
        // reduce-motion in `body`. No effect on shipping builds. A test that plays the Focus
        // row slowly (`-catchlight.focusRowTimeScale`, Debug only) keeps them, so the timeline
        // moves with it.
        var playsFocusRowSlowly = false
        #if DEBUG
        playsFocusRowSlowly = UserDefaults.standard.double(forKey: "catchlight.focusRowTimeScale") > 0
        #endif
        if ProcessInfo.processInfo.arguments.contains("--uitesting"), !playsFocusRowSlowly {
            UIView.setAnimationsEnabled(false)
        }
        // Detect an unexpected termination of the PREVIOUS run and stamp this launch. Must run
        // before anything can crash us, and reads/sets the flag `markCleanExit` clears on an
        // orderly background. Content-free: build + OS +
        // device only — never anything about the user's Takes.
        DiagnosticsLog.shared.recordLaunch(build: Self.buildStamp,
                                           systemVersion: UIDevice.current.systemVersion,
                                           deviceModel: Self.deviceModel)
        #if DEBUG
        app.subscription.recordForceSubscribedSwitch()
        #endif
    }

    /// App version + the git SHA already stamped into `CFBundleVersion` by the build phase —
    /// so an exported log names the EXACT build that died.
    private static var buildStamp: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    /// Hardware identifier (e.g. "iPhone17,1") — `UIDevice.model` only ever says "iPhone".
    private static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
                String(validatingUTF8: $0) ?? "unknown"
            }
        }
    }

    /// Capture the app handle so the scenePhase observer can drive subscription
    /// refreshes off the same instance without re-reading `_app` (which would
    /// strip @MainActor isolation inside the closure).
    private var subscriptionRef: SubscriptionManager { app.subscription }

    /// Task 6.19 — extract the Take UUID from a Spotlight activity payload and
    /// route the UI to it. Handles both the CSSearchableItem default activity
    /// (UUID under `CSSearchableItemActivityIdentifier`) and the named
    /// `viewTake` activity (UUID under `takeID`). Fails silently if the Take
    /// no longer exists in the store — Spotlight may surface a deleted item
    /// before its async deindex propagates.
    @MainActor
    private func handleSpotlight(_ activity: NSUserActivity) {
        let raw = (activity.userInfo?[CSSearchableItemActivityIdentifier] as? String)
            ?? (activity.userInfo?[SpotlightConstants.userInfoTakeIDKey] as? String)
        guard let raw, let uuid = UUID(uuidString: raw) else { return }

        // Return the dock to RESTING (clearing any live filter) BEFORE setting
        // the target, so the row is guaranteed visible on the unfiltered
        // timeline. The UIKit timeline consumes `ui.revealTargetTakeID`
        // (scroll + ember pulse, then it clears the state); the pinned Obie is
        // handled by DailiesView directly. We deliberately do not open the
        // editor here — editing is gated for lapsed users, and a Spotlight tap
        // shouldn't surface the paywall.
        app.ui.exitToResting()
        // Verify the Take still exists; fail silently if not. Only checkable
        // while UNLOCKED — a cold Spotlight tap lands on the LOCKED app, where
        // the store is still the empty placeholder. Set the target
        // anyway in that case: the timeline's reveal stays pending until the
        // row appears after unlock, and never fires for a Take that's gone
        // (Spotlight may surface a deleted item before its deindex propagates).
        if app.lockState == .unlocked {
            let allTakes = (try? app.dailiesVM.store.allTakes()) ?? []
            guard allTakes.contains(where: { $0.id == uuid }) else { return }
        }
        app.ui.revealTargetTakeID = uuid
    }

    /// Drain a capture request queued by a widget / the New Take intent / the
    /// Control / a Shortcut (2026-06-23). Every "open Catchlight and capture"
    /// surface funnels through `CaptureRouting`'s App-Group hand-off and lands here.
    ///
    /// LOCK (zero-Face-ID, owner 2026-06-23): if the app is UNLOCKED the
    /// capture opens the normal inline editor. If LOCKED, it lands in a blank
    /// in-memory editor IMMEDIATELY (`app.lockedCapture`) — no app-lock prompt
    /// before typing — and the single Face ID is deferred to save
    /// (`AppModel.saveLockedCapture`). The timeline/existing Takes stay gated: the
    /// store is still the empty placeholder, so nothing decrypted is on screen.
    @MainActor
    private func drainPendingCapture() {
        guard let pending = CaptureRouting.pending() else { return }
        guard let draft = makeCaptureDraft(pending) else {
            CaptureRouting.clearPending()   // .audio reserved — genuinely nothing to route
            return
        }
        // CLEAR ONLY AFTER ROUTING (owner-reported 2026-08-11, test 37: "New Take opened the app,
        // but no editor — only the first time"). This used to clear the hand-off up front and then
        // hit `ensureEntitled()`, which returns false while `subscription.status` is still
        // unresolved — and on a COLD launch StoreKit resolves asynchronously, so there is a window
        // at first activation where an entitled user reads as unentitled. The capture was already
        // destroyed by then, hence nothing appeared; by the second run the status had resolved and
        // it worked, which is exactly the reported shape.
        //
        // Keeping the request until it is actually routed makes the failure retryable instead of
        // fatal. That matters most for a Siri/Shortcuts capture, where the pending payload carries
        // the user's own dictated words — losing it loses content, not just a blank editor.
        // A capture that ARRIVES WITH TEXT is a finished thought, not a draft — SAVE it, never
        // open an editor on it (owner 2026-08-11: "liked it better when it saved without me
        // needing to touch the phone"). Dictating to Siri is the case that matters: you have
        // already said the thing, and being handed an editor makes you finish something you
        // finished a second ago.
        //
        // Routed through the SHARED QUEUE rather than saved here, because that path already
        // solves the locked case correctly: it holds the item and commits it at the next unlock,
        // so a locked phone costs the user nothing and demands no Face ID. A blank launcher (a
        // widget, the Control, the Action button) still opens the editor below — there is nothing
        // to save yet, and an editor is exactly what it asked for.
        //
        // The pending slot is cleared only once the queue has taken the text. The queue refuses
        // when there is no capture inbox key yet (R7: after an update, before the first unlock
        // publishes it), and the slot then keeps the words for the next activation to retry.
        if let text = pending.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if CaptureRouting.enqueueShared(.init(text: text, isObie: pending.mode == .obie)) {
                CaptureRouting.clearPending()
                drainSharedCaptures()
            }
            return
        }
        if app.lockState == .unlocked {
            // Owner 2026-06-23: a lapsed user hits the paywall instead of capturing,
            // consistent with the dock + and RootView.newTake ("open app, then paywall").
            // The request SURVIVES: `subscriptionStatus` changing re-drains (see the app body),
            // so it completes the moment entitlement resolves — whether that is StoreKit catching
            // up or the user subscribing at the paywall it just raised.
            guard app.ensureEntitled() else { return }
            CaptureRouting.clearPending()
            app.ui.exitToResting()
            app.ui.pendingInlineNewTake = draft
        } else {
            // Zero-Face-ID capture: type now, unlock at save. Entitlement is checked
            // post-unlock in saveLockedCapture (ensureEntitled needs the unlocked state).
            // Never clobber an IN-PROGRESS locked draft (2026-07-01): a second
            // widget/Control tap while the user is mid-typing would replace their
            // text with a fresh blank. Keep the live draft and DISCARD the new request —
            // a deliberate drop, so it is cleared explicitly rather than left to re-fire.
            guard app.lockedCapture == nil else {
                CaptureRouting.clearPending()
                return
            }
            CaptureRouting.clearPending()
            app.lockedCapture = draft
        }
    }

    /// Show the Take a notification TAP asked for (owner-reported 2026-08-11).
    ///
    /// Tapping a reminder used to open the plain timeline with no sign of which Take had fired —
    /// "I couldn't remember which one to look at". Routes through the SAME reveal the Spotlight
    /// deep link uses (`ui.revealTargetTakeID`), so the row is scrolled to and pulsed, and the
    /// locked case is already handled there: the reveal stays pending until the row exists after
    /// unlock.
    ///
    /// Deliberately does NOT open the editor, matching `handleSpotlight`. Editing is gated for
    /// lapsed users and a reminder tap must never surface the paywall.
    @MainActor
    private func drainPendingReveal() {
        guard let uuid = NotificationPresenter.takePendingReveal() else { return }
        app.ui.exitToResting()
        // Only checkable while unlocked — the locked app holds the empty placeholder store, so a
        // cold tap sets the target regardless and the timeline resolves it after unlock.
        if app.lockState == .unlocked {
            let all = (try? app.dailiesVM.store.allTakes()) ?? []
            guard all.contains(where: { $0.id == uuid }) else { return }
        }
        app.ui.revealTargetTakeID = uuid
    }

    /// Commit anything the Share Extension queued while we were away (2026-08-11).
    ///
    /// The extension has no master key, so it can only queue (see `ShareViewController`); this
    /// is where shared content actually becomes Takes. Unlike a widget capture, a share is NOT
    /// opened in the editor: sharing three articles would mean three editors, and the user has
    /// already decided to keep the content — it's saved, and it's on the timeline to edit.
    ///
    /// Three ordering rules, each load-bearing:
    ///   • UNLOCKED ONLY. Saving needs the store, so a locked app leaves the queue untouched
    ///     for the next open rather than dropping it.
    ///   • CLEAR ONLY WHAT WAS WRITTEN. The entries read are the ones cleared, by their own
    ///     keys and only after the saves, so a share arriving mid-drain isn't discarded unread,
    ///     and a crash between the two doesn't lose content.
    ///   • ENTITLEMENT FIRST, and the queue survives it. A lapsed user's shares stay queued
    ///     behind the paywall instead of being silently binned — matching `drainPendingCapture`,
    ///     which also refuses to capture but never destroys the request.
    ///
    /// The queue is SEALED (R7): each capture is opened with the inbox key derived from the
    /// session's keys. One sealed for a previous account cannot be opened by anyone, so it is
    /// reported on the strip and cleared, not left to fill the queue.
    @MainActor
    private func drainSharedCaptures() {
        guard app.lockState == .unlocked, let keys = app.sessionKeys else { return }
        let inbox = keys.captureInboxPrivateKey()
        let lost = CaptureRouting.unopenableSharedEntries(opening: inbox)
        if !lost.isEmpty {
            CaptureRouting.clearShared(lost)
            app.reportUnopenableCaptures(lost.count)
        }
        let queued = CaptureRouting.sharedQueueEntries(opening: inbox)
        guard !queued.isEmpty else { return }
        guard app.ensureEntitled() else { return }

        var lastSavedID: UUID?
        var saved: [CaptureRouting.SharedEntry] = []
        for entry in queued {
            let item = entry.item
            var take = app.dailiesVM.createTake()
            take.blocks = [.textLine(item.text)]
            // Obie via the model's own setter, so its "Obie implies Important" rule applies;
            // the store's single-Obie upsert demotes the previous one on save, exactly as the
            // Obie widget does. Only the Siri "New Obie" capture sets this — the share sheet's
            // shaping pills were cut as off-brand (owner 2026-08-11).
            if item.isObie { take.isObie = true }
            take.normaliseActivityFloor()
            // Only what was written leaves the queue: a failed save keeps the capture for the next
            // drain rather than losing it.
            guard app.dailiesVM.save(take) else { continue }
            lastSavedID = take.id
            saved.append(entry)
        }
        CaptureRouting.clearShared(saved)
        // Show what just landed when exactly ONE thing did (owner 2026-08-11). A dictated Take
        // saves without the user touching anything, so without this it is saved invisibly and
        // they have to go looking to believe it. Several at once (a batch of shares) get no
        // reveal — pulsing an arbitrary one of them would be a lie about the rest.
        if queued.count == 1, saved.count == 1, let lastSavedID {
            app.ui.exitToResting()
            app.ui.revealTargetTakeID = lastSavedID
        }
    }

    /// Build the in-memory draft for a capture, shared by the unlocked (inline) and
    /// locked (zero-Face-ID) paths so they can't drift. nil for `.audio` (reserved
    /// until the recording engine ships). An Obie draft is pre-flagged; the store's
    /// single-Obie upsert demotes the previous Obie when it saves.
    @MainActor
    private func makeCaptureDraft(_ pending: CaptureRouting.Pending) -> Take? {
        guard pending.mode != .audio else { return nil }
        var take = app.dailiesVM.createTake()
        if pending.mode == .obie { take.isObie = true }
        if let text = pending.text, !text.isEmpty {
            take.blocks = [.textLine(text)]
        }
        // A fresh Take has no blocks; the inline editor needs a focusable block for the
        // caret/keyboard (mirrors the timeline's beginNewInlineEdit).
        if take.blocks.isEmpty { take.blocks = [.textLine("")] }
        take.normaliseActivityFloor()
        return take
    }

    /// True when the app is only hosting the unit tests. Its own StoreKit calls would then
    /// run before a test's StoreKit testing session exists and go to Apple's sandbox, where
    /// a later test purchase waits on a sign-in that nobody answers.
    static var hostsUnitTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }

    /// The app's first StoreKit calls. `startObservingUpdates` is idempotent.
    static func readStoreAtLaunch(_ subscription: SubscriptionManager) async {
        guard !hostsUnitTests else { return }
        subscription.startObservingUpdates()
        await subscription.loadProduct()
        await subscription.refreshEntitlements()
    }

    var body: some Scene {
        WindowGroup {
            // Root GeometryReader: the ONE place the real window safe-area
            // insets are visible (everything inside runs full-bleed via
            // `.ignoresSafeArea(.container)` below). The top inset is passed
            // down the environment for pinned chrome (DailiesView heading).
            GeometryReader { rootGeo in
            ZStack {
                Color.ckBackground.ignoresSafeArea()

                RootView()
                    .environment(app)
                    .environment(app.ui)
                    .environment(app.conflictQueue)
                    .environmentObject(session)

                if session.jailbreakWarning {
                    JailbreakBanner()
                }

                // Cover decrypted content before the app-switcher snapshot — but
                // ONLY when unlocked. While locked, LockView is already on screen and
                // reveals nothing, so the overlay would just flash over it during the
                // unlock sheet.
                if session.isObscured && app.lockState == .unlocked {
                    PrivacyOverlay()
                }

            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // `.container` ONLY (2026-06-10 dock redesign): the bare
            // `.ignoresSafeArea()` also ignored the KEYBOARD region, which
            // pinned the bottom dock underneath the software keyboard — fatal
            // once the dock hosts the search field and its ×/confirm buttons
            // (the keyboard's emoji key sat exactly over ×). Container edges
            // keep the full-bleed layout; the keyboard inset now lifts the
            // dock above the keyboard while searching.
            .ignoresSafeArea(.container)
            .environment(\.deviceTopInset, rootGeo.safeAreaInsets.top)
            // Mirror of deviceTopInset for the BOTTOM edge
            // (home-indicator zone). The app runs full-bleed, so this is the one
            // place the real bottom inset is visible; the dock + onboarding pill
            // row read it from the environment to rest above the home indicator.
            .environment(\.deviceBottomInset, rootGeo.safeAreaInsets.bottom)
            .environment(\.homeIndicatorInset, homeIndicatorInset)
            .environment(\.irisLeadingInset, CatchlightLayout.irisLeadingInset(
                addColumnX: CatchlightLayout.addColumnX(containerWidth: rootGeo.size.width)))
            .preferredColorScheme(
                (SettingsViewModel.AppearanceMode(rawValue: appearanceModeRaw) ?? .system).colorScheme
            )
            .task {
                // Remove any decrypted export files a crash or an unfinished
                // share sheet left in tmp — the only other cleanup path is the
                // share sheet's own completion handler.
                ExportCoordinator.sweepStaleExports()
                // Task 6.21: kick off the subscription state machine on first
                // launch. Entitlements are then re-checked on every
                // scenePhase → .active.
                await Self.readStoreAtLaunch(subscriptionRef)
            }
            // Task 6.19 — Spotlight deep link. iOS routes a Spotlight tap on
            // a Catchlight result through this activity type; we pull the
            // Take UUID out of userInfo and let DailiesView focus the row.
            // `CSSearchableItemActionType` covers taps on `CSSearchableItem`s
            // directly; the named activity type catches the equivalent
            // NSUserActivity path if we ever swap mechanisms.
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                handleSpotlight(activity)
            }
            .onContinueUserActivity(SpotlightConstants.userActivityType) { activity in
                handleSpotlight(activity)
            }
            // Capture deep link (2026-06-23) — launcher widgets open the app via
            // `catchlight://new?mode=…` (widgetURL). Queue the request and drain;
            // if still locked, the lockState hook drains it post-unlock.
            .onOpenURL { url in
                guard let mode = CaptureRouting.mode(from: url) else { return }
                CaptureRouting.setPending(.init(mode: mode))
                drainPendingCapture()
            }
            // Entitlement resolving is a second chance to route a held capture (2026-08-11):
            // StoreKit finishing its cold-launch lookup, or the user subscribing at the paywall
            // the drain just raised. No-op when nothing is pending.
            .onChange(of: app.subscriptionStatus) { _, _ in
                drainPendingCapture()
            }
            // A reminder TAP while the app is already foregrounded — reveal at once rather than
            // waiting for the next activation (2026-08-11).
            .onReceive(NotificationCenter.default.publisher(
                for: NotificationPresenter.revealRequested)) { _ in
                drainPendingReveal()
            }
            // Re-lock when the DEVICE locks (auto-lock or manual), not on
            // mere app-switching. `protectedDataWillBecomeUnavailable` fires on
            // device lock only; the app drops its keys + encrypted store and the
            // next foreground shows LockView. Re-lock cadence thus follows the
            // user's iOS Auto-Lock, not an app-defined timer.
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                app.relock()
            }
            }   // GeometryReader (rootGeo)
            .background(
                GeometryReader { keyboardFree in
                    Color.clear
                        .onAppear { homeIndicatorInset = keyboardFree.safeAreaInsets.bottom }
                        .onChange(of: keyboardFree.safeAreaInsets.bottom) { _, inset in
                            homeIndicatorInset = inset
                        }
                }
                .ignoresSafeArea(.keyboard)
            )
        }
        .onChange(of: session.isObscured && app.lockState == .unlocked) { _, shown in
            PrivacyCurtainWindow.show(shown)
        }
        .onChange(of: scenePhase) { _, newPhase in
            session.handleScenePhase(newPhase)
            // Raise the curtain in this same pass, before the system snapshot.
            PrivacyCurtainWindow.show(session.isObscured && app.lockState == .unlocked)
            if newPhase == .background {
                // Mark an ORDERLY exit: if this flag is still set at the next launch, the run died
                // (crash / watchdog / jetsam) and `recordLaunch` logs it. The diagnostics log is
                // in-process, so it can never witness its own death — only its absence afterwards.
                DiagnosticsLog.shared.markCleanExit()
                // Push this session's edits out before suspension (runs under
                // a background-task assertion with the in-memory keys), then
                // schedule the opportunistic BG refresh.
                backgroundSync.syncNow(trigger: .appEnteringBackground)
                backgroundSync.scheduleNext()
            }
            if newPhase == .active {
                // DECIDE THE LOCK STATE BEFORE ROUTING ANYTHING (owner-reported 2026-08-11:
                // "phone was unlocked, Catchlight asked separately" after a Siri capture).
                //
                // The grace re-lock used to run in RootView's own `.active`, racing the capture
                // drain below. When the drain won, it saw an app still nominally UNLOCKED, took
                // the unlocked branch and handed the draft to the inline editor — and only then
                // did the re-lock fire, throwing up Face ID. The zero-Face-ID path never got a
                // look in, because at the moment of the decision the app did not yet know it was
                // about to lock.
                //
                // Hoisting it here makes the order deterministic: the drain now sees the TRUE
                // lock state and routes a capture on a locked app to `LockedCaptureView` (type
                // now, unlock at save), which is the whole point of that screen. RootView still
                // calls this and is unaffected — `relockIfAwayTooLong` consumes its timestamp, so
                // the second call is a no-op.
                app.relockIfAwayTooLong()
                // Foreground sync is the PRIMARY sync path on hardware: the
                // `.userPresence` master key cannot be unwrapped by a cold
                // background task, so opening the app is when changes from
                // other devices arrive. Throttled internally (60 s) because
                // `.inactive → .active` also fires for Face ID sheets,
                // Notification Centre, and the app switcher.
                backgroundSync.syncNow(trigger: .appBecameActive)
                // Notice a REVOKED notification permission (owner 2026-07-16). Revoking in iOS
                // Settings silently kills every time-reminder, and nothing else in the app would
                // ever tell us. Foreground is the only moment we can see it; it writes only on a
                // CHANGE, so this can't flood despite .active firing often.
                Task { @MainActor in
                    let status = await ReminderScheduler.recordAuthorizationStatusIfChanged()
                    #if DEBUG
                    // The UI-test fixture sets `.denied` itself (see Wiring); the simulator's
                    // real answer must not overwrite it.
                    if ProcessInfo.processInfo.arguments.contains("--uitesting-notifications-off") { return }
                    #endif
                    app.notificationStatus = status
                    app.refreshRemindersSilencedOnset()
                }
                // Refresh which reminders are currently snoozed (owner 2026-06-21) so
                // the timeline shows "Snoozed", not "Overdue". Reads the OS pending queue
                // (no key needed), so it's fine here regardless of lock state.
                app.dailiesVM.refreshSnoozedReminders()
                Task { @MainActor in
                    guard !Self.hostsUnitTests else { return }
                    await subscriptionRef.refreshEntitlements()
                }
                // Task 6.13 — surface a stale/unresolvable cloud-folder
                // bookmark through the existing sync-error strip, once it has
                // failed every re-check (see `verifyCloudFolder`). Cheap to
                // run on every activation; no-op when sync is not configured.
                app.startCloudFolderCheck()
                // Shared items land as saved Takes BEFORE the widget capture below, which may
                // open an editor: saving runs a `reload()`, and doing that underneath an open
                // editor is the kind of ordering that strands a draft.
                drainSharedCaptures()
                // A reminder tapped from a COLD launch: this delegate can run before any view is
                // observing the notification above, so the tap is also held statically and drained
                // here.
                drainPendingReveal()
                // An intent/Control/Shortcut foregrounds the app via this path;
                // drain any queued capture (no-op if still locked — see below).
                drainPendingCapture()
            }
        }
        .onChange(of: app.lockState) { _, newState in
            // The app-entry unlock owns the ONLY Face ID prompt; sync never authenticates
            // (see Wiring.makeSyncEngine). On a cold launch the `.active` sync trigger above
            // races ahead of the unlock and now skips (keys aren't cached yet), so kick a
            // sync the moment the unlock caches them — inbound changes still arrive on
            // launch, with no second Face ID prompt (owner 2026-06-20).
            if newState == .unlocked {
                backgroundSync.syncNow(trigger: .appBecameActive)
                // Activation may have read a refusal while still locked (2026-11-07).
                app.refreshRemindersSilencedOnset()
                // Apply any "Dismiss" taps made while locked (owner 2026-06-22) BEFORE the
                // rebuild below — turning the reminder's alarm off in the store, so the
                // re-arm doesn't resurrect a reminder the user just dismissed.
                app.dailiesVM.applyPendingReminderActions()
                // Top up the rolling windows of any repeating reminders now the store is
                // readable (keys cached) — they don't auto-extend, so opening the app is
                // when we re-arm the next batch (owner 2026-06-21).
                app.dailiesVM.refreshRecurringSchedules()
                // …and drop alarms whose Take no longer exists. Separate from the re-arm
                // above because that one CANNOT reach them: it clears identifiers derived
                // from the takes it is handed, so an orphan is never in its clear list.
                // The owner met this through Start over, which wipes the store and leaves
                // the alarms it scheduled still registered with iOS (2026-09-11).
                Task { await app.dailiesVM.sweepOrphanedReminders() }
                // Anything shared while locked now has a readable store to land in (2026-08-11).
                // Before the widget capture, for the reload-under-an-open-editor reason above.
                drainSharedCaptures()
                // …and a reminder tapped while locked reveals once the store is readable.
                drainPendingReveal()
                // A capture queued by a widget/intent before unlock now drains into
                // the blank (or pre-filled) editor (2026-06-23).
                drainPendingCapture()
            }
        }
    }
}

/// Non-blocking jailbreak advisory, surfaced over the UI (brief §5.11). Kept minimal
/// and dismissible-by-ignoring; the security posture is enforced elsewhere.
struct JailbreakBanner: View {
    var body: some View {
        VStack {
            Text(JailbreakDetector.warningMessage)
                .font(.caption)
                .multilineTextAlignment(.center)
                .padding(10)
                .flatPanel(fill: .ckSurface)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(JailbreakDetector.warningMessage)
    }
}

/// The same curtain in a window of its own above every other, so it also covers a sheet
/// (Settings, the Privacy phrase, a refund sheet). The overlay in the root view sits under
/// any presented sheet, and the app-switcher card then showed the sheet.
@MainActor
enum PrivacyCurtainWindow {
    private static var window: UIWindow?

    static func show(_ shown: Bool) {
        guard shown else {
            window?.isHidden = true
            return
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState != .unattached }) ?? scenes.first else { return }
        let curtain = window ?? {
            let made = UIWindow(windowScene: scene)
            made.windowLevel = .alert + 1
            made.rootViewController = UIHostingController(rootView: PrivacyOverlay())
            return made
        }()
        // Match the app's chosen appearance, which the root view sets on its own window.
        let appWindow = scene.windows.first { $0 !== curtain && !$0.isHidden }
        curtain.overrideUserInterfaceStyle = appWindow?.traitCollection.userInterfaceStyle ?? .unspecified
        curtain.isHidden = false
        window = curtain
    }
}

/// Branded curtain shown over content when the app is inactive/backgrounded so the
/// system snapshot never captures decrypted Take content (Encryption Architecture
/// §12.2). Mirrors the splash / lock screen — the brand mark centred on the adaptive
/// Paper/Ink background — so the app-switcher card reads as Catchlight, on-brand in
/// both appearances.
struct PrivacyOverlay: View {
    var body: some View {
        ZStack {
            Color.ckBackground.ignoresSafeArea()
            VStack(spacing: CatchlightWordmark.iconGap) {
                CatchlightMark(style: .tile)
                CatchlightWordmark()
            }
            .accessibilityHidden(true)
        }
    }
}

