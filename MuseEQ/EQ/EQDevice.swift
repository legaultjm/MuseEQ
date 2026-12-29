import Foundation

/// A device with its own EQ, and what each of its bands can do.
struct EQDevice: Identifiable, Equatable, Sendable {
    /// One of the device's bands, under the name it has there.
    struct Slot: Equatable, Sendable {
        let name: String
        var shape = EQBand.Shape.peak
        var frequencies = 20.0...20_000
        var gains = -12.0...12
        var qs = 0.5...9.9
        /// The steps its settings move in.
        var gainStep = 0.5, qStep = 0.1

        /// The nearest setting this band can take.
        func nearest(_ band: EQBand) -> EQBand {
            var band = band
            band.shape = shape
            band.frequency = LeadAdvice.rounded(band.frequency.clamped(to: frequencies)).clamped(to: frequencies)
            band.gain = ((band.gain / gainStep).rounded() * gainStep).clamped(to: gains)
            band.q = ((band.q / qStep).rounded() * qStep).clamped(to: qs)
            return band
        }
    }

    let id: String
    let name: String
    /// What it has, in a few words.
    let summary: String
    /// The kind of file its own app opens.
    enum Format: Sendable { case fiio, rme }
    let format: Format
    /// Whether turning its volume down is enough to keep boosts from distorting, because it has room to spare inside.
    var usesVolume = false
    let slots: [Slot]

    static let all = [rme, fiio]

    /// From the ADI-2 Pro FS R manual, version 3.3: chapters 12.1.2 (Parametric EQ) and 12.2.2 (Bass/Treble).
    static let rme = EQDevice(
        id: "rme-adi-2-pro-fs", name: "RME ADI-2 Pro FS R", summary: "5 points plus Bass and Treble",
        format: .rme, usesVolume: true,
        slots: [Slot(name: "Bass", shape: .lowShelf, frequencies: 20...150, gains: -6...6, qs: 0.5...1.5)]
            + (1...3).map { Slot(name: "Band \($0)") }
            + (4...5).map { Slot(name: "Band \($0)", frequencies: 200...20_000, qs: 0.5...5) }
            + [Slot(name: "Treble", shape: .highShelf, frequencies: 3_000...10_000, gains: -6...6, qs: 0.5...1.5)])

    /// FiiO states ten bands and 12 dB for the QX13. Q goes up to 8 and settings move in these steps on FiiO's own
    /// control page (fiiocontrol.fiio.com, December 2026), which also works out its shelves the way `Biquad` does.
    static let fiio = EQDevice(
        id: "fiio-qx13", name: "FiiO QX13", summary: "10 bands, two of them used as shelves",
        format: .fiio,
        slots: [Slot(name: "Band 1", shape: .lowShelf, qs: 0.3...8, gainStep: 0.1, qStep: 0.01)]
            + (2...9).map { Slot(name: "Band \($0)", qs: 0.3...8, gainStep: 0.1, qStep: 0.01) }
            + [Slot(name: "Band 10", shape: .highShelf, qs: 0.3...8, gainStep: 0.1, qStep: 0.01)])
}

/// The settings for a device that come closest to a curve.
struct DeviceFit: Equatable, Sendable {
    struct Point: Equatable, Identifiable, Sendable {
        /// The band's name on the device.
        let name: String
        let band: EQBand
        /// The changes it stands in for, strongest first.
        let sources: [EQBand]
        var id: String { name }
    }

    let device: EQDevice
    /// From low to high, with the shelves at the ends.
    let points: [Point]
    /// The usual and the largest difference from the full curve, in decibels, and where the largest is. The largest
    /// is between 30 Hz and 15 kHz, since hardly anyone hears a difference beyond that.
    let usual: Double
    let largest: Double
    let place: Double
    /// The usual difference once narrow ones are smoothed out, which is closer to how different it sounds.
    let tone: Double
    /// How much louder the device's version is overall, in decibels. Only its volume has to change to make up for it.
    let shift: Double
    /// Whether it follows the full curve so closely that a line of its own would only lie on top of it.
    var isSame: Bool { largest < 0.5 }
    /// Whether every change kept its own point.
    let isDirect: Bool
    /// How far to turn the level down so that boosts cannot clip.
    let headroom: Double

    var bands: [EQBand] { points.map(\.band) }

    /// A difference this small cannot be heard.
    private static let exact = 0.3
    /// Spare points are worth using while the curve is further off than this somewhere.
    private static let close = 0.5

