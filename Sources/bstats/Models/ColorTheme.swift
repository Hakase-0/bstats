import SwiftUI

// MARK: - Color Theme

/// Centralized color palette used across all views.
/// Access via `settings.theme` from any view with `@EnvironmentObject var settings`.
struct ColorTheme: Equatable {
    var accent: Color          // primary accent (sparklines, CPU, headers)
    var secondary: Color       // lighter/shifted variant of accent (GPU, E-cores)
    var tertiary: Color        // darker/shifted variant of accent (memory, third data)
    var success: Color         // battery good, connected, free memory
    var warning: Color         // medium usage, battery medium
    var danger: Color          // high usage, battery low, errors
    var muted: Color           // inactive items, borders, subtle fills

    /// Blended tint applied over the popover background (very subtle)
    var backgroundTint: Color
}

// MARK: - Preset Themes
// Design principle: secondary and tertiary are analogous to the accent (same hue family,
// shifted lighter or toward a neighbor). This keeps multi-color views (memory breakdown,
// network up/down) harmonious instead of chaotic. Semantic colors (success/warning/danger)
// are consistent across ALL themes — desaturated for dark mode comfort.

// Universal semantic colors — same across all themes for consistency
private let universalSuccess = Color(red: 0.45, green: 0.82, blue: 0.55)  // soft green
private let universalWarning = Color(red: 0.95, green: 0.70, blue: 0.30)  // warm amber
private let universalDanger  = Color(red: 0.95, green: 0.40, blue: 0.40)  // soft red

enum ThemePreset: String, Codable, CaseIterable, Identifiable {
    case purple
    case blue
    case green
    case orange
    case pink
    case mono
    case rgb
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .purple: return "Violet"
        case .blue:   return "Ocean"
        case .green:  return "Mint"
        case .orange: return "Ember"
        case .pink:   return "Rose"
        case .mono:   return "Mono"
        case .rgb:    return "RGB"
        case .custom: return "Custom"
        }
    }

    var theme: ColorTheme {
        switch self {
        case .purple:
            // Primary: vivid purple | Secondary: lighter blue-purple | Tertiary: deeper violet
            return ColorTheme(
                accent:         Color(red: 0.65, green: 0.45, blue: 1.00),  // bright vivid purple
                secondary:      Color(red: 0.60, green: 0.55, blue: 1.00),  // bright blue-purple
                tertiary:       Color(red: 0.75, green: 0.50, blue: 0.95),  // bright warm violet
                success:        universalSuccess,
                warning:        universalWarning,
                danger:         universalDanger,
                muted:          Color(red: 0.50, green: 0.48, blue: 0.65),  // dusty purple
                backgroundTint: Color(red: 0.40, green: 0.30, blue: 0.60).opacity(0.04)
            )
        case .blue:
            // Primary: blue | Secondary: lighter sky blue | Tertiary: deeper ocean
            return ColorTheme(
                accent:         Color(red: 0.30, green: 0.55, blue: 1.00),  // blue
                secondary:      Color(red: 0.40, green: 0.70, blue: 0.95),  // sky blue
                tertiary:       Color(red: 0.25, green: 0.45, blue: 0.80),  // deep ocean
                success:        universalSuccess,
                warning:        universalWarning,
                danger:         universalDanger,
                muted:          Color(red: 0.45, green: 0.50, blue: 0.60),
                backgroundTint: Color.blue.opacity(0.03)
            )
        case .green:
            // Primary: mint green | Secondary: lighter teal | Tertiary: deeper emerald
            return ColorTheme(
                accent:         Color(red: 0.30, green: 0.80, blue: 0.55),  // mint
                secondary:      Color(red: 0.35, green: 0.75, blue: 0.70),  // teal-ish
                tertiary:       Color(red: 0.25, green: 0.65, blue: 0.45),  // emerald
                success:        universalSuccess,
                warning:        universalWarning,
                danger:         universalDanger,
                muted:          Color(red: 0.45, green: 0.55, blue: 0.50),
                backgroundTint: Color.green.opacity(0.03)
            )
        case .orange:
            // Primary: warm orange | Secondary: lighter peach | Tertiary: deeper amber
            return ColorTheme(
                accent:         Color(red: 1.00, green: 0.55, blue: 0.25),  // warm orange
                secondary:      Color(red: 1.00, green: 0.70, blue: 0.40),  // peach
                tertiary:       Color(red: 0.90, green: 0.45, blue: 0.20),  // deep amber
                success:        universalSuccess,
                warning:        Color(red: 1.00, green: 0.80, blue: 0.30),  // lighter amber (avoid clash)
                danger:         universalDanger,
                muted:          Color(red: 0.55, green: 0.48, blue: 0.42),
                backgroundTint: Color.orange.opacity(0.03)
            )
        case .pink:
            // Primary: rose | Secondary: lighter blush | Tertiary: deeper magenta
            return ColorTheme(
                accent:         Color(red: 1.00, green: 0.40, blue: 0.60),  // rose
                secondary:      Color(red: 0.95, green: 0.55, blue: 0.70),  // blush
                tertiary:       Color(red: 0.85, green: 0.35, blue: 0.55),  // deep magenta
                success:        universalSuccess,
                warning:        universalWarning,
                danger:         Color(red: 0.95, green: 0.30, blue: 0.30),  // shifted red to avoid pink clash
                muted:          Color(red: 0.55, green: 0.45, blue: 0.50),
                backgroundTint: Color.pink.opacity(0.03)
            )
        case .mono:
            // Grayscale — accent, secondary, tertiary are brightness steps
            return ColorTheme(
                accent:         Color(white: 0.85),
                secondary:      Color(white: 0.72),
                tertiary:       Color(white: 0.60),
                success:        universalSuccess,
                warning:        universalWarning,
                danger:         universalDanger,
                muted:          Color(white: 0.45),
                backgroundTint: Color.clear
            )
        case .rgb:
            // Placeholder — the actual hue is driven by RGBThemeTimer in SettingsManager
            return ColorTheme.rgbTheme(hue: 0.0)
        case .custom:
            // Placeholder — SettingsManager provides the actual custom colors
            return ThemePreset.purple.theme
        }
    }
}

