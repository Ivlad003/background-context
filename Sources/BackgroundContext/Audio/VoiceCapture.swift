import CoreAudio
import Foundation

/// The app tap has its own lifetime. A microphone transition never replaces it
/// or changes a selected process into the global mix.
protocol VoiceApplicationStream: AnyObject {
    func start(bundle: String?, presenceOnly: Bool) throws
    func read() throws -> [Float]
    func setDirect(_ enabled: Bool)
    func stop()
}

final class VoiceCapture {
    private let makeMicrophone: () -> any VoiceInput
    private let makeTap: () -> any VoiceApplicationStream
    private let presenceOnly: Bool
    private var microphone: (any VoiceInput)?
    private var system: (any VoiceApplicationStream)?
    private var direct = false

    convenience init(microphone: (any VoiceInput)? = nil, presenceOnly: Bool = false) {
        self.init(presenceOnly: presenceOnly,
                  makeMicrophone: { microphone ?? RoomInput(presenceOnly: presenceOnly) },
                  makeTap: { ApplicationAudioTap() })
    }

    init(presenceOnly: Bool = false, makeMicrophone: @escaping () -> any VoiceInput,
         makeTap: @escaping () -> any VoiceApplicationStream) {
        self.presenceOnly = presenceOnly
        self.makeMicrophone = makeMicrophone
        self.makeTap = makeTap
    }

    func start(settings: AudioSettings, includeSystem: Bool) throws {
        guard system == nil, microphone == nil else { throw VoiceIssue.invalidReply }
        guard includeSystem || settings.microphoneOff != true else { throw VoiceIssue.noAudioSource }
        do {
            if includeSystem {
                let stream = makeTap()
                system = stream
                try stream.start(bundle: settings.outputApp, presenceOnly: presenceOnly)
            }
            if settings.microphoneOff != true {
                try openMicrophone(settings)
            }
        } catch {
            stop()
            throw error
        }
    }

    private func openMicrophone(_ settings: AudioSettings) throws {
        let candidate = makeMicrophone()
        do {
            try candidate.start(settings: settings, includeSystem: false)
            microphone = candidate
        } catch {
            candidate.stop()
            throw error
        }
    }

    func setMicrophoneEnabled(_ enabled: Bool, uid: String?) throws -> String? {
        guard system != nil else { throw VoiceIssue.applicationUnavailable }
        if enabled {
            if microphone == nil {
                var settings = AudioSettings()
                settings.micUID = uid
                try openMicrophone(settings)
            }
        } else {
            if direct { setDirect(false) }
            microphone?.stop()
            microphone = nil
        }
        return deviceLabel
    }

    func adoptMicrophone(from replacement: VoiceCapture) {
        swap(&microphone, &replacement.microphone)
        replacement.stop()
    }
    var deviceLabel: String? { (microphone as? RoomInput)?.label }

    func read() throws -> ([Float], [Float]) {
        guard microphone != nil || system != nil else { throw VoiceIssue.noAudioSource }
        return (try microphone?.read().0 ?? [], try system?.read() ?? [])
    }

    func setDirect(_ enabled: Bool) {
        guard let microphone else { return }
        direct = enabled
        microphone.setDirect(enabled)
        system?.setDirect(enabled)
    }

    func stop() {
        microphone?.stop()
        microphone = nil
        system?.stop()
        system = nil
        direct = false
    }
    deinit { stop() }
}

private final class ApplicationAudioTap: VoiceApplicationStream {
    private var target: VoiceDevices.ApplicationBinding?
    private var lastCheck = Date.distantPast
    private var tapRate: Double = 0
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?
    private var ring: VoiceRing?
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

    func start(bundle: String?, presenceOnly: Bool) throws {
        let output = try VoiceDevices.output(includeSystem:true, bundle:bundle)
        let description: CATapDescription
        switch output {
        case .off:
            throw VoiceIssue.applicationUnavailable
        case .all:
            description = CATapDescription(monoGlobalTapButExcludeProcesses: ownProcess())
        case .specific(let selected):
            target = selected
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

        tapRate = try sampleRate()

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Background Context",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true] as [String: Any]]
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate) == noErr else { throw issue }
        let ring = VoiceRing(rate: tapRate, presenceOnly:presenceOnly)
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

    private func sampleRate() throws -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mChannelsPerFrame == 1, (8_000...384_000).contains(format.mSampleRate)
        else { throw issue }

        return format.mSampleRate
    }

    func read() throws -> [Float] {
        guard let ring, callback != nil, aggregate != kAudioObjectUnknown, tap != kAudioObjectUnknown else {
            throw VoiceIssue.applicationUnavailable
        }
        // No samples is normal when Chrome or Zoom pauses. Verify the actual
        // tap, its aggregate and the exact pinned clients instead of a timer on silence.
        let now = Date()
        if now.timeIntervalSince(lastCheck) >= 0.65 {
            guard VoiceDevices.aggregateAlive(aggregate), try sampleRate() == tapRate else {
                throw VoiceIssue.applicationUnavailable
            }
            if let target, !VoiceDevices.valid(target) { throw VoiceIssue.applicationUnavailable }
            lastCheck = now
        }
        return ring.drain()
    }

    func setDirect(_ enabled: Bool) { ring?.reset(enabled: !enabled) }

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
        target = nil
        lastCheck = .distantPast
        tapRate = 0
    }

    deinit { stop() }
}
