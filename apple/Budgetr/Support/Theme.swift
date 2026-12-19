import SwiftUI

/// budgetr's visual identity, ported from `web/app/globals.css`.
///
/// Every colour is a light/dark pair: the dark half is the web app's default
/// palette, the light half its `[data-theme="light"]` block. They resolve
/// against the colour scheme of whatever view draws them, so one name is right
/// in both — and inside a subtree that pins a scheme (the recap is always dark).
///
/// The same hex values and the same three typefaces the web app and the phone
/// companion use, so the native app reads as the same product rather than a
/// second one that happens to show your money. Anything that needs a colour
/// takes it from here — a literal in a view is how three apps drift apart.
enum T {
    // Canvas and surfaces
    static let ink = Color(light: 0xF3F0E8, dark: 0x080B0A)        // page
    static let panel = Color(light: 0xFBF9F3, dark: 0x131A18)      // card
    static let panel2 = Color(light: 0xEAE5D8, dark: 0x1C2421)     // raised / hover
    static let line = Color(light: 0xDDD7C8, dark: 0x2B3531)       // hairline
    static let lineStrong = Color(light: 0xC8C0AC, dark: 0x3A4742)

    // Text. `paper` is the primary text colour: warm ivory on ink in dark,
    // and the ink itself on paper in light.
    static let paper = Color(light: 0x1B2320, dark: 0xECE7DA)      // primary
    static let muted = Color(light: 0x5C655D, dark: 0x8B948C)      // secondary
    static let faint = Color(light: 0x8A9187, dark: 0x5D655F)      // tertiary / axis

    // Meaning. Semantic, never decorative: jade is money arriving or a budget
    // held, coral is money leaving badly, brass is a hairline accent.
    // The light halves are deeper: the dark-mode tints wash out on paper.
    static let jade = Color(light: 0x1F9D68, dark: 0x6FE3A6)
    static let jadeDeep = Color(light: 0x16794F, dark: 0x2F9D72)
    static let coral = Color(light: 0xCF5747, dark: 0xF0897B)
    static let brass = Color(light: 0x977C39, dark: 0xCBB07C)
    static let brassDim = Color(light: 0xB9A877, dark: 0x8A7748)
    static let blue = Color(light: 0x3F7FBF, dark: 0x7FB2E0)

    static let onJade = Color(light: 0xF6FAF4, dark: 0x06120C)
    static let onBrass = Color(light: 0xFBF7EC, dark: 0x1A1505)

    // The rest of the categorical palette. The dark halves are the companion's
    // `PIE_COLORS`; the light halves are the same hues taken down to hold
    // against paper.
    static let lilac = Color(light: 0x7D5FC0, dark: 0xB59CE0)
    static let teal = Color(light: 0x2A968C, dark: 0x5FC9C0)
    static let gold = Color(light: 0xA9851F, dark: 0xE0C36F)
    static let leaf = Color(light: 0x5A9A3A, dark: 0x9AD17F)
    static let rose = Color(light: 0xC0598C, dark: 0xE08FB8)

    /// Text on a colour that arrives as data (a person's avatar colour from the
    /// Mac). Those are fixed pastels, so the text on them is fixed too.
    static let onTint = Color(hex: 0x080B0A)

    /// Drop shadow under floating chrome. On ink a shadow has to be heavy to
    /// read at all; on paper the same weight is a smudge.
    static let shadow = Color(light: 0x14120A, dark: 0x000000, lightOpacity: 0.16, darkOpacity: 0.5)
    /// The lit top edge on cards and bars: a white sheen on ink, nothing on paper.
    static let sheen = Color(light: 0xFFFFFF, dark: 0xFFFFFF, lightOpacity: 0, darkOpacity: 0.07)

    /// The categorical palette used by every chart, in order — the companion's
    /// `PIE_COLORS` (itself the desktop's), so a category keeps its colour
    /// across all three apps.
    static let chart: [Color] = [
        jade, brass, blue, coral,
        lilac, teal, gold,
        leaf, rose, muted,
    ]

    /// Card corner radius — the companion's 18, which reads softer on glass
    /// than the web's 14 and is what the floating tab pill was drawn against.
    static let radius: CGFloat = 18
    /// Recessed wells inside a card: stat tiles, category tiles, chips.
    static let radiusSmall: CGFloat = 14
}

