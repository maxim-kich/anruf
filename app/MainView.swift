import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case today, history, memory, settings
    var title: String { ["Heute", "Verlauf", "Was Karl weiß", "Einstellungen"][Self.allCases.firstIndex(of: self)!] }
    var icon: String { ["phone.fill", "clock.fill", "brain.head.profile.fill", "gearshape.fill"][Self.allCases.firstIndex(of: self)!] }
}

struct MainView: View {
    var store: Store
    @State var page: Page? = .today
    var opened: [Int] = []  // for screenshots: a past call
    var body: some View {
        NavigationSplitView {
            List(Page.allCases, id: \.self, selection: $page) { p in Label { Text(p.title) } icon: { Image(systemName: p.icon).foregroundStyle(Color.good) }.padding(.vertical, 3) }
                .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 260)
        } detail: {
            Group {
                switch page {
                case .today, nil: Today(store: store)
                case .history: History(store: store, path: opened)
                case .memory: Memory(store: store)
                case .settings: SettingsPage(store: store)
                }
            }.modifier(Titled(page: page ?? .today))
        }
        .environment(\.locale, german).tint(.good).modifier(Toast(text: store.toast)).frame(minWidth: 700, minHeight: 480)
        .task { while !Task.isCancelled { await store.refresh(); try? await Task.sleep(for: .seconds(15)) } }
    }
}
/// History brings its own pages and titles
private struct Titled: ViewModifier { var page: Page; func body(content: Content) -> some View { if page == .history { content } else { content.page().navigationTitle(page.title) } } }
private extension View { func page() -> some View { formStyle(.grouped).scrollContentBackground(.hidden).frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop().opacity(0.75) } } }

private struct Today: View {
    var store: Store
    @State private var at = Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
    @State private var again = "none"
    @State private var topic = ""
    private let repeats = ["none": "Einmal", "daily": "Jeden Tag", "weekdays": "Montag bis Freitag", "weekly": "Jede Woche"]
    var body: some View {
        Form {
            Section {
                HStack(spacing: 20) {
                    Face(size: 92)
                    VStack(alignment: .leading, spacing: 4) { Text("Karl").font(.system(size: 30, weight: .semibold, design: .rounded)); Text(next).foregroundStyle(.secondary) }
                    Spacer()
                    Button { store.run { try await API.post("/api/call-now") } } label: { Label("Karl anrufen", systemImage: "phone.fill").padding(.horizontal, 6) }.buttonStyle(.glassProminent).tint(.karl).controlSize(.extraLarge)
                }.padding(.vertical, 8)
            }.listRowBackground(Color.clear)
            Section("Nächste Anrufe") {
                ForEach(store.state?.appointments ?? []) { a in
                    LabeledContent {
                        Button(a.repeat == "none" ? "Absagen" : "Nicht mehr wiederholen") { store.run { try await API.post("/api/cancel", ["id": a.id]) } }
                    } label: { Text(when(a.due)); if let r = a.repeat, r != "none" { Text(repeats[r] ?? r) }; if !a.topic.isEmpty { Text(a.topic) } }
                }
                Label(surprises, systemImage: "sparkles").foregroundStyle(.secondary)
            }
            Section("Termin ausmachen") {
                DatePicker("Wann", selection: $at)
                Picker("Wiederholen", selection: $again) { ForEach(["none", "daily", "weekdays", "weekly"], id: \.self) { Text(repeats[$0]!) } }
                TextField("Thema", text: $topic, prompt: Text("Vorstellungsgespräch üben"))
                HStack { Spacer(); Button("Termin speichern", action: save).buttonStyle(.glassProminent).tint(.karl) }
            }
        }
    }
    private var next: String { store.state?.appointments.first.map { "Nächster Anruf: \(when($0.due))" } ?? "Noch kein Termin" }
    private var surprises: String {
        guard let s = store.state else { return "Wird geladen …" }
        if !s.settings.surprise { return "Überraschungsanrufe sind aus." }
        return s.surprises == 0 ? "Heute kommt kein Überraschungsanruf mehr." : "Heute \(s.surprises == 1 ? "kommt noch ein Überraschungsanruf" : "kommen noch \(s.surprises) Überraschungsanrufe"), zwischen \(s.settings.from) und \(s.settings.to) Uhr."
    }
    private func save() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        let body: [String: Any] = ["at": f.string(from: at), "repeat": again, "topic": topic]
        store.run("Karl ruft dich dann an.") { try await API.post("/api/appointments", body); topic = "" }
    }
}

