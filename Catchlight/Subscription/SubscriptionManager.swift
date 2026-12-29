//
//  SubscriptionManager.swift
//  Catchlight (iOS app target) — Tasks 6.20 / 6.21
//
//  StoreKit 2 subscription state for Catchlight Annual. Single product,
//  single subscription group. The manager is the only thing in the app that
//  talks to StoreKit; AppModel reads the resulting `status` and the paywall
//  view drives `purchase()` / `restore()` / `redeem()`.
//
//  Status derivation is delegated to `SubscriptionStatus.derive(from:…)`,
//  which is a pure function over `EntitlementSnapshot` — unit-testable without
//  any StoreKit harness (see SubscriptionStatusTests).
//

import Foundation
import StoreKit
import UIKit
import Observation
import CatchlightCore

/// Temporary probe, never merged. `Date()` prints whole seconds only.
func probeT(_ text: String) {
    print(String(format: "PROBE T %.3f ", Date().timeIntervalSince1970) + text)
}

@Observable
@MainActor
final class SubscriptionManager {

    /// Production product identifier — also the identifier inside
    /// `Catchlight.storekit` for local sandbox testing.
    static let annualProductID = "com.considus.catchlight.annual"

    /// User-visible state. Starts `.unknown`; flips after the first call to
    /// `refreshEntitlements()`. AppModel reads this.
    private(set) var status: SubscriptionStatus = .unknown {
        // The read-only banner shows on the main screen, so a lapse goes in Notice History
        // once per onset. `.unknown` is the launch placeholder, not a known state, so it
        // neither records nor clears.
        didSet {
            guard status != .unknown else { return }
            NoticeOnset.update(.readOnlyLapsed, active: status == .lapsed)
        }
    }

    /// The Annual product, resolved lazily from the App Store. Nil before the
    /// first `loadProduct()` succeeds. The paywall renders price + trial
    /// language directly off this object so a price change in App Store
    /// Connect is reflected without an app update.
    private(set) var annual: Product?

    /// True while an interactive purchase / restore is in flight; the paywall
    /// disables its CTAs to prevent double-taps.
    private(set) var isWorking = false

    /// User-visible error string surfaced under the CTA. Cleared on next action.
    private(set) var lastError: String?

    /// Drops a message that no longer applies, such as "awaiting approval" once approved.
    func clearLastError() { lastError = nil }

    private let defaults: UserDefaults
    /// Persistent "has this install ever been entitled" flag (app-group defaults).
    /// Exposed (non-private) so the DEBUG reset can clear it as part of a
    /// fresh-install wipe (DebugReset). Production code only reads/writes it here.
    static let everEntitledDefaultsKey = "catchlight.subscription.everEntitled"

    // `nonisolated(unsafe)`: deinit is nonisolated and may not touch
    // MainActor-isolated state under the current toolchain; access is confined
    // to startObservingUpdates (MainActor) + cancel-on-deinit, which is safe.
    nonisolated(unsafe) private var updatesTask: Task<Void, Never>?

    /// Task 6.19 — Spotlight indexer attached by AppModel. The manager is
    /// constructable before AppModel exists (Wiring builds it first, then
    /// hands it to AppModel which calls `attachSpotlightIndexer`). On every
    /// lapse transition the manager calls `deindexAll()` so a lapsed user's
    /// Takes can't be discovered via system search.
    private var spotlight: SpotlightIndexing?

