import Foundation
import Testing
@testable import BackgroundContext

@MainActor @Suite("Meeting closeout and grounded recall")
struct MeetingReviewTests {
    private func speech(_ text:String,_ i:Int=0,source:VoiceSource = .application) -> TimedLine {
        TimedLine(text:text,source:source,time:Date(timeIntervalSince1970:1_800_000_000 + Double(i)))
    }
    private func sample() -> [TimedLine] {
        (0..<30).map { index in
            switch index {
            case 1: return speech("Олена перевірить ціни до четверга. Реліз переносимо на п’ятницю.",index)
            case 12: return speech("Макет погоджено. Юлія передає його в розробку завтра.",index)
            case 28: return speech("Ігор підтвердить готовність о шостій.",index)
            default: return speech("Переходимо до пункту номер \(index) порядку денного.",index)
            }
        }
    }

    @Test func fullReviewAndChatCoverBeginningMiddleEnd() throws {
        let lines = sample()
        let review = MeetingReview(transcript:lines,projectID:nil,session:UUID(),overflow:false)
        #expect(review.count == 30)
        #expect(Set(review.items.map { $0.source.id }) == Set(lines.map(\.id)))
        let actions = review.selected.filter{$0.kind == .action}
        #expect(actions.map(\.owner) == ["Олена","Юлія","Ігор"])
        #expect(actions.map(\.due) == ["до четверга","завтра","о шостій"])
        #expect(review.selected.filter{$0.kind == .decision}.count == 2)
        for item in review.selected {
            #expect(item.entry.contains(item.source.stamp))
            #expect(item.source.text.contains(item.original))
            #expect(item.issue == nil)
        }
        let meeting = MeetingSearch(query:"Підсумуй зустріч. Хто що робить і до коли?",transcript:lines,frames:[],voice:false)
        let result = meeting.fallback(hits:meeting.citations,searchOnly:true,language:.ukrainian)
        for name in ["Олена","Юлія","Ігор"] {
            #expect(meeting.context.contains(name))
            #expect(result.contains(name))
            #expect(meeting.citations.contains{$0.detail.contains(name)})
        }
        let focused = MeetingSearch(query:"Що вирішили про ціни?",transcript:lines,frames:[],voice:false)
        let answer = focused.fallback(hits:focused.citations,searchOnly:true,language:.ukrainian)
        #expect(answer.contains("Олена") && !answer.contains("Ігор"))
        #expect(!focused.context.contains("Ігор"))
    }

    @Test func plansAreNotDecisionsAndUnknownOwnerStaysUnknown() throws {
        for text in ["Рішення ще не погоджено.", "If we agreed, Sam will send the policy.", "Можливо перенесемо зустріч.", "We have not approved this."] {
            let line = try #require(MeetingReview.extract(speech(text)).first)
            #expect(!line.included && line.owner.isEmpty && line.due.isEmpty)
        }
        for text in ["Чи погодили макет?", "Should we approve it?", "Alex will check by Friday?"] {
            let line = try #require(MeetingReview.extract(speech(text)).first)
            #expect(line.kind == .question && line.owner.isEmpty && line.due.isEmpty)
        }
        let thirdParty = try #require(MeetingReview.extract(speech("I will send it by Friday.")).first)
        #expect(thirdParty.kind == .action && thirdParty.owner.isEmpty && thirdParty.due == "by Friday")
        let myTask = try #require(MeetingReview.extract(speech("I will check today.",source:.microphone)).first)
        #expect(myTask.kind == .action && myTask.owner == "Я")
        let explicit = try #require(MeetingReview.extract(speech("Jane Lee will verify release 0.11.0 by Friday at 15:30.")).first)
        #expect(explicit.owner == "Jane Lee" && explicit.due == "by Friday at 15:30")
        #expect(MeetingReview.extract(speech("The team will check the release.")).first?.owner == "")
    }

    @Test func negativeDecisionsAndReschedulingDoNotCreateFalseDeadlines() throws {
        let negative = try #require(MeetingReview.extract(speech("Вирішили не випускати реліз у п’ятницю.")).first)
        #expect(negative.kind == .decision && negative.due.isEmpty)
        let moved = try #require(MeetingReview.extract(speech("Реліз переносимо з четверга на п’ятницю.")).first)
        #expect(moved.due == "на п’ятницю")
        let ambiguous = try #require(MeetingReview.extract(speech("Jane will review on Monday and Tuesday.")).first)
        #expect(ambiguous.owner == "Jane" && ambiguous.due.isEmpty)
        let unknown = try #require(MeetingReview.extract(speech("Server will send the release details.")).first)
        #expect(unknown.owner.isEmpty)
    }

    @Test func longTranscriptKeepsVerbatimEvidenceAcrossTime() {
        let lines = (0..<600).map { i in speech("We agreed to include item \(i). " + String(repeating:"detail ",count:75),i) }
        let meeting = MeetingSearch(query:"Summarize the meeting",transcript:lines,frames:[],voice:false)
        #expect(meeting.context.count <= 3500)
        #expect(meeting.context.contains(lines[0].context))
        #expect(meeting.context.contains(lines[299].context))
        #expect(meeting.context.contains(lines[599].context))
        #expect(meeting.statements.allSatisfy{meeting.context.contains($0.context)})
        let review=MeetingReview(transcript:lines,projectID:nil,session:UUID(),overflow:true)
        #expect(review.overflow && review.selected.count == 600)
    }

