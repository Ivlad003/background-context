import AppKit
import CoreAudio
import Darwin
import Foundation

extension VoiceIssue {
    static let noAudioSource = VoiceIssue("Виберіть звук програми або ввімкніть мікрофон у меню біля «Слухати».")
    static let microphoneUnavailable = VoiceIssue("Мікрофон недоступний. Відкрийте стрілку біля «Слухати», виберіть доступний пристрій і спробуйте знову.")
    static let applicationUnavailable = VoiceIssue("Джерело звуку програми недоступне або змінилося. Увімкніть відтворення у вибраній програмі та перезапустіть слухання.")
}

/// Selection is independent of capture. A missing explicit choice never means a broader default.
enum VoiceDevices {
    struct Microphone: Equatable {
        let id: AudioObjectID
        let uid: String
        let name: String
    }
    struct Application: Equatable {
        let pid: pid_t
        let bundle: String
        let path: String
        let name: String
    }
    struct AudioClient: Equatable {
        let id: AudioObjectID
        let pid: pid_t
        let executable: String
        let ancestors: [pid_t]
        let active: Bool

        func belongs(to app: Application) -> Bool {
            guard pid > 0, app.pid > 0, !app.path.isEmpty,
                  executable.hasPrefix(app.path + "/Contents/") else { return false }
            if pid == app.pid { return true }
            // Chromium and Electron usually own audio in a nested helper. Never
            // select by a substring, icon, localized name, or bundle-ID prefix.
            return ancestors.contains(app.pid)
        }
    }
    struct ApplicationBinding: Equatable {
        let app: Application
        let clients: [AudioObjectID: pid_t]

        func check(running: [Application], audio: [AudioClient]) -> Bool {
            guard running.contains(app), !clients.isEmpty else { return false }
            let current = audio.filter { $0.belongs(to: app) }
            // Keep the same HAL objects even if playback temporarily goes silent.
            // A new audio process requires another explicit start.
            return clients.allSatisfy { id, pid in current.contains { $0.id == id && $0.pid == pid } }
                && current.filter(\.active).allSatisfy { clients[$0.id] == $0.pid }
        }
    }

    enum Output: Equatable { case off, all, specific(ApplicationBinding) }

    static func selectMicrophone(uid: String?, defaultID: AudioObjectID,
                                 from devices: [Microphone]) throws -> Microphone {
        let matches = devices.filter { device in
            if let uid { return !uid.isEmpty && uid == device.uid }
            return defaultID != 0 && device.id == defaultID
        }
        guard matches.count == 1, let match = matches.first else { throw VoiceIssue.microphoneUnavailable }
        return match
    }

