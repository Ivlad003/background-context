import Foundation

/// The server's separate, read-only bc_webhooks stream. No paths, tool names,
/// desired workers or permissions are decoded from incoming content.
struct WebhookPage: Decodable {
    enum Action: String, Decodable { case task, context }

    struct Event: Decodable {
        let id: Int
        let source: String
        let eventID: String
        let action: Action
        let title: String?
        let text: String
        let created: String

        enum CodingKeys: String, CodingKey {
            case id, source, action, title, text, created
            case eventID = "event_id"
        }

        var label: String {
            let name = title?.trimmed ?? ""
            return "Zapier · " + eventID + (name.isEmpty ? "" : " · " + name)
        }

        func validate() throws {
            let clock = ISO8601DateFormatter()
            clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard source == "webhook", MCPClient.safeID(eventID), !MCPServer.sensitive(eventID),
                  created.utf8.count <= 40,
                  clock.date(from: created) != nil || ISO8601DateFormatter().date(from: created) != nil,
                  !text.trimmed.isEmpty, text.utf8.count <= 65_536, action != .task || text.count <= 1200,
                  (title?.count ?? 0) <= 256, title?.contains(where: \.isNewline) != true
            else { throw UIError("Zapier · перевірте формат і довжину події №\(id). Позицію читання збережено без змін.") }
            for field in [text, title ?? ""] {
                guard !field.contains("\0"), field == field.withoutSecrets, !ResearchText.sensitive(field) else {
                    throw UIError("Zapier · подія №\(id) містить захищені дані. Перевірте джерело. Позицію читання збережено без змін.")
                }
            }
        }
    }

    let project: String
    let events: [Event]

    func validate(_ inbox: WebhookInbox) throws {
        guard project == inbox.project, inbox.valid, events.count <= 5 else { throw AgentError.invalidResponse }
        for (offset, event) in events.enumerated() {
            guard event.id == inbox.webhookAfter + offset + 1 else { throw AgentError.invalidResponse }
            try event.validate()
        }
    }
}

struct WebhookMaterial: Identifiable, Codable, Equatable {
    var id = UUID()
    let label: String
    let text: String
}

/// The route belongs to exactly one profile, including while disconnected.
/// Keep its receipts separate from disposable material and draft cards.
struct WebhookInbox: Codable, Equatable {
    var serverID: UUID?
    var url: String
    let project: String
    var webhookAfter = 0
    var received = Set<String>()
    var materials = [WebhookMaterial]()

    static func validProject(_ name: String) -> Bool {
        MCPClient.safeID(name) && !MCPServer.sensitive(name)
    }
    var valid: Bool {
        Self.validProject(project) && webhookAfter >= 0 && webhookAfter <= Int.max - 5
    }
    private static func endpointKey(_ url: String) -> String {
        guard let parts = URLComponents(string: url), var host = parts.host?.lowercased() else { return url }
        if host.hasSuffix(".") { host.removeLast() }
        if ["localhost", "127.0.0.1", "[::1]"].contains(host) { host = "localhost" }
        let scheme = parts.scheme?.lowercased() ?? ""
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        let path = parts.path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        return "\(scheme)://\(host):\(port)/\(path)"
    }
    func matches(url: String, project: String) -> Bool {
        self.project == project && Self.endpointKey(self.url) == Self.endpointKey(url)
    }
}

extension Project {
    var activeWebhook: WebhookInbox? { webhookInboxes?.first { $0.serverID != nil } }
    var webhookMaterials: [WebhookMaterial] { (webhookInboxes ?? []).flatMap(\.materials) }
}

extension Assistant {
    func webhookTaken(url: String, project slug: String, excluding profile: UUID) -> Bool {
        prefs.projects.contains { other in
            other.id != profile && other.webhookInboxes?.contains(where: { $0.matches(url: url, project: slug) }) == true
        }
    }

    private func saveWebhooks(_ updated: Project) throws {
        guard project?.id == updated.id else { throw AgentError.permission }
        let before = prefs
        // prefs.didSet saves one atomic projects.json, including the cursor and receipts.
        editProject { $0 = updated }
        guard storageOK else {
            prefs = before
            throw UIError("Зміни Zapier не збережено. Перевірте доступ до локального сховища і повторіть дію.")
        }
    }

