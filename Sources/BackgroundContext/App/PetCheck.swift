import SwiftUI
import AppKit

extension InterfaceCheck {
    func checkPet(panel:FloatingPanel,host:NSHostingView<PanelView>,model:Assistant,film:Bool) async throws {
        guard model.interfaceOnly,let delegate=NSApp.delegate as? ApplicationDelegate else {throw UIError("Test mode required")}
        let menu=delegate.statusMenu
        let index=menu.indexOfItem(withTitle:PanelLayout.pet.rawValue)
        guard index>=0 else {throw UIError("No pet menu")}
        model.input="Чернетка про графік"
        model.checkFrames=[:]
        model.signal.previewTime=0
        menu.performActionForItem(at:index)
        try await Task.sleep(for:.milliseconds(380))
        guard model.layout == .pet,!model.active,!panel.isKeyWindow,!panel.ignoresMouseEvents,model.petMessage==nil else {
            throw UIError("Pet entry changed capture or focus")
        }
        func drag(_ type:NSEvent.EventType,_ point:CGPoint) throws {
            guard let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) else {throw UIError("Pet drag event")}
            panel.sendEvent(event)
        }
        let before=panel.frame.origin
        let target=CGPoint(x:panel.frame.width/2,y:panel.frame.height-64)
        if CommandLine.arguments.contains("--hover-check") {
            let outside=CGPoint(x:1,y:1)
            func find(_ node:NSView)->PetFigure.Surface? {
                if let pet=node as? PetFigure.Surface {return pet}
                for child in node.subviews {if let pet=find(child){return pet}}
                return nil
            }
            host.layoutSubtreeIfNeeded()
            guard let surface=find(host) else {throw UIError("Missing native pet surface")}
            print("Native hover tracking",surface.trackingAreas.map{$0.options.rawValue})
            guard surface.trackingAreas.contains(where:{$0.options.contains([.activeAlways,.mouseEnteredAndExited]) && ($0.owner as? NSView) === surface}) else {
                throw UIError("Missing inactive-window tracking")
            }
            for (name,point,expected) in [("out",outside,false),("in",target,true),("end",outside,false)] {
                guard let event=NSEvent.enterExitEvent(with:expected ? .mouseEntered : .mouseExited,location:point,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:0,trackingNumber:0,userData:nil)
                    else {throw UIError("Tracking event")}
                if expected {surface.mouseEntered(with:event)} else {surface.mouseExited(with:event)}
                try await Task.sleep(for:.milliseconds(370))
                host.layoutSubtreeIfNeeded()
                guard let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) else {throw UIError("Hover bitmap")}
                host.cacheDisplay(in:host.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])?.write(to:directory.appending(path:"hover-"+name+".png"))
                guard model.checkPetOver==expected,!panel.isKeyWindow,!model.active,panel.frame.origin==before else {
                    throw UIError("Hover state "+name)
                }
            }
            print("Hover PASS · enter, exit, focus, capture, panel position")
        }
        try drag(.leftMouseDown,target)
        try drag(.leftMouseDragged,CGPoint(x:target.x-75,y:target.y-116))
        try drag(.leftMouseUp,target)
        try await Task.sleep(for:.milliseconds(240))
        guard panel.frame.origin != before,model.layout == .pet,!model.active,!panel.isKeyWindow else {throw UIError("Pet drag failed")}
        print("Pet drag PASS")
        try drag(.leftMouseDown,target)
        try drag(.leftMouseUp,target)
        try await Task.sleep(for:.milliseconds(290))
        guard model.layout == .full,model.page == .chat,!model.active,model.input=="Чернетка про графік" else {
            throw UIError("Pet tap did not open the chat")
        }
        menu.performActionForItem(at:index)
        try await Task.sleep(for:.milliseconds(320))
        print("Pet tap PASS")
        func click(_ button:String) async throws {
            try clickButton(button,panel:panel,host:host,model:model)
            try await Task.sleep(for:.milliseconds(240))
        }
        let original=panel.frame
        // No system audio or installed account is ever used by this synthetic assistant.
        model.listening=true
        let item=Exchange(text:"Повторну доставку можна замовити протягом 48 годин.",hits:[
            SourceHit(title:"Доставка.md",detail:"48 годин",location:"demo",score:1)
        ],hint:true)
        model.add(item)
        try await Task.sleep(for:.milliseconds(360))
        guard model.petMessage?.id==item.id,model.petMood == .answer,panel.frame.height>original.height,
              !panel.isKeyWindow,abs(panel.frame.midX-original.midX)<=46 else {throw UIError("Missing Pet hint")}
        try await click("pet-dismiss")
        guard model.petMessage==nil,model.listening,model.input=="Чернетка про графік" else {throw UIError("Pet dismissed session")}
        try await click("pet-stop")
        guard !model.active else {throw UIError("Pet stop")}
        model.add(Exchange(text:"Натисніть для перегляду у чаті."))
        try await Task.sleep(for:.milliseconds(340))
        try await click("pet-discuss")
        guard model.layout == .full,model.page == .chat,model.input=="Чернетка про графік" else {throw UIError("Pet chat focus")}
        menu.performActionForItem(at:index)
        try await Task.sleep(for:.milliseconds(290))
        guard !panel.isKeyWindow,model.petMessage==nil else {throw UIError("Pet leaked history")}
        model.enterRoom();model.continuous=true;model.listening=true;model.single=true;model.direct=true
        try await Task.sleep(for:.milliseconds(280))
        try await click("pet-voice")
        guard model.paused,!model.active else {throw UIError("Pet mute")}
        try await click("pet-stop")
        guard !model.continuous,!model.voiceRoom,!model.active else {throw UIError("Pet session still active")}
        print("Pet PASS: menu, no focus or automatic microphone, live hint, dismiss, preserved draft, open chat, mute, stop")
        model.checkFrames=nil;model.input="";model.messages=[];model.notice=""
        guard film else {return}
        try await petFilm(host:host,model:model)
    }

    private func petFilm(host:NSHostingView<PanelView>,model:Assistant) async throws {
        let dir=directory.appending(path:"pet-frames")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        func draw(_ frame:Int,backdrop:Bool=true) async throws {
            try await Task.sleep(for:.milliseconds(25))
            host.layoutSubtreeIfNeeded()
            guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(host.bounds.width)*2,pixelsHigh:Int(host.bounds.height)*2,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else {throw UIError("Pet bitmap")}
            bitmap.size=host.bounds.size
            host.cacheDisplay(in:host.bounds,to:bitmap)
            let stage=NSRect(x:0,y:0,width:440,height:392)
            guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:880,pixelsHigh:784,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
                  let context=NSGraphicsContext(bitmapImageRep:rep) else {throw UIError("Pet stage")}
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current=context
            context.cgContext.scaleBy(x:2,y:2)
            let dark=NSColor(srgbRed:0.042,green:0.092,blue:0.168,alpha:1)
            let teal=NSColor(srgbRed:0.10,green:0.30,blue:0.34,alpha:1)
            if backdrop {
                NSGradient(starting:teal,ending:dark)?.draw(in:stage,relativeCenterPosition:CGPoint(x:-0.10,y:0.08))
            } else { NSColor.white.setFill();stage.fill() }
            let dest=NSRect(x:(stage.width-host.bounds.width)/2,y:34,width:host.bounds.width,height:host.bounds.height)
            bitmap.draw(in:dest,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
            NSGraphicsContext.restoreGraphicsState()
            guard let bytes=rep.representation(using:.png,properties:[:]) else {throw UIError("Pet PNG")}
            try bytes.write(to:dir.appending(path:String(format:"pet-%03d.png",frame)))
        }
        model.signal.previewTime=0
        model.objectWillChange.send()
        try await Task.sleep(for:.milliseconds(380))
        for i in 0..<244 {
            let t=Double(i)/18+12.0
            model.signal.previewTime=t
            switch i {
            case 22:
                model.enterRoom();model.continuous=true;model.listening=true;model.single=true;model.direct=true
            case 59:
                model.stop(continuingTurn:true);model.busy=true
            case 93:
                model.busy=false;model.loadingVoice=true;model.roomSpeaking=true
                model.add(Exchange(text:"Наступний потяг вирушає о 17:25 з другої платформи."))
            case 135:
                model.roomSpeaking=false;model.loadingVoice=false;model.dismissPetMessage()
                model.listening=true;model.single=true;model.direct=true
            case 150:model.pauseConversation()
            case 170:
                model.petStop();model.prefs.petStyle = .sun
                model.listening=true
                model.add(Exchange(text:"На квитку вказано місцевий час. Посадка почнеться о 17:10.",hits:[SourceHit(title:"Розклад",detail:"17:10",location:"demo",score:1)],hint:true))
            case 211:
                model.stop();model.prefs.petStyle = .orb;model.busy=true
            default:break
            }
            model.signal.power=0.48+0.31*sin(10*t)+0.17*sin(22*t)
            model.objectWillChange.send()
            try await draw(i)
            if i==194 {try await draw(999,backdrop:false)}
        }
        model.busy=false;model.stop();model.exitRoom()
        print("Pet demo PASS: synthetic-only, 244 native frames")
    }
}
