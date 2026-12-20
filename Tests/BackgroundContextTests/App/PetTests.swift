import AppKit
import Testing
@testable import BackgroundContext

@MainActor @Suite("Pet Mode")
struct PetTests {
    @Test func quietEntryAndPrivacy() throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=InterfaceCheck.syntheticModel(directory:demo.archive.directory)
        app.add(Exchange(text:"Earlier chat"))
        app.input="Unsaved"
        app.chooseLayout(.pet)
        #expect(!app.active && !app.continuous && app.petMessage==nil)
        let normal=app.panelSize
        app.add(Exchange(text:"question",mine:true))
        #expect(app.petMessageID==nil)
        app.add(Exchange(text:"A new answer."))
        #expect(app.petCaption=="A new answer." && app.panelSize.height>normal.height)
        app.prefs.petPrivate=true
        #expect(app.petCaption?.contains("answer")==false)
        app.prefs.petPrivate=false
        app.add(Exchange(text:"Authorization: Bearer sample_only"))
        #expect(app.petCaption?.contains("sample")==false)
        app.dismissPetMessage()
        #expect(app.panelSize==normal)
        app.listening=true
        app.add(Exchange(text:"A live hint",hint:true))
        #expect(app.petMessage?.hint==true)
        let index=app.messages.count-1
        app.messages[index].text="Переклад"
        #expect(app.petCaption=="Переклад")
        let initialHints=app.prefs.hints
        app.prefs.hints = .manual
        #expect(app.petMessageID==nil && app.panelSize==normal)
        app.prefs.hints = initialHints
        app.add(Exchange(text:"Another hint",hint:true))
        #expect(app.petMessage?.hint==true)
        app.stop()
        #expect(app.petMessageID==nil && app.input=="Unsaved")
        app.prefs.hints = .manual
        app.listening=true;app.add(Exchange(text:"Hidden",hint:true))
        #expect(app.petMessageID==nil)
        app.chooseLayout(.mini)
        #expect(app.listening && app.input=="Unsaved")
        app.stop()
    }
    @Test func moodsAndPersistence() throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=InterfaceCheck.syntheticModel(directory:demo.archive.directory)
        app.chooseLayout(.pet)
        #expect(app.petMood == .idle)
        app.prefs.petStyle = .sun;app.prefs.petSize = .large
        #expect(app.petDiameter==184 && app.petStyle == .sun)
        let restored=try demo.archive.read()
        #expect(restored.petStyle == .sun && restored.petSize == .large)
        app.enterRoom();app.continuous=true;app.starting=true
        #expect(app.petMood == .starting)
        app.starting=false;app.listening=true
        #expect(app.petMood == .listening)
        app.recognizing=true
        #expect(app.petMood == .thinking)
        app.stop(continuingTurn:true);app.roomSpeaking=true;app.loadingVoice=true
        #expect(app.petMood == .speaking)
        app.petAction()
        #expect(app.petMood == .paused && !app.active && !app.loadingVoice)
        app.petStop()
        #expect(!app.voiceRoom && !app.continuous)
        app.chooseLayout(.full);app.enterRoom();app.continuous=true;app.listening=true
        app.chooseLayout(.pet)
        #expect(app.continuous && app.listening)
        app.chooseLayout(.indicator)
        #expect(!app.active && !app.continuous)
    }
    @Test func dialogThroughPetControls() async throws {
        let demo=try ReleaseTests.Demo()
        defer {demo.remove()}
        let mic=LoopTests.Mic(),service=LoopTests.Service()
        let voice=VoiceEngine(provider:VoiceProvider(loadKey:{"test"},send:{try await service.send($0)}),permission:{true},makeInput:{mic})
        voice.testPlayback={_,activity in
            activity(true,0.62)
            try await Task.sleep(for:.milliseconds(70))
            activity(false,0)
        }
        let app=Assistant(archive:demo.archive,voiceEngine:voice)
        app.prefs.audio.analysisModel="google/gemini-3-flash-preview"
        app.chooseLayout(.pet)
        let test=LoopTests()
        #expect(mic.totals[0]==0)
        app.petAction()
        try await test.wait{app.listening}
        mic.say(5)
        try await test.wait{app.messages.count==2 && app.listening && mic.totals[0]==2}
        #expect(app.petMessage?.id==app.messages.last?.id)
        app.petAction()
        try await test.wait{mic.totals[2]==2}
        #expect(!app.active && app.paused)
        app.petAction()
        try await test.wait{app.listening && mic.totals[0]==3}
        app.petStop()
        try await test.wait{mic.totals[2]==3}
        #expect(!app.continuous && !app.active && !app.voiceRoom)
        #expect(await service.counters()==[1,1,1])
    }
    @Test func importLocalOnly() throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let png=demo.root.appending(path:"sheet.png")
        let manifest=demo.root.appending(path:"pet.json")
        let rep=try #require(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1536,pixelsHigh:1872,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
        NSColor.clear.setFill();NSRect(x:0,y:0,width:1536,height:1872).fill(using:.copy)
        for r in 0..<9 {
            for col in 0..<8 {
                NSColor.systemTeal.setFill()
                NSBezierPath(ovalIn:NSRect(x:col*192+34,y:r*208+27,width:116,height:120)).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try #require(rep.representation(using:.png,properties:[:])).write(to:png)
        func setPath(_ filename:String) throws {
            try JSONEncoder().encode(["displayName":"Морс","spritesheetPath":filename]).write(to:manifest)
        }
        try setPath("sheet.png")
        let directory=demo.archive.directory
        let blank=demo.root.appending(path:"blank.png")
        let empty=try #require(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1536,pixelsHigh:1872,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0))
        let buffer=try #require(empty.bitmapData)
        memset(buffer,0,empty.bytesPerRow*empty.pixelsHigh)
        try #require(empty.representation(using:.png,properties:[:])).write(to:blank)
        #expect(throws:(any Error).self){try PetAtlas.install(blank,at:directory)}
        let art=try PetAtlas.install(manifest,at:directory)
        #expect(art.name=="Морс" && art.frame(row:8,column:7)?.height==208)
        #expect(art.frame(row:9,column:0)==nil && art.frame(row:0,column:-1)==nil)
        let encoderPath="/opt/homebrew/bin/cwebp"
        if FileManager.default.isExecutableFile(atPath:encoderPath) {
            let encoder=Process()
            encoder.executableURL=URL(fileURLWithPath:encoderPath)
            encoder.arguments=["-quiet","-lossless",png.path,"-o",demo.root.appending(path:"sheet.webp").path]
            try encoder.run()
            encoder.waitUntilExit()
            try #require(encoder.terminationStatus==0)
            try setPath("sheet.webp")
            let webp=try PetAtlas.install(manifest,at:directory)
            #expect(webp.frame(row:7,column:1)?.width==192)
            print("Pet WebP PASS")
        }
        let link=demo.root.appending(path:"link.png")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:png)
        for file in ["file:///tmp/x.png","https://example.org/test.png","../sheet.png","link.png","keys.txt","/sheet.png"] {
            try setPath(file)
            #expect(throws:(any Error).self){try PetAtlas.install(manifest,at:directory)}
        }
        try Data("invalid".utf8).write(to:png)
        #expect(throws:(any Error).self){try PetAtlas.install(png,at:directory)}
        #expect(try PetAtlas.load(at:directory).name=="Морс")
        #expect(try FileManager.default.attributesOfItem(atPath:PetAtlas.file(directory).path)[.posixPermissions] as? Int==0o600)
    }
}
