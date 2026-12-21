import SwiftUI

enum ChatResultKind: Equatable {
    case answer, search, failed, unverified, unavailable
    var label:String {
        switch self {
        case .answer: return "Відповідь"
        case .search: return "Лише пошук · без відповіді агента"
        case .failed: return "Не вдалося отримати відповідь"
        case .unverified: return "Відповідь не пройшла перевірку"
        case .unavailable: return "Недостатньо даних"
        }
    }
}

enum AnswerScope {
    static func requiresEvidence(_ question:String) -> Bool {
        !ResearchText.exactKeys(question).isEmpty || LocalQuestion.assignment(question) ||
        question.range(of:#"(?i)(?:\b(?:sources?|repository|repo|project|specifications?|requirements?|docs?|documentation|attachments?|meeting|transcript|according to|in the code)\b|джерел|документац|специфікац|вимог|репозитор|про[еє]кт|у коді|в коді|вкладен|зустріч|стенограм)"#,options:.regularExpression) != nil
    }
    static func isolatedPrompt(_ question:String, language:AnswerLanguage, sentences:Int) -> String {
        let style = language == .ukrainian ? "Відповідай українською." : "Answer in simple English."
        return """
        \(style) Give a concise general answer in up to \(sentences) sentences. Answer the question directly. No project evidence was shared. Do not invent citations, claim knowledge of private facts or use tools. Ask for clarification if needed.
        Question: \(question.prefix(4000))
        """.withoutSecrets
    }
}

extension Assistant {
    func retryAnswer(_ item:Exchange) {
        guard let query=item.searchQuestion, !item.displayOnly, !busy, !locked, !direct,
              messages.contains(where:{$0.id==item.id && $0.searchQuestion == query}) else {return}
        if let id=item.heardSession {
            guard microphoneID==id && liveChat else {
                notice="Це слухання завершено. Його репліки вже недоступні.";return
            }
        }
        // Re-evaluate the current permissions. Do not re-use old snippets or old consent.
        send(query, review:!isLocal, replay:true, unified:true)
    }
    func answerFailure(_ reason:String?, local:Bool) -> String {
        let target = local ? "Ollama" : chatAgent.title
        let next = local ? "Перевірте модель у «Голос»." : "Перевірте підключення в «Агенти»."
        let detail = reason?.trimmed.withoutSecrets ?? ""
        return target + " · " + (detail.isEmpty ? "Порожня відповідь." : String(detail.prefix(190))) + " " + next
    }
}

struct ResultHeader: View {
    @ObservedObject var model:Assistant
    let item:Exchange
    let kind:ChatResultKind
    var title:String {
        if kind == .answer && item.validation == .extract {return "З пам’яті проєкту · на Mac"}
        if kind == .answer && item.hits.contains(where:{$0.live == .transcript && item.provided?.contains($0.id)==true}) {return "Відповідь · з розмови"}
        return kind.label
    }
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            Label(title,systemImage:kind == .answer ? "text.bubble" : kind == .search ? "magnifyingglass" : "exclamationmark.circle")
                .font(.callout.bold()).foregroundStyle(kind == .answer || kind == .search ? Color.lagoon : Color.orange)
                .overlayCheck(model,"result-"+item.id.uuidString)
            if (item.heardSession == nil || item.heardSession == model.microphoneID) &&
                (kind != .answer || item.heardSession != nil) && !item.displayOnly && item.searchQuestion != nil {
                HStack(spacing:10) {
                    Button(kind == .search ? "Отримати відповідь" : kind == .answer ? "Оновити репліки" : "Спробувати ще") {model.retryAnswer(item)}
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .help(model.isLocal ? "Повторити локально" : "Переглянути запит і дозволи перед надсиланням")
                        .overlayCheck(model,"get-answer-"+item.id.uuidString)
                    if kind == .failed {
                        Button(model.isLocal ? "Голос" : "Агенти") {model.configuration = model.isLocal ? .audio : .agents}
                            .buttonStyle(.link)
                    }
                }.disabled(model.busy || model.locked || model.direct || model.loadingFiles)
            }
        }
    }
}
