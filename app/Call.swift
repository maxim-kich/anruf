import AVFoundation
import SwiftUI

/// One phone call. Half duplex: it only listens on your turn, so Karl never hears himself.
@MainActor @Observable final class Call: NSObject, AVAudioPlayerDelegate {
    enum Phase { case ringing, connect, karl, you, hear, think, type, ended }
    struct Entry: Identifiable {
        enum Kind { case karl, mine, appointment, note }
        let id = UUID(); var kind: Kind; var text: String
        var fixes: [Fix] = [], appt: Appointment?, micHelp = false, usage = false, done = false
    }
    let id: Int, kind: String
    var phase = Phase.ringing
    var entries: [Entry] = []
    var review: Review?
    var writing = false
    var sure = ""  // live words that are settled
    var open = ""  // live words that may still change
    var level = 0.0
    var muted = false
    var typing = false
    var toast: String?
    var started: Date?
    var length: TimeInterval?
    @ObservationIgnored var answered: () -> Void = {}
    @ObservationIgnored var silence: () -> Void = {}
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var openMain: () -> Void = {}

    @ObservationIgnored private var mic: Mic?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var played: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var pause = 1.6
    // What they are saying now: a name for it, sound not yet sent, and the request on its way
    @ObservationIgnored private var utt = 0
    @ObservationIgnored private var outbox: [Int16] = []
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var before: [[Int16]] = []
    @ObservationIgnored private var recent: [(e: Double, dt: Double)] = []  // loudness of the last 4 s; its quietest moment is the room
    @ObservationIgnored private var loud = 0.0
    @ObservationIgnored private var quiet = 0.0
    @ObservationIgnored private var spoken = 0.0
    @ObservationIgnored private var speechAt = Date()
    var over: Bool { phase == .ended }
    var live: Bool { !(sure + open).isEmpty }
    var status: String {
        switch phase {
        case .ringing: ["appointment": "ruft an, wie abgemacht", "surprise": "ruft an"][kind] ?? "Es klingelt …"
        case .connect: "Verbinden …"
        case .karl: "spricht"
        case .you: muted ? "Stumm" : "Du bist dran, sprich einfach"
        case .hear: "hört zu …"
        case .think: "überlegt …"
        case .type: "Du bist dran, schreib unten"
        case .ended: "Anruf beendet"
        }
    }

    init(id: Int, kind: String) { self.id = id; self.kind = kind }

    func say(_ s: String) { withAnimation { toast = s }; Task { try? await Task.sleep(for: .seconds(4)); if toast == s { withAnimation { toast = nil } } } }
    /// A plan limit stays on screen with a way to manage it; anything else is a short message
    private func trouble(_ e: Error, stay: Bool = false) {
        let t = e.localizedDescription, limit = t.hasPrefix("Ein Limit deines ChatGPT-Plans")
        if stay || limit { add(Entry(kind: .note, text: t, usage: limit)) } else { say(t) }
    }
    private func add(_ e: Entry) { withAnimation(.snappy) { entries.append(e) } }

    func prepare() async {
        do {
            pause = (try await API.get("/api/state", as: ServerState.self)).settings.pause
            try await API.post("/api/call", ["id": id, "action": "prepare"])
            if kind == "manual" { await answer() }
        } catch { say(error.localizedDescription) }
    }

    func decline() { silence(); Task { _ = try? await API.post("/api/call", ["id": id, "action": "decline"]); close() } }

    func answer() async {
        guard phase == .ringing else { return }
        answered(); withAnimation(.smooth) { phase = .connect }
        let m = Mic(); m.heard = { [weak self] s in MainActor.assumeIsolated { self?.heard(s) } }
        async let ready: Bool = { do { try await m.start(); return true } catch { return false } }()
        do {
            struct First: Decodable { var reply, audio: String }
            let f = try JSONDecoder().decode(First.self, from: try await API.post("/api/call", ["id": id, "action": "answer"]))
            let ok = await ready
            if over { return m.stop() }
            if ok { mic = m } else { add(Entry(kind: .note, text: "Die App darf dein Mikrofon nicht benutzen. Du kannst schreiben oder es erlauben und noch einmal anrufen.", micHelp: true)) }
            started = Date(); add(Entry(kind: .karl, text: f.reply))
            await play(f.audio); if phase == .karl { mine() }
        } catch {
            _ = await ready; m.stop(); shutdown(); trouble(error, stay: true)
        }
    }

    private func mine() { if over { return }; phase = mic == nil ? .type : .you; if phase == .type { typing = true }; if !muted, phase == .you { mic?.speakFake?() } }

