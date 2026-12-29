import SwiftUI

/// One curve for each sound's changes in its own color, and their total. Drag a dot to change that band.
struct EQCurveView: View {
    @Binding var bands: [EQBand]
    @Binding var selection: EQBand.ID?
    let sampleRate: Double
    /// Which curve is heard. The heard one is drawn in color.
    let curve: Curve
    /// The chosen sound and its parts, which are heard together as its curve.
    let own: Set<SongSounds.Sound.ID>
    let look: StemLook
    let colors: StemColors
    /// The points to show dots for. The others only show their curves.
    let shown: Set<EQBand.ID>
    /// The full curve as the chosen device plays it.
    var device: [EQBand]?
    /// How much louder the device plays it overall, which is left out here so that the shapes can be compared.
    var deviceShift = 0.0
    /// Lies under the song's own changes. The total then includes it, and both are lowered to leave room for boosts.
    var headphone: HeadphoneCurve?

    private static let span = 18.0
    private static let lines: [(Double, String)] = [
        (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"),
        (5000, "5k"), (10_000, "10k"),
    ]

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, size in draw(in: &context, size: size) }
            ForEach(bands.filter { shown.contains($0.id) }) { band in
                let owner = colors.owner(band.lead)
                Circle().fill(look.line(owner, colors).color)
                    .overlay(Circle().stroke(selection == band.id ? Color.primary : Color(nsColor: .textBackgroundColor), lineWidth: 2))
                    .frame(width: selection == band.id ? 18 : 14, height: selection == band.id ? 18 : 14)
                    .frame(width: 26, height: 26)
                    .contentShape(.circle)
                    .position(x: Self.x(band.frequency, size), y: Self.y(band.gain, size))
                    .gesture(drag(band.id, size))
                    .accessibilityHidden(true)
            }
        }
        .coordinateSpace(.named("curve"))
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

    static func x(_ frequency: Double, _ size: CGSize) -> Double {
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
        }

        // Mark where the heard changes stack too high, behind the lines.
        let heard = curve == .source ? bands.filter { $0.lead.map(own.contains) == true } : bands
        if curve != .none, let pile = PileUp(heard, sampleRate: sampleRate) {
            let edge = Self.y(pile.total > 0 ? PileUp.limit : -PileUp.limit, size)
            var over = context
            over.clip(to: Path(CGRect(x: 0, y: pile.total > 0 ? 0 : edge, width: size.width, height: pile.total > 0 ? edge : size.height - edge)))
            over.fill(closed(path(heard, size), size), with: .color(.red.opacity(0.45)))
            context.stroke(
                Path { $0.move(to: CGPoint(x: 0, y: edge)); $0.addLine(to: CGPoint(x: size.width, y: edge)) },
                with: .color(.red), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            context.draw(
                Text(pile.total > 0 ? "Boost limit" : "Cut limit").font(.caption.bold()).foregroundStyle(.red),
                at: CGPoint(x: size.width - 8, y: edge - 9), anchor: .trailing)
        }

        // The chosen sound's curve is drawn last, so it stays on top.
        let changed = bands.filter { $0.gain != 0 }
        let owners = changed.map { colors.owner($0.lead) }.reduce(into: [SongSounds.Sound.ID?]()) { if !$0.contains($1) { $0.append($1) } }
        let curves = (owners.filter { $0 == nil || $0 != look.chosen } + owners.filter { $0 != nil && $0 == look.chosen }).map { owner in
            let bands = changed.filter { colors.owner($0.lead) == owner }
            return (owner: owner, bands: bands, curve: path(bands, size, onlyWhereActive: true), line: look.line(owner, colors))
        }
        // A dark edge keeps the curves apart from the fills of the same color behind them.
        for stem in curves {
            context.stroke(stem.curve, with: .color(Color(nsColor: .textBackgroundColor).opacity(0.6)), lineWidth: stem.line.style.lineWidth + 3)
        }

        // The total belongs to no single sound, so it has a color of its own. It is wider, so it still shows
        // around a sound's curve where the two are the same.
        let level = headphone?.level(sampleRate: sampleRate) ?? 0
        let full = path(bands + (headphone?.bands ?? []), size, level: level)
        if let headphone {
            context.stroke(path(headphone.bands, size, level: level), with: .color(Self.headphoneColor(colors)), lineWidth: Self.headphoneWidth)
        }
        if curve == .full {
            if headphone == nil { context.fill(closed(full, size), with: .color(.accentColor.opacity(0.12))) }
            context.stroke(full, with: .color(.accentColor), lineWidth: StemLook.totalWidth)
        } else {
            context.stroke(full, with: .color(.secondary), style: StemLook.unheardTotal)
        }

        if let device, curve == .full {
            context.stroke(path(device, size, level: level - deviceShift), with: .color(.primary), style: StemLook.device)
        }
        for stem in curves {
            if curve == .source, stem.owner != nil, stem.owner == look.chosen {
                context.fill(closed(path(stem.bands, size), size), with: .color(stem.line.color.opacity(0.15)))
            }
            context.stroke(stem.curve, with: .color(stem.line.color), style: stem.line.style)
        }

        // Last, and on a patch of their own, so that no curve hides them.
        for gain in [-10.0, 0, 10] {
            let text = context.resolve(
                Text(gain == 0 ? "0 dB" : gain.formatted(.number.sign(strategy: .always()))).font(.caption2).foregroundStyle(.secondary))
            let room = text.measure(in: size)
            let patch = CGRect(x: 3, y: Self.y(gain, size) - room.height - 3, width: room.width + 6, height: room.height + 2)
            context.fill(Path(roundedRect: patch, cornerRadius: 3), with: .color(Color(nsColor: .textBackgroundColor).opacity(0.8)))
            context.draw(text, at: CGPoint(x: patch.midX, y: patch.midY))
        }
    }

    /// The correction stays in the background, since it is not what is being worked on.
    static let headphoneWidth = 1.5
    static func headphoneColor(_ colors: StemColors) -> Color { colors[HeadphoneCurve.owner].opacity(0.55) }

    /// `onlyWhereActive` leaves out the stretches where the bands do next to nothing.
    private func path(_ bands: [EQBand], _ size: CGSize, onlyWhereActive: Bool = false, level: Double = 0) -> Path {
        let filters = bands.filters(sampleRate: sampleRate)
        var curve = Path(), isDrawing = false
        for x in stride(from: 0.0, through: size.width, by: 2) {
            let frequency = min(20 * pow(1000, x / size.width), sampleRate * 0.499)
            let gain = filters.reduce(level) { $0 + $1.decibels(at: frequency, sampleRate: sampleRate) }
            let point = CGPoint(x: x, y: Self.y(gain.clamped(to: -Self.span...Self.span), size))
            if onlyWhereActive, abs(gain) < 0.15 { isDrawing = false; continue }
            if isDrawing { curve.addLine(to: point) } else { curve.move(to: point) }
            isDrawing = true
        }
        return curve
    }

    private func closed(_ curve: Path, _ size: CGSize) -> Path {
        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height / 2))
        area.addLine(to: CGPoint(x: 0, y: size.height / 2))
        area.closeSubpath()
        return area
    }
}

