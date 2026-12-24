//
//  OnboardingView.swift
//  Catchlight (iOS app target) — Phase 6 UI
//
//  Six-screen onboarding (UX Session Decisions v2.5 §15):
//    1. welcome → 2. storageChoice → (3. localWarning) → 4. reveal → 5. confirm → 6. complete
//  All copy in this file is the locked spec text — do not paraphrase.
//  Copy source of truth: the 2026-06-12 owner revision — HiFi v1.7
//  (internal v1.11.1 changelog) — which supersedes UX §15 where they differ.
//

import SwiftUI
import UIKit
import CatchlightCore

/// The fixed gap below the brand mark at which EVERY onboarding hero line (the
/// Archivo heading or, on the splash, the tagline) sits, so they land at
/// the same Y on every screen the brand mark appears: splash · Welcome · Storage ·
/// Local warning · Reveal · Confirm · Complete (owner 2026-06-16). Without this the
/// flexible spacers pushed each heading down by an amount that depended on the
/// content below it, so they drifted apart.
private let introHeroTopGap: CGFloat = CatchlightLayout.introHeroTopGap

/// The side inset of a step's content. The point cards on "A few things worth knowing" go out or
/// in from it to the Take cards' margin.
private let stepContentInset: CGFloat = 24

struct OnboardingView: View {
    @Environment(OnboardingViewModel.self) private var vm
    @Environment(\.dynamicTypeSize) private var dynamicSize

