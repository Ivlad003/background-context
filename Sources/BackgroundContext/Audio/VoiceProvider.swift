import Foundation

/// Disable redirects (including 307/308 replays), credentials, cookies, shared cache and system proxies.
final class VoiceNetwork: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let offline = request.url?.host == "127.0.0.1"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        configuration.timeoutIntervalForResource = offline ? 120 : 65
        let session = URLSession(configuration: configuration, delegate: VoiceNetwork(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw VoiceIssue(offline ? "Ollama не відповідає на 127.0.0.1:11434. Запустіть службу локально." :
                              "Немає з’єднання з OpenRouter. Перевірте мережу.")
        }
        guard let http = response as? HTTPURLResponse, response.url == request.url else {
            throw VoiceIssue.invalidReply
        }
        guard (200..<300).contains(http.statusCode) else {
            if offline && http.statusCode == 404 {
                throw VoiceIssue("Перевірте версію Ollama і наявність моделі через ollama list.")
            }
            let name = offline ? "Ollama" : "OpenRouter"
            // Provider bodies can echo the prompt, audio or authentication details.
            throw VoiceIssue("\(name) повернув HTTP \(http.statusCode). Перевірте доступ і вибрану модель.")
        }
        return data
    }
}

/// No caller-provided URLs, no automatic provider switching, no tools or search.
struct VoiceProvider {
    var loadKey: () throws -> String = RouterKey.load
    var send: (URLRequest) async throws -> Data = VoiceNetwork.send
    var catalog: VoiceCatalog = .bundled

    private enum Endpoint: String {
        case stt = "https://openrouter.ai/api/v1/audio/transcriptions"
        case chat = "https://openrouter.ai/api/v1/chat/completions"
        case speech = "https://openrouter.ai/api/v1/audio/speech"
        case status = "http://127.0.0.1:11434/api/status"
        case tags = "http://127.0.0.1:11434/api/tags"
        case model = "http://127.0.0.1:11434/api/show"
        case localChat = "http://127.0.0.1:11434/api/chat"
    }

