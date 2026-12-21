import SwiftUI
import AppKit

extension Assistant {
    var canFinishMeeting: Bool {
        listening && !voiceRoom && !single && !transcript.isEmpty && meetingReview == nil
    }

    func finishMeeting() {
        guard canFinishMeeting else { return }
        // Snapshot recognized text before stop() revokes the live transcript and cancels
        // its in-flight provider calls. Extraction must never depend on those calls.
        let captured = transcript
        let limited = transcriptOverflow
        let partial = applicationTalking || microphoneTalking
        stop()
        stopWindow()
        let review = MeetingReview(transcript:captured,projectID:project?.id,session:session,overflow:limited)
        meetingReview = review
        openMeetingReview()
        if partial { notice = "Остання фраза могла перерватися. Перевірте останній пункт." }
    }

    func openMeetingReview() {
        guard let review = meetingReview, review.session == session, review.projectID == project?.id,
              !pickingFiles, pendingProject == nil, !voiceRoom, !active else {return}
        configuration = nil
        chooseLayout(.full)
        page = .chat
        meetingReviewVisible = true
    }

    func discardMeetingReview() {
        meetingReviewVisible = false
        meetingReview = nil
    }

    private var currentReview: MeetingReview? {
        guard let review = meetingReview, review.session == session, review.projectID == project?.id,
              !active, !locked else {return nil}
        return review
    }

    func commitMeetingReview() {
        guard let review = currentReview, project != nil else {return}
        if let issue = review.issue { notice = issue; return }
        guard saveMeetingNotes(review.selected,title:review.title.trimmed) else {return}
        discardMeetingReview()
        page = .notes
    }

    func draftMeetingItem(_ id:UUID) {
        guard let review = currentReview, project != nil,
              let item = review.items.first(where:{$0.id == id && $0.included}) else {return}
        guard editor == nil else {notice = "Спершу збережіть або закрийте відкриту картку."; return}
        if let issue = item.issue {notice = issue; return}
        let title = review.title.trimmed
        guard !title.isEmpty, title.count <= 120, title == title.withoutSecrets,
              !title.contains(where:\.isNewline) else {notice = "Перевірте назву зустрічі."; return}
        let origin = [title,item.byline,item.details].filter{!$0.isEmpty}.joined(separator:" · ")
        let duplicate = project?.notes.first{$0.origin==title && $0.text==item.entry && $0.retired != true && Calendar.current.isDateInToday($0.date)}
        prepareTask(item.text.trimmed,origin:origin,noteID:duplicate?.id ?? item.id)
        if !item.owner.trimmed.isEmpty { editor?.owner = item.owner.trimmed }
        if !item.due.trimmed.isEmpty { editor?.deadline = item.due.trimmed }
        if editor != nil { meetingReviewVisible = false }
    }

    func copyMeetingReview() {
        guard let review = currentReview else {return}
        if let issue = review.issue { notice = issue; return }
        let board = NSPasteboard.general
        board.prepareForNewContents(with:.currentHostOnly)
        notice = board.setString(review.copyText,forType:.string) ?
            "Позначені пункти скопійовано на цьому Mac." : "Не вдалося скопіювати підсумок."
    }
}

struct MeetingReviewView: View {
    @ObservedObject var model:Assistant
    @PanelState private var confirmDelete = false
    var body: some View {
        if let snapshot = model.meetingReview {
            let review = Binding(get:{model.meetingReview?.id == snapshot.id ? (model.meetingReview ?? snapshot) : snapshot},
                                 set:{if model.meetingReview?.id == snapshot.id { model.meetingReview = $0 }})
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Label("Огляд зустрічі",systemImage:"text.badge.checkmark").font(.headline)
                    Spacer()
                    Button("Згорнути") { model.meetingReviewVisible = false }
                        .buttonStyle(.link).accessibilityLabel("Згорнути огляд зустрічі").help("Повернутися до чату й залишити огляд у пам’яті")
                    Glyph("trash","Видалити огляд без збереження") { confirmDelete = true }
                }.padding(.horizontal,14)
                MeetingReviewEditor(model:model,review:review)
            }
            .alert("Видалити незбережений огляд?",isPresented:$confirmDelete) {
                Button("Скасувати",role:.cancel) {}
                    .help("Залишити огляд у пам’яті для подальшого редагування.")
                Button("Видалити",role:.destructive) { model.discardMeetingReview() }
                    .help("Видалити незбережені репліки. Збережені картки й нотатки залишаться.")
            } message: { Text("Відновити ці репліки буде неможливо. Збережені картки й нотатки залишаться.") }
        }
    }
}

private struct MeetingReviewEditor: View {
    @ObservedObject var model: Assistant
    @Binding var review: MeetingReview
    @PanelState private var filter: MeetingReview.Kind?
    @PanelState private var showOther = false

