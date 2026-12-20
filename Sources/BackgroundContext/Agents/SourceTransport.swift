import Foundation
import Darwin
import CryptoKit
import Security

typealias SourceJSON = [String:Any]

/// One short-lived, sequential JSON-RPC connection per explicit import.
/// No arbitrary executable, environment, project directory, or shell from MCP settings.
final class SourceTransport {
    enum Provider { case figma, plaud }
    private let process = Process(), input = Pipe(), output = Pipe()
    private let provider: Provider
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path:"bc-source-\(UUID())")
    private var buffer = Data(), nextID = 0, received = 0
    private var deadline = ContinuousClock.now.advanced(by:.seconds(60))

    init(_ provider:Provider, mode:ProcessingMode) throws {
        guard mode == .online else { throw AgentError.offline }
        self.provider = provider
        let fm = FileManager.default
        var env = ["HOME":fm.homeDirectoryForCurrentUser.path,"TMPDIR":directory.path+"/",
                   "PATH":"/usr/bin:/bin:/usr/sbin:/sbin","NO_COLOR":"1","DO_NOT_TRACK":"1"]
        switch provider {
        case .figma:
            guard let cli = LocalAgent.codex.executable, Self.signed(cli,id:"codex",team:"2DC432GLL2") else {
                throw UIError("Потрібен підписаний OpenAI Codex CLI. Оновіть Codex або ChatGPT для Mac.")
            }
            env["CODEX_HOME"] = directory.path
            process.executableURL = cli
            var args = ["app-server","--listen","stdio://","-c",#"mcp_servers.figma.url="https://mcp.figma.com/mcp""#,
                        "-c",#"mcp_servers.figma.enabled_tools=["get_metadata","get_screenshot"]"#,
                        "-c",#"mcp_oauth_credentials_store="keyring""#,"-c",#"web_search="disabled""#,
                        "-c","analytics.enabled=false","-c","mcp_optional_startup_grace_ms=0",
                        "-c","mcp_servers.figma.startup_timeout_sec=20"]
            for feature in ["apps","hooks","plugins","memories","shell_snapshot","shell_tool","multi_agent"] {
                args += ["--disable",feature]
            }
            process.arguments = args
        case .plaud:
            let (node,script) = try Self.plaudInstallation()
            process.executableURL = node
            process.arguments = ["--disable-sigusr1",script.path]
            env["PLAUD_WRITE_TOOLS_ENABLED"] = "false"
            env["PLAUD_TELEMETRY_DISABLED"] = "1"
        }
        process.environment = env
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writeFD = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writeFD,F_SETNOSIGPIPE,1) != -1, fcntl(writeFD,F_SETFL,O_NONBLOCK) != -1,
              fcntl(output.fileHandleForReading.fileDescriptor,F_SETFL,O_NONBLOCK) != -1 else { throw AgentError.launch }
        try Task.checkCancellation()
        try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do { try process.run() }
        catch { try? fm.removeItem(at:directory); throw AgentError.launch }
    }

    static func signed(_ url:URL,id:String,team:String) -> Bool {
        var code:SecStaticCode?, req:SecRequirement?
        let rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString,[],&req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code,.noNetworkAccess,req) == errSecSuccess
    }

    private static func plaudInstallation() throws -> (URL,URL) {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        func children(_ url:URL) -> [URL] {
            (try? fm.contentsOfDirectory(at:url,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        }
        let versions = children(home.appending(path:".nvm/versions/node")).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending
        }
        let nodes = versions.map { $0.appending(path:"bin/node") } + [URL(fileURLWithPath:"/usr/local/bin/node")]
        guard let node = nodes.map({$0.resolvingSymlinksInPath()}).first(where:{ signed($0,id:"node",team:"HX7739G8FX") }) else {
            throw UIError("Для PLAUD потрібен офіційний Node.js для Mac.")
        }
        // Pin the bundled JS of @plaud-ai/mcp 0.3.20. Never run npx or auto-install a package.
        for cache in children(home.appending(path:".npm/_npx")) {
            let dist = cache.appending(path:"node_modules/@plaud-ai/mcp/dist")
            let files = children(dist).filter { $0.pathExtension == "js" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard files.count == 16, dist.resolvingSymlinksInPath().path == dist.path else { continue }
            var digest = SHA256()
            for file in files {
                guard let meta = try? file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
                      meta.isRegularFile == true, (meta.fileSize ?? .max) <= 2_000_000,
                      file.resolvingSymlinksInPath().path == file.path, let bytes = try? Data(contentsOf:file) else { break }
                digest.update(data:Data(("dist/" + file.lastPathComponent + "\0").utf8))
                digest.update(data:bytes)
            }
            if digest.finalize().map({String(format:"%02x",$0)}).joined() == "f9d271770c9a8851283ec13590cabcad881e7d7b0e7e053d3eb7540bbc7190df" {
                return (node,dist.appending(path:"index.js"))
            }
        }
        throw UIError("Потрібна перевірена версія @plaud-ai/mcp 0.3.20 у кеші npx. Інструкція є в Agents.md.")
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        for _ in 0..<10 where process.isRunning { usleep(5_000) }
        if process.isRunning { kill(process.processIdentifier,SIGKILL) }
        try? output.fileHandleForReading.close()
        try? FileManager.default.removeItem(at:directory)
    }

    private func check() throws {
        try Task.checkCancellation()
        guard .now < deadline else { throw UIError("Сервер MCP не відповів вчасно. Повторіть спробу.") }
    }

    private func write(_ message:SourceJSON) async throws {
        var data = try JSONSerialization.data(withJSONObject:message)
        data.append(10)
        guard data.count <= 32_768 else { throw AgentError.tooLarge }
        var offset = 0
        while offset < data.count {
            try check()
            let n = data.withUnsafeBytes { Darwin.write(input.fileHandleForWriting.fileDescriptor,
                                                       $0.baseAddress!.advanced(by:offset),data.count-offset) }
            if n > 0 { offset += n }
            else if n < 0 && (errno == EINTR || errno == EAGAIN) { try await Task.sleep(for:.milliseconds(10)) }
            else { throw AgentError.connection }
        }
    }

    private func next() async throws -> SourceJSON {
        var bytes = [UInt8](repeating:0,count:65_536)
        var scan = buffer.startIndex
        while true {
            try check()
            if let end = buffer[scan...].firstIndex(of:10) {
                guard let msg = try? JSONSerialization.jsonObject(with:buffer[..<end]) as? SourceJSON else { throw AgentError.invalidResponse }
                buffer.removeSubrange(...end)
                // Neither source may elicit secrets, approvals, tools, or sampling from the host.
                if msg["method"] != nil, let id = msg["id"] {
                    try await write(["jsonrpc":"2.0","id":id,"error":["code":-32601,"message":"Unsupported request"]])
                    scan = buffer.startIndex
                    continue
                }
                return msg
            }
            scan = buffer.endIndex
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor,&bytes,bytes.count)
            if n > 0 {
                received += n
                guard received <= 16_777_216 else { throw AgentError.tooLarge }
                buffer.append(contentsOf:bytes.prefix(n))
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for:.milliseconds(25)) }
            else { throw AgentError.connection }
        }
    }

    func initialize() async throws {
        let info = ["name":"background_context","title":"Background Context","version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.7.1"]
        if provider == .figma {
            _ = try await request("initialize",["clientInfo":info,"capabilities":["experimentalApi":true]])
            try await write(["method":"initialized","params":SourceJSON()])
        } else {
            _ = try await request("initialize",["protocolVersion":"2025-11-25","capabilities":SourceJSON(),"clientInfo":info])
            try await write(["jsonrpc":"2.0","method":"notifications/initialized","params":SourceJSON()])
        }
    }

    func request(_ method:String,_ params:SourceJSON) async throws -> SourceJSON {
        nextID += 1
        var msg:SourceJSON = ["method":method,"params":params,"id":nextID]
        if provider == .plaud { msg["jsonrpc"] = "2.0" }
        try await write(msg)
        while true {
            let reply = try await next()
            guard reply["id"] as? Int == nextID else { continue }
            guard let value = reply["result"] as? SourceJSON else { throw AgentError.connection }
            return value
        }
    }

    func waitForLogin(_ id:String) async throws {
        deadline = .now.advanced(by:.seconds(185))
        while true {
            let event = try await next()
            guard event["method"] as? String == "mcpServer/oauthLogin/completed",
                  let p = event["params"] as? SourceJSON, p["name"] as? String == "figma",
                  p["loginId"] as? String == id else { continue }
            guard p["success"] as? Bool == true else { throw UIError("Вхід у Figma не завершено.") }
            return
        }
    }
}