    private func request(_ endpoint: Endpoint, _ json: [String: Any]? = nil) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: endpoint.rawValue)!)
        if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        switch endpoint {
        case .stt, .chat, .speech:
            let key = try loadKey()
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .status, .tags, .model, .localChat: break
        }
        try Task.checkCancellation()
        let data = try await send(request)
        try Task.checkCancellation()
        return data
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VoiceIssue.invalidReply
        }
        return value
    }

    func transcribe(_ wav: Data, mode: ProcessingMode, settings: AudioSettings,
                    language: AnswerLanguage) async throws -> String {
        switch mode {
        case .local:
            return try await LocalWhisper.run(wav: wav, settings: settings, language: language)
        case .online:
            let selection = try catalog.require(.stt,settings)
            let data = try await request(.stt, ["model": settings.sttModel, "response_format":selection.format,
                "input_audio": ["data": wav.base64EncodedString(), "format": "wav"],
                "language": language == .english ? "en" : "uk"])
            guard let text = try object(data)["text"] as? String else { throw VoiceIssue.invalidReply }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func synthesize(_ text: String, settings: AudioSettings) async throws -> Data {
        let selection = try catalog.require(.tts,settings)
        let audio = try await request(.speech, ["model": settings.ttsModel, "voice": settings.ttsVoice,
            "input": text, "response_format": selection.format, "stream_format":"audio"])
        guard audio.count >= 12, audio.count <= 32_000_000 else { throw VoiceIssue.invalidReply }
        let wav = audio.starts(with:"RIFF".utf8) && audio.dropFirst(8).starts(with:"WAVE".utf8)
        let frame = audio.prefix(2)
        let mp3 = audio.starts(with:"ID3".utf8) || (frame.first == 0xff && (frame.last! & 0xe0) == 0xe0)
        guard selection.format == "wav" ? wav : mp3 else {
            throw VoiceIssue("Отримано несумісний аудіоформат. Перевірте вибір моделі озвучення.")
        }
        return audio
    }

    private func safeOllamaName(_ model: String) -> Bool {
        // Plain name, namespace/name or registry/namespace/name, with an optional tag.
        // This value is always encoded in a JSON body, never used to construct a URL.
        model.utf8.count <= 256 && !model.contains("..") && !model.lowercased().contains("cloud")
            && model.range(of: #"\A(?:[A-Za-z0-9][A-Za-z0-9_.-]*/){0,2}[A-Za-z0-9][A-Za-z0-9_.-]*(?::[A-Za-z0-9][A-Za-z0-9_.-]*)?\z"#,
                           options: .regularExpression) != nil
    }

    private func requireOfflineOllama() async throws {
        let status = try await object(request(.status))
        guard let cloud = status["cloud"] as? [String: Any], let disabled = cloud["disabled"] as? NSNumber,
              CFGetTypeID(disabled) == CFBooleanGetTypeID(), disabled.boolValue else {
            throw VoiceIssue("Вимкніть хмару Ollama. Запустіть OLLAMA_NO_CLOUD=1 ollama serve.")
        }
    }

    private func localChatCandidate(_ metadata: [String: Any], requireCompletion: Bool) -> Bool {
        guard metadata["remote_model"] == nil, metadata["remote_host"] == nil else { return false }
        // Older servers can omit capabilities. Keep manual entry working, but
        // only advertise models whose /show response explicitly supports chat.
        if metadata["capabilities"] == nil { return !requireCompletion }
        return (metadata["capabilities"] as? [String])?.contains("completion") == true
    }

    private func hasLocalChatModel(_ model: String, requireCompletion: Bool) async throws -> Bool {
        let show = try await object(request(.model, ["model": model]))
        guard localChatCandidate(show, requireCompletion: requireCompletion),
              let info = show["model_info"] as? [String: Any], !info.isEmpty,
              let details = show["details"] as? [String: Any],
              let format = details["format"] as? String else { return false }
        return ["gguf", "safetensors"].contains(format.lowercased())
    }

    func checkLocalModel(_ model: String) async throws {
        let problem = VoiceIssue("Потрібна локальна чат-модель Ollama без хмарного маршруту.")
        guard safeOllamaName(model) else { throw problem }
        try await requireOfflineOllama()
        guard try await hasLocalChatModel(model, requireCompletion: false) else { throw problem }
    }

    /// Read only metadata. Never invoke inference or pull a model as part of discovery.
    func installedOllamaModels() async throws -> [String] {
        try await requireOfflineOllama()
        let tags = try await object(request(.tags))
        guard let models = tags["models"] as? [[String: Any]] else { throw VoiceIssue.invalidReply }
        var visited = Set<String>()
        var installed = [String]()
        var failed = 0
        for entry in models {
            try Task.checkCancellation()
            guard let name = (entry["name"] ?? entry["model"]) as? String,
                  safeOllamaName(name), entry["model"] == nil || entry["model"] as? String == name,
                  localChatCandidate(entry, requireCompletion: false),
                  visited.insert(name.lowercased()).inserted else { continue }
            do {
                if try await hasLocalChatModel(name, requireCompletion: true) { installed.append(name) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // A model may have been removed between /tags and /show.
                failed += 1
            }
        }
        if failed > 0 && failed == visited.count { throw VoiceIssue("Не вдалося перевірити моделі Ollama. Оновіть список.") }
        return installed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func analyze(_ prompt: String, mode: ProcessingMode, settings: AudioSettings, image: Data? = nil) async throws -> String {
        var messages: [[String:Any]] = [["role": "user", "content": prompt]]
        if let image {
            guard image.starts(with:[0xff,0xd8]), image.count <= 4_000_000 else { throw VoiceIssue("Перевірте розмір та формат кадру.") }
            let bytes = image.base64EncodedString()
            if mode == .online {
                messages[0]["content"] = [["type":"text","text":prompt],
                    ["type":"image_url","image_url":["url":"data:image/jpeg;base64," + bytes]]] as [[String:Any]]
            } else { messages[0]["images"] = [bytes] }
        }
        let message: [String: Any]?
        switch mode {
        case .online:
            let selection = try catalog.require(.analysis,settings)
            let json = try await object(request(.chat, [
                "model": settings.analysisModel, "messages": messages, "stream": false,
                selection.tokenLimit: 1200, "provider": ["data_collection": "deny"]
            ]))
            message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        case .local:
            try await checkLocalModel(settings.ollamaModel)
            let json = try await object(request(.localChat, [
                "model": settings.ollamaModel, "messages": messages, "stream": false,
                "think": false, "options": ["num_predict": 768]
            ]))
            guard json["remote_model"] == nil, json["remote_host"] == nil else { throw VoiceIssue.invalidReply }
            message = json["message"] as? [String: Any]
        }
        guard let text = (message?["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { throw VoiceIssue.invalidReply }
        return text
    }
}
