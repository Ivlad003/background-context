import SwiftUI

struct RouteInventory {
    var inputs=[VoiceSourceChoice]()
    var outputs=[VoiceSourceChoice]()
    var defaultInput="Системний вхід"
    var defaultOutput="Системний вихід"
}

extension Assistant {
    func refreshRoutes() {
        guard (!interfaceOnly || CommandLine.arguments.contains("--route-check")),routeQuery==nil else {return}
        let skipMic = microphoneOff
        routeQuery=Task { [weak self] in
            let result=await Task.detached{RouteInventory(inputs:skipMic ? [] : VoiceDevices.microphoneChoices(),outputs:VoiceDevices.speakers(),
                defaultInput:skipMic ? "Вимкнено" : ((try? VoiceDevices.microphone(uid:nil).name) ?? "Вхід недоступний"),
                defaultOutput:(try? VoiceDevices.speaker(nil).name) ?? "Вихід недоступний")}.value
            guard !Task.isCancelled else {return}
            self?.routes=result
            self?.routeQuery=nil
        }
    }

    func configureMic(_ uid:String?) {
        guard !microphoneOff,!starting,!checkingInput,!switchingMic else {return}
        if !listening || recognizing || !voice.hasLiveInput {
            // During processing, playback or pause there is no open input.
            // The next turn will resolve the chosen UID without unmuting.
            prefs.audio.micUID=uid;inputLabel="";routeError=""
            if notice == VoiceIssue.microphoneUnavailable.localizedDescription {notice=""}
            return
        }
        let token=microphoneID
        switchingMic=true;routeError=""
        micChange=Task { [weak self] in
            guard let self,!Task.isCancelled,self.microphoneID==token else {return}
            defer {if self.microphoneID==token {self.switchingMic=false;self.micChange=nil}}
            do {
                let label=try await self.voice.changeMicrophone(to:uid)
                guard !Task.isCancelled,self.microphoneID==token else {return}
                self.inputLabel=label ?? ""
                self.prefs.audio.micUID=uid
            } catch is CancellationError {
                if self.recognizing && self.microphoneID==token && !Task.isCancelled {self.prefs.audio.micUID=uid}
            } catch {
                guard !Task.isCancelled,self.microphoneID==token else {return}
                self.refreshRoutes()
                self.routeError="Не вдалося змінити мікрофон. Перевірте підключення."
            }
        }
    }
    func configureSpeaker(_ uid:String?) {
        do {
            try voice.changeSpeaker(to:uid)
            prefs.audio.speakerUID=uid
            routeError=""
        } catch {refreshRoutes();routeError="Не вдалося змінити динаміки. Перевірте підключення."}
    }
}

struct DeviceRoutes:View {
    @ObservedObject var app:Assistant
    var compact=false
    var inputs:[VoiceSourceChoice] {app.routes.inputs}
    var outputs:[VoiceSourceChoice] {app.routes.outputs}
    var defaultInput:String {app.routes.defaultInput}
    var defaultOutput:String {app.routes.defaultOutput}
    var body:some View {
        Group {
            if compact {
                Section("Звук розмови"){
                    if !app.microphoneOff { micMenu }
                    speakerMenu
                    if !app.routeError.isEmpty { Text(app.routeError) }
                }
            } else {
                if !app.microphoneOff { micMenu }
                speakerMenu
            }
        }
    }
    func choose(_ label:String,selected:Bool,action:@escaping ()->Void)->some View {
        Button(action:action) {Label(label,systemImage:selected ? "checkmark" : "circle")}
            .accessibilityLabel(label).accessibilityValue(selected ? "Вибрано" : "")
            .help(selected ? "Поточний пристрій · " + label : "Вибрати для Background Context · " + label)
    }
    var micMenu:some View {
        let selected=app.prefs.audio.micUID
        let title=selected==nil ? defaultInput : inputs.first{$0.id==selected}?.name ?? "Вхід недоступний"
        return Menu {
            choose("Системний · "+defaultInput,selected:selected==nil){app.configureMic(nil)}
            ForEach(inputs){device in
                choose(device.name,selected:selected==device.id){app.configureMic(device.id)}
            }
            Divider()
            Button("Оновити пристрої"){app.refreshRoutes()}
                .help("Оновити список після підключення або від’єднання аудіопристрою.")
        } label:{
            Label(compact ? "Мікрофон · "+title : app.switchingMic ? "Перемикаю…" : title,systemImage:"mic")
                .lineLimit(1).truncationMode(.middle)
        }.menuStyle(.borderlessButton).disabled(app.starting || app.checkingInput || app.switchingMic)
            .accessibilityLabel("Вибрати мікрофон")
            .accessibilityValue(app.inputLabel.isEmpty ? title : app.inputLabel)
            .help(app.starting || app.checkingInput || app.switchingMic ?
                "Дочекайтеся запуску, перевірки або перемикання мікрофона." :
                "Вибрати мікрофон для Background Context. Зараз — " + (app.inputLabel.isEmpty ? title : app.inputLabel) + ".")
    }
    var speakerMenu:some View {
        let selected=app.prefs.audio.speakerUID
        let title=selected==nil ? defaultOutput : outputs.first{$0.id==selected}?.name ?? "Вихід недоступний"
        return Menu {
            choose("Системний · "+defaultOutput,selected:selected==nil){app.configureSpeaker(nil)}
            ForEach(outputs){device in
                choose(device.name,selected:selected==device.id){app.configureSpeaker(device.id)}
            }
            Divider()
            Button("Оновити пристрої"){app.refreshRoutes()}
                .help("Оновити список після підключення або від’єднання аудіопристрою.")
        } label:{
            Label(compact ? "Динаміки · "+title : title,systemImage:"speaker.wave.2")
                .lineLimit(1).truncationMode(.middle)
        }.menuStyle(.borderlessButton)
            .accessibilityLabel("Вибрати динаміки для голосових відповідей")
            .accessibilityValue(title)
            .help("Вибрати динаміки чи навушники для голосових відповідей. Зараз — " + title + ".")
    }
}
