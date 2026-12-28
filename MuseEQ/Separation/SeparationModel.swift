import Foundation
import Metal
import MetalPerformanceShadersGraph

/// Runs MVSep Mega, a band-split rotary transformer, on the graphics processor.
/// It takes 20 seconds of 44.1 kHz stereo and estimates 53 sounds in it.
final class SeparationModel {
    static let sampleRate = 44_100.0
    static let chunk = 882_000
    private static let width = 256, heads = 8, headWidth = 64

    let sounds: [String]
    private let frames = Spectrum.frames(chunk)
    private let spectrum = Spectrum()
    private let queue: any MTLCommandQueue
    private let executable: MPSGraphExecutable
    private let inputs: [MPSGraphTensorData]
    private let mixBuffer: any MTLBuffer
    private let maskBuffer: any MTLBuffer
    private let maskData: MPSGraphTensorData
    /// Two channels, real and imaginary, for every frequency.
    private static let values = Spectrum.bins * 4

    enum Problem: LocalizedError {
        case noGraphics
        var errorDescription: String? { "This Mac's graphics processor could not run the separation model." }
    }

    init(file: ModelFile) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let mix = device.makeBuffer(length: frames * Self.values * 4, options: .storageModeShared),
            let mask = device.makeBuffer(length: file.sounds.count * frames * Self.values * 2, options: .storageModeShared)
        else { throw Problem.noGraphics }
        self.queue = queue
        sounds = file.sounds
        mixBuffer = mix
        maskBuffer = mask
        let maskShape = [file.sounds.count, frames, Self.values].map { $0 as NSNumber }
        maskData = MPSGraphTensorData(mask, shape: maskShape, dataType: .float16)

        let g = MPSGraph()
        var feeds: [MPSGraphTensor: MPSGraphTensorData] = [:]
        let input = g.placeholder(shape: [frames, Self.values] as [NSNumber], dataType: .float32, name: "mix")
        feeds[input] = MPSGraphTensorData(mix, shape: input.shape!, dataType: .float32)

        func w(_ name: String) throws -> MPSGraphTensor {
            guard let entry = file.entries[name] else { throw ModelFile.Problem.damaged }
            guard let buffer = file.buffer(entry, on: device) else { throw Problem.noGraphics }
            let shape = entry.shape.map { $0 as NSNumber }
            let tensor = g.placeholder(shape: shape, dataType: .float16, name: name)
            feeds[tensor] = MPSGraphTensorData(buffer, shape: shape, dataType: .float16)
            return tensor
        }
        func linear(_ x: MPSGraphTensor, _ name: String, _ bias: String?) throws -> MPSGraphTensor {
            let y = g.matrixMultiplication(primary: x, secondary: try w(name), name: nil)
            return try bias.map { g.addition(y, try w($0), name: nil) } ?? y
        }
        func half(_ x: MPSGraphTensor) -> MPSGraphTensor { g.cast(x, to: .float16, name: "half") }
        /// Scales by the length of the last axis. Squares can overflow half precision, so this uses full.
        func norm(_ x: MPSGraphTensor, _ name: String, size: Int) throws -> MPSGraphTensor {
            let full = g.cast(x, to: .float32, name: "full")
            let length = g.squareRoot(
                with: g.reductionSum(with: g.square(with: full, name: nil), axis: -1, name: nil), name: nil)
            let unit = g.division(full, g.maximum(length, g.constant(1e-12, dataType: .float32), name: nil), name: nil)
            let scaled = g.multiplication(unit, g.constant(Double(size).squareRoot(), dataType: .float32), name: nil)
            return g.multiplication(half(scaled), try w(name), name: nil)
        }
        func block(_ x: MPSGraphTensor, _ p: String, batch: Int, length: Int) throws -> MPSGraphTensor {
            let n = try norm(x, p + "norm", size: Self.width)
            let shape = [batch, length, 3, Self.heads, Self.headWidth].map { $0 as NSNumber }
            let qkv = g.transpose(
                g.reshape(try linear(n, p + "qkv", nil), shape: shape, name: nil), permutation: [2, 0, 3, 1, 4], name: nil)
            func part(_ i: Int) -> MPSGraphTensor {
                g.squeeze(g.sliceTensor(qkv, dimension: 0, start: i, length: 1, name: nil), axis: 0, name: nil)
            }
            // Rotary position: neighboring pairs of values turn by an angle that grows with position.
            guard let rope = file.entries[p + "rope"].map(file.values) else { throw ModelFile.Problem.damaged }
            func table(_ f: (Float) -> Float) -> MPSGraphTensor {
                let values = (0..<length).flatMap { t in rope.map { f(Float(t) * $0) } }
                return half(g.constant(
                    values.withUnsafeBytes { Data($0) }, shape: [length, rope.count] as [NSNumber], dataType: .float32))
            }
            let (cosine, sine) = (table(cos), table(sin))
            func turned(_ x: MPSGraphTensor) -> MPSGraphTensor {
                let pairs = g.reshape(
                    x, shape: [batch, Self.heads, length, Self.headWidth / 2, 2].map { $0 as NSNumber }, name: nil)
                let a = g.squeeze(g.sliceTensor(pairs, dimension: 4, start: 0, length: 1, name: nil), axis: 4, name: nil)
                let b = g.squeeze(g.sliceTensor(pairs, dimension: 4, start: 1, length: 1, name: nil), axis: 4, name: nil)
                let first = g.subtraction(
                    g.multiplication(a, cosine, name: nil), g.multiplication(b, sine, name: nil), name: nil)
                let second = g.addition(
                    g.multiplication(b, cosine, name: nil), g.multiplication(a, sine, name: nil), name: nil)
                return g.reshape(g.stack([first, second], axis: 4, name: nil), shape: x.shape!, name: nil)
            }
            var attended = g.scaledDotProductAttention(
                query: turned(part(0)), key: turned(part(1)), value: part(2),
                scale: 1 / Float(Self.headWidth).squareRoot(), name: nil)
            attended = g.transpose(attended, permutation: [0, 2, 1, 3], name: nil)
            let gate = g.expandDims(
                g.sigmoid(with: try linear(n, p + "gate", p + "gateBias"), name: nil), axis: 3, name: nil)
            let joined = g.reshape(
                g.multiplication(attended, gate, name: nil),
                shape: [batch, length, Self.heads * Self.headWidth].map { $0 as NSNumber }, name: nil)
            let y = g.addition(x, try linear(joined, p + "out", nil), name: nil)

            let h = try linear(try norm(y, p + "ffNorm", size: Self.width), p + "ff1", p + "ff1Bias")
            // GELU
            let bell = g.erf(with: g.multiplication(h, g.constant(0.5.squareRoot(), dataType: .float16), name: nil), name: nil)
            let active = g.multiplication(
                g.multiplication(h, g.constant(0.5, dataType: .float16), name: nil),
                g.addition(bell, g.constant(1, dataType: .float16), name: nil), name: nil)
            return g.addition(y, try linear(active, p + "ff2", p + "ff2Bias"), name: nil)
        }

