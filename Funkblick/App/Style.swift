import FunkCore
import SwiftUI

enum Style {
    /// The whole app is in German.
    static let locale = Locale(identifier: "de_DE")

    static let accent = pair(light: 0x257DE0, dark: 0x338CED)

    private static func pair(light: UInt32, dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let a = color(light), b = color(dark)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? b : a })
    }

    /// Always shown together with the words or an icon.
    static func color(_ level: SignalLevel?) -> Color {
        switch level {
        case .excellent?, .good?: return pair(light: 0x0AAC23, dark: 0x0AAC23)
        case .fair?: return pair(light: 0xFBB315, dark: 0xFBB315)
        case .weak?: return pair(light: 0xF18A59, dark: 0xF18A59)
        case SignalLevel.none?: return pair(light: 0xDC3C3D, dark: 0xDC3C3D)
        case nil: return Color(.systemGray)
        }
    }

    static func number(_ value: Double?, _ unit: String, digits: Int = 0) -> String {
        guard let value else { return "–" }
        let text = value.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never).locale(locale))
            .replacingOccurrences(of: "-", with: "−")
        return unit.isEmpty ? text : "\(text)\u{00A0}\(unit)"
    }

    static func percent(_ share: Double) -> String {
        share > 0 && share < 0.01 ? "< 1\u{00A0}%" : "\(Int((share * 100).rounded()))\u{00A0}%"
    }

    static func time(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if seconds < 60 { return "\(Int(seconds))\u{00A0}Sek." }
        if minutes < 60 { return "\(minutes)\u{00A0}Min." }
        return "\(minutes / 60)\u{00A0}Std. \(minutes % 60)\u{00A0}Min."
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// A name with its value below it.
struct Fact: View {
    let name: String
    let value: String
    var detail: String?

    init(_ name: String, _ value: String, detail: String? = nil) {
        self.name = name
        self.value = value
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

/// A horizontal bar with its name, share and details.
struct ShareBar: View {
    let name: String
    let share: Double
    let value: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(value).font(.subheadline).monospacedDigit()
            }
            GeometryReader { space in
                UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                    .fill(Style.accent)
                    .frame(width: max(2, space.size.width * min(1, share)))
            }
            .frame(height: 10)
            .background(Color(.tertiarySystemFill), in: UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4))
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Name on the left, value on the right.
struct Line: View {
    let name: String
    let value: String

    init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// Shown on every page that has data while running in the simulator.
struct DemoBanner: View {
    var body: some View {
        if AppModel.isSimulator {
            Label("Simulator: Alle Werte sind erfunden.", systemImage: "testtube.2")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