private struct History: View {
    var store: Store
    @State var path: [Int] = []
    var body: some View {
        let calls = store.state?.history ?? []
        NavigationStack(path: $path) {
            Group {
                if calls.isEmpty { ContentUnavailableView("Noch keine Anrufe", systemImage: "phone.badge.clock", description: Text("Hier erscheinen deine Anrufe und ihre Auswertungen.")) } else {
                    Form { Section { ForEach(calls) { c in if c.started != nil { NavigationLink(value: c.id) { row(c) } } else { row(c) } } } }
                }
            }.page().navigationTitle(Page.history.title)
            .navigationDestination(for: Int.self) { id in if let c = calls.first(where: { $0.id == id }) { CallPage(call: c) } }
        }
    }
    private func row(_ c: PastCall) -> some View {
        LabeledContent { Text(["missed": "Verpasst", "declined": "Abgelehnt", "active": "Läuft gerade", "failed": "Keine Verbindung"][c.status] ?? c.minutes) } label: {
            Label { Text(when(c.started ?? c.due)); if let r = c.review { Text(r.summary).lineLimit(1) } } icon: { Image(systemName: c.status == "done" ? "phone.fill" : c.status == "missed" ? "phone.arrow.down.left" : "phone.down").foregroundStyle(c.status == "done" ? AnyShapeStyle(Color.good) : AnyShapeStyle(.secondary)) }
        }.padding(.vertical, 2)
    }
}
/// One past call: what came out of it, or everything that was said
private struct CallPage: View {
    var call: PastCall
    @State private var turns: [Turn] = []
    @State private var talk = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let r = call.review, !talk { ReviewView(review: r) } else {
                    ForEach(Array(turns.enumerated()), id: \.offset) { _, t in
                        Bubble(text: mistakes(t.text, t.fixes), mine: t.role == "you")
                        ForEach(t.fixes, id: \.self) { FixView(fix: $0) }
                    }
                }
            }.frame(maxWidth: 560).padding(20).frame(maxWidth: .infinity)
        }
        .page().navigationTitle(when(call.started ?? call.due)).navigationSubtitle(call.minutes)
        .toolbar { if call.review != nil { ToolbarItem { Picker("Ansicht", selection: $talk) { Text("Auswertung").tag(false); Text("Gespräch").tag(true) }.pickerStyle(.segmented) } } }
        .task { turns = (try? await API.get("/api/turns?id=\(call.id)")) ?? [] }
    }
}

private struct Memory: View {
    var store: Store
    @State private var fact = ""
    @State private var answer = ""
    @State private var importing = false
    private let question = "Schreib alles auf, was du über mich weißt: Arbeit, Projekte, Interessen, Pläne, Menschen und Vorlieben. Nur Text, kurze Zeilen."
    var body: some View {
        let src = store.state?.sources
        Form {
            Section { AboutField(text: store.bind("about", \.about, "")) } header: { Text("Über dich") } footer: { note("Karl liest das vor jedem Anruf und richtet sich danach. Der Text geht an OpenAI.") }
            Section("Aus euren Gesprächen") {
                ForEach(store.state?.facts ?? []) { f in LabeledContent(f.text) { Button("Vergessen") { store.run { try await API.post("/api/facts", ["delete": f.id]) } } } }
                if store.state?.facts.isEmpty ?? true { Text("Noch nichts. Karl merkt sich, was du ihm erzählst. Hier kannst du es löschen.").foregroundStyle(.secondary) }
                HStack { TextField("Hinzufügen", text: $fact, prompt: Text("Ich lerne Gitarre")).labelsHidden().onSubmit(add); Button("Hinzufügen", action: add).disabled(fact.isEmpty) }
            }
            Section {
                Toggle("ChatGPT-Daten in Gesprächen verwenden", isOn: store.bind("use_chatgpt", \.use_chatgpt, true))
                LabeledContent { Button("Kopieren") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(question, forType: .string); store.say("Kopiert") } } label: { Text("1. Frag ChatGPT das"); Text(question) }
                VStack(alignment: .leading) { Text("2. Füge die Antwort ein"); TextEditor(text: $answer).font(.body).scrollContentBackground(.hidden).padding(8).frame(height: 110).background(.background.opacity(0.6), in: .rect(cornerRadius: 12)) }
                HStack {
                    Text(info(src?.chatgpt)).font(.callout).foregroundStyle(.secondary); Spacer()
                    Button("Vergessen") { store.run("ChatGPT-Daten gelöscht") { try await API.post("/api/forget-chatgpt"); answer = "" } }
                    Button("Export importieren …") { importing = true }
                    Button("Antwort speichern") { store.run("Gespeichert") { _ = try await API.raw("/api/import", Data(answer.utf8)) } }.disabled(answer.isEmpty)
                }
            } header: { Text("ChatGPT") } footer: { note("Apps können deine ChatGPT-Erinnerungen nicht selbst lesen. Darum holst du sie hierher.") }
            Section { TextField("Nie ansprechen", text: store.bind("avoid", \.avoid, ""), prompt: Text("Mein alter Arbeitgeber, Namen von Kunden")) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .json, .plainText]) { r in
            store.run("Importiert") { let u = try r.get(); let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }; _ = try await API.raw("/api/import", try Data(contentsOf: u, options: .mappedIfSafe)) }
        }
        .onChange(of: src?.chatgpt.text ?? "", initial: true) { if answer.isEmpty { answer = src?.chatgpt.text ?? "" } }
    }
    private func add() { let f = fact; if !f.isEmpty { store.run { try await API.post("/api/facts", ["add": f]); fact = "" } } }
    private func info(_ c: Sources.Chat?) -> String {
        guard let c, let at = c.at else { return "Noch nichts importiert." }
        return "Gespeichert am \(when(at)): " + [c.text.flatMap { $0.isEmpty ? nil : "eingefügte Erinnerungen" }, c.titles.flatMap { $0.isEmpty ? nil : "\($0.count) Gesprächstitel" }].compactMap { $0 }.joined(separator: " und ")
    }
}
private func note(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }

