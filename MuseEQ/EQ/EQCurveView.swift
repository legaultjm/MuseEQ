import SwiftUI

/// The combined curve against a flat line. Drag a dot to change that band.
struct EQCurveView: View {
    @Binding var bands: [EQBand]
    @Binding var selection: EQBand.ID?
    let sampleRate: Double
    let isActive: Bool

    private static let span = 15.0
    private static let lines: [(Double, String)] = [
        (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"),
        (5000, "5k"), (10_000, "10k"),
    ]

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, size in draw(in: &context, size: size) }
            ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                Text("\(index + 1)")
                    .font(.caption.bold())
                    .foregroundStyle(selection == band.id ? Color.white : .primary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(selection == band.id ? Color.accentColor : Color(nsColor: .controlColor)))
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 1.5))
                    .position(x: Self.x(band.frequency, size), y: Self.y(band.gain, size))
                    .gesture(drag(band.id, size))
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(.named("curve"))
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("EQ curve")
    }

    private func drag(_ id: EQBand.ID, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("curve"))
            .onChanged { drag in
                selection = id
                guard abs(drag.translation.width) + abs(drag.translation.height) > 2,
                    let index = bands.firstIndex(where: { $0.id == id })
                else { return }
                var band = bands[index]
                let frequency = 20 * pow(1000.0, Double(drag.location.x / size.width))
                let gain = (0.5 - Double(drag.location.y / size.height)) * 2 * Self.span
                band.frequency = frequency.rounded().clamped(to: EQBand.frequencyRange)
                band.gain = ((gain * 10).rounded() / 10).clamped(to: EQBand.gainRange)
                bands[index] = band
            }
    }

    private static func x(_ frequency: Double, _ size: CGSize) -> Double {
        size.width * log10(frequency / 20) / 3
    }

    private static func y(_ gain: Double, _ size: CGSize) -> Double {
        size.height * (0.5 - gain / (2 * span))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let faint = Color.secondary.opacity(0.25)
        for (frequency, label) in Self.lines {
            let x = Self.x(frequency, size)
            context.stroke(
                Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                with: .color(faint), lineWidth: 0.5)
            context.draw(
                Text(label).font(.caption2).foregroundStyle(.secondary),
                at: CGPoint(x: x, y: size.height - 9))
        }
        for gain in [-10.0, 0, 10] {
            let y = Self.y(gain, size)
            context.stroke(
                Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                with: .color(gain == 0 ? .secondary : faint), lineWidth: gain == 0 ? 1 : 0.5)
            context.draw(
                Text(gain == 0 ? "0 dB" : gain.formatted(.number.sign(strategy: .always())))
                    .font(.caption2).foregroundStyle(.secondary),
                at: CGPoint(x: 6, y: y - 8), anchor: .leading)
        }

        let filters = bands.filters(sampleRate: sampleRate)
        var curve = Path()
        for x in stride(from: 0.0, through: size.width, by: 2) {
            let frequency = min(20 * pow(1000, x / size.width), sampleRate * 0.499)
            let gain = filters.reduce(0) { $0 + $1.decibels(at: frequency, sampleRate: sampleRate) }
            let point = CGPoint(x: x, y: Self.y(gain, size))
            if x == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
        }
        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        area.addLine(to: CGPoint(x: 0, y: size.height / 2))
        area.closeSubpath()
        let color = isActive ? Color.accentColor : .secondary
        context.fill(area, with: .color(color.opacity(0.15)))
        context.stroke(curve, with: .color(color), lineWidth: 2.5)
    }
}
