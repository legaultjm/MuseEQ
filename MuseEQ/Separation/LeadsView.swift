import SwiftUI

/// The sounds that lead the song. Choosing one plays it alone, in step with the loop.
struct LeadsView: View {
    @Bindable var loop: LoopModel
    let finder: SoundFinder
    let recording: Recording
    @State private var openEntries: Set<String> = []
    @State private var showsOthers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What leads this song").font(.headline)
            switch finder.statuses[recording.id] {
            case .ready(let found): list(found)
            case .working(let amount):
                ProgressView(value: amount) { Text("Finding the sounds in this recording") }
                    .frame(maxWidth: 420)
            case .waiting:
                Text("Waiting for another recording to finish.").foregroundStyle(.secondary)
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle")
                findButton("Try Again")
            case nil:
                if ModelFile.isInstalled {
                    Text("Find the voice, instruments and drums that carry this song, then hear each one alone.")
                        .foregroundStyle(.secondary)
                    findButton("Find Leads")
                } else {
                    Text("The separation model is not installed, so leads cannot be found yet.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func findButton(_ title: String) -> some View {
        Button(title, systemImage: "waveform.badge.magnifyingglass") { finder.find(in: recording) }
    }

    @ViewBuilder private func list(_ found: SongSounds) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row(nil, name: "Whole song", detail: "Your untouched recording")
            ForEach(found.leads) { entry($0) }
            if !found.others.isEmpty {
                DisclosureGroup("More sounds (\(found.others.count))", isExpanded: $showsOthers) {
                    VStack(alignment: .leading, spacing: 4) { ForEach(found.others) { entry($0) } }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private func entry(_ entry: SongSounds.Entry) -> some View {
        row(entry.sound, name: entry.name, detail: entry.detail)
        if !entry.parts.isEmpty {
            DisclosureGroup(entry.id == "vocal" ? "Voices" : "Drum parts", isExpanded: isOpen(entry.id)) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(entry.parts) { row($0, name: $0.name, detail: nil) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            .padding(.leading, 28)
        }
    }

    private func isOpen(_ id: String) -> Binding<Bool> {
        Binding(
            get: { openEntries.contains(id) },
            set: { if $0 { openEntries.insert(id) } else { openEntries.remove(id) } })
    }

    private func row(_ sound: SongSounds.Sound?, name: String, detail: String?) -> some View {
        let isChosen = loop.heard == sound
        return HStack(spacing: 12) {
            Button {
                loop.heard = sound
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    Text(name).fontWeight(isChosen ? .semibold : .regular)
                    if let detail { Text(detail).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            if let sound {
                Button("Loop from \(ContentView.time(sound.strongest))") {
                    loop.heard = sound
                    loop.moveLoop(to: sound.strongest)
                }
                .help("Moves the loop to where this sound is strongest")
                .accessibilityLabel("Loop \(name) where it is strongest, from \(ContentView.time(sound.strongest))")
            }
        }
        .frame(maxWidth: 520, minHeight: 26, alignment: .leading)
    }
}