/// The three faces, by role. Display is Fraunces (figures and titles), body is
/// Hanken Grotesk, and anything that lines up in a column is Spline Sans Mono.
///
/// Every face scales with Dynamic Type relative to the text style it stands in
/// for, so a reader who has asked for bigger text gets it here too.
enum F {
    static func display(_ size: CGFloat) -> Font { .custom("Fraunces-SemiBold", size: size, relativeTo: .largeTitle) }
    static func displayBold(_ size: CGFloat) -> Font { .custom("Fraunces-Bold", size: size, relativeTo: .largeTitle) }
    static func body(_ size: CGFloat) -> Font { .custom("HankenGrotesk-Regular", size: size, relativeTo: .body) }
    static func medium(_ size: CGFloat) -> Font { .custom("HankenGrotesk-Medium", size: size, relativeTo: .body) }
    static func semibold(_ size: CGFloat) -> Font { .custom("HankenGrotesk-SemiBold", size: size, relativeTo: .body) }
    static func mono(_ size: CGFloat) -> Font { .custom("SplineSansMono-Medium", size: size, relativeTo: .callout) }
    static func monoSemibold(_ size: CGFloat) -> Font { .custom("SplineSansMono-SemiBold", size: size, relativeTo: .callout) }
}

/// Motion, in Apple's fluid-interface grammar: critically damped springs that
/// settle without bouncing, and a stagger short enough that a screen of cards
/// lands as one gesture rather than a slideshow.
enum M {
    static let snappy = Animation.spring(response: 0.3, dampingFraction: 1.0)
    static let settle = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let sheet = Animation.spring(response: 0.38, dampingFraction: 0.92)
    static let stagger: Double = 0.055
}

/// Budget state → colour, the companion's `stateColor`.
enum BudgetState {
    case ok, warn, over

    var color: Color {
        switch self {
        case .ok: return T.jade
        case .warn: return T.brass
        case .over: return T.coral
        }
    }

    /// Over the limit is coral; ahead of an even pace (or inside the last 15%)
    /// is brass; anything else is held.
    static func of(spent: Double, limit: Double, pacing: BudgetPacing? = nil) -> BudgetState {
        guard limit > 0 else { return .ok }
        if spent > limit { return .over }
        if spent > limit * 0.85 { return .warn }
        if let pacing, pacing.isAheadOfPace { return .warn }
        return .ok
    }
}

/// The user's choice of light, dark or whatever the device is set to.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "budgetr.appearance"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// nil follows the device.
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// ── Helpers ──────────────────────────────────────────────────────────

#if canImport(UIKit)
import UIKit
private typealias PlatformColor = UIColor
#elseif canImport(AppKit)
import AppKit
private typealias PlatformColor = NSColor
#endif

private extension PlatformColor {
    static func rgb(_ hex: UInt32, _ alpha: Double) -> PlatformColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        #if canImport(UIKit)
        return UIColor(red: r, green: g, blue: b, alpha: CGFloat(alpha))
        #else
        return NSColor(srgbRed: r, green: g, blue: b, alpha: CGFloat(alpha))
        #endif
    }
}

extension Color {
    /// A colour with a light and a dark value, resolved by the colour scheme of
    /// the view that draws it.
    init(light: UInt32, dark: UInt32, lightOpacity: Double = 1, darkOpacity: Double = 1) {
        let l = PlatformColor.rgb(light, lightOpacity), d = PlatformColor.rgb(dark, darkOpacity)
        #if canImport(UIKit)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? d : l })
        #else
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l })
        #endif
    }

    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// `#6FE3A6` / `6fe3a6` → a colour, or nil for anything else (the web app
    /// stores category colours as nullable free text).
    init?(hexString raw: String?) {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

extension Double {
    /// `$1,234.56`, in the app's convention.
    func money(_ code: String = "USD") -> String {
        self.formatted(.currency(code: code).precision(.fractionLength(2)))
    }

    /// `$1,234` — whole dollars, for heroes where the cents are noise but the
    /// thousands separator isn't.
    func moneyWhole(_ code: String = "USD") -> String {
        self.formatted(.currency(code: code).precision(.fractionLength(0)))
    }

    /// `$1.2K` — for tiles and axes, where the cents are noise.
    func moneyCompact(_ code: String = "USD") -> String {
        let a = abs(self)
        let sign = self < 0 ? "-" : ""
        if a >= 1_000_000 { return "\(sign)$\((a / 1_000_000).formatted(.number.precision(.fractionLength(1))))M" }
        if a >= 1_000 { return "\(sign)$\((a / 1_000).formatted(.number.precision(.fractionLength(1))))K" }
        return "\(sign)$\(a.formatted(.number.precision(.fractionLength(0))))"
    }
}

extension Date {
    /// `Saturday, October 17` — the companion's page eyebrow.
    var pageEyebrow: String {
        formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}
