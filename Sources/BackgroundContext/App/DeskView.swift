import SwiftUI

struct DeskView:View {
    @ObservedObject var desk:WorkDesk
    @ObservedObject var app:Assistant
    @PanelState private var confirming:WebPlan?
    @Environment(\.accessibilityReduceMotion) private var reduce
    var fixed:Bool {desk.running || desk.browser != nil}
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:14) {
                Image(systemName:"macwindow.on.rectangle").font(.title).foregroundStyle(Color.lagoon)
                VStack(alignment:.leading,spacing:3) {
                    Text("Робоче вікно").font(.title2.bold())
                    Text("Одна вкладка WebKit  ·  До 10 переходів  ·  Без входу в акаунт").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if desk.running {ProgressView().controlSize(.small)}
                Button {desk.stop()} label:{Label("Стоп",systemImage:"stop.fill")}
                    .tint(.red).disabled(!fixed && desk.hits.isEmpty)
            }.padding(18)
            Divider()
            HStack(spacing:0) {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        Text("Пошук").font(.headline)
                        TextField("Що знайти?",text:$desk.query,axis:.vertical).lineLimit(1...3).disabled(fixed)
                        if let p=app.project {
                            Toggle("Шукати в коді · "+p.name,isOn:$desk.useCode)
                                .disabled(!desk.codeAllowed || fixed)
                            Text(app.interfaceOnly ? "Example · тестовий проєкт" : p.path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary).help(p.path)
                        } else {Text("Для коду виберіть папку проєкту в чаті.").font(.caption).foregroundStyle(.secondary)}
                        if desk.webAllowed {
                            Group {
                                TextField("https://example.org/docs/index",text:$desk.address)
                                HStack {
                                    TextField("ID сайту",text:$desk.site)
                                    Picker("Середовище",selection:$desk.environment) {
                                        ForEach(WorkEnvironment.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                                    }.labelsHidden()
                                }
                                TextField("Видимий заголовок для звичайної форми",text:$desk.heading)
                            }.disabled(fixed)
                            if desk.browser==nil {
                                Text("Для читання досить URL. Для зміни вкажіть ID і середовище. Якщо сайт не позначає їх окремо, вставте точний заголовок, наприклад Store settings DemoUA Sandbox.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }
                        } else {Text("Вебвкладка вимкнена в локальному режимі або в правилах проєкту.").font(.caption)}
                        HStack {
                            Button {desk.find()} label:{Label("Знайти",systemImage:"magnifyingglass")}
                                .buttonStyle(.borderedProminent).disabled(fixed || app.locked || desk.query.trimmed.isEmpty || (!desk.useCode && desk.address.trimmed.isEmpty))
                            if fixed {Button("Змінити область"){desk.stop()}.disabled(desk.running)}
                        }
                        if let page=desk.page {
                            Divider()
                            changePanel(page).disabled(desk.running || app.locked)
                        }
                        Divider()
                        Text("Журнал").font(.headline)
                        ForEach(Array(desk.log.enumerated()),id:\.offset) {index,line in
                            Label(line,systemImage:index==0 ? "circle.fill" : "circle")
                                .font(.caption).foregroundStyle(index==0 ? Color.primary : Color.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        Divider()
                        Text("Сторінка з входом або складна форма?").font(.callout.bold())
                        Text("Виберіть відкрите вікно для OCR. У чаті запитайте про вікно або натисніть лупу. OCR не змінює поля.").font(.caption).foregroundStyle(.secondary)
                        Button("Вибрати вікно для OCR") {
                            desk.stop();desk.host?.orderOut(nil);app.openChat?();app.configuration = .window
                        }.disabled(app.busy || app.active)
                    }.padding(18).textFieldStyle(.roundedBorder)
                }.frame(width:350)
                Divider()
                VStack(alignment:.leading,spacing:12) {
                    if let tab=desk.browser {
                        Label(desk.page?.address ?? tab.scope.start.absoluteString,systemImage:"lock.shield")
                            .lineLimit(1).textSelection(.enabled).font(.callout)
                        BoundWebView(browser:tab).id(tab.scope.id).allowsHitTesting(false)
                            .frame(minHeight:135,maxHeight:270).clipShape(RoundedRectangle(cornerRadius:9))
                        if !desk.links.isEmpty {
                            ScrollView(.horizontal) {
                                HStack {
                                    ForEach(desk.links,id:\.href){link in
                                        Button(link.label){desk.select(link)}.help(link.href).disabled(desk.running)
                                    }
                                }
                            }.frame(height:32)
                        }
                    }
                    if desk.hits.isEmpty {
                        Spacer()
                        VStack(spacing:12) {
                            Image(systemName:"doc.text.magnifyingglass").font(.system(size:40)).foregroundStyle(Color.lagoon)
                            Text("Джерела для відповіді").font(.title2.bold())
                            Text("Пошук за текстом сторінки та посиланнями в межах її домену й папки. Запит лишається на Mac.").multilineTextAlignment(.center).frame(maxWidth:350).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity)
                        Spacer()
                    } else {
                        HStack {
                            Text("Джерела · \(desk.hits.count)").font(.headline)
                            Spacer()
                            if desk.useCode {
                                Picker("Редактор",selection:$desk.editor){
                                    ForEach(IDEBridge.allCases,id:\.self){Text($0.rawValue).tag($0).disabled(!$0.installed)}
                                }.fixedSize()
                            }
                        }
                        ScrollView {
                            VStack(alignment:.leading,spacing:9) {
                                ForEach(desk.hits){hit in
                                    VStack(alignment:.leading,spacing:5) {
                                        HStack {
                                            Label(hit.title,systemImage:hit.workTab==nil ? "chevron.left.forwardslash.chevron.right" : "globe")
                                                .lineLimit(1).font(.callout.bold()).foregroundStyle(Color.lagoon)
                                            Spacer()
                                            if let line=hit.line {
                                                Button("Рядок \(line) ↗"){desk.openEditor(hit)}.disabled(desk.running || !desk.editor.installed)
                                            }
                                        }
                                        Text(hit.detail).lineLimit(4).textSelection(.enabled).font(.callout)
                                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                                     .background(.background,in:RoundedRectangle(cornerRadius:10))
                                }
                            }
                        }
                        if desk.browser != nil {
                            Toggle("Дозволити вибір вебуривків для уточнення з агентом",isOn:$desk.share)
                            Text("Надсилання лише після перегляду й окремого підтвердження в чаті.").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Показати в чаті"){desk.toChat()}.disabled(desk.running || app.busy || app.active || app.voiceRoom)
                    }
                }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.lagoon.opacity(0.065))
            }
        }.background(Color.paper).tint(Color.lagoon).frame(minWidth:810,minHeight:520)
        .animation(reduce ? nil : .easeOut(duration:0.18),value:desk.plan?.id)
        .alert(item:$confirming){plan in
            Alert(title:Text("Підтвердити одну зміну?"),
                  message:Text(summary(plan)),
                  primaryButton:.destructive(Text("Застосувати один раз")){desk.apply(plan)},
                  secondaryButton:.cancel(Text("Скасувати")){desk.discardPlan()})
        }
    }
    func summary(_ p:WebPlan)->String {
        "\(p.scope.environment.rawValue) · \(p.scope.site)\n\(p.address.absoluteString)\nPOST → \(p.field.action)\n\(p.field.key)  \(p.field.old) → \(p.value)\nЩоб повернути, підготуйте \(p.field.key) = \(p.field.old)."
    }
    @ViewBuilder func changePanel(_ page:PageData)->some View {
        if !desk.site.isEmpty,page.site==desk.site,page.environment==desk.environment.rawValue,
           !page.fields.isEmpty,Set(page.fields.map(\.key)).count==page.fields.count {
            Text("Зміна налаштування").font(.headline)
            HStack {
                Picker("Поле",selection:Binding(get:{desk.key},set:desk.choose)) {
                    ForEach(page.fields,id:\.key){f in Text(f.key+" · "+f.old).tag(f.key)}
                }.labelsHidden()
                if let field=page.fields.first(where:{$0.key==desk.key}) {
                    Picker("Нове",selection:Binding(get:{desk.desired},set:{desk.discardPlan();desk.desired=$0})){
                        ForEach(field.choices.filter{$0 != field.old},id:\.self){Text($0).tag($0)}
                    }.frame(width:116)
                }
            }
            if let plan=desk.plan {
                Text(summary(plan)).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    .padding(10).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.lagoon.opacity(0.1),in:RoundedRectangle(cornerRadius:10))
                if plan.scope.environment == .production {
                    TextField("Введіть PRODUCTION "+plan.scope.site,text:$desk.approval)
                }
                HStack {
                    Button("Застосувати…"){confirming=plan}.buttonStyle(.borderedProminent)
                     .disabled(plan.scope.environment == .production && desk.approval != "PRODUCTION "+plan.scope.site)
                    Button("Скасувати"){desk.discardPlan()}
                }
            } else {Button("Підготувати"){desk.prepare()}}
        } else {
            Text("Лише читання. Зміни доступні для однозначної форми з одним підтримуваним списком, збереженням і підтвердженим сайтом та середовищем.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
