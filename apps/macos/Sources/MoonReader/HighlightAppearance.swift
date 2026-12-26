import AppKit
import SwiftUI

struct HighlightPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let hex: String

    static let softAmber = HighlightPreset(id: "soft-amber", name: "Soft Amber", hex: "#6B5428")
    static let mutedGold = HighlightPreset(id: "muted-gold", name: "Muted Gold", hex: "#756126")
    static let teal = HighlightPreset(id: "teal", name: "Teal", hex: "#245B58")
    static let mutedIndigo = HighlightPreset(id: "muted-indigo", name: "Muted Indigo", hex: "#454477")
    static let dustyRose = HighlightPreset(id: "dusty-rose", name: "Dusty Rose", hex: "#70424F")
    static let olive = HighlightPreset(id: "olive", name: "Olive", hex: "#515D32")

    static let allPresets: [HighlightPreset] = [
        .softAmber,
        .mutedGold,
        .teal,
        .mutedIndigo,
        .dustyRose,
        .olive,
    ]
}

enum HighlightForegroundMode: String, Codable, CaseIterable, Identifiable {
    case auto = "Auto Contrast"
    case custom = "Custom"

    var id: String { rawValue }
}

struct RGBAColor: Equatable {
    let r: Double
    let g: Double
    let b: Double
    let a: Double

    var hex6: String {
        let ri = Int((min(1, max(0, r)) * 255).rounded())
        let gi = Int((min(1, max(0, g)) * 255).rounded())
        let bi = Int((min(1, max(0, b)) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b, opacity: a)
    }

    var nsColor: NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }

    func cssRGBA(overrideAlpha: Double? = nil) -> String {
        let ri = Int((min(1, max(0, r)) * 255).rounded())
        let gi = Int((min(1, max(0, g)) * 255).rounded())
        let bi = Int((min(1, max(0, b)) * 255).rounded())
        let alpha = min(1, max(0, overrideAlpha ?? a))
        return String(format: "rgba(%d, %d, %d, %.3f)", ri, gi, bi, alpha)
    }
}

enum HighlightHexValidator {
    enum ValidationResult: Equatable {
        case valid(normalizedHex: String, rgba: RGBAColor)
        case invalid(String)
    }

    static func validate(_ input: String) -> ValidationResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid("Enter a HEX color like #6B5428.")
        }
        guard trimmed.hasPrefix("#") else {
            return .invalid("HEX color must start with # (#RGB, #RRGGBB, or #RRGGBBAA).")
        }
        let hexDigits = String(trimmed.dropFirst())
        guard hexDigits.allSatisfy({ $0.isHexDigit }) else {
            return .invalid("Use only hexadecimal digits (0–9, A–F).")
        }

        switch hexDigits.count {
        case 3:
            let chars = Array(hexDigits.uppercased())
            let expanded = String([chars[0], chars[0], chars[1], chars[1], chars[2], chars[2]])
            return parse6Or8(expanded)
        case 6, 8:
            return parse6Or8(hexDigits.uppercased())
        default:
            return .invalid("Expected #RGB, #RRGGBB, or #RRGGBBAA.")
        }
    }

    private static func parse6Or8(_ upperHex: String) -> ValidationResult {
        guard let value = UInt64(upperHex, radix: 16) else {
            return .invalid("Invalid hexadecimal value.")
        }
        if upperHex.count == 6 {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return .valid(normalizedHex: "#\(upperHex)", rgba: RGBAColor(r: r, g: g, b: b, a: 1.0))
        } else {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return .valid(normalizedHex: "#\(upperHex)", rgba: RGBAColor(r: r, g: g, b: b, a: a))
        }
    }
}