    func bindWebhooks(_ server: MCPServer, project slug: String, profile: UUID) {
        guard !locked, !busy, !isLocal, var p = project, p.id == profile, p.activeWebhook == nil,
              p.remote(server.id, url: server.url, write: false) == server, WebhookInbox.validProject(slug)
        else { notice = "Перевірте проєкт, сервер і дозвіл читання."; return }
        guard !webhookTaken(url: server.url, project: slug, excluding: profile) else {
            notice = "Ця скринька Zapier уже належить іншій папці. Введіть окремий project."
            return
        }
        var routes = p.webhookInboxes ?? []
        if let i = routes.firstIndex(where: { $0.matches(url: server.url, project: slug) }) {
            routes[i].serverID = server.id
            routes[i].url = server.url
        } else {
            routes.append(WebhookInbox(serverID: server.id, url: server.url, project: slug))
        }
        p.webhookInboxes = routes
        do {
            try saveWebhooks(p)
            notice = "Скриньку Zapier прив’язано. Для імпорту натисніть «Отримати із Zapier»."
        } catch { notice = error.localizedDescription }
    }

    func disconnectWebhooks(profile: UUID) {
        guard !locked, !busy, var p = project, p.id == profile,
              let i = p.webhookInboxes?.firstIndex(where: { $0.serverID != nil }) else { return }
        p.webhookInboxes?[i].serverID = nil
        do {
            try saveWebhooks(p)
            notice = "Zapier від’єднано. Локальні матеріали та позиція читання залишилися в проєкті."
        } catch { notice = error.localizedDescription }
    }

    private func webhookServer(_ inbox: WebhookInbox, profile: UUID) -> MCPServer? {
        guard !isLocal, !interfaceOnly, inbox.valid, let p = project, profile == p.id, p.activeWebhook == inbox,
              let id = inbox.serverID, !webhookTaken(url: inbox.url, project: inbox.project, excluding: profile)
        else { return nil }
        return p.remote(id, url: inbox.url, write: false)
    }

    func pullWebhooks(configuration: URLSessionConfiguration = .ephemeral, credential: (() throws -> String?)? = nil) {
        guard !busy, !locked, let p = project, let inbox = p.activeWebhook,
              let server = webhookServer(inbox, profile: p.id) else {
            notice = isLocal ? "Zapier доступний лише онлайн." : "Перевірте прив’язку Zapier, сервер та дозвіл читання."
            return
        }
        let token = session
        networkAction = true
        pending = Task { [weak self] in
            guard let self else { return }
            defer { self.networkAction = false }
            do {
                guard !Task.isCancelled, self.session == token, self.webhookServer(inbox, profile: p.id) == server else { return }
                let client = try MCPClient(server: server, mode: self.prefs.mode, action: .read,
                                           configuration: configuration, credential: credential)
                let page = try await client.webhooks(inbox)
                guard !Task.isCancelled, self.session == token, self.webhookServer(inbox, profile: p.id) == server else { return }
                try self.receiveWebhooks(page, inbox: inbox, profile: p.id)
            } catch {
                if !Task.isCancelled, self.session == token, self.project?.id == p.id { self.notice = error.localizedDescription }
            }
        }
    }

    func receiveWebhooks(_ page: WebhookPage, inbox: WebhookInbox, profile: UUID) throws {
        guard webhookServer(inbox, profile: profile) != nil, var p = project,
              let i = p.webhookInboxes?.firstIndex(of: inbox) else { throw AgentError.permission }
        try page.validate(inbox)
        guard !page.events.isEmpty else { notice = "Zapier · нових подій немає."; return }
        var next = inbox
        var drafts = 0, attachments = 0, duplicates = 0
        let available = max(0, 20 - allContext.count)
        for event in page.events {
            if next.received.contains(event.eventID) {
                duplicates += 1
            } else if event.action == .context {
                guard attachments < available else { break }
                next.materials.append(WebhookMaterial(label: event.label, text: event.text))
                attachments += 1
            } else {
                var card = WorkCard(goal: event.text)
                card.worker = .unassigned
                card.context = "Джерело · " + event.label
                card.intakeRef = "webhook/" + inbox.url + "/" + inbox.project + "/" + event.eventID
                card.reason = "Вхідна чернетка. Перевірте мету, виберіть виконавця і визначте критерій готовності."
                // Distinct events can legitimately describe identical goals.
                // A user must disambiguate these drafts before starting either.
                p.tasks.insert(card, at: 0)
                drafts += 1
            }
            next.received.insert(event.eventID)
            next.webhookAfter = event.id
        }
        if next.webhookAfter != inbox.webhookAfter {
            p.webhookInboxes?[i] = next
            try saveWebhooks(p)
        }
        notice = "Zapier · чернеток \(drafts), вкладень \(attachments), повторів \(duplicates)."
        if next.webhookAfter != page.events.last?.id {
            notice += " Досягнуто ліміту 20 вкладень. Приберіть зайві й повторіть імпорт."
        } else if page.events.count == 5 {
            notice += " Натисніть ще раз, щоб отримати наступну сторінку."
        }
    }
}