    /// What counts most when a curve cannot be matched everywhere.
    struct Priorities: Sendable {
        /// How much a narrow difference counts next to one an octave wide. Broad ones are far easier to hear.
        var narrow = 0.3
        /// How much more a place counts for each decibel the listener has changed it by.
        var taste = 0.15
        /// How far the whole curve may move up or down, in decibels. That is a change of volume, not of tone, but
        /// with no limit boosts come out as cuts elsewhere, which nobody would recognize as their own.
        var movesLevel = 1.0
        /// How much the range above 10 kHz counts, where headphone measurements are least reliable.
        var top = 0.4
        var startsTwice = true
    }

    init(_ bands: [EQBand], on device: EQDevice, sampleRate: Double, priorities: Priorities = Priorities()) {
        let taste = bands.filter { $0.lead != HeadphoneCurve.owner }
        let ruler = Ruler(sampleRate: sampleRate, taste: taste, priorities: priorities)
        let target = ruler.total(bands)
        typealias Placed = (slot: Int, band: EQBand)

        func off(_ placed: [Placed]) -> [Double] { zip(ruler.total(placed.map(\.band)), target).map(-) }
        func worst(_ placed: [Placed]) -> Int {
            let left = off(placed)
            return left.indices.max { abs(left[$0]) < abs(left[$1]) }!
        }

        let peakSlots = device.slots.indices.filter { device.slots[$0].shape == .peak }
        let shelves: [Placed] = device.slots.indices.filter { device.slots[$0].shape != .peak }.map { slot in
            let shape = device.slots[slot].shape
            let own = shape == .lowShelf ? bands.bassShelf : bands.trebleShelf
            let used = bands.filter { $0.shape == shape && $0.gain != 0 }
            guard let first = used.first else { return (slot, device.slots[slot].nearest(own ?? EQBand.starting.first { $0.shape == shape }!)) }
            // The song's shelf and a headphone's share the device's one.
            var joined = first
            let weight = used.reduce(0) { $0 + abs($1.gain) }
            joined.gain = used.reduce(0) { $0 + $1.gain }
            joined.frequency = pow(2, used.reduce(0) { $0 + log2($1.frequency) * abs($1.gain) } / weight)
            return (slot, device.slots[slot].nearest(joined))
        }
        let changes = bands.filter { $0.gain != 0 && $0.shape == .peak }.sorted { $0.frequency < $1.frequency }

        /// Gives each point a band that can reach it: the highest points take the bands with the least reach.
        func assigned(_ points: [EQBand]) -> [Placed] {
            var free = peakSlots.sorted { device.slots[$0].frequencies.lowerBound > device.slots[$1].frequencies.lowerBound }
            return points.sorted { $0.frequency > $1.frequency }.compactMap { point in
                guard let pick = free.firstIndex(where: { device.slots[$0].frequencies.contains(point.frequency) }) ?? free.indices.first
                else { return nil }
                let slot = free.remove(at: pick)
                return (slot, device.slots[slot].nearest(point))
            }
        }

        /// Uses spare points where the curve is still off.
        func filled(_ start: [Placed]) -> [Placed] {
            var placed = start
            while true {
                let left = ruler.felt(off(placed)), at = left.indices.max { abs(left[$0]) < abs(left[$1]) }!
                guard abs(off(placed)[worst(placed)]) > Self.close,
                    let slot = peakSlots.filter({ slot in !placed.contains { $0.slot == slot } })
                        .last(where: { device.slots[$0].frequencies.contains(ruler.frequencies[at]) })
                else { return placed }
                let options = [0.7, 1.4, 3].map { q -> [Placed] in
                    let extra = EQBand(frequency: ruler.frequencies[at], gain: -left[at], q: q)
                    return Self.refined(placed + [(slot, device.slots[slot].nearest(extra))], device, target, ruler)
                }
                let next = options.min { ruler.error(off($0)) < ruler.error(off($1)) }!
                guard ruler.error(off(next)) < ruler.error(off(placed)) * 0.95 else { return placed }
                placed = next
            }
        }

        var placed = shelves + assigned(Self.merged(changes, to: peakSlots.count, ruler: ruler))
        let isDirect = changes.count <= peakSlots.count && abs(off(placed)[worst(placed)]) <= Self.exact
            && [.lowShelf, .highShelf].allSatisfy { shape in bands.filter { $0.shape == shape && $0.gain != 0 }.count < 2 }
        if !isDirect {
            // Once from the points as they are, and once from nothing, taking the biggest differences first.
            placed = filled(Self.refined(placed, device, target, ruler))
            if priorities.startsTwice {
                let fresh = filled(Self.refined(shelves, device, target, ruler))
                if ruler.error(off(fresh)) < ruler.error(off(placed)) { placed = fresh }
            }
        }

        // Bands that can stand in for each other are used in order, from low to high.
        func canSwap(_ a: Placed, _ b: Placed) -> Bool {
            device.slots[a.slot].nearest(b.band) == b.band && device.slots[b.slot].nearest(a.band) == a.band
        }
        // One swap can make another possible.
        for _ in placed.indices {
            for i in placed.indices {
                for j in placed.indices where i < j && canSwap(placed[i], placed[j])
                    && (placed[i].slot < placed[j].slot) != (placed[i].band.frequency <= placed[j].band.frequency)
                {
                    (placed[i].slot, placed[j].slot) = (placed[j].slot, placed[i].slot)
                }
            }
        }

        let shift = isDirect ? 0 : ruler.shift(off(placed))
        let left = off(placed).map { $0 - shift }, at = left.indices.filter { (30...15_000).contains(ruler.frequencies[$0]) }.max { abs(left[$0]) < abs(left[$1]) }!
        self.device = device
        self.isDirect = isDirect
        self.shift = shift
        usual = ruler.plain(left).squareRoot()
        tone = ruler.plain(ruler.broad(left)).squareRoot()
        (largest, place) = (abs(left[at]), ruler.frequencies[at])
        headroom = max(0, ruler.total(placed.map(\.band)).max() ?? 0)
        let all = bands.filter { $0.gain != 0 }
        points = placed.filter { $0.band.gain != 0 || device.slots[$0.slot].shape != .peak }
            .sorted { a, b in
                func rank(_ p: Placed) -> Int { p.band.shape == .lowShelf ? 0 : p.band.shape == .peak ? 1 : 2 }
                return (rank(a), a.band.frequency) < (rank(b), b.band.frequency)
            }
            .map { slot, band in
                // The changes that shape the curve most at this place, in this direction.
                let parts = all.map { (band: $0, share: ruler.gain($0, at: band.frequency) * (band.gain < 0 ? -1 : 1)) }
                    .sorted { $0.share > $1.share }
                let most = parts.first?.share ?? 0
                let sources = isDirect || band.gain == 0
                    ? bands.filter { $0.id == band.id && $0.gain != 0 } : parts.filter { $0.share > max(0.3, most * 0.4) }.map(\.band)
                return Point(name: device.slots[slot].name, band: band, sources: sources)
            }
    }

