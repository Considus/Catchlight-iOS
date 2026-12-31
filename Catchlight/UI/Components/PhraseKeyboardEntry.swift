//
//  PhraseKeyboardEntry.swift
//  Catchlight (iOS app target) — restore-phrase entry, UIKit-backed
//
//  The 12 phrase fields are UIKit `UITextField`s so they can vend a keyboard-docked
//  `inputAccessoryView` — the SAME mechanism the editor toolbar and search bar use to
//  sit PERFECTLY on the keyboard (owner 2026-07-02). The pure-SwiftUI attempt
//  (safeAreaInset dock, then a `.keyboard` toolbar) fought the ScrollView and left the
//  Restore/Back pills floating over the fields; UIKit positions the accessory itself,
//  with no manual frame math, exactly like `KeyboardSearchBar`.
//
//  All 12 fields share ONE accessory instance (only one field is first responder at a
//  time, so UIKit re-parents it). The SwiftUI grid keeps the tokenising / paste-spread
//  / focus-advance logic; these fields just report raw text changes and focus.
//

import SwiftUI
import UIKit

// MARK: - Bridge (owns the shared accessory + its live actions/enabled state)

/// Owns the single shared accessory bar. The SwiftUI side keeps `onRestore`/`onBack`
/// pointing at the latest closures (so `Restore` submits the CURRENT words) and toggles
/// `setReady` as the fields fill. The `accessory` UIView is created lazily — on first
/// access from `body`, i.e. on the main actor.
final class RestoreBarBridge {
    var onRestore: () -> Void = {}
    var onBack: () -> Void = {}

    lazy var accessory: RestoreKeyboardAccessory = RestoreKeyboardAccessory(
        onRestore: { [weak self] in self?.onRestore() },
        onBack: { [weak self] in self?.onBack() })

    func setReady(_ ready: Bool) { accessory.setReady(ready) }
}

// MARK: - The keyboard-docked accessory bar (pure UIKit, mirrors SearchBarAccessory)

/// [ — Restore — ] [ — Back — ] on the dock's soft fade, sitting flush on the keyboard.
final class RestoreKeyboardAccessory: UIView {
    private let restoreButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let onRestore: () -> Void
    private let onBack: () -> Void
    private let fade = CAGradientLayer()

    // Colours read from the single source (`UITheme`, in CatchlightTheme.swift).
    // UIKit can't see the SwiftUI `ck*` tokens, so it shares the UIColor layer those
    // are built on — no brand hex is re-declared here.
    private static let ember = UITheme.add               // Restore fill (raw Ember, both modes)
    private static let ink = UITheme.onAccent            // Restore text (Ink on Ember)
    private static let textPrimary = UITheme.textPrimary // Back button
    private static let pageBackground = UITheme.background

    /// The pair takes the size of the onboarding pairs (owner 2026-11-12): `dockInset` in from
    /// each side, `chipGap` apart, half the toolbar's height. Plain corners, since the bar sits on
    /// the keyboard, not at the screen edge. Above Large text the two stack, full width.
    private static let inset: CGFloat = CatchlightLayout.dockInset
    private static let gap: CGFloat = DailiesToolbarMetrics.chipGap
    private static let buttonHeight: CGFloat = CatchlightLayout.buttonRowHeight
    private static let topPad: CGFloat = 10
    private static let bottomPad: CGFloat = 8

    private var stacked: Bool { traitCollection.preferredContentSizeCategory > .large }

    /// A stacked button's height: its label's line plus padding, never under the touch minimum.
    private func stackedHeight(_ button: UIButton) -> CGFloat {
        max(CatchlightLayout.minTouchTarget, ceil(button.titleLabel?.font.lineHeight ?? 0) + 20)
    }

    private var barHeight: CGFloat {
        stacked ? Self.topPad + stackedHeight(restoreButton) + Self.gap + stackedHeight(backButton) + Self.bottomPad
                : Self.topPad + Self.buttonHeight + Self.bottomPad
    }

