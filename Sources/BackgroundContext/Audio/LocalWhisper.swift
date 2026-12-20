import Foundation
import Darwin

/// Local-only helper. No command string, temporary files, inherited secrets or downloadable model names.
final class LocalWhisper: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    static func arguments(settings: AudioSettings, language: AnswerLanguage) throws -> [String] {
        let executable = settings.whisperPath
        let invalid = VoiceIssue("Установіть whisper.cpp через Homebrew і виберіть його whisper-cli.")
        guard let prefix = ["/opt/homebrew", "/usr/local"].first(where: {
            executable == $0 + "/bin/whisper-cli"
        }) else { throw invalid }
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        let cellar = prefix + "/Cellar/whisper.cpp/"
        guard resolved.hasPrefix(cellar),
              String(resolved.dropFirst(cellar.count)).range(
                of: #"^[A-Za-z0-9._-]+/bin/whisper-cli$"#, options: .regularExpression) != nil,
              FileManager.default.isExecutableFile(atPath: resolved),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else { throw invalid }
        let model = (LocalModels.effective(settings.whisperModel,language:language) as NSString).expandingTildeInPath
        let absent = VoiceIssue("Виберіть локальний файл багатомовної моделі Whisper ggml-*.bin.")
        guard model.hasPrefix("/"), !model.hasPrefix("//"), !model.contains("\0"),
              !model.contains(".en."), !model.contains(".en-") else { throw absent }
        let url = URL(fileURLWithPath: model).resolvingSymlinksInPath()
        guard url.pathExtension == "bin", url.lastPathComponent.hasPrefix("ggml-"),
              let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .fileSizeKey]),
              metadata.isRegularFile == true, metadata.volumeIsLocal == true, (metadata.fileSize ?? 0) > 10_000_000
        else { throw absent }
        guard let file = try? FileHandle(forReadingFrom: url) else { throw absent }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 8), head.count == 8,
              head.prefix(4) == Data("lmgg".utf8) else { throw absent }
        let vocabulary = head.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard (51_865...51_866).contains(vocabulary) else { throw absent }
        // Homebrew ggml loads the Metal plug-in eagerly, even with -ng. Without
        // disk cache this recompiles GPU kernels for every short phrase.
        let policy = #"""
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (deny process-fork)
        (deny file-read* (regex #"/libggml-metal[^/]*$"))
        """#
        return ["-p", policy,
                resolved, "-m", url.path, "-f", "-", "-l", language == .ukrainian ? "uk" : "en",
                "-ng", "-t", "3", "-np", "-nt", "-sns", "-otxt", "-of", "-"]
    }

    static func run(wav: Data, settings: AudioSettings, language: AnswerLanguage) async throws -> String {
        try Task.checkCancellation()
        let args = try arguments(settings: settings, language: language)
        let job = LocalWhisper()
        return try await withTaskCancellationHandler {
            let result: Result<String, Error> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result { try job.execute(wav, args: args) })
                }
            }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            job.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.terminate() }
    }

    private func execute(_ wav: Data, args: [String]) throws -> String {
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = args
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let problem = VoiceIssue("Whisper не розпізнав звук. Перевірте whisper-cli та модель.")
        try lock.withLock {
            if cancelled { throw CancellationError() }
            do { try process.run() } catch { throw problem }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in self?.cancel() }
        // whisper-cli reads stdin fully before inference. It emits text only after EOF.
        let wrote = (try? writer.write(contentsOf: wav)) != nil
        try? writer.close()
        let data: Data
        do {
            data = try output.fileHandleForReading.readToEnd() ?? Data()
        } catch {
            cancel()
            throw problem
        }
        process.waitUntilExit()
        guard wrote, process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { throw problem }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
