import Foundation
import Testing

@testable import MuseEQ

struct EQDeviceTests {
    private func change(_ frequency: Double, _ gain: Double, _ q: Double) -> EQBand {
        EQBand(frequency: frequency, gain: gain, q: q, lead: "a", leadName: "A")
    }
    private func curve(_ bands: [EQBand], _ frequency: Double) -> Double {
        bands.filters(sampleRate: 48_000).reduce(0) { $0 + $1.decibels(at: frequency, sampleRate: 48_000) }
    }
    private var crowded: [EQBand] {
        EQBand.starting + [
            change(57, 7, 0.8), change(81, 5, 0.4), change(220, 4, 0.8), change(310, 4, 0.8), change(810, -6, 0.8), change(1700, 5.5, 0.8),
            change(2900, 5, 0.4), change(8100, 8, 0.8),
        ]
    }

    @Test func whatFitsIsLeftAlone() {
        let bands = EQBand.starting + [change(120, 5.5, 0.8), change(1900, 6, 0.8)]
        for device in EQDevice.all {
            let fit = DeviceFit(bands, on: device, sampleRate: 48_000)
            #expect(fit.isDirect && fit.largest < 0.3 && fit.bands.filter { $0.gain != 0 }.map(\.frequency) == [120, 1900])
            #expect(fit.points[1].sources == [bands[2]])
        }
        // Ten bands always hold the ten this app allows.
        #expect(DeviceFit(crowded, on: .fiio, sampleRate: 48_000).isDirect)
    }

    @Test func fewerPointsStayCloseToTheCurve() {
        let fit = DeviceFit(crowded, on: .rme, sampleRate: 48_000)
        #expect(!fit.isDirect && fit.usual < 0.5 && fit.largest < 1)
        for frequency in stride(from: 30.0, to: 16_000, by: 97) {
            // The overall level is left out of what is heard and drawn, so only the shape has to match.
            #expect(abs(curve(fit.bands, frequency) - fit.shift - curve(crowded, frequency)) < 1)
        }
        // It may only move a little, or boosts would come out as cuts.
        #expect(abs(fit.shift) <= 1.001)
        for band in fit.bands where abs(band.gain) >= 3 { #expect(curve(crowded, band.frequency) * band.gain > 0) }
        #expect(fit.points.contains { $0.sources.count > 1 })
        let low = fit.points.map(\.band.frequency)
        #expect(low.dropFirst().dropLast() == low.dropFirst().dropLast().sorted()[...])
    }

    @Test func everySettingIsOneTheDeviceHas() {
        var shelves = crowded
        shelves[0].gain = 9
        for bands in [crowded, shelves, EQBand.starting + [change(30, 6, 0.3), change(45, -5, 8), change(70, 6, 5), change(95, -6, 9), change(150, 5, 4)]] {
            for device in EQDevice.all {
                let points = DeviceFit(bands, on: device, sampleRate: 48_000).points
                #expect(Set(points.map(\.name)).count == points.count && points.count <= device.slots.count)
                for point in points {
                    let slot = device.slots.first { $0.name == point.name }!
                    #expect(slot.nearest(point.band) == point.band && slot.shape == point.band.shape)
                }
            }
        }
    }

    @Test func aFlatCurveNeedsNothing() {
        let fit = DeviceFit(EQBand.starting, on: .rme, sampleRate: 48_000)
        #expect(fit.bands.allSatisfy { $0.gain == 0 } && fit.headroom == 0 && fit.isDirect)
    }

    @Test func fullCurvePlaysWhatTheDevicePlays() {
        let source = LoopSource(channels: [(0..<48_000).map { Float(0.1 * sin(2 * .pi * 1000 * Double($0) / 48_000)) }], sampleRate: 48_000)
        let bands = [change(1000, 6, 1)], device = [change(1000, 3, 1)]
        let render = LoopRender(source, bands: bands, leads: ["a"], device: device, matchesLoudness: false)
        let expected = LoopRender(source, bands: device, matchesLoudness: false)
        #expect(render[.full].audio.channels == expected[.full].audio.channels)
        #expect(render[.source].audio.channels == LoopRender(source, bands: bands, matchesLoudness: false)[.full].audio.channels)
    }
}