extension ColorTheme {
    /// Generate a theme from a single hue value (0.0–1.0), used by the RGB cycling mode.
    static func rgbTheme(hue: Double) -> ColorTheme {
        let accent    = Color(hue: hue, saturation: 0.75, brightness: 0.95)
        let secondary = Color(hue: fmod(hue + 0.08, 1.0), saturation: 0.65, brightness: 0.90)
        let tertiary  = Color(hue: fmod(hue + 0.92, 1.0), saturation: 0.60, brightness: 0.85)
        let muted     = Color(hue: hue, saturation: 0.20, brightness: 0.55)
        let bgTint    = Color(hue: hue, saturation: 0.30, brightness: 0.40).opacity(0.04)
        return ColorTheme(
            accent:         accent,
            secondary:      secondary,
            tertiary:       tertiary,
            success:        universalSuccess,
            warning:        universalWarning,
            danger:         universalDanger,
            muted:          muted,
            backgroundTint: bgTint
        )
    }
}

// MARK: - Color Hex Helpers

extension Color {
    /// Create a Color from a hex string like "#BB86FC" or "BB86FC"
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.5; g = 0.5; b = 0.5
        }
        self.init(red: r, green: g, blue: b)
    }

    /// Convert to hex string
    var hexString: String {
        guard let components = NSColor(self).usingColorSpace(.sRGB) else { return "808080" }
        let r = Int(components.redComponent * 255)
        let g = Int(components.greenComponent * 255)
        let b = Int(components.blueComponent * 255)
        return String(format: "%02X%02X%02X", r, g, b)
    }
}