    init(onRestore: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.onRestore = onRestore
        self.onBack = onBack
        super.init(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: Self.topPad + Self.buttonHeight + Self.bottomPad))
        // Flexible height so the keyboard sizes the bar from `intrinsicContentSize`, which grows
        // when the pair stacks above Large text. With a fixed height the stacked Back button ran
        // behind the keyboard (measured at the largest size: its bottom 73pt below the keyboard's top).
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = .clear
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        fade.locations = [0, 0.28, 0.55]
        layer.insertSublayer(fade, at: 0)
        applyFadeColors()
        buildLayout()
        setReady(false)
        // Re-resolve the CGColor-backed border/fade on a Light/Dark or Scene change,
        // including when the bar first joins a window. The bar lives for the app's
        // lifetime, so a Scene chosen after it was built must still reach it.
        registerForTraitChanges([UITraitUserInterfaceStyle.self, SceneTrait.self]) { (bar: RestoreKeyboardAccessory, _) in
            bar.refreshDynamicColors()
        }
        // A text size change can switch the pair between side by side and stacked.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (bar: RestoreKeyboardAccessory, _) in
            bar.invalidateIntrinsicContentSize()
            bar.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: barHeight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        fade.frame = bounds
        let width = bounds.width - 2 * Self.inset
        if stacked {
            let h1 = stackedHeight(restoreButton), h2 = stackedHeight(backButton)
            restoreButton.frame = CGRect(x: Self.inset, y: Self.topPad, width: width, height: h1)
            backButton.frame = CGRect(x: Self.inset, y: Self.topPad + h1 + Self.gap, width: width, height: h2)
        } else {
            let each = (width - Self.gap) / 2
            restoreButton.frame = CGRect(x: Self.inset, y: Self.topPad, width: each, height: Self.buttonHeight)
            backButton.frame = CGRect(x: Self.inset + each + Self.gap, y: Self.topPad, width: each, height: Self.buttonHeight)
        }
    }

    /// Disabled shows the shared disabled pair (a readable label on a neutral fill), not a
    /// faded button.
    func setReady(_ ready: Bool) {
        restoreButton.isEnabled = ready
        applyRestoreColors()
    }

    private func applyRestoreColors() {
        restoreButton.backgroundColor = restoreButton.isEnabled ? Self.ember : UITheme.disabledFill
        restoreButton.setTitleColor(Self.ink, for: .normal)
        restoreButton.setTitleColor(UITheme.disabledLabel, for: .disabled)
    }

    /// CGColors don't follow traits, so resolve them against the bar's own traits.
    private func applyFadeColors() {
        let page = Self.pageBackground.resolvedColor(with: traitCollection)
        fade.colors = [
            page.withAlphaComponent(0).cgColor,
            page.withAlphaComponent(0.85).cgColor,
            page.cgColor,
        ]
    }

    /// The Back pill's border colour for the bar's current traits.
    private var backBorder: CGColor {
        SceneToken.outline.resolvedColor(with: traitCollection).cgColor
    }

    private func buildLayout() {
        configurePill(restoreButton, title: "Restore", filled: true)
        restoreButton.accessibilityIdentifier = "restore-submit"
        restoreButton.addAction(UIAction { [weak self] _ in self?.onRestore() }, for: .touchUpInside)

        configurePill(backButton, title: "Back", filled: false)
        backButton.accessibilityIdentifier = "restore-back"
        backButton.addAction(UIAction { [weak self] _ in self?.onBack() }, for: .touchUpInside)

        [restoreButton, backButton].forEach(addSubview)   // positioned in layoutSubviews
    }

    private func configurePill(_ button: UIButton, title: String, filled: Bool) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = CatchlightFont.uiBody(size: 15, weight: .medium)
        // Audit 2026-08, DT7: this lazy view lives for the app's lifetime — the
        // scaled font must also FOLLOW a size change, not just read it once.
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.layer.cornerRadius = CatchlightLayout.controlRadius
        button.layer.cornerCurve = .continuous
        button.layer.masksToBounds = true
        if filled {
            button.backgroundColor = Self.ember
            button.setTitleColor(Self.ink, for: .normal)
            button.setTitleColor(UITheme.disabledLabel, for: .disabled)
        } else {
            button.backgroundColor = .clear
            button.layer.borderWidth = 1
            button.layer.borderColor = backBorder
            button.setTitleColor(Self.textPrimary, for: .normal)
        }
    }

    /// CGColors don't follow traits: re-resolve them for the new appearance or Scene.
    /// Called by the trait-change registration in `init`.
    private func refreshDynamicColors() {
        backButton.layer.borderColor = backBorder
        backButton.setTitleColor(Self.textPrimary, for: .normal)
        applyRestoreColors()
        applyFadeColors()
    }
}

// MARK: - One UIKit phrase field

