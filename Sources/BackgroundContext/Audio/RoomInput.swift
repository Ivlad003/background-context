import Foundation
import CoreAudio

/// Single-input mode. Use the existing HAL stream as-is. In particular do not
/// ask AVAudioEngine to renegotiate the duplex Bluetooth format during a call.
final class RoomInput: VoiceInput {
    private let presenceOnly:Bool
    init(presenceOnly:Bool = false) {self.presenceOnly=presenceOnly}
    private let io = DispatchQueue(label:"app.background-context.room.input",qos:.userInteractive)
    private var device:VoiceDevices.Microphone?
    private var callback:AudioDeviceIOProcID?
    private var ring:VoiceRing?
    private var rate:Double=0
    private var lastCheck=Date.distantPast
    private(set) var label=""
    private func format(_ id:AudioObjectID) throws -> AudioStreamBasicDescription {
        var property=AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreamFormat,
            mScope:kAudioDevicePropertyScopeInput,mElement:0)
        var format=AudioStreamBasicDescription(), size=UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(id,&property,0,nil,&size,&format)==noErr,
              format.mFormatID==kAudioFormatLinearPCM,format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel==32,format.mChannelsPerFrame>0,
              (8000...384000).contains(format.mSampleRate) else {throw VoiceIssue.microphoneUnavailable}
        return format
    }
    func start(settings:AudioSettings,includeSystem:Bool) throws {
        guard !includeSystem,device==nil else {throw VoiceIssue.microphoneUnavailable}
        let mic=try VoiceDevices.microphone(uid:settings.micUID)
        let spec=try format(mic.id)
        device=mic;rate=spec.mSampleRate
        label="\(mic.name) · \(Int(rate)) Гц · канал 1"
        let samples=VoiceRing(rate:rate,presenceOnly:presenceOnly)
        ring=samples
        let status=AudioDeviceCreateIOProcIDWithBlock(&callback,mic.id,io) { _,input,_,_,_ in
            guard input.pointee.mNumberBuffers>0 else {return}
            let buffer=input.pointee.mBuffers
            guard let bytes=buffer.mData,buffer.mNumberChannels>0 else {return}
            let channels=Int(buffer.mNumberChannels)
            samples.append(bytes.assumingMemoryBound(to:Float.self),count:Int(buffer.mDataByteSize)/4/channels,stride:channels)
        }
        guard status==noErr,let callback,AudioDeviceStart(mic.id,callback)==noErr else {
            stop();throw VoiceIssue("Не вдалося відкрити \(mic.name). Перевірте підключення та доступ до мікрофона.")
        }
    }
    func read() throws -> ([Float],[Float]) {
        guard let device,let ring else {throw VoiceIssue.microphoneUnavailable}
        if Date().timeIntervalSince(lastCheck)>0.6 {
            guard VoiceDevices.valid(device),try format(device.id).mSampleRate==rate else {throw VoiceIssue.microphoneUnavailable}
            lastCheck=Date()
        }
        return (ring.drain(),[])
    }
    func setDirect(_ enabled:Bool) {ring?.reset(enabled:true)}
    func stop() {
        if let device,let callback {
            AudioDeviceStop(device.id,callback)
            AudioDeviceDestroyIOProcID(device.id,callback)
        }
        callback=nil;device=nil;ring=nil
    }
    deinit {stop()}
}
