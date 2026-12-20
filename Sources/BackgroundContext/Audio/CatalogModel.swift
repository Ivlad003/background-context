import Foundation

struct CatalogModel: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var providers: [String] = []
    var voices: [String] = []
    var format: String = ""
    var tokenLimit: String = "max_tokens"
    var expires: String? = nil

    func matches(_ query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator:\.isWhitespace)
        if words.isEmpty { return true }
        let haystack = ([name,id] + providers).joined(separator:" ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }
    var isCurrent: Bool {
        guard let expires else { return true }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT:0)
        return expires > formatter.string(from:Date())
    }
    static func labelOK(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 240 && text.rangeOfCharacter(from:.controlCharacters) == nil &&
            !text.contains(where: \.isNewline) && text == text.trimmingCharacters(in:.whitespaces)
    }
    var validID: Bool {
        Self.labelOK(name) && id.utf8.count <= 160 && !id.contains("..") &&
        id.range(of:#"\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9._-]*(?::[A-Za-z0-9_-]+)?\z"#,options:.regularExpression) != nil &&
        !id.lowercased().hasSuffix(":online")
    }
}

enum CatalogRole: String, CaseIterable, Sendable {
    case stt = "Розпізнавання"
    case analysis = "Аналіз"
    case tts = "Озвучення"
    case voice = "Голос"
    func current(_ settings: AudioSettings) -> String {
        switch self {
        case .stt: return settings.sttModel
        case .analysis: return settings.analysisModel
        case .tts: return settings.ttsModel
        case .voice: return settings.ttsVoice
        }
    }
}

/// Read individual endpoint capabilities. Merging voices and codecs across endpoints
/// independently could create a combination that no actual endpoint supports.
enum AudioCatalog {
    static func parse(_ data:Data, role:CatalogRole) throws -> [CatalogModel] {
        typealias Row = [String:Any]
        guard role == .stt || role == .tts,
              let response = try JSONSerialization.jsonObject(with:data) as? Row,
              let rows = response["data"] as? [Row], (1...5000).contains(rows.count)
        else { throw VoiceIssue.invalidReply }
        func parameters(_ row:Row) -> Row? {
            let input = role == .stt ? "audio" : "text"
            let output = role == .stt ? "transcription" : "speech"
            guard let inputs = row["input_modalities"] as? [Row],
                  let source = inputs.first(where: { $0["type"] as? String == input }),
                  source["turns"] as? String != "required",
                  let outputs = row["output_modalities"] as? [Row],
                  let target = outputs.first(where: { $0["type"] as? String == output })
            else { return nil }
            return target["supported_parameters"] as? Row
        }
        func values(_ parameters:Row,_ name:String) -> Set<String> {
            guard let field = parameters[name] as? Row, field["type"] as? String == "enum",
                  let list = field["values"] as? [String], list.count <= 5000 else { return [] }
            return Set(list.filter(CatalogModel.labelOK))
        }
        var found = [CatalogModel](), seen = Set<String>()
        for row in rows {
            guard let id = row["id"] as? String,let name = row["name"] as? String,
                  let base = parameters(row),let endpoints = row["endpoints"] as? [Row], !endpoints.isEmpty,
                  endpoints.count < 128 else { continue }
            var item = CatalogModel(id:id,name:name)
            guard item.validID,seen.insert(id).inserted else { continue }
            let capabilities = endpoints.compactMap(parameters)
            guard capabilities.count == endpoints.count else { continue }
            let all = [base] + capabilities
            item.providers = Array(Set(endpoints.flatMap { endpoint in
                [endpoint["provider_name"] as? String,endpoint["provider_slug"] as? String].compactMap { $0 }.filter(CatalogModel.labelOK)
            })).sorted()
            if role == .stt {
                guard all.allSatisfy({ values($0,"response_format").contains("json") }) else { continue }
                item.format = "json"
            } else {
                let format = id.hasPrefix("google/gemini-") ? "wav" : "mp3"
                guard all.allSatisfy({ values($0,"response_format").contains(format) &&
                        values($0,"stream_format").contains("audio") }) else { continue }
                let common = capabilities.reduce(values(base,"voice")) { $0.intersection(values($1,"voice")) }
                guard !common.isEmpty else { continue }
                item.voices = common.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                item.format = format
            }
            found.append(item)
        }
        guard !found.isEmpty else { throw VoiceIssue.invalidReply }
        return found
    }
}
