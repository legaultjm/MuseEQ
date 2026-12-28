import SwiftUI

/// The whole recording, with the looped section highlighted. Drag to move the loop.
struct WaveformView: View {
    let model: LoopModel
    @State private var dragStart: TimeInterval?
    @State private var dragged: TimeInterval?

    var body: some View {
        GeometryReader { geometry in
            let duration = max(model.recording?.duration ?? 1, 0.001)
            let width = geometry.size.width
            let start = dragged ?? model.settings.start
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.accentColor.opacity(0.25))
                    .frame(width: max(2, width * model.settings.length / duration))
                    .offset(x: width * start / duration)
                Canvas { context, size in
                    guard let peaks = model.waveform?.peaks, !peaks.isEmpty else { return }
                    var path = Path()
                    let step = size.width / Double(peaks.count)
                    for (index, peak) in peaks.enumerated() {
                        let height = max(1, Double(min(peak, 1)) * size.height)
                        path.addRect(
                            CGRect(
                                x: Double(index) * step, y: (size.height - height) / 2,
                                width: max(step, 0.5), height: height))
                    }
                    context.fill(path, with: .color(.secondary))
                }
                if model.isPlaying {
                    TimelineView(.animation) { _ in
                        Rectangle().fill(.primary).frame(width: 2)
                            .offset(x: width * (model.position ?? start) / duration)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let time = drag.startLocation.x / width * duration
                        // Grab the loop where it is, or bring it to where the click landed.
                        if dragStart == nil {
                            let current = model.settings.start
                            let inside = (current...(current + model.settings.length)).contains(time)
                            dragStart = inside ? current : time - model.settings.length / 2
                        }
                        dragged = ((dragStart ?? 0) + drag.translation.width / width * duration)
                            .clamped(to: 0...model.latestStart)
                    }
                    .onEnded { _ in
                        if let dragged { model.moveLoop(to: dragged) }
                        dragged = nil
                        dragStart = nil
                    }
            )
        }
        .frame(height: 72)
        .accessibilityElement()
        .accessibilityLabel("Loop position")
        .accessibilityValue(ContentView.time(model.settings.start))
        .accessibilityAdjustableAction { direction in
            model.moveLoop(to: model.settings.start + (direction == .increment ? 1 : -1))
        }
    }
}
