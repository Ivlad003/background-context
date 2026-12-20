import Foundation

enum AgentError: LocalizedError, Equatable {
    case offline, confirmation, unavailable, executorOnly, empty, timeout, tooLarge, launch, failed, cursorKey
    case invalidConfig, invalidEndpoint, permission, invalidResponse, authorization, connection, unknownTool, keychain, uncertain

    var errorDescription: String? {
        switch self {
        case .offline: "У локальному режимі CLI-агенти й MCP вимкнені. Використайте Ollama."
        case .confirmation: "Запуск потребує режиму Виконавця й окремого підтвердження."
        case .unavailable: "CLI агента або системний засіб ізоляції недоступний."
        case .executorOnly: "Для цього агента режим Помічника недоступний. Оберіть Codex або Claude Code."
        case .empty: "Вкажіть мету завдання."
        case .timeout: "Час очікування вичерпано. Перевірте зміни перед повторним запуском."
        case .tooLarge: "Перевищено обмеження на розмір даних."
        case .launch: "Не вдалося безпечно запустити CLI. Перевірте інсталяцію агента."
        case .failed: "Агент не повернув відповідь. Перевірте вхід у CLI, версію, доступи й зміни в проєкті."
        case .cursorKey: "Додайте ключ Cursor API для ізольованого запуску CLI."
        case .invalidConfig: "Не знайдено сумісного опису MCP у JSON, TOML чи YAML."
        case .invalidEndpoint: "Потрібна HTTPS-адреса MCP без облікових даних, параметрів та фрагмента. HTTP доступний лише для loopback."
        case .permission: "Спочатку перевірте MCP, увімкніть сервер і надайте потрібні права в проєкті."
        case .invalidResponse: "Некоректна або неповна відповідь MCP."
        case .authorization: "MCP не авторизовано. Перевірте токен і права робочого простору."
        case .connection: "Не вдалося підключитися до MCP. Перевірте адресу й мережу."
        case .unknownTool: "Сервер не пропонує потрібний інструмент. Перевірте сумісність із Multica і права токена."
        case .keychain: "Не вдалося отримати доступ до токена в Keychain."
        case .uncertain: "Сервер міг прийняти задачу. Звірте її в Multica до будь-якої повторної дії."
        }
    }
}

enum LocalAgent: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex, claude, kiro, antigravity, cursor, cli
    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .cursor: "Cursor CLI"
        case .kiro: "Kiro CLI"
        case .antigravity: "Antigravity CLI"
        case .cli: "Власний CLI"
        }
    }
    var supportsAssistant: Bool { self != .cursor }
    var canEditFiles: Bool { self == .codex || self == .claude || self == .cursor }
    var setup: URL? {
        let url:String
        switch self {
        case .codex: url="https://developers.openai.com/codex/cli/"
        case .claude: url="https://code.claude.com/docs/en/quickstart"
        case .kiro: url="https://kiro.dev/cli/"
        case .antigravity: url="https://antigravity.google/cli"
        case .cursor: url="https://cursor.com/cli"
        case .cli: return nil
        }
        return URL(string:url)
    }
    var isInstalled: Bool { executable != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") }

    // Finder-launched apps have a minimal PATH. Never resolve commands from the selected project.
    var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.volta/bin"]
        var paths: [String]
        switch self {
        case .codex:
            paths = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                     "/Applications/Codex.app/Contents/Resources/codex"] + dirs.map { $0 + "/codex" }
        case .claude: paths = dirs.map { $0 + "/claude" }
        case .antigravity: paths = dirs.map { $0 + "/agy" }
        case .kiro: paths = dirs.map { $0 + "/kiro-cli" } + ["/Applications/Kiro CLI.app/Contents/MacOS/kiro-cli"]
        case .cli: return CommandProfile.current?.binary
        case .cursor:
            paths = dirs.map { $0 + "/cursor-agent" } + [home + "/.local/bin/agent",
                home + "/Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/agent-cli/.local/bin/cursor-agent"]
        }
        for path in paths {
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            // Use Cursor's bundled runtime directly. Do not execute the launcher shell.
            if self == .cursor {
                let dir = url.deletingLastPathComponent()
                guard dir.path.contains("/cursor-agent/"), FileManager.default.isExecutableFile(atPath: dir.path + "/node"),
                      FileManager.default.fileExists(atPath: dir.path + "/index.js") else { continue }
                return dir.appendingPathComponent("node")
            }
            return url
        }
        return nil
    }

    func arguments(access: AccessMode, executable: URL) throws -> [String] {
        let writes = access == .executor
        guard writes || supportsAssistant else { throw AgentError.executorOnly }
        switch self {
        case .codex:
            var args = ["exec", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                        "--color", "never", "--sandbox", writes ? "workspace-write" : "read-only",
                        "-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"", "-c", "mcp_servers={}"]
            for feature in ["apps", "hooks", "plugins", "memories", "browser_use", "computer_use", "multi_agent",
                            "shell_snapshot", "shell_tool", "unified_exec", "skill_mcp_dependency_install"] {
                args += ["--disable", feature]
            }
            return args + ["-"]
        case .claude:
            return ["--print", "--restricted", "--safe-mode", "--strict-mcp-config", "--no-chrome",
                    "--no-session-persistence", "--permission-mode", writes ? "acceptEdits" : "dontAsk",
                    "--permission-prompts", "none", "--tools", writes ? "Read,Edit,Write,Glob,Grep" : "",
                    "--output-format", "text"]
        case .kiro:
            return ["chat","--v3","--no-interactive","--trust-tools=","--workspace-trust=untrusted","--output-format","text"]
        case .antigravity:
            throw AgentError.invalidConfig // Uses the separate signed stream-json adapter.
        case .cli: return []
        case .cursor:
            return ["--disable-sigusr1", "--use-system-ca", executable.deletingLastPathComponent().path + "/index.js",
                    "--print", "--sandbox", "enabled", "--output-format", "text"]
        }
    }
}