    static func selectOutput(includeSystem: Bool, bundle: String?, apps: [Application],
                             audio: [AudioClient]) throws -> Output {
        guard includeSystem else { return .off }
        guard let bundle else { return .all }
        let matches = apps.filter { $0.bundle == bundle }
        guard !bundle.isEmpty, matches.count == 1, let app = matches.first else {
            throw VoiceIssue.applicationUnavailable
        }
        let eligible = audio.filter { $0.belongs(to: app) && $0.active }
        guard !eligible.isEmpty else { throw VoiceIssue.applicationUnavailable }
        var pinned = [AudioObjectID: pid_t]()
        for process in eligible {
            guard process.id != 0, pinned[process.id] == nil else { throw VoiceIssue.applicationUnavailable }
            pinned[process.id] = process.pid
        }
        return .specific(ApplicationBinding(app: app, clients: pinned))
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0,
              size <= 1_048_576, Int(size) % MemoryLayout<AudioObjectID>.stride == 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = values.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(values.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func microphones() -> [Microphone] {
        ids(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard number(id, kAudioDevicePropertyDeviceIsAlive) == 1,
                  !ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput).isEmpty,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty,
                  let name = string(id, kAudioObjectPropertyName), !name.isEmpty else { return nil }
            return Microphone(id: id, uid: uid, name: name)
        }
    }

    static func speakers()->[VoiceSourceChoice] {
        let list=ids(system,kAudioHardwarePropertyDevices).compactMap { id -> VoiceSourceChoice? in
            guard number(id,kAudioDevicePropertyDeviceIsAlive)==1,
                  !ids(id,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeOutput).isEmpty,
                  let uid=string(id,kAudioDevicePropertyDeviceUID),!uid.isEmpty,
                  let name=string(id,kAudioObjectPropertyName) else {return nil}
            return VoiceSourceChoice(id:uid,name:name)
        }
        return list.filter{item in list.filter{$0.id==item.id}.count==1}.sorted{$0.name<$1.name}
    }
    static func speaker(_ uid:String?) throws -> VoiceSourceChoice {
        let chosen=uid ?? number(system,kAudioHardwarePropertyDefaultOutputDevice).flatMap{string($0,kAudioDevicePropertyDeviceUID)}
        guard let chosen,let device=speakers().first(where:{$0.id==chosen}) else {throw VoiceIssue.speaker}
        return device
    }

    static func microphoneChoices() -> [VoiceSourceChoice] {
        Dictionary(grouping: microphones(), by: \.uid).compactMap { uid, devices in
            guard devices.count == 1, let device = devices.first else { return nil }
            return VoiceSourceChoice(id: uid, name: device.name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func microphone(uid: String?) throws -> Microphone {
        if uid == nil {
            guard let id=number(system,kAudioHardwarePropertyDefaultInputDevice),id != 0,
                  number(id,kAudioDevicePropertyDeviceIsAlive)==1,
                  !ids(id,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeInput).isEmpty,
                  let stable=string(id,kAudioDevicePropertyDeviceUID),!stable.isEmpty else {throw VoiceIssue.microphoneUnavailable}
            return Microphone(id:id,uid:stable,name:string(id,kAudioObjectPropertyName) ?? "Системний вхід")
        }
        return try selectMicrophone(uid:uid,defaultID:0,from:microphones())
    }
    static func valid(_ mic: Microphone) -> Bool {
        number(mic.id, kAudioDevicePropertyDeviceIsAlive) == 1 && string(mic.id, kAudioDevicePropertyDeviceUID) == mic.uid
    }

    private static func applications() -> [Application] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier > 0, app.processIdentifier != getpid(),
                  let bundle = app.bundleIdentifier, !bundle.isEmpty, let path = app.bundleURL?.path,
                  let name = app.localizedName else { return nil }
            return Application(pid: app.processIdentifier, bundle: bundle, path: path, name: name)
        }
    }
    static func applicationChoices() -> [VoiceSourceChoice] {
        Dictionary(grouping: applications(), by: \.bundle).compactMap { bundle, apps in
            guard apps.count == 1, let app = apps.first else { return nil }
            return VoiceSourceChoice(id: bundle, name: app.name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func clients(for app: Application) -> [AudioClient] {
        ids(system, kAudioHardwarePropertyProcessObjectList).compactMap { id in
            guard let raw = number(id, kAudioProcessPropertyPID), let pid = pid_t(exactly: raw),
                  pid > 1, pid != getpid() else { return nil }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            let executable = String(cString: path)
            guard pid == app.pid || executable.hasPrefix(app.path + "/Contents/") else { return nil }
            var ancestors = [pid_t]()
            var parent = pid
            while parent != app.pid && parent > 1 && ancestors.count < 12 {
                var info = proc_bsdinfo()
                let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(parent, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes,
                      info.pbi_uid == getuid(), let next = pid_t(exactly: info.pbi_ppid) else { return nil }
                ancestors.append(next)
                parent = next
            }
            return AudioClient(id: id, pid: pid, executable: executable, ancestors: ancestors,
                               active: number(id, kAudioProcessPropertyIsRunningOutput) == 1)
        }
    }

    static func output(includeSystem: Bool, bundle: String?) throws -> Output {
        guard includeSystem else { return .off }
        guard let bundle else { return .all }
        let apps = applications()
        let audio = apps.first(where: { $0.bundle == bundle }).map { clients(for: $0) } ?? []
        return try selectOutput(includeSystem: true, bundle: bundle, apps: apps, audio: audio)
    }
    static func aggregateAlive(_ device: AudioObjectID) -> Bool {
        number(device, kAudioDevicePropertyDeviceIsAlive) == 1
    }
    static func valid(_ target: ApplicationBinding) -> Bool {
        target.check(running: applications(), audio: clients(for: target.app))
    }
}
