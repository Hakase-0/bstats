import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum WidgetType: String, Codable, CaseIterable, Identifiable {
    case cpu, memory, gpu, network, battery, weather, temperature, disk, power

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cpu:         return "CPU"
        case .memory:      return "Memory"
        case .gpu:         return "GPU"
        case .network:     return "Network"
        case .battery:     return "Battery"
        case .weather:     return "Weather"
        case .temperature: return "Temp"
        case .disk:        return "Disk"
        case .power:       return "Power"
        }
    }

    var icon: String {
        switch self {
        case .cpu:         return "cpu"
        case .memory:      return "memorychip"
        case .gpu:         return "rectangle.3.group"
        case .network:     return "network"
        case .battery:     return "battery.100"
        case .weather:     return "cloud.sun.fill"
        case .temperature: return "thermometer.medium"
        case .disk:        return "internaldrive"
        case .power:       return "bolt.fill"
        }
    }

    /// Static fallback color (used when no theme is available).
    var color: Color {
        switch self {
        case .cpu:         return .blue
        case .memory:      return .orange
        case .gpu:         return .purple
        case .network:     return .cyan
        case .battery:     return .purple
        case .weather:     return .yellow
        case .temperature: return .red
        case .disk:        return .gray
        case .power:       return .yellow
        }
    }

    /// Theme-aware color for this widget type.
    func themedColor(_ theme: ColorTheme) -> Color {
        switch self {
        case .cpu:         return theme.accent
        case .memory:      return theme.tertiary
        case .gpu:         return theme.secondary
        case .network:     return theme.secondary
        case .battery:     return theme.accent
        case .weather:     return theme.warning
        case .temperature: return theme.danger
        case .disk:        return theme.muted
        case .power:       return theme.warning
        }
    }

    var supportsSparkline: Bool {
        switch self {
        case .cpu, .memory, .gpu, .network, .power: return true
        default: return false
        }
    }
}

struct MenuBarSegment: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var widgetType: WidgetType
    var showSparkline: Bool = false
}