    @Test func requestsAndImperfectSpeechNeedReview() throws {
        for text in ["Please check the product set before the demo.","Перевірте, будь ласка, чи готові ціни."] {
            let item=try #require(MeetingReview.extract(speech(text)).first)
            #expect(item.kind == .action && item.owner.isEmpty && item.due.isEmpty)
        }
        let speechError=try #require(MeetingReview.extract(speech("Олена перевірит ціни до шетверга.")).first)
        #expect(speechError.owner.isEmpty && speechError.due.isEmpty)
        #expect(speechError.original=="Олена перевірит ціни до шетверга.")
    }
    @Test func conflictingDeadlinesStayVisible() {
        var r=MeetingReview(transcript:[speech("Погодили DEMO-982 на вівторок."),speech("Переносимо DEMO-982 на п’ятницю.",1),speech("Погодили DEMO-98 на середу.",2)],projectID:nil,session:UUID(),overflow:false)
        #expect(r.differentDates == ["DEMO-982"])
        #expect(r.selected.count==3)
        r.items[0].included=false
        #expect(r.differentDates.isEmpty)
    }
    @Test func missingExactIssueDoesNotBorrowAnotherDecision() {
        let meeting=MeetingSearch(query:"Що вирішили про DEMO-98?",transcript:[speech("Погодили DEMO-982 на завтра.")],frames:[],voice:false)
        #expect(meeting.citations.isEmpty && meeting.context.isEmpty)
        #expect(!meeting.fallback(hits:[],searchOnly:true,language:.ukrainian).contains("982"))
    }

    @Test func finishStopsBeforeReviewAndOnlySavesSelectedExtracts() throws {
        let files=try ReleaseTests.Demo()
        defer {files.remove()}
        let app=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        app.pin(files.project)
        app.listening=true
        for line in sample() {
            app.storeLine(.init(text:line.text,source:line.source,time:line.time),normalized:line.text)
        }
        app.chooseLayout(.mini)
        app.busy=true
        app.pendingSources=[.transcript]
        app.finishMeeting()
        #expect(!app.active && !app.busy && app.transcript.isEmpty && app.lines.isEmpty)
        #expect(app.meetingReviewVisible && app.layout == .full && app.meetingReview?.count == 30)
        #expect(app.project?.notes.isEmpty == true && app.project?.tasks.isEmpty == true)
        #expect(!(try String(contentsOf:files.archive.url,encoding:.utf8)).contains("Олена"))
        var review=try #require(app.meetingReview)
        let i=try #require(review.items.firstIndex{$0.owner == "Олена"})
        for j in review.items.indices {review.items[j].included = i==j}
        review.items[i].text="Уточнити ціни для демо"
        review.items[i].owner="Катерина"
        review.items[i].due="у середу"
        app.meetingReview=review
        app.draftMeetingItem(review.items[i].id)
        let card=try #require(app.editor)
        #expect(card.state == .draft && card.owner == "Катерина" && card.deadline == "у середу")
        #expect(!app.meetingReviewVisible && app.meetingReview != nil)
        #expect(app.executing == nil && app.project?.tasks.isEmpty == true)
        app.editor=nil
        app.openMeetingReview()
        app.commitMeetingReview()
        #expect(app.meetingReview == nil && app.page == .notes)
        let archive=try files.archive.read()
        let notes=try #require(archive.current?.notes)
        #expect(notes.count == 1)
        let saved=try #require(notes.first?.text)
        #expect(saved.contains("Катерина") && saved.contains("Уточнити ціни") && saved.contains(review.items[i].source.stamp))
        #expect(!saved.contains("Олена") && !saved.contains("Ігор"))
    }

    @Test func ordinaryStopAndDiscardKeepNothingOnDisk() throws {
        let files=try ReleaseTests.Demo()
        defer {files.remove()}
        let app=InterfaceCheck.syntheticModel(directory:files.archive.directory)
        app.pin(files.project)
        app.listening=true
        app.transcript=sample()
        app.stop()
        #expect(app.meetingReview == nil && app.transcript.isEmpty)
        app.listening=true
        app.transcript=sample()
        app.finishMeeting()
        app.meetingReview?.title="token=ConfidentialValue"
        app.commitMeetingReview()
        #expect(app.meetingReview != nil && app.project?.notes.isEmpty == true)
        app.discardMeetingReview()
        #expect(app.meetingReview == nil && !app.meetingReviewVisible)
        app.listening=true
        app.transcript=sample()
        app.finishMeeting()
        app.clearSession()
        #expect(app.meetingReview == nil && !app.meetingReviewVisible)
        #expect(!(try String(contentsOf:files.archive.url,encoding:.utf8)).contains("Олена"))
    }
}
