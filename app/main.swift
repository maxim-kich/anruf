import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

let env = ProcessInfo.processInfo.environment
/// Tests never show anything, make a sound or use the real microphone.
let testing = ["ANRUF_FAKE_MIC", "ANRUF_SNAPSHOT", "ANRUF_QUIET", "ANRUF_SETUP"].contains { env[$0] != nil }  // any of them: nothing visible, no sound, no real microphone

// In tests macOS must not move windows back onto a display
final class CallPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { testing ? r : super.constrainFrameRect(r, to: s) }
}
final class MainWindow: NSWindow {
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { testing ? r : super.constrainFrameRect(r, to: s) }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    /// Beyond every display
    func hide(_ w: NSWindow) {
        w.ignoresMouseEvents = true; w.hasShadow = false; w.collectionBehavior = [.transient, .ignoresCycle]
        w.alphaValue = 0; w.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - 5000, y: -5000))
        let away = { !NSScreen.screens.contains { $0.frame.insetBy(dx: -200, dy: -200).intersects(w.frame) } }
        if away() { w.orderBack(nil) }  // still fully transparent
        guard away() else { w.orderOut(nil); print("FAIL a test window would be visible"); exit(1) }
        if env["ANRUF_SNAPSHOT"] != nil { w.alphaValue = 1 }  // out there glass is drawn, but on no display
    }
    var home: URL { env["ANRUF_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Anruf") }
    var server = Process(), input = Pipe(), buffer = Data()
    var item: NSStatusItem!, main: NSWindow?, panel: CallPanel?, call: Call?, follow: Timer?, ring: NSSound?, quitting = false
    let store = Store()
    lazy var setup = Installer(home: home)

    func applicationDidFinishLaunching(_ n: Notification) {
        if env["ANRUF_SETUP"] != nil {  // test: a first start, without the window
            setup.install()
            Task { while setup.running { print("setup \(Int(setup.done * 100)) %"); try? await Task.sleep(for: .seconds(1)) }; print(setup.ready ? "setup ready" : "FAIL setup: \(setup.error ?? "")"); if setup.ready { startServer() } else { exit(1) } }
            return
        }
        if testing { return startServer() }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "phone.fill", accessibilityDescription: "Anruf")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        // Standard edit shortcuts for the text fields
        let bar = NSMenu(), edit = NSMenuItem(), e = NSMenu(title: "Bearbeiten")
        for (t, s, k) in [("Ausschneiden", "cut:", "x"), ("Kopieren", "copy:", "c"), ("Einsetzen", "paste:", "v"), ("Alles auswählen", "selectAll:", "a"), ("Widerrufen", "undo:", "z")] {
            e.addItem(withTitle: t, action: Selector((s)), keyEquivalent: k)
        }
        let win = NSMenuItem(), w = NSMenu(title: "Fenster")
        w.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        edit.submenu = e; win.submenu = w; bar.addItem(NSMenuItem()); bar.addItem(edit); bar.addItem(win); NSApp.mainMenu = bar
        if setup.ready { startServer() } else { openMain(); waitForSetup() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ a: Selector) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; menu.addItem(i); return i }
        _ = add("Karl anrufen", #selector(callNow)); _ = add("Übersicht öffnen", #selector(openMain))
        menu.addItem(.separator())
        _ = add("Heute keine Überraschungsanrufe mehr", #selector(skipToday))
        add("Bei der Anmeldung öffnen", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator()); _ = add("App beenden", #selector(quit))
    }

    /// First start: the server needs what the setup downloads
    func waitForSetup() { Task { while !setup.ready { try? await Task.sleep(for: .milliseconds(300)) }; startServer() } }

    // MARK: server
    func startServer() {
        guard setup.ready, let res = Bundle.main.resourceURL else { return fail("Es fehlen noch Dateien. Öffne die App noch einmal.") }
        var e = env; e["ANRUF_TOKEN"] = API.token; e["ANRUF_HOME"] = home.path; e["PATH"] = "/usr/bin:/bin"; e["PYTHONDONTWRITEBYTECODE"] = "1"
        server.executableURL = home.appendingPathComponent("venv/bin/python")
        server.arguments = ["-P", "-c", "import sys;sys.path.insert(0,sys.argv[1]);import server;server.main()", res.appendingPathComponent("app").path]
        server.environment = e; server.standardInput = input
        let out = Pipe(); server.standardOutput = out
        let log = home.appendingPathComponent("anruf.log"); FileManager.default.createFile(atPath: log.path, contents: nil)
        server.standardError = try? FileHandle(forWritingTo: log)
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self.receive(d) }
        }
        server.terminationHandler = { _ in DispatchQueue.main.async { if !self.quitting { self.fail("Die App „Anruf“ wurde unerwartet beendet. Mehr dazu steht in \(log.path)") } } }
        do { try server.run() } catch { fail("Die App „Anruf“ konnte nicht starten: \(error.localizedDescription) Öffne sie noch einmal.") }
    }

    func receive(_ d: Data) {
        buffer.append(d)
        while let i = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<i]; buffer = Data(buffer[(i + 1)...])
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            switch o["event"] as? String {
            case "ready":
                API.port = o["port"] as? Int ?? 0
                if env["ANRUF_SNAPSHOT"] != nil { Task { await store.refresh(); snapshot() } } else if env["ANRUF_SETUP"] != nil { print("server ready"); NSApp.terminate(nil) } else if env["ANRUF_QUIET"] == nil { openMain() }
            case "ring": incoming(o["id"] as? Int ?? 0, o["kind"] as? String ?? "")
            case "missed": if let c = call, o["id"] as? Int == c.id { closeCall() }
            default: break
            }
        }
    }

    func post(_ path: String, _ body: [String: Any]) { Task { _ = try? await API.post(path, body) } }

    // MARK: windows
    func mainWindow() -> NSWindow {
        let w = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Anruf"; w.isReleasedWhenClosed = false; w.titlebarAppearsTransparent = true; w.toolbarStyle = .unified
        return w
    }
    func callPanel(_ c: Call, _ f: NSRect) -> CallPanel {
        let p = CallPanel(contentRect: f, styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = "Karl"; p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true; p.isMovableByWindowBackground = true
        p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        p.contentView = NSHostingView(rootView: CallView(call: c))
        return p
    }
    func ringPanel(_ c: Call, _ f: NSRect) -> CallPanel {
        let p = CallPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Karl ruft an"; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isMovableByWindowBackground = true
        p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: RingView(call: c))
        return p
    }

    @objc func openMain() {
        guard !testing else { return }
        if main == nil { let w = mainWindow(); w.contentView = NSHostingView(rootView: RootView(store: store, setup: setup)); w.center(); w.delegate = self; main = w } else { Task { await store.refresh() } }
        NSApp.activate(ignoringOtherApps: true); main?.makeKeyAndOrderFront(nil)
    }

    /// The screen you are on: the one with the mouse pointer
    var hereNow: NSRect { (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800) }
    static let talkSize = CGSize(width: 340, height: 520)
    func corner(of s: NSRect, _ z: CGSize) -> NSRect { NSRect(x: s.maxX - z.width - 16, y: s.maxY - z.height - 16, width: z.width, height: z.height) }

    func incoming(_ id: Int, _ kind: String) {
        if kind == "surprise" && unavailable() { return post("/api/call", ["id": id, "action": "busy"]) }
        closeCall()
        let c = Call(id: id, kind: kind)
        c.answered = { [unowned self] in  // the banner makes way for the call window
            ring?.stop(); ring = nil
            guard kind != "manual" else { return }
            let old = panel; showCall(c); old?.close()
        }
        c.silence = { [unowned self] in ring?.stop(); ring = nil }
        c.close = { [unowned self] in closeCall() }
        c.openMain = { [unowned self] in closeCall(); openMain() }
        call = c; Task { await c.prepare() }
        if kind == "manual" { return showCall(c) }
        let p = ringPanel(c, corner(of: hereNow, RingView.size)); p.delegate = self; panel = p
        if testing { hide(p); if env["ANRUF_FAKE_MIC"] != nil { drive(c) }; return }  // ANRUF_QUIET alone just rings, for measuring
        p.orderFrontRegardless()
        follow = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in  // while it rings, the call comes along to the screen you move to
            MainActor.assumeIsolated {
                guard let self, let p = self.panel, c.phase == .ringing else { return t.invalidate() }
                let to = self.corner(of: self.hereNow, RingView.size)
                if let s = p.screen, !s.frame.contains(NSPoint(x: to.midX, y: to.midY)) { p.setFrame(to, display: true) }
            }
        }
        ring = NSSound(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("ring.wav"), byReference: false)
        ring?.loops = true; ring?.play()
    }

    func showCall(_ c: Call) {
        let p = callPanel(c, corner(of: hereNow, Self.talkSize)); p.delegate = self; panel = p
        if testing { return hide(p) }
        p.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true); p.makeKey()
    }

    /// In a meeting (microphone in use), screen locked, or away: a surprise call waits.
    func unavailable() -> Bool {
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any], d["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 300 { return true }
        var dev = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &dev) == noErr else { return false }
        var on = UInt32(0); size = 4
        a.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &on) == noErr && on != 0
    }

    func closeCall() { ring?.stop(); ring = nil; let p = panel; panel = nil; call?.shutdown(); call = nil; p?.close() }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        if w === main { w.contentView = nil; main = nil }
        if w === panel, let c = call {  // red button: decline while ringing, hang up while talking
            ring?.stop(); ring = nil; panel = nil; call = nil; c.shutdown()
            Task { _ = try? await API.post("/api/call", ["id": c.id, "action": "decline"]); _ = try? await API.post("/api/call", ["id": c.id, "action": "end"]) }
        }
    }

    // MARK: actions
    @objc func callNow() { Task { do { try await API.post("/api/call-now") } catch { openMain(); store.say(error.localizedDescription) } } }
    @objc func skipToday() { post("/api/skip-today", [:]) }
    @objc func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch { fail(error.localizedDescription) }
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { openMain(); return true }
    func applicationWillTerminate(_ n: Notification) { quitting = true; try? input.fileHandleForWriting.close(); if server.isRunning { server.terminate() } }
    func fail(_ s: String) {
        if testing { print("FAIL", s); exit(1) }
        let a = NSAlert(); a.messageText = "Anruf"; a.informativeText = s; NSApp.activate(ignoringOtherApps: true); a.runModal()
    }

    // MARK: tests
    /// Fake-mic test: answers, lets the recorded sentence play once, hangs up after Karl's answer.
    func drive(_ c: Call) {
        Task {
            try? await Task.sleep(for: .seconds(3)); await c.answer()
            while !c.over { if c.phase == .you, c.entries.filter({ $0.kind == .karl }).count > 1 { await c.hangUp() }; try? await Task.sleep(for: .milliseconds(200)) }
        }
    }

    /// ANRUF_SNAPSHOT=folder: renders each screen beyond the displays, saves it, quits
    func snapshot() {
        let dir = URL(fileURLWithPath: env["ANRUF_SNAPSHOT"]!), dark = env["ANRUF_DARK"] != nil
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var shots: [(String, NSWindow)] = []
        for p in [Page.today, .history, .memory, .settings] { let w = mainWindow(); w.contentView = NSHostingView(rootView: MainView(store: store, page: p).environment(\.appearsActive, true)); shots.append((p.rawValue, w)) }
        shots.append(("ring", ringPanel(example("ring"), NSRect(origin: .zero, size: RingView.size))))
        if let c = store.state?.history.first(where: { $0.review != nil }) { let w = mainWindow(); w.contentView = NSHostingView(rootView: MainView(store: store, page: .history, opened: [c.id]).environment(\.appearsActive, true)); shots.append(("call", w)) }
        for (n, k) in [("hello", Onboarding.Step.hello), ("chatgpt", .chatgpt), ("you", .you), ("mic", .mic)] { let w = mainWindow(); w.contentView = NSHostingView(rootView: Onboarding(store: store, setup: Installer(home: home.appendingPathComponent(n == "hello" ? "none" : "")), fixed: k) {}.environment(\.appearsActive, true)); shots.append(("setup-" + n, w)) }
        for k in ["live", "talk", "type", "review"] { shots.append((k, callPanel(example(k), NSRect(origin: .zero, size: Self.talkSize)))) }
        shots.append(("review-long", callPanel(example("review"), NSRect(x: 0, y: 0, width: 340, height: 1300))))
        for (_, w) in shots { hide(w) }
        // The call window must sit in the top right corner of any screen, also one to the left or below
        for s in NSScreen.screens.map(\.visibleFrame) + [NSRect(x: -1920, y: 200, width: 1920, height: 1055), NSRect(x: 300, y: -1440, width: 2560, height: 1415), NSRect(x: 0, y: 0, width: 1024, height: 600)] {
            for z in [RingView.size, Self.talkSize] { let c = corner(of: s, z); if !s.contains(c) || s.maxX - c.maxX != 16 || s.maxY - c.maxY != 16 { print("FAIL corner", s, c) } }
        }
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let grab = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Grab.self)  // the only way to see real glass in our own windows
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            for (name, w) in shots {
                guard let i = grab(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue(), i.width > 100 else { print("FAIL", name); continue }
                try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + (dark ? "-dark" : "") + ".png")); print(name, i.width, i.height)
            }
            NSApp.terminate(nil)
        }
    }
    func example(_ k: String) -> Call {
        let c = Call(id: 0, kind: "surprise"); if k == "ring" { return c }
        c.started = Date(timeIntervalSinceNow: -134)
        c.entries = [.init(kind: .karl, text: "Hallo! Hier ist Karl. Na, wie war dein Wochenende?")]
        if k == "live" { c.phase = .hear; c.sure = "Gestern ich bin mit mein Bruder"; c.open = "nach Hamburg"; c.level = 0.09; return c }
        if k == "review" {
            c.phase = .ended; c.length = 134
            c.review = Review(summary: "Ihr habt über eine Reise nach Hamburg gesprochen.", went_well: "Du hast das Perfekt mit „sein“ richtig benutzt.", practice: [.init(task: "Ich fahre mit ___ (mein) Bruder.", answer: "Ich fahre mit meinem Bruder."), .init(task: "Gestern ___ ich ins Kino gegangen.", answer: "Gestern bin ich ins Kino gegangen.")], words: [.init(de: "der Hafen", meaning: "wo Schiffe ankommen"), .init(de: "die Fähre", meaning: "Schiff für Menschen und Autos")], seconds: 134, answers: 8, questions: 2, level: "A2", scores: .init(grammar: 58, vocabulary: 66, fluency: 71, understanding: 88),
                natural: [.init(said: "Ich habe Hunger bekommen.", better: "Da habe ich Hunger gekriegt.", why: "So sagt man es unter Freunden.")],
                mistakes: [.init(rule: "Dativ nach mit", fixes: [Fix(said: "mit mein Bruder", better: "mit meinem Bruder", rule: "Dativ nach mit", why: "Nach „mit“ steht immer der Dativ."), Fix(said: "mit der Auto", better: "mit dem Auto", rule: "Dativ nach mit", why: "Nach „mit“ steht immer der Dativ.")]), .init(rule: "Perfekt mit sein", fixes: [Fix(said: "Ich habe gegangen", better: "Ich bin gegangen", rule: "Perfekt mit sein", why: "Verben der Bewegung bilden das Perfekt mit „sein“.")])])
            return c
        }
        c.entries += [.init(kind: .mine, text: "Ich habe gegangen nach Hamburg mit mein Bruder.", fixes: [Fix(said: "Ich habe gegangen nach Hamburg", better: "Ich bin nach Hamburg gefahren", rule: "Perfekt mit sein", why: "Verben der Bewegung bilden das Perfekt mit „sein“."), Fix(said: "mit mein Bruder", better: "mit meinem Bruder", rule: "Dativ nach mit", why: "Nach „mit“ steht immer der Dativ: meinem, meiner, meinen.")]),
                      .init(kind: .karl, text: "Hamburg, wie schön! Soll ich dich morgen um sechs wieder anrufen?")]
        let a = Appointment(id: 0, due: Date().timeIntervalSince1970 + 86400, topic: "Hamburg")
        c.entries.append(.init(kind: .appointment, text: "Karl ruft dich an: \(when(a.due)) (Hamburg)", appt: a))
        c.phase = k == "type" ? .type : .you; c.typing = k == "type"
        return c
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared, delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(testing ? .prohibited : .accessory)
app.run()
