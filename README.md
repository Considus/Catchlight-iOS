# Catchlight, the app codebase

A zero-knowledge notes and reminders app for iPhone. Everything is encrypted on the device, there's no server of ours, and capture, search and editing work with the network switched off.

This started as the Phase 5 work, so the project setup, data model, encryption layer, local storage, sync engine, notifications, search and background tasks. It now carries the complete Phase 6 product UI as well, Dailies, the Focus row, Sequences, Search, Settings, onboarding and the paywall, all of it done as of 2026-06-09.

The detailed design and encryption-architecture documents are kept separately by Considus. There is a public overview of the security model in [`SECURITY.md`](SECURITY.md).

## Layout

```
CatchlightApp/
├── project.yml                   # XcodeGen spec for the iOS app (run: xcodegen generate)
│                                 #   and the pinned CatchlightCore version
├── Tests/                        # XCTest suites (iOS + UI)
├── scripts/                      # localisation checks, diagnostics code table (see AGENTS.md)
└── Catchlight/                   # iOS APP TARGET, platform-specific layers
    ├── App/                      # entry point, composition root, scene lifecycle
    ├── Security/                 # Keychain (SE-wrapped master key), PIN (PBKDF2,
    │                             #   persisted lockout), jailbreak, session
    ├── Database/                 # EncryptedTakeStore, SQLite3, per-item AES-256-GCM
    │                             #   sealed payload columns + NSFileProtection on the
    │                             #   Database/ dir (no plaintext FTS; in-memory search)
    ├── Sync/                     # Files-API cloud folder, BGTaskScheduler
    ├── Notifications/            # UNUserNotificationCenter reminders
    ├── UI/                       # Phase 6 product UI (SwiftUI)
    └── Resources/                # Info.plist, entitlements, wordlist, PrivacyInfo.xcprivacy,
                                  #   String Catalogs (.xcstrings)
```

### The core and the app, and why they are split

`CatchlightCore` holds everything that has to behave identically on every platform Catchlight reaches, so the data model, the JSON file format, and the whole crypto chain (CryptoKit HKDF plus AES-256-GCM). Every platform-specific dependency, and that means Keychain, NSFileProtection, SQLite3, `UNUserNotificationCenter`, `BGTaskScheduler` and the Files API, is injected through a protocol and implemented over in the `Catchlight/` app target.

The iOS app depends on the core and never the other way round, and the Mac app shares the same core. Other platforms are worked out as each one is built.

`CatchlightCore` lives in its own repo, [Catchlight-Core](https://github.com/Considus/Catchlight-Core). The app pulls it in as a Swift package at the exact version pinned in `project.yml`.

## Building and testing

### Keep build output out of the source tree

Write build products to a local directory outside the repo. If your checkout lives on a cloud-synced folder this saves you the sync churn, and the path-length and locking trouble that comes with it.

```bash
BUILD_DIR="$HOME/CatchlightBuild"
xcodebuild … -derivedDataPath "$BUILD_DIR/DerivedData"
```

### The core

The core has its own repo, [Catchlight-Core](https://github.com/Considus/Catchlight-Core), and that's where it builds and where `coreverify` and its XCTest suite run. Xcode fetches it when it resolves the project.

### The full XCTest suite and the iOS app, which need full Xcode

You need **Xcode 26 or later**, and that has been true since 2026-08-15. The App Intents declare `supportedModes` behind `@available(iOS 26.0, *)`, and `IntentModes` is not in the iOS 18 SDK at all, so Xcode 16 cannot compile the app. Note what this does not change. The deployment floor is still iOS 18.0, so the app still runs on iOS 18 and only builds against the iOS 26 SDK.

```bash
brew install xcodegen
xcodegen generate          # produces Catchlight.xcodeproj from project.yml
open Catchlight.xcodeproj  # set DEVELOPMENT_TEAM, then build/run on a device
```

## What still has to happen on real hardware before release

1. **Confirm database file protection on a real device.** The `Database/` directory carries `NSFileProtectionCompleteUntilFirstUserAuthentication`, and the db and its -wal and -shm sidecars inherit it. `FileProtectionTests` checks the attribute is set, but iOS only enforces the protection class on real hardware, so on the simulator it is observable and completely inert. This was verified on 2026-06-06 on an iPhone 17 Pro for the previous store, so it wants confirming again after the `EncryptedTakeStore` move.
2. **Verify the Secure-Enclave master-key path on a real device.** On SE hardware the master key is ECIES-wrapped under a permanent SE P-256 key, which is the 0x02 format prefix. The simulator only ever exercises the raw 0x01 path (2026-06-10 redesign in `Catchlight/Security/Keychain.swift`).
3. **Set `DEVELOPMENT_TEAM`** in `project.yml`, for the App Group and Keychain entitlements.

## The non-negotiables

- Zero knowledge, so no server of ours, no analytics, and nothing you write is ever sent to us. Some things do leave the phone. Your sealed Takes go to a sync folder if you choose one. The share sheet asks a shared link's site for a preview. The App Store is asked about your subscription. Place reminders send Apple what you type in the place search and the coordinates you pick, your current location included, and load its map. Apple's Writing Tools, off unless you switch them on, send the Take you use them on to Apple. A change mustn't add to any of that.
- `kSecAttrSynchronizable: false` on every Keychain item (`Keychain.swift`, `PINService.swift`).
- Encryption is always on. Never optional, never toggleable.
- Offline-first, so capture, search and editing work with no network at all, and no change may make something that works offline need a connection. Sync is additive, and local-only is a real way to run it.
- Sync puts your encrypted Takes and their encrypted index in the cloud folder, plus a few small unencrypted files, none holding anything you wrote. One has the format version, the account's creation date and the app version. A sync lock has an ID for the device syncing and the time it started. Pairing files are for setting up a second device, which no app uses yet. Their format stays Apple-shaped: Windows and Android are worked out as each one is built, not designed for in advance. The apps also make an Import folder there for your own notes. Those files aren't encrypted, and they stay until you remove them.
