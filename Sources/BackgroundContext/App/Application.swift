import AppKit
import SwiftUI
import Carbon.HIToolbox
import AVFoundation

#if !BC_TOOL_CHECK
@main
struct BackgroundContextApp {
    @MainActor static func main() {
        if Array(CommandLine.arguments.dropFirst()) == ["--voice-permissions"] {
            let state=AVCaptureDevice.authorizationStatus(for:.audio)
            print("Microphone",state == .authorized ? "authorized" : state == .notDetermined ? "notDetermined" : "denied or restricted")
            return
        }
        if Array(CommandLine.arguments.dropFirst()) == ["--check-audio-buffers"] {
            // Explicit terminal diagnostic. No sample reads, speech processing, uploads or profile writes.
            guard isatty(STDIN_FILENO)==1,Bundle.main.bundleIdentifier=="app.background-context.mac" else {exit(2)}
            _ = NSApplication.shared
            DispatchQueue.global(qos:.userInitiated).async {
                let capture=VoiceCapture(presenceOnly:true)
                do {
                    let prefs=try Archive().read()
                    let needsMic=prefs.audio.microphoneOff != true
                    if needsMic && AVCaptureDevice.authorizationStatus(for:.audio) != .authorized { exit(2) }
                    try capture.start(settings:prefs.audio,includeSystem:prefs.includeSystem)
                    var mic=false,system=false
                    for _ in 0..<40 {
                        Thread.sleep(forTimeInterval:0.1)
                        let buffers=try capture.read()
                        mic = mic || !buffers.0.isEmpty
                        system = system || !buffers.1.isEmpty
                        if (!needsMic || mic) && (!prefs.includeSystem || system) {break}
                    }
                    capture.stop()
                    print("Input buffers",mic,"app audio requested",prefs.includeSystem,"app buffers",system)
                    exit((!needsMic || mic) && (!prefs.includeSystem || system) ? 0:3)
                } catch {
                    capture.stop()
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+15) {exit(4)}
            RunLoop.main.run()
            return
        }
        if Array(CommandLine.arguments.dropFirst()) == ["--mcp-stdio"] {
            do { try LocalMCPTransport.stdio() }
            catch {
                FileHandle.standardError.write(Data("Open Background Context and enable local MCP in Settings.\n".utf8))
                exit(1)
            }
            return
        }
        #if canImport(Sparkle)
        if Array(CommandLine.arguments.dropFirst()) == ["--sparkle-probe"] {
            let service=UpdateService()
            let application=NSApplication.shared
            application.setActivationPolicy(.accessory)
            DispatchQueue.main.async {service.start(probe:true)}
            withExtendedLifetime(service) {application.run()}
            return
        }
        #endif
        let launch = LaunchPolicy.resolve(id:Bundle.main.bundleIdentifier,
            executable:Bundle.main.executableURL?.lastPathComponent ?? "",arguments:CommandLine.arguments)
        guard launch != .refuse else { return }
        let application = NSApplication.shared
        if launch == .normal {
            // Do not load or write the shared archive while an older bundle is open.
            let previous = NSRunningApplication.runningApplications(withBundleIdentifier:"app.background-context.mac")
                .filter { !$0.isTerminated }.map(\.processIdentifier)
            let blocked = launch.blocksSecondProfile(runningPIDs:previous,currentPID:getpid())
            if Array(CommandLine.arguments.dropFirst()) == ["--check-launch"] {
                print(blocked ? "Existing session protected" : "No other instance")
                return
            }
            if blocked {
                FileHandle.standardError.write(Data("Background Context уже відкрито. Збережіть роботу, вийдіть з попередньої версії й відкрийте цю копію ще раз.\n".utf8))
                return
            }
        }
        let delegate = ApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

#endif

final class FloatingPanel: NSPanel {
    var requestedFocus = false
    private(set) var layout = PanelLayout.full
    override var canBecomeKey: Bool { requestedFocus && (layout == .full || (layout == .text && !ignoresMouseEvents)) }
    func apply(_ next: PanelLayout, passThrough: Bool = false) {
        let ignore = next == .text && passThrough
        guard layout != next || ignoresMouseEvents != ignore else { return }
        // Ordering a key nonactivating panel out hands keyboard focus back to
        // the host app. Never make a window key for a new caption or hint.
        let restore = isKeyWindow && next != .full
        if restore { orderOut(nil) }
        requestedFocus = false
        layout = next
        ignoresMouseEvents = ignore
        isMovableByWindowBackground = !ignore
        hasShadow = next != .text && next != .pet
        if restore { orderFrontRegardless() }
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !ignoresMouseEvents,
           layout == .full || (layout == .text && contentView?.hitTest(event.locationInWindow) is CaptionTextView) {
            requestedFocus = true
            makeKey()
        }
        super.sendEvent(event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let editor = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "a": editor.selectAll(nil)
            case "x": editor.cut(nil)
            case "c": editor.copy(nil)
            case "v": editor.paste(nil)
            case "z": editor.undoManager?.undo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func resignKey() {
        super.resignKey()
        requestedFocus = false
    }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { resignKey() }
}

private func hotkeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID()
    let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                EventParamType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &key)
    guard err == noErr, key.signature == 0x42434744 else { return OSStatus(eventNotHandledErr) }
    let tern = key.id == 2
    DispatchQueue.main.async {
        guard let app = NSApp.delegate as? ApplicationDelegate else {return}
        if tern {app.ternShortcut()} else {app.invokeShortcut()}
    }
    return noErr
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private(set) var statusMenu = NSMenu()
    private var stopItem: NSMenuItem?
    private var finishItem:NSMenuItem?
    private var stopWindowItem: NSMenuItem?
    private var clickThroughItem:NSMenuItem?
    private var layoutItems = [PanelLayout:NSMenuItem]()
    private var panel: FloatingPanel!
    private var hotKey: EventHotKeyRef?
    private var ternHotKey: EventHotKeyRef?
    private var ternWindow: TernWindow?
    private var ternItem: NSMenuItem?
    private var handler: EventHandlerRef?
    private var assistant: Assistant!
    private var hosting: NSHostingView<PanelView>!
    private var inspector: InterfaceCheck?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let checking = ProcessInfo.processInfo.arguments.contains("--interface-check")
        if checking {
            let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/checks")
            inspector = InterfaceCheck(directory: dir)
            let sample = FileManager.default.temporaryDirectory.appending(path:"bc-panel-" + UUID().uuidString)
            assistant = InterfaceCheck.syntheticModel(directory:sample)
        } else {
            assistant = Assistant()
            if Array(CommandLine.arguments.dropFirst()) == ["--restore-chat"] {assistant.restoreVisibleChat()}
        }
        let model = assistant!
        if model.prefs.audio.whisperModel.isEmpty, let bundled = LocalModels.shipped {
            model.prefs.audio.whisperModel = bundled.path
        }
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: PanelView.fullSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.title = "Background Context"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isRestorable = false
        hosting = NSHostingView(rootView: PanelView(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
        model.ownerPanel = panel
        model.openChat = { [weak self] in self?.showChat() }
        model.updateMenu = { [weak self] in self?.syncMenu() }
        model.resize = { [weak self] in self?.position() }
        model.revealHint = { [weak self] in
            guard let self else { return }
            if !self.assistant.pickingFiles { self.panel.orderFrontRegardless() }
        }
        attachMenu(visible: !checking)
        position(initial: true)
        panel.orderFrontRegardless()
        if let inspector {
            model.shortcutAvailable = false
            Task { await inspector.run(panel: panel, host: hosting, model: model) }
            return
        }
        model.updates.start(model)
        registerShortcut()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(switchedApp(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        model.activated(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        model.resumePolling()
        if CommandLine.arguments.contains("--tern") {showTern()}
        else if !model.isLocal,let saved=TernReview.Ticket.load(from:model.archive.directory.appending(path:"TernReview-Last.json")),
                !saved.delivered,saved.project==model.project?.url.standardizedFileURL.path {
            ternWindow=TernWindow(model,shortcut:ternHotKey != nil)
            ternWindow?.resumeReview()
        }
    }
    private func position(initial: Bool = false) {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let size = assistant.panelSize
        let wasPet = panel.layout == .pet
        panel.apply(assistant.layout,passThrough:assistant.captionPassThrough)
        syncMenu()
        let samePet = wasPet && panel.layout == .pet
        let right = initial ? visible.maxX - 10 : samePet ? panel.frame.midX+size.width/2 : panel.frame.maxX
        let top = initial ? visible.maxY - 12 : samePet ? panel.frame.minY+size.height : panel.frame.maxY
        let origin = NSPoint(x: max(visible.minX, min(visible.maxX, right) - size.width),
                             y: max(visible.minY, min(visible.maxY, top) - size.height))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
    @objc private func switchedApp(_ note: Notification) {
        assistant.activated((note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier)
    }
    func applicationWillTerminate(_ notification: Notification) {
        ternWindow?.close()
        if let ternHotKey {UnregisterEventHotKey(ternHotKey)}
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        assistant.briefTask?.cancel()
        assistant.clearSession()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showChat()
        return true
    }
    private func registerShortcut() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), hotkeyPressed, 1, &spec, nil, &handler)
        let key = EventHotKeyID(signature: 0x42434744, id: 1)
        let registered = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), key,
                                              GetApplicationEventTarget(), 0, &hotKey)
        if installed == noErr, RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey),
            EventHotKeyID(signature:0x42434744,id:2), GetApplicationEventTarget(), 0, &ternHotKey) == noErr {
            ternItem?.title = "Голосове керування Tern     ⌃⌥T"
        } else {ternHotKey=nil}
        assistant.shortcutAvailable = installed == noErr && registered == noErr
        if !assistant.shortcutAvailable { assistant.notice = "⌃⌥Пробіл зайнято. Відкрийте чат із меню вгорі." }
    }
    private func attachMenu(visible: Bool) {
        if visible { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        statusMenu.autoenablesItems = false
        @discardableResult func entry(_ title: String, _ action: Selector) -> NSMenuItem {
            let result = NSMenuItem(title:title,action:action,keyEquivalent:"")
            result.target = self
            statusMenu.addItem(result)
            return result
        }
        entry("Відкрити чат     ⌃⌥Пробіл", #selector(showChat)).toolTip = "Розгорнути чат і перейти до поля запиту. Голосовий діалог завершиться."
        ternItem = entry("Голосове керування Tern", #selector(showTern))
        ternItem?.toolTip = "Відкрити Tern без запису. Гаряча клавіша вмикає мікрофон для однієї команди."
        stopWindowItem = entry("Зупинити захоплення вікна", #selector(endWindow))
        stopWindowItem?.toolTip = AudioControlHelp.stopWindow
        finishItem = entry("Завершити й підсумувати", #selector(finishAudio))
        stopItem = entry("Зупинити слухання", #selector(stopAudio))
        statusMenu.addItem(.separator())
        for layout in PanelLayout.allCases {
            let row = entry(layout.rawValue,#selector(selectLayout(_:)))
            row.image = NSImage(systemSymbolName:layout.symbol,accessibilityDescription:nil)
            row.toolTip = layout.helpText
            layoutItems[layout] = row
        }
        statusMenu.addItem(.separator())
        clickThroughItem = entry("Пропускати кліки крізь текст", #selector(toggleCaptionClicks))
        entry("Налаштування…", #selector(settings)).toolTip = "Відкрити налаштування Background Context на сторінці голосу."
        entry("Перевірити оновлення…", #selector(checkForUpdates)).toolTip = "Перевірити, чи доступна новіша версія Background Context."
        entry("Вийти", #selector(quit)).toolTip = "Закрити Background Context і припинити слухання. Тимчасові репліки буде очищено."
        item?.menu = statusMenu
        syncMenu()
    }
    private func syncMenu() {
        for (layout,row) in layoutItems { row.state = assistant.layout == layout ? .on : .off }
        clickThroughItem?.isHidden = assistant.layout != .text
        clickThroughItem?.state = assistant.captionPassThrough ? .on : .off
        clickThroughItem?.toolTip = assistant.captionPassThrough ?
            "Повернути виділення тексту й кнопки джерел у режимі «Лише текст»." :
            "Передавати кліки вікну під текстом. Щоб повернути взаємодію, вимкніть цей пункт у меню."
        stopWindowItem?.isEnabled = assistant.windowSession != nil
        finishItem?.title = assistant.meetingReview == nil ? "Завершити й підсумувати" : "Огляд зустрічі"
        finishItem?.isEnabled = assistant.canFinishMeeting || assistant.meetingReview != nil
        finishItem?.toolTip = assistant.meetingReview != nil ? "Повернутися до незбереженого огляду зустрічі." :
            assistant.canFinishMeeting ? AudioControlHelp.finish : "Для огляду потрібна хоча б одна розпізнана репліка під час слухання."
        stopItem?.isEnabled = assistant.active || assistant.continuous
        stopItem?.toolTip = assistant.continuous ? "Завершити голосовий діалог і зупинити озвучення." : AudioControlHelp.stop
        let receiving=assistant.listening && !assistant.recognizing
        let title = "Background Context · " + (receiving ? assistant.listeningLabel : "Мікрофон вимкнено")
        item?.button?.image = NSImage(systemSymbolName: receiving ? "waveform.circle.fill" : "waveform.circle",
                                     accessibilityDescription:title)
        item?.button?.toolTip = title + (assistant.windowSession == nil ? "" : " · Захоплення вікна")
    }
    @objc private func toggleCaptionClicks() {
        guard assistant.layout == .text else { return }
        assistant.captionPassThrough.toggle()
    }
    @objc private func selectLayout(_ sender:NSMenuItem) {
        guard let layout = layoutItems.first(where: { $0.value === sender })?.key else { return }
        assistant.chooseLayout(layout)
    }
    @objc private func showTern() {presentTern(record:false)}
    func ternShortcut() {presentTern(record:true)}
    private func presentTern(record:Bool) {
        if ternWindow==nil {ternWindow=TernWindow(assistant,shortcut:ternHotKey != nil)}
        ternWindow?.present(record:record)
    }
    func invokeShortcut() {
        guard !assistant.pickingFiles, assistant.pendingProject == nil else { return }
        showChat()
        if !assistant.microphoneOff && !assistant.switchingMic && assistant.listening && !assistant.direct && !assistant.busy && !assistant.locked {
            assistant.address()
        }
    }
    @objc func showChat() {
        guard !assistant.pickingFiles, assistant.pendingProject == nil else { return }
        assistant.exitRoom()
        assistant.collapsed = false
        assistant.configuration = nil
        assistant.page = .chat
        panel.requestedFocus = true
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { self.assistant.focus = UUID() }
    }
    @objc private func settings() {
        guard !assistant.pickingFiles, assistant.pendingProject == nil else { return }
        assistant.collapsed = false
        assistant.configuration = .audio
        panel.requestedFocus = true
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func finishAudio() {
        if assistant.canFinishMeeting {assistant.finishMeeting()} else {assistant.openMeetingReview()}
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard inspector == nil, assistant.meetingReview != nil else {return .terminateNow}
        let dialog=NSAlert()
        dialog.messageText="Є незбережений огляд зустрічі"
        dialog.informativeText="Після виходу його буде видалено."
        dialog.addButton(withTitle:"Повернутися")
        dialog.addButton(withTitle:"Вийти й видалити")
        if dialog.runModal() == .alertSecondButtonReturn {return .terminateNow}
        assistant.openMeetingReview()
        return .terminateCancel
    }
    @objc private func endWindow() { assistant.stopWindow() }
    @objc private func stopAudio() {
        if assistant.voiceRoom && (assistant.active || assistant.continuous) { assistant.toggleTurn() } else { assistant.stop() }
    }
    @objc private func checkForUpdates() {
        if let reason=assistant.updates.blockReason {
            let alert=NSAlert()
            alert.messageText="Background Context · "+UpdateService.version
            alert.informativeText=reason
            alert.runModal()
        } else {assistant.updates.check()}
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