private struct SettingsPage: View {
    var store: Store
    @State private var models: [GPT] = []
    private let languages = [("German", "Deutsch"), ("English", "Englisch"), ("Russian", "Russisch"), ("Ukrainian", "Ukrainisch"), ("Polish", "Polnisch"), ("Turkish", "Türkisch"), ("Spanish", "Spanisch")]
    private let names = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]
    var body: some View {
        let s = store.state?.settings
        Form {
            Section("Deutsch") {
                Picker("Dein Niveau", selection: store.bind("level", \.level, "A2")) { ForEach(["A1", "A2", "B1", "B2", "C1"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
                Picker("Fehler erklären auf", selection: store.bind("explain", \.explain, "German")) { ForEach(languages, id: \.0) { Text($0.1) } }
                slider("Karls Sprechtempo", "speed", \.speed, 0.6...1.3, 0.1, String(format: "%.1f×", locale: german, s?.speed ?? 0.9))
                slider("Pause, bevor Karl antwortet", "pause", \.pause, 0.8...4, 0.2, String(format: "%.1f s", locale: german, s?.pause ?? 1.6))
            }
            Section {
                Toggle("Karl darf mich überraschend anrufen", isOn: store.bind("surprise", \.surprise, true))
                Group {
                    LabeledContent("Anrufe pro Tag") { Text("\(s?.per_day ?? 1)").monospacedDigit(); Stepper("Anrufe pro Tag", value: store.bind("per_day", \.per_day, 1), in: 1...5).labelsHidden() }
                    DatePicker("Nicht vor", selection: time("from", \.from), displayedComponents: .hourAndMinute)
                    DatePicker("Nicht nach", selection: time("to", \.to), displayedComponents: .hourAndMinute)
                    HStack(spacing: 5) { Text("Tage"); Spacer(); ForEach(0..<7) { day($0, s?.days ?? []) } }
                }.disabled(s?.surprise == false)
            } header: { Text("Überraschungsanrufe") } footer: { note("Karl wartet, wenn dein Mikrofon benutzt wird, der Bildschirm gesperrt ist oder du seit fünf Minuten weg bist.") }
            Section {
                LabeledContent {
                    Link("Nutzung verwalten", destination: .usage).buttonStyle(.glass)
                    Button("Abmelden") { store.run { struct Out: Decodable { var confirmed: Bool }; if try !JSONDecoder().decode(Out.self, from: try await API.post("/api/logout")).confirmed { throw Problem("Hier abgemeldet. OpenAI hat es nicht bestätigt: Trenne Anruf auch in den ChatGPT-Einstellungen.") } } }
                } label: { Text("Du benutzt deinen ChatGPT-Plan"); Text(store.state?.account.email ?? "") }
                Picker("Modell", selection: store.bind("model", \.model, "")) { ForEach(models.contains { $0.id == s?.model } ? models : models + [GPT(id: s?.model ?? "", name: s?.model ?? "")]) { Text($0.name).tag($0.id) } }
            } header: { Text("ChatGPT") }
        }.task { models = (try? await API.get("/api/models")) ?? [] }
    }
    private func slider(_ t: String, _ k: String, _ p: WritableKeyPath<Settings, Double>, _ r: ClosedRange<Double>, _ step: Double, _ shown: String) -> some View {
        let b = store.bind(k, p, r.lowerBound)
        return LabeledContent(t) { HStack { Slider(value: Binding { b.wrappedValue } set: { b.wrappedValue = (($0 / step).rounded() * step * 10).rounded() / 10 }, in: r).frame(width: 190); Text(shown).monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing) } }
    }
    private func day(_ n: Int, _ days: [Int]) -> some View {
        let on = days.contains(n)
        return Button { store.bind("days", \.days, []).wrappedValue = on ? days.filter { $0 != n } : (days + [n]).sorted() } label: {
            Text(names[n]).font(.callout.weight(.medium)).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).frame(width: 42, height: 28).background(on ? AnyShapeStyle(Color.karl.gradient) : AnyShapeStyle(.quaternary), in: .capsule)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func time(_ k: String, _ p: WritableKeyPath<Settings, String>) -> Binding<Date> {
        let b = store.bind(k, p, "10:00")
        return Binding { let x = b.wrappedValue.split(separator: ":").compactMap { Int($0) }; return Calendar.current.date(bySettingHour: x.first ?? 10, minute: x.last ?? 0, second: 0, of: Date()) ?? Date() }
            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); b.wrappedValue = String(format: "%02d:%02d", c.hour!, c.minute!) }
    }
}
