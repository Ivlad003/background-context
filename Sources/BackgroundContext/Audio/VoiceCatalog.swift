import Foundation

/// Only display metadata and validated capabilities are persisted. No credentials, search terms,
/// model weights, health checks, or settings go into the catalog.
struct VoiceCatalog: Codable, Equatable, Sendable {
    var fetchedAt = Date()
    var transcription: [CatalogModel]
    var analysis: [CatalogModel]
    var speech: [CatalogModel]

    func rows(_ role:CatalogRole) -> [CatalogModel] {
        switch role {
        case .stt: return transcription.filter(\.isCurrent)
        case .analysis: return analysis.filter(\.isCurrent)
        case .tts, .voice: return speech.filter(\.isCurrent)
        }
    }
    func find(_ role:CatalogRole,_ id:String) -> CatalogModel? {
        let candidates:[CatalogModel]
        switch role {
        case .stt:candidates=transcription
        case .analysis:candidates=analysis
        case .tts,.voice:candidates=speech
        }
        return candidates.first { $0.id == id && $0.isCurrent }
    }
    func require(_ role:CatalogRole,_ settings:AudioSettings) throws -> CatalogModel {
        let id = (role == .voice ? CatalogRole.tts : role).current(settings)
        guard let result = find(role,id) else {
            throw VoiceIssue("Моделі немає в каталозі. Відкрийте «Голос», оновіть список або виберіть іншу модель.")
        }
        if role == .voice || role == .tts {
            guard result.voices.contains(settings.ttsVoice) else {
                throw VoiceIssue("Збережений голос недоступний для цієї моделі. Виберіть голос у налаштуваннях.")
            }
        }
        return result
    }
    /// Commit a TTS pair in one step, so cancellation can't overwrite either half of a working pair.
    func selecting(_ role:CatalogRole, id:String, voice:String? = nil, in current: AudioSettings) throws -> AudioSettings {
        var next = current
        switch role {
        case .analysis: next.analysisModel = id
        case .stt: next.sttModel = id
        case .tts:
            next.ttsModel = id
            if let voice { next.ttsVoice = voice }
        case .voice: next.ttsVoice = id
        }
        _ = try require(role,next)
        return next
    }

    static let bundled: VoiceCatalog = {
        #if SWIFT_PACKAGE
        let resources = Bundle.module
        #else
        let resources = Bundle.main
        #endif
        if let url = resources.url(forResource:"VoiceCatalog",withExtension:"json"),let value = load(url) { return value }
        return VoiceCatalog(fetchedAt:.distantPast,transcription:[],analysis:[],speech:[])
    }()

    private func validated() throws -> VoiceCatalog {
        for (role,rows) in [(CatalogRole.stt,transcription),(.analysis,analysis),(.tts,speech)] {
            guard (1...5000).contains(rows.count), Set(rows.map(\.id)).count == rows.count else { throw VoiceIssue.invalidReply }
            for row in rows {
                guard row.validID, row.providers.count < 256, row.providers.allSatisfy(CatalogModel.labelOK),
                      row.voices.count <= 5000, row.voices.allSatisfy(CatalogModel.labelOK),
                      row.expires.map({ $0.range(of:#"\A\d{4}-\d{2}-\d{2}\z"#,options:.regularExpression) != nil }) ?? true,
                      ["max_tokens","max_completion_tokens"].contains(row.tokenLimit) else { throw VoiceIssue.invalidReply }
                switch role {
                case .stt: guard row.format == "json" && row.voices.isEmpty else { throw VoiceIssue.invalidReply }
                case .analysis: guard row.format.isEmpty && row.voices.isEmpty else { throw VoiceIssue.invalidReply }
                case .tts,.voice:
                    guard !row.voices.isEmpty, Set(row.voices).count == row.voices.count,
                          row.format == (row.id.hasPrefix("google/gemini-") ? "wav" : "mp3")
                    else { throw VoiceIssue.invalidReply }
                }
            }
        }
        return self
    }

    static func load(_ file: URL) -> VoiceCatalog? {
        guard let meta = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true,
              let size = meta.fileSize, size < 8_000_000,
              let bytes = try? Data(contentsOf:file), let catalog = try? JSONDecoder().decode(Self.self,from:bytes),
              catalog.fetchedAt <= Date().addingTimeInterval(86_400) else { return nil }
        return try? catalog.validated()
    }
    func save(_ file:URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let bytes = try encoder.encode(validated())
        guard bytes.count < 8_000_000 else { throw VoiceIssue.invalidReply }
        try bytes.write(to:file,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }

    enum Endpoints: String, CaseIterable {
        case recognition = "https://openrouter.ai/api/v1/audio/transcriptions/models"
        case chat = "https://openrouter.ai/api/v1/models"
        case speech = "https://openrouter.ai/api/v1/audio/speech/models"
    }
    typealias Transport = @Sendable (URLRequest) async throws -> Data
    static func download(mode:ProcessingMode, send:@escaping Transport = { try await VoiceNetwork.send($0) }) async throws -> VoiceCatalog {
        guard mode == .online else { throw VoiceIssue("Каталог OpenRouter недоступний у локальному режимі.") }
        @Sendable func get(_ endpoint:Endpoints) async throws -> Data {
            try Task.checkCancellation()
            var request = URLRequest(url:URL(string:endpoint.rawValue)!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
            request.httpMethod = "GET"
            request.setValue("application/json",forHTTPHeaderField:"Accept")
            let result = try await send(request)
            try Task.checkCancellation()
            guard !result.isEmpty, result.count <= 12_000_000 else { throw VoiceIssue.invalidReply }
            return result
        }
        async let audio = get(.recognition)
        async let text = get(.chat)
        async let tts = get(.speech)
        let data = try await (audio,text,tts)
        try Task.checkCancellation()
        func sorted(_ items:[CatalogModel]) -> [CatalogModel] {
            items.filter(\.validID).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let snapshot = try VoiceCatalog(transcription:sorted(AudioCatalog.parse(data.0,role:.stt)),
                                        analysis:sorted(AnalysisCatalog.parse(data.1)),
                                        speech:sorted(AudioCatalog.parse(data.2,role:.tts)))
        try Task.checkCancellation()
        return try snapshot.validated()
    }
}
