import Combine
import SwiftUI

/// One recording. Everything about its sound shares one frequency axis: what is heard, which sound plays there, and
/// what the EQ does about it.
struct LoopView: View {
    @Bindable var model: LoopModel
    let finder: SoundFinder
    let recording: Recording
    /// The name it was given, or when it was made.
    let title: String
    let isRecording: Bool
    @State private var selection: EQBand.ID?
    @State private var confirmsReset = false
    @State private var library = HeadphoneLibrary.shared
    @State private var showsHeadphones = false
    @State private var picksFile = false
    @State private var importing: HeadphoneImport?
    @State private var importProblem: String?
    @AppStorage("headphoneCurve") private var headphoneID = ""
    @AppStorage("usesHeadphoneCurve") private var usesHeadphone = false
    @AppStorage("eqDevice") private var deviceID = ""
    @AppStorage("frequencyView") private var frequencyView = FrequencyView.section

    /// The height left between the title and the player.
    @Environment(\.undoManager) private var undoManager
    @State private var canUndo = false
    @State private var room = 650.0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                levels
                VStack(spacing: 0) {
                    graph
                    FrequencyMap(model: model, selection: $selection, view: frequencyView, showsCards: model.lead != nil)
                }
                // Beside its card, and in view of the graph. Dragging a slider in the whole EQ must not move it, so there it comes last.
                if model.lead != nil { PointPanel(model: model, selection: $selection) }
                finding
                if model.lead != nil, let pile = model.pileUp { warning(pile) }
                HStack(spacing: 16) {
                    EQCurveKey(bands: model.settings.bands, curve: model.curve, lead: model.active, colors: model.colors,
                        showsNotes: model.notes != nil, device: visibleFit?.device, hasHeadphone: model.headphone != nil, moment: frequencyNote)
                        .layoutPriority(1)
                    Spacer()
                    Button("Add Point", systemImage: "plus") { selection = model.addBand() ?? selection }
                        .fixedSize()
                        .help(model.lead.map { "Adds a flat point for the \($0.name.lowercased())" } ?? "Adds a flat point for the whole song")
                    Button("Undo", systemImage: "arrow.uturn.backward") { undoManager?.undo() }
                        .labelStyle(.iconOnly)
                        .fixedSize()
                        .disabled(!canUndo)
                        .help("Undo the last EQ change (Command-Z)")
                    Menu("More EQ Actions", systemImage: "ellipsis.circle") {
                        Button("Reset EQ…") { confirmsReset = true }.disabled(model.settings.bands.isStarting)
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                if model.lead == nil {
                    EQSummary(model: model, selection: $selection, deviceID: $deviceID, isCompact: room < 700)
                    // Below the sliders, so that they stay put while one is dragged.
                    if let pile = model.pileUp { warning(pile) }
                }
                if model.lead == nil { PointPanel(model: model, selection: $selection) } else { StemPanel(model: model, selection: $selection) }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        // A scroll bar that comes and goes would change the graph's width.
        .scrollIndicators(.never)
        .onGeometryChange(for: Double.self) { $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom } action: { room = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) { PlaybackBar(model: model, isRecording: isRecording, levelNote: levelNote) }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)
                .merge(with: NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange), NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange))
                .receive(on: RunLoop.main)
        ) { _ in canUndo = undoManager?.canUndo ?? false }
        .onChange(of: undoManager, initial: true) { model.history.manager = undoManager }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { headphones }
            ToolbarItem(placement: .primaryAction) { ExportButton(model: model, title: title) }
        }
        .onChange(of: headphone, initial: true) { model.headphone = headphone }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.text]) { result in
            do {
                let url = try result.get()
                importing = HeadphoneImport(headphone: HeadphoneFile.headphone(from: url), fileName: url.lastPathComponent, file: try HeadphoneFile(contentsOf: url))
            } catch { importProblem = error.localizedDescription }
        }
        .sheet(item: $importing) { item in
            HeadphoneImportSheet(item: item, library: library) { curve in
                headphoneID = curve.id.uuidString
                usesHeadphone = true
            }
        }
        .alert("This headphone curve could not be imported", isPresented: Binding(get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
        } message: {
            Text(importProblem ?? "")
        }
        .onChange(of: deviceID, initial: true) { model.device = EQDevice.all.first { $0.id == deviceID } }
        .onChange(of: found) { if let found { model.use(found) } }
        .confirmationDialog("Reset the EQ for this recording?", isPresented: $confirmsReset) {
            Button("Reset EQ", role: .destructive) {
                selection = nil
                model.resetBands()
            }
        } message: {
            Text("This removes every point and sets both shelves to 0 dB. You can undo it.")
        }
    }

    /// The curve to use, once one is chosen and turned on.
    private var headphone: HeadphoneCurve? { usesHeadphone ? library.curves.first { $0.id.uuidString == headphoneID } : nil }

    /// The device's own line, only where it differs from the total.
    private var visibleFit: DeviceFit? { model.deviceFit.flatMap { $0.isSame ? nil : $0 } }

    private var headphones: some View {
        Button { showsHeadphones.toggle() } label: {
            Label(headphone?.name ?? "Headphones", systemImage: "headphones").labelStyle(.titleAndIcon).lineLimit(1)
        }
        .help(headphone == nil ? "Choose or import a headphone curve" : "The headphone curve in use")
        .popover(isPresented: $showsHeadphones, arrowEdge: .bottom) {
            HeadphonePicker(library: library, chosen: $headphoneID, isOn: $usesHeadphone) {
                showsHeadphones = false
                picksFile = true
            }
        }
    }

    /// Leaves room for the sliders under the graph. It depends only on the window, so nothing jumps when an element is chosen.
    static func graphHeight(in room: Double) -> Double { (room - 400).clamped(to: 200...560) }

    private var graph: some View {
        EQCurveView(
            bands: $model.settings.bands, selection: $selection,
            sampleRate: recording.sampleRate, curve: model.curve, own: model.ownSounds, look: model.look, colors: model.colors,
            shown: Set(model.shownPoints.map(\.id) + [model.settings.bands.bassShelf?.id, model.settings.bands.trebleShelf?.id].compactMap { $0 }),
            device: visibleFit?.bands, deviceShift: visibleFit?.shift ?? 0, headphone: model.headphone
        )
        .background {
            ZStack {
                SpectrumFill(model: model, view: frequencyView)
                NoteMarks(model: model, view: frequencyView)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .frame(height: Self.graphHeight(in: room))
    }

    // MARK: Which sound

    /// The elements, and what the graph shows of them.
    private var levels: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ElementBar(model: model, selection: $selection).fixedSize()
                Spacer(minLength: 0)
                frequencies.frame(height: 28)
            }
            VStack(alignment: .leading, spacing: 8) {
                ElementBar(model: model, selection: $selection)
                frequencies
            }
        }
    }

    private var frequencies: some View {
        Picker("Frequencies", selection: $frequencyView) {
            Text("Whole section").tag(FrequencyView.section)
            Text("Most heard").tag(FrequencyView.heard)
            Text("Live").tag(FrequencyView.live)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Whole section shows how loud each frequency is across the loop. Most heard shows what stays with you: held and strong notes count most, and gaps and covered notes count least. Live moves with the music.")
    }

    /// The song's sounds, once they have been found.
    private var found: SongSounds? {
        if case .ready(let sounds) = finder.statuses[recording.id] { sounds } else { nil }
    }

    /// Takes the brackets' place until the song's sounds are found.
    @ViewBuilder private var finding: some View {
        switch finder.statuses[recording.id] {
        case .ready:
            EmptyView()
        case .working(let amount):
            ProgressView(value: amount) { Text("Finding the elements in this recording") }.frame(maxWidth: 420)
        case .waiting:
            Text("Waiting for another recording to finish.").foregroundStyle(.secondary)
        case .failed(let reason):
            HStack {
                Label(reason, systemImage: "exclamationmark.triangle")
                findButton("Try Again")
            }
        case nil:
            if ModelFile.isInstalled {
                HStack {
                    findButton("Find Elements")
                    Text("Finds the voice, instruments and drums that carry this song, and shows where each one is.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("The separation model is not installed, so elements cannot be found yet.").foregroundStyle(.secondary)
            }
        }
    }

    private func findButton(_ title: String) -> some View {
        Button(title, systemImage: "waveform.badge.magnifyingglass") { finder.find(in: recording) }
    }

    // MARK: Words

    private var levelNote: String {
        let none = model.headphone == nil ? "No EQ" : "Baseline"
        let lowered = (model.level ?? 0) + (model.headphone?.level(sampleRate: recording.sampleRate) ?? 0)
        let room = lowered > -0.05 ? "" : " Everything plays \((-lowered).formatted(.number.precision(.fractionLength(1)))) dB lower, whatever the EQ, to leave room for boosts."
        guard let render = model.render, render[.none].audio !== render[.full].audio else {
            return model.headphone == nil
                ? "The EQ is flat, so every choice sounds the same." + room
                : "Only the headphone curve changes the sound so far, so every choice sounds the same." + room
        }
        if model.headphone != nil, let device = model.deviceFit?.device, model.settings.bands.allSatisfy({ $0.gain == 0 }) {
            return "Only the headphone curve changes the sound so far. Full EQ plays it as the \(device.name) would." + room
        }
        func amount(_ curve: Curve) -> String {
            let level = render[curve].level
            return level > -0.05
                ? "unchanged" : "\((-level).formatted(.number.precision(.fractionLength(1)))) dB quieter"
        }
        var levels = "\(none) plays \(amount(.none))"
        if let lead = model.lead { levels += "; \(lead.name.lowercased()) EQ plays \(amount(.source))" }
        levels += "; full EQ\(model.deviceFit.map { ", as on the \($0.device.name)," } ?? "") plays \(amount(.full))." + room
        let heard = render[model.curve]
        if model.curve != .none, heard.difference < Audibility.faint {
            return heard.audio === render[.none].audio
                ? "This EQ has no changes yet, so it sounds the same as \(model.headphone == nil ? "no EQ" : "the baseline")."
                : "This EQ changes the sound very little here, so it can be hard to hear. Make a change stronger to hear it clearly."
        }
        return model.settings.matchesLoudness
            ? "Matched so none wins by being louder. \(levels)"
            : "Not matched, so the louder one may seem better. \(levels)"
    }

    private var frequencyNote: String {
        switch frequencyView {
        case .section: "In this section, taller is louder"
        case .heard: "In this section, taller is heard more"
        case .live: model.isPlaying ? "Right now, taller is louder" : "Press Play to see it live"
        }
    }

    private func warning(_ pile: PileUp) -> some View {
        let names = pile.bands.map { band in band.leadName.map { "\($0) “\(band.shortTitle)”" } ?? "“\(band.shortTitle)”" }
        let amount = "\(pile.total.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always()))) dB"
        return Label(
            "\(names.formatted(.list(type: .and))) add up to \(amount) around \(LeadAdvice.hertz(pile.frequency)). "
                + (pile.total > 0 ? "That can make the rest of the song sound dull. " : "That can make the song sound thin. ")
                + "Turn one down or remove it.",
            systemImage: "exclamationmark.triangle.fill"
        )
        .fixedSize(horizontal: false, vertical: true)
    }
}
