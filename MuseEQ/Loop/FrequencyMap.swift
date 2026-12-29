import SwiftUI

/// Under the graph, on the same frequency axis: a bracket for each stem where the graph shows it, then a card for each EQ point
/// of the chosen one.
/// Fine lines tie every card to its exact place on the graph.
struct FrequencyMap: View {
    @Bindable var model: LoopModel
    @Binding var selection: EQBand.ID?
    /// What the graph shows, which the brackets have to match.
    let view: FrequencyView
    /// Off while the whole EQ is laid out below.
    var showsCards = true

    @State private var width = 800.0

    /// A point as a card: one that is set, or a suggestion to add.
    private struct Card: Identifiable {
        let band: EQBand
        var move: LeadAdvice.Move?
        /// A suggestion made weaker than it should be, because of the boost limit.
        var isLimited = false
        var id: EQBand.ID { band.id }
    }

    var body: some View {
        let colors = model.colors
        let stems = model.stems.compactMap { stem in
            let ranges = stem.ranges(in: view)
            return stem.id.isEmpty || ranges.isEmpty ? nil : Placed(stem: stem, ranges: ranges)
        }
        // Moving brackets each keep a row of their own, so that none has to jump out of another's way.
        let lanes = view == .live ? Array(stems.indices) : MapLayout.lanes(stems.map { spans($0.stem.name, $0.ranges) }, gap: 10)
        let shelves = showsCards ? [model.settings.bands.bassShelf, model.settings.bands.trebleShelf].compactMap { $0 } : []
        let cards = showsCards ? cards : []
        let places = MapLayout.cards(cards.map { x($0.band.frequency) }, width: width)
        let bracketsHeight = Double((lanes.max() ?? -1) + 1) * MapLayout.lane + 10
        let rows = (places.map(\.row).max() ?? 0) + 1
        let cardsTop = bracketsHeight + 22
        let height = showsCards ? cardsTop + Double(rows) * (MapLayout.cardHeight + 6) : bracketsHeight
        let selected = model.settings.bands.first { $0.id == selection }
        let reach = selected.map(model.reach) ?? [:]
        let over = Set(model.pileUp?.bands.map(\.id) ?? [])

        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for (card, place) in zip(cards, places) {
                    lead(from: x(card.band.frequency), to: place.x, top: cardsTop + Double(place.row) * (MapLayout.cardHeight + 6),
                        bend: bracketsHeight, color: colors[card.band.lead], isStrong: card.id == selection, in: context)
                }
                for (index, shelf) in shelves.enumerated() {
                    lead(from: x(shelf.frequency), to: index == 0 ? MapLayout.cardWidth / 2 : width - MapLayout.cardWidth / 2, top: cardsTop,
                        bend: bracketsHeight, color: .gray, isStrong: shelf.id == selection, in: context)
                }
            }
            .accessibilityHidden(true)