enum HighlightContrastCalculator {
    static func relativeLuminance(_ c: RGBAColor) -> Double {
        func linearize(_ channel: Double) -> Double {
            let clamped = min(1.0, max(0.0, channel))
            return clamped <= 0.03928 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    static func contrastRatio(between a: RGBAColor, and b: RGBAColor) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func composite(_ fg: RGBAColor, alpha: Double, over bg: RGBAColor) -> RGBAColor {
        let a = min(1.0, max(0.0, alpha))
        return RGBAColor(
            r: a * fg.r + (1.0 - a) * bg.r,
            g: a * fg.g + (1.0 - a) * bg.g,
            b: a * fg.b + (1.0 - a) * bg.b,
            a: 1.0
        )
    }

    static func bestReadableForeground(highlight: RGBAColor, opacity: Double, overBackground bgHex: String) -> RGBAColor {
        let bgRGBA: RGBAColor
        if case .valid(_, let parsed) = HighlightHexValidator.validate(bgHex) {
            bgRGBA = parsed
        } else {
            bgRGBA = RGBAColor(r: 0.11, g: 0.11, b: 0.12, a: 1.0)
        }
        let surface = composite(highlight, alpha: opacity, over: bgRGBA)
        let darkInk = RGBAColor(r: 0.08, g: 0.08, b: 0.09, a: 1.0)
        let lightInk = RGBAColor(r: 0.97, g: 0.96, b: 0.94, a: 1.0)
        let darkRatio = contrastRatio(between: surface, and: darkInk)
        let lightRatio = contrastRatio(between: surface, and: lightInk)
        return darkRatio >= lightRatio ? darkInk : lightInk
    }
}

struct HighlightAppearance: Codable, Equatable {
    var highlightHex: String = HighlightPreset.softAmber.hex
    var opacity: Double = 0.82
    var foregroundMode: HighlightForegroundMode = .auto
    var customForegroundHex: String = "#F7F5F0"
    var selectedPresetID: String? = HighlightPreset.softAmber.id
    var clearHighlightOnStop: Bool = true

    static let `default` = HighlightAppearance()

    var highlightRGBA: RGBAColor {
        if case .valid(_, let rgba) = HighlightHexValidator.validate(highlightHex) {
            return rgba
        }
        return RGBAColor(r: 0.42, g: 0.33, b: 0.16, a: 1.0)
    }

    var effectiveAlpha: Double {
        let baseAlpha = highlightRGBA.a
        return min(1.0, max(0.10, opacity * baseAlpha))
    }

    func effectiveBackgroundCSS() -> String {
        highlightRGBA.cssRGBA(overrideAlpha: effectiveAlpha)
    }

    func resolvedForegroundRGBA(themeBackgroundHex: String) -> RGBAColor {
        if foregroundMode == .custom,
           case .valid(_, let custom) = HighlightHexValidator.validate(customForegroundHex) {
            return custom
        }
        return HighlightContrastCalculator.bestReadableForeground(
            highlight: highlightRGBA,
            opacity: effectiveAlpha,
            overBackground: themeBackgroundHex
        )
    }

    func resolvedForegroundHex(themeBackgroundHex: String) -> String {
        resolvedForegroundRGBA(themeBackgroundHex: themeBackgroundHex).hex6
    }

    mutating func selectPreset(_ preset: HighlightPreset) {
        selectedPresetID = preset.id
        highlightHex = preset.hex
    }
}

final class HighlightAppearanceStore: ObservableObject {
    private let defaults: UserDefaults
    private let globalKey = "moonreader.highlightAppearance.global"
    private let bookKeyPrefix = "moonreader.highlightAppearance.book."

    @Published var globalAppearance: HighlightAppearance
    @Published var bookOverride: HighlightAppearance?
    let bookID: String?

    init(bookID: String? = nil, defaults: UserDefaults = .standard) {
        self.bookID = bookID
        self.defaults = defaults

        if let data = defaults.data(forKey: globalKey),
           let decoded = try? JSONDecoder().decode(HighlightAppearance.self, from: data) {
            self.globalAppearance = decoded
        } else {
            self.globalAppearance = .default
        }

        if let bookID,
           let data = defaults.data(forKey: bookKeyPrefix + bookID),
           let decoded = try? JSONDecoder().decode(HighlightAppearance.self, from: data) {
            self.bookOverride = decoded
        } else {
            self.bookOverride = nil
        }
    }

    var activeAppearance: HighlightAppearance {
        bookOverride ?? globalAppearance
    }

    var isUsingBookOverride: Bool {
        bookOverride != nil
    }

    func updateGlobal(_ appearance: HighlightAppearance) {
        globalAppearance = appearance
        if let data = try? JSONEncoder().encode(appearance) {
            defaults.set(data, forKey: globalKey)
        }
    }

    func updateForCurrentBook(_ appearance: HighlightAppearance) {
        guard let bookID else {
            updateGlobal(appearance)
            return
        }
        bookOverride = appearance
        if let data = try? JSONEncoder().encode(appearance) {
            defaults.set(data, forKey: bookKeyPrefix + bookID)
        }
    }

    func setBookOverrideEnabled(_ enabled: Bool) {
        guard let bookID else { return }
        if enabled {
            if bookOverride == nil {
                updateForCurrentBook(globalAppearance)
            }
        } else {
            bookOverride = nil
            defaults.removeObject(forKey: bookKeyPrefix + bookID)
        }
    }

    func resetBookOverrideToGlobal() {
        setBookOverrideEnabled(false)
    }

    func resetGlobalToDefault() {
        updateGlobal(.default)
    }
}
