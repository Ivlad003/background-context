import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("0.13 · Updates and quick agents")
struct Release13Tests {
    @Test func selectAfterProbeOnly() async throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=Assistant(archive:demo.archive,calls:.init(analyze:{_,_,_,_ in ""},agent:{prompt,agent,root,mode,access,confirmation in
            #expect(prompt=="Reply with just BC_READY. Do not call any tools or access files.")
            #expect(root==nil && access == .assistant && mode == .online && !confirmation)
            if agent == .claude {throw AgentError.authorization}
            if agent == .kiro {return "Missing credentials for BC_READY"}
            return "BC_READY"
        }))
        app.pin(demo.project)
        app.editProject{$0.agent = .codex}
        app.input="draft text"
        app.connect(.claude);await app.connectionTask?.value
        #expect(app.project?.agent == .codex)
        app.connect(.kiro);await app.connectionTask?.value
        #expect(app.project?.agent == .codex)
        app.connect(.antigravity);await app.connectionTask?.value
        #expect(app.chatAgent == .antigravity && app.project?.preferredWorker == .antigravity)
        #expect(app.input=="draft text")
        let restored=Assistant(archive:demo.archive)
        #expect(restored.chatAgent == .antigravity)
        let p=try #require(app.project)
        #expect(TaskIntake.worker("agy",p:p) == .cli(.antigravity))
        #expect(TaskIntake.worker("kiro-cli",p:p) == .cli(.kiro))
        #expect(TaskIntake.worker("claude-code",p:p) == .cli(.claude))
        app.setMode(.local)
        app.connect(.codex)
        #expect(app.probing==nil && app.chatAgent == .antigravity)
    }
    @Test func unpinnedAndCancellation() async throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=Assistant(archive:demo.archive,calls:.init(analyze:{_,_,_,_ in ""},agent:{_,_,_,_,_,_ in "BC_READY"}))
        app.connect(.antigravity)
        app.cancelConnection()
        #expect(app.chatAgent == .codex)
        app.connect(.claude)
        await app.connectionTask?.value
        #expect(app.chatAgent == .claude && app.project==nil)
        app.pin(demo.other)
        #expect(app.chatAgent == .claude)
        app.connect(.codex)
        app.pin(demo.project)
        await Task.yield()
        #expect(app.chatAgent == .claude && app.probing==nil)
    }
    @Test func updateGuards() throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.updates.app=app
        #expect(app.updates.blockReason==nil)
        app.listening=true
        #expect(app.updates.blockReason != nil)
        app.listening=false
        app.editor=WorkCard()
        #expect(app.updates.blockReason != nil)
        app.editor=nil
        app.probing = .kiro
        #expect(app.updates.blockReason != nil)
        app.probing=nil
        app.input="pending"
        #expect(app.updates.blockReason != nil)
        app.input=""
        app.prefs.mode = .local
        #expect(app.updates.blockReason != nil)
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data=try Data(contentsOf:root.appending(path:"Resources/Info.plist"))
        let dict=try #require(PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any])
        #expect(dict["SUFeedURL"] as? String == UpdateService.feed)
        for key in ["SUEnableAutomaticChecks","SUAutomaticallyUpdate","SURequireSignedFeed","SUVerifyUpdateBeforeExtraction"] {
            #expect(dict[key] as? Bool == true)
        }
        #expect(Data(base64Encoded:dict["SUPublicEDKey"] as? String ?? "")?.count==32)
    }
    @Test func commandContract() throws {
        #expect(throws:(any Error).self) {try CommandProfile(file:URL(fileURLWithPath:"/bin/sh"))}
        let args=try LocalAgent.kiro.arguments(access:.assistant,executable:URL(fileURLWithPath:"/test"))
        #expect(args.contains("--workspace-trust=untrusted") && args.contains("--trust-tools="))
        #expect(!LocalAgent.kiro.canEditFiles && !LocalAgent.antigravity.canEditFiles && !LocalAgent.cli.canEditFiles)
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["BC_READY_TEST"]=="1"))
    func probeLocalAccounts() async throws {
        let demo=try ReleaseTests.Demo()
        defer{demo.remove()}
        let app=Assistant(archive:demo.archive)
        app.pin(demo.project)
        for agent in [LocalAgent.codex,.claude,.antigravity] {
            app.connect(agent)
            await app.connectionTask?.value
            print("BC_READY",agent.rawValue,app.connectionReport[agent] ?? "no result")
            #expect(app.connectionReport[agent]=="Відповідь перевірено")
        }
    }
}
