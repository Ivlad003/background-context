import Foundation
import Darwin

/// A synchronous, per-batch policy. Read directory metadata and ignore rules
/// before any document content. Callers must still use O_NOFOLLOW_ANY at open.
enum ContextFilter {
    private static let excluded: Set<String> = [
        "node_modules", "bower_components", "jspm_packages", "web_modules", "pnpm-store", "yarn-cache",
        "vendor", "vendors", "third_party", "third-party", "external_dependencies", "dependencies",
        "site-packages", "dist-packages", "__pycache__", "venv", "virtualenv", "env", "eggs",
        "pods", "carthage", "deriveddata", "sourcepackages", "checkouts", "xcuserdata", "swiftpm",
        "build", "builds", "dist", "target", "out", "coverage", "artifacts", "generated", "gen",
        "cache", "caches", "logs", "backup", "backups", "archives", "obj", "gradle-cache",
        "keys", "certs", "certificates", "keychains", "credentials", "secrets", "keystore", "auth.json",
        "id_ed25519", "id_ecdsa", "id_rsa", "id_dsa", "netrc", "npmrc"
    ]
    private static let sensitive = ["credential", "password", "passwd", "secret", "privatekey", "private-key",
        "private_key", "apikey", "api-key", "api_key", "auth_token", "access_token", "access-token",
        "service-account", "service_account", "keychain", "keystore", "cookie", "transcript", ".min."]
    private static let extensions: Set<String> = ["key", "pem", "p12", "pfx", "crt", "cer", "der", "jks",
        "kdbx", "p8", "mobileprovision", "gpg", "asc", "env", "log", "sqlite", "db", "bak"]
    static func excludedName(_ name: String) -> Bool {
        let n = name.lowercased()
        if n.isEmpty || n.hasPrefix(".") || excluded.contains(n) || n.hasSuffix(".egg-info")
            || n.hasSuffix(".dist-info") || n.hasPrefix("cmake-build-") { return true }
        if let dot = n.lastIndex(of: "."), extensions.contains(String(n[n.index(after: dot)...])) { return true }
        return n.hasPrefix("token.") || n.hasPrefix("tokens.") || n.hasPrefix("id_rsa.")
            || n.hasPrefix("id_ed25519.") || sensitive.contains(where: n.contains)
    }