        // Split into frequency bands, each described by 256 values per frame.
        var start = 0
        var parts: [MPSGraphTensor] = []
        for (b, band) in file.bands.enumerated() {
            let slice = g.sliceTensor(input, dimension: 1, start: start, length: band * 4, name: nil)
            parts.append(try linear(try norm(slice, "split\(b).norm", size: band * 4), "split\(b).w", "split\(b).b"))
            start += band * 4
        }
        var x = g.stack(parts, axis: 0, name: nil)  // band, frame, value
        for layer in 0..<file.layers {
            x = try block(x, "time\(layer).", batch: file.bands.count, length: frames)
            x = g.transposeTensor(x, dimension: 0, withDimension: 1, name: nil)
            x = try block(x, "freq\(layer).", batch: frames, length: file.bands.count)
            x = g.transposeTensor(x, dimension: 0, withDimension: 1, name: nil)
        }
        x = try norm(x, "norm", size: Self.width)

        // Every sound gets its own mask, worked out band by band for all sounds at once.
        let masks = try file.bands.enumerated().map { b, band in
            let features = g.sliceTensor(x, dimension: 0, start: b, length: 1, name: nil)
            let hidden = g.tanh(with: try linear(features, "mask\(b).w1", "mask\(b).b1"), name: nil)
            let y = try linear(hidden, "mask\(b).w2", "mask\(b).b2")
            return g.multiplication(
                g.sliceTensor(y, dimension: 2, start: 0, length: band * 4, name: nil),
                g.sigmoid(with: g.sliceTensor(y, dimension: 2, start: band * 4, length: band * 4, name: nil), name: nil),
                name: nil)
        }
        let output = g.concatTensors(masks, dimension: 2, name: "masks")

        executable = g.compile(
            with: MPSGraphDevice(mtlDevice: device),
            feeds: feeds.mapValues { MPSGraphShapedType(shape: $0.shape, dataType: $0.dataType) },
            targetTensors: [output], targetOperations: nil, compilationDescriptor: nil)
        inputs = executable.feedTensors!.map { feeds[$0]! }
    }

    /// Separates one chunk and hands over each sound that can be heard, as left and right.
    /// Sounds more than `floor` decibels below the music are skipped, as silence.
    func separate(_ channels: [[Float]], floor: Float = 60, receive: @Sendable (_ sound: Int, [[Float]]) -> Void) {
        precondition(channels.count == 2 && channels.allSatisfy { $0.count == Self.chunk })
        let mix = mixBuffer.contents().assumingMemoryBound(to: Float.self)
        for c in 0..<2 { spectrum.forward(channels[c], into: mix + 2 * c, stride: 4, rowStride: Self.values) }
        executable.run(with: queue, inputs: inputs, results: [maskData], executionDescriptor: nil)

        let work = Work(
            mix: mix, mask: maskBuffer.contents().assumingMemoryBound(to: Float16.self), spectrum: spectrum,
            frames: frames, values: Self.values)
        let total = (0..<(frames * Self.values)).reduce(Float(0)) { $0 + mix[$1] * mix[$1] }
        let least = total * pow(10, -floor / 10)
        DispatchQueue.concurrentPerform(iterations: sounds.count) { s in
            guard work.power(of: s) > least else { return }
            receive(s, (0..<2).map { work.sound(s, channel: $0, count: Self.chunk) })
        }
    }

    private struct Work: @unchecked Sendable {  // Read-only while sounds are rebuilt in parallel.
        let mix: UnsafeMutablePointer<Float>
        let mask: UnsafeMutablePointer<Float16>
        let spectrum: Spectrum
        let frames: Int
        let values: Int

        func value(_ s: Int, _ frame: Int, _ at: Int) -> (Float, Float) {
            let m = mask + (s * frames + frame) * values + at, x = mix + frame * values + at
            let (a, b) = (Float(m[0]), Float(m[1]))
            return (x[0] * a - x[1] * b, x[0] * b + x[1] * a)
        }
        func power(of s: Int) -> Float {
            var sum: Float = 0
            for t in 0..<frames {
                for i in stride(from: 4, to: values, by: 2) {
                    let v = value(s, t, i)
                    sum += v.0 * v.0 + v.1 * v.1
                }
            }
            return sum
        }
        func sound(_ s: Int, channel: Int, count: Int) -> [Float] {
            spectrum.inverse(count: count) { t, k in k == 0 ? (0, 0) : value(s, t, k * 4 + 2 * channel) }
        }
    }
}