    var body: some View {
        let count = review.selected.count
        VStack(alignment:.leading,spacing:7) {
            TextField("Назва зустрічі",text:$review.title)
                .help("Укажіть назву, за якою зможете знайти цей підсумок.")
            Text("\(review.range) · Реплік \(review.count)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if review.overflow {
                Text("До огляду потрапили лише останні \(review.count) реплік.").foregroundStyle(.orange).font(.caption)
            }
            let conflicts=review.differentDates
            if !conflicts.isEmpty {
                Text("Різні строки для "+conflicts.prefix(3).joined(separator:", ")+". Звірте з репліками.")
                    .font(.callout.bold()).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            Text("Звірте розпізнані номери, імена й строки. Зберігаються лише позначені пункти.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Picker("Пункти зустрічі",selection:$filter) {
                Text("Огляд").tag(MeetingReview.Kind?.none)
                ForEach(MeetingReview.Kind.allCases,id:\.self) { kind in
                    Text(kind.rawValue).tag(Optional(kind))
                }
            }.pickerStyle(.segmented).labelsHidden()
                .accessibilityLabel("Фільтр пунктів зустрічі").help("Відфільтрувати пункти за типом без зміни позначок у підсумку.")
        }.padding(.horizontal,14)
        Divider()
        ScrollView {
            LazyVStack(spacing:8) {
                if filter == nil && count == 0 {
                    Text("Немає позначених пунктів. Перегляньте репліки й додайте потрібні.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if let filter, !review.items.contains(where:{$0.kind == filter}) {
                    Text("У цій групі поки немає пунктів.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach($review.items) { $item in
                    if filter.map({item.kind == $0}) ?? (item.included || showOther || count == 0) {
                        ReviewRow(model:model,item:$item)
                    }
                }
                if filter == nil && count > 0 && count < review.items.count {
                    Button(showOther ? "Приховати непозначені" : "Переглянути всі репліки") { showOther.toggle() }
                        .buttonStyle(.link)
                            .help(showOther ? "Показати лише позначені пункти." : "Звірити решту реплік і додати пропущені пункти.")
                }
            }.padding(.horizontal,14).padding(.bottom,6)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        Divider()
        HStack {
            Button("Копіювати") { model.copyMeetingReview() }
                .accessibilityLabel("Скопіювати підсумок зустрічі").help(model.locked ? "Дочекайтеся завершення поточної дії." : count == 0 ? "Позначте хоча б один пункт." : "Скопіювати лише позначені пункти зустрічі.")
            Spacer()
            if let project = model.project {
                Button("Зберегти · \(count)") { model.commitMeetingReview() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Зберегти позначені пункти · \(count)").help(model.locked ? "Дочекайтеся завершення поточної дії." : count == 0 ? "Позначте хоча б один пункт." : "Зберегти позначені пункти в нотатках проєкту \(project.name).")
            } else {
                Text("Без проєкту доступне копіювання").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,14).padding(.bottom,12)
            .disabled(model.locked || count == 0)
    }
}

private struct ReviewRow: View {
    @ObservedObject var model: Assistant
    @Binding var item: MeetingReview.Item
    @PanelState private var editing = false

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:6) {
                Toggle("До підсумку",isOn:$item.included).toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("До підсумку · \(item.byline)").help(item.included ? "Вилучити цей пункт із підсумку, залишивши репліку в огляді." : "Включити цей пункт до копіювання та збереження.")
                Label(item.kind.rawValue,systemImage:item.kind.icon).foregroundStyle(Color.lagoon)
                Spacer(minLength:4)
                Text(item.byline).lineLimit(1).foregroundStyle(.secondary)
            }.font(.caption)
            if editing && item.included {
                Picker("Тип",selection:$item.kind) {
                    ForEach(MeetingReview.Kind.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                    .accessibilityLabel("Тип пункту зустрічі").help("Вибрати категорію цього пункту зустрічі.")
                TextField("Текст пункту",text:$item.text,axis:.vertical).lineLimit(2...8)
                    .help("Виправте текст перед копіюванням або збереженням підсумку.")
                HStack {
                    TextField("Відповідає",text:$item.owner)
                        .accessibilityLabel("Відповідальний за пункт зустрічі").help("Звірте ім’я з початковою реплікою.")
                    TextField("Строк",text:$item.due)
                        .accessibilityLabel("Строк виконання пункту зустрічі").help("Укажіть лише погоджену дату або час.")
                }
                if let issue = item.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            } else {
                Text(item.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                if !item.details.isEmpty {
                    Text(item.details).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
            if item.included {
                if item.due.isEmpty,let guess=SpeechCorrection.weekday(item.text) {
                    Button("Звірте строк · "+guess.corrected+"?") {
                        item.text=item.text.replacingOccurrences(of:guess.spoken,with:guess.corrected)
                        item.due=guess.corrected
                    }.buttonStyle(.link).help("Застосувати виправлення в цьому пункті")
                }
                if item.source.rawSpeech != nil || item.edited || item.original != item.source.text {
                    DisclosureGroup("Початкова репліка") {
                        Text(item.source.rawSpeech ?? item.source.text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }.font(.caption)
                        .help("Звірити відредагований текст з розпізнаною реплікою.")
                }
                HStack {
                    Button(editing ? "Готово" : "Редагувати") { editing.toggle() }
                        .accessibilityLabel(editing ? "Завершити редагування пункту" : "Редагувати пункт зустрічі").help(editing ? "Повернутися до перегляду пункту. Підсумок зберігається окремо." : "Уточнити текст, тип, відповідального та строк.")
                    Spacer()
                    if model.project != nil {
                        Button("До задачі") { model.draftMeetingItem(item.id) }
                            .disabled(model.locked || model.busy)
                                .accessibilityLabel("Підготувати задачу з пункту зустрічі").help(model.busy || model.locked ? "Дочекайтеся завершення поточної дії." : "Перенести пункт у чернетку без запуску задачі.")
                    }
                }.buttonStyle(.link).font(.callout)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            .background(Color.tintPanel,in:RoundedRectangle(cornerRadius:10)).panelHover()
    }
}
