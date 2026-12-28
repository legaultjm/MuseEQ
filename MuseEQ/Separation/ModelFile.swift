import Foundation
import Metal

/// The separation model's weights, as written by Tools/convert_model.py (safetensors, half precision).
struct ModelFile {
    struct Entry { let shape: [Int]; let range: Range<Int> }

    enum Problem: LocalizedError {
        case missing, damaged
        var errorDescription: String? {
            switch self {
            case .missing: "The separation model is not installed."
            case .damaged: "The separation model file is damaged. Convert it again."
            }
        }
    }

    static let url = URL.applicationSupportDirectory
        .appending(path: "MuseEQ/Models/mega53.safetensors")
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: url.path) }

    let sounds: [String]
    /// How many frequencies each band covers.
    let bands: [Int]
    let layers: Int
    let entries: [String: Entry]
    private let data: Data

    init(url: URL = Self.url) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Problem.missing }
        data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count > 8 else { throw Problem.damaged }
        let length = data.withUnsafeBytes { Int(clamping: UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))) }
        guard length < data.count - 8,
            let header = try? JSONSerialization.jsonObject(with: data[8..<(8 + length)]) as? [String: Any],
            let about = header["__metadata__"] as? [String: String],
            let sounds = try? JSONDecoder().decode([String].self, from: Data((about["sounds"] ?? "").utf8)),
            let bands = try? JSONDecoder().decode([Int].self, from: Data((about["bands"] ?? "").utf8)),
            let layers = Int(about["layers"] ?? "")
        else { throw Problem.damaged }
        var entries: [String: Entry] = [:]
        for (name, value) in header where name != "__metadata__" {
            guard let value = value as? [String: Any], let shape = value["shape"] as? [Int],
                let offsets = value["data_offsets"] as? [Int], offsets.count == 2,
                value["dtype"] as? String == "F16", offsets[0] >= 0,
                offsets[1] - offsets[0] == shape.reduce(2, *), 8 + length + offsets[1] <= data.count
            else { throw Problem.damaged }
            entries[name] = Entry(shape: shape, range: (8 + length + offsets[0])..<(8 + length + offsets[1]))
        }
        (self.sounds, self.bands, self.layers, self.entries) = (sounds, bands, layers, entries)
    }

    func buffer(_ entry: Entry, on device: any MTLDevice) -> (any MTLBuffer)? {
        data.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress! + entry.range.lowerBound, length: entry.range.count, options: .storageModeShared)
        }
    }

    func values(_ entry: Entry) -> [Float] {
        data.withUnsafeBytes { bytes in
            (0..<(entry.range.count / 2)).map {
                Float(Float16(bitPattern: bytes.loadUnaligned(fromByteOffset: entry.range.lowerBound + 2 * $0, as: UInt16.self)))
            }
        }
    }
}
