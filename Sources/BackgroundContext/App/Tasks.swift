import Foundation

extension Assistant {
    func draft(_ text: String = "", sources: [SourceHit] = [], inherited: Set<String> = []) {
        guard let p = project else { notice = "Закріпіть папку для задач."; return }
        page = .work
        var card = WorkCard(goal: String(text.trimmed.withoutSecrets.prefix(1200)))
        card.skillID = skillID
        card.sourcePaths = inherited.union(sources.map(\.location).filter { $0.hasPrefix("/") }).sorted()
        guard validCardSources(card) else { return }
        if p.manualWorker { card.worker = .unassigned }
        if !p.manualWorker { suggest(&card) }
        editor = card
    }
    func suggest(_ card: inout WorkCard) {
        guard project?.manualWorker != true else { return }
        if isLocal || card.goal.trimmed.isEmpty {
            card.worker = .brief
            card.reason = isLocal ? "Локальний огляд не звертається до зовнішніх сервісів." : "Введіть мету для рекомендації."
        } else {
            if let worker=project?.preferredWorker,worker.isInstalled {
                card.worker = .cli(worker)
                card.reason = "Вибрано в налаштуваннях проєкту."
                return
            }
            let suggestion = AgentService.recommend(card.goal)
            card.worker = .cli(suggestion.agent)
            card.reason = suggestion.reason
        }
    }
    func storeDraft(_ card: WorkCard) -> Bool {
        guard validCardSources(card) else { return false }
        guard let p = project, !card.key.isEmpty, p.accepts(card), card.state == .draft,
              card.remoteID == nil, card.details == card.details.withoutSecrets else {
            notice = "Перевірте мету. Уникайте дублікатів і секретів у картках."
            return false
        }
        var draft = card
        draft.updated = Date()
        editProject { p in
            p.tasks.removeAll { $0.id == draft.id }
            p.tasks.insert(draft, at: 0)
        }
        return storageOK
    }
    func update(_ id: UUID, _ change: (inout WorkCard) -> Void) {
        editProject { p in
            guard let i = p.tasks.firstIndex(where: { $0.id == id }) else { return }
            change(&p.tasks[i])
            p.tasks[i].updated = Date()
        }
        if editor?.id == id { editor = project?.tasks.first(where: { $0.id == id }) }
    }
    func run(_ card: WorkCard, confirmed: Bool) {
        guard project?.duplicate(of: card) != true else { notice = "Уточніть мету. Уже є задача з такою самою метою."; return }
        guard !locked, !busy, let p = project, card.canStart(access, prefs.mode, confirmed: confirmed),
              p.url.resolvingSymlinksInPath().path == p.path, FileManager.default.isReadableFile(atPath: p.path)
        else { notice = "Перевірте проєкт, поля картки, режим і підтвердження."; return }
        let guidance = effectiveGuidance
        guard card.skillID == nil || guidance.skill(card.skillID) != nil else {
            notice = "Навичку вимкнено або замінено. Оновіть вибір у картці."; return
        }
        let payload = guidance.taskBody(card)
        var server: MCPServer?
        switch card.worker {
        case .unassigned: notice = "Оберіть виконавця."; return
        case .acp(let adapter):
            guard modeAllowsACP(adapter) else { return }
        case .cli(let agent):
            guard agent.isInstalled else { notice = "Агент недоступний."; return }
        case .harness(let id,_):
            guard !isLocal,let (binding,_)=p.harness(id) else {notice="Перевірте підключення й дозволи виконавця.";return}
            guard binding.tool != "bc_submit" || payload.unicodeScalars.count<=1200 else {notice="BC Server приймає до 1200 символів разом із полями картки. Скоротіть текст.";return}
        case .mcp(let sid, let aid, _):
            guard let s = p.servers.first(where: { $0.id == sid }), s.isValidated, s.enabled, s.allowWrite, s.allowRead, !aid.isEmpty else {
                notice = "Потрібен перевірений MCP із правами читання і створення задач."; return
            }
            server = s
        case .brief: break
        }
        guard storeDraft(card) else { return }
        update(card.id) { $0.state = .running; $0.progress = "Запуск · " + card.worker.title }
        guard storageOK else { return }
        executing = card.id
        let mode = prefs.mode
        briefTask = Task { [weak self] in
            guard let self else { return }
            defer { self.executing = nil; self.resumePolling() }
            do {
                var output = ""
                switch card.worker {
                case .unassigned: throw AgentError.permission
                case .acp(let adapter):
                    let current = self.session
                    self.acpProgress = "З’єднання з агентом…"
                    defer { self.acpProgress = "" }
                    output = try await self.acp.run(payload,adapter:adapter,root:p.url,mode:mode,access:.executor,confirmed:confirmed) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.session == current, self.executing == card.id else { return }
                            self.acpProgress = String(progress.withoutSecrets.prefix(180))
                        }
                    }
                    try Task.checkCancellation()
                case .brief:
                    var local = p.sources
                    local.snapshot = false
                    let hits = await ResearchEngine().search(card.goal + " " + card.context, root: p.url, settings: local, mode: .local, terms: guidance.terms)
                    try Task.checkCancellation()
                    guard !hits.isEmpty else { throw UIError("У дозволених локальних джерелах немає збігів.") }
                    output = hits.prefix(6).map { "\($0.title)\n\($0.detail)\n\($0.location)" }.joined(separator: "\n\n")
                    if let selected = guidance.skill(card.skillID) {
                        output = "План перевірки · \(selected.name)\n\(selected.steps.prefix(1200))\n\nЗбіги\n" + output
                    }
                case .cli(let agent):
                    output = try await self.calls.agent(payload,agent,p.url,mode,.executor,confirmed)
                case .harness(let id,_):
                    guard let (binding,remote)=p.harness(id),self.project?.id==p.id,self.prefs.mode==mode else {throw AgentError.permission}
                    let client=try MCPClient(server:remote,mode:mode,action:.create,access:self.access,confirmed:confirmed)
                    output=try await client.invoke(binding,cardID:card.id,text:payload)
                case .mcp(_, let id, _):
                    guard let server else { throw AgentError.permission }
                    let rid = try await AgentService.createTask(payload, assignee: id, server: server,
                        mode: mode, access: .executor, confirmed: confirmed)
                    self.update(card.id) { $0.remoteID = rid; $0.state = .sent; $0.progress = "Передано · " + rid }
                    return
                }
                self.update(card.id) {
                    $0.result = String(output.withoutSecrets.prefix(6000))
                    $0.state = .review
                    $0.progress = "Є результат. Перевірте його за критерієм у картці."
                }
            } catch {
                self.update(card.id) {
                    $0.state = card.worker == .brief ? .failed : .uncertain
                    $0.progress = error is CancellationError ? "Запуск зупинено. Перевірте можливі зміни." : error.localizedDescription
                }
            }
        }
    }
    func modeAllowsACP(_ adapter: ACPAdapter) -> Bool {
        guard !isLocal, access == .executor else { notice = "Для ACP потрібен онлайн-режим Виконавця."; return false }
        if let reason = adapter.unavailableReason { notice = reason; return false }
        guard AgentService.hasCursorKey else { notice = "Додайте ключ Cursor у розділі «Агенти»."; return false }
        return true
    }
    func cancelWork(_ id: UUID) {
        guard executing == id else { return }
        if case .acp = project?.tasks.first(where: { $0.id == id })?.worker {
            let service = acp
            Task { await service.cancel() }
        }
        briefTask?.cancel()
    }
    func resumePolling() {
        poll?.cancel()
        guard !isLocal, let p = project, p.tasks.contains(where: { $0.state == .sent }) else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard let self, !self.isLocal, self.prefs.selected == p.id, let project = self.project else { return }
                let cards = project.tasks.filter { $0.state == .sent }
                if cards.isEmpty { return }
                for card in cards {
                    if Task.isCancelled { return }
                    await self.refresh(card, silent: true)
                }
            }
        }
    }
    func refresh(_ card: WorkCard, silent: Bool = false) async {
        guard !isLocal, let p = project, let rid = card.remoteID,
              case let .mcp(sid, _, _) = card.worker,
              let server = p.servers.first(where: { $0.id == sid && $0.enabled && $0.allowRead && $0.isValidated }) else {
            if !silent { notice = "Статус недоступний. Перевірте MCP і право читання." }; return
        }
        let token = session
        do {
            let status = try await AgentService.status(rid, server: server, mode: prefs.mode)
            guard !Task.isCancelled, token == session, !isLocal else { return }
            update(card.id) { $0.applyStatus(status) }
        } catch {
            if !Task.isCancelled, token == session, !silent { notice = error.localizedDescription }
        }
    }
    func loadAgents(_ server: MCPServer) {
        guard !locked, !isLocal else { return }
        networkAction = true
        pending = Task {
            defer { self.networkAction = false }
            do {
                let agents = try await AgentService.listAgents(server, mode: prefs.mode)
                remoteOptions[server.id] = agents
                notice = agents.isEmpty ? "У просторі немає доступних агентів." : ""
            } catch { notice = error.localizedDescription }
        }
    }
}
