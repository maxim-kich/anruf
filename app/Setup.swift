import AVFoundation
import CryptoKit
import SwiftUI

/// Fetches what is too big for the app itself: Python, the speech engines and the voice. Every file has a fixed version and checksum.
@MainActor @Observable final class Installer {
    struct Item { var name, url, sha: String; var bytes: Int64; var unpacked: Int64? }  // unpacked: size after gunzip
    static let tiny = "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/"
    static let voice = "https://huggingface.co/rhasspy/piper-voices/resolve/b35e8d70c72a6e090b48d2886a80bce91d8a9593/de/de_DE/thorsten/medium/de_DE-thorsten-medium.onnx"
    static let models = [
        Item(name: "fr-de.tzf", url: tiny + "fr-de.tzf.gz", sha: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226", bytes: 32_274_593, unpacked: 37_013_290),
        Item(name: "silero_vad.onnx", url: tiny + "silero_vad.onnx.gz", sha: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13", bytes: 1_936_861, unpacked: 2_204_103),
        Item(name: "voice.onnx", url: voice, sha: "fd270eb3d1ebf91d763f8a0f949b1b1bebdfefaea18c3aaf8577dd34536e064f", bytes: 63_221_984),
        Item(name: "voice.onnx.json", url: voice + ".json", sha: "e5bb7410dcbbcc0be6f4544f6bc66612b315ab5cb3099ec44bb46d860bc7cca9", bytes: 6_455)]
    static let uv = Item(name: "uv.tar.gz", url: "https://github.com/astral-sh/uv/releases/download/0.14.0/uv-aarch64-apple-darwin.tar.gz", sha: "9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1", bytes: 14_761_448)
    static let pythonBytes: Int64 = 75_000_000  // roughly what uv then downloads: Python and three packages

    let home: URL
    var running = false
    var done = 0.0
    var error: String?
    private(set) var ready = false
    @ObservationIgnored private var active: [URLSessionDownloadTask] = []
    @ObservationIgnored private var finished: Int64 = 0

    init(home: URL) { self.home = home; ready = check() }
    private var python: URL { home.appendingPathComponent("venv/bin/python") }
    private func have(_ i: Item) -> Bool { (try? FileManager.default.attributesOfItem(atPath: home.appendingPathComponent("models/" + i.name).resolvingSymlinksInPath().path)[.size] as? Int64) == (i.unpacked ?? i.bytes) }
    private var havePython: Bool {
        let lib = home.appendingPathComponent("venv/lib/python3.12/site-packages")
        return FileManager.default.isExecutableFile(atPath: python.path) && ["piper_tts-1.9.3", "onnxruntime-1.32.0", "numpy-2.6.0"].allSatisfy { FileManager.default.fileExists(atPath: lib.appendingPathComponent($0 + ".dist-info/RECORD").path) }
    }
    func check() -> Bool { havePython && Self.models.allSatisfy(have) }

    func install() {
        guard !running else { return }
        running = true; error = nil; done = 0; finished = 0
        Task {
            let items = Self.models.filter { !have($0) }, py = !havePython
            let total = Double(items.reduce(0) { $0 + $1.bytes } + (py ? Self.uv.bytes + Self.pythonBytes : 0))
            let meter = Task { while !Task.isCancelled { done = min(0.99, Double(finished + active.reduce(0) { $0 + $1.countOfBytesReceived }) / max(1, total)); try? await Task.sleep(for: .milliseconds(200)) } }
            do {
                try FileManager.default.createDirectory(at: home.appendingPathComponent("models"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try await withThrowingTaskGroup(of: Void.self) { g in
                    for i in items { g.addTask { try await self.model(i) } }
                    if py { g.addTask { try await self.installPython() } }
                    try await g.waitForAll()
                }
                ready = check(); if !ready { throw Problem("Es fehlen noch Dateien. Versuch es noch einmal.") }
                done = 1
            } catch { self.error = (error as? URLError).map { _ in "Keine Verbindung. Prüfe dein Internet und versuch es noch einmal." } ?? error.localizedDescription }
            meter.cancel(); active.forEach { $0.cancel() }; active = []; running = false
        }
    }

    /// Downloads one file and checks it. The caller moves it away.
    private func fetch(_ i: Item) async throws -> URL {
        let keep = home.appendingPathComponent("models/\(i.name).part")
        var task: URLSessionDownloadTask?
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let t = URLSession.shared.downloadTask(with: URL(string: i.url)!) { f, r, e in
                    do {
                        guard let f else { throw e ?? URLError(.unknown) }
                        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("Eine Datei ist gerade nicht erreichbar. Versuch es später noch einmal.") }
                        try? FileManager.default.removeItem(at: keep); try FileManager.default.moveItem(at: f, to: keep); c.resume()
                    } catch { c.resume(throwing: error) }
                }
                task = t; active.append(t); t.resume()
            }
        } onCancel: { Task { @MainActor in self.active.forEach { $0.cancel() } } }
        let sum = try await Task.detached { SHA256.hash(data: try Data(contentsOf: keep, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined() }.value
        guard sum == i.sha else { try? FileManager.default.removeItem(at: keep); throw Problem("Eine Datei ist nicht richtig angekommen. Versuch es noch einmal.") }
        active.removeAll { $0 === task }; finished += i.bytes
        return keep
    }
    private func model(_ i: Item) async throws {
        var f = try await fetch(i); let to = home.appendingPathComponent("models/" + i.name)
        if i.unpacked != nil {
            let gz = f.deletingPathExtension().appendingPathExtension("gz"); try? FileManager.default.removeItem(at: gz); try FileManager.default.moveItem(at: f, to: gz)
            try await run("/usr/bin/gunzip", ["-f", gz.path]); f = gz.deletingPathExtension()
        }
        if f != to { try? FileManager.default.removeItem(at: to); try FileManager.default.moveItem(at: f, to: to) }
    }
    private func installPython() async throws {
        let tar = try await fetch(Self.uv), tmp = FileManager.default.temporaryDirectory.appendingPathComponent("anruf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp); try? FileManager.default.removeItem(at: tar) }
        try await run("/usr/bin/tar", ["-xzf", tar.path, "-C", tmp.path])
        let uv = tmp.appendingPathComponent("uv-aarch64-apple-darwin/uv").path, venv = home.appendingPathComponent("venv").path
        let e = ["UV_PYTHON_INSTALL_DIR": home.appendingPathComponent("python").path, "UV_CACHE_DIR": tmp.appendingPathComponent("cache").path, "UV_NO_CONFIG": "1", "UV_LINK_MODE": "copy", "UV_PYTHON_INSTALL_BIN": "0"]
        try await run(uv, ["venv", "-q", "--clear", "--managed-python", "--python", "3.12", venv], e)
        try await run(uv, ["pip", "install", "-q", "--python", venv + "/bin/python", "--require-hashes", "--only-binary", ":all:", "-r", Bundle.main.resourceURL!.appendingPathComponent("app/requirements.txt").path], e)
        finished += Self.pythonBytes
    }
    private func run(_ tool: String, _ args: [String], _ extra: [String: String] = [:]) async throws {
        let p = Process(), err = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardError = err; p.standardOutput = FileHandle.nullDevice
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()].merging(extra) { $1 }
        let said = try await Task.detached { try p.run(); let d = err.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self) }.value
        guard p.terminationStatus == 0 else { throw Problem("Beim Einrichten ist etwas schiefgegangen: " + said.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)) }
    }
}

extension URL { static let usage = URL(string: "https://chatgpt.com/settings/usage")! }

/// OpenAI's own look for this button
struct ChatGPTButton: View {
    static let logo = Bundle.main.image(forResource: "chatgpt.svg") ?? NSImage()
    var action: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { Image(nsImage: Self.logo).renderingMode(.template).resizable().frame(width: 20, height: 20); Text("Mit ChatGPT fortfahren").font(.system(size: 15, weight: .medium)) }
                .foregroundStyle(scheme == .dark ? .black : .white).padding(.horizontal, 22).frame(height: 44).background(scheme == .dark ? .white : .black, in: .capsule).contentShape(.capsule)
        }.buttonStyle(.plain)
    }
}