/// The grid's UIKit fields by position, so the keyboard can move from one to another inside a
/// single keystroke.
final class PhraseFieldRegistry {
    private let fields = NSMapTable<NSNumber, UITextField>.strongToWeakObjects()

    subscript(index: Int) -> UITextField? {
        get { fields.object(forKey: index as NSNumber) }
        set { fields.setObject(newValue, forKey: index as NSNumber) }
    }
}

/// A single UITextField bound to `fields[index]`, sharing the keyboard accessory. The
/// grid's `onTextChange` runs the tokenise / paste-spread / advance logic; this view
/// keeps the binding, the focus, and the accessory.
struct PhraseTextField: UIViewRepresentable {
    @Binding var text: String
    let index: Int
    @Binding var focusedIndex: Int?
    let isLast: Bool
    let accessory: UIView?
    let registry: PhraseFieldRegistry
    /// The word held for another box, read when the keyboard moves there.
    var word: (Int) -> String
    /// Called on every raw change with the field's text — the grid handles the rest.
    var onTextChange: (String) -> Void

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.spellCheckingType = .no
        // 🚨 HARD OFF, and deliberately NOT wired to the Writing Tools Settings switch.
        //
        // The switch is for "the editor's text views". This field is not
        // one of them and must never follow it: the twelve words ARE the key. Handing
        // them to a writing service — remote or on-device — is not a trade-off a user
        // could sensibly opt into, so there is no lever to offer.
        //
        // The two lines above show the author was already alert to text services here;
        // `writingToolsBehavior` was simply not a thing that existed when they were
        // written, and an unset value inherits `.complete`. Same inheritance fault as
        // the editor, on the one field where it matters most.
        tf.writingToolsBehavior = .none
        tf.keyboardType = .asciiCapable
        tf.returnKeyType = isLast ? .done : .next
        tf.inputAccessoryView = accessory
        tf.font = CatchlightFont.uiBody(size: 16, weight: .light)
        // Audit 2026-08, DT7: follow live size changes (see configurePill).
        tf.adjustsFontForContentSizeCategory = true
        tf.textColor = UIColor(Color.ckTextPrimary)
        tf.tintColor = UIColor(Color.ckAccent)          // accent caret
        tf.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        tf.accessibilityIdentifier = "restore-word-\(index + 1)"
        // V8 (audit 2026-08): the twelve fields announced as identical unlabelled
        // text boxes. The label carries the position; the field speaks its own
        // contents as the value (UITextField default — no explicit value).
        tf.accessibilityLabel = String(localized: "Word \(index + 1) of 12")
        registry[index] = tf
        return tf
    }

    func updateUIView(_ tf: UITextField, context: Context) {
        context.coordinator.parent = self
        if tf.text != text { tf.text = text }
        tf.returnKeyType = isLast ? .done : .next
        // Drive focus from the grid's `focusedIndex` (a tap on the cell sets it). Typing moves the
        // keyboard itself, so check again when this runs: the index may have moved on since.
        if focusedIndex == index, !tf.isFirstResponder {
            let coordinator = context.coordinator
            DispatchQueue.main.async {
                if coordinator.parent.focusedIndex == index, !tf.isFirstResponder { tf.becomeFirstResponder() }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PhraseTextField
        init(_ parent: PhraseTextField) { self.parent = parent }

        @objc func editingChanged(_ tf: UITextField) {
            let value = tf.text ?? ""
            parent.text = value              // keep fields[index] in sync every keystroke
            parent.onTextChange(value)       // grid runs advance / paste-spread
            // Now, not at the next view update: the next key can arrive first, and would land
            // in this box.
            if tf.text != parent.text { tf.text = parent.text }
            moveKeyboard()
        }

        private func moveKeyboard() {
            guard let next = parent.focusedIndex, next != parent.index,
                  let box = parent.registry[next] else { return }
            // A whole phrase has only just filled that box: show its word before it can take a
            // key, or the key replaces it.
            let word = parent.word(next)
            if box.text != word { box.text = word }
            box.becomeFirstResponder()
        }

        func textFieldDidBeginEditing(_ tf: UITextField) {
            if parent.focusedIndex != parent.index { parent.focusedIndex = parent.index }
        }

        func textFieldShouldReturn(_ tf: UITextField) -> Bool {
            parent.focusedIndex = parent.isLast ? nil : parent.index + 1
            moveKeyboard()
            return false
        }
    }
}