            if view == .live, model.isPlaying {
                TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
                    // The timeline's date is what makes this run again.
                    let time = timeline.date > .distantPast ? model.loopPosition : nil
                    brackets(stems.map { Placed(stem: $0.stem, ranges: $0.stem.ranges(in: .live, at: time ?? 0), usual: $0.ranges) }, lanes, colors, reach)
                }
            } else {
                brackets(stems, lanes, colors, reach)
            }
            ForEach(Array(shelves.enumerated()), id: \.element.id) { index, shelf in
                card(Card(band: shelf), color: .gray, isOver: over.contains(shelf.id))
                    .position(x: index == 0 ? MapLayout.cardWidth / 2 : width - MapLayout.cardWidth / 2, y: cardsTop + MapLayout.cardHeight / 2)
            }
            ForEach(Array(zip(cards, places)), id: \.0.id) { item, place in
                card(item, color: colors[item.band.lead], isOver: over.contains(item.id))
                    .position(x: place.x, y: cardsTop + Double(place.row) * (MapLayout.cardHeight + 6) + MapLayout.cardHeight / 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }

    private func x(_ frequency: Double) -> Double { EQCurveView.x(frequency, CGSize(width: width, height: 1)) }

    /// The points in use and the suggestions, from low to high.
    private var cards: [Card] {
        let set = model.shownPoints.map { Card(band: $0) }
        let open = model.openMoves.flatMap { move in
            let fitted = model.bands(for: move)
            return fitted.map { band in
                var band = band
                band.lead = model.lead?.id
                return Card(band: band, move: move, isLimited: fitted != move.bands)
            }
        }
        return (set + open).sorted { $0.band.frequency < $1.band.frequency }
    }

    private func lead(
        from start: Double, to end: Double, top: Double, bend: Double, color: Color, isStrong: Bool, in context: GraphicsContext
    ) {
        let path = Path {
            $0.move(to: CGPoint(x: start, y: 0))
            $0.addLine(to: CGPoint(x: start, y: bend))
            $0.addLine(to: CGPoint(x: end, y: bend + 18))
            $0.addLine(to: CGPoint(x: end, y: top))
        }
        context.stroke(
            path, with: .color(color.opacity(isStrong ? 1 : 0.55)),
            style: isStrong ? StrokeStyle(lineWidth: 1.5) : StrokeStyle(lineWidth: 1, dash: [2, 3]))
    }

    // MARK: Brackets

    /// A stem and where the graph shows it.
    private struct Placed {
        let stem: ShownStem
        let ranges: [ClosedRange<Double>]
        /// Where it is in the whole section, for moments when it is silent.
        var usual: [ClosedRange<Double>] = []
    }

    private func brackets(_ stems: [Placed], _ lanes: [Int], _ colors: StemColors, _ reach: [SongSounds.Sound.ID: Double]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(stems, lanes)), id: \.0.stem.id) { item, lane in
                let isSilent = item.ranges.isEmpty, ranges = isSilent ? item.usual : item.ranges
                bracket(item.stem, ranges, top: Double(lane) * MapLayout.lane + 6, color: colors[item.stem.id], change: reach[item.stem.id])
                    .opacity(isSilent ? 0.35 : 1)
                    .animation(.easeOut(duration: 0.2), value: ranges)
            }
        }
    }

    private func nameWidth(_ name: String) -> Double { Double(name.count) * 7.5 + 64 }

    /// The room each of a stem's brackets takes, at least as wide as its name.
    private func spans(_ name: String, _ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        ranges.map { range in
            let (low, high) = (x(range.lowerBound), x(range.upperBound))
            let half = max(high - low, nameWidth(name)) / 2
            let middle = ((low + high) / 2).clamped(to: min(half, width / 2)...max(width - half, width / 2))
            return min(low, middle - half)...max(high, middle + half)
        }
    }

    private func bracket(_ stem: ShownStem, _ ranges: [ClosedRange<Double>], top: Double, color: Color, change: Double?) -> some View {
        let isActive = model.look.isActive(stem.id)
        return ZStack(alignment: .topLeading) {
            if ranges.count > 1 {
                // The same sound, heard in separate places.
                Path { line in
                    for (one, next) in zip(ranges, ranges.dropFirst()) {
                        line.move(to: CGPoint(x: x(one.upperBound), y: top + 6))
                        line.addLine(to: CGPoint(x: x(next.lowerBound), y: top + 6))
                    }
                }
                .stroke(color.opacity(isActive ? 0.7 : 0.35), style: StrokeStyle(lineWidth: 1, dash: [1, 5]))
                .allowsHitTesting(false)
            }
            ForEach(Array(zip(ranges, spans(stem.name, ranges)).enumerated()), id: \.offset) { index, item in
                let (range, span) = item
                let (low, high) = (x(range.lowerBound) - span.lowerBound, x(range.upperBound) - span.lowerBound)
                Button { choose(stem.id) } label: {
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(color.opacity(stem.isChosen ? 0.2 : change == nil ? 0.001 : 0.1))
                        BracketLine(low: low, high: high).stroke(color.opacity(isActive ? 1 : 0.5), lineWidth: isActive ? 2.5 : 1.5)
                        HStack(spacing: 5) {
                            Text(stem.name).fontWeight(stem.isChosen ? .semibold : .regular)
                                .foregroundStyle(isActive || change != nil ? .primary : .secondary)
                            if let change { Text(LeadAdvice.signed(change)).monospacedDigit().foregroundStyle(.secondary) }
                        }
                        .font(.callout).lineLimit(1).fixedSize()
                        .frame(width: span.upperBound - span.lowerBound)
                        .offset(y: 9)
                    }
                    .frame(width: span.upperBound - span.lowerBound, height: MapLayout.lane - 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .selectionCue(stem.isChosen, color: color, in: RoundedRectangle(cornerRadius: 4))
                .help(help(stem, ranges, change: change))
                .accessibilityLabel(stem.name)
                .accessibilityValue(change.map { "The selected point changes it by \(LeadAdvice.signed($0))" } ?? "")
                .accessibilityAddTraits(stem.isChosen ? .isSelected : [])
                .accessibilityHidden(index > 0)
                .offset(x: span.lowerBound, y: top)
            }
        }
    }

    private func help(_ stem: ShownStem, _ ranges: [ClosedRange<Double>], change: Double?) -> String {
        let places = ranges.map { "\(LeadAdvice.hertz($0.lowerBound)) to \(LeadAdvice.hertz($0.upperBound))" }
        return "\(stem.name): mostly heard from \(places.formatted(.list(type: .and)))."
            + (change.map { " The selected point changes it by \(LeadAdvice.signed($0))." } ?? "")
    }

    private func choose(_ id: SongSounds.Sound.ID) {
        guard let sound = model.stemSounds.first(where: { $0.id == id }) else { return }
        selection = nil
        // Clicking the chosen one again goes back a step.
        if model.active == sound { model.choose(model.openGroup == nil ? nil : model.chosenEntry?.sound) } else { model.choose(sound) }
    }

    // MARK: Cards

    private func card(_ card: Card, color: Color, isOver: Bool) -> some View {
        let isSelected = selection == card.id
        let refusal = card.move.flatMap { model.refusal(adding: $0.bands.count) }
        // The group's own points stay in view behind a chosen part, but quieter.
        let isPale = card.move == nil && card.band.lead != nil && !model.look.isActive(model.colors.owner(card.band.lead))
        let isBlocked = isOver || refusal != nil || card.isLimited
        return Button {
            if let move = card.move { selection = model.add(move) ?? selection } else { selection = isSelected ? nil : card.id }
        } label: {
            VStack(spacing: 1) {
                Text(card.band.shortTitle).fontWeight(.semibold)
                    .foregroundStyle(isPale ? .secondary : .primary)
                Text(LeadAdvice.hertz(card.band.frequency)).font(.caption).foregroundStyle(.secondary)
                Group {
                    if card.move != nil {
                        Text(refusal == nil ? "Add \(LeadAdvice.signed(card.band.gain))" : "No room")
                    } else {
                        Text(LeadAdvice.signed(card.band.gain))
                    }
                }
                .monospacedDigit()
                .foregroundStyle(isBlocked ? AnyShapeStyle(.red) : isPale ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            }
            .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 4)
            .frame(width: MapLayout.cardWidth, height: MapLayout.cardHeight)
            .background {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                if card.move == nil { RoundedRectangle(cornerRadius: 6).fill(color.opacity(isSelected ? 0.3 : 0.1)) }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    isOver ? .red : color.opacity(isPale ? 0.5 : 1),
                    style: StrokeStyle(lineWidth: isSelected ? 2.5 : 1.25, dash: card.move == nil ? [] : [4, 3]))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .selectionCue(isSelected, color: color, in: RoundedRectangle(cornerRadius: 6))
        .help(refusal ?? card.move?.reason ?? (card.band.leadName.map { "\($0): \(card.band.title ?? "your own point")" } ?? "For the whole song"))
        .accessibilityLabel(
            "\(card.move == nil ? "" : "Add ")\(card.band.leadName ?? (card.move == nil ? "Whole song" : model.lead?.name ?? "")): \(card.band.title ?? card.band.shortTitle), \(LeadAdvice.hertz(card.band.frequency))")
        .accessibilityValue(LeadAdvice.signed(card.band.gain))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The line of a bracket. Its ends can move smoothly.
private struct BracketLine: Shape {
    var low: Double
    var high: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(low, high) }
        set { (low, high) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: low, y: 0))
            $0.addLine(to: CGPoint(x: low, y: 6))
            $0.addLine(to: CGPoint(x: high, y: 6))
            $0.addLine(to: CGPoint(x: high, y: 0))
        }
    }
}

