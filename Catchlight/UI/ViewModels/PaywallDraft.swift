//
//  PaywallDraft.swift
//  Catchlight
//
//  A typed draft whose save the paywall interrupted, held in memory for the paywall's outcome.
//  Readable while the app is unlocked, sealed across a lock (as `HeldEdit` is).
//

import Foundation
import CatchlightCore

enum PaywallDraft {
    case open(Take)
    case sealed(HeldEdit)

    var id: UUID {
        switch self {
        case .open(let take): take.id
        case .sealed(let held): held.id
        }
    }
}
