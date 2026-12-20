import AVFoundation
import CoreAudio
import Foundation

/// Created only after explicit authorization. Keep a specific device for this
/// session even when it was selected via the system default.
final class VoiceCapture {
    private var engine = AVAudioEngine()
    private var microphone: VoiceRing?
    private var selected: VoiceDevices.Microphone?
    private var micRate: Double = 0
    private var micChannels: AVAudioChannelCount = 0
    private var system: ApplicationAudioTap?
    private var target: VoiceDevices.ApplicationBinding?
    private var lastCheck = Date.distantPast

    func start(settings: AudioSettings, includeSystem: Bool) throws {
        do {
            let device = try VoiceDevices.microphone(uid: settings.micUID)
            let output = try VoiceDevices.output(includeSystem: includeSystem, bundle: settings.outputApp)
            let node = engine.inputNode
            let unit = node.auAudioUnit
            if unit.deviceID != device.id { try unit.setDeviceID(device.id) }
            guard unit.deviceID == device.id else { throw VoiceIssue.microphoneUnavailable }
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, (8_000...384_000).contains(format.sampleRate),
                  format.commonFormat == .pcmFormatFloat32 else { throw VoiceIssue.microphoneUnavailable }
            if output != .off {
                let source = ApplicationAudioTap()
                try source.start(output)
                system = source
                if case let .specific(binding) = output { target = binding }
            }
            selected = device
            micRate = format.sampleRate
            micChannels = format.channelCount
            let ring = VoiceRing(rate: format.sampleRate)
            microphone = ring
            let stride = format.isInterleaved ? Int(format.channelCount) : 1
            node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                guard let data = buffer.floatChannelData else { return }
                ring.append(data[0], count: Int(buffer.frameLength), stride: stride)
            }
            engine.prepare()
            try engine.start()
            try checkSources()
        } catch {
            stop()
            if let error = error as? VoiceIssue { throw error }
            throw VoiceIssue.microphoneUnavailable
        }
    }

    /// Commit only the new microphone. Keep the original process tap, including
    /// its exact HAL client binding, alive and unchanged throughout the switch.
    func adoptMicrophone(from replacement:VoiceCapture) {
        swap(&engine,&replacement.engine)
        swap(&microphone,&replacement.microphone)
        swap(&selected,&replacement.selected)
        swap(&micRate,&replacement.micRate)
        swap(&micChannels,&replacement.micChannels)
        lastCheck = .distantPast
        replacement.stop()
    }
    var deviceLabel:String? {selected?.name}

    private func checkSources() throws {
        guard let selected, engine.isRunning, engine.inputNode.auAudioUnit.deviceID == selected.id else {
            throw VoiceIssue.microphoneUnavailable
        }
        let now = Date()
        if now.timeIntervalSince(lastCheck) >= 0.65 {
            let current = engine.inputNode.outputFormat(forBus: 0)
            guard VoiceDevices.valid(selected), current.sampleRate == micRate,
                  current.channelCount == micChannels, current.commonFormat == .pcmFormatFloat32 else {
                throw VoiceIssue.microphoneUnavailable
            }
            if let target, !VoiceDevices.valid(target) { throw VoiceIssue.applicationUnavailable }
            lastCheck = now
        }
    }

    func read() throws -> ([Float], [Float]) {
        try checkSources()
        return (microphone?.drain() ?? [], system?.ring?.drain() ?? [])
    }

    func setDirect(_ enabled: Bool) {
        microphone?.reset(enabled: true)
        system?.ring?.reset(enabled: !enabled)
    }

    func stop() {
        engine.stop()
        if microphone != nil { engine.inputNode.removeTap(onBus: 0) }
        microphone = nil
        selected = nil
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

    func start(_ output: VoiceDevices.Output) throws {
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
        let ring = VoiceRing(rate: format.mSampleRate)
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
