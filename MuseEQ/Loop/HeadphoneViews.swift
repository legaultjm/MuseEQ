import SwiftUI

/// The saved headphone curves: choose one, turn it on or off, or import another.
struct HeadphonePicker: View {
    let library: HeadphoneLibrary
    @Binding var chosen: String
    @Binding var isOn: Bool
    let importFile: () -> Void
    @State private var removing: HeadphoneCurve?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Headphone Curve").font(.headline)
            if let problem = problem ?? library.problem {
                Label(problem, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
            if library.curves.isEmpty {
                Text("Import a curve that corrects how your headphones sound. It becomes the baseline, and your EQ is added on top. MuseEQ reads parametric EQ text files from AutoEq or Equalizer APO.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Use the headphone curve", isOn: $isOn)
                    .disabled(!library.curves.contains { $0.id.uuidString == chosen })
                Text("Shows it on the graph and adds it to everything you hear. Leave it off if your player or amplifier already corrects these headphones.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) { ForEach(library.curves) { curve in if removing?.id == curve.id { question(curve) } else { row(curve) } } }
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            }
            Button("Import Curve…", systemImage: "square.and.arrow.down", action: importFile).disabled(library.problem != nil)
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }

    private func remove(_ curve: HeadphoneCurve) {
        do {
            try library.remove(curve)
            if chosen == curve.id.uuidString { (chosen, isOn) = ("", false) }
        } catch { problem = error.localizedDescription }
        removing = nil
    }

    /// Asks in place, so that no dialog has to open on top of the popover.
    private func question(_ curve: HeadphoneCurve) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remove \(curve.name)? The text file you imported is not deleted.").fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Remove Curve", role: .destructive) { remove(curve) }
                Button("Cancel", role: .cancel) { removing = nil }
            }
        }
        .padding(.vertical, 4)
    }

    private func row(_ curve: HeadphoneCurve) -> some View {
        let isChosen = chosen == curve.id.uuidString
        return HStack {
            Button {
                (chosen, isOn) = (curve.id.uuidString, true)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").opacity(isChosen ? 1 : 0).frame(width: 14).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(curve.headphone)
                        Text(curve.profile).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(curve.name)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            Button("Remove \(curve.name)", systemImage: "trash") { removing = curve }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

/// A file that has been read and still needs its names.
struct HeadphoneImport: Identifiable {
    let id = UUID()
    let headphone: String
    let fileName: String
    let file: HeadphoneFile
}

/// Asks which headphone and which profile an imported curve is for. Both are needed to find it again.
struct HeadphoneImportSheet: View {
    let item: HeadphoneImport
    let library: HeadphoneLibrary
    let didSave: (HeadphoneCurve) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var headphone = ""
    @State private var profile = ""
    @State private var problem: String?

    var body: some View {
        let names = (headphone.trimmingCharacters(in: .whitespacesAndNewlines), profile.trimmingCharacters(in: .whitespacesAndNewlines))
        let isTaken = library.has(names.0, names.1)
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Headphone Curve").font(.headline)
            Text("\(item.fileName) has \(item.file.bands.count) \(item.file.bands.count == 1 ? "filter" : "filters").").foregroundStyle(.secondary)
            Form {
                TextField("Headphone", text: $headphone, prompt: Text("Sennheiser HD 600"))
                TextField("EQ profile", text: $profile, prompt: Text("Harman target"))
            }
            if isTaken {
                Text("You already have a profile with this name for this headphone. Use another profile name.").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Curve") {
                    let curve = HeadphoneCurve(headphone: names.0, profile: names.1, file: item.file)
                    do {
                        try library.add(curve)
                        didSave(curve)
                        dismiss()
                    } catch { problem = "The curve could not be saved. \(error.localizedDescription)" }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(names.0.isEmpty || names.1.isEmpty || isTaken)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { headphone = item.headphone }
    }
}
