import Foundation

/// A text request reads a bounded view of the active session. Each approval
/// belongs to a specific recording, project and provider. No audio is archived.
struct HeardSnapshot {
    let recording:UUID
    let revision:Int
    let anchor:UUID?
    let matched:Bool
    let hasSpeech:Bool
}

extension Assistant {
    var liveChat:Bool {listening && !single && !voiceRoom && !direct}
    var latestHeardID: UUID? {
        if prefs.includeSystem, let line=transcript.last(where:{$0.source == .application}) {return line.id}
        return transcript.last?.id
    }
    func refreshHeard(_ plan:AnswerPlan) {
        guard answerPlan?.id==plan.id, let s=plan.heard,s.recording==microphoneID,liveChat,!locked else {return}
        cancelReply()
        send(plan.question,review:!isLocal,replay:true,unified:true,refreshing:true,anchor:s.anchor)
    }

    /// Only previously user-authored questions are extra recall candidates. An
    /// earlier answer with restricted evidence must never enter a new prompt here.
    func relevantChat(_ query:String,prior:String) -> String {
        let terms=Set(ResearchText.terms(query))
        let follow=ResearchText.isFollowUp(query)
        let mention=query.range(of:#"(?i)(?:у чаті|в чаті|я (?:запитував|питав|питала|писав)|previous question|earlier in chat)"#,options:.regularExpression) != nil
        guard !terms.isEmpty || follow || mention else {return ""}
        func relevant(_ line:String)->Bool { follow || mention || !terms.isDisjoint(with:ResearchText.terms(line)) }
        let safe=prior.isEmpty || !relevant(prior) ? "" : prior
        var seen=Set<String>()
        let earlier=messages.reversed().compactMap { item -> String? in
            guard item.mine,!item.displayOnly,item.text != query,!safe.contains(item.text),
                  relevant(item.text),seen.insert(item.text).inserted else {return nil}
            return "Q: "+String(item.text.withoutSecrets.prefix(240))
        }.prefix(2).reversed()
        return String((Array(earlier)+[safe]).joined(separator:"\n").trimmed.suffix(1500))
    }
}

struct ChatMatches:Sendable {
    var hits=[SourceHit]()
    var notices=[String]()
    var topic=""
    /// Stop waiting even if a reader is still unwinding. No late result can
    /// mutate a consent sheet or a prior turn. Warm indexes remain reusable.
    static func bounded(_ limit:Duration, warning:String, read:@escaping @Sendable () async -> ChatMatches) async -> ChatMatches {
        let (stream,output)=AsyncStream<ChatMatches>.makeStream(bufferingPolicy:.bufferingOldest(1))
        let job=Task {let value=await read();if !Task.isCancelled {output.yield(value)};output.finish()}
        let deadline=Task {
            do {try await Task.sleep(for:limit)} catch {return}
            output.yield(ChatMatches(notices:[warning]))
            output.finish()
        }
        defer {job.cancel();deadline.cancel();output.finish()}
        for await result in stream {return result}
        return ChatMatches()
    }
}
