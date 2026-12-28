import SwiftUI

struct LoopView: View {
    @Bindable var model: LoopModel
    let finder: SoundFinder
    let recording: Recording
    let isRecording: Bool
    @State private var selection: EQBand.ID?
    @State private var confirmsReset = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                WaveformView(model: model)
                loopControls
                Divider()
                LeadsView(loop: model, finder: finder, recording: recording)
                Divider()
                listening
                EQCurveView(
                    bands: $model.settings.bands, selection: $selection,
                    sampleRate: recording.sampleRate, isActive: model.usesCurve
                )
                .frame(height: 240)
                bands
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
            }
            .padding(20)
        }
        .navigationTitle(recording.name)
    }

    private var loopControls: some View {
        HStack(spacing: 16) {
            Button(action: model.togglePlayback) {
                Label(
                    model.isPlaying ? "Stop" : "Play Loop",
                    systemImage: model.isPlaying ? "stop.fill" : "repeat"
                )
                .frame(minWidth: 90)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(isRecording)

            Text(
                "\(ContentView.time(model.settings.start)) to \(ContentView.time(model.settings.start + model.settings.length))"
            )
            .monospacedDigit()
            if model.lengthRange.lowerBound < model.lengthRange.upperBound {
                Slider(
                    value: Binding(
                        get: { model.settings.length }, set: { model.setLength($0.rounded()) }),
                    in: model.lengthRange
                ) { Text("Length") }
                .frame(maxWidth: 240)
                Text("\(Int(model.settings.length)) s").monospacedDigit()
            }
            Spacer()
        }
    }

    private var listening: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Picker("Listen with", selection: $model.usesCurve) {
                    Text("No curve").tag(false)
                    Text("Full curve").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Toggle("Match loudness", isOn: $model.settings.matchesLoudness)
                Spacer()
            }
            Text(levelNote).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var levelNote: String {
        guard let render = model.render, render.noCurve !== render.fullCurve else {
            return model.heard == nil
                ? "The curve is flat, so both choices play your recording untouched."
                : "The curve is flat, so both choices play this sound the same."
        }
        func amount(_ level: Double) -> String {
            level > -0.05 ? "unchanged" : "\((-level).formatted(.number.precision(.fractionLength(1)))) dB quieter"
        }
        let levels =
            "No curve plays \(amount(render.noCurveLevel)); full curve plays \(amount(render.fullCurveLevel))."
        return model.settings.matchesLoudness
            ? "Matched so neither wins by being louder. \(levels)"
            : "Not matched, so the louder one may seem better. \(levels)"
    }

    private var bands: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Band")
                    Text("Shape")
                    Text("Frequency (Hz)")
                    Text("Gain (dB)")
                    Text("Q")
                    Text("")
                }
                .font(.callout).foregroundStyle(.secondary)
                ForEach(Array(model.settings.bands.enumerated()), id: \.element.id) { index, band in
                    BandRow(number: index + 1, band: binding(for: band)) {
                        model.removeBand(band.id)
                    }
                }
            }
            HStack {
                Button("Add Band", systemImage: "plus", action: model.addBand)
                    .disabled(model.settings.bands.count >= LoopModel.maximumBands)
                Button("Reset EQ") { confirmsReset = true }
                    .disabled(model.settings.bands == EQBand.starting)
            }
        }
        .confirmationDialog("Reset the EQ for this recording?", isPresented: $confirmsReset) {
            Button("Reset EQ", role: .destructive) { model.settings.bands = EQBand.starting }
        } message: {
            Text("This replaces all bands with the flat starting set.")
        }
    }

    /// Looks the band up by identity, so a row stays valid while bands are added or removed.
    private func binding(for band: EQBand) -> Binding<EQBand> {
        Binding(
            get: { model.settings.bands.first { $0.id == band.id } ?? band },
            set: { new in
                if let index = model.settings.bands.firstIndex(where: { $0.id == band.id }) {
                    model.settings.bands[index] = new
                }
            })
    }
}

private struct BandRow: View {
    let number: Int
    @Binding var band: EQBand
    let remove: () -> Void

    var body: some View {
        GridRow {
            Text("\(number)").monospacedDigit()
            Picker("Shape", selection: $band.shape) {
                Text("Low shelf").tag(EQBand.Shape.lowShelf)
                Text("Peak").tag(EQBand.Shape.peak)
                Text("High shelf").tag(EQBand.Shape.highShelf)
            }
            .labelsHidden().fixedSize()
            field("Frequency", $band.frequency, EQBand.frequencyRange, digits: 0)
            HStack {
                Slider(value: Binding(get: { band.gain }, set: { band.gain = ($0 * 10).rounded() / 10 }),
                    in: EQBand.gainRange
                ) { Text("Gain") }
                .labelsHidden()
                .frame(minWidth: 120)
                field("Gain", $band.gain, EQBand.gainRange, digits: 1)
            }
            field("Q", $band.q, EQBand.qRange, digits: 2)
            Button("Remove band \(number)", systemImage: "minus.circle", action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }

    private func field(
        _ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, digits: Int
    ) -> some View {
        TextField(
            name,
            value: Binding(
                get: { value.wrappedValue }, set: { value.wrappedValue = $0.clamped(to: range) }),
            format: .number.precision(.fractionLength(0...digits)).grouping(.never)
        )
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .frame(width: 64)
    }
}
