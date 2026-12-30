//
//  AppModel.swift
//  Catchlight (iOS app target) — Phase 6 UI
//
//  The application-scope model: holds the shared UIState and the feature view
//  models, and decides onboarding vs. main app. Built once by Wiring at launch and
//  injected into the environment. @Observable (iOS 17+).
//
//  It does NOT construct the production store (EncryptedTakeStore) itself. That
//  needs keys derived from the master key, which only exists after onboarding.
//  Wiring passes in an InMemoryTakeStore to start with, plus a closure that opens
//  the real store from the keys, so AppModel is trivially previewable.
//

import SwiftUI
import Observation
import UserNotifications
import CatchlightCore

@Observable
@MainActor
final class AppModel {

    let ui = UIState()
    /// Sync conflicts waiting for the user's choice, surfaced by BackgroundSync (Task 6.15).
    /// Drives the amber banner on the timeline and the resolution sheet. A waiting Take is
    /// held: every edit to it is refused (`ensureEditable`, `ConflictHoldingStore`) and sync
    /// leaves it alone until the user chooses (owner 2026-10-07). Kept on disk, sealed, and
    /// loaded at unlock, so the hold survives a relaunch.
    let conflictQueue = ConflictQueue()

    /// Subscription manager (Tasks 6.20 / 6.21). Owns StoreKit access and
    /// exposes the current `SubscriptionStatus` to the UI. Constructed by
    /// Wiring so previews can inject a stand-in that reports any state.
    let subscription: SubscriptionManager

    /// Convenience: the current entitlement state. Mirrors `subscription.status`
    /// so views can read a single ergonomic property.
    var subscriptionStatus: SubscriptionStatus { subscription.status }

    /// User-readable summary of the most recent sync failure (Task 3.9). Drives
    /// the non-blocking ruby error strip in `DailiesView`. nil = no current error.
    /// Set by BackgroundSync via `reportSyncError(_:)`; cleared by the strip's
    /// Dismiss button or its 8-second auto-dismiss timer. Each non-nil value is recorded to
    /// the content-free diagnostics log for Notice History + export.
    private(set) var lastSyncError: String?

    /// Show a sync notice in the strip and record it, with its reference code, to the log.
    private func reportSyncNotice(_ notice: Notice) {
        lastSyncError = notice.message
        DiagnosticsLog.shared.record(notice)
    }

    /// Captures queued for a previous account (R7): they are sealed to a key this account
    /// doesn't hold, so their text is gone. Said on the strip rather than dropped silently.
    func reportUnopenableCaptures(_ count: Int) {
        reportSyncNotice(.capturesUnopenable(count))
    }

    /// The open store's keys, for the capture drain to open the sealed queue with. Present for as
    /// long as the app is unlocked, including after a trip to the background (`Wiring`).
    var sessionKeys: KeyHierarchy? { Wiring.currentSessionKeys() }

    /// Number of Takes the last sync pass refused to decrypt because their
    /// per-blob HMAC didn't verify (Task 3.9). UUIDs are deliberately NOT exposed
    /// to the UI — privacy. Drives a second non-blocking strip when > 0; tapping
    /// Dismiss in the view resets to zero. A new non-zero count is recorded to the
    /// diagnostics log (count only — no UUIDs).
    var quarantinedCount: Int = 0 {
        didSet {
            if quarantinedCount > 0, quarantinedCount != oldValue {
                // Shown in Notice History, so recorded in the device language like the
                // on-screen notice; the count is a plural variation in the catalog.
                DiagnosticsLog.shared.record(.takesQuarantined(quarantinedCount))
            }
        }
    }

    /// Fire a manual "Sync Now" pass (owner 2026-06-21). Wired by `CatchlightApp`
    /// to the shared `BackgroundSyncCoordinator` so a tap reuses the same
    /// conflict / remote-change callbacks as an automatic pass. nil until wired
    /// (previews / tests) — the Cloud Storage button is a no-op in that case.
    var performManualSync: (() -> Void)?

    /// Debounced push after a local Take edit (owner 2026-07-02). Wired by `CatchlightApp`
    /// to the coordinator's `syncAfterSave`; nil in previews/tests (no-op).
    var syncAfterSave: (() -> Void)?

    /// Set true when a cross-device RESTORE completes with no cloud folder yet
    /// configured (chunk 3c). A restore lands on an empty timeline — the real
    /// Takes live in the cloud folder — so the empty state shows a guidance card that
    /// walks the user to connect that folder rather than the generic "first Take is
    /// waiting" line. Cleared once a folder is connected or the user dismisses.
    /// In-memory only: the phrase is already stored, so Settings → Cloud Storage
    /// remains a reliable fallback if the app is quit before connecting.
    var restoreAwaitingFolder: Bool = false

    private(set) var needsOnboarding: Bool

    /// This install holds a master key but NO privacy phrase. The app works —
    /// the master key still decrypts everything — but the Takes cannot be recovered
    /// anywhere else, and until now nothing said so.
    /// `MnemonicKeychain.exists()` was consulted in exactly one place, Settings →
    /// Privacy phrase, so only a user who happened to open that screen ever learned.
    /// The two secrets are separate keychain items and can diverge after a correct
    /// write, so the safe write order (phrase first) does not make this check redundant.
    private(set) var phraseMissing: Bool = false {
        // The banner shows on the main screen, so it goes in Notice History once per onset.
        didSet { NoticeOnset.update(.privacyPhraseMissing, active: phraseMissing) }
    }

    /// Set once "Start over" has wiped the device (owner 2026-09-04). The app is then
    /// holding no master key and no store, so it must not render its normal UI: every branch
    /// below would be reading things that no longer exist. `RootView` shows a terminal screen
    /// instead and the user relaunches.
    ///
    /// The alternative — resetting in process and routing live back to onboarding — needs
    /// `Wiring`'s once-at-launch `onboarded` decision to become re-evaluable at runtime. The
    /// owner chose the relaunch prompt over that surgery for a path taken at most once.
    /// Deliberately NOT persisted: a relaunch must clear it.
    private(set) var awaitingRelaunchAfterReset: Bool = false

    /// iOS's notification permission for Catchlight, read at each activation. With `.denied`
    /// and a reminder set to alert, the timeline says reminders are silenced: turning
    /// notifications off in iOS Settings otherwise stops every reminder without a word.
    ///
    var notificationStatus: UNAuthorizationStatus = .notDetermined

    /// Put the strip in Notice History once per onset. Called at activation (after the status
    /// is read), at unlock and when the first reminder set to alert appears, because each can
    /// be the moment the strip first shows. Nothing is judged while locked: the placeholder
    /// store holds no Takes. The onset ends only when notifications are allowed again, never
    /// because the timeline is empty, so a relock and unlock don't record it a second time.
    func refreshRemindersSilencedOnset(defaults: UserDefaults = .standard,
                                       log: DiagnosticsLog = .shared) {
        guard lockState == .unlocked, !needsOnboarding else { return }
        if notificationStatus != .denied {
            NoticeOnset.update(.remindersSilenced, active: false, defaults: defaults, log: log)
        } else if dailiesVM.anyAlertingReminder {
            NoticeOnset.update(.remindersSilenced, active: true, defaults: defaults, log: log)
        }
    }

