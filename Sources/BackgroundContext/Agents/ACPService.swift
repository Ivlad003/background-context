import Darwin
import Foundation
import Security

enum ACPAdapter: String, Codable, CaseIterable, Identifiable, Sendable {
    case cursor
    var id: String { rawValue }
    var title: String { "Cursor · ACP" }
    var supportsAssistant: Bool { false }
    var unavailableReason: String? {
        guard LocalAgent.cursor.isInstalled, installedNode != nil else {
            return "Потрібен офіційний Cursor CLI із комплектним Node.js та системний sandbox-exec."
        }
        return nil
    }

    // No imported command or project-owned node_modules. The executable must
    // belong to a recognized user installation of the versioned Cursor CLI.
    private var installedNode: URL? {
        let files = FileManager.default
        guard let node = LocalAgent.cursor.executable, node.lastPathComponent == "node" else { return nil }
        let runtime = node.deletingLastPathComponent()
        let home = files.homeDirectoryForCurrentUser.path
        let locations = [home + "/.local/share/cursor-agent/versions",
                         home + "/Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/share/cursor-agent/versions"]
        let versions = runtime.deletingLastPathComponent()
        guard locations.contains(versions.path),
              runtime.lastPathComponent.range(of: #"^\d{4}\.\d{2}\.\d{2}-[a-f0-9]{6,40}$"#, options: .regularExpression) != nil
        else { return nil }
        for file in [versions, runtime, node, runtime.appendingPathComponent("index.js")] {
            guard let attrs = try? files.attributesOfItem(atPath: file.path),
                  let owner = attrs[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid(),
                  let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o022 == 0,
                  let type = attrs[.type] as? FileAttributeType,
                  type == ((file == versions || file == runtime) ? .typeDirectory : .typeRegular),
                  file.resolvingSymlinksInPath().path == file.path else { return nil }
        }
        return node
    }

    func verifiedNode() throws -> URL {
        guard let node = installedNode else { throw ACPFailure.untrusted }
        var code: SecStaticCode?, requirement: SecRequirement?
        let identity = #"anchor apple generic and identifier "node" and certificate leaf[subject.OU] = "HX7739G8FX""#
        guard SecStaticCodeCreateWithPath(node as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, .noNetworkAccess, requirement) == errSecSuccess
        else { throw ACPFailure.untrusted }
        return node
    }
}

actor ACPService {
    private var active: ACPProcess?

    /// Probe protocol support only. No key lookup, provider calls, session or prompt.
    func handshake(adapter: ACPAdapter, mode: ProcessingMode) async throws -> String {
        guard mode == .online else { throw AgentError.offline }
        guard active == nil else { throw ACPFailure.busy }
        return try await perform(adapter: adapter, root: nil, prompt: nil, key: nil, onUpdate: { _ in })
    }

    func run(_ prompt: String, adapter: ACPAdapter, root: URL, mode: ProcessingMode,
             access: AccessMode, confirmed: Bool, onUpdate: @escaping @Sendable (String) -> Void) async throws -> String {
        guard mode == .online else { throw AgentError.offline }
        guard access == .executor else { throw AgentError.executorOnly }
        guard confirmed else { throw AgentError.confirmation }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentError.empty }
        guard prompt.utf8.count <= 256_000 else { throw AgentError.tooLarge }
        guard active == nil else { throw ACPFailure.busy }
        try Task.checkCancellation()
        guard let key = try AgentService.cursorAPIKey() else { throw AgentError.cursorKey }
        return try await perform(adapter: adapter, root: root, prompt: prompt, key: key, onUpdate: onUpdate)
    }

    func cancel() { active?.interrupt() }
    func close() { cancel() }

    private func perform(adapter: ACPAdapter, root: URL?, prompt: String?, key: String?,
                         onUpdate: @escaping @Sendable (String) -> Void) async throws -> String {
        try Task.checkCancellation()
        let binary = try adapter.verifiedNode()
        let peer = try ACPProcess(binary: binary, root: root, key: key)
        active = peer
        defer { peer.finish(); active = nil }
        onUpdate("ACP · Перевіряю з’єднання")
        return try await withTaskCancellationHandler {
            var turn = ACPTurn(cwd: peer.cwd, prompt: prompt, allowEdits: root != nil)
            defer { if turn.phase != .finished { peer.interrupt() } }
            var pending = try turn.initialize(), offset = 0, inbox = Data()
            var count = 0, events = 0
            var deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while turn.phase != .finished {
                try Task.checkCancellation()
                guard !peer.interrupted else { throw CancellationError() }
                guard ContinuousClock.now < deadline else { throw AgentError.timeout }
                let beforeWrite = offset
                if offset < pending.count {
                    offset += try peer.write(pending, from: offset, cancel: turn.cancelFrame)
                }
                let bytes = try peer.read()
                count += bytes.count
                guard count <= 8_388_608 else { throw AgentError.tooLarge }
                inbox.append(bytes)
                while let newline = inbox.firstIndex(of: 10), turn.phase != .finished {
                    let line = Data(inbox[..<newline])
                    inbox.removeSubrange(...newline)
                    if line.isEmpty || line == Data([13]) { continue }
                    events += 1
                    guard events <= 32_768 else { throw AgentError.tooLarge }
                    try Task.checkCancellation()
                    let phase = turn.phase, progress = turn.progress
                    if let reply = try turn.accept(line) {
                        pending = Data(pending.dropFirst(offset))
                        offset = 0
                        pending.append(reply)
                        guard pending.count <= 2_097_152 else { throw AgentError.tooLarge }
                    }
                    if phase != turn.phase {
                        deadline = ContinuousClock.now.advanced(by: .seconds(turn.phase == .prompt ? 600 : 30))
                    }
                    if progress != turn.progress && !turn.progress.isEmpty { onUpdate(turn.progress) }
                }
                guard inbox.count <= 1_048_576 else { throw AgentError.tooLarge }
                if bytes.isEmpty && (beforeWrite == offset || offset >= pending.count) && turn.phase != .finished {
                    try await Task.sleep(for: .milliseconds(12))
                } else {
                    await Task.yield()
                }
            }
            try Task.checkCancellation()
            guard !peer.interrupted else { throw CancellationError() }
            var answer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if let key { answer = answer.replacingOccurrences(of: key, with: "[приховано]") }
            return answer
        } onCancel: { peer.interrupt() }
    }
}

/// IO is driven by ACPService. Only interrupt() may run concurrently; its FD
/// write is serialized so a cancellation never splices into an unfinished frame.
private final class ACPProcess: @unchecked Sendable {
    let cwd: String
    private let temporary: URL
    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe()
    private let lock = NSLock()
    private var stopped = false
    private var cancellation: Data?
    var interrupted: Bool { lock.withLock { stopped } }