/// Places brackets and cards along the frequency axis so that none overlap.
enum MapLayout {
    static let lane = 28.0
    static let cardWidth = 88.0
    static let cardHeight = 58.0
    static let gap = 6.0

    /// The first row where each stem's brackets fit without touching another's.
    static func lanes(_ stems: [[ClosedRange<Double>]], gap: Double) -> [Int] {
        var taken: [[ClosedRange<Double>]] = []
        return stems.map { spans in
            let free = taken.firstIndex { row in
                !row.contains { other in spans.contains { $0.lowerBound < other.upperBound + gap && other.lowerBound < $0.upperBound + gap } }
            }
            guard let free else {
                taken.append(spans)
                return taken.count - 1
            }
            taken[free] += spans
            return free
        }
    }

    /// Where the cards go, given where their points are from low to high. Each stays as close to its point as the
    /// others allow, in order, between the two shelves. They take turns over more rows when one is too narrow.
    static func cards(_ points: [Double], width: Double) -> [(x: Double, row: Int)] {
        let step = cardWidth + gap
        let low = cardWidth * 1.5 + gap, high = max(low, width - low)
        let room = max(1, Int((high - low) / step) + 1)
        let rows = max(1, (points.count + room - 1) / room)
        var places = points.indices.map { (x: 0.0, row: $0 % rows) }
        for row in 0..<rows {
            let members = Array(stride(from: row, to: points.count, by: rows))
            var line = members.map { points[$0].clamped(to: low...high) }
            for i in line.indices.dropFirst() { line[i] = max(line[i], line[i - 1] + step) }
            if let last = line.last, last > high {
                line[line.count - 1] = high
                for i in line.indices.dropLast().reversed() { line[i] = min(line[i], line[i + 1] - step) }
            }
            for (place, member) in zip(line, members) { places[member].x = place }
        }
        return places
    }
}
