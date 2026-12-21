import SwiftUI

struct HeardControls: View {
    @ObservedObject var model:Assistant
    let plan:AnswerPlan
    let snap:HeardSnapshot
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label("Почуте",systemImage:"waveform").font(.callout.bold()).foregroundStyle(Color.lagoon)
                if model.heardRevision != snap.revision { Text("Є нові репліки").font(.caption) }
                Spacer()
                Button("Оновити репліки") {model.refreshHeard(plan)}
                    .controlSize(.small).help("Заново добрати джерела для того самого питання. Перегляньте новий вибір перед надсиланням.")
                    .overlayCheck(model,"refresh-heard")
            }
            if plan.meeting.isEmpty {
                Text(snap.hasSpeech ? "Немає відповідної репліки. Дочекайтеся наступної та оновіть вибір." :
                     "Ще немає розпізнаних реплік. Перевірте відтворення, джерело та рівень звуку. Після паузи оновіть репліки.")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
            } else if !snap.matched {
                Text("Перевірте останні репліки. Точного збігу немає.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
