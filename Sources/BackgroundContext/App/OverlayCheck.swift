import AppKit
import SwiftUI

extension InterfaceCheck {
    func clickButton(_ label:String, panel:NSWindow, host:NSView, model:Assistant) throws {
            guard let rect = model.checkFrames?[label], rect.width > 0, rect.height > 0 else {
                throw UIError("Missing synthetic panel button \(label)")
            }
            let center = host.convert(NSPoint(x:rect.midX,y:rect.midY), to:nil)
            print("Synthetic click",label,rect,center,host.hitTest(center).map { String(describing:type(of:$0)) } ?? "nil")
            guard panel.contentView?.bounds.contains(center) == true else { throw UIError("Button outside panel") }
            // In-process events only. Never post to the system or another window.
            let timestamp = ProcessInfo.processInfo.systemUptime
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with:type,location:center,modifierFlags:[],
                    timestamp:timestamp + (type == .leftMouseUp ? 0.04 : 0),windowNumber:panel.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw UIError("Mouse event") }
                if type == .leftMouseUp { NSApp.postEvent(event,atStart:true) }
                else { panel.sendEvent(event) }
            }
        }

    func checkOverlays(panel:FloatingPanel, host:NSHostingView<PanelView>, model:Assistant, base:URL,
                       capture:(String) async throws -> Void) async throws {
        guard let delegate = NSApp.delegate as? ApplicationDelegate else { throw UIError("Missing delegate") }
        let menu = delegate.statusMenu
        func select(_ title:String) throws {
            let i = menu.indexOfItem(withTitle:title)
            guard i >= 0, menu.item(at:i)?.isEnabled == true else { throw UIError("No menu item \(title)") }
            menu.performActionForItem(at:i)
        }
        func press(_ label:String) throws { try clickButton(label,panel:panel,host:host,model:model) }
        model.checkFrames = [:]
        defer { model.checkFrames = nil }
        let before = NSWorkspace.shared.frontmostApplication?.processIdentifier
        model.setMode(.local)
        model.configuration = nil
        model.page = .chat
        model.input = "Незавершене уточнення"
        let path = base.appending(path:"Доставка.md")
        let quote = "Час доставки показуємо в часовому поясі покупця."
        try ("# Доставка\n" + quote).write(to:path,atomically:true,encoding:.utf8)
        let code = "func deliveryTime() -> String {\n    return formatLocalTime(order.arrival)\n}"
        let file = base.appending(path:"Delivery.swift")
        try code.write(to:file,atomically:true,encoding:.utf8)
        let hit = SourceHit(title:file.lastPathComponent,detail:code,location:file.path,score:1,line:1)
        let finding = Exchange(text:quote,hits:[hit],hint:true)
        model.prefs.includeSystem = true
        model.listening = true
        let t = Date()
        model.storeLine(VoiceSegment(text:"",source:.application,time:t),normalized:"За яким часом показуємо доставку?")
        model.add(finding)
        model.storeLine(VoiceSegment(text:"",source:.microphone,time:t.addingTimeInterval(4)),normalized:"Звірмо це зі специфікацією.")
        let backdrop = NSPanel(contentRect:panel.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        // Use an isolated level so other running copies cannot cover the hit-test fixture.
        let previousLevel = panel.level
        panel.level = NSWindow.Level(rawValue:previousLevel.rawValue+1)
        defer { panel.level = previousLevel }
        backdrop.level = panel.level
        backdrop.collectionBehavior = panel.collectionBehavior
        backdrop.hidesOnDeactivate = false
        backdrop.backgroundColor = .white
        backdrop.isReleasedWhenClosed = false
        defer { backdrop.orderOut(nil) }
        try select("Лише текст")
        backdrop.setFrame(panel.frame,display:true)
        backdrop.orderFrontRegardless()
        panel.orderFrontRegardless()
        // A lock screen is always the global hit target. In this state only
        // the in-process AppKit checks are meaningful. Do not inspect other
        // windows. Keep the normal desktop checks mandatory when unlocked.
        let locked = (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        if locked { print("SKIP desktop hit order on locked Mac. Testing panel hit regions, mouse flags and responder chain locally.") }
        func target() -> Int? {
            if locked {return nil}
            return NSWindow.windowNumber(at:NSPoint(x:panel.frame.minX+35,y:panel.frame.maxY-52),belowWindowWithWindowNumber:0)
        }
        func checkTarget(_ expected:NSWindow) throws {
            if let number=target() {
                guard number==expected.windowNumber else {throw UIError("Unexpected window receiving clicks")}
            } else {
                guard expected.isVisible,!expected.ignoresMouseEvents else {throw UIError("Local panel ignores clicks")}
            }
        }
        model.revealHint?()
        try await capture("overlay-text")
        print("Caption target",target() as Any,"panel",panel.windowNumber,"enabled",menu.item(withTitle:"Зупинити слухання")?.isEnabled==true,"captions",model.captions.count,"overlay",model.overlayContext?.id == finding.id,"keyboard",panel.isKeyWindow)
        try checkTarget(panel)
        guard !panel.ignoresMouseEvents, !panel.canBecomeKey, !panel.isKeyWindow, !panel.hasShadow, !panel.isOpaque,
              model.overlayContext?.id == finding.id, model.captions.count == 2,
              menu.item(withTitle:"Лише текст")?.state == .on,
              menu.item(withTitle:"Зупинити слухання")?.isEnabled == true else { throw UIError("Caption mode") }
        func textView(_ fragment:String, in view:NSView) -> CaptionTextView? {
            if let v = view as? CaptionTextView, v.string.contains(fragment) { return v }
            for child in view.subviews {
                if let v = textView(fragment,in:child) { return v }
            }
            return nil
        }
        func checkClick(_ word:String) throws {
            guard let view = textView(word,in:host), let container = view.textContainer,
                  let manager = view.layoutManager else { throw UIError("Missing caption text view") }
            let range = (view.string as NSString).range(of:word)
            let glyphs = manager.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
            let bounds = manager.boundingRect(forGlyphRange:glyphs,in:container)
            let point = view.convert(NSPoint(x:bounds.midX+view.textContainerOrigin.x,y:bounds.midY+view.textContainerOrigin.y),to:nil)
            guard host.hitTest(point) === view else { throw UIError("Caption hit failed for " + word) }
            for type in [NSEvent.EventType.leftMouseUp,.leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw UIError("No text click") }
                if type == .leftMouseUp { NSApp.postEvent(event,atStart:true) }
                else { panel.sendEvent(event) }
            }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.declareTypes([.string],owner:nil)
            let copied = view.writeSelection(to:board,type:.string)
            print("Click",word, "key",panel.isKeyWindow,"focus",panel.firstResponder === view,"wanted",range,"actual",view.selectedRange(),"copied",copied,board.string(forType:.string)?.prefix(25) ?? "-")
            guard panel.firstResponder === view, view.selectedRange().length > 0,
                  copied, board.string(forType:.string) == word else {
                throw UIError("Selection/copy failed for " + word)
            }
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == before else { throw UIError("Automatic captions activated app") }
        try checkClick("покупця")
        // Let AppKit finish processing the native text selection before the next mouse gesture.
        try await Task.sleep(for:.milliseconds(220))
        try press(hit.overlayTitle)
        try await capture("overlay-code")
        print("After source click",model.previewSource == hit,model.overlayContext?.id == finding.id,panel.isKeyWindow,model.notice.isEmpty)
        guard model.previewSource == hit else { throw UIError("Code did not expand") }
        try checkClick("deliveryTime")
        try await Task.sleep(for:.milliseconds(220))
        try press("Закрити уривок")
        try await Task.sleep(for:.milliseconds(180))
        guard model.previewSource == nil else { throw UIError("Code did not close") }
        try select("Пропускати кліки крізь текст")
        for _ in 0..<25 {
            try await Task.sleep(for:.milliseconds(40))
            if (locked || target() == backdrop.windowNumber) && !panel.isKeyWindow { break }
        }
        print("Pass-through",panel.ignoresMouseEvents,panel.isKeyWindow,target() as Any,backdrop.windowNumber,panel.windowNumber,panel.frame,backdrop.frame)
        try checkTarget(backdrop)
        guard panel.ignoresMouseEvents, !panel.isKeyWindow else { throw UIError("Explicit click-through") }
        try select("Пропускати кліки крізь текст")
        try await Task.sleep(for:.milliseconds(160))
        try checkTarget(panel)
        guard !panel.ignoresMouseEvents, !panel.isKeyWindow else { throw UIError("Recover text clicks") }
        print("Caption PASS: clicked and copied words in speech and code, expanded source, restored click-through and normal clicks")
        try select("Мініпанель")
        try await capture("overlay-mini")
        let oldAppearance = panel.appearance
        panel.appearance = NSAppearance(named:.aqua)
        try await capture("overlay-light")
        panel.appearance = oldAppearance
        try await Task.sleep(for:.milliseconds(150))
        if !locked {print("Window hit on mini reaches panel = \(target() == panel.windowNumber)")}
        try checkTarget(panel)
        guard !panel.ignoresMouseEvents, !panel.isKeyWindow, !panel.canBecomeKey, panel.isMovableByWindowBackground,
              panel.frame.size == model.panelSize else { throw UIError("Mini window") }
        let miniFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        print("Focus at start",before ?? 0,"before mini click",miniFront ?? 0,"panel process",ProcessInfo.processInfo.processIdentifier)
        try press(hit.overlayTitle)
        try await Task.sleep(for:.milliseconds(120))
        model.add(Exchange(text:"Наступна відповідь"))
        model.revealHint?()
        try await capture("overlay-source")
        print("Preview",model.previewSource == hit,"item",model.overlayContext?.id == finding.id,"key",panel.isKeyWindow,"front",NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
        guard model.previewSource == hit, model.overlayContext?.id == finding.id, panel.frame.height > 300,
              !panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier == before else {
            throw UIError("Source changed or app activated")
        }
        try press("Закріпити")
        try await Task.sleep(for:.milliseconds(120))
        try press("Закрити уривок")
        try await Task.sleep(for:.milliseconds(120))
        guard model.overlayContext?.id == finding.id, model.previewSource == nil else { throw UIError("Pin") }
        try press("Відкріпити")
        try await Task.sleep(for:.milliseconds(120))
        guard model.overlayContext?.id == model.messages.last?.id else { throw UIError("Unpin") }
        try press("Уточнити")
        try await Task.sleep(for:.milliseconds(350))
        guard panel.isKeyWindow, model.layout == .full, model.input == "Незавершене уточнення",
              model.listening, !model.direct else { throw UIError("Chat transition") }
        try select("Мініпанель")
        try await Task.sleep(for:.milliseconds(200))
        guard !panel.isKeyWindow, !panel.canBecomeKey, panel.isVisible,
              miniFront == NSWorkspace.shared.frontmostApplication?.processIdentifier else { throw UIError("Keyboard focus not released") }
        try press("Зупинити слухання")
        try await Task.sleep(for:.milliseconds(120))
        guard !model.active, model.captions.isEmpty else { throw UIError("Mini stop") }
        model.listening = true
        try select("Лише текст")
        try select("Зупинити слухання")
        guard !model.active, menu.item(withTitle:"Зупинити слухання")?.isEnabled == false else { throw UIError("Menu stop") }
        try select("Згорнути")
        guard !panel.ignoresMouseEvents, model.collapsed, panel.frame.size == PanelView.smallSize else { throw UIError("Indicator") }
        try select("Повна панель")
        model.clearSession()
        guard model.overlayContext == nil, !panel.isKeyWindow else { throw UIError("Overlay cleanup") }
        print("Overlay PASS: status menu, text, mini, preview, pin, chat, focus return, stop, collapse and clear")
    }
}

extension View {
    @ViewBuilder @MainActor
    func overlayCheck(_ model:Assistant,_ name:String) -> some View {
        if model.checkFrames != nil {
            self.onGeometryChange(for:CGRect.self,of:{ $0.frame(in:.global) }) { rect in
                model.checkFrames?[name] = rect
            }
        } else { self }
    }
}
