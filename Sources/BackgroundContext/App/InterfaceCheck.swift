import Translation
import AppKit
import ScreenCaptureKit
import SwiftUI

/// An opt-in integration check. Only synthetic data is used, with its own archive.
@MainActor
struct InterfaceCheck {
    let directory: URL
    func run(panel: FloatingPanel, host: NSHostingView<PanelView>, model: Assistant) async {
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let initial = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            func capture(_ name: String) async throws {
                try await Task.sleep(for:.milliseconds(name.hasPrefix("turn-") ? 24 : 350))
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { throw UIError("Cannot render panel") }
                host.cacheDisplay(in:host.bounds,to:rep)
                guard let bytes = rep.representation(using:.png,properties:[:]) else { throw UIError("No PNG") }
                try bytes.write(to:directory.appending(path:name+".png"))
                if name == "overlay-text" || name == "overlay-code" {
                    let alpha = rep.colorAt(x:rep.pixelsWide/2,y:6)?.alphaComponent ?? 0
                    guard rep.hasAlpha, rep.colorAt(x:rep.pixelsWide-1,y:0)?.alphaComponent == 0,
                          (0.75...0.81).contains(alpha) || (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency && alpha > 0.99) else {
                        throw UIError("Unexpected caption opacity \\(alpha)")
                    }
                    // Contrast checks use solid synthetic backgrounds only.
                    for (color,suffix) in [(NSColor.white,"light"), (NSColor.black,"dark")] {
                        guard let test = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:rep.pixelsWide,pixelsHigh:rep.pixelsHigh,
                            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
                              let graphics = NSGraphicsContext(bitmapImageRep:test) else { throw UIError("No contrast surface") }
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = graphics
                        color.setFill()
                        let surface = NSRect(origin:.zero,size:test.size)
                        surface.fill()
                        rep.draw(in:surface,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
                        NSGraphicsContext.restoreGraphicsState()
                        try test.representation(using:.png,properties:[:])?.write(to:directory.appending(path:name+"-"+suffix+".png"))
                    }
                }
            }
            print("launch active=\(model.active), assistant=\(model.access), key=\(panel.isKeyWindow), level=\(panel.level.rawValue)")
            guard !model.active, model.access == .assistant, !panel.isKeyWindow, panel.level.rawValue >= NSWindow.Level.floating.rawValue else {
                throw UIError("Unexpected initial state")
            }
            guard model.project == nil, model.allContext.isEmpty, model.listenEnabled, model.askEnabled,
                  !model.active else { throw UIError("Project-free voice commands unavailable") }
            print("Voice controls PASS: clean session, both enabled, microphone off")
            try await capture("home")
            let base = model.archive.directory.appending(path:"Example")
            try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
            try "func calculateArrivalTime() { }".write(to:base.appending(path:"Train.swift"),atomically:true,encoding:.utf8)
            defer { try? FileManager.default.removeItem(at:model.archive.directory) }
            model.setMode(.local)
            if CommandLine.arguments.contains("--answer-check") {
                try await checkAnswers(panel:panel,host:host,model:model,base:base,capture:capture)
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments.contains("--app-audio-check") {
                try await checkAppAudio(panel:panel,host:host,model:model,capture:capture)
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments.contains("--route-check") {
                guard model.interfaceOnly else {throw UIError("Requires isolated UI")}
                model.refreshRoutes()
                await model.routeQuery?.value
                model.enterRoom()
                model.continuous=true;model.listening=true;model.single=true;model.direct=true
                model.chooseLayout(.pet)
                try await capture("devices-pet")
                for _ in 0..<450 {
                    if model.prefs.audio.micUID != nil && model.prefs.audio.speakerUID != nil {break}
                    try await Task.sleep(for:.milliseconds(200))
                }
                guard model.prefs.audio.micUID != nil,model.prefs.audio.speakerUID != nil,model.continuous,model.listening,model.layout == .pet,!model.voice.hasLiveInput else {throw UIError("Route selection missing")}
                model.chooseLayout(.full)
                try await capture("devices-room")
                print("Route menu PASS: both selected in pet, synthetic listening, no capture")
                model.endConversation()
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments.contains("--pet-demo") || CommandLine.arguments.contains("--pet-check") {
                try await checkPet(panel:panel,host:host,model:model,film:CommandLine.arguments.contains("--pet-demo"))
                NSApp.terminate(nil)
                return
            }
#if SWIFT_PACKAGE
            if CommandLine.arguments.contains("--work-check") {
                try await checkWork(model:model,base:base)
                NSApp.terminate(nil)
                return
            }
#endif
            if CommandLine.arguments.contains("--voice-demo") {
                guard model.interfaceOnly else {throw UIError("Synthetic only")}
                model.setMode(.online)
                model.enterRoom()
                guard !model.active,model.roomPhase == .waiting else {throw UIError("Unexpected recording")}
                for frame in 0..<202 {
                    let t=Double(frame)/18
                    model.signal.previewTime=t
                    switch frame {
                    case 18: model.continuous=true;model.listening=true; model.single=true; model.direct=true
                    case 58:
                        model.stop(continuingTurn:true)
                        model.add(Exchange(text:"Коли вирушає наступний потяг?",mine:true))
                        model.roomLine=model.messages.last?.id
                        model.busy=true
                    case 98:
                        model.busy=false
                        model.add(Exchange(text:"Наступний потяг вирушає о 17:25 з другої платформи. [1]"))
                        model.roomLine=model.messages.last?.id
                        model.loadingVoice=true; model.roomSpeaking=true
                    case 140: model.roomSpeaking=false; model.loadingVoice=false;model.listening=true;model.direct=true
                    case 157: model.pauseConversation()
                    case 178: model.exitRoom();model.add(Exchange(text:"Платформа 2 · сектор Б",hits:[SourceHit(title:"Розклад руху",detail:"Відправлення о 17:25",location:"demo",score:1)]))
                    case 191: model.page = .notes
                    default:break
                    }
                    model.signal.power=0.5+0.21*sin(t*6)+0.27*sin(t*16)
                    model.objectWillChange.send()
                    try await capture(String(format:"turn-%03d",frame))
                }
                model.exitRoom();model.page = .chat
                model.busy=true
                try await capture("thinking")
                model.cancelReply()
                print("Synthetic voice rendering PASS")
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments.contains("--captions-only") {
                model.pin(base)
                try await checkOverlays(panel:panel,host:host,model:model,base:base,capture:capture)
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments.contains("--folders-only") {
                try await checkFolders(panel:panel,host:host,model:model,base:base,capture:capture)
                NSApp.terminate(nil)
                return
            }
            model.pin(base)
            if CommandLine.arguments.contains("--daily-check") {
                guard model.interfaceOnly else {throw UIError("Unsafe check")}
                model.setMode(.online)
                model.editProject{$0.sources.web=false}
                model.input="calculateArrivalTime"
                model.submitText()
                for _ in 0..<250 {
                    if model.answerPlan != nil {break}
                    try await Task.sleep(for:.milliseconds(40))
                }
                guard var choice=model.answerPlan?.choice, choice.indices.isEmpty, model.answerPlan?.selectable.contains(0)==true else { throw UIError("Missing preview") }
                choice.indices=[0]
                model.answerPlan?.choice=choice
                try await capture("daily-preview")
                model.closePlan()
                await model.ask?.value
                guard !model.busy,model.messages.last?.validation == .extract else {throw UIError("Source-only action failed")}
                model.setMode(.local)
                model.listening=true
                for (i,row) in ["Погодили датою релізу п’ятницю.","Олена перевірить розклад до четверга.","Чи всі маршрути готові?"].enumerated() {
                    model.storeLine(.init(text:row,source:.application,time:Date().addingTimeInterval(Double(i)*3)),normalized:row)
                }
                try await capture("daily-listening")
                model.finishMeeting()
                guard !model.active, model.meetingReviewVisible, let review=model.meetingReview,review.items.count==3,
                      let item=review.items.first(where:{$0.kind == .action}) else {throw UIError("No review")}
                try await capture("daily-review")
                model.draftMeetingItem(item.id)
                guard let card=model.editor, card.owner=="Олена",card.deadline=="до четверга",model.storeDraft(card) else {throw UIError("Draft not created")}
                try await capture("daily-card")
                model.editor=nil
                model.openMeetingReview()
                model.commitMeetingReview()
                guard model.meetingReview==nil,model.project?.notes.count==3,model.project?.notes.contains(where:{$0.id==model.project?.tasks.first?.noteID})==true else {throw UIError("Notes not persisted")}
                model.selectedNote=nil
                try await capture("daily-notes")
                model.page = .day
                model.agenda=[DayEvent(name:"Перевірка розкладу",start:Date(),end:Date().addingTimeInterval(1200),allDay:false)]
                model.prepareBriefing("розклад")
                await model.prepTask?.value
                guard model.prepHits.contains(where:{$0.memoryID != nil}) else {throw UIError("Missing recall")}
                try await capture("daily-briefing")
                model.send("розклад",searchOnly:true)
                await model.ask?.value
                guard model.messages.last?.hits.contains(where:{$0.memoryID != nil})==true else {throw UIError("Missing search hit")}
                try await capture("daily-recall")
                model.resetBriefing()
                let old=ProjectNote(kind:.decision,text:"DEMO-125 · Реліз у четвер.",date:Date().addingTimeInterval(-86400),origin:"Реліз застосунку",group:UUID(),due:"у четвер")
                let newest=ProjectNote(kind:.decision,text:"DEMO-125 · Реліз у п’ятницю. Перевірити PR #51.",origin:"Реліз застосунку",group:UUID(),due:"у п’ятницю")
                model.editProject{$0.notes.insert(contentsOf:[newest,old],at:0)}
                model.page = .day
                model.agenda=[DayEvent(name:"DEMO-125 · Реліз застосунку",start:Date(),end:Date().addingTimeInterval(900),allDay:false)]
                model.defaultBriefing()
                await model.prepTask?.value
                guard model.briefing.changes.first?.old.id==old.id,model.prepKeys.contains("pr #51") else {throw UIError("Missing linked decision")}
                try await capture("daily-changes")
                model.resolve(old,with:newest)
                model.prepareBriefing("DEMO-125")
                await model.prepTask?.value
                guard model.briefing.changes.isEmpty,model.briefing.notes.count==1 else {throw UIError("Obsolete record")}
                try await capture("daily-resolved")
                var server=MCPServer()
                server.name="BC Server"
                server.url="http://127.0.0.1:8787/mcp"
                server.markValidated()
                server.enabled=true
                server.allowRead=true
                server.allowWrite=true
                model.editProject { p in
                    p.servers=[server]
                    p.inbox=InboxBinding(serverID:server.id,url:server.url,project:"personal")
                    p.harnesses=[TaskHarness(name:"review",serverID:server.id,url:server.url,tool:"bc_submit",field:"goal")]
                    _=TaskIntake.insert([.init(id:1,source:"telegram",ref:"18:2.1",goal:"Перевірити зміни в PR #51",harness:"codex"),.init(id:2,source:"plaud",ref:"weekly.1",goal:"Підготувати план релізу DEMO-125",harness:"review")],namespace:"test",p:&p)
                }
                model.editor=nil
                model.page = .work
                try await capture("daily-inbox")
                model.prefs.mode = .online
                model.configuration = .agents
                try await capture("daily-harness")
                print("Context PASS: linked decisions, explicit resolution, preserved history")
                print("Daily PASS: preview, extracts, stop, review, draft, memory and briefing")
                try? FileManager.default.removeItem(at:model.archive.directory)
                NSApp.terminate(nil)
                return
            }
            model.send("calculateArrivalTime", searchOnly:true)
            await model.ask?.value
            guard model.messages.last?.hits.first?.location.hasSuffix("Train.swift") == true else {
                throw UIError("Synthetic local search failed")
            }
            try await capture("reply")
            if CommandLine.arguments.contains("--window-check") {
                try await checkWindow(model:model,capture:capture)
                NSApp.terminate(nil)
                return
            }
            let spec = base.appending(path:"Journey.md")
            try "Arrival must be shown in local time.".write(to:spec,atomically:true,encoding:.utf8)
            let item = try ContextItem.file(spec)
            model.addContext(item)
            model.pinContext(item)
            model.addContext(try ContextItem.text("Train arrives in the morning."))
            try await capture("attached")
            model.send("Arrival",searchOnly:true)
            await model.ask?.value
            guard model.messages.last?.hits.contains(where: { $0.contextID == item.id }) == true else {
                throw UIError("Attachment integration failed")
            }
            try await capture("attached-result")
            model.collapsed = true
            model.badge = "Train.swift"
            model.revealHint?()
            try await capture("collapsed")
            guard !panel.isKeyWindow, !model.active else { throw UIError("Panel stole focus") }
            model.collapsed = false
            model.draft("calculateArrivalTime")
            model.editor?.expected = "Знайти оголошення функції"
            model.editor?.verification = "Відкрити файл за посиланням"
            try await capture("task")
            for page in SettingsPage.allCases {
                model.configuration = page
                try await capture("settings-" + page.rawValue)
            }
            model.configuration = nil
            model.setMode(.online)
            model.configuration = .audio
            try await capture("settings-online")
            let saved = model.prefs.audio
            guard model.catalog.rows(.stt).count > 4, model.catalog.rows(.analysis).count > 100,
                  model.catalog.rows(.tts).count > 3, let dual = model.catalog.find(.tts,"elevenlabs/eleven-v3"),
                  dual.voices.contains("george") else { throw UIError("Missing bundled models") }
            model.catalogPanel = .analysis
            try await capture("catalog-analysis")
            model.catalogPanel = .tts
            try await capture("catalog-tts")
            model.chooseModel(.tts,id:dual.id,voice:"george")
            guard model.prefs.audio.ttsVoice == "george", model.prefs.audio.ttsModel == dual.id else { throw UIError("TTS selection failed") }
            model.catalogPanel = .voice
            try await capture("catalog-voice")
            model.catalogPanel = nil
            model.refreshCatalog { _ in throw URLError(.notConnectedToInternet) }
            await model.catalogRequest?.value
            guard !model.catalogProblem.isEmpty, model.prefs.audio.ttsVoice == "george" else { throw UIError("Offline fallback failed") }
            try await capture("catalog-retry")
            model.prefs.audio = saved
            model.cancelCatalogUpdate()
            print("Catalog PASS: \(model.catalog.transcription.count) STT, \(model.catalog.analysis.count) analysis, \(model.catalog.speech.count) TTS. Pair preserved offline.")
            model.configuration = .project
            try await capture("settings-sources")
            model.configuration = .agents
            try await capture("settings-acp")
            model.configuration = .mcp
            try await capture("settings-draft")
            model.configuration = nil
            model.page = .chat
            let frame = try ContextItem.imported(.figma,title:"11:23",text:"CheckoutPanel · кнопка «Далі» · ширина 320")
            let meeting = try ContextItem.imported(.plaud,title:"Огляд макета",text:"[02:15] Узгодили текст кнопки CheckoutPanel «Перейти до оплати».")
            model.addContext(frame)
            model.addContext(meeting)
            model.send("Що узгодили для CheckoutPanel?",searchOnly:true)
            await model.ask?.value
            guard let hits = model.messages.last?.hits, Set(hits.compactMap(\.imported)) == [.figma,.plaud],
                  model.providerSources(hits,mode:.online,share:true).isEmpty else { throw UIError("Private MCP sources failed") }
            try await capture("mcp-search")
            model.removeItem(frame)
            model.removeItem(meeting)
            print("MCP PASS: synthetic Figma and PLAUD search, no snippet sharing by default")
            model.messages=[]
            model.send("Коли прибуває потяг?",searchOnly:true)
            await model.ask?.value
            // The translated Ukrainian question may now find Train.swift without help.
            // A separate non-English alias exercises the zero-result branch on all Macs.
            if let train=model.messages.last, !train.hits.isEmpty {
                guard train.hits.contains(where:{$0.title=="Train.swift" || $0.title=="Journey.md"}) else {throw UIError("Wrong train evidence")}
            }
            model.send("Ankunftszeit",searchOnly:true)
            await model.ask?.value
            guard let miss=model.messages.last,miss.hits.isEmpty,miss.searchQuestion != nil,model.canHelpSearch else {
                throw UIError("Search help unavailable for a miss")
            }
            try await capture("search-help")
            model.helpSearch(.claude,item:miss,question:"Ankunftszeit") { _,_ in
                return #"["train arrival time","arrival schedule"]"#
            }
            await model.ask?.value
            guard let assisted=model.messages.last,assisted.assistedSearch,!assisted.hits.isEmpty else {
                throw UIError("Local rerun did not return evidence")
            }
            try await capture("search-found")
            print("Search help PASS: zero matches, synthetic rewrite, local evidence")
            model.prefs.includeSystem = true
            model.listening = true
            model.storeLine(VoiceSegment(text:"Example voice",source:.microphone,time:Date()),normalized:"Звірмо час прибуття.")
            model.storeLine(VoiceSegment(text:"Example reply",source:.application,time:Date()),normalized:"Добре, порівняймо з вимогою.")
            model.applicationTalking = true
            try await capture("synthetic-streams")
            model.stop()
            try await checkOverlays(panel:panel,host:host,model:model,base:base,capture:capture)
            print("Testing shortcut action without registering a second global shortcut")
            let unchanged = initial == NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            (NSApp.delegate as? ApplicationDelegate)?.invokeShortcut()
            try await Task.sleep(for:.milliseconds(350))
            print("Explicit focus: key=\(panel.isKeyWindow), input=\(panel.firstResponder is NSTextView)")
            guard panel.isKeyWindow, !model.active, model.page == .chat, model.configuration == nil else { throw UIError("Explicit shortcut failed") }
            print("Interface PASS: launch, mic off, local search, hint without keyboard focus, cards, settings. Front app unchanged = \(unchanged)")
            try await checkFolders(panel:panel,host:host,model:model,base:base,capture:capture)
            try? FileManager.default.removeItem(at:model.archive.directory)
            NSApp.terminate(nil)
        } catch {
            print("Interface FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}

extension InterfaceCheck {
    /// Exercise ScreenCaptureKit on an owned synthetic window only. Never inspect another process.
    func checkWindow(model:Assistant,capture:(String) async throws -> Void) async throws {
        let box = NSRect(x:50,y:60,width:640,height:165)
        let sample = NSWindow(contentRect:box,styleMask:[.borderless],backing:.buffered,defer:false)
        sample.isReleasedWhenClosed = false
        sample.backgroundColor = .white
        let row = NSTextField(labelWithString:"The template has seven sections")
        row.textColor = .black
        row.font = .systemFont(ofSize:30)
        row.frame = NSRect(x:24,y:47,width:604,height:60)
        sample.contentView?.addSubview(row)
        sample.orderFrontRegardless()
        defer { sample.close() }
        try await Task.sleep(for:.milliseconds(250))
        let own = try await SCShareableContent.currentProcess
        guard let window = own.windows.first(where:{ $0.windowID == CGWindowID(sample.windowNumber) && $0.owningApplication?.processID == getpid() }) else {
            throw UIError("No synthetic source window available")
        }
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let config = WindowSession.configuration(size:filter.contentRect.size,scale:CGFloat(filter.pointPixelScale),seconds:1)
        let stream = SCStream(filter:filter,configuration:config,delegate:nil)
        let session = WindowSession()
        model.windowSession = session
        model.windowName = "Приклад · Макет"
        defer { model.stopWindow() }
        let output = WindowOutput(id:session.id,multilingual:false) { frame in
            if let frame { model.receiveFrame(frame) }
        }
        try stream.addStreamOutput(output,type:.screen,sampleHandlerQueue:output.queue)
        try await stream.startCapture()
        defer { output.finish(); stream.stopCapture { _ in } }
        func expect(_ needle:String) async throws {
            for _ in 0..<250 {
                if model.lastFrame?.observation.text.lowercased().contains(needle) == true { return }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw UIError("Missing text from synthetic frame")
        }
        try await expect("seven")
        model.configuration = .window
        try await capture("test-window")
        row.stringValue = "The template has nine sections"
        sample.displayIfNeeded()
        try await expect("nine")
        model.configuration = nil
        model.listening = true
        model.storeLine(.init(text:"",source:.application,time:Date()),normalized:"Do we need extra sections for the template?")
        model.send("Що ми зараз обговорюємо?",searchOnly:true)
        await model.ask?.value
        guard let hits = model.messages.last?.hits, hits.contains(where:{$0.live == .window}),
              hits.contains(where:{$0.live == .transcript}) else { throw UIError("Missing local meeting sources") }
        try await capture("test-meeting")
        model.prefs.translateHints = true
        model.add(Exchange(text:"The template has nine sections.",hint:true))
        await model.translationCheck?.value
        if #available(macOS 26.4,*), await LanguageAvailability(preferredStrategy:.highFidelity)
            .status(from:Locale.Language(identifier:"en"),to:HintLanguage.uk.language) == .installed {
            guard model.messages.last?.original != nil else { throw UIError("Installed language translation failed") }
        }
        try await capture("test-translation")
        print("Window PASS: two synthetic frames, Vision OCR, combined search, translated = \(model.messages.last?.original != nil)")
    }
}
