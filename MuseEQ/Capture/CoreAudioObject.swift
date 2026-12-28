import CoreAudio
import Foundation

struct CoreAudioError: LocalizedError {
    let action: String
    let status: OSStatus

    var errorDescription: String? { "Could not \(action) (Core Audio error \(status))." }

    static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw CoreAudioError(action: action, status: status) }
    }
}

extension AudioObjectPropertyAddress {
    init(_ selector: AudioObjectPropertySelector) {
        self.init(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    /// Reads a fixed-size property. `initial` supplies the type and is replaced on success.
    func read<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, initial: Value, action: String
    ) throws -> Value {
        var address = AudioObjectPropertyAddress(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        var value = initial
        try CoreAudioError.check(
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value), action)
        return value
    }

    func readString(_ selector: AudioObjectPropertySelector, action: String) throws -> String {
        let value: Unmanaged<CFString>? = try read(selector, initial: nil, action: action)
        guard let value else {
            throw CoreAudioError(action: action, status: kAudioHardwareUnspecifiedError)
        }
        return value.takeRetainedValue() as String
    }

    static func allDevices() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        try CoreAudioError.check(
            AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), "list audio devices")
        var devices = [AudioObjectID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try CoreAudioError.check(
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices),
            "list audio devices")
        return Array(devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Core Audio's object for a running process, or nil if that process has not used audio.
    static func process(pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

/// Finds apps holding an audio device in exclusive mode, whose sound may bypass capture.
enum ExclusiveMode {
    static func owners() -> Set<pid_t> {
        let devices = (try? AudioObjectID.allDevices()) ?? []
        let owners = devices.compactMap {
            try? $0.read(
                kAudioDevicePropertyHogMode, initial: pid_t(-1), action: "read exclusive mode")
        }
        return Set(owners.filter { $0 > 0 && $0 != getpid() })
    }
}