    /// Inject the indexer post-construction. Idempotent — calling twice
    /// replaces the previous reference.
    func attachSpotlightIndexer(_ indexer: SpotlightIndexing) {
        self.spotlight = indexer
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    deinit {
        updatesTask?.cancel()
    }

    /// Begin observing real-time transaction changes. Idempotent — safe to call
    /// multiple times; only the first call installs the listener.
    func startObservingUpdates() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                let t = result.unsafePayloadValue
                if case .unverified(_, let why) = result { print("PROBE update unverified \(t.id) \(why)") }
                let who = String(describing: self.map { ObjectIdentifier($0) })
                probeT("update id \(t.id) revoked \(t.revocationDate != nil) manager \(who)")
                guard case .verified(let transaction) = result else { continue }
                probeT("listener finish begin \(t.id) manager \(who)")
                await transaction.finish()
                probeT("listener finish end \(t.id) manager \(who)")
                await self?.refreshEntitlements()
                probeT("update handled \(t.id) status \(String(describing: self?.status)) manager \(who)")
            }
        }
    }

    /// Fetch the annual product metadata from the App Store (cached) and re-read
    /// trial eligibility. The paywall calls this on appear; safe to call repeatedly.
    func loadProduct() async {
        if annual == nil {
            do {
                annual = try await Product.products(for: [Self.annualProductID]).first
            } catch {
                lastError = String(localized: "Couldn't reach the App Store. Check your connection.")
            }
        }
        // Read every time: using the trial ends eligibility while the app is running.
        // It's an async StoreKit property, cached for the paywall's synchronous view code.
        introOfferEligible = await annual?.subscription?.isEligibleForIntroOffer ?? false
    }

    /// Cached at `loadProduct()` time (the underlying StoreKit property is async).
    private(set) var introOfferEligible = false

    /// Walk `Transaction.currentEntitlements` and update `status`. Called on
    /// launch, on scenePhase → active, and after every purchase / restore.
    func refreshEntitlements() async {
        #if DEBUG
        // A status forced by `forceStatusForTesting` is authoritative for the
        // whole run. Without this guard, the unconditional launch refresh walked
        // the (empty) real entitlements and overwrote the forced `.subscribed`
        // with `.lapsed` — so every "entitled" UI-test flow actually ran
        // paywalled, silently defeating the test hook.
        if statusIsForcedForTesting { return }
        #endif
        var snapshots: [EntitlementSnapshot] = []
        let call = "manager \(ObjectIdentifier(self)) call \(UUID().uuidString.prefix(4))"
        probeT("read begin \(call)")
        defer { probeT("refresh returns \(call) status \(status)") }
        for await result in Transaction.currentEntitlements {
            probeT("read item \(result.unsafePayloadValue.id) \(call)")
            guard case .verified(let txn) = result else { continue }
            guard txn.productID == Self.annualProductID else { continue }
            snapshots.append(EntitlementSnapshot(
                productID: txn.productID,
                isInTrial: txn.offerType == .introductory,
                isActive: txn.revocationDate == nil
                    && (txn.expirationDate.map { $0 > Date() } ?? true)
            ))
        }
        probeT("read end \(call)")
        let ever = defaults.bool(forKey: Self.everEntitledDefaultsKey)
        let derived = SubscriptionStatus.derive(from: snapshots, everSubscribed: ever)
        // Persist "has ever been entitled" the first time we see an active
        // transaction, so a later expiry resolves to `.lapsed` rather than
        // the initial-purchase prompt.
        if snapshots.contains(where: { $0.isActive }) && !ever {
            defaults.set(true, forKey: Self.everEntitledDefaultsKey)
        }
        let previous = status
        status = derived
        // Task 6.19 — belt and braces: on entering `.lapsed` (from any other
        // state), wipe the OS Spotlight index of every Take.
        if derived == .lapsed && previous != .lapsed {
            spotlight?.deindexAll()
        }
        // On RECOVERING from a lapse (2026-07-01) — including a transient FALSE
        // lapse from a StoreKit hiccup — re-index in bulk via the injected hook.
        // Previously re-indexing happened only "organically on the next save",
        // so every un-resaved Take stayed invisible to system search
        // indefinitely after a momentary bad entitlement read. `.unknown` is
        // permissive but proves nothing, so it doesn't trigger the rebuild.
        if previous == .lapsed && (derived == .subscribed || derived == .trial) {
            onRecoveredFromLapse?()
        }
        recordStoreEnvironmentIfChanged()
        #if DEBUG
        // Development builds only (device.py installs Debug): a purchase-test aid, kept
        // out of App Store builds so they carry nothing the reviewer can't see
        // (App Review Guideline 2.5.19).
        recordSubscriptionHistory()
        #endif
    }

    private var lastRecordedStoreEnvironment: String?

    /// Records which store the app talks to, so a device log shows whether purchases go
    /// to Apple's sandbox or Xcode's local test store. Logged at the first refresh and
    /// again whenever it changes, so a first purchase or redeemed code in the same run
    /// shows up. Read from the latest Annual transaction rather than
    /// `AppTransaction.shared`, which can raise an App Store sign-in prompt. An
    /// unverified transaction counts too: this only labels a log line and grants nothing.
    /// Runs in its own task after the status is set, so the read never delays or reorders
    /// a status update.
    private func recordStoreEnvironmentIfChanged() {
        Task {
            let latest = await Transaction.latest(for: Self.annualProductID)
            noteStoreEnvironment(latest?.unsafePayloadValue.environment)
        }
    }

    /// Writes the line when the store differs from the last one written this run.
    func noteStoreEnvironment(_ environment: AppStore.Environment?, log: DiagnosticsLog = .shared) {
        let label = Self.environmentLabel(environment)
        guard label != lastRecordedStoreEnvironment else { return }
        lastRecordedStoreEnvironment = label
        log.record(.storeEnvironment(label))
    }

    /// Transactions already written to the diagnostics log this run, by id. The ids stay
    /// in memory only and are never logged.
    private var loggedSubscriptionTransactions: Set<UInt64> = []

    /// How many history lines the first entitlement check of a run writes at most.
    static let historyLinesPerRun = 12

    #if DEBUG
    /// Records each Annual purchase and renewal (period, offer, price, store), so a device
    /// log shows a trial, each offer period and each paid renewal without an App Store
    /// Server API key. Debug builds only. Reads `Transaction.all` in its own task after the
    /// status is set, like the store environment line; it only writes log lines and grants
    /// nothing, so an unverified transaction is listed too.
    private func recordSubscriptionHistory() {
        Task {
            var items: [(id: UInt64, entry: SubscriptionHistoryEntry)] = []
            for await result in Transaction.all {
                let txn = result.unsafePayloadValue
                guard txn.productID == Self.annualProductID else { continue }
                items.append((id: txn.id, entry: Self.historyEntry(txn)))
            }
            noteSubscriptionHistory(items)
        }
    }
    #endif

    /// Writes the transactions not yet written this run, oldest first, at most the newest
    /// `historyLinesPerRun`. Every id handed over counts as seen, so an older one dropped
    /// by the cap isn't written later in the run.
    func noteSubscriptionHistory(_ items: [(id: UInt64, entry: SubscriptionHistoryEntry)],
                                 log: DiagnosticsLog = .shared) {
        let fresh = items.filter { !loggedSubscriptionTransactions.contains($0.id) }
            .sorted { $0.entry.purchased < $1.entry.purchased }
            .suffix(Self.historyLinesPerRun)
        for item in fresh { log.record(.subscriptionTransaction(item.entry)) }
        loggedSubscriptionTransactions.formUnion(items.map(\.id))
    }

    /// The log's view of one transaction.
    nonisolated static func historyEntry(_ txn: Transaction) -> SubscriptionHistoryEntry {
        SubscriptionHistoryEntry(
            purchased: txn.purchaseDate,
            expires: txn.expirationDate,
            offerType: txn.offer.map { offerTypeLabel($0.type) },
            offerID: txn.offer?.id,
            paymentMode: txn.offer?.paymentMode.map(paymentModeLabel),
            price: txn.price,
            currency: txn.currency?.identifier,
            environment: environmentLabel(txn.environment),
            revoked: txn.revocationDate != nil)
    }

    nonisolated static func offerTypeLabel(_ type: Transaction.OfferType) -> String {
        switch type {
        case .introductory: return "introductory"
        case .promotional: return "promotional"
        case .code: return "code"
        case .winBack: return "win-back"
        default: return "type \(type.rawValue)"
        }
    }

    nonisolated static func paymentModeLabel(_ mode: Transaction.Offer.PaymentMode) -> String {
        switch mode {
        case .freeTrial: return "free trial"
        case .payAsYouGo: return "pay as you go"
        case .payUpFront: return "pay up front"
        default: return mode.rawValue
        }
    }

    /// The environment's name for the diagnostics line.
    nonisolated static func environmentLabel(_ environment: AppStore.Environment?) -> String {
        switch environment {
        case nil: return "no Annual transaction yet"
        case .xcode?: return "Xcode"
        case .sandbox?: return "Sandbox"
        case .production?: return "Production"
        case let other?: return other.rawValue
        }
    }

    /// Injected by AppModel (which holds the store + the Spotlight indexer):
    /// bulk re-index every Take after the entitlement recovers from `.lapsed`.
    var onRecoveredFromLapse: (() -> Void)?

    /// Initiate the in-app purchase flow against the bound scene. Returns true
    /// when the user successfully subscribed (the paywall dismisses on true).
    @discardableResult
    func purchase() async -> Bool {
        guard let annual else {
            lastError = String(localized: "Subscription is unavailable right now.")
            return false
        }
        isWorking = true
        defer { isWorking = false }
        lastError = nil
        do {
            let result = try await annual.purchase()
            switch result {
            case .success(let verification):
                if case .verified(let txn) = verification {
                    await txn.finish()
                }
                await refreshEntitlements()
                if status.isEntitled && status != .unknown { return true }
                // StoreKit can report success and hand back an old expired or refunded
                // transaction, or one that fails verification. Say so, never nothing.
                lastError = String(localized: "Purchase couldn't complete. Please try again.")
                return false
            case .pending:
                // Ask to Buy / SCA: the purchase is awaiting approval. Surface
                // it — previously this returned false with no message, so the
                // button just stopped spinning and nothing else happened.
                lastError = String(localized: "Your purchase is awaiting approval. You'll get access as soon as it's confirmed.")
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            print("PROBE purchase threw \(error) at \(Date())")
            lastError = String(localized: "Purchase couldn't complete. Please try again.")
            return false
        }
    }

    /// Apple-required restore flow — forces a sync with the App Store and
    /// re-checks entitlements. Returns true when the restore produced an
    /// active entitlement so the paywall can dismiss and confirm success
    /// (previously the sheet stayed open with no feedback either way).
    @discardableResult
    func restore() async -> Bool {
        isWorking = true
        defer { isWorking = false }
        lastError = nil
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if status.isEntitled { return true }
            lastError = String(localized: "No active subscription was found for this Apple ID.")
            return false
        } catch {
            lastError = String(localized: "Couldn't restore purchases. Please try again.")
            return false
        }
    }


    // MARK: - Refund request

    /// What a refund request came to. The Settings row words each one calmly;
    /// `.cancelled` (the person closed Apple's sheet) needs no message.
    enum RefundOutcome: Equatable {
        case submitted, cancelled, alreadyRequested, noPurchase, failed
    }

    /// Apple's refund sheet for one transaction id.
    typealias RefundSheet = (UInt64) async throws -> Transaction.RefundRequestStatus

    /// The id of the latest verified Annual transaction, or nil when there is none.
    static func latestAnnualTransactionID() async -> UInt64? {
        guard case .verified(let txn)? = await Transaction.latest(for: annualProductID) else { return nil }
        return txn.id
    }

    /// Ask Apple for a refund of the current subscription charge, in the app. Uses the
    /// latest verified Annual transaction; with none, the sheet never opens.
    func requestRefund(latestTransactionID: () async -> UInt64? = SubscriptionManager.latestAnnualTransactionID,
                       sheet: RefundSheet) async -> RefundOutcome {
        guard let id = await latestTransactionID() else { return .noPurchase }
        do {
            switch try await sheet(id) {
            case .success: return .submitted
            case .userCancelled: return .cancelled
            @unknown default: return .failed
            }
        } catch {
            return Self.refundOutcome(for: error)
        }
    }

    /// Apple's own sheet, in the foreground window scene.
    func requestRefund() async -> RefundOutcome {
        #if DEBUG
        // A UI test run has no purchase, and the message only appears once StoreKit answers.
        // With the lookup slowed by 8 s the UI test's 5 s wait fails; on CI a StoreKit call
        // has taken 336 s (a unit test's first call, run 43302423757). Answer "no purchase"
        // at once here; the lookup itself is covered by the unit tests. The saved switch
        // (`applyForceSubscribedSwitch`) pins the status too, so it gets the same answer.
        if statusIsForcedForTesting { return await requestRefund(latestTransactionID: { nil }) { _ in .success } }
        #endif
        return await requestRefund { id in
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else {
                throw Transaction.RefundRequestError.failed
            }
            return try await Transaction.beginRefundRequest(for: id, in: scene)
        }
    }

    nonisolated static func refundOutcome(for error: Error) -> RefundOutcome {
        if let e = error as? Transaction.RefundRequestError {
            if e == .duplicateRequest { return .alreadyRequested }
            // iOS 27 adds `.ineligible` (nothing refundable, e.g. a free trial). The CI
            // toolchain's SDK predates it, so it is matched by case name.
            if String(describing: e) == "ineligible" { return .noPurchase }
        }
        return .failed
    }

    /// Pricing copy for the CTA. Uses StoreKit's locale-aware display price.
    var ctaPriceCopy: String {
        guard let annual else { return "" }
        return "\(annual.displayPrice)/year"
    }

    #if DEBUG
    /// Test-only escape hatch: UI tests and the saved switch below set a deterministic
    /// status without touching StoreKit. Compiled out of Release builds. Once forced, the
    /// status is pinned: `refreshEntitlements()` becomes a no-op for the run.
    private(set) var statusIsForcedForTesting = false
    func forceStatusForTesting(_ value: SubscriptionStatus) {
        statusIsForcedForTesting = true
        status = value
    }

    /// Launch arguments that turn the saved "treat this install as subscribed" switch on and
    /// off, for testing the whole app on a device with its real library, sync and Keychain,
    /// which `--uitesting` replaces. Off by default and compiled out of Release builds.
    static let forceSubscribedArgument = "--force-subscribed"
    static let clearForceSubscribedArgument = "--clear-force-subscribed"
    static let forceSubscribedDefaultsKey = "catchlight.debug.forceSubscribed"

    /// Called once at launch, before the first `refreshEntitlements()`. The choice is saved, so
    /// it holds when the app is next opened from the Home Screen, with no arguments. Given
    /// both arguments, off wins.
    func applyForceSubscribedSwitch(arguments: [String] = ProcessInfo.processInfo.arguments) {
        if arguments.contains(Self.clearForceSubscribedArgument) {
            defaults.removeObject(forKey: Self.forceSubscribedDefaultsKey)
        } else if arguments.contains(Self.forceSubscribedArgument) {
            defaults.set(true, forKey: Self.forceSubscribedDefaultsKey)
        }
        guard defaults.bool(forKey: Self.forceSubscribedDefaultsKey) else { return }
        forceStatusForTesting(.subscribed)
        statusIsForcedBySavedSwitch = true
    }

    private var statusIsForcedBySavedSwitch = false

    /// Logs that the switch is on, so a device log is never mistaken for a real purchase.
    /// Called at every launch, after the Launch line, so it sits under the run it describes.
    func recordForceSubscribedSwitch(log: DiagnosticsLog = .shared) {
        guard statusIsForcedBySavedSwitch else { return }
        log.record(.subscriptionForced)
    }
    #endif

    /// Trial-eligible callers see the trial CTA; otherwise the plain subscribe one.
    var isEligibleForIntroOffer: Bool { introOfferEligible }

    /// Human-readable trial length, e.g. "14 days" — pulled live from the
    /// product's intro offer rather than hard-coded.
    var trialDurationCopy: String? {
        guard let offer = annual?.subscription?.introductoryOffer else { return nil }
        let n = offer.period.value
        switch offer.period.unit {
        case .day: return "\(n) day\(n == 1 ? "" : "s")"
        case .week: return "\(n) week\(n == 1 ? "" : "s")"
        case .month: return "\(n) month\(n == 1 ? "" : "s")"
        case .year: return "\(n) year\(n == 1 ? "" : "s")"
        @unknown default: return nil
        }
    }

    /// Adjectival (hyphenated, singular-unit) trial length, e.g. "14-day" —
    /// for copy like "Start your 14-day free trial" (owner-locked CTA,
    /// HiFi v1.11.1). Same live intro-offer source as `trialDurationCopy`.
    var trialDurationAdjectiveCopy: String? {
        guard let offer = annual?.subscription?.introductoryOffer else { return nil }
        return Self.trialDurationAdjective(value: offer.period.value, unit: offer.period.unit)
    }

    /// The trial length as the paywall words it, from the period the App Store reports.
    nonisolated static func trialDurationAdjective(value n: Int, unit: Product.SubscriptionPeriod.Unit) -> String? {
        switch unit {
        // Each unit is its own key so a translator can inflect it for the sentence it
        // sits in ("14-day trial", "14-tägige Testphase").
        case .day: return String(localized: "\(n)-day", comment: "Trial length inside 'Start your %@ trial now, then only …'.")
        // Connect sets trials only in weeks, and the paywall says "14-day", not "2-week".
        case .week:
            let days = n * 7
            return String(localized: "\(days)-day", comment: "Trial length inside 'Start your %@ trial now, then only …'.")
        case .month: return String(localized: "\(n)-month", comment: "Trial length inside 'Start your %@ trial now, then only …'.")
        case .year: return String(localized: "\(n)-year", comment: "Trial length inside 'Start your %@ trial now, then only …'.")
        @unknown default: return nil
        }
    }
}
