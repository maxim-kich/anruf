import AVFoundation

/// 16 kHz mono 16-bit sound in small pieces, on the main thread.
/// In tests it plays a file into the same path and never touches the real microphone.
final class Mic {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?, timer: Timer?, observer: NSObjectProtocol?
    private let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    var heard: (([Int16]) -> Void)?
    var speakFake: (() -> Void)?

    func start() async throws {
        if testing { return try await MainActor.run { try startFake() } }  // its timer needs the main thread
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("no microphone") }
        try open()
        // Headphones plugged in or out: open again with the new device
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in try? self?.open() }
    }

    private func open() throws {
        engine.stop(); engine.inputNode.removeTap(onBus: 0); converter = nil
        let f = engine.inputNode.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { throw Problem("no microphone") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: f) { [weak self] b, _ in
            guard let self, let s = self.convert(b) else { return }
            DispatchQueue.main.async { self.heard?(s) }
        }
        engine.prepare(); try engine.start()
    }

    private func convert(_ b: AVAudioPCMBuffer) -> [Int16]? {
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: out); converter?.channelMap = [0] }
        guard let c = converter, let o = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * 16000 / b.format.sampleRate) + 64) else { return nil }
        var given = false
        c.convert(to: o, error: nil) { _, s in if given { s.pointee = .noDataNow; return nil }; given = true; s.pointee = .haveData; return b }
        return o.frameLength == 0 ? nil : Array(UnsafeBufferPointer(start: o.int16ChannelData![0], count: Int(o.frameLength)))
    }

    private func startFake() throws {
        guard let p = env["ANRUF_FAKE_MIC"], let file = try? AVAudioFile(forReading: URL(fileURLWithPath: p)) else { throw Problem("no fake microphone") }
        let f = file.processingFormat, whole = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(file.length))!; try file.read(into: whole)
        let gain = Float(env["ANRUF_FAKE_GAIN"] ?? "1")!, noise = Float(env["ANRUF_FAKE_NOISE"] ?? "0.0005")!, x = Array(UnsafeBufferPointer(start: whole.floatChannelData![0], count: Int(whole.frameLength))), n = x.count
        var began: Date?, sent = 0, t0 = Date(), idle = 0
        speakFake = { began = began ?? Date().addingTimeInterval(0.5) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in  // real time: silence, then the sentence, then silence
            guard let self else { return }
            if let b = began, sent == 0, idle > 0 { t0 = b; idle = 0 }
            let due = Int(Date().timeIntervalSince(t0) * f.sampleRate) - (began == nil ? idle : sent); if due <= 0 { return }
            let buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(due))!; buf.frameLength = AVAudioFrameCount(due)
            for i in 0..<due { buf.floatChannelData![0][i] = began != nil && sent + i < n ? x[sent + i] * gain : 0 }
            for i in 0..<due { buf.floatChannelData![0][i] += Float.random(in: -noise...noise) }
            if began == nil { idle += due } else { sent += due }
            if let s = self.convert(buf) { self.heard?(s) }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil; heard = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if engine.isRunning { engine.inputNode.removeTap(onBus: 0); engine.stop() }
    }
}
