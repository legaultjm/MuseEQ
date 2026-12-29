import SwiftUI

/// The selected point's settings.
struct PointPanel: View {
    @Bindable var model: LoopModel
    @Binding var selection: EQBand.ID?

    var body: some View {
        if let id = selection, let band = model.settings.bands.first(where: { $0.id == id }) {
            PointEditor(model: model, band: binding(for: band)) {
                selection = nil
                model.removeBand(id)
            }
            .panel()
        }
    }

    /// Looks the band up by identity, so the panel stays valid while bands are added or removed.
    private func binding(for band: EQBand) -> Binding<EQBand> {
        Binding(
            get: { model.settings.bands.first { $0.id == band.id } ?? band },
            set: { new in
                if let index = model.settings.bands.firstIndex(where: { $0.id == band.id }) { model.settings.bands[index] = new }
            })
    }
}

private extension View {
    func panel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What MuseEQ can say about the chosen sound.
struct StemPanel: View {
    let model: LoopModel
    @Binding var selection: EQBand.ID?

    var body: some View {
        if let lead = model.lead {
            VStack(alignment: .leading, spacing: 16) { details(lead) }.panel()
        }
    }

    @ViewBuilder private func details(_ lead: SongSounds.Sound) -> some View {
        HStack {
            Text(lead.name).font(.headline)
            Spacer()
            Button("Loop from \(ContentView.time(lead.strongest))") { model.moveLoop(to: lead.strongest) }
                .help("Moves the loop to where this element is strongest")
            if !model.leadBands.isEmpty {
                Button("Remove All Points") {
                    selection = nil
                    model.removeLeadBands()
                }
                .help("Removes every point made for the \(lead.name.lowercased())")
            }
        }
        if let advice = model.advice {
            section("Why the \(lead.name.lowercased()) can stand out here", advice.why.joined(separator: " "))
            if !advice.inTheWay.isEmpty { section("What gets in the way", advice.inTheWay) }
            if !model.openMoves.isEmpty { suggestions }
            if advice.moves.isEmpty, !advice.inTheWay.isEmpty {
                Text("No EQ change would favor it clearly over everything else in this section.").foregroundStyle(.secondary)
            }
        } else {
            ProgressView("Studying the \(lead.name.lowercased())").controlSize(.small)
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.semibold)
            Text(text)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Changes to try").fontWeight(.semibold)
                Text("Each one affects the whole song, so judge it with all elements playing.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.openMoves) { move in
                let fitted = model.bands(for: move)
                let refusal = model.refusal(adding: move.bands.count)
                HStack(alignment: .top, spacing: 12) {
                    Button("Add", systemImage: "plus") { selection = model.add(move) ?? selection }
                        .disabled(refusal != nil)
                        .accessibilityLabel("Add: \(move.title)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(move.title)
                        Text(move.reason).font(.callout).foregroundStyle(.secondary)
                        if let refusal {
                            LimitBadge(refusal).padding(.top, 2)
                        } else if fitted != move.bands, let gain = fitted.first?.gain {
                            LimitBadge("Limited to \(LeadAdvice.signed(gain))").padding(.top, 2)
                            Text("Your other changes already work on this range. Turn one down to make room for more.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// One point: how strong it is, exactly where it is, and which other sounds it moves.
private struct PointEditor: View {
    let model: LoopModel
    @Binding var band: EQBand
    let remove: () -> Void

    var body: some View {
        let pile = model.pileUp
        let isOver = pile?.bands.contains { $0.id == band.id } == true
        let isShelf = model.settings.bands.isShelf(band.id)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(band.leadName ?? "Whole song"): \(band.title ?? band.shortTitle)").font(.headline)
                Spacer()
                if isShelf {
                    Button("Set to 0 dB") { band.gain = 0 }.disabled(band.gain == 0)
                } else {
                    Button("Remove Point", action: remove)
                }
            }
            HStack(spacing: 10) {
                Slider(value: strength, in: range) {
                    Text("Amount")
                } minimumValueLabel: {
                    Text(range.lowerBound < 0 ? "Lower" : "Less")
                } maximumValueLabel: {
                    Text(range.lowerBound < 0 ? "Raise" : "More")
                }
                .labelsHidden()
                .tint(isOver ? .red : nil)
                .frame(minWidth: 200, maxWidth: 420)
                Text(LeadAdvice.signed(band.gain)).monospacedDigit()
                    .foregroundStyle(isOver ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    .frame(width: 66, alignment: .trailing)
                Spacer(minLength: 12)
                field("Frequency (Hz)", $band.frequency, EQBand.frequencyRange, digits: 0)
                field("Q", $band.q, EQBand.qRange, digits: 2)
                    .help("A low Q is wide and gentle. A high Q is narrow.")
            }
            if let pile, isOver {
                LimitBadge("Over the limit by \(pile.excess.formatted(.number.precision(.fractionLength(1)))) dB around \(LeadAdvice.hertz(pile.frequency))")
            }
            Text(reach).foregroundStyle(.secondary)
        }
    }

    /// The EQ is for the whole song, so say what else moves.
    private var reach: String {
        guard band.gain != 0 else { return "This point is flat, so it changes nothing yet." }
        let changes = model.reach(of: band)
        guard !changes.isEmpty else { return "This point affects the whole song." }
        let named = model.stemSounds.compactMap { sound in changes[sound.id].map { (sound.name, $0) } }.sorted { abs($0.1) > abs($1.1) }
        return "In the whole song, this changes: " + named.map { "\($0.0) \(LeadAdvice.signed($0.1))" }.joined(separator: ", ") + "."
    }

    /// A suggestion keeps its direction, even when it passes through zero. Your own points and the shelves go both ways.
    private var range: ClosedRange<Double> { band.title == nil ? EQBand.gainRange : 0...EQBand.gainRange.upperBound }
    private var strength: Binding<Double> {
        let (isFree, lowers) = (band.title == nil, band.lowers)
        return Binding(
            get: { isFree ? band.gain : abs(band.gain) },
            set: { value in
                let amount = (value * 10).rounded() / 10
                band.gain = !isFree && lowers ? -amount : amount
            })
    }

    private func field(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, digits: Int) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(.secondary).fixedSize()
            TextField(
                name,
                value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0.clamped(to: range) }),
                format: .number.precision(.fractionLength(0...digits)).grouping(.never)
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 58)
        }
    }
}

/// Marks a change held back by a limit, or one that goes past it.
struct LimitBadge: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.octagon.fill")
            .font(.callout.weight(.semibold))
            .foregroundStyle(.red)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.red.opacity(0.15), in: Capsule())
    }
}
