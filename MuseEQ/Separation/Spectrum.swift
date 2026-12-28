import Accelerate

/// Short-time Fourier transform with the settings the separation model was trained with.
final class Spectrum: @unchecked Sendable {  // Only reads its tables after init.
    static let size = 2048
    static let hop = 512
    static let bins = size / 2 + 1

    private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    private let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size))) }

    deinit { vDSP_destroy_fftsetup(setup) }

    static func frames(_ samples: Int) -> Int { samples / hop + 1 }

    /// Writes real and imaginary parts for each frame and frequency, `stride` floats apart per
    /// frequency and `rowStride` per frame. Frames are centered, with the ends mirrored.
    func forward(_ x: [Float], into out: UnsafeMutablePointer<Float>, stride: Int, rowStride: Int) {
        let half = Self.size / 2, n = x.count
        var frame = [Float](repeating: 0, count: Self.size)
        var re = [Float](repeating: 0, count: half), im = re
        for t in 0..<Self.frames(n) {
            let first = t * Self.hop - half
            for i in 0..<Self.size {
                var p = first + i
                if p < 0 { p = -p } else if p >= n { p = 2 * (n - 1) - p }
                frame[i] = x[p] * window[i]
            }
            let row = out + t * rowStride
            split(&re, &im) { parts in
                frame.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &parts, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &parts, 1, 11, FFTDirection(kFFTDirection_Forward))
            }
            // vDSP returns twice the usual values, with the top frequency packed into im[0].
            for k in 1..<half {
                row[k * stride] = re[k] / 2
                row[k * stride + 1] = im[k] / 2
            }
            (row[0], row[1]) = (re[0] / 2, 0)
            (row[half * stride], row[half * stride + 1]) = (im[0] / 2, 0)
        }
    }

    /// Turns one channel back into sound. `value` gives the real and imaginary part.
    func inverse(count n: Int, value: (_ frame: Int, _ bin: Int) -> (Float, Float)) -> [Float] {
        let half = Self.size / 2, frames = Self.frames(n)
        var sum = [Float](repeating: 0, count: n + Self.size), weight = sum
        var re = [Float](repeating: 0, count: half), im = re
        var frame = [Float](repeating: 0, count: Self.size)
        for t in 0..<frames {
            for k in 1..<half { (re[k], im[k]) = value(t, k) }
            re[0] = value(t, 0).0
            im[0] = value(t, half).0
            split(&re, &im) { parts in
                vDSP_fft_zrip(setup, &parts, 1, 11, FFTDirection(kFFTDirection_Inverse))
                frame.withUnsafeMutableBytes {
                    vDSP_ztoc(&parts, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(half))
                }
            }
            let at = t * Self.hop
            for i in 0..<Self.size where at + i < sum.count {
                sum[at + i] += frame[i] * window[i] / Float(Self.size)
                weight[at + i] += window[i] * window[i]
            }
        }
        return (0..<n).map { sum[half + $0] / max(weight[half + $0], 1e-11) }
    }

    private func split(_ re: inout [Float], _ im: inout [Float], _ body: (inout DSPSplitComplex) -> Void) {
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var parts = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                body(&parts)
            }
        }
    }
}
