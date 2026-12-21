import SwiftUI
import AVFoundation

extension Assistant {
    /// A one-time local handoff. Do not infer consent to resubmit historic text.
    func restoreVisibleChat() {
        let file=archive.directory.appending(path:"resume-visible-chat.json")
        guard messages.isEmpty,let attrs=try? FileManager.default.attributesOfItem(atPath:file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,attrs[.posixPermissions] as? Int == 0o600,
              (attrs[.size] as? Int ?? Int.max)<1_000_000,
              let bytes=try? Data(contentsOf:file),let lines=try? JSONDecoder().decode([String].self,from:bytes),
              !lines.isEmpty,lines.count<=100 else {return}
        messages=lines.enumerated().map{Exchange(text:$0.element,mine:$0.offset%2==0,restored:true)}
        try? FileManager.default.removeItem(at:file)
    }

    /// Local level meter. Never constructs a recognizer, encoder or network client.
    func measureInput() {
        guard !microphoneOff,voiceRoom,!continuous,!interfaceOnly,!active,!busy,!loadingVoice,!locked else {return}
        let auth=AVCaptureDevice.authorizationStatus(for:.audio)
        guard auth == .authorized else {
            if auth == .notDetermined {
                let ticket=UUID()
                microphoneID=ticket;starting=true;checkingInput=true;single=true
                openingStage="Дозвольте мікрофон у вікні macOS"
                startupTimeout=Task { [weak self] in
                    do {try await Task.sleep(for:.seconds(25))} catch {return}
                    guard let self,self.microphoneID==ticket else {return}
                    self.stop();self.notice="Завершіть вибір у macOS і повторіть перевірку."
                }
                startAudio=Task { [weak self] in
                    let granted=await AVCaptureDevice.requestAccess(for:.audio)
                    guard let self,!Task.isCancelled,self.microphoneID==ticket else {return}
                    self.stop()
                    if granted {self.measureInput()}
                    else {self.notice="Дозвольте Background Context у Системні параметри → Приватність і безпека → Мікрофон."}
                }
            } else {notice="Дозвольте Background Context у Системні параметри → Приватність і безпека → Мікрофон."}
            return
        }
        let time=Date(),token=UUID(),settings=prefs.audio
        let probe=VoiceInputSession(queue:.init(label:"app.background-context.level",qos:.userInitiated),makeInput:{RoomInput()})
        inputLabel="";notice="";roomStopped=false;microphoneID=token
        openingStage="Перевіряю вхід…";inputProbe=probe;checkingInput=true;starting=true;single=true
        startupTimeout=Task { [weak self] in
            do {try await Task.sleep(for:.seconds(7))} catch {return}
            guard let self,self.microphoneID==token else {return}
            self.stop();self.notice="Буфери не надійшли. Виберіть інший мікрофон і повторіть."
        }
        startAudio=Task { [weak self] in
            defer {probe.stop()}
            guard let self else {return}
            do {
                try await probe.start(settings:settings,includeSystem:false)
                guard self.microphoneID==token else {return}
                self.inputLabel=probe.label ?? ""
                var first=0,count=0,peak=0.0
                while count<3 {
                    let input=try await probe.read().0
                    guard self.microphoneID==token else {return}
                    if !input.isEmpty {
                        if count==0 {
                            first=Int(-time.timeIntervalSinceNow*1000)
                            self.starting=false;self.listening=true
                        }
                        count+=1
                        peak=max(peak,Double(input.lazy.map(abs).max() ?? 0))
                        self.signal.power=VoiceEngine.meter(input)
                    }
                    if count<3 {try await Task.sleep(for:.milliseconds(12))}
                }
                self.stop()
                self.roomStopped=true
                self.notice="Вхід перевірено · \(self.inputLabel) · \(first) мс до першого буфера · \(count) порції · пік \(Int(20*log10(max(peak,0.000001)))) дБFS"
            } catch {
                guard self.microphoneID==token else {return}
                self.stop();self.notice=error.localizedDescription
            }
        }
    }
}

struct RoomMic:View {
    @ObservedObject var app:Assistant
    var body:some View {
        HStack(spacing:10) {
            DeviceRoutes(app:app)
            if app.listening && !app.recognizing {
                TimelineView(.periodic(from:.now,by:0.12)) { _ in
                    ProgressView(value:app.signal.power).frame(width:70).tint(.mint).accessibilityLabel("Рівень сигналу мікрофона")
                        .help("Говоріть у вибраний мікрофон. Якщо індикатор не рухається, перевірте пристрій і гучність входу.")
                }
            } else if !app.microphoneOff {
                Button("Перевірити вхід"){app.measureInput()}.buttonStyle(.plain).foregroundStyle(.mint)
                    .disabled(app.continuous || app.active || app.busy || app.loadingVoice)
                    .accessibilityLabel("Перевірити сигнал мікрофона")
                    .help(app.continuous || app.active || app.busy || app.loadingVoice ?
                        "Завершіть діалог або дочекайтеся відповіді, щоб перевірити вхід." :
                        AVCaptureDevice.authorizationStatus(for:.audio) == .authorized ?
                        "Коротко ввімкнути мікрофон і виміряти рівень сигналу на Mac без розпізнавання." :
                        "Для перевірки на Mac потрібен дозвіл macOS на мікрофон. Звук не надсилається.")
            }
        }.font(.caption).foregroundStyle(.white.opacity(0.87)).padding(.top,8).onAppear{app.refreshRoutes()}
    }
}
