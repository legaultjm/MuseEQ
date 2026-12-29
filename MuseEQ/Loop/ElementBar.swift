import SwiftUI

/// Every element as a button, in the color it has on the graph. With one opened, its parts take their place.
struct ElementBar: View {
    @Bindable var model: LoopModel
    @Binding var selection: EQBand.ID?
    @State private var press = LastPress()
    @Namespace private var outline
    @Environment(\.accessibilityReduceMotion) private var isReduced

    var body: some View {
        let group = model.openGroup == nil ? nil : model.chosenEntry
        let silent = Set(model.silentStems.map(\.id))
        Flow(spacing: 8) {
            chip(model.everything, color: .accentColor, isChosen: model.lead == nil) { model.choose(nil) }
            if let group {
                chip(group.name, color: model.colors[group.id], isChosen: model.lead == group.sound) { model.choose(group.sound) }
                Image(systemName: "chevron.right").foregroundStyle(.secondary).frame(height: 28).accessibilityHidden(true)
            }
            ForEach(model.stemSounds) { sound in
                chip(sound.name, color: model.colors[sound.id], isChosen: model.lead == sound, isSilent: silent.contains(sound.id)) { model.choose(sound) }
            }
            if model.openGroup == nil, let others = model.sounds?.others.filter({ entry in !model.stemSounds.contains(entry.sound) }), !others.isEmpty {
                Menu("More") {
                    ForEach(others) { entry in
                        Button(entry.name) {
                            selection = nil
                            model.choose(entry.sound)
                        }
                    }
                }
                .fixedSize()
                .frame(height: 28)
                .help("Quieter elements in this song")
            }
            // Last, so that nothing has to move when it appears.
            if let entry = model.chosenEntry, !entry.parts.isEmpty {
                let parts = entry.id == "vocal" ? "Voices" : "Drum Parts"
                Button(model.openGroup == nil ? "Open \(parts)" : "Close \(parts)") {
                    selection = nil
                    model.setOpen(model.openGroup == nil)
                }
                .frame(height: 28)
            }
        }
        .animation(SelectionMotion.slide(isReduced: isReduced), value: model.lead?.id)
    }

    private func chip(_ name: String, color: Color, isChosen: Bool, isSilent: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            press.note()
            selection = nil
            action()
        } label: {
            HStack(spacing: 6) {
                if isSilent {
                    Image(systemName: "speaker.slash.fill").font(.caption).foregroundStyle(color)
                } else {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Text(name).fontWeight(isChosen ? .semibold : .regular).foregroundStyle(isSilent && !isChosen ? .secondary : .primary)
            }
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                Capsule().fill(color.opacity(0.1))
                Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1)
                if isChosen {
                    Capsule().fill(color.opacity(0.2)).overlay { Capsule().strokeBorder(color, lineWidth: 2) }
                        .matchedGeometryEffect(id: "chosen", in: outline)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .selectionCue(isChosen, color: color, in: Capsule()) { !press.isRecent() }
        .help(isSilent ? "\(name) does not play in this section. Choose it to find where it does." : name)
        .accessibilityLabel(isSilent ? "\(name), silent in this section" : name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Lays views out in lines, like words.
struct Flow: Layout {
    var spacing = 8.0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, place(subviews, width: bounds.width + 0.5).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: Double) -> (origins: [CGPoint], size: CGSize) {
        Self.lines(subviews.map { $0.sizeThatFits(.unspecified) }, width: width, spacing: spacing)
    }

    static func lines(_ sizes: [CGSize], width: Double, spacing: Double) -> (origins: [CGPoint], size: CGSize) {
        var (x, y, tallest, widest) = (0.0, 0.0, 0.0, 0.0)
        let origins = sizes.map { size in
            if x > 0, x + size.width > width { (x, y, tallest) = (0, y + tallest + spacing, 0) }
            defer {
                widest = max(widest, x + size.width)
                x += size.width + spacing
                tallest = max(tallest, size.height)
            }
            return CGPoint(x: x, y: y)
        }
        return (origins, CGSize(width: widest, height: y + tallest))
    }
}
