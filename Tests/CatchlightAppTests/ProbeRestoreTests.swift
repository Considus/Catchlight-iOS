//
//  ProbeRestoreTests.swift
//
//  Diagnostic only, never merged. Repeats "one test buys, the next buys and restores"
//  and prints what StoreKit holds when the restore finds nothing. Half the rounds clear
//  the store as SubscriptionStoreKitTests does; half also wait until it reads as empty.
//

#if canImport(Catchlight)
import XCTest
import StoreKit
import StoreKitTest
@testable import Catchlight

@MainActor
final class ProbeRestoreTests: XCTestCase {

    private var session: SKTestSession!

    func testProbeRestoreAfterAnEarlierPurchase() async throws {
        var failures = ["plain": 0, "waits": 0]
        var rounds = ["plain": 0, "waits": 0]
        let began = Date()
        var round = 0
        while round < 200, Date().timeIntervalSince(began) < 600 {
            round += 1
            let mode = round % 2 == 0 ? "waits" : "plain"
            rounds[mode, default: 0] += 1

            // The earlier test (S2): buy, then tear down.
            try await newSession(mode, round, "before first buy")
            let first = await makeManager()
            let firstBought = await first.purchase()
            session.resetToDefaultState()
            session.clearTransactions()

            // The failing test (S3).
            try await newSession(mode, round, "before second buy")
            let buyer = await makeManager()
            let bought = await buyer.purchase()
            let held = describeSession()
            let relaunched = SubscriptionManager(defaults: defaults())
            relaunched.startObservingUpdates()
            await relaunched.refreshEntitlements()
            let atLaunch = relaunched.status
            let atLaunchSession = describeSession()
            let restored = await relaunched.restore()

            if !restored || !bought || atLaunch != .trial {
                failures[mode, default: 0] += 1
                print("PROBE FAIL round \(round) \(mode): firstBought \(firstBought) bought \(bought) atLaunch \(atLaunch) restored \(restored) status \(relaunched.status) error \(relaunched.lastError ?? "none")")
                print("PROBE   after buy     : \(held)")
                print("PROBE   at launch     : \(atLaunchSession)")
                print("PROBE   after restore : \(describeSession())")
                print("PROBE   entitlements  : \(await entitlements())")
                try await Task.sleep(for: .seconds(2))
                await relaunched.refreshEntitlements()
                print("PROBE   2 s later     : status \(relaunched.status), \(describeSession()), entitlements \(await entitlements())")
            }
            session.resetToDefaultState()
            session.clearTransactions()
        }
        print("PROBE TOTAL rounds \(rounds) failures \(failures)")
    }

    private func newSession(_ mode: String, _ round: Int, _ point: String) async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Catchlight/Resources/Catchlight.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        let left = await entitlements()
        if left != "none" { print("PROBE stale round \(round) \(mode) \(point): \(left), \(describeSession())") }
        guard mode == "waits" else { return }
        let deadline = Date().addingTimeInterval(60)
        while await entitlements() != "none", Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private func makeManager() async -> SubscriptionManager {
        let manager = SubscriptionManager(defaults: defaults())
        await manager.loadProduct()
        await manager.refreshEntitlements()
        return manager
    }

    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "catchlight.tests.probe.\(UUID().uuidString)")!
    }

    private func describeSession() -> String {
        let all = session.allTransactions()
        return "session holds \(all.count): " + all.map { "[\($0.identifier) cancelled \($0.cancelDate != nil)]" }.joined()
    }

    private func entitlements() async -> String {
        var found: [String] = []
        for await result in Transaction.currentEntitlements {
            let txn = result.unsafePayloadValue
            found.append("[\(txn.id) expires \(String(describing: txn.expirationDate))]")
        }
        return found.isEmpty ? "none" : found.joined()
    }
}
#endif
