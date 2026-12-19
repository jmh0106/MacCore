import AudioToolbox
import CoreAudio
import Foundation

enum MixerError: LocalizedError {
    case failed(String)
    var errorDescription: String? { if case .failed(let message) = self { return message }; return nil }
}

enum AudioRole: CaseIterable {
    case output, alerts, input

    var selector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .alerts: kAudioHardwarePropertyDefaultSystemOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        }
    }

    var scope: AudioObjectPropertyScope {
        self == .input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }
}

struct MixerDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let input: Bool
    let output: Bool
    let alerts: Bool
}

enum MixerHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let global = kAudioObjectPropertyScopeGlobal
    static let prefix = "com.maccore.mixer."

    static func property(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = global,
                         _ channel: UInt32 = 0) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: channel)
    }

    static func read<T>(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, into value: inout T) -> Bool {
        var address = property
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) == noErr &&
            size == MemoryLayout<T>.size
        }
    }

    static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = global) -> UInt32 {
        var value: UInt32 = 0
        return read(object, property(selector, scope), into: &value) ? value : 0
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var ref: Unmanaged<CFString>?
        guard read(object, property(selector), into: &ref), let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = global) -> [AudioObjectID] {
        var address = property(selector, scope)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &bytes) == noErr,
              bytes > 0, bytes % 4 == 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / 4)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        return status == noErr ? Array(ids.prefix(Int(bytes) / 4)) : []
    }

    static func writable(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var address = property
        var yes = DarwinBoolean(false)
        return AudioObjectHasProperty(object, &address)
            && AudioObjectIsPropertySettable(object, &address, &yes) == noErr && yes.boolValue
    }

    static func write<T>(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = property
        return withUnsafeBytes(of: value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32($0.count), $0.baseAddress!) == noErr
        }
    }

    static func devices() -> [MixerDevice] {
        objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix(prefix),
                  let name = string(id, kAudioObjectPropertyName),
                  number(id, kAudioDevicePropertyDeviceIsAlive) != 0 else { return nil }
            let input = number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyScopeInput) != 0
            let output = number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyScopeOutput) != 0
            let alerts = number(id, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioDevicePropertyScopeOutput) != 0
            guard input || output || alerts else { return nil }
            return MixerDevice(id: id, uid: uid, name: name, input: input, output: output, alerts: alerts)
        }
    }

    static func volumeProperties(_ id: AudioDeviceID, _ role: AudioRole) -> [AudioObjectPropertyAddress] {
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            let address = property(selector, role.scope)
            if writable(id, address) { return [address] }
        }
        return [UInt32(1), 2].map { property(kAudioDevicePropertyVolumeScalar, role.scope, $0) }
            .filter { writable(id, $0) }
    }

    static func volume(_ id: AudioDeviceID, _ role: AudioRole) -> Float? {
        let levels = volumeProperties(id, role).compactMap { address -> Float? in
            var scalar: Float = 0
            guard read(id, address, into: &scalar), scalar.isFinite else { return nil }
            return max(0, min(1, scalar))
        }
        return levels.max()
    }
}

// Created only in response to an explicit per-app control change. The default 100%
// route is the application's own output and requires no capture or background I/O.
@available(macOS 14.2, *)
final class MixerRoute {
    let sources: [AudioObjectID]
    let device: MixerDevice
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private let gain: OpaquePointer

    init(sources: [AudioObjectID], device: MixerDevice, level: Float) throws {
        self.sources = sources
        self.device = device
        guard !sources.isEmpty, let gain = MixerGainCreate(level) else {
            throw MixerError.failed("재생 중인 앱을 찾을 수 없습니다.")
        }
        self.gain = gain
        let description = CATapDescription(stereoMixdownOfProcesses: sources)
        description.name = "MacCore Mixer"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr,
              let tapUID = MixerHAL.string(tap, kAudioTapPropertyUID) else {
            throw MixerError.failed("앱 소리에 접근할 수 없습니다. 시스템 오디오 녹음 권한을 확인하세요.")
        }
        let output: [String: Any] = [kAudioSubDeviceUIDKey: device.uid, kAudioSubDeviceInputChannelsKey: 0]
        let subTap: [String: Any] = [kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MacCore Mixer",
            kAudioAggregateDeviceUIDKey: MixerHAL.prefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: device.uid,
            kAudioAggregateDeviceSubDeviceListKey: [output],
            kAudioAggregateDeviceTapListKey: [subTap],
            kAudioAggregateDeviceTapAutoStartKey: false
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate) == noErr else {
            throw MixerError.failed("선택한 출력 장치에 연결할 수 없습니다.")
        }
        // Never pass through a physical input. Only accept one stereo tap feeding stereo output.
        // HAL can publish the streams just after the aggregate itself is created.
        // Wait on the mixer queue, never on the audio callback or the UI thread.
        var ready = false
        for _ in 0..<10 {
            if MixerHAL.objects(aggregate, kAudioAggregateDevicePropertySubTapList).count == 1,
               Self.isStereo(aggregate, .input), Self.isStereo(aggregate, .output) {
                ready = true
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard ready else {
            throw MixerError.failed("이 장치의 채널 구성에서는 앱별 조절을 지원하지 않습니다.")
        }
        guard MixerAttach(aggregate, gain, &proc) == noErr, let proc,
              AudioDeviceStart(aggregate, proc) == noErr else {
            throw MixerError.failed("믹서를 시작하지 못했습니다. 시스템 오디오 녹음 권한과 출력 장치를 확인하세요.")
        }
    }

    private static func isStereo(_ device: AudioDeviceID, _ role: AudioRole) -> Bool {
        let streams = MixerHAL.objects(device, kAudioDevicePropertyStreams, role.scope)
        var count: UInt32 = 0
        for stream in streams {
            var format = AudioStreamBasicDescription()
            guard MixerHAL.read(stream, MixerHAL.property(kAudioStreamPropertyVirtualFormat), into: &format),
                  format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32 else { return false }
            count += format.mChannelsPerFrame
        }
        return count == 2
    }

    func setGain(_ level: Float) { MixerGainSet(gain, level) }

    deinit {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        MixerGainFree(gain)
    }
}
