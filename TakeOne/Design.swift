import SwiftUI

extension Color {
    static let ink = Color(red: 0.047, green: 0.051, blue: 0.057)
    static let panel = Color(red: 0.095, green: 0.103, blue: 0.112)
    static let raised = Color(red: 0.145, green: 0.153, blue: 0.161)
    static let lime = Color(red: 0.827, green: 0.965, blue: 0.390)
    static let muted = Color(red: 0.66, green: 0.68, blue: 0.67)
    static let coral = Color(red: 1, green: 0.31, blue: 0.28)
}

struct StudioMark: View {
    var body: some View {
        Canvas { context, size in
            let s = size.width / 40
            context.scaleBy(x: s, y: s)
            var path = Path()
            path.move(to: .init(x: 6, y: 13)); path.addLine(to: .init(x: 19, y: 13))
            path.addLine(to: .init(x: 11, y: 29)); path.addLine(to: .init(x: 4, y: 29)); path.closeSubpath()
            path.move(to: .init(x: 22, y: 13)); path.addLine(to: .init(x: 36, y: 13))
            path.addLine(to: .init(x: 28, y: 29)); path.addLine(to: .init(x: 14, y: 29)); path.closeSubpath()
            context.fill(path, with: .color(.ink))
        }.aspectRatio(1, contentMode: .fit).background(Color.lime, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

struct StudioHeader<Trailing: View>: View {
    var title: String
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 12) {
            StudioMark().frame(width: 34, height: 34)
            Text(title).font(.system(size: 30, weight: .bold, design: .rounded)).tracking(-1.5)
            Spacer(); trailing
        }.padding(.horizontal, 18).padding(.vertical, 8)
    }
}

struct IconControl: View {
    var icon: String
    var label: String
    var selected = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                .background(selected ? Color.lime : Color.raised, in: Circle()).foregroundStyle(selected ? Color.ink : .white)
        }.accessibilityLabel(label)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text.uppercased()).font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1.4).foregroundStyle(Color.muted) }
}

struct PrimaryStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Color.lime, in: RoundedRectangle(cornerRadius: 13)).opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01
    var display: String
    var body: some View {
        VStack(spacing: 1) {
            HStack { Text(title); Spacer(); Text(display).monospacedDigit().foregroundStyle(Color.muted) }.font(.subheadline)
            if range.upperBound > range.lowerBound {
                Slider(value: $value, in: range, step: min(step, range.upperBound - range.lowerBound)).accessibilityLabel(title)
            } else {
                Slider(value: .constant(0), in: 0...1).disabled(true).accessibilityLabel(title)
            }
        }
    }
}
