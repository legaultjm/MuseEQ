import SwiftUI

/// The bottom of the window: where the loop is, what is heard, and with which EQ. These are used more than anything
/// else in the app, so they are the largest controls and never move.
struct PlaybackBar: View {
    @Bindable var model: LoopModel
    let isRecording: Bool
    let levelNote: String
    @State private var showsLevels = false
    /// The last time one of the choices was pressed here, or by its key.
    @State private var chosen = LastPress()
    @Namespace private var outlines
    @Environment(\.accessibilityReduceMotion) private var isReduced

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if model.isSilentAlone, let lead = model.lead { silence(lead) }
                if let down = model.render?.turnedDown, down >= 0.1 {
                    Label("These boosts are too strong to play cleanly, so the whole song is turned down \(down.formatted(.number.precision(.fractionLength(1)))) dB",
                        systemImage: "speaker.wave.1.fill")
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                WaveformView(model: model)
                section
                HStack(alignment: .bottom, spacing: 16) {
                    play
                    // Two choices beside three, so that all five are equally wide.
                    Shares(parts: [2, 3], spacing: 16) {
                        listen
                        equalizer
                    }
                }
                Text(sentence).lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.opacity).animation(.easeInOut(duration: 0.3), value: sentence)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .background(.bar)
        .background(PlayerKeys { press($0) })
    }

    private var sentence: String {
        Listening.words(
            isPlaying: model.isPlaying, element: model.lead?.name, hasElements: !model.stemSounds.isEmpty, isAlone: model.hearsAlone, curve: model.curve,
            hasHeadphone: model.headphone != nil, device: model.deviceFit?.device.name)
    }

    private func press(_ key: PlayerKey) {
        chosen.note()
        switch key {
        case .play: if !isRecording { model.togglePlayback() }
        case .alone: if model.lead != nil { model.hearsAlone.toggle() }
        case .none: model.curve = .none
        case .source: if model.lead != nil { model.curve = .source }
        case .full: model.curve = .full
        }
    }

    // MARK: Loop

    private var section: some View {
        HStack(spacing: 12) {
            Text("\(ContentView.time(model.settings.start)) to \(ContentView.time(model.settings.start + model.settings.length))")
                .monospacedDigit()
            if model.lengthRange.lowerBound < model.lengthRange.upperBound {
                Slider(
                    value: Binding(get: { model.settings.length }, set: { model.setLength($0.rounded()) }), in: model.lengthRange
                ) { Text("Loop length") }
                .labelsHidden()
                .frame(width: 110)
                .help("Length of the loop")
                Text("\(Int(model.settings.length)) s").monospacedDigit()
            }
            Spacer(minLength: 0)
            Toggle("Match loudness", isOn: $model.settings.matchesLoudness)
                .help("Turns the louder choice down, so that none wins by being louder")
            Button("About the levels", systemImage: "info.circle") { showsLevels.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("How loud each choice plays")
                .popover(isPresented: $showsLevels, arrowEdge: .top) {
                    Text(levelNote).fixedSize(horizontal: false, vertical: true).frame(width: 320, alignment: .leading).padding()
                }
        }
        .font(.callout)
    }

    /// Without this, hearing an element alone where it does not play looks like broken sound.
    private func silence(_ lead: SongSounds.Sound) -> some View {
        HStack(spacing: 12) {
            // A fixed number of lines: text that may wrap freely would make the window's contents taller than the window.
            Label("\(lead.name) alone is silent from \(ContentView.time(model.settings.start)) to \(ContentView.time(model.settings.start + model.settings.length))",
                systemImage: "speaker.slash.fill")
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button("Loop from \(ContentView.time(lead.strongest))") { model.moveLoop(to: lead.strongest) }.fixedSize()
            Button("Hear All Elements") { model.hearsAlone = false }.fixedSize()
        }
        .padding(8)
        .background(.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: The three choices

    private var play: some View {
        Button(action: model.togglePlayback) {
            Image(systemName: model.isPlaying ? "stop.fill" : "play.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white)
                .frame(width: 62, height: 62)
                .background(isRecording ? AnyShapeStyle(.gray) : AnyShapeStyle(Color.accentColor), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isRecording)
        .accessibilityLabel(model.isPlaying ? "Stop" : "Play Loop")
        .help(model.isPlaying ? "Stop (Space)" : "Play the loop (Space)")
    }

    private var listen: some View {
        group("Listen to") {
            Choice(title: model.everything, key: "S", color: .accentColor, isChosen: model.lead == nil || !model.hearsAlone, press: chosen, outline: outlines) {
                model.hearsAlone = false
            } picture: {
                Image(systemName: "music.note.list")
            }
            Choice(title: model.lead.map { "\($0.name) alone" } ?? "Element alone", key: "S", color: own,
                isChosen: model.lead != nil && model.hearsAlone, needsElement: model.lead == nil, press: chosen, outline: outlines) {
                model.hearsAlone = true
            } picture: {
                Image(systemName: "headphones")
            }
        }
    }

    private var equalizer: some View {
        group("With this EQ") {
            Choice(title: model.headphone == nil ? "No EQ" : "Baseline", key: "1", color: .gray, isChosen: model.curve == .none, press: chosen, outline: outlines) {
                model.curve = .none
            } picture: {
                CurveMark(heights: [0, 0]).stroke(.gray, lineWidth: 2)
            }
            .help(model.headphone == nil ? "The song as it was recorded" : "Only the headphone curve")
            Choice(title: model.lead.map { "\($0.name) EQ" } ?? "Element EQ", key: "2", color: own,
                isChosen: model.lead != nil && model.curve == .source, needsElement: model.lead == nil, press: chosen, outline: outlines) {
                model.curve = .source
            } picture: {
                CurveMark(heights: [0, 1, 0, 0]).stroke(own, lineWidth: 2)
            }
            Choice(title: "Full EQ", key: "3", color: .accentColor, isChosen: model.curve == .full, press: chosen, outline: outlines) {
                model.curve = .full
            } picture: {
                CurveMark(heights: [0, 1, -0.6, 0.8, -0.3, 0.5]).stroke(Color.accentColor, lineWidth: 2)
            }
            .help("Every change you made")
        }
    }

    /// The chosen element's color, as on the graph.
    private var own: Color { model.lead.map { model.colors[$0.id] } ?? .gray }

    private func group(_ name: String, @ViewBuilder _ choices: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            HStack(spacing: 4) { choices() }
                .padding(4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                .animation(SelectionMotion.slide(isReduced: isReduced), value: [model.lead?.id, "\(model.hearsAlone)", "\(model.curve)"])
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// One large button of a group in which exactly one is chosen.
private struct Choice<Picture: View>: View {
    let title: String
    let key: String
    let color: Color
    let isChosen: Bool
    /// Keeps its place while no element is chosen, so that the others never move.
    var needsElement = false
    let press: LastPress
    let outline: Namespace.ID
    let action: () -> Void
    @ViewBuilder let picture: Picture

    var body: some View {
        Button {
            press.note()
            action()
        } label: {
            VStack(spacing: 3) {
                picture.frame(width: 40, height: 14)
                Text(title).fontWeight(isChosen ? .semibold : .regular).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .overlay(alignment: .topTrailing) {
                Text(key).font(.caption2).foregroundStyle(.secondary).padding(5).accessibilityHidden(true)
            }
            .background {
                if isChosen {
                    RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.25))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(color, lineWidth: 2) }
                        // One outline for each group. The keys tell the two groups apart.
                        .matchedGeometryEffect(id: key == "S" ? "listen" : "equalizer", in: outline)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(needsElement)
        .opacity(needsElement ? 0.45 : 1)
        .selectionCue(isChosen, title, color: color, in: RoundedRectangle(cornerRadius: 7)) { !press.isRecent() }
        .help(needsElement ? "Choose an element first" : "\(title) (\(key))")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Divides the width in fixed proportions, whatever the contents.
private struct Shares: Layout {
    let parts: [Double]
    let spacing: Double

    private func widths(_ total: Double) -> [Double] {
        let free = max(0, total - spacing * Double(parts.count - 1))
        return parts.map { free * $0 / parts.reduce(0, +) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 0)).width
        let heights = zip(subviews, widths(width)).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// A small wave through the given heights, from -1 to 1.
private struct CurveMark: Shape {
    let heights: [Double]

    func path(in rect: CGRect) -> Path {
        func point(_ index: Int) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * Double(index) / Double(heights.count - 1), y: rect.midY - heights[index] * rect.height / 2)
        }
        return Path { path in
            path.move(to: point(0))
            for index in heights.indices.dropFirst() {
                let (from, to) = (point(index - 1), point(index))
                let middle = (from.x + to.x) / 2
                path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
            }
        }
    }
}

/// Says in one sentence what is heard.
enum Listening {
    static func words(isPlaying: Bool, element: String?, hasElements: Bool, isAlone: Bool, curve: Curve, hasHeadphone: Bool, device: String?) -> String {
        let name = element?.lowercased()
        let what = if let name, isAlone { "\(name) alone" } else { hasElements ? "all elements" : "the whole song" }
        let how =
            switch curve {
            case .none: hasHeadphone ? "with only the headphone curve" : "without EQ"
            case .source: "with only the \(name ?? "element") EQ"
            case .full: "with the full EQ" + (device.map { ", as on the \($0)" } ?? "")
            }
        return "\(isPlaying ? "Playing" : "Ready to play"): \(what), \(how)"
    }
}

/// The keys that work without Command, so that choices can be compared without looking away.
enum PlayerKey: Equatable {
    case play, alone, none, source, full

    init?(_ characters: String?) {
        switch characters?.lowercased() {
        case " ": self = .play
        case "s": self = .alone
        case "1": self = .none
        case "2": self = .source
        case "3": self = .full
        default: return nil
        }
    }
}

/// Listens for those keys in its own window, except while something is being typed there.
struct PlayerKeys: NSViewRepresentable {
    let press: (PlayerKey) -> Void

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.press = press }

    final class Listener: NSView {
        var press: (PlayerKey) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.handles(event) == true } ? nil : event
            }
        }

        /// Whether the key was meant for the player.
        func handles(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            let isTyping = window.firstResponder is NSText
            if event.type == .leftMouseDown {
                // A click elsewhere finishes typing. Otherwise the keys would keep going into the field.
                if isTyping, let content = window.contentView, let frame = content.superview {
                    let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil))
                    if !(hit is NSText || hit is NSTextField) { window.makeFirstResponder(nil) }
                }
                return false
            }
            guard !isTyping, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                let key = PlayerKey(event.charactersIgnoringModifiers)
            else { return false }
            // With keyboard navigation on, Space presses the control that has the focus.
            if key == .play, NSApp.isFullKeyboardAccessEnabled { return false }
            if !event.isARepeat { press(key) }
            return true
        }
    }
}
