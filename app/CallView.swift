import SwiftUI

/// The call once you talk: a compact window
struct CallView: View {
    var call: Call
    var body: some View {
        ZStack { Backdrop(); Talking(call: call) }
            .modifier(Toast(text: call.toast, bottom: 104)).tint(.good).frame(minWidth: 320, minHeight: 400)
            .environment(\.appearsActive, true)  // the call can sit in the background and must not look switched off
    }
}

/// The phone rings: a glass banner the size of a Mac notification. Nothing moves, so it costs no power.
struct RingView: View {
    static let size = CGSize(width: 344, height: 68)
    var call: Call
    var body: some View {
        HStack(spacing: 11) {
            Face(size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text("Karl").font(.headline)
                Text(call.toast ?? call.status).font(.callout).opacity(0.75).lineLimit(2)
            }
            Spacer(minLength: 4)
            PhoneButton(title: "Ablehnen", icon: "phone.down.fill", tint: .hangUp, size: 36, named: false) { call.decline() }
            PhoneButton(title: "Annehmen", icon: "phone.fill", tint: .answer, size: 36, named: false) { Task { await call.answer() } }
        }
        .padding(.horizontal, 13).frame(width: Self.size.width, height: Self.size.height).glassEffect(.regular, in: .rect(cornerRadius: 24))
        .environment(\.appearsActive, true)
    }
}

private struct Talking: View {
    var call: Call
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 10) {
                    if let r = call.review { ReviewView(review: r) } else {
                        ForEach(call.entries) { EntryView(call: call, entry: $0) }
                        if call.live { Bubble(text: Text("\(Text(call.sure + (call.sure.isEmpty || call.open.isEmpty ? "" : " ")))\(Text(call.open).foregroundStyle(.white.opacity(0.78)))"), mine: true) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(.horizontal, 14).padding(.vertical, 8)
            }
            .onChange(of: "\(call.entries.count) \(call.entries.last?.fixes.count ?? 0) \(call.sure) \(call.open) \(call.typing)") { withAnimation(.smooth) { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: call.review == nil) { scroll.scrollTo("end", anchor: .top) }
        }
        .defaultScrollAnchor(.top)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
    private var header: some View {
        HStack(spacing: 9) {
            Face(size: 32)
            VStack(alignment: .leading, spacing: 1) { Text("Karl").font(.headline); Text(call.status).font(.callout).foregroundStyle(.secondary).contentTransition(.opacity).accessibilityAddTraits(.updatesFrequently) }
            Spacer()
            if let s = call.started {
                Group { if let l = call.length { Text(Duration.seconds(l).formatted(.time(pattern: .minuteSecond))) } else { Text(s, style: .timer) } }.monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 7).padding(.trailing, 15).padding(.vertical, 6).glassEffect(.regular, in: .capsule).padding(.horizontal, 12).padding(.bottom, 4)
    }
    @ViewBuilder private var footer: some View {
        if call.over {
            HStack(spacing: 12) {
                if call.writing { ProgressView().controlSize(.small); Text("Auswertung wird geschrieben …").foregroundStyle(.secondary) } else {
                    Button { call.openMain() } label: { Text("Zur Übersicht").frame(maxWidth: .infinity) }.buttonStyle(.glass).tint(nil)
                    Button { call.close() } label: { Text("Schließen").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).tint(.karl)
                }
            }.controlSize(.large).frame(height: 32).padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 6)
        } else {
            VStack(spacing: 8) {
                Wave(level: call.level, on: call.phase == .hear)
                if call.typing {
                    HStack(spacing: 8) {
                        TextField("Schreiben statt sprechen", text: $draft).textFieldStyle(.plain).focused($focused).onSubmit(sendDraft).padding(.horizontal, 12).frame(height: 28).background(.background.opacity(0.7), in: .capsule)
                        Button(action: sendDraft) { Image(systemName: "arrow.up").fontWeight(.semibold) }.buttonStyle(.glassProminent).tint(.karl).buttonBorderShape(.circle).accessibilityLabel("Senden").disabled(draft.isEmpty)
                    }.padding(.horizontal, 14)
                }
                HStack(alignment: .top, spacing: 24) {
                    PhoneButton(title: call.muted ? "Ton an" : "Stumm", icon: call.muted ? "mic.slash.fill" : "mic.fill", tint: nil, on: call.muted) { call.toggleMute() }
                    PhoneButton(title: "Schreiben", icon: "keyboard", tint: nil, on: call.typing) { withAnimation(.snappy) { call.typing.toggle() }; focused = call.typing }
                    PhoneButton(title: "Fertig", icon: "checkmark", tint: nil) { call.finish() }.disabled(call.phase != .hear)
                    PhoneButton(title: "Auflegen", icon: "phone.down.fill", tint: .hangUp) { Task { await call.hangUp() } }
                }
            }
            .padding(.vertical, 10).frame(maxWidth: .infinity).glassEffect(.regular, in: .rect(cornerRadius: 24)).padding(10)
        }
    }
    private func sendDraft() { if call.type(draft) { draft = "" } }
}

private struct Wave: View {
    var level: Double, on: Bool
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<11) { i in
                let shape = 1 - abs(Double(i) - 5) / 7, wobble = 0.65 + 0.35 * sin(Double(i) * 2.1 + level * 90)
                Capsule().fill(on ? AnyShapeStyle(Color.karl.gradient) : AnyShapeStyle(.tertiary)).frame(width: 4, height: 4 + 14 * min(1, level * 9) * shape * wobble)
            }
        }.frame(height: 18).animation(.linear(duration: 0.08), value: level).accessibilityHidden(true)
    }
}

private struct EntryView: View {
    var call: Call, entry: Call.Entry
    @State private var fixing = false
    @State private var text = ""
    var body: some View {
        switch entry.kind {
        case .karl: Bubble(text: Text(entry.text), mine: false)
        case .mine:
            VStack(alignment: .trailing, spacing: 7) {
                if fixing {
                    HStack { TextField("Was du wirklich gesagt hast", text: $text).textFieldStyle(.roundedBorder).onSubmit(send); Button("Ändern", action: send).buttonStyle(.glassProminent).tint(.karl) }
                } else {
                    Bubble(text: mistakes(entry.text, entry.fixes), mine: true)
                    if entry.id == call.lastMine, !call.over {
                        Button("Falsch verstanden?") { if [.you, .type].contains(call.phase) { text = entry.text; fixing = true; call.phase = .type } else { call.say("Warte, bis Karl fertig ist.") } }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).padding(.trailing, 4)
                    }
                }
                ForEach(entry.fixes, id: \.self) { FixView(fix: $0) }
            }
        case .appointment, .note:
            HStack {
                Label(entry.text, systemImage: entry.kind == .note ? "exclamationmark.circle" : entry.done ? "calendar.badge.minus" : "calendar.badge.checkmark").fixedSize(horizontal: false, vertical: true)
                Spacer()
                if entry.micHelp { Button("Einstellungen öffnen") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) } }
                if entry.usage { Link("Nutzung verwalten", destination: .usage) }
                if entry.appt != nil, !entry.done { Button("Absagen") { call.undo(entry) } }
            }.buttonStyle(.glass).tint(nil).padding(.horizontal, 12).padding(.vertical, 8).background(.background.opacity(0.62), in: .rect(cornerRadius: 14))
        }
    }
    private func send() { if call.type(text, fixing: entry.id) { fixing = false } }
}
