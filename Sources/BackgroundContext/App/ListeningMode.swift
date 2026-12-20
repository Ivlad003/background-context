import SwiftUI

enum ListeningMode: String, CaseIterable {
    case microphone = "Лише мікрофон"
    case mixed = "Мікрофон і програми"
    case applications = "Лише звук програм"
}

extension Assistant {
    // A missing key belongs to the old microphone / mixed profiles.
    var microphoneOff: Bool { prefs.audio.microphoneOff == true }
    var listeningMode: ListeningMode {
        if microphoneOff { return .applications }
        return prefs.includeSystem || waitingForApplication ? .mixed : .microphone
    }
    var missingApplication: Bool { listeningMode != .microphone && !prefs.includeSystem }
    var applicationPrompt: String { "Відкрийте «Джерела» біля «Слухати» й виберіть програму або «Усі програми»." }
    var microphonePrompt: String { "Мікрофон вимкнено. Увімкніть його в «Джерела» біля «Слухати» або запитайте текстом." }
    var listeningLabel: String {
        if missingApplication { return "Виберіть програму" }
        if single || !prefs.includeSystem { return "Лише мікрофон" }
        return microphoneOff ? "\(appLabel) · без мікрофона" : "Мікрофон + \(appLabel)"
    }
    func selectListeningMode(_ mode:ListeningMode) {
        guard !active,!switchingMic,!continuous,!checkingInput else { return }
        var next = prefs
        next.audio.microphoneOff = mode == .applications
        if mode == .microphone {
            next.includeSystem = false
            next.audio.outputApp = nil
        }
        waitingForApplication = mode == .mixed && !next.includeSystem
        prefs = next
        if microphoneOff { clearMicInventory() }
        routeError = ""
        if notice == microphonePrompt || notice == applicationPrompt { notice = "" }
        updateMenu?()
    }
    func clearMicInventory() {
        routeQuery?.cancel()
        routeQuery=nil
        routes.inputs=[]
        routes.defaultInput="Вимкнено"
        inputLabel=""
        signal.power=0
        microphoneTalking=false
    }
    func askInChat() {
        if let openChat { openChat() }
        else { configuration=nil; page = .chat; focus=UUID() }
    }
    var canToggleMic:Bool {
        !switchingMic && !starting && !continuous && !voiceRoom &&
            (!listening || (prefs.includeSystem && !single))
    }
    func toggleMeetingMic(_ enable:Bool) {
        guard canToggleMic, enable == microphoneOff else { return }
        guard listening else {
            selectListeningMode(!enable ? .applications : (prefs.includeSystem ? .mixed : .microphone))
            return
        }
        let token = microphoneID
        let uid = prefs.audio.micUID
        switchingMic=true
        routeError=""
        if !enable {
            // Reject any late microphone result immediately, including a pending direct question.
            prefs.audio.microphoneOff = true
            oneShotTimeout?.cancel()
            if direct { direct=false; voice.setDirect(false) }
            clearMicInventory()
            updateMenu?()
        }
        micChange=Task { [weak self] in
            guard let self, self.microphoneID == token, !Task.isCancelled else { return }
            defer { if self.microphoneID == token { self.switchingMic=false; self.micChange=nil; self.updateMenu?() } }
            do {
                let label=try await self.voice.setMicrophoneEnabled(enable, uid:uid)
                guard self.microphoneID == token, !Task.isCancelled else { return }
                self.inputLabel=label ?? ""
                if enable { self.prefs.audio.microphoneOff=false; self.refreshRoutes() }
                if self.notice == self.microphonePrompt { self.notice="" }
            } catch {
                guard self.microphoneID == token, !Task.isCancelled else { return }
                if !enable {
                    self.stop()
                    self.notice="Не вдалося від’єднати мікрофон. Слухання зупинено."
                } else {
                    self.routeError=error.localizedDescription
                    self.notice="Звук програм триває. " + error.localizedDescription
                }
            }
        }
    }
}

struct MeetingMicToggle: View {
    @ObservedObject var model:Assistant
    var body:some View {
        Toggle(isOn:Binding(get:{ !model.microphoneOff },set:model.toggleMeetingMic)) {
            Label("Мікрофон",systemImage:model.microphoneOff ? "mic.slash" : "mic")
                .lineLimit(1).fixedSize()
        }
        .toggleStyle(.switch).controlSize(.small).tint(.lagoon)
        .disabled(!model.canToggleMic)
        .help("Лише для Background Context. Не змінює мікрофон у програмі дзвінка.")
        .accessibilityIdentifier("meeting-microphone")
        .overlayCheck(model,"meeting-mic")
    }
}