    private enum Failure: Error { case unsafe }
    private static func path(_ url: URL) -> String? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        let path = url.path
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("//"),
              !path.contains("/../"), !path.hasSuffix("/.."), !path.contains("/./"), !path.hasSuffix("/.") else { return nil }
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }
    private static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    private static func attributes(_ path: String) throws -> stat? {
        var attrs = stat()
        if lstat(path, &attrs) == 0 { return attrs }
        guard errno == ENOENT else { throw Failure.unsafe }
        return nil
    }

    /// Resolve a repository by the existence of its marker only. Never parse
    /// .git/config, .git submodule pointers or worktree settings from the project.
    private static func anchor(_ root: String) throws -> String {
        guard root != "/", let physical = realpath(root, nil) else { throw Failure.unsafe }
        defer { free(physical) }
        guard String(cString: physical) == root,
              let info = try attributes(root), info.st_mode & S_IFMT == S_IFDIR,
              (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        else { throw Failure.unsafe }
        var directory = root, anchor = root
        let home = NSHomeDirectory()
        // A nested repository inside a dependency is still a dependency.
        // Inspect names independently of where the Git rules start.
        let relative = root.hasPrefix(home + "/") ? String(root.dropFirst(home.count)) : root
        guard !relative.split(separator: "/").contains(where: { excludedName(String($0)) }) else { throw Failure.unsafe }
        while directory != "/" && directory != home && directory != "/Users" && directory != "/Volumes" {
            if try attributes(directory + "/.git") != nil { return directory }
            if try attributes(directory + "/.gitignore") != nil { anchor = directory }
            if directory == "/private/tmp" || directory == "/private/var/folders" { break }
            directory = parent(directory)
        }
        return anchor
    }

    private static func snapshot(_ file: String) throws -> Data? {
        guard let meta = try attributes(file) else { return nil }
        guard meta.st_mode & S_IFMT == S_IFREG, meta.st_nlink == 1, meta.st_size <= 1_048_576,
              meta.st_flags & UInt32(SF_DATALESS) == 0 else { throw Failure.unsafe }
        let fd = Darwin.open(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unsafe }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var check = stat()
        guard fstat(fd, &check) == 0, check.st_ino == meta.st_ino, check.st_dev == meta.st_dev,
              check.st_nlink == 1, check.st_mode & S_IFMT == S_IFREG else { throw Failure.unsafe }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        guard data.count == meta.st_size, !data.contains(0), fstat(fd, &check) == 0,
              check.st_ctimespec.tv_sec == meta.st_ctimespec.tv_sec, check.st_ctimespec.tv_nsec == meta.st_ctimespec.tv_nsec
        else { throw Failure.unsafe }
        return data
    }

    static func allowed(_ urls: [URL], root: URL) -> Set<String> {
        guard !Task.isCancelled, !urls.isEmpty, let root = path(root), let base = try? anchor(root) else { return [] }
        var directories = [String: Bool](), rules = [String: Data](), total = 0
        func inspect(_ directory: String) -> Bool {
            if let result = directories[directory] { return result }
            directories[directory] = false
            if directory != base {
                guard directory.hasPrefix(base + "/"),
                      let leaf = directory.lastIndex(of: "/"), !excludedName(String(directory[directory.index(after: leaf)...])),
                      inspect(parent(directory)) else { return false }
            }
            guard let info = try? attributes(directory), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
            do {
                if let data = try snapshot(directory + "/.gitignore"), !data.isEmpty {
                    total += data.count
                    guard total <= 8_388_608 else { return false }
                    rules[String(directory.dropFirst(base.count))] = data
                }
            } catch { return false }
            directories[directory] = true
            return true
        }
        guard inspect(root) else { return [] }
        var candidates = [String: String]()
        candidates.reserveCapacity(urls.count)
        for item in urls {
            if Task.isCancelled { return [] }
            guard let file = path(item), file == root || file.hasPrefix(root + "/"),
                  !excludedName(item.lastPathComponent), file == root || inspect(parent(file)),
                  let info = try? attributes(file), info.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            if directory {
                guard inspect(file) else { continue }
            } else if info.st_mode & S_IFMT != S_IFREG || info.st_nlink != 1 { continue }
            // ./ protects a literal leading colon without invoking Git pathspec magic.
            let relative = file == base ? "." : "." + String(file.dropFirst(base.count)) + (directory ? "/" : "")
            candidates[relative] = item.path
        }
        guard !Task.isCancelled, total <= 8_388_608 else { return [] }
        if rules.isEmpty || candidates.isEmpty { return Set(candidates.values) }
        do {
            let volume = try URL(fileURLWithPath: root).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            guard let caseSensitive = volume.volumeSupportsCaseSensitiveNames else { return [] }
            let denied = try ignored(Array(candidates.keys), rules: rules, caseSensitive: caseSensitive)
            // A rule inside the root cannot ignore the root itself.
            return Set(candidates.compactMap { $0.key != "." && denied.contains($0.key) ? nil : $0.value })
        } catch { return [] }
    }

    private static func ignored(_ paths: [String], rules: [String: Data], caseSensitive: Bool) throws -> Set<String> {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("bc-ignore-\(UUID())")
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let meta = temp.appendingPathComponent("meta")
        let tree = temp.appendingPathComponent("tree")
        for dir in [meta.appendingPathComponent("objects"), meta.appendingPathComponent("refs"), tree] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/isolated\n".utf8).write(to: meta.appendingPathComponent("HEAD"))
        for (directory, data) in rules {
            guard !Task.isCancelled else { throw Failure.unsafe }
            let subdir = URL(fileURLWithPath: tree.path + directory)
            try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
            try data.write(to: subdir.appendingPathComponent(".gitignore"), options: .withoutOverwriting)
        }
        var input = Data()
        for p in paths {
            input.append(contentsOf: p.utf8)
            input.append(0)
            guard input.count <= 32_000_000 else { throw Failure.unsafe }
        }
        let process = Process(), writePipe = Pipe(), readPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = tree
        process.arguments = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                             "-c", "core.ignorecase=" + (caseSensitive ? "false" : "true"),
                             "-c", "core.excludesFile=/dev/null", "-c", "core.precomposeunicode=false",
                             "check-ignore", "--no-index", "-z", "--stdin"]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": temp.path, "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_DIR": meta.path, "GIT_WORK_TREE": tree.path, "LC_ALL": "C"]
        process.standardInput = writePipe
        process.standardOutput = readPipe
        process.standardError = readPipe // Diagnostics fail the strict NUL/path checks below.
        let writer = writePipe.fileHandleForWriting, reader = readPipe.fileHandleForReading
        let outFD = writer.fileDescriptor, inFD = reader.fileDescriptor
        guard fcntl(outFD, F_SETNOSIGPIPE, 1) != -1, fcntl(outFD, F_SETFL, O_NONBLOCK) != -1,
              fcntl(inFD, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.unsafe }
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? writer.close()
            try? reader.close()
        }
        var sent = 0, output = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while true {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { throw Failure.unsafe }
            var transferred = false
            if sent < input.count {
                let n = input.withUnsafeBytes { Darwin.write(outFD, $0.baseAddress!.advanced(by: sent), min(input.count - sent, 65_536)) }
                if n > 0 { transferred = true; sent += n }
                else if errno != EAGAIN && errno != EINTR { throw Failure.unsafe }
                if sent == input.count { try writer.close() }
            }
            let count = Darwin.read(inFD, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(count))
                guard output.count <= input.count else { throw Failure.unsafe }
            } else if count == 0 && !process.isRunning { break }
            else if count < 0 && errno != EINTR && errno != EAGAIN { throw Failure.unsafe }
            else if !transferred { usleep(500) }
        }
        guard sent == input.count, process.terminationReason == .exit else { throw Failure.unsafe }
        if process.terminationStatus == 1 && output.isEmpty { return [] }
        guard process.terminationStatus == 0, output.last == 0 else { throw Failure.unsafe }
        let denied = Set(output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        guard denied.isSubset(of: Set(paths)) else { throw Failure.unsafe }
        return denied
    }
}