    /// Wipe this device and enter the terminal state. Irreversible.
    @MainActor
    func startOver() {
        // Before the library goes: a sync pass still running must not deliver conflicts that
        // would recreate `Database/Conflicts` with files sealed under the erased keys.
        conflictQueue.detach()
        AccountReset.wipe()
        awaitingRelaunchAfterReset = true
    }

    /// Re-read the phrase/key pair. Cheap, and it never prompts for Face ID: `exists()` asks
    /// `SecItemCopyMatching` for ATTRIBUTES only, never the data, so nothing has to be
    /// decrypted. (It used to pass `kSecUseAuthenticationUISkip` for this, which #222 removed:
    /// on device that flag made an access-control-protected item report errSecItemNotFound,
    /// so a healthy account read as having no key at all.)
    func refreshPhrasePresence() {
        phraseMissing = MasterKeyKeychain.exists() && !MnemonicKeychain.exists()
    }
    private(set) var onboardingVM: OnboardingViewModel?

    /// App-entry lock state for an ONBOARDED user (the lock screen). The
    /// encrypted store is no longer opened eagerly at launch — an onboarded user
    /// starts `.locked`, `RootView` shows the branded `LockView`, and the store is
    /// bound only after `attemptUnlock()` succeeds (one iOS `.userPresence` prompt,
    /// never a writable empty fallback). Pre-onboarding and `--uitesting` start
    /// `.unlocked`. `.failed` carries the message the lock screen shows on
    /// cancel/auth-failure or an unopenable library.
    enum LockState: Equatable { case unlocked, locked, unlocking, failed(String) }
    private(set) var lockState: LockState

    /// A capture (widget / intent / Control) that arrived while the app was LOCKED,
    /// held as an in-memory draft so the user can type IMMEDIATELY — the master key
    /// (Face ID) is deferred to save ("one glance → type", owner 2026-06-23). While
    /// this is non-nil and the app is locked, `RootView` shows `LockedCaptureView`
    /// (the blank editor only — no timeline, no decrypted content) instead of
    /// `LockView`. Nil = the normal lock screen. The single Face ID fires in
    /// `saveLockedCapture`, the first moment the encrypted store is actually needed.
    ///
    /// DELIBERATELY IN-MEMORY ONLY (owner 2026-07-16). It survives suspend/resume, but an
    /// abandoned draft dies with the process — a crash, a force-quit, or (the realistic one) iOS
    /// reclaiming the suspended app after someone jots on the lock screen and walks away. That is
    /// ACCEPTED, not an oversight: persisting it can't be done cleanly, because this whole feature
    /// exists so you can jot WITHOUT unlocking, so while the draft is live the keys aren't in hand.
    /// Plaintext at rest breaks the privacy claim; encrypting needs Face ID and defeats the point;
    /// the Keychain would work but puts note content outside the app's own encryption and would
    /// need a privacy-policy line.
    var lockedCapture: Take?

    /// Set when onboarding completes but the store hasn't opened yet (the user
    /// cancelled the post-onboarding prompt). The first successful `attemptUnlock`
    /// seeds the starter Takes, so seeding survives a cancel-then-retry without the
    /// eager open path having to run.
    private var seedOnNextUnlock = false
    /// One-shot: the 2026-07-24 body-level lock migration wiped the OS index at
    /// init (locked, placeholder store); rebuild the type-label items on the
    /// first real unlock.
    private var reindexAfterUnlock = false

    // Feature view model. Available once a store is bound (after onboarding).
    // (Dock redesign 2026-06-10: the timeline is the ONE surface; the former
    // Search/Sequence view models are gone — the dock's live filter narrows
    // the Dailies snapshot directly via SequenceFilter.)
    private(set) var dailiesVM: DailiesViewModel

    /// The live crypto session. Held as a plain reference for IMPERATIVE use
    /// (`adopt(_:)` / `currentKeys()` / `lock()`); it is observed for `isObscured`
    /// in `CatchlightApp` via `@StateObject`, not here.
    private let session: SessionController

    /// Builds the encrypted store from an already-unlocked key hierarchy WITHOUT a
    /// Keychain prompt (`Wiring.makeStore(keys:)`). Used by the unlock path AND the
    /// onboarding-completion path (which opens from the just-derived key).
    private let makeStoreFromKeys: (KeyHierarchy) -> TakeStore?

    /// Retrieves the master key from the Keychain (presenting the Face ID/passcode
    /// sheet) and returns the unlocked key hierarchy, or throws on cancel/failure.
    /// `@Sendable` because `attemptUnlock` runs it OFF the main actor so the lock
    /// screen never freezes; injected so the state machine is unit-testable without
    /// the real Keychain.
    private let unlockKeys: @Sendable () throws -> KeyHierarchy

    /// Task 6.19 — Spotlight indexer. Held here so the same instance is shared
    /// across the lifetime of the app: DailiesViewModel uses it on save/delete,
    /// SubscriptionManager uses it to deindex everything on lapse.
    let spotlight: SpotlightIndexing

    /// Where the conflict queue is kept on disk. Injected so tests never touch the library's.
    private let conflictDirectory: URL

