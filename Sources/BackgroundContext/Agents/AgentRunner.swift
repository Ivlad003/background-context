import Foundation
import Darwin

/// The CLI receives the task over stdin only. Assistant runs in a disposable
/// workspace, with neither the project path nor project permissions in its profile.
struct AgentRunner {
    static func profile(access: AccessMode, agent: LocalAgent) -> String {
        var rules = """
        (version 1)
        (allow default)
        (deny process-fork)
        (deny process-exec)
        (allow process-exec (literal (param "BIN")))
        (deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp"))
        (allow file-read-metadata)
        (deny file-write*)
        (allow file-read* (literal (param "BIN")))
        (allow file-read* file-write* (subpath (param "TEMP")) (literal "/dev/null"))
        """
        if access == .executor {
            rules += "\n(allow file-read* file-write* (subpath (param \"PROJECT\")))"
            // Do not load or modify project-controlled MCP, settings or hooks.
            rules += """

            (deny file-read* file-write*
              (regex #"/[.](git|codex|cursor|claude|mcp[.]json|env|ssh|npmrc|aws|gnupg|kube|netrc)([./]|$)")
              (regex #"/(credentials[.]json|id_rsa|id_ed25519|secrets[.]json)$")
              (regex #"[.](p12|pfx|pem|key|mobileprovision)$"))
            """
        }
        switch agent {
        case .codex:
            rules += """

            (allow file-read* (literal (string-append (param "HOME") "/.codex/auth.json")))
            (allow file-read* file-write* (literal (string-append (param "HOME") "/.codex/auth.json.lock"))
             (literal (string-append (param "HOME") "/.codex/auth.lock")))
            """
        case .claude:
            rules += "\n(allow file-read* (literal (string-append (param \"HOME\") \"/.claude.json\")))"
        case .antigravity, .cli: break
        case .kiro:
            // Access only Kiro's own sign-in database. Never inherit agent hooks or workspace settings.
            rules += """

            (allow file-read* file-write*
              (literal (string-append (param "HOME") "/Library/Application Support/kiro-cli/data.sqlite3"))
              (literal (string-append (param "HOME") "/Library/Application Support/kiro-cli/data.sqlite3-wal"))
              (literal (string-append (param "HOME") "/Library/Application Support/kiro-cli/data.sqlite3-shm")))
            """
        case .cursor:
            rules += "\n(allow file-read* (subpath (param \"RUNTIME\")))"
        }
        return rules
    }

