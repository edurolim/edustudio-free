import AppKit
import SwiftUI

/// Black and white interface. Orange is only for what matters: the main action,
/// the playhead, the zooms and whatever is switched on.
enum Theme {
    static let background = color(0x07090B)
    static let panel = color(0x131419)
    static let raised = color(0x1E2026)
    static let line = Color.white.opacity(0.08)
    static let dim = Color.white.opacity(0.55)
    static let accent = color(0xD97757)

    static let nsBackground = NSColor(srgbRed: 7 / 255, green: 9 / 255, blue: 11 / 255, alpha: 1)
    static let nsAccent = NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)

    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255, opacity: 1)
    }
}

struct EduButtonStyle: ButtonStyle {
    /// `primary` is the one main action of a screen; `active` marks a tool that is on.
    enum Kind { case normal, primary, active }
    var kind = Kind.normal

    func makeBody(configuration: Configuration) -> some View {
        Content(label: configuration.label, pressed: configuration.isPressed, kind: kind)
    }

    private struct Content: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let kind: Kind
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            label
                .font(.system(size: 12, weight: kind == .primary ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 30)
                .foregroundColor(kind == .active ? Theme.accent : .white)
                .background(RoundedRectangle(cornerRadius: 8).fill(kind == .primary ? Theme.accent : Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(kind == .active ? Theme.accent : Theme.line, lineWidth: 1))
                .opacity(!enabled ? 0.35 : (pressed ? 0.7 : 1))
                .contentShape(Rectangle())
        }
    }
}

struct Choice<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    let icon: String?
    var id: Value { value }

    init(_ value: Value, _ title: String, _ icon: String? = nil) {
        self.value = value
        self.title = title
        self.icon = icon
    }
}

/// A row of options. With `tall` the icon sits above the name.
struct Choices<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Choice<Value>]
    var tall = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    content(option)
                        .frame(maxWidth: .infinity)
                        .frame(height: tall ? 52 : 28)
                        .foregroundColor(selected ? .white : Theme.dim)
                        .background(RoundedRectangle(cornerRadius: 7)
                            .fill(selected ? Color.white.opacity(0.13) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.white.opacity(selected ? 0.55 : 0), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.title)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
    }

    @ViewBuilder private func content(_ option: Choice<Value>) -> some View {
        if tall {
            VStack(spacing: 5) {
                if let icon = option.icon { Image(systemName: icon).font(.system(size: 17)) }
                Text(option.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
        } else {
            HStack(spacing: 5) {
                if let icon = option.icon { Image(systemName: icon).font(.system(size: 12)) }
                Text(option.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 6)
        }
    }
}

struct EduSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geo in
            let knob: CGFloat = 14
            let span = range.upperBound - range.lowerBound
            let share = CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
            let x = share * (geo.size.width - knob)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(height: 4)
                Capsule().fill(Color.white.opacity(0.85)).frame(width: x + knob / 2, height: 4)
                Circle().fill(Color.white).frame(width: knob, height: knob).offset(x: x)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let position = min(max((g.location.x - knob / 2) / max(geo.size.width - knob, 1), 0), 1)
                value = range.lowerBound + Double(position) * span
            })
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            value = min(max(value + (direction == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

struct EduSwitch: View {
    let title: String
    let icon: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 20)
                Text(title)
                Spacer()
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? Theme.accent : Color.white.opacity(0.18))
                    Circle().fill(Color.white).frame(width: 16, height: 16).padding(2)
                }
                .frame(width: 34, height: 20)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "ligado" : "desligado")
    }
}