enum AgentService {
    static func recommend(_ goal: String) -> (agent: LocalAgent, reason: String) {
        let text = goal.lowercased()
        if ["summary", "explain", "draft", "document", "поясн", "чернет", "підсум", "документ"].contains(where: text.contains),
           LocalAgent.claude.isInstalled {
            return (.claude, "Claude Code підходить для пояснення, підсумку або текстової чернетки.")
        }
        if text.contains("cursor"), LocalAgent.cursor.isInstalled {
            return (.cursor, "У задачі прямо згадано Cursor. Потрібен режим Виконавця.")
        }
        if LocalAgent.codex.isInstalled { return (.codex, "Codex доступний для аналізу коду й підготовки змін.") }
        if let agent = LocalAgent.allCases.first(where: \.isInstalled) {
            return (agent, "\(agent.title) доступний на цьому Mac.")
        }
        return (.codex, "Встановіть CLI або оберіть опрацювання в застосунку.")
    }

    static func run(_ prompt: String, agent: LocalAgent, root: URL?, mode: ProcessingMode,
                    access: AccessMode, confirmed: Bool) async throws -> String {
        guard mode == .online else { throw AgentError.offline }
        guard access == .assistant || confirmed else { throw AgentError.confirmation }
        guard access == .executor || agent.supportsAssistant else { throw AgentError.executorOnly }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentError.empty }
        guard prompt.utf8.count <= 256_000 else { throw AgentError.tooLarge }
        guard let binary = agent.executable, agent.isInstalled else { throw AgentError.unavailable }
        if agent == .antigravity {return try await EvidenceAgent.antigravity.run(prompt,mode:mode)}
        // Claude Code's native Keychain sign-in is unavailable inside sandbox-exec.
        // Use the existing signed, tool-free reader only for chat. Never retry an edit outside the sandbox.
        if agent == .claude, access == .assistant {return try await EvidenceAgent.claude.run(prompt,mode:mode)}
        if agent == .kiro, !SourceTransport.signed(binary,id:"kiro-cli-chat",team:"94KV3E626L") {throw AgentError.unavailable}
        if agent == .cli {try CommandProfile.verify(binary)}
        let effective:AccessMode = agent.canEditFiles ? access : .assistant
        let arguments = try agent.arguments(access: effective, executable: binary)
        let key = agent == .cursor ? try cursorAPIKey() : agent == .kiro ? try kiroAPIKey() : nil
        if agent == .cursor && key == nil { throw AgentError.cursorKey }
        return try await AgentRunner().run(binary: binary, arguments: arguments, agent: agent, root: agent.canEditFiles ? root : nil,
                                           access: effective, input: Data(prompt.utf8), cursorKey: key)
    }
}
