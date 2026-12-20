import Foundation
import Testing
@testable import BackgroundContext

struct OllamaListTests {
    private final class Server {
        var requests = [URLRequest]()
        var inspected = [String]()
        var status = #"{"cloud":{"disabled":true}}"#
        var tags = #"{"models":[]}"#
        var metadata = [String: String]()
        var cancelled = false

        var provider: VoiceProvider {
            VoiceProvider(loadKey: {
                Issue.record("Local metadata must not access Keychain")
                throw VoiceIssue.missingKey
            }, send: { request in
                self.requests.append(request)
                #expect(request.url?.scheme == "http")
                #expect(request.url?.host == "127.0.0.1")
                #expect(request.url?.port == 11434)
                #expect(request.url?.query == nil)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                switch request.url?.path {
                case "/api/status", "/api/tags":
                    #expect(request.httpMethod == "GET")
                    #expect(request.httpBody == nil)
                    return Data((request.url?.path == "/api/status" ? self.status : self.tags).utf8)
                case "/api/show":
                    #expect(request.httpMethod == "POST")
                    let body = try #require(request.httpBody)
                    let fields = try JSONDecoder().decode([String: String].self, from: body)
                    let name = try #require(fields["model"])
                    #expect(fields.count == 1)
                    self.inspected.append(name)
                    if self.cancelled { throw CancellationError() }
                    guard let json = self.metadata[name] else { throw VoiceIssue.invalidReply }
                    return Data(json.utf8)
                default:
                    Issue.record("Unexpected request during model discovery")
                    throw VoiceIssue.invalidReply
                }
            })
        }
    }

    private let chat = #"{"details":{"format":"gguf"},"model_info":{"general.architecture":"gemma4"},"capabilities":["completion","vision","thinking"]}"#
    private let embedding = #"{"details":{"format":"gguf"},"model_info":{"general.architecture":"bert"},"capabilities":["embedding"]}"#

    @Test func onlyInstalledVerifiedChatModelsAreAdvertised() async throws {
        let server = Server()
        server.tags = """
        {"models":[
          {"name":"team/Qwen-3:Q4_K_M","model":"team/Qwen-3:Q4_K_M"},
          {"name":"team/Qwen-3:Q4_K_M"},
          {"model":"gemma4:latest"},
          {"name":"embedding"},
          {"name":"voice","capabilities":["speech"]},
          {"name":"no-capabilities"},
          {"name":"metadata-only"},
          {"name":"bad-format"},
          {"name":"cloudlike:cloud"},
          {"name":"alias","remote_host":"https://example.invalid"},
          {"name":"bad-label","model":"other:cloud"},
          {"name":"upstream"},
          {"name":"gone"}
        ]}
        """
        server.metadata = [
            "team/Qwen-3:Q4_K_M": chat,
            "gemma4:latest": #"{"details":{"format":"safetensors"},"model_info":{"architecture":"x"},"capabilities":["completion"]}"#,
            "embedding": embedding,
            "no-capabilities": #"{"details":{"format":"gguf"},"model_info":{"architecture":"x"}}"#,
            "metadata-only": #"{"details":{"format":"gguf"},"capabilities":["completion"]}"#,
            "bad-format": #"{"details":{"format":"unknown"},"model_info":{"x":1},"capabilities":["completion"]}"#,
            "upstream": #"{"remote_model":"upstream","details":{"format":"gguf"},"model_info":{"x":1},"capabilities":["completion"]}"#
        ]
        let names = try await server.provider.installedOllamaModels()
        #expect(names == ["gemma4:latest", "team/Qwen-3:Q4_K_M"])
        #expect(server.requests.prefix(2).map { $0.url?.path } == ["/api/status", "/api/tags"])
        #expect(server.inspected == ["team/Qwen-3:Q4_K_M","gemma4:latest","embedding","no-capabilities",
                                     "metadata-only","bad-format","upstream","gone"])
    }

    @Test func disabledCloudMustBeAnExplicitBooleanBeforeListing() async {
        for status in ["{}", #"{"cloud":{"disabled":false}}"#, #"{"cloud":{"disabled":1}}"#,
                       #"{"cloud":{"disabled":"true"}}"#] {
            let server = Server()
            server.status = status
            await #expect(throws: VoiceIssue.self) { _ = try await server.provider.installedOllamaModels() }
            #expect(server.requests.map { $0.url?.path } == ["/api/status"])
        }
    }

    @Test func manualAndListedModelsRejectUnsafeIdentifiersAndNonChatModels() async throws {
        let unsafe = ["", "/model", "../model", "team/../model", "https://host/model", "team//model",
                      "model:cloud", "model:4b-CLOUD", "host:123/a", "model\n", "x?url=external", "a/b/c/d"]
        let server = Server()
        for name in unsafe {
            await #expect(throws: VoiceIssue.self) { try await server.provider.checkLocalModel(name) }
        }
        #expect(server.requests.isEmpty)
        let tags = try JSONSerialization.data(withJSONObject: ["models": unsafe.map { ["name": $0] }])
        server.tags = String(decoding: tags, as: UTF8.self)
        let list = try await server.provider.installedOllamaModels()
        #expect(list.isEmpty)
        #expect(server.inspected.isEmpty)
        server.metadata["team/embed"] = embedding
        await #expect(throws: VoiceIssue.self) { try await server.provider.checkLocalModel("team/embed") }
        server.metadata["hf.co/example/model-GGUF:Q4_K_M"] = chat
        try await server.provider.checkLocalModel("hf.co/example/model-GGUF:Q4_K_M")
        #expect(server.inspected == ["team/embed", "hf.co/example/model-GGUF:Q4_K_M"])
    }

    @Test func distinguishEmptyCatalogUnavailableMetadataAndCancellation() async throws {
        let server = Server()
        let names = try await server.provider.installedOllamaModels()
        #expect(names.isEmpty)
        server.tags = "{}"
        await #expect(throws: VoiceIssue.self) { _ = try await server.provider.installedOllamaModels() }
        server.tags = #"{"models":[{"name":"unavailable"}]}"#
        await #expect(throws: VoiceIssue.self) { _ = try await server.provider.installedOllamaModels() }
        server.cancelled = true
        await #expect(throws: CancellationError.self) { _ = try await server.provider.installedOllamaModels() }
    }
}