    private func play(_ b64: String) async {
        phase = .karl
        guard let d = Data(base64Encoded: b64), let p = try? AVAudioPlayer(data: d) else { return }
        player = p; p.delegate = self; if testing { p.volume = 0 }
        await withCheckedContinuation { c in played = c; if !p.play() { finished() } }
    }
    private func finished() { played?.resume(); played = nil }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully f: Bool) { DispatchQueue.main.async { self.finished() } }

    // MARK: listening
    private func heard(_ s: [Int16]) {
        let e = (s.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) } / Double(s.count)).squareRoot(), dt = Double(s.count) / 16000
        recent.append((e, dt)); while recent.reduce(0, { $0 + $1.dt }) > 4 { recent.removeFirst() }
        let room = min(recent.map(\.e).min()!, 0.02)
        guard !muted, phase == .you || phase == .hear else { before = []; loud = 0; if level != 0 { level = 0 }; return }
        level = e
        if phase == .you {
            before.append(s); while before.reduce(0, { $0 + $1.count }) > 11200 { before.removeFirst() }  // the last 0.7 s, so soft first words aren't lost
            loud = e > max(0.002, room * 3) ? loud + dt : max(0, loud - dt)
            if loud > 0.15 { utt += 1; outbox = before.flatMap { $0 }; before = []; quiet = 0; spoken = 0; phase = .hear; speechAt = Date(); send() }
        } else {
            outbox += s; send()
            spoken += dt; quiet = e > max(0.0015, room * 2) ? 0 : quiet + dt
            if quiet > pause || spoken > 60 { finish() }
        }
    }
    private func takeOutbox() -> Data { let d = outbox.withUnsafeBufferPointer { Data(buffer: $0) }; outbox = []; return d }

    /// Live text: sound goes to the speech engine in small pieces while you talk, and the words come back.
    private func send() {
        guard sending == nil, phase == .hear, outbox.count >= 1600 else { return }
        let u = utt, d = takeOutbox()
        sending = Task {
            struct Live: Decodable { var text, open: String }
            let r: Live?
            do { r = try JSONDecoder().decode(Live.self, from: try await API.raw("/api/hear?id=\(id)&u=\(u)", d)) } catch { r = nil; if testing { print("FAIL live text:", error) } }
            if let r, u == utt, phase == .hear || phase == .think, r.text != sure || r.open != open {
                sure = r.text; open = r.open
                if testing { print("live \(String(format: "%.1f", Date().timeIntervalSince(speechAt)))s after speech starts: \(sure) \(open)") }
            }
            sending = nil; send()
        }
    }
    func finish() {
        guard phase == .hear else { return }
        phase = .think; loud = 0
        Task { let u = utt; await sending?.value; if !over { await turn("/api/turn?id=\(id)&u=\(u)", takeOutbox()) } }
    }
    private func discard() { utt += 1; outbox = []; loud = 0; sure = ""; open = "" }

    func toggleMute() { muted.toggle(); if phase == .hear { discard(); phase = .you } }

    // MARK: turns
    func type(_ text: String, fixing: Entry.ID? = nil) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        guard [.you, .type, .hear].contains(phase) else { say("Warte, bis Karl fertig ist."); return false }
        discard()
        let body = try! JSONSerialization.data(withJSONObject: ["id": id, "text": t, "fix": fixing != nil])
        phase = .think; Task { await turn("/api/text", body, replacing: fixing) }
        return true
    }
    var lastMine: Entry.ID? { entries.last { $0.kind == .mine }?.id }

    private func turn(_ path: String, _ body: Data, replacing: Entry.ID? = nil) async {
        struct Line: Decodable { var you, reply, audio, error: String?; var corrections: [Fix]?; var appointment: Appointment?; var hang_up: Bool? }
        phase = .think
        var box: Entry.ID?, voice: Task<Void, Never>?, end = false
        do {
            for try await l in try await API.lines(path, body) {
                let o = try JSONDecoder().decode(Line.self, from: Data(l.utf8)); if over { continue }
                if let y = o.you {
                    sure = ""; open = ""
                    if y.isEmpty { say("Karl hat dich nicht verstanden. Sag es noch einmal."); continue }
                    if let replacing { entries.removeAll { $0.id == replacing } }
                    let e = Entry(kind: .mine, text: y); entries.append(e); box = e.id
                }
                if let r = o.reply { add(Entry(kind: .karl, text: r)); let a = o.audio ?? ""; voice = Task { await play(a) } }
                if let c = o.corrections {
                    if let i = entries.firstIndex(where: { $0.id == box }) { withAnimation(.snappy) { entries[i].fixes = c } }
                    if let a = o.appointment { add(Entry(kind: .appointment, text: "Karl ruft dich an: \(when(a.due))" + (a.topic.isEmpty ? "" : " (\(a.topic))"), appt: a)) }
                    end = o.hang_up ?? false
                }
                if let e = o.error { throw Problem(e) }
            }
        } catch { sure = ""; open = ""; if !over { trouble(error) } }
        await voice?.value
        if over { return }
        if end { await hangUp() } else { mine() }
    }

    func undo(_ e: Entry) {
        guard let a = e.appt, let i = entries.firstIndex(where: { $0.id == e.id }) else { return }
        Task { do { try await API.post("/api/cancel", ["id": a.id]); entries[i].text = "Termin abgesagt."; entries[i].done = true } catch { say(error.localizedDescription) } }
    }

    // MARK: ending
    func shutdown() { length = started.map { Date().timeIntervalSince($0) }; phase = .ended; player?.stop(); finished(); mic?.stop(); mic = nil; level = 0; sure = ""; open = "" }
    func hangUp() async {
        if over { return }
        shutdown(); writing = true
        struct Ended: Decodable { var review: Review? }
        do {
            let r = try JSONDecoder().decode(Ended.self, from: try await API.post("/api/call", ["id": id, "action": "end"])).review
            writing = false; if r == nil { return close() }
            withAnimation(.smooth) { review = r }
        } catch { writing = false; add(Entry(kind: .note, text: "Diesmal keine Auswertung: " + error.localizedDescription)) }
    }
}
