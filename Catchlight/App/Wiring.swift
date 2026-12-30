//
//  Wiring.swift
//  Catchlight (iOS app target)
//
//  The composition root. This is the single place where the platform-agnostic
//  CatchlightCore protocols are bound to their concrete iOS implementations:
//
//      TakeStore          → EncryptedTakeStore   (SQLite3, AES-256-GCM payload columns,
//                                                 NSFileProtection, App Group container)
//      CloudFolder        → FileCloudFolder      (Files API, security-scoped bookmark)
//
//  Master-key derivation is performed in-process by CatchlightCore's
//  `MasterKeyDerivation` (HKDF-SHA-256 via CryptoKit) — no platform binding needed.
//
//  Keeping all the platform glue here means CatchlightCore — and therefore the
//  future Web/Android/Mac ports — never depend on any iOS type.
//

import Foundation
import CatchlightCore

enum Wiring {
    /// Where the persisted cloud-folder bookmark lives (non-sensitive reference).
    /// Internal so Settings → Cloud Storage (Task 3.12) writes to the SAME key
    /// the background sync engine reads from below.
    static let bookmarkDefaultsKey = "catchlight.cloudFolderBookmark"
    /// Legacy paste-a-URL slot, retired 2026-06-22 (a typed path can never gain
    /// iOS write access — only a folder picked through Files works). Kept private
    /// solely to purge any value an earlier build persisted; nothing reads it.
    private static let legacyCloudFolderURLStringKey = "catchlight.cloudFolderURLString"
    private static let deviceIdDefaultsKey = "catchlight.deviceId"

    /// Task 6.13 — resolve a persisted folder bookmark to a URL while surfacing
    /// the stale flag. Returns the URL together with a boolean indicating that
    /// the bookmark is stale (drive unmounted, permissions revoked, file moved).
    /// Callers should treat `isStale == true` as "cloud sync is paused; ask the
    /// user to re-pick the folder." Returns nil when no bookmark exists.
    /// Throws if the bookmark data is present but can't be resolved at all.
    static func resolveCloudFolderURL() throws -> (url: URL, isStale: Bool)? {
        guard let data = UserDefaults(suiteName: AppGroup.identifier)?
            .data(forKey: bookmarkDefaultsKey) else { return nil }
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        return (url, stale)
    }

    /// Clear the persisted cloud-folder bookmark and URL fallback. The next
    /// sync attempt will return to local-only mode (no error surfaced — local
    /// only is the documented absence-of-cloud state, not an error).
    static func clearCloudFolderBookmark() {
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        defaults?.removeObject(forKey: bookmarkDefaultsKey)
        defaults?.removeObject(forKey: legacyCloudFolderURLStringKey)
        DiagnosticsLog.shared.record(.cloudFolderDisconnected)
    }

    /// Structured cloud-bookmark error so the UI layer can map to a user-
    /// readable string without inspecting NSError-level details.
    enum CloudBookmarkError: Error, Equatable {
        /// Bookmark resolved but the OS reports it is stale (drive unmounted,
        /// permissions revoked, file moved). Sync will fail until the user
        /// re-picks the folder.
        case stale
        /// Bookmark data is present but cannot be resolved at all (corrupt
        /// or referring to a deleted volume).
        case unresolvable
    }

