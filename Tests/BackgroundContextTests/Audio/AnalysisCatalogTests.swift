import Foundation
import Testing
@testable import BackgroundContext

struct AnalysisCatalogTests {
    typealias Record = [String: Any]
    private func row(_ id: String = "demo/chat", changes: Record = [:]) -> Record {
        let fields: Record = [
            "id": id, "name": "Example chat",
            "architecture": ["input_modalities": ["text"], "output_modalities": ["text"]],
            "endpoints": ["/api/v1/chat/completions"],
            "supported_parameters": ["max_tokens"]
        ]
        return fields.merging(changes) { _, replacement in replacement }
    }

    private func payload(_ rows: [Record]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": rows])
    }

    @Test func ordinaryChatAcceptsOptionalInputsAndChoosesTheRightTokenLimit() throws {
        let chat = row("openai/gpt-4.1-mini", changes: [
            "name": "OpenAI: GPT-4.1 Mini ",
            "architecture": ["input_modalities": ["image", "text", "file"], "output_modalities": ["text"]],
            "supported_parameters": ["max_completion_tokens", "max_tokens", "tools"],
            "expiration_date": "2027-01-14", "pricing": ["web_search": "0.01"]
        ])
        let mini = row("openai/gpt-5-mini", changes: [
            "name": "OpenAI: GPT-5 Mini", "supported_parameters": ["max_completion_tokens", "reasoning"],
            "reasoning": ["mandatory": true]
        ])
        let flash = row("google/gemini-3-flash-preview", changes: [
            "name": "Google: Gemini Flash",
            "architecture": ["input_modalities": ["text", "file", "audio", "video"], "output_modalities": ["text"]],
            "description": "A chat model for agentic workflows with optional tools."
        ])
        let models = try AnalysisCatalog.parse(payload([mini, chat, flash, chat]), asOf: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(models.map(\.id) == ["google/gemini-3-flash-preview", "openai/gpt-4.1-mini", "openai/gpt-5-mini"])
        #expect(models.map(\.tokenLimit) == ["max_tokens", "max_tokens", "max_completion_tokens"])
        #expect(models.first(where: { $0.id == "openai/gpt-4.1-mini" })?.expires == "2027-01-14")
        #expect(models.allSatisfy { $0.validID && $0.providers.isEmpty && $0.voices.isEmpty })
    }

    @Test func requiredRouteAndCapabilitiesFailClosed() throws {
        let changes: [Record] = [
            ["architecture": ["input_modalities": ["audio"], "output_modalities": ["text"]]],
            ["architecture": ["input_modalities": ["text"], "output_modalities": ["text","audio"]]],
            ["architecture": ["input_modalities": ["text"], "output_modalities": ["image"]]],
            ["architecture": ["modality": "text->text"]], ["endpoints": ["/api/v1/batches"]],
            ["endpoints": ["/api/v1/completions", "/api/v1/responses"]], ["endpoints": NSNull()],
            ["supported_parameters": ["tools", "max_output_tokens"]], ["supported_parameters": NSNull()],
            ["supported_roles": ["assistant"]], ["requires_stream": true], ["stream_only": true],
            ["required_parameters": ["response_format"]], ["top_provider": ["max_completion_tokens": 1199]],
            ["context_length": 1200], ["deprecated": true], ["status": "retired"],
            ["name": "bad\nname"], ["alias_target": ["slug": "demo/chat"]]
        ]
        let bad = changes.enumerated().map { row("demo/case-\($0.offset)", changes: $0.element) }
        let result = try AnalysisCatalog.parse(payload(bad + [row()]))
        #expect(result.map(\.id) == ["demo/chat"])
    }

    @Test func filtersWebSearchSelectorsAndSpecializedModels() throws {
        let unsafe = ["openrouter/auto", "openrouter/free", "perplexity/sonar", "demo/research",
                      "demo/router", "demo/chat:online", "demo/chat:batch", "~demo/chat-latest",
                      "demo/multi-agent", "demo/chat-websearch", "demo/vision-1", "demo/ocr-2",
                      "demo/transcribe", "demo/chat-codex", "demo/classifier", "demo/chat?search=1"]
        let bad = unsafe.map { row($0) } + [
            row("demo/e1", changes: ["default_parameters": ["web_search": true]]),
            row("demo/e2", changes: ["default_parameters": ["plugins": [["id": "web"]]]]),
            row("demo/e3", changes: ["description": "Automatically searches the web before answering."]),
            row("demo/e4", changes: ["auto_web_search": true]),
            row("demo/e5", changes: ["description": "A translation model for specialist texts."]),
            row("demo/e6", changes: ["canonical_slug": "demo/sonar-20300101"])
        ]
        #expect(try AnalysisCatalog.parse(payload(bad + [row()])).map(\.id) == ["demo/chat"])
    }

    @Test func expiryUsesUTCMidnightAndRejectsInvalidDates() throws {
        let data = try payload([row(), row("demo/expiring", changes: ["expiration_date": "2030-06-05"]),
                               row("demo/invalid", changes: ["expiration_date": "2030-02-30"]),
                               row("demo/unknown", changes: ["expiration_date": 0])])
        let deadline = try #require(ISO8601DateFormatter().date(from: "2030-06-05T00:00:00Z"))
        #expect(try AnalysisCatalog.parse(data, asOf: deadline.addingTimeInterval(-1)).count == 2)
        #expect(try AnalysisCatalog.parse(data, asOf: deadline).map(\.id) == ["demo/chat"])
    }

    @Test func malformedOrEmptyCatalogCannotReplaceWorkingChoices() {
        for raw in ["[]", "malformed", "{}", #"{"data":[]}"#, #"{"data":[{"id":"demo/chat"}]}"#] {
            #expect(throws: (any Error).self) { try AnalysisCatalog.parse(Data(raw.utf8)) }
        }
    }
}
