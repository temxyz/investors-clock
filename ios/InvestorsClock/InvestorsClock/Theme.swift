import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

/// Graphite and amber, as in the design.
enum Theme {
    static let background = Color(hex: 0x0E1116)
    static let surface = Color(hex: 0x161B22)
    static let raised = Color(hex: 0x1C222B)
    static let border = Color(hex: 0x262D37)
    static let accent = Color(hex: 0xF5A524)
    static let up = Color(hex: 0x3DD68C)
    static let down = Color(hex: 0xFF6B5E)
    static let text = Color(hex: 0xE6EDF3)
    static let secondary = Color(hex: 0x8B949E)
    static let tertiary = Color(hex: 0x5C6570)

    static func change(_ direction: Int) -> Color {
        direction > 0 ? up : (direction < 0 ? down : secondary)
    }
}

struct Card<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.secondary)
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.7), radius: 4)
    }
}

/// Graphite list styling for Form and List screens.
struct GraphiteList: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Theme.background)
    }
}

extension View {
    func graphiteList() -> some View { modifier(GraphiteList()) }
    func graphiteRow() -> some View { listRowBackground(Theme.surface) }
}
