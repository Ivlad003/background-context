import Foundation

/// Compatibility with the app's non-streaming, single user-message analysis request.
/// The catalog declares endpoints and token parameters, but not per-provider acceptance
/// of user messages, stream=false or the data-collection restriction. No trial generation.
enum AnalysisCatalog {
    private typealias Record = [String: Any]

    static func parse(_ data: Data) throws -> [CatalogModel] {
        try parse(data, asOf: Date())
    }

    static func parse(_ data: Data, asOf instant: Date) throws -> [CatalogModel] {
        guard data.count <= 16_777_216,
              let payload = try JSONSerialization.jsonObject(with: data) as? Record,
              let rows = payload["data"] as? [Any], rows.count <= 20_000 else {
            throw VoiceIssue.invalidReply
        }
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.calendar = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)
        utc.dateFormat = "yyyy-MM-dd"
        utc.isLenient = false

        var seen = Set<String>()
        var models = [CatalogModel]()
        for case let row as Record in rows {
            guard let id = row["id"] as? String,
                  !id.contains(":") || id.hasSuffix(":free") || id.hasSuffix(":tee"),
                  let name = (row["name"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: " ")),
                  CatalogModel(id: id, name: name).validID,
                  let endpoints = row["endpoints"] as? [String], endpoints.contains("/api/v1/chat/completions"),
                  let architecture = row["architecture"] as? Record,
                  let inputs = architecture["input_modalities"] as? [String], inputs.contains("text"),
                  architecture["output_modalities"] as? [String] == ["text"],
                  let parameters = row["supported_parameters"] as? [String],
                  let limit = ["max_tokens", "max_completion_tokens"].first(where: parameters.contains),
                  compatible(row, id: id, name: name) else { continue }

            // expiration_date identifies the UTC day the model stops being offered.
            // Preserve future dates for cache revalidation. Reject unparseable dates.
            var expires: String?
            if let raw = row["expiration_date"], !(raw is NSNull) {
                guard let value = raw as? String, value.utf8.count == 10, let expiry = utc.date(from: value),
                      utc.string(from: expiry) == value, instant < expiry else { continue }
                expires = value
            }
            guard seen.insert(id).inserted else { continue }
            models.append(CatalogModel(id: id, name: name, tokenLimit: limit, expires: expires))
        }
        guard !models.isEmpty else { throw VoiceIssue.invalidReply }
        return models.sorted {
            let a = $0.name.lowercased(), b = $1.name.lowercased()
            return a == b ? $0.id < $1.id : a < b
        }
    }

    private static func compatible(_ row: Record, id: String, name: String) -> Bool {
        if let alias = row["alias_target"], !(alias is NSNull) { return false }
        let rejectedFlags = ["deprecated", "is_deprecated", "is_disabled", "stream_only", "requires_stream", "requires_streaming",
                             "requires_tools", "requires_web_search", "auto_web_search", "is_router", "is_agent"]
        if rejectedFlags.contains(where: { row[$0] as? Bool == true }) { return false }
        if let roles = row["supported_roles"] as? [String], !roles.contains("user") { return false }
        if let constraints = row["required_parameters"] as? [String],
           !Set(constraints).isSubset(of: ["model","messages","stream","max_tokens","max_completion_tokens"]) { return false }
        if let status = row["status"] as? String,
           ["deprecated", "retired", "disabled", "inactive", "offline"].contains(status.lowercased()) { return false }
        if let top = row["top_provider"] as? Record {
            if let cap = top["max_completion_tokens"] as? Int, cap < 1200 { return false }
            if let window = top["context_length"] as? Int, window <= 1200 { return false }
        }
        if let window = row["context_length"] as? Int, window <= 1200 { return false }

        // Optional tools or pricing.web_search describe capabilities of ordinary chat models.
        // Only defaults that would actually enable tools or search are disqualifying.
        if let defaults = row["default_parameters"] as? Record {
            for key in ["web_search", "web_search_options", "plugins", "tools", "search", "online"] {
                guard let value = defaults[key], !(value is NSNull) else { continue }
                if value as? Bool == false || (value as? [Any])?.isEmpty == true { continue }
                return false
            }
        }
        // Optional image/file/audio *input* does not rule out a text-only call. Exclude
        // purpose-specific products and model selectors even if they expose the chat route.
        let identity = [id, name, row["canonical_slug"] as? String ?? ""].joined(separator: " ").lowercased()
        guard !identity.hasPrefix("openrouter/"), !identity.hasPrefix("perplexity/"),
              !matches(disallowedProduct, identity) else { return false }
        let summary = String((row["description"] as? String ?? "").prefix(2000)).lowercased()
        return !matches(restrictedBehavior, summary)
    }

    private static func matches(_ expression: NSRegularExpression, _ value: String) -> Bool {
        expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    // Delimit on slug components so generic "agentic" capabilities or words like "researcher"
    // do not cause a substring match. Reject moving aliases and automatic route selection.
    private static let disallowedProduct = try! NSRegularExpression(pattern: "(?:^|[^a-z0-9])(?:" + [
        "auto|router|routing|latest|free-router|fusion|switchyard|pareto|bodybuilder|online|web|internet|search|sonar",
        "deepsearch|websearch|research|browse|browser|agent|agents|agentic|multiagent|fugu|orchestrator|ui-tars|computer-use",
        "tts|stt|speech|audio|transcribe|whisper|voxtral|image|images|video|vision|vl|omni|ocr|pixtral|realtime",
        "embed|embedding|embeddings|rerank|reranker|classify|classifier|classification|safety|safeguard|guard|moderation",
        "extract|extraction|summarize|summarizer|schematron|translate|translation|mt2|roleplay|rp|customtools|toolcall|apply",
        "code|coder|codex|codestral|morph|legal|cyber|mythos|deprecated|retired|contributor|batch|completion-only"
    ].joined(separator: "|") + ")(?:$|[^a-z0-9])")

    private static let restrictedBehavior = try! NSRegularExpression(pattern: [
        #"web[- ](?:search|grounded)|search[- ](?:grounded|enabled|engine)|browses the (?:web|internet)|real.time search"#,
        #"automatically (?:search|browse|route)|multi.agent orchestration|multi.model (?:router|system)|model router"#,
        #"(?:searches|queries) the (?:internet|web)|built.in search|internet access|is an? (?:ai |autonomous )?agent\b"#,
        #"always (?:calls|uses) (?:external )?tools|code generation model|speech.to.text|content safety classification"#,
        #"streaming[- ]only|requires streaming|only supports streaming|requires (?:the )?(?:prompt|tools|images|audio|video)"#,
        #"deprecated|retired model|no longer available|data to improve|may be retained and used"#,
        #"role.?play|creative writing model|storytelling system|translation model|extraction model|apply model|code.patching"#,
        #"coding.optimized|agentic coding model|specialized (?:reasoning|coding) model|built for agents that call tools"#,
        #"embodied reasoning|visual reasoning model|vision.language (?:agent|model)|multimodal agent foundation"#
    ].joined(separator: "|"))
}
