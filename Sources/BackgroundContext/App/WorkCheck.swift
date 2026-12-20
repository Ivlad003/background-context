#if SWIFT_PACKAGE
import AppKit
import SwiftUI
extension InterfaceCheck {
    @MainActor func checkWork(model:Assistant,base:URL) async throws {
        guard model.interfaceOnly,let port=Int(ProcessInfo.processInfo.environment["BC_WORK_TEST_PORT"] ?? ""),port>1023 else {throw AgentError.permission}
        let root="http://127.0.0.1:\(port)/lab/"
        func site(_ route:String,_ env:WorkEnvironment = .sandbox)throws->WorkBrowser{
            WorkBrowser(scope:try WorkScope(root+route,site:"DemoUA",environment:env))
        }
        let page=try site("index")
        let host=NSWindow(contentRect:CGRect(x:0,y:0,width:650,height:570),styleMask:[.titled],backing:.buffered,defer:false)
        host.isReleasedWhenClosed=false
        host.contentView=page.web;host.orderFrontRegardless()
        defer{page.stop();host.orderOut(nil)}
        try await page.start()
        print("Web loaded");fflush(stdout)
        let landing=try await page.snapshot()
        guard landing.links.count==3,
              let link=landing.links.first(where:{$0.href==root+"SearchPreferences"}) else {throw UIError("Missing local links")}
        do {try await page.follow(landing.links[2],on:landing);throw UIError("External link accepted")}
        catch AgentError.permission {}
        try await page.follow(link,on:landing)
        print("Native browser PASS: clicked link, external blocked")
        let plan=try await page.prepare(key:"PageSize",value:"48")
        guard plan.field.old=="24",try await page.snapshot().fields.first?.old=="24" else {throw UIError("Premature write")}
        do {try await page.apply(plan,confirmed:false,production:"");throw UIError("Unconfirmed change")}
        catch AgentError.confirmation {}
        do {try await page.apply(plan,confirmed:true,production:"");throw UIError("Reused consent")}
        catch AgentError.confirmation {}
        let stale=try await page.prepare(key:"PageSize",value:"48")
        _=try await page.web.callAsyncJavaScript("document.querySelector('select').value='36';return true",arguments:[:],in:nil,contentWorld:.defaultClient)
        do {try await page.apply(stale,confirmed:true,production:"");throw UIError("Stale value accepted")}
        catch AgentError.permission {}
        _=try await page.web.callAsyncJavaScript("document.querySelector('select').value='24';return true",arguments:[:],in:nil,contentWorld:.defaultClient)
        let accepted=try await page.prepare(key:"PageSize",value:"48")
        try await page.apply(accepted,confirmed:true,production:"")
        let rollback=try await page.prepare(key:"PageSize",value:"24")
        guard rollback.field.old=="48" else {throw UIError("Wrong post value")}
        try await page.apply(rollback,confirmed:true,production:"")
        print("Web change PASS: preview, refusal, reuse, stale value, 24 -> 48 -> 24 with reload")
        for bad in ["FakeSettings","AmbiguousSettings","AutoSettings","ProdSettings"] {
            let target=try site(bad)
            defer {target.stop()}
            try await target.start()
            if let _=try? await target.prepare(key:"PageSize",value:"48") {throw UIError("Accepted bad form "+bad)}
        }
        let prod=try site("ProdSettings",.production)
        try await prod.start()
        let danger=try await prod.prepare(key:"PageSize",value:"48")
        do {try await prod.apply(danger,confirmed:true,production:"");throw UIError("Production bypass")}
        catch AgentError.confirmation {}
        prod.stop()
        do {_=try await prod.snapshot();throw UIError("Read after stop")}
        catch is CancellationError {}
        print("Scope PASS: wrong site, ambiguous, autosave, environment, production, after stop")
        let readOnly=WorkBrowser(scope:try WorkScope(root+"SearchPreferences",site:"",environment:.sandbox))
        try await readOnly.start()
        _=try await readOnly.snapshot()
        if let _=try? await readOnly.prepare(key:"PageSize",value:"48") {throw UIError("Unbound write")}
        readOnly.stop()
        let plain=WorkBrowser(scope:try WorkScope(root+"PlainSettings",site:"DemoUA",environment:.sandbox,heading:"Store settings DemoUA Sandbox"))
        defer {plain.stop()}
        try await plain.start()
        let ordinary=try await plain.prepare(key:"PageSize",value:"48")
        _=try await plain.web.callAsyncJavaScript("document.querySelector('h1').textContent='Store settings DemoUA Production';return true",arguments:[:],in:nil,contentWorld:.defaultClient)
        if let _=try? await plain.apply(ordinary,confirmed:true,production:""){throw UIError("Changed heading allowed")}
        _=try await plain.web.callAsyncJavaScript("document.querySelector('h1').textContent='Store settings DemoUA Sandbox';return true",arguments:[:],in:nil,contentWorld:.defaultClient)
        for n in ["48","24"] {
            let update=try await plain.prepare(key:"PageSize",value:n)
            try await plain.apply(update,confirmed:true,production:"")
        }
        print("Plain settings PASS: heading, changed binding blocked, browser hidden field, 24 -> 48 -> 24")
        let sample=base.appending(path:"CheckoutSample.swift")
        try (String(repeating:"// Local synthetic fixture\n",count:6)+"let PageSize = 24\n").write(to:sample,atomically:true,encoding:.utf8)
        model.pin(base)
        guard let project=model.project else {throw UIError("Missing project")}
        let found=await ResearchEngine().search("PageSize",root:project.url,settings:ResearchSettings(documents:false,web:false),mode:.local,allowRemote:false)
        print("lookup",found.map{(URL(fileURLWithPath:$0.location).lastPathComponent,$0.line ?? -1)},project.sources.code);fflush(stdout)
        guard let hit=found.first(where:{URL(fileURLWithPath:$0.location).lastPathComponent=="CheckoutSample.swift" && $0.line==7 && project.inside(URL(fileURLWithPath:$0.location))}) else {throw UIError("Code lookup failed")}
        print("IDE lookup PASS: CheckoutSample.swift:7")
        model.setMode(.online)
        let desk=model.workDesk
        host.orderOut(nil)
        desk.show(model,"Розмір сторінки товарів PageSize")
        defer {desk.host?.close()}
        desk.site="DemoUA";desk.address=root+"index";desk.useCode=true;desk.editor = .code
        desk.find()
        func settle() async throws {
            for _ in 0..<500 where desk.running {try await Task.sleep(for:.milliseconds(40))}
            guard !desk.running else {throw UIError("Timed out")}
        }
        try await settle()
        guard desk.page?.address==root+"SearchPreferences",let webHit=desk.hits.first(where:{$0.workTab != nil}),
              webHit.detail.contains("24"),!webHit.detail.contains("password"),!webHit.detail.contains("Bearer"),
              desk.hits.contains(where:{$0.line==7}),!desk.canShare(webHit) else {
            print("desk",desk.log,desk.hits.count)
            throw UIError("Work search failed")
        }
        desk.desired="48";desk.prepare()
        try await settle()
        guard let prepared=desk.plan,let canvas=desk.host?.contentView,let tab=desk.browser else {throw UIError("No plan")}
        try await Task.sleep(for:.milliseconds(450))
        canvas.layoutSubtreeIfNeeded()
        let webImage=try await tab.web.takeSnapshot(configuration:nil)
        guard let rep=canvas.bitmapImageRepForCachingDisplay(in:canvas.bounds) else {throw UIError("No desk bitmap")}
        canvas.cacheDisplay(in:canvas.bounds,to:rep)
        let area=tab.web.convert(tab.web.bounds,to:canvas)
        let pos=NSRect(x:area.minX,y:canvas.isFlipped ? canvas.bounds.height-area.maxY : area.minY,width:area.width,height:area.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
        webImage.draw(in:pos)
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using:.png,properties:[:])?.write(to:directory.appending(path:"work-desk.png"))
        desk.share=true
        guard desk.canShare(webHit) else {throw UIError("Scoped sharing failed")}
        desk.toChat()
        guard model.messages.last?.hits.contains(webHit)==true else {throw UIError("Missing chat sources")}
        desk.stop();desk.apply(prepared)
        guard !desk.canShare(webHit),!desk.running else {throw UIError("Stopped desk still active")}
        print("Work window PASS: autonomous scoped click, web and code to chat, isolated sharing, stop")
        if let dir=ProcessInfo.processInfo.environment["BC_VERIFY_EDITOR"] {
            let profile=URL(fileURLWithPath:dir)
            let editor=try await IDEBridge.code.open(hit,project:project,profile:profile)
            print("Editor pid",editor.processIdentifier);fflush(stdout)
            for _ in 0..<120 where !editor.isTerminated {try await Task.sleep(for:.seconds(1))}
            guard editor.isTerminated else {throw UIError("Close test editor before cleanup")}
        }
    }
}
#endif
