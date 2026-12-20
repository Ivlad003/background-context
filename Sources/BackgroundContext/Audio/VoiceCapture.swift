import AVFoundation
import CoreAudio
import Foundation

/// Use the selected HAL device's own format, even when macOS defaults to a
/// Bluetooth headset with a different rate and channel count. The process tap
/// is independent and stays pinned across microphone changes.
final class VoiceCapture {
    private var microphone: any VoiceInput
    private var system: ApplicationAudioTap?
    private var target: VoiceDevices.ApplicationBinding?
    private var lastCheck = Date.distantPast

    private let presenceOnly:Bool
    init(microphone: (any VoiceInput)? = nil, presenceOnly:Bool = false) {
        self.presenceOnly=presenceOnly
        self.microphone=microphone ?? RoomInput(presenceOnly:presenceOnly)
    }

    func start(settings: AudioSettings, includeSystem: Bool) throws {
        do {
            let output = try VoiceDevices.output(includeSystem: includeSystem, bundle: settings.outputApp)
            try microphone.start(settings:settings, includeSystem:false)
            if output != .off {
                let source = ApplicationAudioTap()
                try source.start(output, presenceOnly:presenceOnly)
                system = source
                if case let .specific(binding) = output { target = binding }
            }
            lastCheck = .distantPast
        } catch {
            stop()
            throw error
        }
    }

    func adoptMicrophone(from replacement: VoiceCapture) {
        swap(&microphone,&replacement.microphone)
        replacement.stop()
    }
    var deviceLabel: String? { (microphone as? RoomInput)?.label }

    func read() throws -> ([Float], [Float]) {
        let now=Date()
        if let target, now.timeIntervalSince(lastCheck) >= 0.65 {
            guard VoiceDevices.valid(target) else { throw VoiceIssue.applicationUnavailable }
            lastCheck=now
        }
        return (try microphone.read().0, system?.ring?.drain() ?? [])
    }

    func setDirect(_ enabled: Bool) {
        microphone.setDirect(enabled)
        system?.ring?.reset(enabled: !enabled)
    }

    func stop() {
        microphone.stop()
        system?.stop()
        system = nil
        target = nil
    }
    deinit { stop() }
}

private final class ApplicationAudioTap {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?
    private(set) var ring: VoiceRing?
    private let queue = DispatchQueue(label: "app.background-context.system-audio", qos: .userInteractive)
    private let issue = VoiceIssue("Не вдалося отримати звук програм. Перевірте доступ до системного аудіо в параметрах приватності macOS.")

    /// Core Audio process objects are distinct from UNIX process IDs.
    private func ownProcess() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var id: AudioObjectID = 0
        var pid = getpid()
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return status == noErr && id != 0 ? [id] : []
    }

    func start(_ output: VoiceDevices.Output, presenceOnly:Bool) throws {
        let description: CATapDescription
        switch output {
        case .off:
            throw VoiceIssue.applicationUnavailable
        case .all:
            description = CATapDescription(monoGlobalTapButExcludeProcesses: ownProcess())
        case .specific(let selected):
            let ids = Array(selected.clients.keys)
            guard !ids.isEmpty else { throw VoiceIssue.applicationUnavailable }
            description = CATapDescription(monoMixdownOfProcesses: ids)
            guard !description.isExclusive, Set(description.processes) == Set(ids) else {
                throw VoiceIssue.applicationUnavailable
            }
            if #available(macOS 26.0, *) {
                description.isProcessRestoreEnabled = false
            }
        }
        description.name = "Background Context"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { throw issue }

        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mChannelsPerFrame == 1, (8_000...384_000).contains(format.mSampleRate)
        else { throw issue }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Background Context",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true] as [String: Any]]
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate) == noErr else { throw issue }
        let ring = VoiceRing(rate: format.mSampleRate, presenceOnly:presenceOnly)
        self.ring = ring
        let status = AudioDeviceCreateIOProcIDWithBlock(&callback, aggregate, queue) { _, input, _, _, _ in
            guard input.pointee.mNumberBuffers > 0 else { return }
            let buffer = input.pointee.mBuffers
            guard let bytes = buffer.mData, buffer.mNumberChannels == 1 else { return }
            ring.append(bytes.assumingMemoryBound(to: Float.self),
                        count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride, stride: 1)
        }
        guard status == noErr, let callback, AudioDeviceStart(aggregate, callback) == noErr else { throw issue }
    }

    func stop() {
        if let callback {
            AudioDeviceStop(aggregate, callback)
            AudioDeviceDestroyIOProcID(aggregate, callback)
            self.callback = nil
        }
        if aggregate != 0 {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = 0
        }
        if tap != 0 {
            AudioHardwareDestroyProcessTap(tap)
            tap = 0
        }
        ring = nil
    }

    deinit { stop() }
}
