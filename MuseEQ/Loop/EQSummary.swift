import SwiftUI

/// The whole EQ as a row of vertical sliders from low to high, and how it comes out on a device with fewer points.
struct EQSummary: View {
    @Bindable var model: LoopModel
    @Binding var selection: EQBand.ID?
    @Binding var deviceID: String
    /// Shorter sliders, for a small window.
    var isCompact = false
    private var height: Double { isCompact ? 96 : 132 }
    /// Which of the two is shown once a device is chosen.
    @State private var showsDevice = true

    var body: some View {
        // Until the fit for a newly chosen device is ready, keep showing the song's own points.
        let fit = model.device == nil ? nil : model.deviceFit.flatMap { $0.device == model.device ? $0 : nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("Whole EQ").font(.headline)
                if let device = model.device {
                    Picker("Show", selection: $showsDevice) {
                        Text("Your EQ").tag(false)
                        Text("On \(device.name)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                Spacer(minLength: 12)
                Picker("Fit to", selection: $deviceID) {
                    Text("No device limit").tag("")
                    Divider()
                    ForEach(EQDevice.all) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                .help("Makes the full EQ fit what a device can do. Your own points stay as they are.")
            }
            if let fit, showsDevice {
                faders(fit.points.map(column), namesFirst: fit.isDirect)
                Text(words(fit)).fixedSize(horizontal: false, vertical: true)
            } else {
                faders(ordered.map(column), namesFirst: true)
                if let headphone = model.headphone {
                    Text("The headphone curve for \(headphone.name) is added underneath. These sliders do not change it.")
                }
                Text(model.stemSounds.isEmpty
                    ? "Drag a slider to change that point, or click it for exact settings. Every point changes the whole song."
                    : "Drag a slider to change that point, or click it for exact settings. Click a bracket to work on one element.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Every point from low to high, between the two shelves.
    private var ordered: [EQBand] {
        let bands = model.settings.bands
        return [bands.bassShelf].compactMap { $0 } + model.shownPoints + [bands.trebleShelf].compactMap { $0 }
    }

    // MARK: Columns

    private struct Column: Identifiable {
        let id: String
        let title: String
        let owner: String
        let band: EQBand
        let color: Color
        /// Nil for a device's settings, which follow from the song's own points.
        var edits: EQBand.ID?
    }

    private func column(_ band: EQBand) -> Column {
        Column(id: band.id.uuidString, title: band.shortTitle, owner: band.leadName ?? "Whole song", band: band,
            color: model.colors[band.lead], edits: band.id)
    }

    private func column(_ point: DeviceFit.Point) -> Column {
        let names = point.sources.map { $0.leadName ?? "Whole song" }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return Column(id: point.name, title: point.name, owner: names.isEmpty ? "Whole song" : names.joined(separator: " + "),
            band: point.band, color: model.colors[point.sources.first?.lead])
    }

    /// The stem's name heads each slider, unless a device's points stand in for several stems at once. Those longer
    /// lists go underneath.
    private func faders(_ columns: [Column], namesFirst: Bool) -> some View {
        HStack(alignment: .top, spacing: 4) {
            scale(namesFirst: namesFirst)
            ForEach(columns) { column in
                VStack(spacing: 3) {
                    if namesFirst { stemName(column.owner).fontWeight(.semibold) }
                    Text(column.title).fontWeight(namesFirst ? .regular : .semibold)
                    Text(LeadAdvice.signed(column.band.gain)).monospacedDigit()
                        .foregroundStyle(isOver(column) ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    Fader(
                        gain: column.band.gain, color: isOver(column) ? .red : column.color, range: range(column),
                        isSelected: column.edits != nil && column.edits == selection,
                        name: "\(column.owner): \(column.title), \(LeadAdvice.hertz(column.band.frequency))", height: height,
                        select: { selection = column.edits }, set: { set($0, on: column.edits) })
                    Text(LeadAdvice.hertz(column.band.frequency)).monospacedDigit()
                    Text("Q \(column.band.q.formatted(.number.precision(.fractionLength(1...2))))")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    if !namesFirst { stemName(column.owner, .top).font(.caption).foregroundStyle(.secondary) }
                }
                .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: 110)
                .contentShape(.rect)
                .onTapGesture { if let id = column.edits { selection = selection == id ? nil : id } }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func stemName(_ name: String, _ alignment: Alignment = .bottom) -> some View {
        // Two lines for every name, so that the sliders line up.
        ZStack(alignment: alignment) {
            Text(" ").lineLimit(2, reservesSpace: true)
            Text(name).lineLimit(2).multilineTextAlignment(.center)
        }
        .help(name)
    }

    private func scale(namesFirst: Bool) -> some View {
        VStack(spacing: 3) {
            if namesFirst { stemName(" ") }
            Text(" ")
            Text("dB").foregroundStyle(.secondary)
            ZStack {
                ForEach([12.0, 6, 0, -6, -12], id: \.self) { gain in
                    Text(gain.formatted(.number.sign(strategy: .always(includingZero: false))))
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .position(x: 14, y: Fader.y(gain, in: height))
                }
            }
            .frame(width: 28, height: height)
        }
        .font(.callout)
        .accessibilityHidden(true)
    }

    private func isOver(_ column: Column) -> Bool {
        column.edits.map { id in model.pileUp?.bands.contains { $0.id == id } == true } ?? false
    }

    /// A suggestion keeps its direction. A device's settings cannot be moved.
    private func range(_ column: Column) -> ClosedRange<Double>? { column.edits == nil ? nil : column.band.gains }

    private func set(_ gain: Double, on id: EQBand.ID?) {
        guard let index = model.settings.bands.firstIndex(where: { $0.id == id }) else { return }
        model.settings.bands[index].gain = gain
    }

    // MARK: Words

    private func words(_ fit: DeviceFit) -> String {
        let changes = model.settings.bands.filter { $0.gain != 0 }.count
        let hasHeadphone = model.headphone != nil
        guard changes > 0 || hasHeadphone else { return "\(fit.device.name) has \(fit.device.summary). Your EQ is flat, so there is nothing to set yet." }
        func decibels(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) dB" }
        var words = "\(fit.device.name) has \(fit.device.summary). "
        if fit.isDirect {
            words += hasHeadphone
                ? "Every change and every part of the headphone curve fits as its own point. " : "Every change fits as its own point. "
        } else {
            let used = fit.bands.filter { $0.gain != 0 }.count
            let all = "\(changes) \(changes == 1 ? "change" : "changes")"
            let what = !hasHeadphone ? "Your \(all) \(changes == 1 ? "does" : "do")"
                : changes == 0 ? "The headphone curve does" : "The headphone curve and your \(all) do"
            words += "\(what) not fit \(hasHeadphone && changes == 0 ? "as it is" : changes == 1 && !hasHeadphone ? "as it is" : "as they are"), so \(used) \(used == 1 ? "point comes" : "points come") as close as the device can: "
            words += "usually within \(decibels(max(0.1, fit.tone))) in overall tone, and \(decibels(fit.largest)) off at most, around \(LeadAdvice.hertz(fit.place)). "
            if hasHeadphone, changes > 0 { words += "Broad tone and the places you changed came first. " }
            if abs(fit.shift) >= 0.3 { words += "The device will play \(decibels(abs(fit.shift))) \(fit.shift > 0 ? "louder" : "quieter") overall, which is left out here. " }
        }
        words += "Full EQ now plays this version."
        if fit.headroom >= 0.5 {
            let room = decibels((fit.headroom * 2).rounded(.up) / 2)
            words += fit.device.usesVolume
                ? " Keep its volume at least \(room) below the maximum so the boosts cannot distort."
                : " On the device, turn the level down by \(room) so the boosts cannot distort."
        }
        return words
    }
}

/// One vertical slider, marked at 0 dB. It moves by how far it is dragged, so a click alone never changes the sound.
private struct Fader: View {
    let gain: Double
    let color: Color
    /// What it can be set to, or nil if it only shows a setting.
    let range: ClosedRange<Double>?
    let isSelected: Bool
    let name: String
    let height: Double
    let select: () -> Void
    let set: (Double) -> Void

    private static let inset = 9.0
    static func y(_ gain: Double, in height: Double) -> Double { height / 2 - gain / 12 * (height / 2 - inset) }

    @State private var start: Double?

    var body: some View {
        let place = Self.y(gain.clamped(to: EQBand.gainRange), in: height)
        ZStack {
            Capsule().fill(.quaternary).frame(width: 4)
            Rectangle().fill(.secondary).frame(width: 18, height: 1)
            Capsule().fill(color)
                .frame(width: 4, height: abs(place - height / 2))
                .position(x: 22, y: (place + height / 2) / 2)
            RoundedRectangle(cornerRadius: 4).fill(color)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2) }
                .frame(width: range == nil ? 20 : 30, height: range == nil ? 6 : 14)
                .position(x: 22, y: place)
        }
        .frame(width: 44, height: height)
        .selectionCue(isSelected, color: color, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { drag in
                    guard let range else { return }
                    if start == nil {
                        start = gain
                        select()
                    }
                    let moved = -drag.translation.height / (height / 2 - Self.inset) * 12
                    set(((((start ?? gain) + moved) * 10).rounded() / 10).clamped(to: range))
                }
                .onEnded { _ in start = nil },
            isEnabled: range != nil)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(LeadAdvice.signed(gain))
        .accessibilityAction { select() }
        .accessibilityAdjustableAction { direction in
            guard let range else { return }
            set((gain + (direction == .increment ? 0.5 : -0.5)).clamped(to: range))
        }
    }
}
