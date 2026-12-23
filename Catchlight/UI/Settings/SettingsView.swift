//
//  SettingsView.swift
//  Catchlight (iOS app target) — Phase 6 UI, Task 6.14
//
//  The Settings sheet — four sections (Appearance, Security, Sync, System) and
//  eight rows. Most rows are placeholders for later phases; the Notifications row
//  is fully functional (status inline, deep-link to iOS Settings when denied,
//  inline permission prompt when not determined).
//
//  Access: swipe UP on the toolbar (DailiesToolbar — owner redesign 2026-06-11;
//  replaces the long-press on Dailies). The swipe flips UIState.isSettingsPresented.
//

import SwiftUI
import LocalAuthentication
import UserNotifications
import UniformTypeIdentifiers
import CatchlightCore

struct SettingsView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app
    @Environment(UIState.self) private var ui
    @AppStorage(SettingsViewModel.appearanceDefaultsKey) private var appearanceModeRaw: String = SettingsViewModel.AppearanceMode.system.rawValue
    @AppStorage(SettingsViewModel.SceneChoice.defaultsKey, store: CatchlightScene.sharedDefaults) private var sceneRaw: String = CatchlightScene.default.rawValue
    @AppStorage(SettingsViewModel.LockAfter.defaultsKey) private var lockAfterRaw: String = SettingsViewModel.LockAfter.default.rawValue
    @AppStorage(SettingsViewModel.TakeSpacing.defaultsKey) private var takeSpacingRaw: String = SettingsViewModel.TakeSpacing.default.rawValue
    @AppStorage(SettingsViewModel.TakeSort.defaultsKey) private var takeSortRaw: String = SettingsViewModel.TakeSort.default.rawValue
    @AppStorage(SettingsViewModel.TimelineArrangement.defaultsKey) private var arrangementRaw: String = SettingsViewModel.TimelineArrangement.default.rawValue
    @AppStorage(SettingsViewModel.TakePreview.defaultsKey) private var takePreviewRaw: String = SettingsViewModel.TakePreview.default.rawValue
    @AppStorage(SettingsViewModel.CreationStamp.defaultsKey) private var creationStampRaw: String = SettingsViewModel.CreationStamp.default.rawValue
    @AppStorage(SettingsViewModel.AutoCleanup.defaultsKey) private var autoCleanupRaw: String = SettingsViewModel.AutoCleanup.default.rawValue
    @AppStorage(SettingsViewModel.DefaultReminderHours.defaultsKey) private var defaultReminderHoursRaw: String = SettingsViewModel.DefaultReminderHours.default.rawValue
    @AppStorage(SettingsViewModel.SnoozeDuration.defaultsKey) private var snoozeDurationRaw: String = SettingsViewModel.SnoozeDuration.default.rawValue
    @AppStorage(SettingsViewModel.FollowUpReminders.defaultsKey) private var followUpRemindersOn: Bool = SettingsViewModel.FollowUpReminders.default
    @AppStorage(SettingsViewModel.ConfirmBeforeDelete.defaultsKey) private var confirmBeforeDeleteOn: Bool = SettingsViewModel.ConfirmBeforeDelete.default
    @AppStorage(SpotlightExposure.defaultsKey) private var spotlightExposureRaw: String = SpotlightExposure.default.rawValue
    @AppStorage(WritingToolsBehaviour.defaultsKey) private var writingToolsRaw: String = WritingToolsBehaviour.default.rawValue

    @State private var vm = SettingsViewModel()
    /// The phone's Light or Dark. Read from the WINDOW SCENE — not
    /// `UITraitCollection.current`, which carries this view's own (stale) override and
    /// would keep System stuck on the previously-forced scheme (owner 2026-06-19).
    @State private var deviceScheme = DeviceSchemeReader.current
    /// The icon on the Home Screen, read from iOS when Settings opens (`AppIconChoice`).
    @State private var appIcon: CatchlightScene = AppIconChoice.current
    /// The Import-result message; non-nil presents the confirmation alert (owner 2026-06-22).
    @State private var importResultMessage: String?
    /// Set when an export couldn't read the Takes, so nothing was exported.
    @State private var exportFailedMessage: String?
    /// Presents the Notice History sheet — a SHIPPING feature, so this
    /// must live outside the `#if DEBUG` block (it was declared inside it, which
    /// compiled in Debug but broke every Release/Archive build — 2026-07-01).
    @State private var showNoticeHistory = false
    /// Second-device restore: the destructive warning gate, then the phrase-
    /// entry sheet. Two bools so the warning always precedes entry and each dismisses
    /// independently.
    @State private var showSecondDeviceWarning = false
    @State private var showSecondDeviceEntry: Bool = {
        // DEBUG test seam (V8/T7): present the restore sheet directly under
        // `--uitesting-restore` — Wiring raises Settings, this raises the sheet.
        // The destructive-warning alert gate is a UI affordance, not a data
        // guard: entry itself destroys nothing (the wipe happens on Restore).
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--uitesting-restore")
        #else
        return false
        #endif
    }()
    /// Presents the Files document picker for the offline "Import from a file" path.
    @State private var showFileImporter = false
    /// Confirm gate for the folder "Import notes" path: re-scanning the Import folder
    /// re-imports everything in it, including files imported on a previous run (there is
    /// no per-file "already imported" tracking), so warn before proceeding.
    @State private var showImportConfirm = false

    /// Start over. Three deliberate steps: device-owner auth, an export off-ramp,
    /// then the destructive confirmation.
    ///
    /// 🚨 NOT inside `#if DEBUG`. These were added anchored to the DEBUG reset's own gate and
    /// inherited its conditional, so they compiled in Debug and vanished in Release — caught
    /// by CI's Release job, invisible to every local Debug build. The DEBUG reset that owned
    /// that block is gone; Start over ships.
    @State private var showStartOverExportOffer = false
    @State private var showStartOverConfirm = false
    /// The calm message after a refund request; nil hides the alert.
    @State private var refundMessage: String?
    @State private var isRequestingRefund = false
    /// How far in the list sets the title row: undone so the heading spans the sheet as
    /// Dailies' spans the screen.
    @State private var titleRowInset: CGFloat = 0

    var body: some View {
        NavigationStack {
            List {
                titleRow
                appearanceSection
                remindersSection
                securitySection
                subscriptionSection
                systemSection
                supportSection
            }
            .listStyle(.insetGrouped)
            // Density pass (owner 2026-06-21): let rows sit below the system's
            // ~44pt floor so the 40pt rows aren't padded back up, and pull the
            // inter-section gaps in.
            .environment(\.defaultMinListRowHeight, 40)
            .listSectionSpacing(.compact)
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            // No list margin above the title, so it sits as far below the sheet's top edge
            // as Dailies' title sits below the safe area.
            .contentMargins(.top, 0, for: .scrollContent)
            .coordinateSpace(name: Self.listSpace)
            .background(Color.ckBackground)
            .accessibilityIdentifier("settings-sheet")
            // The "Settings" title scrolls with the list now (owner 2026-06-21) —
            // it lives in `titleRow` instead of a pinned nav bar, so it gets out of
            // the way on scroll. Hide the nav bar entirely (no collapsed inline
            // title left behind).
            .toolbar(.hidden, for: .navigationBar)
        }
        // The sheet owns its colour scheme directly (owner 2026-06-19): an already-
        // presented sheet doesn't reliably re-follow the app-level preferredColorScheme,
        // and crucially won't RELEASE a forced scheme back to `nil` — so System (nil)
        // left the overlay stuck on the last forced scheme. `settingsScheme` resolves
        // System to the phone's own explicit value, so the sheet always gets a concrete
        // scheme and re-themes live in every direction.
        .preferredColorScheme(settingsScheme)
        .background(DeviceSchemeReader(scheme: $deviceScheme))
        .overlay(alignment: .top) {
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                Text(diagnostic).font(.system(size: 8)).accessibilityIdentifier("scheme-diag")
            }
        }
        .presentationDragIndicator(.visible)
        .task {
            #if DEBUG
            // Test seams: open the Privacy phrase or Cloud Storage sheet directly, so a UI
            // test can measure its bottom button without the row gestures.
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--uitesting-phrase") { vm.isPhraseSheetPresented = true }
            if args.contains("--uitesting-cloud-storage") { vm.isCloudStorageSheetPresented = true }
            #endif
            await vm.refreshNotificationStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // Returning from iOS Settings: re-poll in case the user toggled.
                Task { await vm.refreshNotificationStatus() }
            }
        }
        // Sub-screen sheets (Task 3.12). Each presents on its own bool so they
        // never compete with one another and each can be drag-dismissed.
        .sheet(isPresented: $vm.isPhraseSheetPresented) {
            PrivacyPhraseView()
        }
        .sheet(isPresented: $showNoticeHistory) {
            NoticeHistoryView()
        }
        .sheet(isPresented: $vm.isCloudStorageSheetPresented) {
            CloudStorageView()
        }
        .sheet(isPresented: $vm.isAboutSheetPresented) {
            AboutView()
        }
        .sheet(isPresented: $showSecondDeviceEntry) {
            SecondDeviceRestoreView()
        }
        // Second-device warning: the re-key is destructive because an onboarded
        // device already holds Takes under its current key — a new phrase can't decrypt
        // them, so they're removed. Continue only leads to phrase entry; the wipe/re-key
        // happens on Restore there (a bad phrase destroys nothing).
        .alert("Add this device to your account?", isPresented: $showSecondDeviceWarning) {
            Button("Cancel", role: .cancel) {}
            Button("Continue", role: .destructive) { showSecondDeviceEntry = true }
        } message: {
            Text("Enter your Privacy phrase to bring your Takes onto this device. Any Takes stored only on this device will be removed. To keep a copy first, cancel and use Export Takes (Markdown), or make sure they're already in your cloud folder.")
        }
        // Offline "Import from a file": pick any exported file from Files.
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: Self.importableFileTypes,
                      allowsMultipleSelection: true) { result in
            importFromFile(result)
        }
        // Import result (owner 2026-06-22) — immediate feedback while Settings is open
        // (the summary Take lands behind the sheet), and stops an accidental re-tap.
        .alert("Import", isPresented: importAlertPresented) {
            Button("OK", role: .cancel) { importResultMessage = nil }
        } message: {
            Text(importResultMessage ?? "")
        }
        .alert("Export", isPresented: exportFailedAlertPresented) {
            Button("OK", role: .cancel) { exportFailedMessage = nil }
        } message: {
            Text(exportFailedMessage ?? "")
        }
        // Folder "Import notes" re-scans the whole Import folder, so re-imports anything
        // still in it that was imported before. Warn, then import only on Proceed.
        .alert("Import notes", isPresented: $showImportConfirm) {
            Button("Proceed") { importNotes() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Any items in the folder, that have previously been imported, will be imported again.")
        }
    }

    /// Gate on the device owner before anything destructive is even offered.
    ///
    /// `.deviceOwnerAuthentication` accepts biometry OR the passcode, so a user without Face
    /// ID is not locked out of recovering their own account. It deliberately does NOT go
    /// through `MasterKeyKeychain.retrieve()`, which is the app's usual prompt: that would
    /// tie permission to erase to the readability of the very key being erased.
    ///
    /// A device with NO passcode cannot evaluate the policy at all. Erasing is then still
    /// reachable — the two confirmations below are the guard — because refusing would strand
    /// exactly the user this feature exists for.
    private func beginStartOver() {
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Cancel")
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            showStartOverExportOffer = true
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: String(localized: "Confirm it's you before erasing this device.")) { success, _ in
            guard success else { return }
            DispatchQueue.main.async { showStartOverExportOffer = true }
        }
    }

    /// Dismiss FIRST: `AppModel.startOver()` flips `RootView` to its terminal screen, and this
    /// sheet is presented over it, so wiping while it is still up leaves the sheet floating
    /// over a screen that no longer has anything behind it. Mirrors the paywall hand-off.
    private func performStartOver() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            app.startOver()
        }
    }

    // MARK: - Title (scrolls with the list)

    private static let listSpace = "settings-list"
    /// The space the title row keeps under the heading.
    static let titleRowBottomInset: CGFloat = 10

    /// The "Settings" heading as a scrolling list row (owner 2026-06-21) — clear
    /// background, no section chrome, so it reads as a title and scrolls away.
    /// Drawn as the Dailies title but centred, as on every sheet (owner 2026-11-12), at Dailies'
    /// top gap.
    private var titleRow: some View {
        PageHeading("Settings", centred: true)
            .padding(.horizontal, -titleRowInset)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.listSpace)).minX } action: {
                titleRowInset = max(0, $0)
            }
            .listRowBackground(Color.clear)
            // 10 here and the 6 above the section label make the 16 under the heading every sheet keeps.
            .listRowInsets(EdgeInsets(top: CatchlightLayout.pageHeadingTopGap, leading: 0,
                                      bottom: Self.titleRowBottomInset, trailing: 0))
            .listRowSeparator(.hidden)
            .accessibilityLabel("Settings")
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            // Mode picker — menu dropdown, matching Lock after / Snooze etc. so the
            // whole sheet is one consistent control language (owner 2026-06-21).
            menuPickerRow(icon: "circle.lefthalf.filled",
                          label: "Mode",
                          accessibilityLabel: "Appearance mode",
                          selectionLabel: appearanceBinding.wrappedValue.label) {
                Picker("Appearance mode", selection: appearanceBinding) {
                    ForEach(SettingsViewModel.AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }

            // Colour Scene, straight under Mode: the names only, applied the moment one
            // is chosen.
            menuPickerRow(icon: "paintpalette",
                          label: "Scene",
                          accessibilityLabel: "Scene",
                          selectionLabel: sceneBinding.wrappedValue.name) {
                Picker("Scene", selection: sceneBinding) {
                    ForEach(CatchlightScene.allCases) { scene in
                        Text(scene.name).tag(scene)
                    }
                }
            }

            // App icon, straight under Scene and apart from it: one icon per Scene, by name.
            menuPickerRow(icon: "app",
                          label: "App icon",
                          accessibilityLabel: "App icon",
                          selectionLabel: appIcon.name) {
                Picker("App icon", selection: appIconBinding) {
                    ForEach(CatchlightScene.allCases) { scene in
                        Text(scene.name).tag(scene)
                    }
                }
            }

            // Timeline density — the gap between Takes on Dailies (owner 2026-06-16).
            menuPickerRow(icon: "arrow.up.and.down.text.horizontal",
                          label: "View",
                          accessibilityLabel: "Take spacing",
                          selectionLabel: takeSpacingBinding.wrappedValue.label) {
                Picker("View", selection: takeSpacingBinding) {
                    ForEach(SettingsViewModel.TakeSpacing.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Take preview length — how much of a collapsed Take's body shows on the
            // timeline (owner 2026-06-16). Independent of "View" density; the reminder
            // time label always shows regardless. Ordered before Order (owner: Mode,
            // Scene, View, Preview, Order).
            menuPickerRow(icon: "text.alignleft",
                          label: "Preview",
                          accessibilityLabel: "Take preview length",
                          selectionLabel: takePreviewBinding.wrappedValue.label) {
                Picker("Preview", selection: takePreviewBinding) {
                    ForEach(SettingsViewModel.TakePreview.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Timeline order — which end of time sits at the top (owner 2026-06-16).
            menuPickerRow(icon: "arrow.up.arrow.down",
                          label: "Order",
                          accessibilityLabel: "Timeline order",
                          selectionLabel: takeSortBinding.wrappedValue.label) {
                Picker("Order", selection: takeSortBinding) {
                    ForEach(SettingsViewModel.TakeSort.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Timeline arrangement — Date or Manual (owner 2026-08-14). Sits
            // directly under Order because the two read together: Order still says which
            // end is "now" while Manual is on, and that is what decides where a newly
            // created Take lands in a hand-arranged timeline.
            menuPickerRow(icon: "hand.draw",
                          label: "Arrangement",
                          accessibilityLabel: "Timeline arrangement",
                          selectionLabel: arrangementBinding.wrappedValue.label) {
                Picker("Arrangement", selection: arrangementBinding) {
                    ForEach(SettingsViewModel.TimelineArrangement.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Created-at stamp — Off / In the editor / Always (owner 2026-07-01).
            menuPickerRow(icon: "calendar",
                          label: "Creation date",
                          accessibilityLabel: "Show creation date",
                          selectionLabel: creationStampBinding.wrappedValue.label) {
                Picker("Creation date", selection: creationStampBinding) {
                    ForEach(SettingsViewModel.CreationStamp.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }
        } header: {
            sectionHeader("Appearance")
        }
    }

    /// Shared row for a menu-style `Picker`. Uses the app-wide `SelectorRow` as the
    /// menu's label (owner 2026-06-29 standardisation) so the Settings pickers and the
    /// reminder Quick Set share ONE selector look + 44pt height. The chooser is the
    /// passed `picker()`, presented inside a `Menu`; the value shows in the row.
    /// `accessibilityValue` is what VoiceOver says for the value when it differs from
    /// the text shown (the snooze row's "15 mins" is spoken "15 minutes"); it defaults to
    /// `selectionLabel`.
    private func menuPickerRow<P: View>(icon: String,
                                        label: LocalizedStringKey,
                                        accessibilityLabel: LocalizedStringKey,
                                        selectionLabel: String,
                                        accessibilityValue: String? = nil,
                                        @ViewBuilder picker: () -> P) -> some View {
        Menu {
            picker().labelsHidden()
        } label: {
            SelectorRow(icon: icon, label: label, value: selectionLabel)
        }
        .tint(Color.ckTextSecondary)
        .listRowBackground(Color.ckSurface)
        .accessibilityElement(children: .combine)
        // V16 (audit 2026-08): the selection used to be welded into the LABEL, so a
        // picker's name and its current setting were one string. VoiceOver re-reads
        // only the VALUE when a control changes, so a welded label announced nothing
        // on change and the row read as a different control each time. This helper
        // serves every menu picker in Settings, so the split fixes all of them at
        // once — matching `cloudStorageRow`, which already did it this way.
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? selectionLabel)
    }

    private var diagnostic: String {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
            .map { "\($0.traitCollection.userInterfaceStyle.rawValue)/\($0.overrideUserInterfaceStyle.rawValue)" }
        return "DIAG scene=\(scenes.map { $0.traitCollection.userInterfaceStyle.rawValue })"
            + " screen=\(UIScreen.main.traitCollection.userInterfaceStyle.rawValue)"
            + " windows(style/override)=\(windows)"
            + " state=\(deviceScheme == .dark ? "dark" : "light")"
    }

    /// The scheme to FORCE on the Settings sheet. Night/Daylight map directly; System
    /// resolves to the phone's own scheme, which `DeviceSchemeReader` keeps current.
    private var settingsScheme: ColorScheme? {
        switch SettingsViewModel.AppearanceMode(rawValue: appearanceModeRaw) ?? .system {
        case .night: return .dark
        case .daylight: return .light
        case .system: return deviceScheme
        }
    }

    /// Choosing a Scene stores it and applies it to the window at once (`SceneChoice.select`).
    private var sceneBinding: Binding<CatchlightScene> {
        Binding(
            get: { CatchlightScene(rawValue: sceneRaw) ?? .default },
            set: { SettingsViewModel.SceneChoice.select($0) }
        )
    }

    /// Choosing an App icon asks iOS to switch, and the row follows once iOS has.
    private var appIconBinding: Binding<CatchlightScene> {
        Binding(
            get: { appIcon },
            set: { scene in
                Task { if await AppIconChoice.select(scene) { appIcon = scene } }
            }
        )
    }

    private var appearanceBinding: Binding<SettingsViewModel.AppearanceMode> {
        Binding(
            get: { SettingsViewModel.AppearanceMode(rawValue: appearanceModeRaw) ?? .system },
            set: { appearanceModeRaw = $0.rawValue }
        )
    }

    private var takeSpacingBinding: Binding<SettingsViewModel.TakeSpacing> {
        Binding(
            get: { SettingsViewModel.TakeSpacing(rawValue: takeSpacingRaw) ?? .default },
            set: { takeSpacingRaw = $0.rawValue }
        )
    }

    private var takePreviewBinding: Binding<SettingsViewModel.TakePreview> {
        Binding(
            get: { SettingsViewModel.TakePreview(rawValue: takePreviewRaw) ?? .default },
            set: { takePreviewRaw = $0.rawValue }
        )
    }

    private var takeSortBinding: Binding<SettingsViewModel.TakeSort> {
        Binding(
            get: { SettingsViewModel.TakeSort(rawValue: takeSortRaw) ?? .default },
            set: { takeSortRaw = $0.rawValue }
        )
    }

    private var arrangementBinding: Binding<SettingsViewModel.TimelineArrangement> {
        Binding(
            get: { SettingsViewModel.TimelineArrangement(rawValue: arrangementRaw) ?? .default },
            set: { arrangementRaw = $0.rawValue }
        )
    }

    private var creationStampBinding: Binding<SettingsViewModel.CreationStamp> {
        Binding(
            get: { SettingsViewModel.CreationStamp(rawValue: creationStampRaw) ?? .default },
            set: { creationStampRaw = $0.rawValue }
        )
    }

    private var autoCleanupBinding: Binding<SettingsViewModel.AutoCleanup> {
        Binding(
            get: { SettingsViewModel.AutoCleanup(rawValue: autoCleanupRaw) ?? .default },
            set: { autoCleanupRaw = $0.rawValue }
        )
    }

    // MARK: - Security

    // MARK: - Reminders

    private var remindersSection: some View {
        Section {
            // How many hours ahead a freshly-added reminder opens to (owner 2026-06-18).
            // `FocusRowView.defaultReminderDate` reads the same key.
            menuPickerRow(icon: "clock",
                          label: "Default timing",
                          accessibilityLabel: "Default reminder timing",
                          selectionLabel: defaultReminderHoursBinding.wrappedValue.label) {
                Picker("Default timing", selection: defaultReminderHoursBinding) {
                    ForEach(SettingsViewModel.DefaultReminderHours.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Snooze duration — how long the reminder notification's "Snooze" pull-down
            // action defers by (owner 2026-06-20). Read by `NotificationPresenter` from
            // this preference (works while locked, when the encrypted store doesn't).
            menuPickerRow(icon: "zzz",
                          label: "Snooze duration",
                          accessibilityLabel: "Snooze duration",
                          selectionLabel: snoozeDurationBinding.wrappedValue.label,
                          accessibilityValue: snoozeDurationBinding.wrappedValue.spokenLabel) {
                Picker("Snooze", selection: snoozeDurationBinding) {
                    ForEach(SettingsViewModel.SnoozeDuration.allCases) { option in
                        Text(option.label)
                            .accessibilityLabel(option.spokenLabel)
                            .tag(option)
                    }
                }
            }

            // Follow-up reminders (owner 2026-06-28): when on, a fired reminder you don't
            // act on re-nudges at the Snooze interval until you mark it done. Default on.
            Toggle(isOn: $followUpRemindersOn) {
                HStack(spacing: 14) {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(Color.ckAccent)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Follow-up reminders")
                            .sheetRow()
                            .foregroundStyle(Color.ckTextPrimary)
                        Text("Re-nudge until you mark it done")
                            .sheetSmall()
                            .foregroundStyle(Color.ckTextSecondary)
                    }
                }
            }
            .toggleStyle(FlatToggleStyle())
            .frame(minHeight: 52)
            .listRowBackground(Color.ckSurface)
            .accessibilityIdentifier("follow-up-reminders-toggle")
            .accessibilityHint("When on, a reminder you don't act on nudges again until you mark it done.")
        } header: {
            sectionHeader("Reminders")
        }
    }

    private var defaultReminderHoursBinding: Binding<SettingsViewModel.DefaultReminderHours> {
        Binding(
            get: { SettingsViewModel.DefaultReminderHours(rawValue: defaultReminderHoursRaw) ?? .default },
            set: { defaultReminderHoursRaw = $0.rawValue }
        )
    }

    private var snoozeDurationBinding: Binding<SettingsViewModel.SnoozeDuration> {
        Binding(
            get: { SettingsViewModel.SnoozeDuration(rawValue: snoozeDurationRaw) ?? .default },
            set: {
                snoozeDurationRaw = $0.rawValue
                // Refresh the banner action's "Snooze for …" label to match the new default.
                NotificationPresenter.registerReminderCategory()
            }
        )
    }

    private var securitySection: some View {
        Section {
            // Lock after — the background grace window before a return re-locks.
            // The app ALWAYS locks on cold launch and when the phone locks
            // while Catchlight is in front; this only governs the in-background grace.
            menuPickerRow(icon: "lock",
                          label: "Lock after",
                          accessibilityLabel: "Lock after",
                          selectionLabel: lockAfterBinding.wrappedValue.label) {
                Picker("Lock after", selection: lockAfterBinding) {
                    ForEach(SettingsViewModel.LockAfter.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Auto-delete — data minimisation (owner 2026-06-19: lives under Security,
            // since trimming finished data you no longer need limits your exposure).
            // The user decides the window ([[catchlight-user-decides-principle]]); only
            // done, note-free Takes are ever eligible (see Take.isAutoCleanupEligible).
            menuPickerRow(icon: "trash",
                          label: "Auto-delete (exc. notes)",
                          accessibilityLabel: "Auto-delete completed Takes, excluding notes",
                          selectionLabel: autoCleanupBinding.wrappedValue.label) {
                Picker("Auto-delete", selection: autoCleanupBinding) {
                    ForEach(SettingsViewModel.AutoCleanup.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }

            // Confirm before deleting (owner 2026-08-16) — sits under Auto-Delete because
            // the two are the section's pair about LOSING Takes: one trims them on a
            // timer, this one guards the manual delete. On by default; a delete cannot
            // be undone.
            Toggle(isOn: $confirmBeforeDeleteOn) {
                HStack(spacing: 14) {
                    // The alert glyph: this row decides whether that alert appears at all.
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(Color.ckAccent)
                        .frame(width: 26)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Confirm before deleting")
                            .sheetRow()
                            .foregroundStyle(Color.ckTextPrimary)
                        Text("A deleted Take cannot be recovered")
                            .sheetSmall()
                            .foregroundStyle(Color.ckTextSecondary)
                    }
                }
            }
            .toggleStyle(FlatToggleStyle())
            .frame(minHeight: 52)
            .listRowBackground(Color.ckSurface)
            .accessibilityIdentifier("confirm-before-delete-toggle")
            .accessibilityHint("When on, deleting a Take asks you to confirm first.")

            SettingsRow(icon: "key.horizontal",
                        label: "Privacy phrase",
                        chevron: true,
                        action: { vm.isPhraseSheetPresented = true })
                .accessibilityHint("Double-tap to view your phrase. Face ID or passcode required.")

            // Second device — re-key this device to another account's phrase
            // to pull its Takes from the shared cloud folder. Destructive (it replaces
            // this device's account), so a warning gates entry.
            SettingsRow(icon: "iphone.and.arrow.forward",
                        label: "Second device",
                        chevron: true,
                        action: { showSecondDeviceWarning = true })
                .accessibilityIdentifier("settings-second-device")
                .accessibilityHint("Restore your Takes onto this device from your Privacy phrase.")

            // Spotlight & Siri exposure: how much of each Take iOS may
            // index for system search. Default None; anything past the TYPE label puts
            // decrypted text into the on-device OS index (readable by iOS search + Siri).
            // Sits at the BOTTOM of Security (owner 2026-07-03). The SelectorRow picker
            // and its caption are ONE cell (calm surface — the caption reads as the
            // picker's footnote); mirrors menuPickerRow internals but carries the
            // description. Changing it re-indexes via AppModel.applySpotlightExposure.
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    // Explicit Buttons rather than a Picker so the LOCKED body
                    // levels render greyed + non-selectable (owner 2026-07-24;
                    // see `SpotlightExposure.isSelectable` for why). A Picker
                    // can't disable individual options.
                    ForEach(SpotlightExposure.allCases) { option in
                        Button {
                            spotlightExposureBinding.wrappedValue = option
                        } label: {
                            if option == spotlightExposureBinding.wrappedValue {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                        .disabled(!option.isSelectable)
                    }
                } label: {
                    SelectorRow(icon: "magnifyingglass",
                                label: "Spotlight & Siri",
                                value: spotlightExposureBinding.wrappedValue.label)
                }
                .tint(Color.ckTextSecondary)
                .accessibilityElement(children: .combine)
                // V16: hand-rolled Menu rather than `menuPickerRow`, so it needs the
                // same label/value split applied at the helper.
                .accessibilityLabel("Spotlight and Siri indexing")
                .accessibilityValue(spotlightExposureBinding.wrappedValue.label)

                Text("On-device search only. Considus can never read your Takes. Text levels are greyed out by an iOS limitation.")
                    .sheetSmall()
                    .foregroundStyle(Color.ckTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("spotlight-exposure-description")
            }
            .listRowBackground(Color.ckSurface)

            // Writing Tools. The direct sibling of the selector above:
            // same section, same shape, private option as the default.
            //
            // 🚨 This was never a feature anyone added. The editor is a plain
            // `UITextView` with `writingToolsBehavior` unset, so iOS applied
            // `.complete` by inheritance and a Take could be sent to Private Cloud
            // Compute. Found only because a published paper claimed three things
            // cross the encryption boundary and "nothing else does" — the count had
            // been re-derived from the paths the APP opens, and missed the one the
            // OS opens on its behalf.
            //
            // Off is the default because the app's promise is why people chose it.
            // It is a lever, not a prohibition: the user decides.
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    ForEach(WritingToolsBehaviour.allCases) { option in
                        Button {
                            writingToolsBinding.wrappedValue = option
                        } label: {
                            if option == writingToolsBinding.wrappedValue {
                                Label(option.localizedLabel, systemImage: "checkmark")
                            } else {
                                Text(option.localizedLabel)
                            }
                        }
                    }
                } label: {
                    SelectorRow(icon: "wand.and.sparkles",
                                label: "Writing Tools",
                                value: writingToolsBinding.wrappedValue.localizedLabel)
                }
                .tint(Color.ckTextSecondary)
                .accessibilityElement(children: .combine)
                // V16: the value belongs in `accessibilityValue`, not welded into
                // the label — otherwise changing it announces nothing.
                .accessibilityLabel("Writing Tools")
                .accessibilityValue(writingToolsBinding.wrappedValue.localizedLabel)

                Text("Panel suggests, you accept. Inline rewrites in place. Both send that Take to Apple. Your Privacy phrase never goes.")
                    .sheetSmall()
                    .foregroundStyle(Color.ckTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("writing-tools-description")
            }
            .listRowBackground(Color.ckSurface)
        } header: {
            sectionHeader("Security")
        }
    }

    private var writingToolsBinding: Binding<WritingToolsBehaviour> {
        Binding(
            get: { WritingToolsBehaviour(rawValue: writingToolsRaw) ?? .default },
            set: { writingToolsRaw = $0.rawValue }
        )
    }

    private var lockAfterBinding: Binding<SettingsViewModel.LockAfter> {
        Binding(
            get: { SettingsViewModel.LockAfter(rawValue: lockAfterRaw) ?? .default },
            set: { lockAfterRaw = $0.rawValue }
        )
    }

    private var spotlightExposureBinding: Binding<SpotlightExposure> {
        Binding(
            get: {
                // Clamp exactly like `SpotlightExposure.current(_:)` — a pre-lock
                // body level reads as `.type` (the menu's locked rows can't be
                // selected, so only the clamped value can round-trip).
                let stored = SpotlightExposure(rawValue: spotlightExposureRaw) ?? .default
                return stored.isSelectable ? stored : .type
            },
            set: {
                spotlightExposureRaw = $0.rawValue
                app.applySpotlightExposure($0)
            }
        )
    }

    // MARK: - Sync

    /// The Cloud Storage row — sync now lives under System (owner 2026-06-21),
    /// so this is composed into `systemSection` rather than owning a section.
    private var cloudStorageRow: some View {
        SettingsRow(icon: "icloud",
                    label: "Cloud Storage",
                    chevron: true,
                    action: { vm.isCloudStorageSheetPresented = true }) {
            SettingsDetailLabel(text: cloudStorageDetail)
        }
        .accessibilityIdentifier("settings-cloud-storage")
        .accessibilityHint("Choose where encrypted Takes are stored.")
        .accessibilityValue(cloudStorageDetail)
    }

    /// Whether a cloud sync folder is configured. Gates the folder-based "Import notes"
    /// row (its source folder lives inside the sync folder). Re-reads on re-render, like
    /// `cloudStorageDetail`, so configuring cloud in the sub-sheet reveals the row on
    /// return. `try?` flattens the throwing optional, so this is nil-safe.
    private var hasCloudFolder: Bool {
        (try? Wiring.resolveCloudFolderURL()?.url) != nil
    }

    /// Task 6.13 — Detail label for the Cloud Storage row. Shows the picked
    /// folder's last path component when configured, or "Not configured" when
    /// running in local-only mode. Re-reads on re-render — the sub-sheet's
    /// dismissal re-renders this row, which is what picks up a folder change
    /// (the `scenePhase` handler only refreshes notification status; comment
    /// corrected 2026-07-01).
    private var cloudStorageDetail: String {
        if let url = try? Wiring.resolveCloudFolderURL()?.url, !url.path.isEmpty {
            // Last path component reads better than a deep iCloud path; the
            // sub-sheet shows the full path for users who need to verify it.
            // (User-provided folder name — not localised by definition.)
            return url.lastPathComponent
        }
        return String(localized: "Not configured",
                      comment: "Cloud Storage row detail label when no folder is picked.")
    }

    // MARK: - Subscription (Task 6.20)

    private var subscriptionSection: some View {
        Section {
            SettingsRow(icon: "calendar",
                        label: "Manage subscription",
                        chevron: true,
                        action: {
                            dismiss()
                            // Defer so the Settings sheet finishes dismissing
                            // before the paywall sheet presents.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                ui.isPaywallPresented = true
                            }
                        }) {
                SettingsDetailLabel(text: subscriptionRowDetail)
            }
            .accessibilityHint("View your subscription or restore purchases.")
            SettingsRow(icon: "arrow.uturn.backward.circle",
                        label: "Request a refund",
                        chevron: false,
                        disabled: isRequestingRefund,
                        action: { requestRefund() })
                .accessibilityIdentifier("settings-request-refund")
                .accessibilityHint("Opens Apple's refund request for your subscription.")
        } header: {
            sectionHeader("Subscription")
        }
    }

    private func requestRefund() {
        isRequestingRefund = true
        Task {
            let outcome = await app.subscription.requestRefund()
            isRequestingRefund = false
            refundMessage = Self.refundMessage(for: outcome)
        }
    }

    /// Calm wording per outcome; closing Apple's sheet says nothing.
    static func refundMessage(for outcome: SubscriptionManager.RefundOutcome) -> String? {
        switch outcome {
        case .submitted:
            return String(localized: "Your request was sent to Apple. Apple decides. Expect an update in 24 to 48 hours.")
        case .alreadyRequested:
            return String(localized: "You've already asked Apple to refund this subscription. Apple's update can take 24 to 48 hours.")
        case .noPurchase:
            return String(localized: "You can't request a refund for this subscription. During a free trial, nothing has been charged.")
        case .failed:
            return String(localized: "Couldn't send the request. Please try again, or request a refund at reportaproblem.apple.com.")
        case .cancelled:
            return nil
        }
    }

    private var subscriptionRowDetail: String {
        switch app.subscriptionStatus {
        case .subscribed:
            return String(localized: "Active",
                          comment: "Subscription status — currently subscribed.")
        case .trial:
            return String(localized: "Free trial",
                          comment: "Subscription status — currently in the intro trial.")
        case .lapsed:
            return String(localized: "Inactive",
                          comment: "Subscription status — lapsed, in read-only mode.")
        case .unknown:
            return ""
        }
    }

    // MARK: - System

    private var systemSection: some View {
        Section {
            notificationsRow
            // Sync lives under System now (owner 2026-06-21).
            cloudStorageRow
            // Task 6.22 — always available, regardless of subscription status.
            // Decisions doc §5: "your data is yours, always" must hold even in
            // lapsed read-only mode. Do NOT wrap this in `ensureEntitled`.
            SettingsRow(icon: "square.and.arrow.up",
                        label: "Export Takes",
                        chevron: false,
                        action: { exportTakes() })
                .accessibilityIdentifier("settings-export-takes")
                .accessibilityHint("Export all your Takes as a Markdown file.")
            // Import notes (owner 2026-06-22) — reads .md/.txt from the Import folder
            // inside the configured sync folder; one file = one Take. Shown ONLY when a
            // cloud folder is configured (owner 2026-07-02): the Import folder lives
            // inside the sync folder, so without cloud this row could only ever error —
            // the "Import from a file" picker below is the no-cloud route.
            if hasCloudFolder {
                SettingsRow(icon: "square.and.arrow.down",
                            label: "Import notes",
                            chevron: false,
                            action: {
                                // Import creates Takes, so gate on entitlement first (shows the
                                // paywall if lapsed); then warn that re-scanning the folder
                                // re-imports everything before actually importing.
                                guard app.ensureEntitled() else { return }
                                showImportConfirm = true
                            })
                    .accessibilityIdentifier("settings-import-notes")
                    .accessibilityHint("Import .md, .txt or .rtf files from the Import folder of your sync location as new Takes.")
            }
            // Import from a file — the offline route: pick an exported file from
            // anywhere in Files (On My iPhone, AirDrop, etc.), no cloud folder needed. A
            // Catchlight export splits back into its Takes; a foreign note imports as one.
            SettingsRow(icon: "doc.badge.plus",
                        label: "Import from a file",
                        chevron: false,
                        action: { showFileImporter = true })
                .accessibilityIdentifier("settings-import-file")
                .accessibilityHint("Pick a .md, .txt or .rtf file from Files to import as Takes. No cloud folder needed.")
            SettingsRow(icon: "info.circle",
                        label: "About",
                        chevron: true,
                        action: { vm.isAboutSheetPresented = true }) {
                SettingsDetailLabel(text: aboutString)
            }
            .accessibilityLabel("About. \(aboutString)")
            // Start over lives here rather than in a section of its own (owner
            // 2026-09-04). Kept LAST so the footer below reads as its warning.
            SettingsRow(icon: "arrow.counterclockwise",
                        label: "Start over",
                        chevron: false,
                        action: { beginStartOver() })
                .accessibilityIdentifier("settings-start-over")
                .accessibilityHint("Erases every Take on this device and creates a new Privacy phrase.")
        } header: {
            sectionHeader("System")
        } footer: {
            sectionFooter("Erases every Take here and creates a new Privacy phrase. Cloud copies become unreadable too. Export first, it is the only way back.")
        }
        .confirmationDialog("Export your Takes?",
                            isPresented: $showStartOverExportOffer,
                            titleVisibility: .visible) {
            Button("Export Takes") { exportTakes() }
            Button("Erase. Takes exported", role: .destructive) { showStartOverConfirm = true }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Export Takes now. This is the only way to preserve them. This will make cloud copies unreadable.")
        }
        .alert("Request a refund", isPresented: Binding(get: { refundMessage != nil },
                                                        set: { if !$0 { refundMessage = nil } })) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(refundMessage ?? "")
        }
        .alert("Erase everything on this device?", isPresented: $showStartOverConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Erase everything", role: .destructive) { performStartOver() }
        } message: {
            Text("This deletes every Take on this device and the Privacy phrase that unlocks them. Takes in your cloud folder will be unreadable. This cannot be undone.")
        }
    }

    // MARK: - Support

    /// Its own section below System (owner 2026-06-21). With no analytics or crash
    /// reporting, the prefilled web report form + the diagnostics export are our
    /// only inbound signal.
    private var supportSection: some View {
        Section {
            SettingsRow(icon: "ladybug",
                        label: "Report an issue",
                        chevron: false,
                        action: { reportAnIssue() })
                .accessibilityIdentifier("settings-report-issue")
                .accessibilityHint("Opens the Catchlight report form, prefilled with your app and iOS version.")

            // Notice History: the recent sync / storage / conflict / quarantine
            // notices, so an auto-dismissed banner isn't lost.
            SettingsRow(icon: "list.bullet.rectangle",
                        label: "Notice History",
                        chevron: true,
                        action: { showNoticeHistory = true })
                .accessibilityIdentifier("settings-notice-history")
                .accessibilityHint("Recent sync, storage and conflict notices.")

            // Export diagnostics: a content-free plain-text log to attach to a report.
            SettingsRow(icon: "square.and.arrow.up",
                        label: "Export diagnostics",
                        chevron: false,
                        action: { ExportCoordinator.presentDiagnostics(DiagnosticsLog.shared.exportText()) })
                .accessibilityIdentifier("settings-export-diagnostics")
                .accessibilityHint("Shares a plain-text diagnostics log to attach to a report.")
        } header: {
            sectionHeader("Support")
        }
    }

    /// Open the web Report-an-issue form (`catchlight.app/support`), pre-filled
    /// with the platform, app version (+build) and iOS version via query params
    /// so the report carries the basics without the user retyping them.
    /// Replaces the old `mailto:` — one web form is the single cross-platform
    /// intake. The form lets the user optionally attach the content-free
    /// diagnostics export (the "Export diagnostics" row below, which the form
    /// also points to). No Take content is ever sent. If the URL can't be built
    /// (it always can) we simply no-op.
    @MainActor
    private func reportAnIssue() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let appValue = build.isEmpty ? version : "\(version) (\(build))"
        var components = URLComponents(string: "https://catchlight.app/support/")
        components?.queryItems = [
            URLQueryItem(name: "platform", value: "iOS"),
            URLQueryItem(name: "app", value: appValue),
            URLQueryItem(name: "os", value: UIDevice.current.systemVersion),
        ]
        guard let url = components?.url else { return }
        UIApplication.shared.open(url)
    }

    @MainActor
    private func exportTakes() {
        // Reads through the live DailiesViewModel's store so the export reflects
        // whatever the user can see in the timeline (one store, one source of
        // truth). `allTakes()` already returns `createdAt` ascending; the
        // exporter re-sorts defensively. Markdown only (owner 2026-07-02). A store that
        // can't be read exports nothing and says so here, over Settings, where the
        // timeline's strip can't be seen.
        guard let takes = app.dailiesVM.takesForExport() else {
            // Said here once, so the timeline doesn't repeat it after Settings closes.
            exportFailedMessage = Notice.exportFailed.message
            if app.dailiesVM.lastError == exportFailedMessage { app.dailiesVM.clearError() }
            return
        }
        ExportCoordinator.presentShareSheet(takes: takes)
    }

    private var exportFailedAlertPresented: Binding<Bool> {
        Binding(get: { exportFailedMessage != nil },
                set: { if !$0 { exportFailedMessage = nil } })
    }

    private var importAlertPresented: Binding<Bool> {
        Binding(get: { importResultMessage != nil },
                set: { if !$0 { importResultMessage = nil } })
    }

    /// Import the Import folder's `.md`/`.txt` files as new Takes (owner 2026-06-22).
    /// One file = one Take; on success a summary Take is also created. Requires a
    /// configured sync folder (the Import folder lives inside it).
    @MainActor
    private func importNotes() {
        // Import CREATES Takes, so it sits behind the subscription like every
        // other create/edit surface (owner decision 2026-07-01 — Export stays
        // free by design: users can always get their data OUT, but a lapsed
        // read-only user must not mint unlimited new Takes via the Import folder).
        guard app.ensureEntitled() else { return }
        guard let folder = ImportCoordinator.syncImportFolder() else {
            importResultMessage = String(localized: "Set up Cloud Storage first. The Import folder lives inside your sync folder.")
            return
        }
        defer { folder.stopAccess() }

        // Distinguish "couldn't read the folder" from "read it, found nothing"
        // (2026-07-01) — the old `try?` flattened an unreadable folder into the
        // misleading "no files found" message.
        let outcome: ImportCoordinator.Outcome
        do {
            outcome = try ImportCoordinator.parseFolder(folder.url)
        } catch {
            importResultMessage = String(localized: "The Import folder couldn't be read. Check your cloud folder in Settings → Cloud Storage and try again.")
            return
        }
        let imported = app.dailiesVM.importTakes(outcome.takes)

        guard imported > 0 else {
            importResultMessage = String(localized: "No recognised markdown or text files found in the Import folder.")
            return
        }
        announceImport(imported)
    }

    /// File types the offline picker accepts — Markdown, plain text, and RTF.
    private static let importableFileTypes: [UTType] = {
        var types: [UTType] = [.plainText, .text, .rtf]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let markdown = UTType(filenameExtension: "markdown") { types.append(markdown) }
        return types
    }()

    /// Import one or more files picked from Files (offline path). No cloud folder
    /// needed — a Catchlight export splits into its Takes; each foreign note imports as
    /// one, so picking several separate note files yields one Take per file.
    @MainActor
    private func importFromFile(_ result: Result<[URL], Error>) {
        guard app.ensureEntitled() else { return }
        guard case .success(let urls) = result, !urls.isEmpty else {
            if case .failure = result {
                importResultMessage = String(localized: "Couldn't open those files. Please try again.")
            }
            return
        }
        let takes = urls.flatMap { ImportCoordinator.parseSingleFile($0) }
        let imported = app.dailiesVM.importTakes(takes)
        guard imported > 0 else {
            importResultMessage = String(localized: "No notes to import from your selection.")
            return
        }
        announceImport(imported)
    }

    /// Success feedback shared by both import paths: the alert while Settings is open,
    /// plus a terse summary Take dated now so a record lands at the recent end of the
    /// timeline (owner 2026-06-22).
    @MainActor
    private func announceImport(_ imported: Int) {
        // One key per message, with the count as a plural variation in the catalog,
        // because "1 Take / 2 Takes" is English grammar and other languages have more forms.
        importResultMessage = String(localized: "Import successful. \(imported) Takes added to your timeline.")
        app.dailiesVM.importTakes([
            Take(createdAt: Date(), modifiedAt: Date(),
                 blocks: [.textLine(String(localized: "Import successful. \(imported) Takes added."))], isNote: true)
        ])
    }

    private var aboutString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let suffix = build.isEmpty ? "" : " (\(build))"
        return "Catchlight \(version)\(suffix)"
    }

    // MARK: - Notifications row (fully functional)

    @ViewBuilder
    private var notificationsRow: some View {
        switch vm.notificationStatus {
        case .authorized, .provisional, .ephemeral:
            notificationsRowAuthorised
        case .denied:
            notificationsRowDenied
        case .notDetermined:
            notificationsRowNotDetermined
        @unknown default:
            notificationsRowNotDetermined
        }
    }

    private var notificationsRowAuthorised: some View {
        // `bell.badge` (not plain `bell`) so this matches the Follow-up reminders row's
        // dotted bell — one bell language across the two reminder rows (owner 2026-06-29).
        SettingsRow(icon: "bell.badge", label: "Notifications") {
            HStack(spacing: 6) {
                // Enabled: a filled dot in the Scene's action colour (owner 2026-11-12).
                Circle()
                    .fill(Color.ckAdd)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text("Enabled")
                    .ckBody(.regular, size: 15, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Notifications enabled")
        }
    }

    private var notificationsRowDenied: some View {
        SettingsRow(icon: "bell.slash",
                    label: "Notifications",
                    chevron: true,
                    action: { openSystemSettings() }) {
            HStack(spacing: 6) {
                // Disabled: an empty ring in the Scene's muted colour, the same 8pt across as the
                // Enabled dot, so fill against ring tells them apart without colour (owner 2026-11-12).
                Circle()
                    .strokeBorder(Color.ckTextSecondary, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text("Disabled")
                    .ckBody(.regular, size: 15, relativeTo: .subheadline)
                    .foregroundStyle(Color.ckTextSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Notifications disabled. Opens iOS Settings.")
        }
    }

    private var notificationsRowNotDetermined: some View {
        SettingsRow(icon: "bell.badge",
                    label: "Notifications",
                    action: { Task { await vm.requestNotificationPermission() } }) {
            if vm.notificationStatusLoading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Requesting notification permission")
            } else {
                SettingsDetailLabel(text: String(localized: "Enable"))
            }
        }
    }

    @MainActor
    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Section headers

    /// The explanatory line under a section. Same family as `sectionHeader`, but sentence
    /// case and wrapping — it carries a warning, not a label.
    private func sectionFooter(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .sheetSmall()
            .foregroundStyle(Color.ckTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 4)
            .padding(.top, 6)
    }

    private func sectionHeader(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .sheetSectionLabel()
            .padding(.leading, 4)
            .padding(.top, 6)
    }
}

/// Keeps `scheme` on the phone's Light or Dark while its host is on screen. A redraw cannot be
/// relied on for this: nothing in Settings changes when the phone switches. It watches the window
/// scene, because the window and the sheet carry a forced scheme and the scene does not.
private struct DeviceSchemeReader: UIViewRepresentable {
    @Binding var scheme: ColorScheme

    /// The value to start with, before the probe is on screen.
    static var current: ColorScheme {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        return scene?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.report = { scheme = $0 }
    }

    final class Probe: UIView {
        var report: ((ColorScheme) -> Void)?
        private weak var watched: UIWindowScene?
        private var registration: (any UITraitChangeRegistration)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let registration { watched?.unregisterForTraitChanges(registration) }
            registration = nil
            watched = window?.windowScene
            registration = watched?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.send(scene.traitCollection.userInterfaceStyle)
            }
            // The phone may have switched between the first read and now.
            if let style = watched?.traitCollection.userInterfaceStyle { send(style) }
        }

        /// A turn later: this can arrive during a SwiftUI update, when state must not change.
        private func send(_ style: UIUserInterfaceStyle) {
            Task { @MainActor [weak self] in
                self?.report?(style == .dark ? .dark : .light)
            }
        }
    }
}

#Preview("Settings — Night") {
    Color.ckBackground
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) { SettingsView() }
        .preferredColorScheme(.dark)
}

#Preview("Settings — Daylight") {
    Color.ckBackground
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) { SettingsView() }
        .preferredColorScheme(.light)
}
