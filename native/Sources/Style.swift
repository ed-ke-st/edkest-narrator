import SwiftUI

/// Colours and controls adapted from EdKest Studio, with a dark set added.
extension Color {
    init(_ light: UInt32, _ dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let ink = Color(0x232522, 0xEDEEE8)
    static let soft = Color(0x656762, 0xA3A69E)
    static let rule = Color(0xDDDFD9, 0x383A36)
    static let accent = Color(0xC84A1E, 0xC84A1E)
    static let accentText = Color(0x9E3713, 0xF2A17F)
    static let paper = Color(0xFCFCF9, 0x1E1F1D)
    static let tint = Color(0xF3F4EF, 0x262824)
    static let panel = Color(0xFAFAF7, 0x222421)
    static let field = Color(0xFFFFFF, 0x2F312D)
    static let chosen = Color(0xF7E2D6, 0x4A2B1E)
    static let track = Color(0xE6E8E1, 0x171816)
    static let sand = Color(0xF2EEE6, 0x2F2C27)
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(1.2).foregroundStyle(Color.soft)
            .accessibilityLabel(text).accessibilityAddTraits(.isHeader)
    }
}

struct Outlined: ButtonStyle {
    var height = 36.0
    var fill = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(Color.ink)
            .padding(.horizontal, 13).frame(maxWidth: fill ? .infinity : nil, minHeight: height)
            .background(configuration.isPressed ? Color.tint : Color.field, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule) }
            .contentShape(.rect).opacity(enabled ? 1 : 0.45)
    }
}

struct Filled: ButtonStyle {
    var height = 42.0
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(minHeight: height)
            .background(Color.accent.brightness(configuration.isPressed ? -0.08 : 0))
            .contentShape(.rect).opacity(enabled ? 1 : 0.45)
    }
}

struct Quiet: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Color.ink : Color.soft)
            .frame(minWidth: 24, minHeight: 24).contentShape(.rect).opacity(enabled ? 1 : 0.45)
    }
}

/// A menu that looks like the outlined select boxes.
struct Select<Content: View>: View {
    let label: String
    let value: String
    @ViewBuilder var content: Content
    var body: some View {
        Menu { content } label: {
            HStack {
                Text(value).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 6)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.soft)
            }
            .foregroundStyle(Color.ink).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 38)
            .background(Color.field, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule) }
            .contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(label).accessibilityValue(value)
    }
}

struct Segments<Value: Hashable>: View {
    let items: [(Value, String)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { value, name in
                Button { selection = value } label: {
                    Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .foregroundStyle(selection == value ? Color.ink : Color.soft)
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 28)
                        .background(selection == value ? Color.field : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(3).background(Color.track, in: .rect(cornerRadius: 8))
    }
}

struct Adjust: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var format = "%.2f"
    var explanation: String?
    @State private var showExplanation = false

    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, format: String = "%.2f", explanation: String? = nil) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.format = format
        self.explanation = explanation
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(title).font(.system(size: 13))
                if let explanation {
                    Button { showExplanation.toggle() } label: {
                        Image(systemName: "info.circle").foregroundStyle(Color.soft)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(title)")
                    .help(explanation)
                    .popover(isPresented: $showExplanation) {
                        Text(explanation).padding(16).frame(width: 260)
                    }
                }
                Spacer()
                Text(String(format: format, value)).font(.system(size: 12)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 3).background(Color.track, in: .rect(cornerRadius: 5))
            }
            // Snap by hand: a stepped macOS slider draws a tick for every step.
            Slider(value: Binding(get: { value }, set: { value = (($0 / step).rounded() * step * 1000).rounded() / 1000 }),
                   in: range) { Text(title) }
                .labelsHidden().tint(Color.accent).controlSize(.small)
        }
    }
}

struct Wave: View {
    let levels: [Double]
    var body: some View {
        Canvas { context, size in
            guard !levels.isEmpty else { return }
            let step: CGFloat = size.width / CGFloat(levels.count)
            for (i, level) in levels.enumerated() {
                let height: CGFloat = max(2, CGFloat(min(1, level * 1.6)) * size.height)
                let bar = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: max(1, step * 0.5), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(.accent))
            }
        }
        .accessibilityHidden(true)
    }
}

func clock(_ seconds: Double) -> String {
    let whole = Int(seconds.rounded(.down))
    return "\(whole / 60):" + String(format: "%02d", whole % 60)
}
