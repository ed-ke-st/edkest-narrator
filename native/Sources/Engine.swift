import Combine
import AVFoundation
import Foundation

struct EngineEvent {
    var name: String
    var data: [String: Any]
    var message: String { data["message"] as? String ?? "Something went wrong in the voice engine." }
}

/// Runs native_worker.py and exchanges JSON lines with it.
@MainActor
final class Engine {
    var root: URL?
    private var process: Process?
    private var input: FileHandle?
    private var nextID = 1
    private var handlers: [Int: (EngineEvent) -> Void] = [:]

    func send(_ op: String, _ body: [String: Any], handler: @escaping (EngineEvent) -> Void) {
        let id = nextID
        nextID += 1
        handlers[id] = handler
        do {
            try startIfNeeded()
            var message = body
            message["id"] = id
            message["op"] = op
            try write(message)
        } catch {
            handlers[id] = nil
            handler(EngineEvent(name: "error", data: ["message": "Couldn't start the voice engine. \(error.localizedDescription)"]))
        }
    }

    func cancel() { try? write(["op": "cancel"]) }

    private func write(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try input?.write(contentsOf: data)
    }

    private func startIfNeeded() throws {
        guard process == nil, let root else { return }
        let process = Process()
        process.executableURL = root.appending(path: "Runtime/bin/python")
        process.arguments = ["-B", Bundle.main.resourceURL!.appending(path: "native_worker.py").path]
        process.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["EDKEST_HOME"] = root.path
        env["PYTHONHOME"] = nil
        env["PYTHONPATH"] = nil
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["HF_HUB_DISABLE_IMPLICIT_TOKEN"] = "1"
        env["DO_NOT_TRACK"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env

        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        let log = root.appending(path: "Cache/app-engine.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        process.standardError = try FileHandle(forWritingTo: log)

        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            for line in lines.add(data) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.receive(line) } }
            }
        }
        process.terminationHandler = { ended in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.stopped(ended) } }
        }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
    }

    private func receive(_ line: Data) {
        guard let data = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let name = data["event"] as? String, let id = data["id"] as? Int,
              let handler = handlers[id] else { return }
        if ["done", "error", "cancelled"].contains(name) { handlers[id] = nil }
        handler(EngineEvent(name: name, data: data))
    }

    private func stopped(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        input = nil
        let waiting = handlers
        handlers = [:]
        let event = EngineEvent(name: "error", data: ["message":
            "The voice engine stopped unexpectedly. Finished passages are saved, so you can generate again to continue. Closing other apps can help if memory is low."])
        waiting.values.forEach { $0(event) }
    }
}

private final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    func add(_ data: Data) -> [Data] {
        pending.append(data)
        var lines: [Data] = []
        while let end = pending.firstIndex(of: 0x0A) {
            lines.append(Data(pending[pending.startIndex..<end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        return lines
    }
}

@MainActor
final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var key: String?
    @Published var playing = false
    @Published var title = ""
    @Published var detail = ""
    @Published var time = 0.0
    @Published var duration = 0.0
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func isPlaying(_ key: String) -> Bool { playing && self.key == key }

    /// Plays a file, or pauses it when it's the one already playing.
    func toggle(_ url: URL, key: String, title: String, detail: String = "", rate: Double = 1) {
        if self.key == key, player?.url == url, player?.rate == Float(rate) { toggle() } else {
            load(url, key: key, title: title, detail: detail, rate: rate, play: true)
        }
    }

    func load(_ url: URL, key: String, title: String, detail: String, rate: Double = 1, play: Bool) {
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.enableRate = true
        player.rate = Float(rate)
        player.delegate = self
        self.player = player
        self.key = key
        self.title = title
        self.detail = detail
        duration = player.duration
        if play { toggle() }
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        playing = player.isPlaying
        timer?.invalidate()
        guard playing else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let player = self.player { self.time = player.currentTime } }
        }
    }

    func seek(_ to: Double) {
        player?.currentTime = to
        time = to
    }

    func stop() {
        timer?.invalidate()
        player?.stop()
        player = nil
        key = nil
        playing = false
        time = 0
        duration = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let ended = ObjectIdentifier(finished)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == ended else { return }
            self.timer?.invalidate()
            self.playing = false
            self.time = 0
        }
    }
}

/// Peak levels for drawing a recording.
func waveform(_ url: URL, bars: Int = 72) -> (levels: [Double], seconds: Double)? {
    guard let file = try? AVAudioFile(forReading: url), file.length > 0, file.length < 200_000_000,
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0] else { return nil }
    let count = Int(buffer.frameLength), step = max(1, count / bars)
    let levels = (0..<bars).map { bar -> Double in
        var peak: Float = 0
        for i in stride(from: min(bar * step, count), to: min((bar + 1) * step, count), by: 4) { peak = max(peak, abs(samples[i])) }
        return Double(peak)
    }
    return (levels, Double(file.length) / file.processingFormat.sampleRate)
}

@MainActor
final class Recorder: ObservableObject {
    static let limit = 30.0
    @Published var recording = false
    @Published var seconds = 0.0
    @Published var level = 0.0
    @Published var peak = 0.0
    @Published var levels: [Double] = []
    @Published var file: URL?
    @Published var denied = false
    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    var microphone: String { AVCaptureDevice.default(for: .audio)?.localizedName ?? "No microphone found" }

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { denied = true; return }
        denied = false
        discard()
        let url = FileManager.default.temporaryDirectory.appending(path: "narrator-\(UUID()).wav")
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: Self.limit) else {
            throw NSError(domain: "Narrator", code: 1, userInfo: [NSLocalizedDescriptionKey: "The microphone didn't start."])
        }
        self.recorder = recorder
        recording = true
        seconds = 0
        peak = 0
        levels = []
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
    }

    private func tick() {
        guard let recorder else { return }
        guard recorder.isRecording else { finish(); return }
        recorder.updateMeters()
        seconds = recorder.currentTime
        level = max(0, 1 + Double(recorder.averagePower(forChannel: 0)) / 55)
        levels = Array((levels + [pow(level, 2)]).suffix(90))
        peak = max(peak, pow(10, Double(recorder.peakPower(forChannel: 0)) / 20))
    }

    func finish() {
        guard let recorder else { return }
        recorder.stop()
        timer?.invalidate()
        timer = nil
        self.recorder = nil
        recording = false
        level = 0
        file = recorder.url
        if let audio = try? AVAudioFile(forReading: recorder.url) {
            seconds = Double(audio.length) / audio.processingFormat.sampleRate
        }
    }

    func discard() {
        if recording { finish() }
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        seconds = 0
    }
}
