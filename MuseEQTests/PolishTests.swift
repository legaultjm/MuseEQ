import AVFoundation
import Foundation
import Testing

@testable import MuseEQ

@MainActor struct PolishTests {
    // MARK: Undo

    private func model() -> (LoopModel, UndoManager) {
        let (model, manager) = (LoopModel(), UndoManager())
        manager.groupsByEvent = false
        model.history.manager = manager
        return (model, manager)
    }

    @Test func addingRemovingAndResettingAreSteps() throws {
        let (model, manager) = model()
        let id = try #require(model.addBand())
        let added = model.settings.bands
        model.removeBand(id)
        model.resetBands()
        manager.undo()
        manager.undo()
        #expect(model.settings.bands == added)
        manager.undo()
        #expect(model.settings.bands == EQBand.starting && !manager.canUndo)
        manager.redo()
        #expect(model.settings.bands == added)
    }

    @Test func oneDragIsOneStep() throws {
        let (model, manager) = model()
        let id = try #require(model.addBand()), index = try #require(model.settings.bands.firstIndex { $0.id == id })
        let flat = model.settings.bands
        // The first change after adding a point starts a new step only once there was a pause.
        let history = EQHistory()
        history.manager = manager
        manager.removeAllActions()
        func gain(_ gain: Double) -> [EQBand] { var bands = flat; bands[index].gain = gain; return bands }
        history.note(gain(0), gain(1), at: 10, for: model)
        history.note(gain(1), gain(2), at: 10.1, for: model)
        history.note(gain(2), gain(3), at: 10.6, for: model)
        history.note(gain(3), gain(4), at: 12, for: model)
        manager.undo()
        #expect(model.settings.bands[index].gain == 3)
        manager.undo()
        #expect(model.settings.bands[index].gain == 0 && !manager.canUndo)
    }

    @Test func movingTheLoopIsNotAnEQChange() {
        let (model, manager) = model()
        model.settings.start = 3
        #expect(!manager.canUndo)
    }

    // MARK: Names

    @Test func namesAreKeptAndFilesStayWhereTheyAre() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "2026-01-02 03.04.05.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        try autoreleasepool { try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer) }

        let recorder = RecorderModel(folder: folder)
        let recording = try #require(recorder.recordings.first)
        #expect(recorder.title(of: recording) == "2026-01-02 03.04.05")
        recorder.rename(recording, to: "  Hurt \n")
        #expect(recorder.title(of: recording) == "Hurt" && FileManager.default.fileExists(atPath: url.path))
        #expect(RecorderModel(folder: folder).title(of: recording) == "Hurt")
        recorder.rename(recording, to: " ")
        #expect(RecorderModel(folder: folder).title(of: recording) == "2026-01-02 03.04.05")

        // A damaged file is reported and never overwritten.
        let names = folder.appending(path: "Names.json")
        try Data("broken".utf8).write(to: names)
        let damaged = RecorderModel(folder: folder)
        #expect(damaged.notice != nil)
        damaged.rename(recording, to: "Hurt")
        #expect(try Data(contentsOf: names) == Data("broken".utf8) && damaged.title(of: recording) != "Hurt")
    }

    // MARK: Graph

    @Test func aDeviceGetsItsOwnLineOnlyWhenItDiffers() {
        let one = [EQBand(frequency: 1_000, gain: 4, q: 1)]
        #expect(DeviceFit(EQBand.starting + one, on: .rme, sampleRate: 48_000).isSame)
        let many = (0..<8).map { EQBand(frequency: 60 * pow(2.1, Double($0)), gain: $0 % 2 == 0 ? 9 : -9, q: 3) }
        #expect(!DeviceFit(EQBand.starting + many, on: .rme, sampleRate: 48_000).isSame)
    }
}