    init(binary: URL, root: URL?, key: String?) throws {
        let fm = FileManager.default
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else { throw AgentError.launch }
        defer { free(temp) }
        // Keep HOME/.cursor below the CLI's 83-byte Unix socket directory limit.
        // Longer names make Cursor try to write a shared /tmp/.cursor instead.
        temporary = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent("bc-\(UUID().uuidString.prefix(12))")
        let home = fm.homeDirectoryForCurrentUser.path
        if let root {
            guard key != nil, root.isFileURL, let path = realpath(root.path, nil) else { throw AgentError.permission }
            defer { free(path) }
            cwd = String(cString: path)
            var directory: ObjCBool = false
            guard fm.fileExists(atPath: cwd, isDirectory: &directory), directory.boolValue,
                  root.standardizedFileURL.path == cwd, root.pathComponents.count >= 4, cwd != home,
                  !cwd.hasPrefix(home + "/."), !cwd.hasPrefix(home + "/Library/"),
                  !binary.path.hasPrefix(cwd + "/"), !temporary.path.hasPrefix(cwd + "/") else {
                throw AgentError.permission
            }
        } else {
            guard key == nil else { throw AgentError.permission }
            cwd = temporary.path
        }
        let runtime = binary.deletingLastPathComponent()
        var profile = AgentRunner.profile(access: root == nil ? .assistant : .executor, agent: .cursor)
        profile += "\n(deny mach-lookup (global-name \"com.apple.securityd\") (global-name \"com.apple.securityd.xpc\"))"
        if root == nil { profile += "\n(deny network*)" }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "BIN=\(binary.path)", "-D", "RUNTIME=\(runtime.path)", "-D", "HOME=\(temporary.path)",
                             "-D", "TEMP=\(temporary.path)", "-D", "PROJECT=\(cwd)", "-p", profile, binary.path,
                             "--disable-sigusr1", "--use-system-ca", runtime.appendingPathComponent("index.js").path, "acp"]
        // Do not bootstrap Cursor from a project-controlled working directory.
        process.currentDirectoryURL = temporary
        var env = ["HOME": temporary.path, "TMPDIR": temporary.path + "/", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "LANG": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1", "CURSOR_INVOKED_AS": "cursor-agent",
                   "AGENT_CLI_CREDENTIAL_STORE": "memory"]
        env["CURSOR_API_KEY"] = key
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1, fcntl(writer, F_SETFL, O_NONBLOCK) != -1,
              fcntl(stdout.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else { throw AgentError.launch }
        try Task.checkCancellation()
        do { try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw AgentError.launch }
        do { try process.run() }
        catch { try? fm.removeItem(at: temporary); throw AgentError.launch }
    }

    func write(_ bytes: Data, from offset: Int, cancel: Data?) throws -> Int {
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            let count = bytes.withUnsafeBytes {
                Darwin.write(stdin.fileHandleForWriting.fileDescriptor, $0.baseAddress!.advanced(by: offset),
                             min(bytes.count - offset, 16_384))
            }
            if count < 0 {
                if errno == EAGAIN || errno == EINTR { return 0 }
                throw ACPFailure.interrupted
            }
            cancellation = offset + count == bytes.count ? cancel : nil
            return count
        }
    }

    func read() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let n = Darwin.read(stdout.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
        if n > 0 { return Data(buffer.prefix(n)) }
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return Data() }
        if interrupted { throw CancellationError() }
        throw ACPFailure.interrupted
    }

    func interrupt() {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            if let frame = cancellation {
                _ = frame.withUnsafeBytes { Darwin.write(stdin.fileHandleForWriting.fileDescriptor, $0.baseAddress!, $0.count) }
            }
            try? stdin.fileHandleForWriting.close()
            if cancellation == nil, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func finish() {
        let cancelling = lock.withLock {
            stopped = true
            try? stdin.fileHandleForWriting.close()
            return cancellation != nil
        }
        if cancelling && process.isRunning { usleep(40_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? stdout.fileHandleForReading.close()
        try? FileManager.default.removeItem(at: temporary)
    }
}