    func run(binary: URL, arguments: [String], agent: LocalAgent, root: URL?,
             access: AccessMode, input: Data, cursorKey: String? = nil) async throws -> String {
        try Task.checkCancellation()
        let files = FileManager.default
        guard let resolved = realpath(files.temporaryDirectory.path, nil) else { throw AgentError.launch }
        defer { free(resolved) }
        // A shorter private HOME also keeps Cursor IPC inside this sandbox.
        let temp = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("bc-\(UUID().uuidString.prefix(12))")
        let home = files.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        var project = temp
        if access == .executor {
            guard let root, root.isFileURL, let resolvedRoot = realpath(root.path, nil) else { throw AgentError.permission }
            defer { free(resolvedRoot) }
            project = URL(fileURLWithPath: String(cString: resolvedRoot))
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: project.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  project.pathComponents.count >= 4, project.path != home.path, !project.path.hasPrefix(home.path + "/."),
                  !project.path.hasPrefix(home.path + "/Library/") else { throw AgentError.permission }
        }
        do {
            try files.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw AgentError.launch }
        defer { try? files.removeItem(at: temp) }

        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let cwd = project
        process.currentDirectoryURL = cwd
        process.arguments = [
            "-D", "BIN=\(binary.path)", "-D", "RUNTIME=\(binary.deletingLastPathComponent().path)",
            "-D", "HOME=\(home.path)", "-D", "TEMP=\(temp.path)", "-D", "PROJECT=\(cwd.path)",
            "-p", Self.profile(access: access, agent: agent), binary.path
        ] + arguments
        // No inherited keys, shell startup variables, proxy overrides, or agent injection.
        var environment = ["HOME": agent == .cursor ? temp.path : home.path,
                           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "TMPDIR": temp.path + "/",
                           "TERM": "dumb", "NO_COLOR": "1", "USER": NSUserName()]
        switch agent {
        case .codex:
            // The in-process app server needs a writable CODEX_HOME even with
            // --ephemeral. Link only its existing sign-in and lock. Never copy
            // credentials or grant write access to the user's Codex directory.
            if access == .assistant {
                let isolated = temp.appendingPathComponent(".codex", isDirectory:true)
                try files.createDirectory(at:isolated,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                for name in ["auth.json", "auth.json.lock"] {
                    let target = home.appendingPathComponent(".codex").appendingPathComponent(name)
                    try files.createSymbolicLink(at:isolated.appendingPathComponent(name), withDestinationURL:target)
                }
                environment["CODEX_HOME"] = isolated.path
            }
            environment["CODEX_SQLITE_HOME"] = temp.path
            environment["CODEX_LOG_DIR"] = temp.path
        case .claude:
            environment["CLAUDE_CODE_TMPDIR"]=temp.path
            environment["DISABLE_AUTOUPDATER"] = "1"
            environment["DISABLE_TELEMETRY"] = "1"
        case .antigravity: throw AgentError.invalidConfig
        case .cli:
            environment["HOME"]=temp.path
            environment["CFFIXED_USER_HOME"]=temp.path
        case .kiro:
            environment["HOME"]=temp.path
            environment["KIRO_API_KEY"]=cursorKey
            environment["CFFIXED_USER_HOME"]=temp.path
            let relative="Library/Application Support/kiro-cli"
            let directory=temp.appending(path:relative)
            try files.createDirectory(at:directory,withIntermediateDirectories:true)
            let original=home.appending(path:relative).appending(path:"data.sqlite3")
            if cursorKey==nil && files.fileExists(atPath:original.path) && original.resolvingSymlinksInPath().path==original.path {
                try files.createSymbolicLink(at:directory.appending(path:"data.sqlite3"),withDestinationURL:original)
            }
        case .cursor:
            environment["CURSOR_INVOKED_AS"] = "cursor-agent"
            environment["CURSOR_API_KEY"] = cursorKey
        }
        process.environment = environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting, reader = stdout.fileHandleForReading
        let writeFD = writer.fileDescriptor, readFD = reader.fileDescriptor
        guard fcntl(writeFD, F_SETNOSIGPIPE, 1) != -1, fcntl(writeFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(readFD, F_SETFL, O_NONBLOCK) != -1 else { throw AgentError.launch }

        try Task.checkCancellation()
        do { try process.run() } catch { throw AgentError.launch }
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? writer.close()
            try? reader.close()
        }

        // Cancel synchronously, including from applicationWillTerminate.
        return try await withTaskCancellationHandler {
            let answer = try await pump(process: process, input: input, access: access, writer: writer, readFD: readFD)
            if let cursorKey, !cursorKey.isEmpty {
                return answer.replacingOccurrences(of: cursorKey, with: "[приховано]")
            }
            return answer
        } onCancel: {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    // Pump both directions without blocking even if a CLI never consumes stdin.
    func pump(process: Process, input: Data, access: AccessMode, writer: FileHandle,
                      readFD: Int32) async throws -> String {
        let writeFD = writer.fileDescriptor
        let deadline = ContinuousClock.now.advanced(by: .seconds(access == .executor ? 600 : 120))
        var written = 0, closed = false, output = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw AgentError.timeout }
            if !closed {
                if written < input.count {
                    let count = input.withUnsafeBytes { raw in
                        Darwin.write(writeFD, raw.baseAddress!.advanced(by: written), min(input.count - written, 8192))
                    }
                    if count > 0 { written += count }
                    else if count < 0 && errno != EAGAIN && errno != EINTR { throw AgentError.failed }
                }
                if written == input.count {
                    try? writer.close()
                    closed = true
                }
            }
            let count = Darwin.read(readFD, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(count))
                guard output.count <= 1_048_576 else { throw AgentError.tooLarge }
                continue
            }
            if count < 0 && errno != EAGAIN && errno != EINTR { throw AgentError.failed }
            if !process.isRunning && count == 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        let answer = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !answer.isEmpty else { throw AgentError.failed }
        return answer
    }
}
