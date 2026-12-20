import Foundation
import Darwin

enum EvidenceAgent:String,CaseIterable,Identifiable {
    case claude="Claude Code", codex="Codex", antigravity="Antigravity"
    var id:String {rawValue}
    static var agy:URL {LocalAgent.antigravity.executable ?? FileManager.default.homeDirectoryForCurrentUser.appending(path:".local/bin/agy")}
    var available:Bool {
        switch self {
        case .codex:return LocalAgent.codex.isInstalled
        case .claude:return LocalAgent.claude.isInstalled
        case .antigravity:return FileManager.default.isExecutableFile(atPath:Self.agy.path)
        }
    }
    func run(_ prompt:String,mode:ProcessingMode) async throws -> String {
        guard mode == .online else { throw AgentError.offline }
        guard prompt.utf8.count <= (self == .codex ? 47_999 : 256_000), !prompt.trimmed.isEmpty else { throw AgentError.tooLarge }
        try Task.checkCancellation()
        if self == .codex {
            return try await AgentService.run(prompt,agent:.codex,root:nil,mode:mode,access:.assistant,confirmed:false)
        }
        let fm=FileManager.default, home=fm.homeDirectoryForCurrentUser
        let temp=URL(fileURLWithPath:"/private/tmp/bc-\(UUID())")
        let cwd=temp.appending(path:"empty")
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:temp)}
        try fm.createDirectory(at:cwd,withIntermediateDirectories:false)
        let proc=Process(), stdin=Pipe(), stdout=Pipe()
        var env=["HOME":home.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","TERM":"dumb","LANG":"en_US.UTF-8",
                 "TMPDIR":temp.path+"/","NO_COLOR":"1","USER":NSUserName(),"DISABLE_AUTOUPDATER":"1","DISABLE_TELEMETRY":"1",
                 "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC":"1","CLAUDE_CODE_DISABLE_AUTO_MEMORY":"1"]
        var input=Data(prompt.utf8)
        if self == .claude {
            guard let bin=LocalAgent.claude.executable,SourceTransport.signed(bin,id:"com.anthropic.claude-code",team:"Q6L2SF6YDW")
            else {throw AgentError.unavailable}
            env["CLAUDE_CODE_TMPDIR"]=temp.path
            proc.executableURL=bin
            proc.arguments=try LocalAgent.claude.arguments(access:.assistant,executable:bin)+["--disable-slash-commands"]
        } else {
            let bin=Self.agy.resolvingSymlinksInPath()
            guard SourceTransport.signed(bin,id:"cli",team:"EQHXZ8M8AV") else {throw AgentError.unavailable}
            let relative=".gemini/antigravity-cli/antigravity-oauth-token"
            let auth=home.appending(path:relative)
            guard fm.fileExists(atPath:auth.path),auth.resolvingSymlinksInPath().path==auth.path else { throw AgentError.authorization }
            let local=temp.appending(path:relative)
            try fm.createDirectory(at:local.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.createSymbolicLink(at:local,withDestinationURL:auth)
            env["HOME"]=temp.path
            let profile = """
            (version 1)
            (allow default)
            (deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp"))
            (allow file-read-metadata)
            (deny file-write*)
            (allow file-read* (literal (param "BIN")) (literal (param "AUTH")))
            (allow file-read* file-write* (subpath (param "TEMP")) (literal "/dev/null"))
            (deny process-exec)
            (allow process-exec (literal (param "BIN")))
            """
            let settings = #"{"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)"]},"toolPermission":"request-review"}"#
            proc.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
            proc.arguments=["-D","BIN="+bin.path,"-D","AUTH="+auth.path,"-D","TEMP="+temp.path,"-p",profile,bin.path,
                            "--log-file",temp.appending(path:"run.log").path,"--settings",settings,"--disable-slash-commands",
                            "--input-format","stream-json","--output-format","stream-json","--model","gemini-4-carbon-high","--effort","high"]
            input=try JSONSerialization.data(withJSONObject:["event":"user","message":["content":prompt]] as SourceJSON)
            input.append(10)
        }
        proc.currentDirectoryURL=cwd
        proc.environment=env
        proc.standardInput=stdin;proc.standardOutput=stdout;proc.standardError=FileHandle.nullDevice
        let reader=stdout.fileHandleForReading, writer=stdin.fileHandleForWriting
        guard fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1) != -1,fcntl(writer.fileDescriptor,F_SETFL,O_NONBLOCK) != -1,
              fcntl(reader.fileDescriptor,F_SETFL,O_NONBLOCK) != -1 else { throw AgentError.launch }
        try Task.checkCancellation()
        try proc.run()
        defer {
            if proc.isRunning {kill(proc.processIdentifier,SIGKILL)}
            try? reader.close();try? writer.close()
        }
        let raw=try await withTaskCancellationHandler {
            try await AgentRunner().pump(process:proc,input:input,access:.assistant,writer:writer,readFD:reader.fileDescriptor)
        } onCancel: {
            if proc.isRunning {kill(proc.processIdentifier,SIGKILL)}
        }
        if self == .claude {return raw}
        for line in raw.split(separator:"\n").reversed() {
            if let frame=try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? SourceJSON,
               frame["event"] as? String=="result",let result=frame["result"] as? SourceJSON,
               result["status"] as? String=="SUCCESS",let text=result["response"] as? String,!text.trimmed.isEmpty {return text}
        }
        throw AgentError.failed
    }
}
