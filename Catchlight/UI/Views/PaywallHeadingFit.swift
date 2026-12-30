//
//  PaywallHeadingFit.swift
//  Catchlight (iOS app target)
//
//  The paywall heading is centred and the close button sits over its top right corner.
//  In some languages, at 38pt, the end of the first line runs into the ×. This works out
//  the largest size at which the letters' own outlines stay clear of it.
//

import CoreText
import UIKit

enum PaywallHeadingFit {
    static let fullPoints: CGFloat = 38
    static let floorPoints: CGFloat = 32
    /// The space kept between any letter and the drawn ×.
    static let clearance: CGFloat = 5

    // Where the paywall puts the two, from the top of the sheet. `PaywallView` lays out
    // from these, so the sum here can't drift from the screen.
    static let headingTop: CGFloat = 26
    static let sidePadding: CGFloat = 24
    static let closeTop: CGFloat = 12
    static let closeTrailing: CGFloat = 8
    static let closeSide: CGFloat = 44
    /// The drawn × (17pt semibold), centred in its 44pt button.
    static let crossSide: CGFloat = 14

    static func points(for heading: String, width: CGFloat,
                       language: String? = CatchlightFont.appLanguage) -> CGFloat {
        let cross = CGRect(x: width - closeTrailing - (closeSide + crossSide) / 2,
                           y: closeTop + (closeSide - crossSide) / 2,
                           width: crossSide, height: crossSide)
        // Everything within `clearance` of the ×.
        let keepOut = CGPath(roundedRect: cross.insetBy(dx: -clearance, dy: -clearance),
                             cornerWidth: clearance, cornerHeight: clearance, transform: nil)
        return stride(from: fullPoints, through: floorPoints, by: -0.5).first { points in
            let font = CatchlightFont.uiDisplay(size: points, relativeTo: nil, language: language)
            // Only the first line is level with the ×.
            let line = firstLine(of: heading, font: font, column: width - 2 * sidePadding)
            return !reaches(keepOut, line: line, font: font, width: width)
        } ?? floorPoints
    }

    /// The first line as the screen shows it. A long written line wraps (English does
    /// on the small iPhone), so this can be less than what comes before the first "\n".
    private static func firstLine(of heading: String, font: UIFont, column: CGFloat) -> String {
        let style = NSMutableParagraphStyle()
        style.lineBreakStrategy = .standard
        let storage = NSTextStorage(string: heading, attributes: [.font: font, .paragraphStyle: style])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: column, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var glyphs = NSRange()
        layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &glyphs)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return (heading as NSString).substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether any letter of `line`, centred in `width`, is inside `area`.
    private static func reaches(_ area: CGPath, line: String, font: UIFont, width: CGFloat) -> Bool {
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font]))
        let lineWidth = CGFloat(CTLineGetTypographicBounds(typeset, nil, nil, nil)
                                - CTLineGetTrailingWhitespaceWidth(typeset))
        let left = (width - lineWidth) / 2
        let baseline = headingTop + font.ascender

        for run in CTLineGetGlyphRuns(typeset) as? [CTRun] ?? [] {
            // A run can be in a fallback face, for a script Archivo doesn't cover.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let runFont = attributes[kCTFontAttributeName] else { continue }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                // Glyph outlines have y going up from the baseline.
                var place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                              tx: left + position.x, ty: baseline - position.y)
                if let outline = CTFontCreatePathForGlyph(runFont as! CTFont, glyph, &place),
                   outline.intersects(area) {
                    return true
                }
            }
        }
        return false
    }
}