    /// Joins or drops the changes that matter least until only `count` are left.
    private static func merged(_ changes: [EQBand], to count: Int, ruler: Ruler) -> [EQBand] {
        let target = ruler.total(changes)
        var points = changes
        while points.count > count {
            var options = points.indices.map { i in points.enumerated().filter { $0.offset != i }.map(\.element) }
            for i in points.indices.dropLast() {
                let (one, next) = (points[i], points[i + 1])
                let share = abs(next.gain) / (abs(one.gain) + abs(next.gain))
                var joined = abs(one.gain) >= abs(next.gain) ? one : next
                joined.frequency = one.frequency * pow(next.frequency / one.frequency, share)
                joined.gain = (ruler.gain(one, at: joined.frequency) + ruler.gain(next, at: joined.frequency)).clamped(to: EQBand.gainRange)
                for q in [min(one.q, next.q) * 0.6, min(one.q, next.q)] {
                    joined.q = q.clamped(to: EQBand.qRange)
                    options.append(points[..<i] + [joined] + points[(i + 2)...])
                }
            }
            func error(_ option: [EQBand]) -> Double { ruler.error(zip(ruler.total(option), target).map(-)) }
            points = options.map { ($0, error($0)) }.min { $0.1 < $1.1 }!.0
        }
        return points
    }

    /// Nudges every setting, in the steps the device allows, for as long as the curve gets closer.
    private static func refined(
        _ start: [(slot: Int, band: EQBand)], _ device: EQDevice, _ target: [Double], _ ruler: Ruler
    ) -> [(slot: Int, band: EQBand)] {
        var placed = start
        var curves = placed.map { ruler.curve($0.band) }
        // A slight cost for strong settings keeps two points from fighting each other.
        func cost(_ left: [Double], _ bands: [EQBand]) -> Double {
            ruler.error(left) + bands.reduce(0) { $0 + $1.gain * $1.gain } * 1e-4
        }
        var left = target.indices.map { i in curves.reduce(0) { $0 + $1[i] } - target[i] }
        var best = cost(left, placed.map(\.band))
        for (gain, place, width) in [(3.0, 1.35, 1.5), (1, 1.12, 1.2), (0.5, 1.04, 1.1), (0.1, 1.015, 1.03)] {
            for _ in 0..<25 {
                var isBetter = false
                for i in placed.indices where placed[i].band.gain != 0 {
                    for (g, f, q) in [
                        (gain, 1.0, 1.0), (-gain, 1, 1), (0, place, 1), (0, 1 / place, 1), (0, 1, width), (0, 1, 1 / width),
                        (gain, 1, width), (-gain, 1, 1 / width),
                    ] {
                        let slot = device.slots[placed[i].slot]
                        var band = placed[i].band
                        band.gain += g
                        band.frequency *= f
                        band.q *= q
                        band = slot.nearest(band)
                        guard band != placed[i].band else { continue }
                        let curve = ruler.curve(band)
                        let trial = left.indices.map { left[$0] - curves[i][$0] + curve[$0] }
                        var bands = placed.map(\.band)
                        bands[i] = band
                        let value = cost(trial, bands)
                        if value < best - 1e-6 { (placed[i].band, curves[i], left, best, isBetter) = (band, curve, trial, value, true) }
                    }
                }
                if !isBetter { break }
            }
        }
        return placed
    }