/// Your own words for Karl: interests, everyday life, what you need German for
struct AboutField: View {
    @Binding var text: String
    var body: some View {
        TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(8).frame(height: 96).background(.background.opacity(0.6), in: .rect(cornerRadius: 12))
            .overlay(alignment: .topLeading) { if text.isEmpty { Text("Zum Beispiel: Ich bin Koch und spiele gern Gitarre. Ich will Vorstellungsgespräche üben und habe Probleme mit dem Dativ.").foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false) } }
            .multilineTextAlignment(.leading).accessibilityLabel("Über dich")
            .onChange(of: text) { if text.count > 4000 { text = String(text.prefix(4000)) } }
    }
}

/// First start: get the engines, connect ChatGPT, say how you want to be called.
struct Onboarding: View {
    enum Step: Int { case hello, chatgpt, you, mic }
    var store: Store, setup: Installer
    var fixed: Step?  // for screenshots
    var finish: () -> Void
    @State private var level = "A2"
    @State private var surprise: Bool?
    @State private var about = ""
    @State private var asked = false
    @State private var answered = false
    private var step: Step {
        if let fixed { return fixed }
        if !setup.ready || store.state == nil { return .hello }
        if store.state?.account.plan != true { return .chatgpt }
        return answered ? .mic : .you
    }
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            Group {
                switch step {
                case .hello: hello
                case .chatgpt: chatgpt
                case .you: you
                case .mic: mic
                }
            }.frame(width: 430).transition(.opacity)
            Spacer(minLength: 20)
            HStack(spacing: 7) { ForEach(0..<4) { Circle().fill($0 == step.rawValue ? AnyShapeStyle(Color.good) : AnyShapeStyle(.tertiary)).frame(width: 7, height: 7) } }.padding(.bottom, 24).accessibilityLabel("Schritt \(step.rawValue + 1) von 4")
        }
        .multilineTextAlignment(.center).padding(.horizontal, 30).frame(minWidth: 700, maxWidth: .infinity, minHeight: 640, maxHeight: .infinity).background { Backdrop() }.animation(.smooth, value: step)
        .environment(\.locale, german).tint(.good).modifier(Toast(text: store.toast))
        .task(id: step) { while !Task.isCancelled, step == .chatgpt || (step == .hello && setup.ready), fixed == nil { if API.port != 0 { await store.refresh() }; try? await Task.sleep(for: .seconds(1)) } }
    }
    private func title(_ t: String, _ s: String) -> some View { VStack(spacing: 8) { Text(t).font(.system(size: 28, weight: .semibold, design: .rounded)); Text(s).font(.title3).foregroundStyle(.secondary) }.fixedSize(horizontal: false, vertical: true) }
    private func big(_ t: String, _ go: @escaping () -> Void) -> some View { Button(action: go) { Text(t).frame(minWidth: 170) }.buttonStyle(.glassProminent).tint(.karl).controlSize(.extraLarge) }
    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View { VStack(alignment: .leading, spacing: 12, content: c).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(16).background(.background.opacity(0.62), in: .rect(cornerRadius: 18)) }

    private var hello: some View {
        VStack(spacing: 22) {
            Face(size: 130)
            title("Hallo, ich bin Karl!", "Ich rufe dich an, und wir sprechen Deutsch. Deine Fehler siehst du sofort.")
            if setup.running || setup.ready {
                VStack(spacing: 8) { ProgressView(value: setup.done).frame(width: 280); Text(setup.done < 0.99 ? "Karl zieht ein … \(Int(setup.done * 100)) %" : "Fast fertig …").font(.callout).monospacedDigit().foregroundStyle(.secondary) }
            } else {
                if let e = setup.error { Text(e).foregroundStyle(Color.bad).fixedSize(horizontal: false, vertical: true) }
                big(setup.error == nil ? "Los geht’s" : "Noch einmal") { setup.install() }
                Text("Zuerst lädt die App Karls Stimme und die Spracherkennung. Das sind etwa 190 MB.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
    private var chatgpt: some View {
        let a = store.state?.account
        return VStack(spacing: 22) {
            Face(size: 90)
            title("Verbinde ChatGPT", "Karl denkt mit deinem ChatGPT-Plan. Anruf selbst kostet nichts.")
            card {
                Label("Deine Stimme bleibt auf diesem Mac. Sie wird nie gespeichert.", systemImage: "waveform")
                Label("An OpenAI geht nur Text: was ihr sagt und was Karl über dich weiß.", systemImage: "text.bubble")
                Label("Karl sieht deine ChatGPT-Chats nicht.", systemImage: "lock")
            }
            if a?.waiting == true {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Melde dich im Browser an …").foregroundStyle(.secondary) }.frame(height: 44)
                Button("Abbrechen") { store.run { try await API.post("/api/login-cancel") } }.buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                ChatGPTButton { store.login() }
                Text("OpenAI fragt dort nach einem Namen. Du kannst „Anruf“ stehen lassen.").font(.callout).foregroundStyle(.secondary)
                if let e = a?.error { Text(e).foregroundStyle(Color.bad) } else if a?.on == true, a?.plan == false { Text("Bitte erlaube Anruf, deinen ChatGPT-Plan zu benutzen.").foregroundStyle(Color.bad) }
            }
        }
    }
    private var you: some View {
        VStack(spacing: 20) {
            title("Wie sollen wir üben?", "Du kannst alles später ändern.")
            card { HStack { Text("Dein Niveau"); Spacer(); Picker("Dein Niveau", selection: $level) { ForEach(["A1", "A2", "B1", "B2", "C1"], id: \.self) { Text($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize() } }
            card {
                Text("Darf Karl dich überraschend anrufen?").font(.headline)
                Text("Etwa einmal am Tag, Montag bis Freitag zwischen 10 und 19 Uhr. Schon beim Klingeln benutzt Karl dann deinen ChatGPT-Plan.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("", selection: $surprise) { Text("Ja, gern").tag(true as Bool?); Text("Nein, nur mit Termin").tag(false as Bool?) }.pickerStyle(.radioGroup).labelsHidden()
            }
            card {
                Text("Was soll Karl über dich wissen?").font(.headline)
                AboutField(text: $about)
                Text("Du kannst das Feld leer lassen. Der Text geht an OpenAI.").font(.callout).foregroundStyle(.secondary)
            }
            big("Weiter") { answered = true }.disabled(surprise == nil)
            HStack(spacing: 4) { Text("Du benutzt deinen ChatGPT-Plan."); Link("Nutzung verwalten", destination: .usage) }.font(.callout).foregroundStyle(.secondary)
        }
    }
    private var mic: some View {
        VStack(spacing: 22) {
            Image(systemName: "mic.fill").font(.system(size: 44)).foregroundStyle(.white).frame(width: 100, height: 100).background(Color.karl.gradient, in: .circle)
            title("Darf Karl dich hören?", "Er hört nur während eines Anrufs zu. Ohne Mikrofon kannst du ihm schreiben.")
            if asked { big("Fertig", save) } else {
                big("Mikrofon erlauben") { Task { if !testing { _ = await AVCaptureDevice.requestAccess(for: .audio) }; asked = true } }
                Button("Später", action: save).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }
    private func save() {
        let body: [String: Any] = ["level": level, "surprise": surprise ?? false, "about": about]
        Task { do { try await API.post("/api/onboarded", body); await store.refresh(); finish() } catch { store.say(error.localizedDescription) } }
    }
}

/// The one window: first the setup, then the app
struct RootView: View {
    var store: Store, setup: Installer
    var body: some View {
        if setup.ready, let s = store.state, s.onboarded, s.account.plan { MainView(store: store) }
        else if setup.ready, let s = store.state, s.onboarded { Onboarding(store: store, setup: setup, fixed: .chatgpt) {} .task { while !Task.isCancelled { await store.refresh(); try? await Task.sleep(for: .seconds(1)) } } }
        else { Onboarding(store: store, setup: setup) {} }
    }
}
