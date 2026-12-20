import AppKit
import SwiftUI

extension InterfaceCheck {
    /// Only the app's own isolated UI. No system event injection, sound or screen capture.
    func checkAppAudio(panel:FloatingPanel, host:NSHostingView<PanelView>, model:Assistant,
                       capture:(String) async throws -> Void) async throws {
        guard model.interfaceOnly, let delegate = NSApp.delegate as? ApplicationDelegate,
              model.project == nil, model.isLocal else { throw UIError("Requires an empty isolated profile") }
        model.checkFrames = [:]
        defer { model.checkFrames = nil; model.stop() }
        model.input = "Що обговорюють на зустрічі?"
        let draft = model.input
        func pause() async throws {try await Task.sleep(for:.milliseconds(380))}
        func press(_ key:String) throws { try clickButton(key,panel:panel,host:host,model:model) }
        try await pause()
        let otherWindows = Set(NSApp.windows.map(\.windowNumber))
        try press("audio-sources")
        try await pause()
        guard let popover = NSApp.windows.first(where: {
            $0.isVisible && !otherWindows.contains($0.windowNumber) && $0.frame.width >= 320 && $0.frame.height > 130
        }), let view = popover.contentView else {throw UIError("Audio source popover missing")}
        func pressSource(_ key:String) throws {
            guard let content = model.checkFrames?["audio-source-base"],
                  let rect = model.checkFrames?[key] else {throw UIError("Missing popover frames")}
            // Some AppKit versions host only the SwiftUI content. Others include
            // the system popover margins in the hosting view itself.
            let dx=(view.bounds.width-content.width)/2-content.minX
            let dy=(view.bounds.height-content.height)/2-content.minY
            model.checkFrames?[key] = rect.offsetBy(dx:dx,dy:dy)
            try clickButton(key,panel:popover,host:view,model:model)
        }
        try pressSource(ListeningMode.applications.rawValue)
        try await pause()
        guard model.microphoneOff && model.missingApplication && !model.active else {throw UIError("Implicit source selected")}
        model.configureOutput("test.browser",include:true)
        try await pause()
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else {throw UIError("No popover image")}
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:directory.appending(path:"app-sources.png"))
        try pressSource("source-done")
        try await pause()
        guard !popover.isVisible else {throw UIError("Popover did not close")}
        try await capture("app-ready")
        model.listening=true
        model.applicationTalking=true
        model.applicationMeter.power=0.65
        model.receive(VoiceSegment(text:"Доставку перенесли на четвер. Потрібно оновити розклад.",source:.application,time:Date()))
        try await capture("app-only")
        guard model.messages.isEmpty,model.lines.count == 1, model.lines.first?.source == .application,
              !model.voice.hasLiveInput, model.transcript.count == 1 else { throw UIError("Application transcript") }
        var previous = model.focus
        try press("ask-chat")
        try await pause()
        guard model.focus != previous, !model.direct, model.listening, model.microphoneOff, panel.firstResponder is NSTextView else {
            throw UIError("Text question focus")
        }
        previous = model.focus
        delegate.invokeShortcut()
        try await pause()
        guard model.focus != previous, model.input == draft, !model.direct, model.microphoneOff, model.listening,
              !model.voice.hasLiveInput, model.project == nil else {throw UIError("Unexpected voice shortcut")}
        try press("listen-or-stop")
        try await pause()
        guard !model.active, model.lines.isEmpty, model.transcript.isEmpty,model.input == draft,
              model.microphoneOff, !model.voice.hasLiveInput else { throw UIError("Stop/reset") }
        print("Application audio PASS: popover, explicit app, no project, peer transcript, chat focus, shortcut, retained draft, stop")
        // Network and credentials stay disabled in this process. The integration tests
        // separately verify decoding and persistence through a mock MCP URLProtocol.
        let directory = model.archive.directory.appending(path:"Example")
        model.pin(directory)
        model.prefs.mode = .online
        guard let project = model.project else {throw UIError("Missing synthetic project")}
        var server=MCPServer()
        server.name="BC Server"
        server.url="https://inbox.example.test/mcp"
        server.markValidated()
        server.enabled=true
        server.allowRead=true
        model.editProject { $0.servers=[server] }
        model.bindWebhooks(server,project:"personal",profile:project.id)
        guard model.project?.activeWebhook?.project == "personal" else {throw UIError("Zapier binding")}
        let example=WebhookMaterial(label:"Zapier · zap-102 · Умови",text:"Перенесення доставки погоджено на четвер.")
        var card=WorkCard(goal:"Оновити розклад доставки на четвер")
        card.worker = .unassigned
        card.intakeRef="webhook/https://inbox.example.test/mcp/personal/zap-101"
        card.context="Джерело · Zapier · zap-101"
        model.editProject { p in
            p.tasks=[card]
            p.webhookInboxes?[0].webhookAfter=2
            p.webhookInboxes?[0].received=["zap-101","zap-102"]
            p.webhookInboxes?[0].materials=[example]
        }
        model.notice=""
        model.page = .work
        try await capture("zapier-task")
        guard model.checkFrames?["pull-zapier"] != nil,model.executing == nil else {throw UIError("Zapier import control")}
        model.page = .chat
        try await capture("zapier-context")
        try press("remove-attachment-"+example.id.uuidString)
        try await pause()
        guard model.allContext.isEmpty, model.project?.activeWebhook?.webhookAfter == 2,
              model.project?.activeWebhook?.received.contains("zap-102") == true,
              model.project?.tasks.first?.state == .draft,model.executing == nil,
              !model.networkAction else {throw UIError("Zapier material removal")}
        print("Zapier UI PASS: bound project, import control, draft, remove attachment, retained receipt")
    }
}