    /// Check the persisted bookmark's health and return a structured error
    /// when the cloud folder is configured but unavailable. Returns nil when:
    ///   • no bookmark is configured (local-only mode), OR
    ///   • the bookmark resolves cleanly and is not stale.
    /// Designed to be cheap to call on scene activation.
    /// Every failed resolve is logged with its system error, including ones a re-check clears,
    /// so the cause of a passing failure can be read from a support export.
    static func checkCloudBookmarkHealth(log: DiagnosticsLog = .shared) -> CloudBookmarkError? {
        do {
            guard let resolved = try resolveCloudFolderURL() else { return nil }
            return resolved.isStale ? .stale : nil
        } catch {
            let ns = error as NSError
            let under = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)
                .map { "\($0.domain) \($0.code)" } ?? "none"
            log.record(.cloudFolderCheckFailed(domain: ns.domain, code: ns.code, underlying: under))
            return .unresolvable
        }
    }

    /// Stable per-install device UUID. Generated on first read and persisted in the
    /// App Group `UserDefaults`. Used as `deviceId` in the sync lock file so the
    /// holder of a fresh lock is identifiable.
    static func deviceId() -> UUID {
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        if let existing = defaults?.string(forKey: deviceIdDefaultsKey),
           let uuid = UUID(uuidString: existing) {
            return uuid
        }
        let fresh = UUID()
        defaults?.set(fresh.uuidString, forKey: deviceIdDefaultsKey)
        return fresh
    }

    // MARK: - Phase 6 UI composition

    /// In-memory key hierarchy cached after the user's interactive unlock
    /// (2026-06-10, foreground-sync support). The master key itself carries
    /// `.userPresence`, so every fresh Keychain retrieve costs a Face ID
    /// prompt — and is impossible in a background task. Foreground sync
    /// triggers reuse the keys already unlocked for the session instead of
    /// prompting again. Process-lifetime only; never persisted. Main-thread
    /// confined: set in makeStore, cleared in clearSessionKeys (relock, main),
    /// read in makeSyncEngine — and the BGTask path hops to MAIN before calling
    /// `makeEngine()` (BackgroundSyncCoordinator.handle, 2026-07-01) precisely
    /// to keep this confinement true; KeyHierarchy is a struct, so an off-main
    /// read racing the clear would be a torn read, not just staleness.
    nonisolated(unsafe) private static var sessionKeys: KeyHierarchy?

    // NOTE (2026-07-01): the no-arg `makeStore()` variant — which retrieved the
    // master key itself and would have re-prompted Face ID — was DELETED (owner-
    // approved). It had zero callers, and reviving it would reintroduce the
    // double-prompt. `makeStore(keys:)` below is the only path.

    /// Open the production store from an ALREADY-unlocked key hierarchy — no
    /// Keychain access, so no Face ID/passcode prompt. The app-entry
    /// unlock path uses this after `SessionController.unlock()` so the single
    /// `.userPresence` prompt belongs to `unlock()` alone (no double-prompt).
    /// Primes `sessionKeys` so foreground sync reuses the same keys.
    static func makeStore(keys: KeyHierarchy) -> TakeStore? {
        do {
            let store = try EncryptedTakeStore(keys: keys)
            sessionKeys = keys
            return store
        } catch {
            // The lock screen shows a generic "library couldn't be opened"
            // message; the REASON (schema-too-new vs corruption vs a failed
            // legacy migration) was previously swallowed by `try?` and
            // undiagnosable from a bug report (2026-07-02). Leave a content-free
            // breadcrumb — StorageError carries no Take content by design.
            DiagnosticsLog.shared.record(.libraryOpenFailed(String(describing: error)))
            return nil
        }
    }

    /// Drop the cached session keys (re-lock). Called by `AppModel.relock()`
    /// when the device locks, so a subsequent foreground sync can't reuse stale
    /// keys and must wait for a fresh unlock.
    static func clearSessionKeys() { sessionKeys = nil }

    /// The keys the open store was unlocked with, for the capture drain to open the sealed queue
    /// (R7). Not `SessionController.currentKeys()`: that drops its keys on every trip to the
    /// background, while the app stays unlocked and this cache lives until the relock. Main thread
    /// only, like the cache itself.
    static func currentSessionKeys() -> KeyHierarchy? { sessionKeys }

    /// Build the application-scope model that drives the whole UI. Decides onboarding
    /// vs. main app based on whether a master key already exists, and supplies the
    /// production store provider used after onboarding completes.
    ///
    /// **UI-test mode** — when the process was launched with `--uitesting`, the model
    /// skips onboarding entirely, runs against a fresh `InMemoryTakeStore` seeded
    /// with two known Takes, and uses no production store provider. This is the
    /// standard XCUITest pattern (Apple's "launchArguments" hand-off) — it gives
    /// the test bundle a known resting state on every launch with no Keychain or
    /// SQLite state to clear between methods.
    @MainActor
    static func makeAppModel(session: SessionController) -> AppModel {
        // `#if DEBUG` so the test hook is COMPLETELY removed from Release
        // archives — a stripped binary cannot land in the UI-test branch even
        // if launched with `--uitesting`. The UI tests run against the Debug
        // scheme (XcodeGen's default for `test` actions), so this gate is
        // transparent to the test suite.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--uitesting") {
            // Pin the timeline order for deterministic fixtures: the flow tests
            // assume newest-first ("Call the framer back" on top). The app's
            // user-facing DEFAULT is oldest-first (TakeSort, owner 2026-06-16), but
            // a UI test controls its own environment — so force newest-first here.
            UserDefaults.standard.set(SettingsViewModel.TakeSort.newestFirst.rawValue,
                                      forKey: SettingsViewModel.TakeSort.defaultsKey)
            // Every UI test starts on the default Scene, whatever an earlier test chose.
            CatchlightScene.sharedDefaults.removeObject(forKey: SettingsViewModel.SceneChoice.defaultsKey)
            let store = InMemoryTakeStore()
            // Explicit creation times 1s apart: timestamps are truncated to
            // millisecond precision (wire resolution), so two back-to-back
            // `Take()` inits can TIE on createdAt — and a tied newest-first
            // sort is unstable, flipping which row is on top between launches
            // (UI tests assume "Call the framer back" is the top row).
            let base = Date()
            // `--uitesting-demo` seeds the believable Takes the site's motion clips are recorded
            // on (scripts/site-clips), in place of the two fixture Takes.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-demo") {
                DemoTakes.seed(into: store, base: base,
                               shop: ProcessInfo.processInfo.arguments.contains("--uitesting-demo-shop"))
            } else {
                try? store.upsert(Take(createdAt: base.addingTimeInterval(-1),
                                       blocks: [.textLine("Buy film for the weekend shoot")]))
                try? store.upsert(Take(createdAt: base, blocks: [.textLine("Call the framer back")]))
            }
            // `--uitesting-fill` adds ten older two-line Takes below those two, so the timeline
            // runs under the toolbar and a Take sits just above it (the Focus row placement test).
            if ProcessInfo.processInfo.arguments.contains("--uitesting-fill") {
                for k in 0..<10 {
                    try? store.upsert(Take(createdAt: base.addingTimeInterval(Double(-10 - k)),
                                           blocks: [.textLine("Filler Take \(k + 1), long enough to wrap onto a second line")]))
                }
            }
            // UI-test build is treated as fully entitled by default so existing
            // flow tests aren't gated by the paywall. Pass `--uitesting-lapsed`
            // alongside to exercise the paywall path explicitly.
            let manager = SubscriptionManager(defaults: isolatedTestDefaults())
            if !ProcessInfo.processInfo.arguments.contains("--uitesting-lapsed") {
                manager.forceStatusForTesting(.subscribed)
            } else {
                manager.forceStatusForTesting(.lapsed)
            }
            // `--uitesting-purchase-error` shows the paywall as a failed purchase leaves it.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-purchase-error") {
                manager.showPurchaseErrorForTesting()
            }
            manager.restoreFailsForTesting = ProcessInfo.processInfo.arguments.contains("--uitesting-restore-error")
            // `--uitesting-locked-capture` lands the run on `LockedCaptureView` directly
            // (audit 2026-08, V2): that screen is otherwise unreachable under test — it
            // needs a LOCKED model AND a pending capture, which only a widget/intent
            // hand-off produces. Seeds both, so `LockedCaptureUITests` can assert the
            // save catcher is a real accessibility element. `RootView` never auto-raises
            // the unlock while a capture is pending, so the run stays on the screen.
            let startOnLockedCapture =
                ProcessInfo.processInfo.arguments.contains("--uitesting-locked-capture")
            // `--uitesting-locked` lands the run on the lock screen itself, so its bottom button's
            // place can be measured. The test unlock always fails, so the screen stays.
            let startLocked = ProcessInfo.processInfo.arguments.contains("--uitesting-locked")
            let model = AppModel(
                needsOnboarding: false,
                initialStore: store,
                session: session,
                makeStoreFromKeys: { _ in nil },
                unlockKeys: { throw KeychainError.notFound },   // an attempted save just re-arms the retry hint
                // UI tests bypass the lock screen — EXCEPT the locked-capture fixture,
                // which exists to show it.
                lockState: (startOnLockedCapture || startLocked) ? .locked : .unlocked,
                subscription: manager,
                // UI tests must not touch the real Spotlight index — keep the
                // user's device search results clean across runs.
                spotlight: NoopSpotlightIndexer()
            )
            // `--uitesting-restore` lands the run on the second-device restore
            // sheet (audit 2026-08, V8/T7): the phrase grid is otherwise
            // unreachable under test — onboarding is skipped and Settings opens
            // by a gesture. Same test-seam rationale as `--uitesting-locked-capture`.
            // SettingsView reads the same argument to raise its sheet.
            // `--uitesting-phrase` and `--uitesting-cloud-storage` raise Settings the same way,
            // and SettingsView raises the Privacy phrase or Cloud Storage sheet over it.
            let settingsSheetArgs = ["--uitesting-restore", "--uitesting-phrase", "--uitesting-cloud-storage"]
            if settingsSheetArgs.contains(where: ProcessInfo.processInfo.arguments.contains) {
                model.ui.isSettingsPresented = true
            }
            // The same blank one-block draft `makeCaptureDraft` builds for a blank
            // launcher — the editor needs a focusable block for the caret/keyboard.
            if startOnLockedCapture { model.lockedCapture = Take(blocks: [.textLine("")]) }
            // `--uitesting-notice` raises the quarantine notice strip above the page:
            // the strip pushes the heading and its fade down, and the editor card must stop below
            // where they actually are. Otherwise unreachable under test, since it needs a cloud
            // copy that fails verification.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-notice") {
                model.reportQuarantined([UUID()])
            }
            // `--uitesting-unverified` seeds one of each unverified-copy shape into the conflict
            // queue (2026-09-30), so the review sheet can be exercised and screenshotted: it is
            // otherwise unreachable under test, since it needs a cloud copy failing verification.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-unverified"),
               let seeded = try? store.allTakes(), seeded.count >= 2 {
                let older = Date().addingTimeInterval(-3 * 24 * 3600)
                var both = seeded[0]; both.blocks = [.textLine("Buy film for the weekend")]; both.modifiedAt = older
                let lost = Take(createdAt: older, modifiedAt: older, blocks: [.textLine("Ideas for the spring shoot")])
                model.conflictQueue.enqueueUnverified([
                    UnverifiedCopy(id: seeded[0].id, local: seeded[0], cloud: both),
                    UnverifiedCopy(id: seeded[1].id, local: seeded[1], cloud: nil),
                    UnverifiedCopy(id: lost.id, local: nil, cloud: lost),
                ])
            }
            // Each UI test starts with the reminders-silenced strip not yet closed, unless it
            // relaunches with `--uitesting-keep-dismissals` to check the close lasts.
            if !ProcessInfo.processInfo.arguments.contains("--uitesting-keep-dismissals") {
                UserDefaults.standard.removeObject(forKey: ReminderScheduler.silencedBannerDismissedKey)
            }
            // `--uitesting-notifications-off` raises the reminders-silenced strip: iOS
            // notifications refused, and a Take with a reminder set to alert. Otherwise it needs
            // notifications turned off in iOS Settings.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-notifications-off"),
               var first = try? store.allTakes().first {
                first.timeReminder = TimeReminder(scheduledDate: Date().addingTimeInterval(24 * 3600),
                                                  notificationIdentifier: first.id.uuidString)
                try? store.upsert(first)
                model.dailiesVM.reload()
                model.notificationStatus = .denied
            }
            // `--uitesting-place-reminder` gives "Buy film for the weekend shoot" a saved place
            // reminder set to alert, so its editor opens on Place with the Notify row showing.
            // Otherwise it needs the simulator's location, or a search, to pin a place.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-place-reminder"),
               var film = (try? store.allTakes())?.first(where: { $0.plainText.hasPrefix("Buy film") }) {
                film.locationReminder = LocationTrigger(latitude: 51.5074, longitude: -0.1278,
                                                        radiusMetres: ReminderScheduler.defaultGeofenceRadius,
                                                        triggerOnArrival: true, locationName: "Studio")
                try? store.upsert(film)
                model.dailiesVM.reload()
            }
            // `--uitesting-converted` seeds a conflict whose other side another device has turned
            // into a Script (Catchlight-Core#29), for the sheet's converted card: otherwise it needs
            // two devices and a Script conversion.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-converted"),
               let first = try? store.allTakes().first {
                model.conflictQueue.enqueue([(local: first, remote: first)])
                model.conflictQueue.markConverted([first.id])
            }
            return model
        }
        #endif
        let onboarded = MasterKeyKeychain.exists()
        // An onboarded user starts LOCKED with a non-writable placeholder —
        // the store is NOT opened eagerly here (that fired the `.userPresence`
        // prompt at launch and, on cancel, silently handed back a writable empty
        // InMemoryTakeStore whose contents were lost). The real store is bound by
        // `AppModel.attemptUnlock()` from the session's keys. Pre-onboarding runs
        // unlocked against an in-memory store (replaced on completion).
        let initialStore: TakeStore = InMemoryTakeStore()
        let lockState: AppModel.LockState = onboarded ? .locked : .unlocked
        let subscriptionDefaults = UserDefaults(suiteName: AppGroup.identifier) ?? .standard
        let subscription = SubscriptionManager(defaults: subscriptionDefaults)
        #if DEBUG
        subscription.applyForceSubscribedSwitch()
        #endif
        let model = AppModel(
            needsOnboarding: !onboarded,
            initialStore: initialStore,
            session: session,
            makeStoreFromKeys: { keys in makeStore(keys: keys) }, // unlock + onboarding open (no prompt)
            unlockKeys: {                                         // the `.userPresence` prompt — runs off-main
                let masterKey = try MasterKeyKeychain.retrieve(reason: String(localized: "Unlock your Takes"))
                return KeyHierarchy(masterKey: masterKey)
            },
            lockState: lockState,
            subscription: subscription,
            spotlight: CoreSpotlightIndexer()
        )
        // Establish phrase presence at launch, so an install holding a master
        // key but no phrase is told — without opening Settings → Privacy phrase, which
        // is the only place that ever checked.
        model.refreshPhrasePresence()
        return model
    }

    #if DEBUG
    /// Per-launch ephemeral defaults so UI-test runs never inherit a real user's
    /// "ever subscribed" flag between machines.
    private static func isolatedTestDefaults() -> UserDefaults {
        let name = "catchlight.uitesting.subscription"
        let d = UserDefaults(suiteName: name) ?? .standard
        d.removePersistentDomain(forName: name)
        return d
    }
    #endif

    /// Build a SyncEngine if the app is unlocked AND a cloud folder is configured.
    /// Returns nil in local-only mode or when locked (used by background sync).
    /// (The Argon2 salt requirement is gone — HKDF derivation uses a fixed
    /// domain salt, so the per-account salt had no function. Previously this
    /// guard could silently disable sync if the legacy defaults key was absent.)
    static func makeSyncEngine() -> SyncEngine? {
        #if DEBUG
        // UI-test runs must never touch a real cloud folder or keychain —
        // the foreground triggers fire on every launch/background transition,
        // so without this guard a dev simulator with live data would sync
        // during XCUITest runs.
        if ProcessInfo.processInfo.arguments.contains("--uitesting") { return nil }
        #endif
        // Sync disabled entirely (owner 2026-06-21) — the absolute kill-switch:
        // never build an engine, so no path (manual button included) can sync.
        if SettingsViewModel.SyncMode.current() == .disabled { return nil }
        guard MasterKeyKeychain.exists() else { return nil }
        guard let cloud = makeCloudFolder() else {
            return nil   // local-only mode
        }
        // Auto-create the user-facing `Import/` drop folder so it's present from the
        // first sync, on existing setups too (owner 2026-06-22). Idempotent; runs
        // before the keys guard since folder creation needs no master key.
        cloud.ensureSubfolder(ImportCoordinator.importFolderName)
        // Sync NEVER authenticates — only the app-entry unlock owns the Face ID prompt.
        // Reuse the keys the unlock cached; if the app isn't unlocked yet
        // (`sessionKeys` nil), SKIP this sync pass rather than retrieving the master key
        // ourselves. That fallback fired a SECOND Face ID sheet ("Sync your Takes") when
        // a launch sync raced ahead of the unlock on a cold start with a cloud folder
        // configured (owner 2026-06-20). A post-unlock trigger (CatchlightApp) re-runs
        // sync once the keys are cached, so nothing is lost. (Background tasks can't show
        // a prompt anyway, so skip-when-locked was always the correct behaviour there.)
        guard let keys = sessionKeys else { return nil }
        let store = try? EncryptedTakeStore(keys: keys)
        guard let store else { return nil }
        return SyncEngine(store: store, cloud: cloud, keys: keys, deviceId: deviceId())
    }

    /// Resolve the configured cloud folder from the security-scoped bookmark set
    /// via "Choose folder from Files". (The paste-a-URL fallback was removed
    /// 2026-06-22 — a typed path can never gain iOS write access, so it only ever
    /// ran local-only while appearing configured.)
    private static func makeCloudFolder() -> FileCloudFolder? {
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        guard let bookmark = defaults?.data(forKey: bookmarkDefaultsKey),
              let cloud = try? FileCloudFolder(bookmark: bookmark) else {
            return nil
        }
        // The OS flagged the bookmark stale: re-mint and re-persist so access
        // doesn't silently degrade later.
        if cloud.bookmarkWasStale,
           let fresh = try? FileCloudFolder.makeBookmark(for: cloud.folderURL) {
            defaults?.set(fresh, forKey: bookmarkDefaultsKey)
            // A silent self-heal until now. It is not a folder CHANGE and must not be
            // read as one, but it is the moment access would otherwise have degraded,
            // so a run that later goes wrong can be lined up against it.
            DiagnosticsLog.shared.record(.cloudBookmarkReminted)
        }
        return cloud
    }
}