    var body: some View {
        // Step changes CROSSFADE the whole content layer (owner motion rule
        // 2026-06-12: the app-wide heading-crossfade extended to onboarding —
        // DS §10 fade duration; nothing snaps). Persistent chrome (the
        // background, the dock-geometry button row position) holds steady;
        // within-step changes (error line, slot fills) animate individually.
        ZStack(alignment: .top) {
            stepView
                .id(vm.step)
                .transition(.opacity)

            // The brand mark is HOISTED out of the per-step crossfade (owner
            // 2026-06-16): drawn once, it stays mounted across every brand-mark
            // step, so it never fades/flashes when the text swaps — only the words
            // and buttons crossfade beneath it. Each step reserves its space with a
            // hidden copy. It fades only when entering/leaving the chapter (i.e. the
            // Failure step, which has no mark).
            if showsBrandMark {
                IntroBrandMark()
                    // On the colour field the wordmark takes the field's colours, and the
                    // hoisted mark follows the step it sits over.
                    .environment(\.onColourField, vm.step.sitsOnColourField)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: vm.step)
        // Audit §15aj: a step change set NO focus, so VoiceOver kept the cursor at the
        // dead element's screen position and read whatever the next step drew there.
        // The owner heard the TAIL of the previous screen's button as the storage step
        // opened ("starts by partially reading the button from the previous screen";
        // his capture, lines 163-164: focus leaves "Create my Privacy phrase" and lands
        // on the first storage CARD, never the heading).
        //
        // 🚨 It was never a storage-step fault. NO step sets focus, so every one of the
        // eight transitions has this — storage is simply where the previous button's
        // label is long enough to hear. Fixing it per-step would have left seven.
        //
        // `.screenChanged` with a nil argument re-anchors at the TOP of the new screen,
        // which V32 made the page heading. Same call, same reasoning, as the unlock
        // transition in `RootView` — the precedent this follows rather than invents.
        .onChange(of: vm.step) { _, _ in
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Every onboarding step carries the hoisted (fixed) brand mark EXCEPT the Failure
    /// escape-hatch and Restore. Restore draws its own mark inside its ScrollView so the
    /// mark scrolls away as the keyboard rises (owner 2026-07-02); a fixed mark there
    /// would hover over the entry fields.
    ///
    /// Above Large the mark is NOT hoisted (owner 2026-09-04). At those sizes the step
    /// scrolls, and a hoisted mark cannot scroll — so growing text ran underneath it. Each
    /// step's reserve copy becomes the real, scrolling mark instead, up to the largest
    /// non-accessibility size. The owner's reasoning for accepting the crossfade this
    /// reintroduces: the mark's start size and position are identical on every screen, so a
    /// scrolling mark still reads as persistent. From the accessibility sizes up
    /// (`accessibility1`) no onboarding step draws a mark at all (`OnboardingBrandMark`): its
    /// room goes to the content. Below Large nothing scrolls, so the hoisted mark is kept
    /// exactly as it was.
    private var showsBrandMark: Bool {
        if dynamicSize > .large { return false }
        switch vm.step {
        case .failure, .restoreEntry: return false
        default: return true
        }
    }

    @ViewBuilder
    private var stepView: some View {
        switch vm.step {
        case .welcome:        WelcomeStep()
        case .restoreEntry:   RestoreEntryStep()
        case .storageChoice:  StorageChoiceStep()
        case .localWarning:   LocalWarningStep()
        case .reveal:         RevealStep()
        case .confirm:        ConfirmStep()
        case .basics:         BasicsStep(page: .first)
        case .basicsMore:     BasicsStep(page: .second)
        case .complete:       CompleteStep()
        case .failure:        FailureStep()
        }
    }
}

// MARK: - Shared chrome

/// The brand mark on an onboarding step. At the accessibility sizes it is left out: it is
/// decorative, and its room goes to the content. Every step draws it through here, so every step
/// behaves the same.
private struct OnboardingBrandMark: View {
    @Environment(\.dynamicTypeSize) private var dynamicSize

    var body: some View {
        if dynamicSize < .accessibility1 { IntroBrandMark() }
    }
}

/// The gap from the top of a step (or the brand mark) to its heading: the shared set position,
/// or, at the accessibility sizes where there is no mark above it, just clear of the status bar
/// and Dynamic Island (the screen runs full-bleed, so the inset is part of the gap).
private struct HeroGap: View {
    /// The launch splash keeps its mark at every size, so it keeps the set position too.
    var markDrawn = false
    @Environment(\.dynamicTypeSize) private var dynamicSize
    @Environment(\.deviceTopInset) private var deviceTopInset

    var body: some View {
        Color.clear.frame(height: dynamicSize >= .accessibility1 && !markDrawn
                          ? deviceTopInset + 16 : introHeroTopGap)
    }
}

/// A step's heading: Archivo expanded 28, fixed up to the default text size so every heading sits
/// at the same place and size. Above it the heading scales with the text size like the text
/// beneath it, so it never ends up smaller than the point titles under it.
private struct StepHeading: ViewModifier {
    /// The launch splash keeps its lines at the fixed 28 at every size: it is the same two lines
    /// the launch screen shows, and it holds still while the app starts.
    var scalesWithText = true
    @Environment(\.dynamicTypeSize) private var dynamicSize
    @ScaledMetric(relativeTo: .title) private var scaledSize: CGFloat = 28

    func body(content: Content) -> some View {
        let scales = scalesWithText && dynamicSize > .large
        content
            .ckDisplay(size: 28, relativeTo: scales ? .title : nil)
            .lineSpacing(CatchlightFont.tightLeading(size: scales ? scaledSize : 28))
    }
}

private extension View {
    func stepHeading(scalesWithText: Bool = true) -> some View { modifier(StepHeading(scalesWithText: scalesWithText)) }
}

extension OnboardingViewModel.Step {
    /// Welcome and the closing screen sit on the Scene's colour field. Every other step sits on
    /// the ground.
    fileprivate var sitsOnColourField: Bool { self == .welcome || self == .complete }
}

/// The colour of text on a step: the page's own, or the field's on a screen that sits on it.
private struct StepInk: ViewModifier {
    enum Role { case primary, secondary }
    let role: Role
    @Environment(\.onColourField) private var onField

    func body(content: Content) -> some View {
        switch (onField, role) {
        case (true, .primary): content.foregroundStyle(Color.ckOnField)
        case (true, .secondary): content.foregroundStyle(Color.ckFieldMuted)
        case (false, .primary): content.foregroundStyle(Color.ckTextPrimary)
        case (false, .secondary): content.foregroundStyle(Color.ckTextSecondary)
        }
    }
}

private extension View {
    func stepInk(_ role: StepInk.Role) -> some View { modifier(StepInk(role: role)) }
}

/// A text link on a step: the accent on the ground, underlined in the on-field colour on the field.
private struct StepLinkLabel: View {
    let title: LocalizedStringKey
    @Environment(\.onColourField) private var onField

    var body: some View {
        Text(title)
            .ckBody(.medium, size: 15, relativeTo: .body)
            .underline(onField)
            .foregroundStyle(onField ? Color.ckOnField : Color.ckAccent)
    }
}

/// Wraps a step's content with a full-bleed background, edge-padded body, and an
/// optional bottom-pinned button row (above the home indicator). Every step uses
/// this so the layout pattern is consistent and no screen ever clips its button.
private struct StepScaffold<Content: View, Bottom: View>: View {
    /// Whether the step sits on the Scene's colour field instead of the ground.
    var onField: Bool = false
    /// The scrolling layout (above Large) pads its content 16pt top and bottom. The splash sets
    /// the top to 0 so its mark sits exactly where the launch screen and lock screen draw it.
    var padsTop: Bool = true
    @ViewBuilder var content: () -> Content
    @ViewBuilder var bottom: () -> Bottom

    // Above the default text size, wrap the content in a ScrollView so tall onboarding
    // screens (Welcome, Storage Choice, Cloud Reminder) don't clip behind the bottom
    // safe-area inset. At default sizes the Spacer-centred ZStack is preserved so
    // visuals are unchanged. Steps 4-5 already contain their own ScrollView.
    @Environment(\.dynamicTypeSize) private var dynamicSize

    var body: some View {
        // Audit 2026-08, DT6: gate on the SAME threshold as DockPillRow's pill
        // growth (`> .large`) - the old `isAccessibilitySize` gate left xLarge-xxxLarge
        // growing content with no scroll recovery.
        if dynamicSize > .large {
            // DT16: the bottom bar is composed as a SIBLING here, NOT via
            // `.safeAreaInset(edge: .bottom)` as the default-size branch below does.
            //
            // With the inset, ENTERING a step at this size rendered the whole step at
            // near-zero opacity - content laid out at correct on-screen frames, present
            // in the accessibility tree, simply invisible. A VoiceOver user could
            // complete the screen; a sighted user could not see it at all. First-run
            // setup was unusable from the first step above Large.
            //
            // Established by experiment, measuring dark pixels in the content band
            // (336 ghosted vs ~62,000 healthy). REFUTED as causes, each by removing it
            // and re-measuring: `IntroChapterScaffold`'s `.frame(maxHeight: .infinity)`;
            // the `.transition(.opacity)` crossfade; the per-step `.id(vm.step)`
            // identity replacement. Removing the ScrollView fixed it, AND keeping the
            // ScrollView while dropping the inset also fixed it - so the fault is the
            // PAIR, not either alone. `DockPillRow` switches to a taller full-width
            // layout at this same threshold, so two things grow at once.
            //
            // Do NOT "simplify" this back to one shared `.safeAreaInset` for both
            // branches.
            VStack(spacing: 0) {
                ScrollView {
                    content()
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, stepContentInset)
                        .padding(.top, padsTop ? 16 : 0)
                        .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)   // app-wide: no scrollbars (Style Reference)

                // No scaffold padding - DockPillRow carries the dock grid's own paddings.
                bottom()
                    .frame(maxWidth: .infinity)
                    .dockFadeBackground()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((onField ? Color.ckField : Color.ckBackground).ignoresSafeArea())
            .environment(\.onColourField, onField)
            .lightStatusBar(onField)
        } else {
            // A zero minimum height, so the content never sizes the step. Sized by its content, a step
            // that stood taller than the room (the points page, Welcome) pushed the bottom
            // buttons off their place by as much as it overflowed, a different amount on each
            // step. Measured: the same button's top edge sat at 734, 744, 754 and 772 on four steps.
            ZStack {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, stepContentInset)
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .background((onField ? Color.ckField : Color.ckBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                // Background = the dock's soft edge (owner 2026-06-12, HiFi v1.11.5):
                // scrolling content fades out beneath the button zone instead of
                // meeting a hard edge. A step with no buttons (Storage) has no row and no
                // fade: with the content no longer sizing the step, the fade of an empty row
                // covered the whole step (measured: its heading drawn at an eighth of its
                // brightness, and the cards could not be seen).
                if Bottom.self != EmptyView.self {
                    bottom()
                        .frame(maxWidth: .infinity)
                        .dockFadeBackground()
                }
            }
            // After the inset, so the bottom bar reads it too.
            .environment(\.onColourField, onField)
            .lightStatusBar(onField)
        }
    }
}

// MARK: - Intro chapter (shared brand mark)

// `IntroBrandMark` now lives in its own file (IntroBrandMark.swift) so the
// app-entry `LockView` can reuse the exact same mark + position. It is
// drawn ONCE here, hoisted above the per-step crossfade in `OnboardingView`, so it
// never fades between screens; each step reserves its space with a hidden copy and
// only the splash draws its own via `IntroChapterScaffold(drawsBrandMark: true)`.

/// Layout shared by the centred intro screens (Welcome · Storage · Local warning ·
/// Complete) and the launch splash. Places `IntroBrandMark` at the top (the mark
/// carries its own safe-area top inset, so its Y is identical everywhere), then lets
/// each screen fill the region beneath it. Because the mark sits at the same
/// position on every screen, the per-step crossfade in `OnboardingView` leaves it
/// visually static — the surface feels continuous and only the content and buttons
/// change. The denser Reveal/Confirm screens don't use this scaffold (their content
/// scrolls), but they embed the SAME `IntroBrandMark` at the top of their scroll so
/// the mark lines up and the effect carries through the whole happy path (owner
/// 2026-06-15 — the mark now persists Welcome → Complete rather than fading at the
/// privacy-phrase screens). Only the Failure escape-hatch omits the mark.
private struct IntroChapterScaffold<Content: View, Bottom: View>: View {
    /// Whether THIS scaffold paints the brand mark. The splash (RootView) does; the
    /// onboarding steps don't — there the mark is hoisted above the per-step
    /// crossfade in `OnboardingView`, and the scaffold just RESERVES its space with
    /// a hidden copy so the content still sits below it.
    var drawsBrandMark: Bool = false
    /// Whether this step sits on the Scene's colour field (Welcome and the closing screen).
    var onField: Bool = false
    /// The launch splash draws the mark at every text size. Onboarding steps drop it from the
    /// accessibility sizes.
    var keepsMarkAtEverySize: Bool = false
    /// Above Large the hoisted mark stands down (see `OnboardingView.showsBrandMark`), so the
    /// reserve copy here is the only mark. It is visible and scrolls with the content. From
    /// `accessibility1` up an onboarding step draws no mark (`OnboardingBrandMark`); the splash
    /// (`keepsMarkAtEverySize`) keeps it, because the launch screen and the lock screen draw it
    /// at every size and it must not vanish and return on a cold launch.
    @Environment(\.dynamicTypeSize) private var dynamicSize
    @ViewBuilder var content: () -> Content
    @ViewBuilder var bottom: () -> Bottom

    var body: some View {
        StepScaffold(onField: onField, padsTop: !keepsMarkAtEverySize) {
            VStack(spacing: 0) {
                Group {
                    if keepsMarkAtEverySize {
                        IntroBrandMark()
                    } else {
                        OnboardingBrandMark()
                            .opacity(drawsBrandMark || dynamicSize > .large ? 1 : 0)
                    }
                }
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } bottom: {
            bottom()
        }
    }
}

// Onboarding buttons use the shared dock-geometry pills (DockPillRow.swift) —
// owner decision 2026-06-12 (HiFi v1.11.1): a single pill sits exactly over
// the four dock-button slots; pairs split into slots 1+2 / 3+4.

/// A NON-interactive footer styled as a subtle outline dock pill — used on the
/// splash, in the CTA's slot, to carry the copyright (owner 2026-06-16: a pill
/// design, not a button; muted so it reads as a footer rather than a tappable CTA).
private struct SplashFooterPill: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var dynamicSize
    var body: some View {
        Text(text)
            .ckBody(.medium, size: 15, relativeTo: .body)   // button-label style
            .foregroundStyle(Color.ckTextSecondary)
            .lineLimit(1)
            // Round 2 (device, max size): `maxHeight: .infinity` made this a CIRCLE above
            // Large. Below Large `DockPillRow` wraps the row in a fixed 44pt frame so the
            // button could never grow, and the full-width branch above Large sets only a
            // minHeight. A minimum, not a maximum: the button hugs its text. Its corners
            // are a fixed radius, so it never rounds into a pill or a circle.
            // At the default size and below the row gives it the toolbar's height, as it does the
            // Welcome button this crossfades into; above, it hugs its text.
            .frame(maxWidth: .infinity, minHeight: CatchlightLayout.minTouchTarget,
                   maxHeight: dynamicSize > .large ? nil : .infinity)
            .flatEdgePanel(fill: .clear, line: Color.ckOutline)
            .accessibilityElement()
            .accessibilityLabel(text)
    }
}

// MARK: - Screen 1: Welcome

private struct WelcomeStep: View {
    @Environment(OnboardingViewModel.self) private var vm

    var body: some View {
        WelcomeContent(mode: .welcome, onPrimary: { vm.beginStorageChoice() },
                       onSecondary: { TapProbe.log("action"); vm.beginRestore() })
    }
}

/// Shared layout behind BOTH the launch splash and the onboarding Welcome screen
/// (owner 2026-06-14: the splash should look like the first screen with only the
/// text swapped). Both modes use `IntroChapterScaffold`, so the brand mark sits at
/// the same position as on every intro screen; the splash lays out the
/// (invisible) headline / body / button purely to reserve their height. The
/// splash→Welcome crossfade therefore reads as "the brand stays, the words
/// change". Used by `RootView` for the splash (`.splash`, no view model) and by
/// `WelcomeStep` (`.welcome`).
struct WelcomeContent: View {
    enum Mode { case splash, welcome }
    let mode: Mode
    var onPrimary: () -> Void = {}
    /// Welcome only — "I already use Catchlight" (restore an existing phrase).
    var onSecondary: () -> Void = {}

    private var isWelcome: Bool { mode == .welcome }

    var body: some View {
        // The splash (`.splash`, shown by RootView) paints the brand mark itself; the
        // Welcome step (`.welcome`) reserves the space and lets OnboardingView's
        // hoisted, non-fading mark draw it.
        IntroChapterScaffold(drawsBrandMark: !isWelcome, onField: isWelcome,
                             keepsMarkAtEverySize: !isWelcome) {
            VStack(spacing: 0) {
                // Pin the hero line at the shared set position (every brand-mark
                // screen uses `introHeroTopGap`); the body then settles toward the
                // button via the flexible spacer.
                HeroGap(markDrawn: !isWelcome)
                // Primary-text slot. The headline is laid out in BOTH modes (so the
                // slot keeps the same height); the splash hides it and overlays the
                // tagline in its place.
                ZStack {
                    headline.opacity(isWelcome ? 1 : 0)
                    if !isWelcome { tagline }
                }
                Spacer(minLength: 24)
                bodyBlock.opacity(isWelcome ? 1 : 0)
                Spacer().frame(height: 24)
            }
        } bottom: {
            // Welcome shows the CTA; the splash fills the SAME toolbar slot with a
            // non-interactive © footer styled as a subtle outline pill (owner
            // 2026-06-16) — keeps the splash's bottom edge anchored like the others.
            if isWelcome {
                VStack(spacing: 12) {
                    // Secondary path (owner 2026-07-02): adopt an existing identity by
                    // entering its phrase — styled as a link in ckTextObie (the Restore token).
                    Button(action: onSecondary) {
                        StepLinkLabel(title: "I already use Catchlight")
                    }
                    // T3 (audit 2026-08): the sole alternate path on this screen
                    // tapped at its 18pt text line. Inset −13 reaches the 44pt
                    // floor with the drawn text untouched. The pill below wins
                    // its own frame (later sibling, hit-tested first), so the
                    // 1pt overspill into the 12pt gap cannot steal its taps.
                    .contentShape(Rectangle().inset(by: -13))
                    .accessibilityIdentifier("onboarding-restore-link")
                    DockPillRow {
                        DockPill(title: "Create my Privacy phrase", action: onPrimary)
                    }
                }
            } else {
                DockPillRow {
                    SplashFooterPill(text: "© 2026 Considus")
                }
            }
        }
    }

    private var headline: some View {
        Text("You don't need to choose privacy, it's yours and you never have to ask for it.")
            .stepHeading(scalesWithText: isWelcome)
            .stepInk(.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// The brand tagline (same line as the launch-screen composite), shown only on
    /// the splash, occupying the headline slot.
    private var tagline: some View {
        Text("Every thought deserves a moment of clarity.")
            // Fixed 28 to match every onboarding headline (owner 2026-06-29: all
            // intro hero lines are now `displayFixed(28)`, static — so the splash
            // tagline and the Welcome headline it crossfades into are pixel-matched).
            // The secondary colour + italic keep it reading as a tagline.
            .stepHeading(scalesWithText: isWelcome)
            .foregroundStyle(Color.ckTextSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private var bodyBlock: some View {
        VStack(spacing: 16) {
            // One sentence with inline Markdown bold, so a translation can move the
            // emphasis to wherever its own word order puts it.
            EmphasisText("First, we'll create your Privacy phrase: 12 words that are the **ONLY** key to your data.",
                         .light, size: 16, relativeTo: .body)
                .stepInk(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("We never see them, store them, or ask for them. So don't lose them.")
                .ckBody(.light, size: 16, relativeTo: .body)
                .stepInk(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Post-restore: connect the cloud folder (3c)

/// Shown AFTER a restore completes (the account is keyed on this device but the Takes
/// live in the cloud folder). A full onboarding-style screen — brand mark, hero + subtext
/// at the shared positions, and the primary action in the bottom dock with a quiet "Not
/// now" above it — rather than an overlay on the empty Dailies timeline (owner 2026-07-02).
/// Rendered by `RootView` while `AppModel.restoreAwaitingFolder` is set.
struct RestoreFolderView: View {
    @Environment(AppModel.self) private var app
    @State private var pickerPresented = false

    var body: some View {
        IntroChapterScaffold(drawsBrandMark: true) {
            VStack(spacing: 0) {
                HeroGap()
                Text("Welcome back")
                    .stepHeading()
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 24)
                Text("Your account is restored on this device. Connect the cloud folder where your Takes are saved and they'll appear here.")
                    .ckBody(.light, size: 16, relativeTo: .body)
                    .foregroundStyle(Color.ckTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer().frame(height: 24)
            }
        } bottom: {
            VStack(spacing: 12) {
                Button("Not now") { app.restoreAwaitingFolder = false }
                    .ckBody(.medium, size: 15, relativeTo: .body)
                    .foregroundStyle(Color.ckAccent)
                    // T3: same 44pt hit floor as the Welcome link above.
                    .contentShape(Rectangle().inset(by: -13))
                    .accessibilityIdentifier("restore-connect-later")
                DockPillRow {
                    DockPill(title: "Connect cloud folder") { pickerPresented = true }
                }
            }
        }
        .sheet(isPresented: $pickerPresented) {
            FolderPicker { url in _ = app.connectCloudFolder(url) }
                .ignoresSafeArea()
        }
    }
}

// MARK: - Restore: "I already use Catchlight" — enter an existing phrase

private struct RestoreEntryStep: View {
    @Environment(OnboardingViewModel.self) private var vm
    /// Status-bar / Dynamic Island inset (set at the app root) — drives the top fade.
    @Environment(\.deviceTopInset) private var deviceTopInset
    /// Twelve discrete word fields (owner 2026-07-02, option B): explicit positions, sturdy
    /// for a once-a-year action, and no per-word validity signal (correctness is a whole-
    /// phrase check on Restore — matching onboarding's "reveal nothing granular" posture).
    @State private var fields: [String] = Array(repeating: "", count: 12)

    private var words: [String] {
        fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }
    private var filledCount: Int { words.filter { !$0.isEmpty }.count }
    private var ready: Bool { filledCount == 12 }

    /// When a field is focused the Restore/Back pills live in the keyboard's UIKit
    /// accessory bar (docked flush on the keyboard); when it's down they sit in the
    /// bottom dock. `keyboardUp` hides the bottom copy so there's never two rows.
    @State private var keyboardUp = false
    /// Owns the shared keyboard accessory each phrase field vends.
    @State private var bridge = RestoreBarBridge()

    var body: some View {
        StepScaffold {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        // Unlike the other steps, this screen draws its OWN brand mark INSIDE
                        // the scroll (not the hoisted fixed one — `showsBrandMark` excludes
                        // `.restoreEntry`) so it scrolls UP with the hero when the keyboard
                        // rises instead of hovering over the fields (owner 2026-07-02).
                        OnboardingBrandMark()

                        HeroGap()

                        VStack(spacing: 20) {
                            Text("Enter your Privacy phrase")
                                .stepHeading()
                                .foregroundStyle(Color.ckTextPrimary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)

                            // Grid leads directly under the hero — same start position as the
                            // Reveal/Confirm word grids (owner 2026-07-02).
                            PhraseEntryGrid(fields: $fields,
                                            onEdit: { vm.clearRestoreError() },
                                            accessory: bridge.accessory)
                                .padding(.top, 4)

                            VStack(spacing: 8) {
                                Text("The 12 words from your other device, in order.")
                                    .ckBody(.light, size: 16, relativeTo: .body)
                                    .foregroundStyle(Color.ckTextSecondary)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                statusLine
                            }
                            .id("restore-bottom")
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    keyboardUp = true
                    // Pull the subtext / "N of 12" line up above the accessory bar (owner
                    // 2026-07-02) once the keyboard's frame has settled.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("restore-bottom", anchor: .bottom)
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    keyboardUp = false
                }
                .onAppear { wireAccessory() }
                .onChange(of: fields) { _, _ in wireAccessory() }
            }
        } bottom: {
            // Keyboard DOWN → the pills sit in the bottom dock. Keyboard UP → the fields'
            // accessory bar carries them, so hide the bottom copy to avoid two rows.
            if !keyboardUp { pillButtons }
        }
        // A top mask so content scrolled up dissolves before the status bar / Dynamic
        // Island instead of running behind it — mirrors the Dailies heading fade.
        .overlay(alignment: .top) { topFade }
    }

    private var topFade: some View {
        VStack(spacing: 0) {
            // +10 (owner 2026-07-02) drops the whole fade zone down a touch.
            Color.ckBackground.frame(height: deviceTopInset + 10)
            LinearGradient(colors: [Color.ckBackground, Color.ckBackground.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }

    /// Keep the keyboard accessory's actions bound to the CURRENT words and its Restore
    /// button enabled only when all 12 fields are filled. Re-bound on every edit so a tap
    /// submits the latest entry.
    private func wireAccessory() {
        bridge.onRestore = { vm.submitRestore(words) }
        bridge.onBack = { vm.cancelRestore() }
        bridge.setReady(ready)
    }

    private var pillButtons: some View {
        DockPillRow(primary: {
            DockPill(title: "Restore") { vm.submitRestore(words) }
                .disabled(!ready)
        }, trailing: {
            DockPill(title: "Back", secondary: true) { vm.cancelRestore() }
        })
    }

    private var statusLine: some View {
        let message: String
        let isError: Bool
        if let err = vm.restoreError { message = err; isError = true }
        else if ready { message = String(localized: "Ready to restore."); isError = false }
        else { message = String(localized: "\(filledCount) of 12 words"); isError = false }
        return Text(message)
            .ckBody(.regular, size: 14, relativeTo: .caption)
            .foregroundStyle(isError ? Color.ckRuby : Color.ckTextSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Screen 2: Storage choice

private struct StorageChoiceStep: View {
    @Environment(OnboardingViewModel.self) private var vm

    var body: some View {
        IntroChapterScaffold {
            VStack(spacing: 0) {
                // Hero line at the shared set position.
                HeroGap()
                Text("Now, where should your Takes live?")
                    .stepHeading()
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                // PARTIAL mirror of the brand→hero gap (owner 2026-06-16 "middle
                // ground"): a full mirror dropped the Cloud panel below the pill line
                // once the 16pt descriptions grew the cards (the Cloud one wraps to 3
                // lines). Eased to 48 — more than the old 32, but kept conservative so
                // the Cloud panel stays above the pill line even when the hero wraps.
                Spacer().frame(height: 48)

                VStack(spacing: 16) {
                    StorageOptionCard(
                        title: "Local: on this device only",
                        description: "Your Takes stay on this device and nowhere else. Your iPhone backup won't contain them, so if the phone goes, they go with it."
                    ) { vm.chooseStorage(.local) }

                    StorageOptionCard(
                        title: "Cloud: backed up and restorable",
                        description: "Connect a cloud folder you control. Your Takes stay encrypted, we never see them, and your 12 words are what open them again on a new phone.",
                        // The iCloud Drive recommendation, in the same words as Settings ›
                        // Cloud Storage (owner 2026-11-07), so it shares that translated key.
                        note: "Easiest to set up is iCloud Drive, it's built in."
                    ) { vm.chooseStorage(.cloud) }
                }

                Spacer(minLength: 24)
            }
        } bottom: {
            EmptyView()
        }
    }
}

private struct StorageOptionCard: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    /// A line under the description in the accent, semibold, so a recommendation reads apart
    /// from the explanation above it.
    var note: LocalizedStringKey? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .ckBody(.semibold, size: 17, relativeTo: .body)
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(description)
                    // Matches every onboarding subtext (owner 2026-06-16: unified at
                    // 16 light Secondary everywhere; this panel text was 14 regular).
                    .ckBody(.light, size: 16, relativeTo: .body)
                    .foregroundStyle(Color.ckTextSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .ckBody(.semibold, size: 16, relativeTo: .body)
                        .foregroundStyle(Color.ckAccent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .flatPanel()
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    /// The title, description and note as VoiceOver reads them. Each part goes in as a `Text` of
    /// its own key: a `LocalizedStringKey` dropped straight into the string reads out its code.
    private var accessibilityText: Text {
        let base = Text("\(Text(title)). \(Text(description))")
        guard let note else { return base }
        return Text("\(base) \(Text(note))")
    }
}

// MARK: - Screen 3: Local warning

private struct LocalWarningStep: View {
    @Environment(OnboardingViewModel.self) private var vm

    var body: some View {
        IntroChapterScaffold {
            VStack(spacing: 0) {
                // Hero line at the shared set position; the warning paragraph then
                // drops to the LOW subtext position — the same placement as the
                // Welcome body block — so the two screens read consistently as they
                // crossfade (owner 2026-06-15: "One thing before…" should match the
                // low subtext of "You don't need to choose…"). A flexible spacer
                // carries it down toward the dock while the hero stays pinned.
                HeroGap()
                Text("One thing before we continue.")
                    .stepHeading()
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 24)
                Text("Your Takes will live on this device and nowhere else. Your iPhone backup won't contain them, because we deliberately keep them out of it, and that's the same choice that keeps them out of iCloud Backup. Lose this phone or wipe it, and there's nothing to restore from.")
                    .ckBody(.light, size: 16, relativeTo: .body)
                    .foregroundStyle(Color.ckTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer().frame(height: 24)
            }
        } bottom: {
            DockPillRow {
                DockPill(title: "I know the risk") { vm.continueLocally() }
            } trailing: {
                DockPill(title: "Back", secondary: true) { vm.backToStorageChoice() }
            }
        }
    }
}

// MARK: - Screen 4: Reveal

/// Audit 2026-08, DT11: the 12 words are a RECOVERY key the user transcribes BY HAND,
/// so a truncated word is not a legibility problem — it is an AMBIGUITY one. Measured
/// at AX5 on the bench: `exhibit` and `exhaust` BOTH render as `exh…`, so a careful and
/// accurate transcription still produces an unusable phrase, and the user does not find
/// out until their phone dies (the phrase is the only key; the master key is
/// Secure-Enclave-wrapped, device-only and cannot be re-derived).
///
/// Measured against the app's own wordlist (`bip39-english.txt`, 2048 words): the longest
/// word is EIGHT characters, and 46.3% are longer than the five-character survival
/// threshold at AX5 — so 99.94% of twelve-word phrases lose at least one word. Not an
/// edge case.
///
/// 🚨 A lower `minimumScaleFactor` is NOT the fix: a smaller floor is still a floor, and
/// shrinking a recovery word toward illegibility trades one failure for another. The
/// COLUMN COUNT gives way instead, so eight characters always have room to render in full.
/// Shared with `PhraseEntryGrid` (the restore-entry screen), which had the identical
/// hard-coded 3-column grid — owner device report 2026-09-04, item 4.
func phraseColumnCount(for size: DynamicTypeSize) -> Int {
    if size >= .accessibility1 { return 1 }   // one word per row: widest possible
    if size > .large { return 2 }             // same threshold as DT6 / DockPillRow
    return 3                                  // owner 2026-06-15 3×4 grid, unchanged
}

private struct RevealStep: View {
    @Environment(OnboardingViewModel.self) private var vm
    @Environment(\.dynamicTypeSize) private var dynamicSize

    private var bodyText: String {
        switch vm.storagePath {
        case .local:
            return String(localized: "Write these 12 words down and keep them somewhere safe. They encrypt your Takes and enable a second device.")
        case .cloud:
            return String(localized: "Write these 12 words down and keep them somewhere safe. They're needed in order to decrypt your Takes on a new device, and they don't travel in an iPhone backup, so the copy you write down is the copy that counts.")
        }
    }

    var body: some View {
        StepScaffold {
            ScrollView {
                VStack(spacing: 0) {
                    // Reserve the brand-mark space (owner 2026-06-15); the visible,
                    // non-fading mark is hoisted in OnboardingView so it doesn't flash
                    // between steps. `.opacity(0)` keeps the same Y/height here.
                    OnboardingBrandMark()
                        // Visible and scrolling above Large, where the hoisted mark stands down;
                        // not drawn at all from the accessibility sizes (`OnboardingBrandMark`).
                        .opacity(dynamicSize > .large ? 1 : 0)
                    // Hero line at the shared set position (consistent with the
                    // IntroChapterScaffold screens).
                    HeroGap()

                    VStack(spacing: 12) {
                        Text("Your Privacy phrase")
                            .stepHeading()
                            .foregroundStyle(Color.ckTextPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        // The words lead, directly under the hero; the "write these
                        // down" instruction follows BELOW the grid (owner 2026-06-15)
                        // so it lands in the low subtext position shared with Welcome
                        // and Local-warning.
                        wordGrid(words: vm.mnemonic)
                            .padding(.top, 4)

                        // ckTextSecondary, matching the confirm prompt (owner
                        // 2026-06-12, HiFi v1.11.5 — the amber treatment retired).
                        Text(bodyText)
                            .ckBody(.light, size: 16, relativeTo: .body)
                            .foregroundStyle(Color.ckTextSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // No manual bottom clearance: the `safeAreaInset(.bottom)` dock
                // already insets the scroll content above the pinned pill. The old
                // 100pt padding doubled that up and made the content taller than the
                // viewport — forcing a scroll even when everything fit (owner
                // 2026-06-15). The dock's own fade carries the soft bottom edge.
            }
            // Don't rubber-band when the content already fits (owner 2026-06-15):
            // `.basedOnSize` lets the scroll view bounce only if content actually
            // exceeds the viewport (e.g. accessibility text sizes), so at default
            // sizes the screen sits truly static.
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        } bottom: {
            DockPillRow {
                DockPill(title: "I've written them down") { vm.proceedToConfirm() }
            }
        }
    }

    private func wordGrid(words: [String]) -> some View {
        // 3×4 (owner 2026-06-15): three columns pack the 12 words into four rows
        // instead of six and remove the wide trailing gap the 2-column cards left
        // after each word — tighter on the page and quicker to scan.
        return PhraseGrid(count: words.count, columns: phraseColumnCount(for: dynamicSize)) { idx in   // DT11
            let word = words[idx]
                HStack(spacing: 5) {
                    Text("\(idx + 1)")
                        .ckBody(.regular, size: 12, relativeTo: .caption)
                        .foregroundStyle(Color.ckTextSecondary)
                    Text(word)
                        // The 12 words use the body face, not the display face (owner
                        // 2026-06-16): DS §2.1 reserves the display face for display moments,
                        // never functional content; sans is also clearer for a phrase
                        // you must transcribe exactly. Semibold, as drawn, so a word reads
                        // apart from its number.
                        .ckBody(.semibold, size: 15, relativeTo: .body)
                        .foregroundStyle(Color.ckTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
                .frame(minHeight: PhraseCell.drawnHeight)
                .flatTile()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Word \(idx + 1): \(word)")
        }
    }
}

/// The word cells of the two phrase grids and the three slots above the Confirm bank. They draw
/// 40 tall so both phrase steps fit above the bottom buttons with a two-line prompt on a 393pt
/// phone, and a cell that takes taps keeps the 44pt touch target: 2pt above and below the tile
/// still answer it. With 8pt between rows the touch areas stay 4pt apart.
enum PhraseCell {
    static let drawnHeight: CGFloat = 40
    static let tapPadding: CGFloat = (CatchlightLayout.minTouchTarget - drawnHeight) / 2
    static let rowSpacing: CGFloat = 8
}

private extension View {
    /// Grows a 40pt phrase cell's touch area to 44 without drawing it any taller, and without
    /// taking layout room: the gaps between rows stay `rowSpacing`.
    func phraseCellTapArea() -> some View {
        padding(.vertical, PhraseCell.tapPadding)
            .contentShape(Rectangle())
            .padding(.vertical, -PhraseCell.tapPadding)
    }
}

/// The twelve words in rows of `columns` equal-width cells, `PhraseCell.rowSpacing` apart. Not a
/// lazy grid: a lazy grid drops the cells scrolled out of view, and on a phrase step every word must
/// stay on the page, for the person and for VoiceOver, at every phone and text size. Measured on an
/// iPhone SE: a scrolled lazy bank had dropped words a test then could not find.
struct PhraseGrid<Cell: View>: View {
    let count: Int
    let columns: Int
    @ViewBuilder let cell: (Int) -> Cell

    var body: some View {
        let rows = stride(from: 0, to: count, by: max(1, columns)).map { Array($0..<min($0 + max(1, columns), count)) }
        VStack(spacing: PhraseCell.rowSpacing) {
            ForEach(rows, id: \.first) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { index in
                        cell(index)
                            .frame(maxWidth: .infinity)
                    }
                    // A short last row keeps the other rows' cell width.
                    ForEach(0..<(max(1, columns) - row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
            }
        }
    }
}

/// The Confirm step's "Tap words 3, 7 and 11 from your phrase, in order." Up to Large it keeps to one
/// line when it fits at 92 percent of its size or more, shrinking only as far as it must: in English a
/// second line pushed the word bank under the bottom buttons on a 393pt phone. When even 92 percent is
/// too wide (measured: 10 of the 18 translations on that phone, Polish and German need 74 percent) it
/// wraps at its full size as before, rather than being cut off. Above Large it always wraps and grows.
struct ConfirmPrompt: View {
    let text: String
    let keepsToOneLine: Bool
    private static let floor: CGFloat = 0.92

    var body: some View {
        if keepsToOneLine {
            ViewThatFits(in: .horizontal) {
                // Fits only if the prompt fits on one line at the floor size. The hidden lines size
                // it: the prompt at the floor for the width, one full-size line for the height.
                ZStack {
                    Text(text).ckBody(.light, size: 16 * Self.floor, relativeTo: .body).lineLimit(1)
                    Text(verbatim: "Tap").ckBody(.light, size: 16, relativeTo: .body).lineLimit(1)
                }
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay {
                    styled(Text(text))
                        .lineLimit(1)
                        .minimumScaleFactor(Self.floor)
                }
                styled(Text(text))
            }
        } else {
            styled(Text(text))
        }
    }

    private func styled(_ text: Text) -> some View {
        text
            .ckBody(.light, size: 16, relativeTo: .body)
            .foregroundStyle(Color.ckTextSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Screen 5: Confirm

private struct ConfirmStep: View {
    @Environment(OnboardingViewModel.self) private var vm
    @Environment(\.dynamicTypeSize) private var dynamicSize

    /// Drives the wrong-words warning under VoiceOver. Set true when `flashError` rises,
    /// which both READS the warning and LEAVES the cursor on it — see the handler below
    /// for why this replaced an announcement rather than joining it.
    @AccessibilityFocusState private var failureFocused: Bool

    var body: some View {
        StepScaffold {
            ScrollView {
                VStack(spacing: 0) {
                    // Reserve the brand-mark space (hoisted + non-fading, as Reveal).
                    OnboardingBrandMark()
                        // Visible and scrolling above Large, where the hoisted mark stands down;
                        // not drawn at all from the accessibility sizes (`OnboardingBrandMark`).
                        .opacity(dynamicSize > .large ? 1 : 0)
                    // The gap to the hero now also HOSTS the validation message: it
                    // floats as a card centred between the brand mark and the hero
                    // (owner 2026-06-15). Previously the error reserved a line down in
                    // the flow, between the slots and the bank — that extra height
                    // pushed the bottom bank row under the dock fade. Floating it here
                    // keeps the slots + bank tight and fully on-screen, and a wrong
                    // guess never shifts the layout (the card is an overlay, so the
                    // hero stays pinned at the set position whether or not it shows).
                    // ckTextObie, not ckEmber: Ember fails WCAG AA on Paper at 13pt
                    // (DS §12.3); resolves to Ember Text #856539 Daylight / Glow Night.
                    //
                    // From the accessibility sizes up the card is several lines of large text,
                    // taller than the gap below the status bar, so it takes its own room above
                    // the heading instead of floating over it. The step scrolls there, so the
                    // heading moving down a little is harmless.
                    Group {
                    if dynamicSize >= .accessibility1 {
                        HeroGap()
                        if let failure = vm.failure {
                            failureCard(failure)
                                .padding(.bottom, 12)
                                .transition(.opacity)
                        }
                    } else {
                        HeroGap()
                            .overlay {
                                if let failure = vm.failure {
                                    failureCard(failure)
                                        // Nudge to the VISUAL centre of the wordmark→hero
                                        // gap: the geometric centre reads a touch high
                                        // because the hero sits low in its line
                                        // box (owner 2026-06-15).
                                        .offset(y: 16)
                                        .transition(.opacity)
                                }
                            }
                    }
                    }
                    .animation(.easeInOut(duration: 0.18), value: vm.failure)
                    VStack(spacing: 8) {
                        Text("Confirm three words")
                            .stepHeading()
                            .foregroundStyle(Color.ckTextPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        ConfirmPrompt(text: promptCopy, keepsToOneLine: dynamicSize <= .large)

                        // Slots + bank read as one block: the gap between the to-fill
                        // row and the word bank matches the gap between the bank's own
                        // rows (10), so the cells feel like a single family (owner
                        // 2026-06-15). This also recovers the height that was nudging
                        // the bottom row under the dock fade.
                        VStack(spacing: 8) {
                            slotsRow
                            bankGrid
                        }
                    }
                }
                // As Reveal: no manual bottom clearance — the dock's
                // `safeAreaInset` already insets the scroll content (owner
                // 2026-06-15). Avoids the phantom over-scroll.
            }
            // As Reveal: bounce only when content actually overflows.
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        } bottom: {
            // Reveal-return (owner 2026-06-12, HiFi v1.11.5): a user who blanks
            // on a word must never be stuck guessing — the gate proves a usable
            // record of the phrase, not short-term memory. Re-entry re-shuffles.
            // (Also supersedes the old iOS 26 EmptyView-inset workaround: the
            // inset now always holds a real view.)
            DockPillRow {
                DockPill(title: "Show my words once more", secondary: true) {
                    vm.backToReveal()
                }
            }
        }
        // V34 (audit §15af): the failure card carries `.accessibilityLabel(failure)`
        // and nothing focuses it, so a VoiceOver user got SILENCE — and 600ms later
        // `validateSlots()` clears the slots and the bank underneath them, also unannounced.
        //
        // 🚨 Triggered on `flashError`, NOT on `failure`. `failure` is assigned the SAME
        // string on every wrong attempt and is never cleared in that path (the async block
        // resets slots, usedBankIndices and flashError, but not it), so `.onChange(of:
        // vm.failure)` fires once and never again — the exact defect shape V36 has.
        // `flashError` goes false→true per attempt and back on reset.
        //
        // 🚨 MOVE FOCUS, do not announce (owner 2026-09-07, audit §15ah). The announcement
        // shipped, fired correctly — it is in his captures at lines 111, 184 and 289 — and
        // he still heard nothing. His own prescription: "after wrong input the next item
        // highlighted should move to the warning directly, with no user input."
        //
        // He is right, and for a reason beyond preference: an announcement COMPETES with
        // speech already in flight and loses, which is exactly what was happening as the
        // bank tile spoke on the third placement. A focus move interrupts and re-reads, so
        // it cannot be swallowed. It also leaves him ON the warning rather than hunting for
        // it — he had to scroll to find out what had happened.
        //
        // The warning stays mounted after the 600ms reset (`failure` is not cleared there),
        // so focus does not land on a dying element.
        .onChange(of: vm.flashError) { _, flashing in
            guard flashing else { return }
            // 🚨 Deferred, not immediate. Setting this in the same update that
            // creates the warning raced the element into the accessibility tree:
            // it announced on some attempts and was silent on others, and across
            // eight device captures the automatic move was never once recorded.
            // See `VoiceOverFocus` for why the history could not be settled and
            // why the fix is the same either way.
            VoiceOverFocus.takeFocus { failureFocused = true }
        }
    }

    /// The wrong-guess message: a rounded card in the accent. One element, labelled with the
    /// message, that VoiceOver focus moves to (see the handler below).
    private func failureCard(_ failure: String) -> some View {
        Text(failure)
            .ckBody(.regular, size: 13, relativeTo: .caption)
            .foregroundStyle(Color.ckAccent)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                CatchlightShape.surface
                    .fill(Color.ckEmber.opacity(0.12))
                    .overlay(
                        CatchlightShape.surface
                            .strokeBorder(Color.ckEmber.opacity(0.35), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 24)
            .accessibilityLabel(failure)
            .accessibilityFocused($failureFocused)
    }

    private var promptCopy: String {
        let positions = vm.targetPositionsForDisplay
        guard positions.count == 3 else {
            return String(localized: "Tap the words from your phrase, in order.")
        }
        return String(localized: "Tap words \(positions[0]), \(positions[1]) and \(positions[2]) from your phrase, in order.")
    }

    private var slotsRow: some View {
        // Slots match the bank tiles below — same 44pt height, same 10pt gutters
        // (owner 2026-06-15): they read as one family of cells and the row no longer
        // costs the extra height that pushed the bank off-screen.
        // DT11: three slots side by side truncate exactly as the reveal grid does, and
        // a slot the user cannot read is a slot they cannot verify. Above the accessibility
        // threshold they stack, so each word gets the full width.
        let slotLayout = dynamicSize >= .accessibility1
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return slotLayout {
            ForEach(0..<vm.slots.count, id: \.self) { i in
                let value = vm.slots[i]
                let positionLabel = vm.targetPositionsForDisplay.indices.contains(i)
                    ? "\(vm.targetPositionsForDisplay[i])"
                    : ""
                ZStack {
                    // Number INLINE, to the left of the word — same arrangement as
                    // the reveal cells (owner 2026-06-15), so the slot reads as a
                    // single-line cell rather than a taller stacked one. The position
                    // number stays the small grey prefix; the word fills the rest.
                    HStack(spacing: 5) {
                        Text(positionLabel)
                            .ckBody(.regular, size: 12, relativeTo: .caption)
                            .foregroundStyle(Color.ckTextSecondary)
                        Text(value ?? "—")
                            .ckBody(.semibold, size: 15, relativeTo: .body)   // the 12 words use the body face (DS §2.1), semibold as drawn
                            .foregroundStyle(value == nil ? Color.ckTextSecondary : Color.ckTextPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
                .frame(minHeight: PhraseCell.drawnHeight)
                .frame(maxWidth: .infinity)
                // As drawn: an open slot is edged in the muted colour, a filled one in the
                // accent, and a wrong guess flashes the accent.
                //
                // C5 (audit 2026-08): the error state used raw ckEmber on the light surface
                // (~2:1), the pattern replaced with ckAccent elsewhere and never propagated
                // here. ckAccent keeps Night identical (Ember) and gives Daylight #856539.
                .flatTile(fill: vm.flashError ? Color.ckAccent.opacity(0.18) : .clear,
                          edge: vm.flashError || value != nil ? Color.ckAccent : Color.ckTextSecondary,
                          edgeWidth: 1.5)
                .animation(.easeInOut(duration: 0.18), value: vm.flashError)
                // V7 (audit 2026-08): the label below promised "Double-tap to
                // deselect" with no behaviour behind it — for anyone, not only
                // VoiceOver. The tap gesture serves sighted fingers; the explicit
                // `.accessibilityAction` serves VoiceOver's double-tap, because a
                // gesture does NOT carry onto the synthesised element (the V2
                // lesson, owner device test 2026-08-21). Both routes are no-ops on
                // an empty slot and while the error flash is resetting the row.
                .phraseCellTapArea()
                .onTapGesture { vm.deselectSlot(at: i) }
                .accessibilityElement(children: .ignore)
                .accessibilityAction { vm.deselectSlot(at: i) }
                .accessibilityLabel(
                    // V35 (audit §15af): `positionLabel` is NOT a slot index — it comes
                    // from `targetPositionsForDisplay`, so it is the word's position in the
                    // twelve-word phrase. "Slot 3" contradicted the prompt directly above it
                    // ("Tap words 3, 7 and 11 from your phrase, in order"). Wording only: the
                    // visible UI was already correct and is unchanged.
                    //
                    // "Double-tap to deselect." stays in the LABEL, not the hint:
                    // hints can be switched off and the promise must not be.
                    value.map { "Word \(positionLabel) of your phrase: \($0). Double-tap to deselect." }
                    ?? "Word \(positionLabel) of your phrase, empty"
                )
                .accessibilityHint(value == nil ? "Pick word \(positionLabel) from the bank below." : "")
                .accessibilityAddTraits(value != nil ? [.isButton] : [])
            }
        }
    }

    private var bankGrid: some View {
        // 3×4 — matches the reveal grid (owner 2026-06-15: both phrase grids moved
        // 2×6 → 3×4 to compact the cards), order preserved from the shuffle.
        // Index-based identity + usage (2026-06-10): tracking by word value
        // greyed BOTH tiles when a phrase contained a duplicate word, and
        // could make the confirm step unwinnable.
        return PhraseGrid(count: vm.bank.count, columns: phraseColumnCount(for: dynamicSize)) { index in   // DT11
            let word = vm.bank[index]
                let used = vm.usedBankIndices.contains(index)
                Button { vm.tapBankWord(at: index) } label: {
                    Text(word)
                        .ckBody(.regular, size: 15, relativeTo: .body)   // the 12 words use the body face (DS §2.1), and the Confirm bank is interactive
                        .foregroundStyle(used ? Color.ckDisabledLabel : Color.ckTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: PhraseCell.drawnHeight)
                        .flatTile(fill: used ? Color.ckDisabledFill : Color.ckSurface,
                                  edge: used ? Color.clear : Color.ckLine)
                        .phraseCellTapArea()
                }
                .buttonStyle(.plain)
                .disabled(used || vm.isLocked)
                // V38 (audit §15ag): the label is the WORD and nothing else.
                //
                // 🚨 It used to say the state three times over. The label carried ", already
                // placed"; `.disabled` above makes VoiceOver append "dimmed"; and the hint
                // then repeated "Already placed." Read in order that is "exhibit, already
                // placed, dimmed, button, already placed" — and the owner's report was that he
                // could not make out the WORD, which is the only part that matters when you
                // are transcribing a phrase you must get exactly right.
                //
                // Apple's criterion is explicit: labels must not carry control types or
                // states, which belong to traits. `.disabled` already states it, once.
                .accessibilityLabel(word)
                .accessibilityHint(used ? "" : "Double-tap to place in the next slot.")
        }
    }
}

// MARK: - Screen 6: Complete

private struct CompleteStep: View {
    @Environment(OnboardingViewModel.self) private var vm

    /// The encryption-fact line that follows the voice gem — storage-specific.
    /// The cloud line is a POINTER, not a claim (2026-07-01): nothing in
    /// onboarding configures a cloud folder, so the previous "backed up to your
    /// cloud folder" copy was factually wrong at the moment it was shown —
    /// backup starts only after the user picks a folder in Settings. Sync mode
    /// already defaults to Automatic, so the folder pick is the only step left.
    private var bodyText: String {
        switch vm.storagePath {
        case .local:
            return String(localized: "Encrypted on this device, readable only by you.")
        case .cloud:
            return String(localized: "Encrypted on this device, readable only by you. To finish setting up cloud backup, choose your folder in Settings → System → Cloud Storage.")
        }
    }

    var body: some View {
        // Carry the persistent brand mark through to the end (owner 2026-06-15):
        // the icon+wordmark sits at the same Y as every other intro screen, so the
        // standalone 72pt hero icon is retired in favour of the shared mark.
        IntroChapterScaffold(onField: true) {
            VStack(spacing: 0) {
                // Hero line at the shared set position (was centred — owner
                // 2026-06-16: keep "You're ready." consistent with every other
                // brand-mark screen).
                HeroGap()
                Text("You're ready.")
                    .stepHeading()
                    .stepInk(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                // The voice gem + encryption fact drop to the LOW subtext position
                // (owner 2026-06-15) — same placement as Welcome / Local-warning, so
                // the closing screen shares the rhythm. A flexible spacer carries the
                // block down toward the dock; the hero stays pinned. The gem leads in
                // Primary (the "story before the real app opens"), then the
                // storage-specific encryption fact in Secondary; both 16 light, like
                // every other onboarding subtext.
                Spacer(minLength: 24)
                VStack(spacing: 12) {
                    Text("Your thoughts, in your order, telling your story. Nobody else's.")
                        .ckBody(.light, size: 16, relativeTo: .body)
                        .stepInk(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(bodyText)
                        .ckBody(.light, size: 16, relativeTo: .body)
                        .stepInk(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer().frame(height: 24)
            }
        } bottom: {
            DockPillRow {
                DockPill(title: "Start using Catchlight") { vm.finishOnboarding() }
            }
        }
    }
}

/// The four things the first-run tooltips used to teach, on one page.
///
/// 🚨 WHY THIS REPLACED THE TOOLTIPS (owner 2026-09-13: "might as well lose the hints
/// completely"). The hints were a sighted affordance — a bubble pointing at a control —
/// and every attempt to make them work for a VoiceOver cursor failed. Something outside
/// the app takes the cursor about a second after any programmatic claim, measured across
/// eleven device captures. A page of text needs none of that: a screen reader reads it
/// natively, in order, at the reader's own pace.
///
/// 📌 The wording SPLITS by input method, because the gestures genuinely differ. "Tap the
/// + button" is right for a finger and wrong for the cursor: a swipe up is swallowed by
/// VoiceOver entirely and a press-and-hold never reaches the app. Same pattern as
/// `PrivacyPhraseView`'s reveal control (V18).
private struct BasicsStep: View {
    /// Which half of the four points this screen carries.
    enum Page { case first, second }
    let page: Page

    @Environment(OnboardingViewModel.self) private var vm

    /// One point: the title, the sentence PRINTED on the page, and the sentence
    /// VoiceOver SPEAKS in its place.
    ///
    /// 🚨 The two are not alternatives on screen (owner 2026-09-14). The printed copy is
    /// his, written for a sighted reader, and it is what everybody sees — a VoiceOver
    /// user included. Only the SPOKEN label swaps, because the gestures genuinely differ:
    /// "Tap the + button" is right for a finger and wrong for the cursor, where a swipe
    /// up is swallowed by VoiceOver and a press-and-hold never reaches the app. Rotors
    /// and double-taps are spoken instruction, never page text. The first cut swapped the
    /// visible `Text` instead, which printed the rotor wording on screen.
    private struct Point {
        let mark: OnboardingPointRow.Mark
        let title: String
        let shown: String
        let spoken: String
    }

    private var points: [Point] {
        switch page {
        case .first:
            return [Point(mark: .add,
                          title: String(localized: "Add a Take"),
                          shown: String(localized: "Tap the + button. Tap anywhere outside the Take to save. That's the whole capture flow."),
                          spoken: String(localized: "Double-tap Add Take in the toolbar. To save, double-tap Save and close. That's the whole capture flow.")),
                    Point(mark: .iris,
                          title: String(localized: "Shape your Take with the Iris"),
                          shown: String(localized: "Tap the square in the corner of any Take to make it a task, set a reminder, or make it important."),
                          spoken: String(localized: "Double-tap an Iris to make that Take a task, set a reminder, or make it important."))]
        case .second:
            return [Point(mark: .obie,
                          title: String(localized: "Your Obie"),
                          shown: String(localized: "Press and hold an Iris to pin one above the rest. Only one is ever your Obie, because there can only be one that's most important."),
                          spoken: String(localized: "Select an Iris, use the rotor to select Actions, swipe up to select Make Obie, then double-tap. Only one is ever your Obie, because there can only be one that's most important.")),
                    Point(mark: .swipeUp,
                          title: String(localized: "Settings"),
                          shown: String(localized: "Simply swipe up from the toolbar."),
                          spoken: String(localized: "Select Storyboard, then use the rotor to select Actions and double-tap to open Settings."))]
        }
    }

    /// Both pages carry the SAME hero (owner 2026-09-14). The two screens are one
    /// thought split for height, and the mark and hero sit at identical positions on
    /// each, so the unchanged line reads as one page continuing rather than two.
    private let heading = String(localized: "A few things worth knowing")

    var body: some View {
        // The shared intro layout (Welcome · Storage · Local warning · Complete): brand
        // mark at its set position, the hero at `introHeroTopGap`, body centred
        // beneath it, pill in the dock. The first cut of this page was built on the bare
        // `StepScaffold` instead — left-aligned, flush to the top of the screen, with the
        // hoisted mark drawing straight over the body text (owner device screenshot
        // 2026-09-14).
        IntroChapterScaffold {
            VStack(spacing: 0) {
                HeroGap()
                Text(heading)
                    .stepHeading()
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 24)
                // As drawn: each point is a small drawing of the control it names, with its title
                // and sentence beside it, on a card that is a Take card's. The layout is
                // `OnboardingPointRow` and nothing else here depends on it. The cards stand
                // the Take cards' distance from the screen edge, and a gap apart as the
                // tightest Dailies setting does.
                VStack(spacing: CatchlightLayout.visibleCardGap(for: SettingsViewModel.TakeSpacing.compact.gap)) {
                    ForEach(points, id: \.title) { point in
                        OnboardingPointRow(mark: point.mark, title: point.title, shown: point.shown)
                            // One element per point, so the cursor steps heading-and-all
                            // rather than splitting each into two stops, and an explicit
                            // label, which REPLACES the printed sentence with the spoken one.
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(point.title). \(point.spoken)")
                    }
                }
                .padding(.horizontal, CatchlightLayout.cardMargin - stepContentInset)
                Spacer().frame(height: 24)
            }
        } bottom: {
            DockPillRow {
                if page == .first {
                    DockPill(title: "Next") { vm.acknowledgeBasics() }
                } else {
                    DockPill(title: "Got it") { vm.acknowledgeBasicsMore() }
                }
            }
        }
    }
}

// MARK: - Failure (escape hatch)

private struct FailureStep: View {
    @Environment(OnboardingViewModel.self) private var vm

    var body: some View {
        StepScaffold {
            VStack(spacing: 20) {
                Spacer()
                Text(vm.failure ?? String(localized: "Something went wrong."))
                    .stepHeading()
                    .foregroundStyle(Color.ckTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = vm.failureDetail {
                    Text(detail)
                        .ckBody(.regular, size: 13, relativeTo: .caption)
                        .foregroundStyle(Color.ckTextSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                }
                Text("You can start over and try again. Your phrase hasn't been saved anywhere. We'll generate another.")
                    .ckBody(.light, size: 16, relativeTo: .body)
                    .foregroundStyle(Color.ckTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
        } bottom: {
            DockPillRow {
                DockPill(title: "Start over") { vm.restartFromError() }
            }
        }
    }
}

// MARK: - Previews

#Preview("Onboarding — welcome (Night)") {
    let vm = OnboardingViewModel(onComplete: { _, _ in })
    return OnboardingView()
        .environment(vm)
        .preferredColorScheme(.dark)
}

#Preview("Onboarding — reveal (Night)") {
    let vm = OnboardingViewModel(onComplete: { _, _ in })
    vm.beginStorageChoice()
    vm.chooseStorage(.cloud)
    return OnboardingView()
        .environment(vm)
        .preferredColorScheme(.dark)
}

#Preview("Onboarding — confirm (Daylight)") {
    let vm = OnboardingViewModel(onComplete: { _, _ in })
    vm.beginStorageChoice()
    vm.chooseStorage(.cloud)
    vm.proceedToConfirm()
    return OnboardingView()
        .environment(vm)
        .preferredColorScheme(.light)
}
