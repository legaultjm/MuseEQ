import Accelerate

/// Runs audio through a series of filters in double precision, remembering state between calls.
final class FilterChain {
    private let setup: vDSP_biquad_SetupD
    private var delays: [Double]

    /// Returns nil if there are no filters to run.
    init?(_ filters: [Biquad]) {
        guard !filters.isEmpty else { return nil }
        let coefficients = filters.flatMap { [$0.b0, $0.b1, $0.b2, $0.a1, $0.a2] }
        guard let setup = vDSP_biquad_CreateSetupD(coefficients, vDSP_Length(filters.count)) else {
            return nil
        }
        self.setup = setup
        delays = [Double](repeating: 0, count: 2 * filters.count + 2)
    }

    deinit { vDSP_biquad_DestroySetupD(setup) }

    func process(_ input: [Double]) -> [Double] {
        guard !input.isEmpty else { return [] }
        var output = [Double](repeating: 0, count: input.count)
        vDSP_biquadD(setup, &delays, input, 1, &output, 1, vDSP_Length(input.count))
        return output
    }

    /// Filters a loop as if it had already been repeating, so its end runs smoothly into its start.
    func processLoop(_ loop: [Double], sampleRate: Double) -> [Double] {
        guard !loop.isEmpty else { return [] }
        // Long enough for the narrowest, lowest band to settle.
        var remaining = Int(sampleRate * 5)
        let lead = remaining % loop.count
        if lead > 0 { _ = process(Array(loop.suffix(lead))) }
        remaining -= lead
        while remaining > 0 {
            _ = process(loop)
            remaining -= loop.count
        }
        return process(loop)
    }
}

enum Loudness {
    /// Average power after the ITU-R BS.1770 weighting, which approximates how loud a sound seems.
    static func power(_ channels: [[Double]], sampleRate: Double) -> Double {
        let weighting = weighting(sampleRate: sampleRate)
        return channels.reduce(0) { total, channel in
            guard let chain = FilterChain(weighting) else { return total }
            return total + vDSP.meanSquare(chain.processLoop(channel, sampleRate: sampleRate))
        }
    }

    static func weighting(sampleRate: Double) -> [Biquad] {
        var k = tan(.pi * 1681.974450955533 / sampleRate)
        var q = 0.7071752369554196
        let vh = pow(10, 3.999843853973347 / 20)
        let vb = pow(vh, 0.4996667741545416)
        let shelf = Biquad(
            b0: vh + vb * k / q + k * k, b1: 2 * (k * k - vh), b2: vh - vb * k / q + k * k,
            a0: 1 + k / q + k * k, a1: 2 * (k * k - 1), a2: 1 - k / q + k * k)
        k = tan(.pi * 38.13547087602444 / sampleRate)
        q = 0.5003270373238773
        let a0 = 1 + k / q + k * k
        let highPass = Biquad(
            b0: a0, b1: -2 * a0, b2: a0,
            a0: a0, a1: 2 * (k * k - 1), a2: 1 - k / q + k * k)
        return [shelf, highPass]
    }
}
