import Foundation

/// Lets changes to the EQ be undone. A drag makes many small changes, which count as one.
@MainActor
final class EQHistory {
    /// Changes closer together than this belong to the same drag.
    static let pause: TimeInterval = 0.6

    /// The window's own, so that Edit > Undo works as in any app.
    weak var manager: UndoManager?
    private var last: (time: TimeInterval, points: [EQBand.ID])?

    func note(_ old: [EQBand], _ new: [EQBand], at time: TimeInterval = ProcessInfo.processInfo.systemUptime, for model: LoopModel) {
        guard let manager, old != new else { return }
        let isReplaying = manager.isUndoing || manager.isRedoing
        let continues = last.map { time - $0.time < Self.pause && $0.points == new.map(\.id) } ?? false
        last = isReplaying ? nil : (time, new.map(\.id))
        // Adding or removing a point is always a step of its own.
        if continues, !isReplaying, old.map(\.id) == new.map(\.id) { return }
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: model) { model in MainActor.assumeIsolated { model.settings.bands = old } }
        manager.setActionName("EQ Change")
        manager.endUndoGrouping()
    }

    func forget(for model: LoopModel) {
        last = nil
        manager?.removeAllActions(withTarget: model)
    }
}
