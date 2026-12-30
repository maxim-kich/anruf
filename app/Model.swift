import AppKit
import SwiftUI

// What the local server sends
struct Settings: Codable, Equatable {
    var level, explain, model, from, to, about, avoid: String
    var speed, pause: Double
    var per_day: Int
    var surprise, use_chatgpt: Bool
    var days: [Int]
}
struct Appointment: Codable, Identifiable, Equatable { var id: Int; var due: Double; var topic: String; var `repeat`: String? }
struct Fix: Codable, Hashable {
    var said, better: String, rule: String?, why: String  // older calls have no rule

    static func words(_ s: String) -> [String] { s.split(whereSeparator: \.isWhitespace).map(String.init) }
    private static func bare(_ w: String) -> String { w.lowercased().trimmingCharacters(in: .punctuationCharacters) }  // capitals and commas can't be heard
    /// Which words of `said` are wrong, and which words of `better` are new
    var changed: (wrong: Set<Int>, new: Set<Int>) {
        var wrong: Set<Int> = [], new: Set<Int> = []
        for c in Self.words(better).map(Self.bare).difference(from: Self.words(said).map(Self.bare)) {
            switch c { case .remove(let i, _, _): wrong.insert(i); case .insert(let i, _, _): new.insert(i) }
        }
        return (wrong, new)
    }
    /// The wrong words of all corrections, as places in the whole sentence
    static func wrong(in text: String, _ fixes: [Fix]) -> Set<Int> {
        let all = words(text).map(bare); var found: Set<Int> = []
        for f in fixes {
            let part = words(f.said).map(bare); guard !part.isEmpty, part.count <= all.count else { continue }
            if let at = (0...(all.count - part.count)).first(where: { Array(all[$0..<($0 + part.count)]) == part }) { found.formUnion(f.changed.wrong.map { $0 + at }) }
        }
        return found
    }
}
struct Review: Codable {
    struct Practice: Codable, Hashable { var task, answer: String }
    struct Word: Codable, Hashable { var de, meaning: String }
    var summary, went_well: String
    var practice: [Practice]
    var words: [Word]
    // From here on: missing in older calls
    struct Scores: Codable { var grammar, vocabulary, fluency, understanding: Int }
    struct Natural: Codable, Hashable { var said, better, why: String }
    struct Mistake: Codable, Hashable { var rule: String; var fixes: [Fix] }
    var seconds, answers, questions: Int?
    var level: String?, scores: Scores?, natural: [Natural]?, mistakes: [Mistake]?
}
struct PastCall: Codable, Identifiable {
    var id: Int; var status: String; var due: Double; var started, ended: Double?; var review: Review?
    var minutes: String { "\(max(1, Int((((ended ?? 0) - (started ?? 0)) / 60).rounded()))) Min." }
}
struct Turn: Codable { var role, text, corrections: String; var fixes: [Fix] { (try? JSONDecoder().decode([Fix].self, from: Data(corrections.utf8))) ?? [] } }
struct Fact: Codable, Identifiable { var id: Int; var text: String }
struct Sources: Codable { struct Chat: Codable { var text: String?; var titles: [String]?; var at: Double? }; var chatgpt: Chat }
struct Account: Codable { var on, plan, waiting: Bool; var email: String; var error: String? }
struct GPT: Codable, Identifiable { var id, name: String }
struct ServerState: Codable { var settings: Settings; var account: Account; var onboarded: Bool; var appointments: [Appointment]; var surprises: Int; var history: [PastCall]; var facts: [Fact]; var sources: Sources }

struct Problem: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

enum API {
    static let token = UUID().uuidString + UUID().uuidString
    static var port = 0
    static func request(_ path: String, _ body: Data?) -> URLRequest {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 90)
        r.httpMethod = body == nil ? "GET" : "POST"; r.httpBody = body; r.setValue(token, forHTTPHeaderField: "X-Token")
        return r
    }
    static func check(_ r: URLResponse, _ d: Data) throws {
        if (r as? HTTPURLResponse)?.statusCode == 200 { return }
        throw Problem((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["error"] as? String ?? "Da ist etwas schiefgegangen.")
    }
    static func raw(_ path: String, _ body: Data? = nil) async throws -> Data {
        let (d, r) = try await URLSession.shared.data(for: request(path, body)); try check(r, d); return d
    }
    static func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T { try JSONDecoder().decode(T.self, from: try await raw(path)) }
    @discardableResult static func post(_ path: String, _ body: [String: Any] = [:]) async throws -> Data { try await raw(path, try JSONSerialization.data(withJSONObject: body)) }
    /// One JSON object per line, as they arrive.
    static func lines(_ path: String, _ body: Data) async throws -> AsyncLineSequence<URLSession.AsyncBytes> {
        let (b, r) = try await URLSession.shared.bytes(for: request(path, body))
        if (r as? HTTPURLResponse)?.statusCode != 200 { var d = Data(); for try await x in b { d.append(x) }; try check(r, d) }
        return b.lines
    }
}

@MainActor @Observable final class Store {
    var state: ServerState?
    var toast: String?
    @ObservationIgnored private var saving: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func say(_ s: String) { withAnimation { toast = s }; toastTask?.cancel(); toastTask = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { withAnimation { toast = nil } } } }
    func refresh() async {
        guard saving.isEmpty else { return }  // don't overwrite what they are changing
        do { let s: ServerState = try await API.get("/api/state"); if saving.isEmpty { state = s } } catch { say(error.localizedDescription) }
    }
    func run(_ done: String? = nil, _ f: @escaping () async throws -> Void) {
        Task { do { try await f(); if let done { say(done) } } catch { say(error.localizedDescription) }; await refresh() }
    }
    func login() {
        run { struct Page: Decodable { var url: URL }; let p = try JSONDecoder().decode(Page.self, from: try await API.post("/api/login")); if !testing { NSWorkspace.shared.open(p.url) } }
    }
    /// A setting that shows at once and is saved a moment after the last change.
    func bind<T: Equatable>(_ key: String, _ path: WritableKeyPath<Settings, T>, _ fallback: T) -> Binding<T> {
        Binding { self.state?.settings[keyPath: path] ?? fallback } set: { v in
            guard self.state != nil, self.state!.settings[keyPath: path] != v else { return }
            self.state!.settings[keyPath: path] = v
            self.saving[key]?.cancel()
            self.saving[key] = Task {
                try? await Task.sleep(for: .milliseconds(400)); if Task.isCancelled { return }
                do { try await API.post("/api/settings", [key: v]) } catch { self.say(error.localizedDescription) }
                if Task.isCancelled { return }
                self.saving[key] = nil; await self.refresh()
            }
        }
    }
}

let german = Locale(identifier: "de_DE")
private let whenFormat: DateFormatter = { let f = DateFormatter(); f.locale = german; f.dateFormat = "EE, d. MMM 'um' HH:mm"; return f }()
func when(_ t: Double) -> String { whenFormat.string(from: Date(timeIntervalSince1970: t)) }