    // `subscription` has no default value: SubscriptionManager.init is
    // @MainActor-isolated and a default argument evaluates in a nonisolated
    // context (compile error under the current toolchain). Callers construct it
    // explicitly (Wiring does; previews use `AppModel.preview`).
    init(needsOnboarding: Bool,
         initialStore: TakeStore,
         session: SessionController,
         makeStoreFromKeys: @escaping (KeyHierarchy) -> TakeStore?,
         unlockKeys: @escaping @Sendable () throws -> KeyHierarchy,
         lockState: LockState = .unlocked,
         subscription: SubscriptionManager,
         spotlight: SpotlightIndexing = NoopSpotlightIndexer(),
         conflictDirectory: URL = ConflictQueue.defaultDirectory) {
        self.needsOnboarding = needsOnboarding
        self.conflictDirectory = conflictDirectory
        self.session = session
        self.makeStoreFromKeys = makeStoreFromKeys
        self.unlockKeys = unlockKeys
        self.lockState = lockState
        self.subscription = subscription
        self.spotlight = spotlight
        // Apply the persisted Spotlight/Siri exposure so per-save indexing
        // honours it from launch. Default `.none` — index nothing until opted in.
        spotlight.exposure = SpotlightExposure.current()
        // One-time migration for the 2026-07-24 body-level lock: a user who had
        // opted into a body-indexing level still has decrypted Take text sitting
        // in the OS index. Rewrite their stored choice to the clamped `.type`,
        // wipe the index NOW (a CoreSpotlight delete needs no store, so it runs
        // even while locked), and rebuild the type-label items after the first
        // unlock — per-save alone would leave un-edited Takes missing from
        // search indefinitely.
        if let raw = UserDefaults.standard.string(forKey: SpotlightExposure.defaultsKey),
           let stored = SpotlightExposure(rawValue: raw), !stored.isSelectable {
            UserDefaults.standard.set(SpotlightExposure.type.rawValue,
                                      forKey: SpotlightExposure.defaultsKey)
            spotlight.deindexAll()
            reindexAfterUnlock = true
        }
        self.dailiesVM = DailiesViewModel(
            store: ConflictHoldingStore(base: initialStore, held: conflictQueue.held),
            spotlight: spotlight)
        // Hand the indexer to the subscription manager so the lapse transition
        // triggers a deindex-all without AppModel needing to observe status.
        subscription.attachSpotlightIndexer(spotlight)
        // Bulk re-index on RECOVERY from a lapse (2026-07-01): the lapse wipes the
        // Spotlight index, and per-save re-indexing alone left every un-resaved Take
        // invisible to system search after a transient false lapse. Re-index at the
        // current exposure (a no-op while locked or at `.none`).
        subscription.onRecoveredFromLapse = { [weak self] in
            guard let self else { return }
            // A purchase that waited for approval (Ask to Buy, a bank check) arrives here:
            // close the paywall. If the app has locked meanwhile, this stops it coming
            // back at the unlock.
            ui.isPaywallPresented = false
            self.subscription.clearLastError()
            // Save a held draft now: a paywall still waiting behind another cover never
            // appeared, so no `onDismiss` will. Unlocked only: while locked there is nowhere
            // to save it, and the unlock does.
            // `self.`: the initializer's `lockState` parameter is the launch value.
            if self.lockState == .unlocked { resolvePendingEntitledSave() }
            reindexAllTakes()
        }

        // Quitting wipes the edits held across the lock and drops the drafts held for the paywall
        // or the editor: all are kept in memory only.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.wipeHeldEdits()
                self?.pendingEntitledSaves = []
                self?.waitingForEditor = []
            }
        }

        if needsOnboarding {
            self.onboardingVM = nil
            self.onboardingVM = OnboardingViewModel { [weak self] masterKeyData, isRestore in
                self?.completeOnboarding(with: masterKeyData, isRestore: isRestore)
            }
        }
    }

    /// Re-index every stored Take at the current Spotlight exposure. No-op while
    /// locked (the placeholder store is empty) or at `.none` (`index(_:)` skips).
    /// Shared by lapse-recovery and the Settings exposure change.
    private func reindexAllTakes() {
        guard lockState == .unlocked, let takes = try? dailiesVM.store.allTakes() else {
            DiagnosticsLog.shared.record(.spotlightReindexSkipped)
            return
        }
        // Content-free: count + exposure level only, never any Take text or id.
        DiagnosticsLog.shared.record(.spotlightReindexed(count: takes.count,
                                                         exposure: spotlight.exposure.rawValue,
                                                         status: "\(subscription.status)"))
        takes.forEach { spotlight.index($0) }
    }

    /// Apply a new Spotlight/Siri exposure level (Settings › Security): set it
    /// on the indexer, clear items indexed at the OLD level, then re-index at the new
    /// level — unless `.none`, locked, or lapsed (a lapsed user's Takes stay hidden
    /// from system search, matching the lapse deindex).
    func applySpotlightExposure(_ exposure: SpotlightExposure) {
        spotlight.exposure = exposure
        spotlight.deindexAll()
        guard exposure != .none, subscription.status != .lapsed else { return }
        reindexAllTakes()
    }


    /// Called by OnboardingViewModel after the master key is stored. Rebinds the
    /// feature view model to the now-openable production store and (for a fresh
    /// generate) seeds the first Takes, then flips to the main app.
    ///
    /// `isRestore` — a cross-device restore MUST NOT seed. The restored user's real
    /// Takes arrive from the cloud folder on the first sync; seeding five example
    /// Takes locally would (a) show examples the user never wanted and (b) push those
    /// examples UP into their real data the moment the folder is connected. So a
    /// restore lands on an empty timeline that fills in once the folder is connected
    /// (chunk 3). Applies to BOTH the immediate open and the seed-on-next-unlock
    /// fallback below.
    private func completeOnboarding(with masterKeyData: Data, isRestore: Bool) {
        onboardingVM = nil
        needsOnboarding = false
        // Both secrets have just been written (phrase first) — re-check rather
        // than assume, so a partial write surfaces immediately instead of next launch.
        refreshPhrasePresence()
        // Open the store directly from the key we JUST derived — no Keychain read,
        // so NO Face ID/passcode prompt right after setup (the user lands straight in
        // the seeded timeline). The `.userPresence` prompt first appears on the next
        // cold launch via LockView. `KeyHierarchy(masterKeyBytes:)` is identical to
        // the cold-launch Keychain-read hierarchy for the same bytes, so the seeded
        // Takes decrypt then.
        let keys = KeyHierarchy(masterKeyBytes: masterKeyData)
        session.adopt(keys)
        if let store = makeStoreFromKeys(keys) {
            if !isRestore { seedIfEmpty(store) }
            rebind(to: store, keys: keys)
            lockState = .unlocked
            // A restore lands empty and needs the cloud folder connected to pull the
            // user's Takes — surface the guidance card unless a folder is already set.
            if isRestore { restoreAwaitingFolder = !cloudFolderConfigured }
        } else {
            // The store genuinely couldn't open (corrupt / I/O) — fall back to the
            // lock screen so a relaunch/retry can recover; seed on that first unlock
            // (never for a restore).
            seedOnNextUnlock = !isRestore
            lockState = .locked
        }
    }

    /// Whether a cloud-folder bookmark is already persisted (App Group defaults).
    private var cloudFolderConfigured: Bool {
        UserDefaults(suiteName: AppGroup.identifier)?
            .data(forKey: Wiring.bookmarkDefaultsKey) != nil
    }

    /// Persist a picked cloud folder and immediately sync — the single connect path
    /// shared by Settings → Cloud Storage and the post-restore guidance card. Saving
    /// the bookmark alone isn't enough: the sync coordinator otherwise only fires on
    /// app-active / background / the Sync Now button, so a freshly-connected folder
    /// would sit idle. Firing here is also what PULLS a restored user's Takes down
    /// (`pullInbound`'s manifest-HMAC check is the right-phrase-for-this-folder gate).
    /// Returns a user-readable error string on failure, nil on success.
    @discardableResult
    func connectCloudFolder(_ url: URL) -> String? {
        do {
            let bookmark = try FileCloudFolder.makeBookmark(for: url)
            UserDefaults(suiteName: AppGroup.identifier)?
                .set(bookmark, forKey: Wiring.bookmarkDefaultsKey)
            restoreAwaitingFolder = false   // guidance served its purpose
            // The folder itself is never named: a path identifies the provider and can
            // carry an account handle. The BOUNDARY is the whole point — a diagnostics
            // log spanning several providers is otherwise unsegmentable from its own
            // contents, and the tester writes the provider against this timestamp.
            DiagnosticsLog.shared.record(.cloudFolderConnected)
            performManualSync?()
            return nil
        } catch {
            return String(localized: "Couldn't save that folder: \(error.localizedDescription)")
        }
    }

    // MARK: - Second device (Settings re-key)

    /// The two Keychain writes the Second-device re-key makes, and the master key it can put
    /// back if the second write fails. Injected so a test can fail either write without the
    /// real Keychain or a Face ID prompt.
    struct AccountSecrets {
        /// The master key this device is unlocked with, from the session cache. Reading it
        /// needs no Keychain access, so no prompt.
        var currentMasterKey: () -> Data?
        var storePhrase: ([String]) throws -> Void
        var storeMasterKey: (Data) throws -> Void

        static let keychain = AccountSecrets(
            currentMasterKey: { Wiring.currentSessionKeys()?.masterKey.withUnsafeBytes { Data($0) } },
            storePhrase: { try MnemonicKeychain.store($0) },
            storeMasterKey: { try MasterKeyKeychain.store($0) })
    }

    var accountSecrets = AccountSecrets.keychain


    /// Re-key THIS device to the account behind `words`, in process. Destructive by
    /// necessity: to be in Settings the device is already onboarded, so its local
    /// Takes are sealed under the CURRENT master key. Installing a new key would leave
    /// those rows undecryptable — and the store's read path THROWS on an undecryptable
    /// row rather than hiding it, which breaks the whole timeline. So we wipe the local
    /// store before re-binding under the new key (the user has already confirmed the
    /// warning). The restored account's real Takes then arrive from its cloud folder,
    /// via the same post-restore guidance a fresh-install restore uses.
    ///
    /// Returns a user-readable error string on failure (nil on success):
    ///   • a bad phrase → inline message, NOTHING destroyed (validation is first);
    ///   • a Keychain fault → message, and this device keeps its own key and phrase
    ///     (the new key is written first and put back if the phrase write fails);
    ///   • a store-open fault → message, and the app is left locked so a relaunch
    ///     retries the unlock (the new key and phrase are both stored by then).
    @discardableResult
    func replaceAccountForSecondDevice(_ words: [String]) -> String? {
        let cleaned = words
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        // 1. Validate + derive FIRST — a bad phrase must destroy nothing.
        let bip39: BIP39
        do { bip39 = BIP39(wordlist: try EnglishWordlist.load()) }
        catch { return String(localized: "Couldn't check your phrase on this device.") }
        let masterKeyData: Data
        do { masterKeyData = try PhraseRecovery.recoverMasterKey(from: cleaned, bip39: bip39) }
        catch { return String(localized: "That doesn't look right. Check the words and try again.") }

        // 2. Install the new secrets (overwrites the current account's key + mnemonic).
        //    KEY FIRST, then the phrase, and if the phrase write fails the old key goes back
        //    (R8, 2026-11-07). Phrase-first left this device on its old key with the NEW
        //    account's phrase when the key write failed: the old phrase was gone, and Settings ›
        //    Privacy phrase then showed words that decrypt none of this device's Takes. The old
        //    key can be put back without a prompt because the session holds it; the old phrase
        //    can't, so it must be the second write. (First-time setup keeps phrase-first, in
        //    `OnboardingViewModel`: there is no old key, and `onboarded` reads the key alone.)
        //    Without the old key in hand nothing is written, so a failure can always roll back.
        guard let previousKey = accountSecrets.currentMasterKey() else {
            return String(localized: "Couldn't secure your account on this device.")
        }
        do {
            try accountSecrets.storeMasterKey(masterKeyData)
        } catch {
            return String(localized: "Couldn't secure your account on this device.")
        }
        do {
            try accountSecrets.storePhrase(cleaned)
        } catch {
            // If this write fails too, the Keychain holds the NEW key beside this device's old
            // phrase, and the library is still sealed under the old key: after a relaunch the
            // stored key opens none of it. This session still holds the old key, though, so the
            // app keeps working and trying again (the user's natural move on this error) writes
            // the new key and phrase and completes the switch. Only quitting before that leaves
            // the Takes unreadable. Three Keychain failures around one success is the case left.
            try? accountSecrets.storeMasterKey(previousKey)
            return String(localized: "Couldn't secure your account on this device.")
        }

        // 3. Drop the old encrypted store (release its SQLite handle), purge the old
        //    account's Takes from the system Spotlight index, and delete the local DB
        //    files so the store re-opens EMPTY under the new key.
        dailiesVM = DailiesViewModel(store: InMemoryTakeStore(), spotlight: spotlight)
        spotlight.deindexAll()
        conflictQueue.detach()            // the old account's conflicts; their files go with the library
        LocalStoreReset.wipeDatabaseFiles()

        // 4. Re-bind under the new keys — mirrors completeOnboarding's open path
        //    (makeStoreFromKeys primes Wiring.sessionKeys, so no Face ID prompt).
        let keys = KeyHierarchy(masterKeyBytes: masterKeyData)
        session.adopt(keys)
        guard let store = makeStoreFromKeys(keys) else {
            lockState = .locked   // relaunch will retry the unlock with the stored key
            return String(localized: "Couldn't open your library on this device. Please restart Catchlight.")
        }
        rebind(to: store, keys: keys)   // fresh empty store under the new account; its conflicts
                                        // went with the old library, so the queue loads empty
        lockState = .unlocked

        // 5. The new account needs its OWN cloud folder — the previous bookmark (if any)
        //    belonged to the old account. Clear it and show the connect-folder guidance,
        //    the same path a fresh-install restore lands on.
        Wiring.clearCloudFolderBookmark()
        restoreAwaitingFolder = true
        return nil
    }

    private func seedIfEmpty(_ store: TakeStore) {
        if (try? store.allTakes())?.isEmpty ?? true {
            for take in SeedTakes.make() { try? store.upsert(take) }
        }
    }

    /// - Parameter keys: the unlocked keys the store opened with, which also open the
    ///   conflict queue kept on disk. nil for the locked placeholder: the queue is forgotten
    ///   from memory until the next unlock.
    /// The keys the open store was bound with, kept until the relock rebinds. Not
    /// `session.currentKeys()`, which drops them on every trip to the background while the app
    /// stays unlocked: a refused edit is sealed with these at the lock (Greptile on #475).
    private var boundKeys: KeyHierarchy?

    private func rebind(to store: TakeStore, keys: KeyHierarchy?) {
        boundKeys = keys
        if let keys { conflictQueue.attach(keys: keys, directory: conflictDirectory) } else { conflictQueue.detach() }
        // Carry the same Spotlight indexer through the store swap that follows
        // onboarding completion — without this, post-onboarding Takes wouldn't
        // be indexed until the next app launch. Every edit goes through the hold.
        dailiesVM = DailiesViewModel(store: ConflictHoldingStore(base: store, held: conflictQueue.held),
                                     spotlight: spotlight)
        // Push local edits shortly after they're saved (owner 2026-07-02). Set on the
        // REBOUND (real, unlocked) store only — the locked placeholder never takes user
        // edits. `syncAfterSave` is debounced + SyncMode-gated by the coordinator.
        dailiesVM.onLocalChange = { [weak self] in self?.syncAfterSave?() }
        // Conflicts kept on disk that these keys can't open: their Takes stay read-only, and
        // the user is told once per unlock.
        if !conflictQueue.unreadable.isEmpty {
            dailiesVM.reportStorageError(.conflictsUnreadable(conflictQueue.unreadable.count))
        }
    }

    // MARK: - Typing the store refused

    /// Refused drafts waiting for the timeline's editor, which holds one at a time. Sealed at
    /// the lock with the rest (`sealUnsavedTyping`).
    private var waitingForEditor: [Take] = []

    /// Put a draft whose save was refused back on screen, in the timeline's editor
    /// (`ui.pendingInlineNewTake`, which opens new and existing Takes alike): out of search and
    /// filters, and out of the Storyboard the edit may have come from, so the editor is in view.
    /// If the editor is taken, the draft waits its turn.
    private func handBack(_ take: Take) {
        ui.exitToResting()
        ui.isStoryboardPresented = false
        waitingForEditor.append(take)
        offerNextToEditor()
    }

    private func offerNextToEditor() {
        guard ui.pendingInlineNewTake == nil, !ui.isEditingInPlace else { return }
        ui.pendingInlineNewTake = nextForEditor()
    }

    /// A Take that reached the timeline while its editor was open: next in turn. It replaces
    /// any blank one already waiting, so repeated New Takes don't queue up empty editors.
    func openAfterCurrentEdit(_ take: Take) {
        waitingForEditor.removeAll(where: \.isBlank)
        waitingForEditor.insert(take, at: 0)
    }

    /// The next draft for the timeline to open as its editor closes. None while locking (it
    /// would go with the timeline) or under the paywall (its closing offers the next).
    func nextForEditor() -> Take? {
        guard !relocking, !ui.isPaywallPresented, !waitingForEditor.isEmpty else { return nil }
        return waitingForEditor.removeFirst()
    }

    // MARK: - Typing held across the lock

    /// True while `relock()` commits the open edit: a refused save then is held for the unlock.
    private var relocking = false
    /// The edits held across the lock, sealed. The lock screen says one waits.
    private var heldEdits: [HeldEdit] = []
    /// The first of them; nil when none waits.
    var heldEdit: HeldEdit? { heldEdits.first }
    var hasHeldEdit: Bool { !heldEdits.isEmpty }
    /// Typing held across the lock that couldn't be sealed or opened: the unlock says a save failed.
    private var heldEditLost = false

    /// Seal typing to hold across the lock. If it can't be sealed it can't be kept: the unlock
    /// says a save failed rather than let it vanish without a word (review on #475).
    private func sealed(_ take: Take) -> HeldEdit? {
        do {
            guard let keys = boundKeys else { throw KeychainError.notFound }
            return try HeldEdit(sealing: take, keys: keys)
        } catch {
            heldEditLost = true
            let ns = error as NSError
            DiagnosticsLog.shared.record(.heldTypingNotSealed(domain: ns.domain, code: ns.code))
            return nil
        }
    }

    /// Open typing held across the lock. The keys that sealed it should open it; if not, the
    /// unlock says a save failed (review on #475).
    private func opened(_ held: HeldEdit, keys: KeyHierarchy) -> Take? {
        do {
            return try held.open(keys: keys)
        } catch {
            heldEditLost = true
            let ns = error as NSError
            DiagnosticsLog.shared.record(.heldTypingNotOpened(domain: ns.domain, code: ns.code))
            return nil
        }
    }

    /// At the lock: refused drafts no editor has opened yet are sealed, like the one in the editor.
    private func sealUnsavedTyping() {
        if let take = ui.pendingInlineNewTake, !take.isBlank {
            waitingForEditor.insert(take, at: 0)
            ui.pendingInlineNewTake = nil
        }
        heldEdits += waitingForEditor.filter { !$0.isBlank }.compactMap(sealed)
        waitingForEditor = []
    }

    /// After an unlock: each held edit is saved again quietly, and only if that save fails too
    /// does it go back to the editor with the save notice (owner 2026-11-20: "Save quietly if it
    /// works"). Either way it is wiped.
    private func giveBackHeldEdits(keys: KeyHierarchy) {
        dailiesVM.keepingNotices {
            while let held = heldEdits.first {
                let take = opened(held, keys: keys)
                heldEdits[0].wipe()
                heldEdits.removeFirst()
                guard let take else { continue }
                if commitEditedTake(take) == .failed { handBack(take) }
            }
        }
        if heldEditLost {
            heldEditLost = false
            dailiesVM.reportStorageError(.saveFailed)
        }
    }

    /// Zeroes and drops the held edits. Quitting calls this too: they are kept in memory only.
    func wipeHeldEdits() {
        for i in heldEdits.indices { heldEdits[i].wipe() }
        heldEdits = []
    }

    // MARK: - App-entry lock screen

    /// Drive the unlock for an onboarded user: present the iOS `.userPresence`
    /// prompt (run OFF the main actor so the lock screen never freezes), then bind
    /// the encrypted store from the unlocked keys. Distinguishes auth-cancel from an
    /// unopenable library; NEVER falls back to a writable empty store. Called by
    /// `LockView` (`await`).
    func attemptUnlock() async {
        guard lockState != .unlocking else { return }
        lockState = .unlocking
        let keys: KeyHierarchy
        do {
            // The Keychain retrieve BLOCKS until the user answers the Face ID/passcode
            // sheet — run it off the main actor so the UI stays responsive.
            let retrieve = unlockKeys
            keys = try await Task.detached(priority: .userInitiated) { try retrieve() }.value
        } catch {
            lockState = .failed(String(localized: "Couldn't unlock. Authenticate to open your Takes."))
            return
        }
        session.adopt(keys)
        guard let store = makeStoreFromKeys(keys) else {
            // Auth succeeded but the store couldn't open (corrupt / I/O).
            // Distinct from cancel — retrying auth won't help. Surface via the
            // existing strip too, but stay locked (no writable fallback).
            reportSyncNotice(.libraryNotSaving)
            lockState = .failed(String(localized: "Your encrypted library couldn't be opened. Please restart Catchlight."))
            return
        }
        if seedOnNextUnlock {
            // First unlock after onboarding (the post-onboarding prompt was
            // cancelled and retried here) — seed the starter Takes.
            seedIfEmpty(store)
            seedOnNextUnlock = false
        }
        rebind(to: store, keys: keys)   // bind the REAL store (and load the waiting conflicts) before the UI un-gates
        openPaywallDrafts(keys: keys)   // before the UI un-gates: a paywall closing then resolves it
        session.clearObscured()  // drop the privacy curtain so it can't flash post-Face ID
        lockState = .unlocked
        // A paywall that closed while locked left its drafts held: there was nowhere to save
        // them until now. Saved if the user subscribed, dropped if not, as at any other close.
        // One still waiting for an answer keeps them. Before the held edits, whose saves can
        // bring the paywall up again.
        if !ui.isPaywallPresented { resolvePendingEntitledSave() }
        giveBackHeldEdits(keys: keys)
        if reindexAfterUnlock {
            // The body-level lock's index scrub ran at init (locked, empty store);
            // now the real store is bound, rebuild the type-label items once.
            reindexAfterUnlock = false
            reindexAllTakes()
        }
    }

    // MARK: - Zero-Face-ID capture (owner 2026-06-23, "one glance → type")

    /// Commit a Take captured while LOCKED. This is where the ONE Face ID fires —
    /// the first moment the encrypted store is actually needed. Flow:
    ///   • a blank draft is discarded WITHOUT prompting (no key needed to throw away
    ///     nothing) — so a tap-and-back-out never shows Face ID;
    ///   • otherwise unlock (Face ID), which binds the real store, then persist;
    ///   • a cancelled/failed unlock leaves `lockedCapture` set so the editor stays
    ///     up with the typed text intact for a retry (owner: "keep it, let me retry");
    ///   • a lapsed user hits the paywall instead of saving (consistent with the dock).
    func saveLockedCapture() async {
        // Read the live draft from the observed property the editor mutates directly —
        // no view-local @State copy that could lag behind the typed text.
        guard let draft = lockedCapture else { return }
        // The locked-capture path is where a crash is INVISIBLE — it looks exactly like
        // "returned to the lock screen" (5 silent crashes on 2026-07-16). If the run dies here,
        // these breadcrumbs are the only evidence of how far it got, and of typed text lost.
        DiagnosticsLog.shared.record(.lockedCaptureCommitRequested)
        guard !draft.isBlank else {
            DiagnosticsLog.shared.record(.lockedCaptureBlankDiscarded)
            lockedCapture = nil
            return
        }

        await attemptUnlock()
        // Cancelled / failed: stay in the capture editor (text preserved) for a retry.
        guard lockState == .unlocked else { return }
        guard ensureEntitled() else {
            // Paywall interrupted the save (owner 2026-07-01): HOLD the typed
            // draft for the paywall's outcome — saved if they subscribe, dropped
            // if the paywall closes unsubscribed — instead of destroying it here.
            holdDraftForPaywall(draft)
            lockedCapture = nil
            return
        }

        // The real store is bound by attemptUnlock's rebind. The capture editor shows only while
        // locked, so typing it refuses moves to the timeline's editor for a retry, with the save
        // notice up. From there the next lock seals it like any other unsaved edit.
        lockedCapture = nil
        if !dailiesVM.save(draft) { handBack(draft) }
    }

    /// Abandon a locked capture without saving — back to the normal lock screen.
    func discardLockedCapture() {
        DiagnosticsLog.shared.record(.lockedCaptureDiscarded)
        lockedCapture = nil
    }

    /// When the app last entered the background, for the time-away re-lock. iOS
    /// can't reliably tell a SUSPENDED app that the device locked, so we re-lock on
    /// return if we were away longer than `relockGrace` (the reliable proxy for
    /// "you stepped away / the phone auto-locked"). Quick app-switches stay unlocked.
    private var backgroundedAt: Date?

    /// Record the moment we leave the foreground (scene `.background`).
    func noteEnteredBackground() { backgroundedAt = Date() }

    /// On returning to the foreground, re-lock if we were away longer than the grace
    /// window. Always clears the timestamp. No-op on a cold launch (no timestamp) or
    /// if already locked (e.g. the device-lock notification beat us to it).
    func relockIfAwayTooLong() {
        let since = backgroundedAt
        backgroundedAt = nil
        guard lockState == .unlocked, let since else { return }
        // The grace window is the user's "Lock after" setting (read fresh each time).
        if Date().timeIntervalSince(since) >= SettingsViewModel.LockAfter.current().seconds {
            relock()
        }
    }

    /// Re-lock when the device itself locks (`protectedDataWillBecomeUnavailable`).
    /// Tears down the live keys + the encrypted store and returns to `.locked` so
    /// the next foreground shows `LockView` again — re-lock thus follows the
    /// device's own lock (the user's iOS Auto-Lock), not an app-defined timer.
    /// No-op while onboarding (no key yet) or already locked.
    func relock() {
        guard !needsOnboarding, lockState == .unlocked else { return }
        // Auto-save a mid-edit Take BEFORE the store is torn down (owner 2026-06-17 —
        // locking should preserve in-progress work, not discard it). Runs DailiesView's
        // own save path while the encrypted store is still bound; must precede
        // `session.lock()` / the rebind below, after which a write would be lost.
        // An edit whose save is refused here is sealed and held for the unlock (HeldEdit,
        // owner 2026-11-20: "Hold it, give it back"), since the editor holding it is torn down.
        relocking = true
        ui.commitInlineEdit?()
        relocking = false
        sealUnsavedTyping()                 // these two after the commit above, which may have held one; before the keys go
        sealPaywallDrafts()
        ui.closeFocusRow(animated: false)   // it holds its own copy of the Take it was opened for
        ui.endEditingInPlace()              // drop in-place edit focus (the draft lives in DailiesView, torn down with the locked timeline)
        session.lock()                      // zero the session's keys + decrypted cache
        Wiring.clearSessionKeys()           // drop the cached keys used by sync
        rebind(to: InMemoryTakeStore(), keys: nil)   // tear down the encrypted store (never written while locked)
        lockState = .locked
    }

    // MARK: - Task 3.9 — sync error & quarantine reporting

    /// Map a raw error from `BackgroundSyncCoordinator` to the friendly string
    /// shown in the timeline strip, or `nil` if the error is the expected
    /// "local-only mode" case and should NOT be surfaced. Pure / static so the
    /// mapping can be unit-tested without spinning up the whole AppModel.
    static func friendlySyncNotice(for error: Error) -> Notice? {
        if let sync = error as? SyncError {
            switch sync {
            case .manifestSignatureInvalid:
                return .syncPaused
            case .noCloudFolderConfigured:
                // Expected in local-only mode — never surface to the user.
                return nil
            default:
                return .syncProblem
            }
        }
        if let lock = error as? SyncLockError {
            switch lock {
            case .heldByOtherDevice:
                return .syncLockHeld
            default:
                return .syncProblem
            }
        }
        return .syncProblem
    }

    /// The strip text for a sync error, or nil when it isn't surfaced.
    static func friendlySyncErrorMessage(for error: Error) -> String? {
        friendlySyncNotice(for: error)?.message
    }

    /// Record a sync failure for display. Filters out the `noCloudFolderConfigured`
    /// case (local-only is not an error).
    func reportSyncError(_ error: Error) {
        if let notice = Self.friendlySyncNotice(for: error) {
            reportSyncNotice(notice)
        }
    }

    /// Task 6.13 — friendly string for a stale or unresolvable cloud-folder
    /// bookmark. Exposed for testability.
    static func friendlyBookmarkNotice(for error: Wiring.CloudBookmarkError) -> Notice {
        switch error {
        case .stale: return .cloudFolderStale
        case .unresolvable: return .cloudFolderUnresolvable
        }
    }

    static func friendlyBookmarkErrorMessage(for error: Wiring.CloudBookmarkError) -> String {
        friendlyBookmarkNotice(for: error).message
    }

    /// Report a bookmark-health issue through the same non-blocking strip the
    /// sync engine uses. Called by CatchlightApp on scenePhase → active.
    func reportBookmarkError(_ error: Wiring.CloudBookmarkError) {
        reportSyncNotice(Self.friendlyBookmarkNotice(for: error))
    }

    /// Check the cloud folder's bookmark and report a problem on the sync strip only if it
    /// persists. On the owner's iPhone the bookmark sometimes fails to resolve as the app returns
    /// after a while away, then resolves again: the sync that followed opened the same bookmark
    /// 13 to 31 seconds after each false "couldn't be opened" (diagnostics, 2026-11-10 and 11).
    /// So a failure is re-checked after each of `retryDelays`, and only one that is still there
    /// at the end is reported. A cancelled check (the app came to the front again) reports nothing.
    func verifyCloudFolder(
        check: () -> Wiring.CloudBookmarkError? = { Wiring.checkCloudBookmarkHealth() },
        retryDelays: [Duration] = AppModel.cloudFolderRetryDelays,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard var error = check() else { return }
        for delay in retryDelays {
            do { try await sleep(delay) } catch { return }
            guard let again = check() else { return }
            error = again
        }
        reportBookmarkError(error)
    }

    /// About half a minute in all, to cover the 31 seconds seen on the owner's phone.
    static let cloudFolderRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(15)]

    /// Start a cloud-folder check, replacing any still waiting to re-check.
    func startCloudFolderCheck() {
        cloudFolderCheck?.cancel()
        cloudFolderCheck = Task { await verifyCloudFolder() }
    }

    @ObservationIgnored private var cloudFolderCheck: Task<Void, Never>?

    /// Takes a push held back because this device was away too long: shown in the sync
    /// strip, so it also lands in Notice History.
    func reportHeldBack(_ count: Int) {
        guard count > 0 else { return }
        reportSyncNotice(.takesHeldBack(count))
    }

    /// Add to the running quarantine count from the latest sync pass.
    ///
    /// Counts DISTINCT Takes: every pull re-reports a Take whose cloud copy still fails, so adding
    /// the pass's count double-counted the same Take (observed: "3 Takes" then "6 Takes" a minute
    /// later, with three Takes in the store).
    func reportQuarantined(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        quarantinedIDs.formUnion(ids)
        quarantinedCount = quarantinedIDs.count
    }

    /// The Takes behind `quarantinedCount`, until the notice is dismissed.
    private var quarantinedIDs: Set<UUID> = []

    /// Strip-side actions — clear the matching state.
    func clearSyncError() { lastSyncError = nil }
    func clearQuarantineNotice() {
        quarantinedIDs.removeAll()
        quarantinedCount = 0
    }

    // MARK: - Task 6.20 / 6.21 — subscription gating

    // MARK: - Draft preservation at the paywall (owner decision 2026-07-01)

    /// Typed drafts whose saves were interrupted by the paywall. Held until the
    /// paywall resolves: SAVED if the user subscribes, DROPPED if the paywall
    /// closes without an active subscription. Previously all three interrupted
    /// save paths (locked capture, timeline inline edit, Storyboard edit)
    /// silently destroyed the typed text the moment the paywall appeared —
    /// inconsistent with the auth-retry branch and the relock auto-save, both
    /// of which preserve in-progress work. A list: the paywall outlasts a lock, and
    /// a capture typed on the lock screen can be held behind the one already waiting.
    /// Sealed while the app is locked (`sealPaywallDrafts`), opened again by the unlock.
    private var pendingEntitledSaves: [PaywallDraft] = []
    /// The first of them; nil when none is held.
    var pendingEntitledSave: PaywallDraft? { pendingEntitledSaves.first }

    /// Hold a draft whose `ensureEntitled()` just returned false (the paywall is
    /// presenting) for the paywall's outcome, instead of discarding typed text.
    func holdDraftForPaywall(_ draft: Take) {
        DiagnosticsLog.shared.record(.paywallDraftHeld)
        pendingEntitledSaves.append(.open(draft))
    }

    /// At the lock, while the store's keys are still bound: held drafts are sealed, so they
    /// can't be read until the unlock. One that can't be sealed is dropped, and the unlock
    /// says a save failed.
    private func sealPaywallDrafts() {
        pendingEntitledSaves = pendingEntitledSaves.compactMap { held in
            guard case .open(let draft) = held else { return held }
            guard let edit = sealed(draft) else {
                DiagnosticsLog.shared.record(.paywallDraftDropped)
                return nil
            }
            return .sealed(edit)
        }
    }

    /// At the unlock: sealed drafts are readable again, still waiting for the paywall's outcome.
    private func openPaywallDrafts(keys: KeyHierarchy) {
        pendingEntitledSaves = pendingEntitledSaves.compactMap { held in
            guard case .sealed(let edit) = held else { return held }
            guard let draft = opened(edit, keys: keys) else {
                DiagnosticsLog.shared.record(.paywallDraftDropped)
                return nil
            }
            return .open(draft)
        }
    }

    /// Resolve the held drafts when the paywall dismisses: save them if the user is
    /// now entitled, otherwise drop them (the agreed policy — no subscription, no
    /// write). Idempotent; safe to call on every paywall dismissal. While locked there
    /// is nowhere to save, so they stay held and the unlock resolves them.
    ///
    /// A save the store refuses hands the draft back to the timeline's editor
    /// (`handBack`), so the typing is on screen again with the save notice, not dropped
    /// with the paywall.
    func resolvePendingEntitledSave() {
        guard lockState == .unlocked else { return }
        let drafts = pendingEntitledSaves
        pendingEntitledSaves = []
        dailiesVM.keepingNotices {
            for case .open(let draft) in drafts {
                guard subscriptionStatus.isEntitled else {
                    // The agreed policy (no subscription, no write) — but it DESTROYS typed text, so it
                    // leaves a trail. If someone reports "my note vanished after the paywall", this line
                    // is the difference between a mystery and an answer. Kind only, never the text.
                    DiagnosticsLog.shared.record(.paywallDraftDropped)
                    continue
                }
                // A conflict for this Take may have arrived while the paywall was up.
                let saved = conflictQueue.isHeld(draft.id) || conflictQueue.held.isRetired(draft.id)
                    ? commitEditToHeldTake(draft) != .failed
                    : dailiesVM.save(draft)
                if saved { DiagnosticsLog.shared.record(.paywallDraftSaved) } else { handBack(draft) }
            }
        }
        offerNextToEditor()     // one may have waited for the paywall to close
    }

    /// What `commitEditedTake` did with the draft it was handed.
    enum EditCommit: Equatable {
        /// Nothing worth keeping: the stored copy, if any, was deleted.
        case discarded
        /// Written to the store.
        case saved
        /// The paywall interrupted the save; the draft is held for its outcome.
        case heldForPaywall
        /// The Take is waiting for a conflict choice and the draft changed nothing, so
        /// nothing was written.
        case refusedForConflict
        /// The Take is waiting for a conflict choice; the edit was saved as a new Take.
        case savedAsCopy
        /// The store refused the write, so nothing changed on disk and the save notice is
        /// up. The caller keeps the editor open with the draft in it: closing it here is
        /// what used to lose the user's typing.
        case failed
    }

    /// Commit a Take that was being edited in place, from the timeline or the Storyboard.
    /// Both screens used to carry their own copy of this, kept identical by hand.
    ///
    /// A draft with nothing left in it (`Take.isBlank`) is discarded, NOT saved — whether
    /// nothing was ever typed into it or its text was cleared out (owner 2026-08-16).
    /// Discarding needs no entitlement.
    ///
    /// Anything else is saved if the user is entitled, and otherwise HELD for the
    /// paywall's outcome (owner 2026-07-01) rather than dropped with the editor.
    ///
    /// A Take waiting for a conflict choice is never written (owner 2026-10-07). An edit made
    /// to it before the conflict arrived is kept as a new Take instead of being lost with the
    /// editor (`commitEditToHeldTake`).
    ///
    /// A write the store refuses comes back `.failed`, and the caller keeps the editor open
    /// with the draft in it rather than closing it on the user's typing.
    @discardableResult
    func commitEditedTake(_ draft: Take) -> EditCommit {
        let result = commitEditedTakeNow(draft)
        if result == .failed, relocking, let held = sealed(draft) { heldEdits.append(held) }
        return result
    }

    private func commitEditedTakeNow(_ draft: Take) -> EditCommit {
        var take = draft
        take.removeEmptyTextBlocks()
        // Held, or let go by a converted choice while the editor was open (its id is now
        // another device's Script): the edit is kept as a new Take, never written on its id.
        if conflictQueue.isHeld(take.id) || conflictQueue.held.isRetired(take.id) { return commitEditToHeldTake(take) }
        if take.isBlank {
            dailiesVM.discardIfPresent(take)
            return .discarded
        }
        guard ensureEntitled() else {
            holdDraftForPaywall(take)
            return .heldForPaywall
        }
        return dailiesVM.save(take) ? .saved : .failed
    }

    /// An edit to a Take that is waiting for a conflict choice. The Take itself stays as it is.
    /// If the draft changed anything, it is saved beside it as a new Take (a new id, never the
    /// Obie, as "keep both" on the Mac), so the user's typing survives the editor closing and
    /// is still there when they have chosen. A draft that changed nothing, or was emptied,
    /// writes nothing. Either way the user is told, and the conflict is shown again.
    @discardableResult
    private func commitEditToHeldTake(_ draft: Take) -> EditCommit {
        conflictQueue.reveal(id: draft.id)
        let stored = try? dailiesVM.store.take(id: draft.id)
        var candidate = draft
        candidate.normaliseActivityFloor()
        if let stored {
            candidate.modifiedAt = stored.modifiedAt
            candidate.isSeeded = stored.isSeeded
        }
        if draft.isBlank || candidate == stored {
            dailiesVM.reportStorageError(.takeAwaitingConflict)
            return .refusedForConflict
        }
        let copy = ConflictQueue.copy(of: draft)
        guard ensureEntitled() else {
            holdDraftForPaywall(copy)
            return .heldForPaywall
        }
        // A refused write leaves the save notice up, not "kept as a new Take", which would
        // be untrue, and the caller keeps the editor open on the typing.
        guard dailiesVM.save(copy) else { return .failed }
        dailiesVM.reportStorageError(.conflictEditKeptAsCopy)
        return .savedAsCopy
    }

    /// A pass found held Takes another device turned into Scripts (`SyncReport.heldConverted`,
    /// Catchlight-Core#29). Their pairs are marked converted. An id no longer waiting was chosen
    /// after the pass began; its choice may have re-stamped the Take on its own id, which is now
    /// that Script, so it is let go as a converted choice would, kept as a new Take.
    func handleHeldConverted(_ ids: [UUID]) {
        for id in conflictQueue.markConverted(ids) {
            do {
                guard let copy = try conflictQueue.letGoAsConverted(id: id, store: dailiesVM.conflictChoiceStore) else { continue }
                dailiesVM.applyConvertedChoice(released: id, keptAs: copy)
                dailiesVM.onLocalChange?()
            } catch {
                dailiesVM.reportStorageError(.conflictResolutionFailed)
            }
        }
    }

    /// Returns true if the Take may be changed. A Take waiting for a conflict choice may not
    /// (owner 2026-10-07): the change is refused, the user is told to choose a version first,
    /// and the conflict is shown again if it was skipped, so its banner offers Review. Not
    /// entitlement: for actions every user may take, such as removing the Obie designation.
    @discardableResult
    func ensureNotHeld(_ takeID: UUID) -> Bool {
        guard conflictQueue.isHeld(takeID) else { return true }
        if conflictQueue.unreadable.contains(takeID) {
            dailiesVM.reportStorageError(.conflictsUnreadable(1))
            return false
        }
        conflictQueue.reveal(id: takeID)
        dailiesVM.reportStorageError(.takeAwaitingConflict)
        return false
    }

    /// `ensureNotHeld`, then `ensureEntitled`: the gate for every action that changes an
    /// existing Take.
    @discardableResult
    func ensureEditable(_ takeID: UUID) -> Bool {
        ensureNotHeld(takeID) && ensureEntitled()
    }

    /// Returns true if the caller may proceed with a create/edit action.
    /// When false, opens the paywall as a side-effect so the call-site can
    /// simply branch on the bool.
    @discardableResult
    func ensureEntitled() -> Bool {
        // Belt-and-suspenders: while locked the UI is fully covered by LockView so
        // mutation entry points are unreachable — but never let a create/edit slip
        // through against the locked placeholder store (no side effects).
        guard lockState == .unlocked else { return false }
        if subscriptionStatus.isEntitled { return true }
        ui.isPaywallPresented = true
        return false
    }

    /// Post-onboarding hook: if the user is unentitled, surface the paywall.
    /// Idempotent — safe to call from any "main app appeared" code path.
    func presentPaywallIfNeededAfterOnboarding() {
        guard !needsOnboarding else { return }
        if !subscriptionStatus.isEntitled {
            ui.isPaywallPresented = true
        }
    }

    // MARK: - Previews

    static func preview(store: TakeStore, onboarded: Bool) -> AppModel {
        AppModel(
            needsOnboarding: !onboarded,
            initialStore: store,
            session: SessionController(),
            makeStoreFromKeys: { _ in store },
            unlockKeys: { KeyHierarchy(masterKeyBytes: Data(repeating: 0, count: 32)) },
            lockState: .unlocked,
            subscription: SubscriptionManager()
        )
    }
}
