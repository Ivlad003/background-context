import SwiftUI

struct WindowControls: View {
    @ObservedObject var model:Assistant
    @PanelState private var question = ""
    private var active:Bool { model.windowSession != nil }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(active ? "Захоплення вікна" : "Одне вікно",systemImage:"macwindow")
                    .font(.headline).foregroundStyle(active ? Color.lagoon : .primary)
                Spacer()
                if active {
                    Button("Зупинити",role:.destructive) { model.stopWindow() }
                }
            }
            if active {
                Text(model.windowName.isEmpty ? "Виберіть вікно в меню macOS…" : model.windowName)
                    .lineLimit(2).truncationMode(.middle)
            }
            Stepper(value:Binding(get:{model.prefs.captureInterval},set:{ model.prefs.windowSeconds = $0 }),in:1...60) {
                Text("Інтервал · \(model.prefs.captureInterval) с").monospacedDigit()
            }
            HStack {
                ForEach([1,2,5,10,30,60],id:\.self) { n in
                    Button("\(n) с") { model.prefs.windowSeconds = n }
                        .buttonStyle(.bordered).tint(model.prefs.captureInterval == n ? Color.lagoon : Color.secondary)
                }
            }.controlSize(.small)
            Toggle("Уточнювати український та англійський текст",isOn:Binding(
                get:{ model.prefs.multilingualOCR ?? true }, set:{ model.prefs.multilingualOCR = $0 })).disabled(active)
            Text("Швидке розпізнавання працює англійською. Підготовка двомовного режиму за першого запуску може тривати хвилину.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("Після вибору macOS передає кадри цього вікна, коли зображення змінюється. Текст розпізнається на Mac. Мікрофон вмикається окремо.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Button(active ? "Змінити вікно…" : "Вибрати вікно й почати…") { model.pickWindow() }
                .buttonStyle(.borderedProminent).disabled(model.busy || model.locked || (active && model.windowName.isEmpty))
            if active && !model.isLocal {
                Toggle("Додавати текст вікна до онлайн-відповідей",isOn:$model.shareWindowText)
                    .disabled(model.busy)
                Text("Для цього вікна й лише до зупинки. Розпізнаний текст може містити приватні дані.").font(.caption).foregroundStyle(.secondary)
            }
            if let frame = model.frozenFrame ?? model.lastFrame {
                Divider()
                Label((model.frozenFrame == nil ? "Останній кадр · " : "Вибраний кадр · ") + frame.observation.stamp,systemImage:"photo")
                    .font(.subheadline.bold())
                if let image = NSImage(data:frame.jpeg) {
                    Image(nsImage:image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:150)
                        .clipShape(RoundedRectangle(cornerRadius:7))
                }
                if model.frozenFrame == nil {
                    Button("Запитати про кадр") {
                        question = model.input.trimmed.isEmpty ? (model.prefs.language == .ukrainian ?
                            "Опиши дизайн і поясни, які елементи видно." : "Describe the layout and visible elements.") : model.input
                        model.frozenFrame = frame
                    }.disabled(model.busy || model.locked)
                    Text(frame.observation.text.isEmpty ? "Текст не знайдено" : frame.observation.text)
                        .lineLimit(6).font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                } else {
                    TextField("Запитання про дизайн",text:$question,axis:.vertical).lineLimit(1...3)
                    Text(model.isLocal ? "Цей кадр та запитання отримає локальна модель Ollama. Потрібна підтримка зображень." :
                         "Цей кадр, запитання й дозволений контекст отримає OpenRouter. Перевірте приватні дані та підтримку зображень. Можлива оплата.")
                        .font(.caption).fixedSize(horizontal:false,vertical:true)
                    Text(model.isLocal ? model.prefs.audio.ollamaModel : model.prefs.audio.analysisModel).font(.caption.bold())
                    HStack {
                        Button("Скасувати") { model.frozenFrame = nil }
                        Button(model.isLocal ? "Аналізувати на Mac" : "Надіслати кадр в OpenRouter") {
                            model.send(question,image:frame)
                            if model.busy { model.frozenFrame = nil; model.configuration = nil }
                        }.buttonStyle(.borderedProminent)
                         .disabled(model.busy || model.locked || model.loadingFiles || model.direct || question.trimmed.isEmpty)
                    }
                }
            }
            Divider()
            Text("Отримайте згоду учасників. Зміна вікна або зупинка очищає кадри та історію розпізнавання. Відповіді в чаті залишаються до його очищення.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.onDisappear { model.frozenFrame = nil }
    }
}
