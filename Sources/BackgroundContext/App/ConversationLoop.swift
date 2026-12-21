import SwiftUI

extension Assistant {
    func beginConversation(){
        guard !microphoneOff,voiceRoom,!continuous,!active,!busy,!locked,!loadingVoice else {return}
        loopID=UUID();continuous=true;paused=false;roomStopped=false
        roomLine=nil;roomExport=nil;notice=""
        start(directly:true)
        if !active {paused=true}
    }
    func pauseConversation() {
        guard continuous,!paused else {return}
        paused=true;loopID=UUID()
        nextTurn?.cancel();nextTurn=nil
        if active {
            if let data=voice.pendingAudio() ?? pendingPhrase {
                retryPhrase=recognizing
                pendingPhrase=data
            }
            stop()
        }
        if busy {cancelReply()}
        stopVoiceOutput()
        signal.power=0
        notice=""
    }
    func resumeConversation(usePhrase:Bool=true) {
        guard !microphoneOff,voiceRoom,continuous,paused,!locked,!active,!busy,!loadingVoice else {return}
        loopID=UUID();paused=false;notice="";roomStopped=false
        if let data=pendingPhrase,usePhrase {
            // No recognition request is started until the owner's explicit resume.
            let token=UUID(),settings=prefs.audio,mode=prefs.mode,language=prefs.language
            microphoneID=token;recognizing=true;listening=true;single=true;direct=true
            retryPhrase=true
            limitDirect()
            startAudio=Task { [weak self] in
                guard let self,!Task.isCancelled,self.microphoneID==token else {return}
                do {
                    let value=try await self.voice.resumeClip(data,mode:mode,settings:settings,language:language)
                    guard !Task.isCancelled,self.microphoneID==token,!self.paused else {return}
                    self.pendingPhrase=nil;self.retryPhrase=false
                    self.receive(VoiceSegment(text:value,source:.microphone,time:Date()))
                } catch {
                    guard !Task.isCancelled,self.microphoneID==token else {return}
                    self.stop();self.paused=true;self.notice=error.localizedDescription
                }
            }
        } else {
            pendingPhrase=nil;retryPhrase=false
            start(directly:true)
            if !active {paused=true}
        }
    }
    func endConversation(){
        continuous=false;paused=false;loopID=UUID();pendingPhrase=nil;retryPhrase=false
        nextTurn?.cancel();nextTurn=nil
        if active {stop()}
        if busy {cancelReply()}
        stopVoiceOutput();roomStopped=true;roomExport=nil
    }
    func continueAfterReply() {
        guard !microphoneOff,voiceRoom,continuous,!paused,!active,!busy,!loadingVoice else {return}
        guard notice.isEmpty else {paused=true;return}
        if isLocal && roomExport != nil {return}
        let token=loopID
        nextTurn?.cancel()
        nextTurn=Task { [weak self] in
            do {try await Task.sleep(for:.milliseconds(470))} catch {return}
            guard let self,!self.microphoneOff,self.voiceRoom,self.loopID==token,self.continuous,!self.paused,!self.active,
                  !self.busy,!self.loadingVoice,!self.locked,!Task.isCancelled else {return}
            self.roomExport=nil
            self.start(directly:true)
            if !self.active {self.paused=true}
        }
    }
}

struct ConversationButtons:View {
    @ObservedObject var app:Assistant
    var body:some View {
        VStack(spacing:6) {
            if app.paused,app.pendingPhrase != nil {
                Text(app.retryPhrase ? "Розпізнавання перервано. Повторити збережену фразу?" : "Фраза в пам’яті. Опрацюю після відновлення.")
                    .font(.caption).multilineTextAlignment(.center)
                Button("Відкинути фразу й слухати"){app.resumeConversation(usePhrase:false)}.buttonStyle(.plain).font(.caption)
            }
            HStack(spacing:10) {
                if app.continuous {
                    action(app.paused ? (app.retryPhrase ? "Повторити й продовжити" : "Unmute · Відновити") : "Mute · Пауза",app.paused ? "mic.fill" : "mic.slash.fill",false) {
                        if app.paused {app.resumeConversation()} else {app.pauseConversation()}
                    }
                    action("Стоп","stop.fill",true){app.endConversation()}
                } else if app.roomPhase.moving {
                    action("Зупинити","stop.fill",true){app.toggleTurn()}
                } else {
                    action("Почати діалог","waveform",false){app.beginConversation()}
                    action("Разове питання","mic.fill",true){app.toggleTurn()}.accessibilityIdentifier("room-turn")
                }
            }
        }
    }
    func action(_ label:String,_ icon:String,_ secondary:Bool,_ press:@escaping ()->Void)->some View {
        Button(action:press){
            Label(label,systemImage:icon).font(.system(size:13,weight:.semibold))
                .padding(.horizontal,16).frame(height:41)
                .background(secondary ? Color.white.opacity(0.13) : Color(red:0.50,green:0.96,blue:0.85),in:Capsule())
                .foregroundStyle(secondary ? Color.white : Color(red:0.02,green:0.15,blue:0.17))
                .contentShape(Capsule())
        }.buttonStyle(PanelPress()).accessibilityLabel(label)
            .help(secondary ? (app.continuous ? "Закрити вхід, зупинити діалог і видалити відкладену фразу" : app.roomPhase.moving ? "Зупинити поточне голосове запитання" : "Прослухати одне запитання й закрити вхід") :
                  (app.continuous ? (app.paused ? "Відновити діалог і опрацювати відкладену фразу, якщо вона є" : "Звільнити мікрофон і призупинити діалог") : "Після відповіді знову слухати наступне запитання"))
    }
}