    /// Works out curves quickly at a fixed set of frequencies.
    private struct Ruler {
        let frequencies: [Double]
        private let sampleRate: Double
        private let cosines: [(one: Double, two: Double)]
        private let weights: [Double]
        private let evenly: [Double]
        private let priorities: Priorities
        /// A bell about an octave wide.
        private static let bell = (-9...9).map { 0.5 + 0.5 * cos(.pi * Double($0) / 10) }

        init(sampleRate: Double, taste: [EQBand], priorities: Priorities) {
            self.sampleRate = sampleRate
            self.priorities = priorities
            let places = (0..<100).map { 20 * pow(1000, Double($0) / 99) }.filter { $0 < sampleRate * 0.45 }
            frequencies = places
            cosines = places.map { (cos(2 * .pi * $0 / sampleRate), cos(4 * .pi * $0 / sampleRate)) }
            let filters = taste.filters(sampleRate: sampleRate)
            // The very ends of the range are hard to hear.
            let ears = places.map { $0 < 30 || $0 > 15_000 ? 0.3 : $0 > 10_000 ? priorities.top : 1.0 }
            let raw = zip(places, ears).map { place, ear in
                ear * (1 + priorities.taste * abs(filters.reduce(0) { $0 + $1.decibels(at: place, sampleRate: sampleRate) }))
            }
            weights = raw.map { $0 / raw.reduce(0, +) }
            evenly = ears.map { $0 / ears.reduce(0, +) }
        }

        /// The difference in overall level.
        func shift(_ left: [Double]) -> Double {
            zip(left, weights).reduce(0) { $0 + $1.0 * $1.1 }.clamped(to: -priorities.movesLevel...priorities.movesLevel)
        }

        /// Leaves only what is about an octave wide or wider.
        func broad(_ left: [Double]) -> [Double] {
            left.indices.map { i in
                var (sum, weight) = (0.0, 0.0)
                for (k, share) in Self.bell.enumerated() where left.indices.contains(i + k - 9) {
                    sum += left[i + k - 9] * share
                    weight += share
                }
                return sum / weight
            }
        }

        /// The difference with its narrow parts reduced to what they count for.
        func felt(_ left: [Double]) -> [Double] {
            let shift = shift(left), level = left.map { $0 - shift }
            guard priorities.narrow < 1 else { return level }
            let share = priorities.narrow.squareRoot()
            return zip(level, broad(level)).map { $1 + ($0 - $1) * share }
        }

        func curve(_ band: EQBand) -> [Double] {
            guard band.gain != 0 else { return frequencies.map { _ in 0 } }
            let f = Biquad(band, sampleRate: sampleRate)
            let top = (f.b0 * f.b0 + f.b1 * f.b1 + f.b2 * f.b2, 2 * f.b1 * (f.b0 + f.b2), 2 * f.b0 * f.b2)
            let bottom = (1 + f.a1 * f.a1 + f.a2 * f.a2, 2 * f.a1 * (1 + f.a2), 2 * f.a2)
            return cosines.map { c in
                10 * log10((top.0 + top.1 * c.one + top.2 * c.two) / (bottom.0 + bottom.1 * c.one + bottom.2 * c.two))
            }
        }

        func total(_ bands: [EQBand]) -> [Double] {
            bands.reduce(into: frequencies.map { _ in 0.0 }) { sum, band in
                guard band.gain != 0 else { return }
                for (i, value) in curve(band).enumerated() { sum[i] += value }
            }
        }

        func gain(_ band: EQBand, at frequency: Double) -> Double {
            band.gain == 0 ? 0 : Biquad(band, sampleRate: sampleRate).decibels(at: frequency, sampleRate: sampleRate)
        }

        /// How far off a curve is, by what matters.
        func error(_ left: [Double]) -> Double { zip(felt(left), weights).reduce(0) { $0 + $1.0 * $1.0 * $1.1 } }

        /// The average squared difference, with every audible place counted alike.
        func plain(_ left: [Double]) -> Double { zip(left, evenly).reduce(0) { $0 + $1.0 * $1.0 * $1.1 } }
    }
}
