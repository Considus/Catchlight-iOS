//
//  PaywallView.swift
//  Catchlight (iOS app target) — Task 6.20
//
//  Fully custom paywall. We deliberately do NOT use `SubscriptionStoreView`
//  because:
//    1. It can't be styled to the Catchlight design system without surfaces
//       breaking out of the theme.
//    2. The product needs the Archivo display face in the hero, which only a
//       custom view can do.
//
//  Apple's mandatory paywall elements (otherwise rejection risk):
//    • Price + billing period (live from Product.displayPrice)
//    • Trial duration when applicable
//    • Subscribe CTA
//    • Restore purchases
//    • Redeem code  (iOS 16+)
//    • Privacy Policy + Terms of Service links
//    • Subscription terms summary (auto-renews, cancel anytime)
//
//  The paywall is NOT a hard gate. The dismiss control is always available;
//  the app continues in `.lapsed` read-only mode (view + reminders + export).
//

import SwiftUI
import CatchlightCore
import StoreKit

struct PaywallView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    // CTA growth (Default is the floor). Above the default text
    // size the inline CTA's label wraps to two lines and the button grows
    // instead of shrinking the text.
    @Environment(\.dynamicTypeSize) private var dynamicSize

    /// Bound to the manager so price / trial copy update reactively as soon
    /// as `loadProduct()` resolves.
    private var manager: SubscriptionManager { app.subscription }

    // Composition per HiFi v1.7 §12 (owner 2026-06-12, internal v1.11.2–.4):
    // everything centred except the terms block (matching the onboarding
    // screens); hero's first line on the standard heading line (top 26);
    // the eyebrow splits the hero↔values space equally. The Archivo
    // trial/price line bisects the values↔auto-renews space (equal spacers);
    // CTA = the dock-geometry pill pinned at the dock's resting position.
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.ckBackground.ignoresSafeArea()

            GeometryReader { geo in
              ScrollViewReader { page in
                ScrollView {
                    // Owner 2026-06-21: the CTA sits inline under the price (its
                    // natural conversion spot). Flexible Spacers distribute the
                    // content down the full height — the price+CTA sit a touch below
                    // the pitch, the auto-renews note gets breathing room, and the
                    // renewals / restore / terms block is pushed to the bottom so the
                    // lower half reads calm rather than clustered or empty.
                    VStack(spacing: 22) {
                        hero(width: geo.size.width)
                        eyebrow
                        valueProps
                        // Least gap that keeps the Redeem code line clear of the fold on the small iPhone.
                        Spacer(minLength: 8)
                        pricingLine
                        // Subscribe, then Redeem code with its line, as one group so the
                        // gap between them is tighter than the page rhythm (the small
                        // iPhone has to show the whole line without scrolling).
                        VStack(spacing: 12) {
                            // Above the button, so the small iPhone shows it without scrolling.
                            purchaseError
                            primaryCTA
                            redeemCode
                        }
                        // Owner 2026-06-21: one row less space below the button, and a
                        // trailing spacer so the auto-renews note and everything below
                        // lift up off the bottom a little rather than pinning there.
                        Spacer(minLength: 14)
                        renewalCopy
                            .padding(.vertical, 6)
                        secondaryActions
                        legalBlock
                        Spacer(minLength: 14)
                    }
                    .padding(.horizontal, PaywallHeadingFit.sidePadding)
                    .padding(.top, PaywallHeadingFit.headingTop)   // standard heading line (HiFi v1.11.3)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                    // Fill the viewport so the Spacers distribute; only actually
                    // scrolls at accessibility text sizes.
                    .frame(minHeight: geo.size.height)
                }
                // The sheet marker lives on the ScrollView, NOT the container
                // ZStack (2026-06-10): a container-level accessibilityIdentifier
                // propagates onto every descendant accessibility element on the
                // current SwiftUI runtime, which overwrote the dismiss button's
                // own "paywall-dismiss" identifier and broke the UI tests.
                .accessibilityIdentifier("paywall-sheet")
                .scrollIndicators(.hidden)
                .onChange(of: manager.lastError) { _, error in
                    guard let error else { return }
                    // At large text sizes the message can be more than a screen from the
                    // button that failed. No anchor: nothing moves if it is already visible.
                    withAnimation { page.scrollTo(Self.errorID) }
                    UIAccessibility.post(notification: .announcement, argument: error)
                }
              }
            }

            dismissButton
        }
        .task {
            await manager.loadProduct()
        }
    }

    // MARK: - Sections

    private func hero(width: CGFloat) -> some View {
        // Owner-chosen conversion heading (2026-06-21): the core privacy promise, led
        // by the free trial while it is on offer. One clause per line, for rhythm.
        let heading = Self.heading(for: manager)
        // Smaller only where the first line would run into the close button.
        let points = PaywallHeadingFit.points(for: heading, width: width)
        return Text(heading)
            .ckDisplay(size: points, relativeTo: nil)
            .lineSpacing(CatchlightFont.tightLeading(size: points))
            .foregroundStyle(Color.ckTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// "Start free" only while the App Store confirms the trial is on offer. Until the
    /// product has loaded that is unknown, so the shorter heading shows.
    static func heading(for manager: SubscriptionManager) -> String {
        manager.isEligibleForIntroOffer
            ? String(localized: "Start free,\nkeep your thoughts,\nprivately.")
            : String(localized: "Keep your thoughts,\nprivately.")
    }

    /// Its own stack row, so the standard spacing sits EQUALLY above and below
    /// (owner 2026-06-12, HiFi v1.11.4).
    private var eyebrow: some View {
        Text("Catchlight Annual")
            .ckBody(.medium, size: 14, relativeTo: .footnote)
            .tracking(2)
            .textCase(.uppercase)
            .foregroundStyle(Color.ckAccent)
    }

    private var valueProps: some View {
        // Centred, bullet-free (owner 2026-06-12, HiFi v1.11.3 — dots aren't
        // used anywhere else in the product).
        VStack(spacing: 12) {
            valueRow("Unlimited Takes, tasks and reminders")
            valueRow("Encrypted cloud sync across your devices")
            valueRow("Your data stays yours: readable, exportable")
        }
    }

    private func valueRow(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .ckBody(.regular, size: 17, relativeTo: .body)
            .foregroundStyle(Color.ckTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The trial/price line is an Archivo display moment that
    /// breaks the page up (owner 2026-06-12, HiFi v1.11.3). It bisects the
    /// values↔auto-renews space via the equal Spacers in `body`.
    private var pricingLine: some View {
        Text(pricingText)
            .ckDisplay(size: 24, relativeTo: .title3)
            .lineSpacing(CatchlightFont.tightLeading(size: 24))
            .foregroundStyle(Color.ckTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Owner copy (2026-06-21): "Start your 14-day trial now, then only £14.99/year".
    /// `trial` ("14-day") and `priceCopy` ("£14.99/year") stay live from StoreKit so
    /// the line is never stale. Shown only when the user is actually intro-eligible —
    /// claiming a trial they can't get would be false — so re-subscribers (and dev
    /// builds with no live offer) see the bare price. DEBUG surfaces the intended
    /// line regardless, so the copy is reviewable on device without a sandbox offer.
    private var pricingText: String {
        if manager.isEligibleForIntroOffer, let trial = manager.trialDurationAdjectiveCopy {
            return String(localized: "Start your \(trial) trial now, then only \(priceCopy)")
        }
        #if DEBUG
        let trial = String(localized: "\(14)-day", comment: "Trial length inside 'Start your %@ trial now, then only …'.")
        return String(localized: "Start your \(trial) trial now, then only \(priceCopy)")
        #else
        return priceCopy
        #endif
    }

    private var renewalCopy: some View {
        Text("Auto-renews each year. Cancel anytime in your App Store account.")
            .ckBody(.regular, size: 13, relativeTo: .footnote)
            .foregroundStyle(Color.ckTextSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var priceCopy: String {
        manager.annual.map { price in
            let text = String(localized: "\(price.displayPrice)/year")
            // At accessibility sizes the price is wider than the screen, so it has to be
            // allowed to break at the slash instead of in the middle of "year".
            return dynamicSize.isAccessibilitySize ? text : Self.unbreakable(text)
        } ?? "—"
    }

    /// Keeps the price and its period together on one line: a WORD JOINER after each
    /// slash removes the break the line breaker allows there, which on the small
    /// iPhone left "$14.99/" at the end of a line and "year" alone on the next.
    nonisolated static func unbreakable(_ price: String) -> String {
        price.replacingOccurrences(of: "/", with: "/\u{2060}")
    }

    // MARK: - CTAs

    /// Inline primary CTA (owner 2026-06-21): a full content-width Ember capsule
    /// with a fixed, substantial height, sitting directly under the price rather
    /// than pinned at the bottom in dock geometry. Ember fill, ckOnAccent (Ink)
    /// label both modes: Paper-on-Ember fails WCAG in Daylight.
    private var primaryCTA: some View {
        Button {
            Task {
                let succeeded = await manager.purchase()
                if succeeded { dismiss() }
            }
        } label: {
            HStack {
                if manager.isWorking {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(Color.ckDisabledLabel)
                } else {
                    Text(ctaText)
                        .ckBody(.medium, size: 16, relativeTo: .body)
                        .lineLimit(dynamicSize > .large ? 2 : 1)
                        .minimumScaleFactor(dynamicSize > .large ? 1.0 : 0.75)
                        .multilineTextAlignment(.center)
                }
            }
            // Owner 2026-06-21: no taller than the toolbar/dock buttons (44pt) with
            // the control radius. Grows past 44pt only when the label wraps at
            // large text sizes.
            .frame(maxWidth: .infinity, minHeight: CatchlightLayout.minTouchTarget)
            .padding(.vertical, dynamicSize > .large ? 8 : 0)
            .flatPrimaryFace()
        }
        .buttonStyle(.plain)
        .disabled(manager.isWorking || manager.annual == nil)
        // Audit 2026-08, C7: the disabled state must show. `flatPrimaryFace` draws the
        // shared disabled pair (readable label on a neutral fill) while it is disabled.
        // Audit 2026-08, V9: while a purchase runs, the ProgressView replaces the
        // Text and the button loses its accessible name entirely. The label must
        // not depend on which child is showing; the busy state rides the value so
        // VoiceOver reads "Subscribe now, purchase in progress" mid-purchase.
        .accessibilityLabel(ctaText)
        .accessibilityValue(manager.isWorking ? "Purchase in progress" : "")
        .accessibilityIdentifier("paywall-subscribe")
    }

    // Owner 2026-06-21: the button is just "Subscribe now" — the trial + price
    // detail already lives in the Archivo price line directly above it.
    private var ctaText: String { String(localized: "Subscribe now") }

    private static let errorID = "purchase-error"
    /// How far down the sheet the close button reaches, with a little air.
    private static let closeButtonReach: CGFloat = 60

    /// What went wrong with the last purchase or restore.
    @ViewBuilder
    private var purchaseError: some View {
        if let error = manager.lastError {
            Text(error)
                .ckBody(.regular, size: 13, relativeTo: .footnote)
                .foregroundStyle(Color.ckRuby)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("paywall-error")
                // At accessibility sizes the page can scroll the message to the top, so
                // the target includes room for the close button. The scroll ignores
                // space reaching outside the view, so this has to be real padding.
                .padding(.top, dynamicSize.isAccessibilitySize ? Self.closeButtonReach : 0)
                .id(Self.errorID)
        }
    }

    private var secondaryActions: some View {
        VStack(spacing: 12) {
            // T2 (audit 2026-08): bare-text controls tapped at their ~20pt line
            // height. The inset content shape grows the HIT area to the 44pt
            // floor (20 + 2×12) with the drawn text untouched — the same
            // hit-only expansion as T1's point(inside:). Neighbours are the
            // Spacer gap and the non-interactive terms paragraph, so the
            // invisible overspill lands on nothing tappable.
            // Restore purchases has its own centred line, so at the largest text
            // size it wraps between words rather than inside one.
            Button("Restore purchases") {
                // A successful restore now confirms itself by dismissing
                // the paywall (the user is entitled; there is nothing left
                // to do here). Failure surfaces via `manager.lastError`
                // above Subscribe — previously success and failure looked identical.
                Task { if await manager.restore() { dismiss() } }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle().inset(by: -14))
            .accessibilityIdentifier("paywall-restore")
            .ckBody(.regular, size: 15, relativeTo: .subheadline)
            .foregroundStyle(Color.ckAccent)
            .disabled(manager.isWorking)
        }
    }

    /// An offer code only works if it is redeemed before subscribing, so Redeem code is
    /// an outlined button right under Subscribe now, with one line saying why. It is a
    /// second choice, not a step: Subscribe works the same with or without it.
    private var redeemCode: some View {
        VStack(spacing: 8) {
            Button {
                redeemOfferCode()
            } label: {
                Text("Redeem code")
                    .ckBody(.medium, size: 16, relativeTo: .body)
                    .lineLimit(dynamicSize > .large ? 2 : 1)
                    .minimumScaleFactor(dynamicSize > .large ? 1.0 : 0.75)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.ckTextPrimary)
                    .frame(maxWidth: .infinity, minHeight: CatchlightLayout.minTouchTarget)
                    .padding(.vertical, dynamicSize > .large ? 8 : 0)
                    .background(CatchlightShape.control.fill(Color.ckSurface))
                    .overlay(CatchlightShape.control.strokeBorder(Color.ckOutline, lineWidth: 1))
                    .contentShape(CatchlightShape.control)
            }
            .buttonStyle(.plain)
            .disabled(manager.isWorking)
            .accessibilityIdentifier("paywall-redeem")
            Text("Have a code for an extra free month? Redeem it first.")
                .ckBody(.regular, size: 13, relativeTo: .footnote)
                .foregroundStyle(Color.ckTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall-redeem-note")
        }
    }

    @MainActor
    private func redeemOfferCode() {
        // iOS 16+ presents the offer-code sheet bound to the active window scene.
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) {
            Task {
                try? await AppStore.presentOfferCodeRedeemSheet(in: scene)
            }
        }
    }

    // The terms block is the one un-centred element (owner: matches the
    // onboarding composition; disclosure reads as a quiet footnote).
    private var legalBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your subscription auto-renews each year unless cancelled at least 24 hours before the period ends. Manage or cancel anytime in your App Store account. Catchlight is end-to-end encrypted. Your Takes are never readable by us.")
                .ckBody(.regular, size: 12, relativeTo: .footnote)
                .foregroundStyle(Color.ckTextSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Justified like Restore/Redeem: Privacy leading · ToS trailing
            // (owner 2026-06-12, HiFi v1.11.3). Safe URL construction
            // (2026-07-01): constants today, but a typo in a future edit becomes
            // a missing link rather than a crash.
            // T2: the 12pt links were the smallest targets in the app (~16pt
            // line). Inset −16 lifts the hit area to the 44pt floor (measured 42 at −14,
            // by TouchTargetUITests); the paragraph above is not tappable, so the overspill is safe.
            HStack {
                if let privacy = URL(string: "https://catchlight.app/privacy/") {
                    Link("Privacy Policy", destination: privacy)
                        .contentShape(Rectangle().inset(by: -16))
                }
                Spacer()
                if let terms = URL(string: "https://catchlight.app/terms/") {
                    Link("Terms of Service", destination: terms)
                        .contentShape(Rectangle().inset(by: -16))
                }
            }
            .ckBody(.regular, size: 12, relativeTo: .footnote)
            .foregroundStyle(Color.ckAccent)
        }
    }

    // MARK: - Dismiss

    private var dismissButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                // Matches the Storyboard / Shot List modal-close × (owner 2026-06-29).
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.ckTextSecondary)
                .frame(width: PaywallHeadingFit.closeSide, height: PaywallHeadingFit.closeSide)
                .contentShape(Rectangle())
        }
        .padding(.top, PaywallHeadingFit.closeTop)
        .padding(.trailing, PaywallHeadingFit.closeTrailing)
        .accessibilityLabel("Close paywall")
        .accessibilityIdentifier("paywall-dismiss")
    }
}

#Preview("Paywall — Night") {
    let app = AppModel.preview(store: InMemoryTakeStore(), onboarded: true)
    return PaywallView()
        .environment(app)
        .preferredColorScheme(.dark)
}

#Preview("Paywall — Daylight") {
    let app = AppModel.preview(store: InMemoryTakeStore(), onboarded: true)
    return PaywallView()
        .environment(app)
        .preferredColorScheme(.light)
}