/// The song's main sounds, drawn behind the curves. The chosen one is in front in full color but see-through,
/// and the others are pale, with outlines that stay visible across it.
struct SpectrumFill: View {
    let model: LoopModel
    let view: FrequencyView

    var body: some View {
        let stems = model.stems, colors = model.colors, look = model.look
        if view == .live, model.isPlaying {
            TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                Canvas { context, size in
                    _ = timeline.date
                    guard let time = model.loopPosition else { return }
                    Self.draw(stems, look, colors, in: context, size: size) { $0.liveHeights(at: time) }
                }
            }
        } else {
            Canvas { context, size in
                Self.draw(stems, look, colors, in: context, size: size) { view == .heard ? $0.heardHeights : $0.sectionHeights }
            }
        }
    }

    private static func draw(
        _ stems: [ShownStem], _ look: StemLook, _ colors: StemColors, in context: GraphicsContext, size: CGSize,
        heights: (ShownStem) -> [(frequency: Double, height: Double)]
    ) {
        let drawn = (stems.filter { !$0.isChosen } + stems.filter(\.isChosen)).map {
            (area: area(heights($0), size), style: look.fill($0.id, colors))
        }
        for stem in drawn { context.fill(stem.area, with: .color(stem.style.fill)) }
        for stem in drawn { context.stroke(stem.area, with: .color(stem.style.edge), lineWidth: 1) }
    }

    private static func area(_ points: [(frequency: Double, height: Double)], _ size: CGSize) -> Path {
        guard let first = points.first, let last = points.last else { return Path() }
        var area = Path()
        area.move(to: CGPoint(x: EQCurveView.x(first.frequency, size), y: size.height))
        for point in points {
            let height = point.height * size.height * 0.9
            area.addLine(to: CGPoint(x: EQCurveView.x(point.frequency, size), y: size.height - height))
        }
        area.addLine(to: CGPoint(x: EQCurveView.x(last.frequency, size), y: size.height))
        area.closeSubpath()
        return area
    }
}

