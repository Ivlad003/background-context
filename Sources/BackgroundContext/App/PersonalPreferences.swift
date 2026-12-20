import SwiftUI

struct PersonalPreferences:Codable {
    enum Style:String,Codable,CaseIterable {
        case usual="Звичайний", concise="Коротко", evidence="Спершу докази", steps="За кроками"
        var prompt:String {
            switch self {
            case .usual:return ""
            case .concise:return "\nPrefer a concise direct answer. Keep citations and uncertainty."
            case .evidence:return "\nLead with the best available evidence. Separate observations and uncertainty."
            case .steps:return "\nPresent a short sequence of actionable steps when appropriate. Preserve evidence for each."
            }
        }
    }
    var style:Style = .usual
    var enabledProjects=[UUID]()
    var reminders=[String]()
    func prompt(_ id:UUID?)->String {
        guard let id, enabledProjects.contains(id) else {return ""}
        return style.prompt
    }
    func local(_ id:UUID)->[String] {enabledProjects.contains(id) ? reminders : []}
}

struct PersonalView:View {
    @ObservedObject var model:Assistant
    let project:Project
    @PanelState private var draft=""
    var value:PersonalPreferences {model.prefs.personal ?? PersonalPreferences()}
    func change(_ body:(inout PersonalPreferences)->Void) {
        guard !model.busy,!model.locked,model.project?.id==project.id else {return}
        let previous=model.prefs.personal
        var next=value
        body(&next)
        model.prefs.personal=next
        if !model.storageOK {model.prefs.personal=previous}
    }
    var body:some View {
        ForEach(value.local(project.id),id:\.self){ line in
            Label(line,systemImage:"pin").font(.callout).textSelection(.enabled)
        }
        DisclosureGroup("Особисті налаштування та пам’ять") {
            VStack(alignment:.leading,spacing:9) {
                Text("Оберіть проєкти для спільного стилю й нагадувань. Стиль додається до запитів. Нагадування залишаються на Mac. Задачі, зустрічі та файли інших проєктів не додаються.").font(.caption)
                ForEach(model.prefs.projects){ p in
                    Toggle(p.name,isOn:Binding(get:{value.enabledProjects.contains(p.id)},set:{on in
                        change{$0.enabledProjects.removeAll{$0==p.id};if on {$0.enabledProjects.append(p.id)}}
                    })).help(p.path)
                }
                if value.enabledProjects.contains(project.id) {
                    Picker("Стиль",selection:Binding(get:{value.style},set:{style in change{$0.style=style}})){
                        ForEach(PersonalPreferences.Style.allCases,id:\.self){Text($0.rawValue)}
                    }
                    ForEach(value.reminders,id:\.self){ line in
                        HStack {Text(line);Spacer();Button("Прибрати"){change{$0.reminders.removeAll{$0==line}}}.buttonStyle(.link)}
                    }
                    HStack {
                        TextField("Особисте нагадування",text:$draft)
                        Button("Додати"){
                            let line=draft.trimmed.withoutSecrets
                            if !value.reminders.contains(line) {change{$0.reminders.append(line)}}
                            draft=""
                        }.disabled(draft.trimmed.isEmpty || draft.count>240 || value.reminders.count>=12)
                    }
                }
                if model.prefs.personal != nil {
                    Button("Вимкнути для всіх") {change{$0.enabledProjects=[]}}
                }
            }.disabled(model.locked || model.busy)
        }.onChange(of:model.session){_,_ in draft=""}
    }
}