/// The notes a pitched sound plays: a faint line at each one, with its name at the top.
struct NoteMarks: View {
    let model: LoopModel
    let view: FrequencyView

    var body: some View {
        if let notes = model.notes?.notes {
            let color = model.colors[model.lead?.id]
            if view == .live, model.isPlaying {
                TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                    Canvas { context, size in
                        _ = timeline.date
                        guard let time = model.loopPosition else { return }
                        Self.draw(notes.map { ($0, $0.presence(at: time)) }, color, in: &context, size: size)
                    }
                }
            } else {
                // Notes that pass by quickly are left out, to keep the picture calm.
                Canvas { context, size in
                    Self.draw(notes.map { ($0, $0.share < 0.05 ? 0 : 0.3 + 0.7 * $0.share) }, color, in: &context, size: size)
                }
            }
        }
    }

    private static func draw(
        _ notes: [(note: PlayedNotes.Note, strength: Double)], _ color: Color, in context: inout GraphicsContext, size: CGSize
    ) {
        var labels: [Double] = []
        for (note, strength) in notes.filter({ $0.strength > 0 }).sorted(by: { $0.strength > $1.strength }) {
            let x = EQCurveView.x(note.frequency, size)
            context.stroke(
                Path { $0.move(to: CGPoint(x: x, y: 20)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                with: .color(color.opacity(0.4 * strength)), lineWidth: 1)
            // Names of the longest notes win where there is no room for all.
            guard !labels.contains(where: { abs($0 - x) < 24 }) else { continue }
            labels.append(x)
            context.draw(
                Text(note.name).font(.caption2).foregroundStyle(color.opacity(0.4 + 0.5 * strength)), at: CGPoint(x: x, y: 11))
        }
    }
}

extension [EQBand] {
    /// Leads in the order their first change was added.
    var leads: [(id: SongSounds.Sound.ID, name: String)] {
        reduce(into: []) { found, band in
            if let id = band.lead, !found.contains(where: { $0.id == id }) { found.append((id, band.leadName ?? id)) }
        }
    }
}

/// Says what the lines on the graph are. The brackets under it name the colors.
struct EQCurveKey: View {
    let bands: [EQBand]
    let curve: Curve
    let lead: SongSounds.Sound?
    let colors: StemColors
    let showsNotes: Bool
    var device: EQDevice?
    var hasHeadphone = false
    /// What the fills show, such as "In this section, taller is louder".
    let moment: String

    var body: some View {
        // The names of the lines matter more than the note, which goes first when there is no room.
        ViewThatFits(in: .horizontal) {
            row(showsMoment: true)
            row(showsMoment: false)
        }
    }

    private func row(showsMoment: Bool) -> some View {
        let changed = bands.filter { $0.gain != 0 }
        return HStack(spacing: 18) {
            if showsMoment { Text(moment).foregroundStyle(.secondary) }
            if hasHeadphone { item((EQCurveView.headphoneColor(colors), StrokeStyle(lineWidth: EQCurveView.headphoneWidth)), "Headphones") }
            if !changed.isEmpty || hasHeadphone {
                item(
                    curve == .full ? (.accentColor, StrokeStyle(lineWidth: StemLook.totalWidth)) : (.secondary, StemLook.unheardTotal),
                    curve == .full ? "Total" : "Total (not heard)")
            }
            if let device, curve == .full, !changed.isEmpty || hasHeadphone { item((.primary, StemLook.device), device.name) }
            if changed.contains(where: { colors.owner($0.lead) == nil }) {
                item((.gray, StrokeStyle(lineWidth: 2, dash: lead == nil && colors.open == nil ? [] : StemLook.dash)), colors.open == nil ? "Whole song" : "Everything else")
            }
            if showsNotes { item((colors[lead?.id].opacity(0.7), StrokeStyle(lineWidth: 1)), "Notes") }
        }
        .font(.callout)
        .lineLimit(1)
    }

    private func item(_ line: (color: Color, style: StrokeStyle), _ name: String) -> some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 26, y: 4)) }
                .stroke(line.color, style: line.style)
                .frame(width: 26, height: 8)
            Text(name)
        }
    }
}
