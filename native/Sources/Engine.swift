import Combine
import AVFoundation
import Foundation

struct EngineEvent {
    var name: String
    var data: [String: Any]
    var message: String { data["message"] as? String ?? "Something went wrong in the voice engine." }
}

/// One selected stretch of text, tied to the exact source it was selected in.
/// Offsets are UTF-16 code units, so repeated words stay distinct.
struct TextOccurrence: Codable {
    private let source: String
    private let selection: NSRange
    private let original: String
    private let scalarStart: Int

    /// Fails unless `range` is a non-blank run of whole characters inside `source`.
    init?(source: String, range: NSRange) {
        let length = source.utf16.count
        // Compare by subtraction: location + length could overflow.
        guard range.location >= 0, range.length > 0,
              range.location <= length, range.length <= length - range.location else { return nil }
        let end = range.location + range.length

        var offset = 0
        var prefixScalars = 0
        var startsOnCharacter = false
        var endsOnCharacter = false
        var selected = ""
        for character in source {
            if offset == range.location { startsOnCharacter = true }
            if offset >= range.location { selected.append(character) }
            else { prefixScalars += character.unicodeScalars.count }
            offset += character.utf16.count
            if offset >= end {
                endsOnCharacter = offset == end
                break
            }
        }
        guard startsOnCharacter, endsOnCharacter,
              !selected.unicodeScalars.allSatisfy({ $0.properties.isWhitespace }) else { return nil }

        self.source = source
        selection = range
        original = selected
        scalarStart = prefixScalars
    }

    private enum CodingKeys: String, CodingKey { case source, location, length, spelling, scalarStart }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(source, forKey: .source)
        try fields.encode(selection.location, forKey: .location)
        try fields.encode(selection.length, forKey: .length)
        try fields.encode(original, forKey: .spelling)
        try fields.encode(scalarStart, forKey: .scalarStart)
    }

    /// Recheck stored offsets against the exact saved spelling before use.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let text = try fields.decode(String.self, forKey: .source)
        let location = try fields.decode(Int.self, forKey: .location)
        let length = try fields.decode(Int.self, forKey: .length)
        let spelling = try fields.decode(String.self, forKey: .spelling)
        let start = try fields.decode(Int.self, forKey: .scalarStart)
        guard let occurrence = Self(source: text, range: NSRange(location: location, length: length)),
              occurrence.scalarStart == start,
              occurrence.original.utf16.elementsEqual(spelling.utf16) else {
            throw DecodingError.dataCorruptedError(forKey: .spelling, in: fields,
                                                   debugDescription: "Invalid saved text selection.")
        }
        self = occurrence
    }

    /// The selected range, or nil if `text` differs from the source in any code unit.
    func range(in text: String) -> NSRange? {
        // String's == treats differently normalized text as equal, so compare code units.
        text.utf16.elementsEqual(source.utf16) ? selection : nil
    }

    /// Python indexes the original text by Unicode scalar, before cleaning or splitting.
    func scalarRange(in text: String) -> Range<Int>? {
        guard range(in: text) != nil else { return nil }
        return scalarStart..<(scalarStart + original.unicodeScalars.count)
    }

    /// Return a preview and its local UTF-16 highlight without searching for repeated words.
    func context(in text: String, radius: Int) -> (text: String, highlight: NSRange)? {
        guard radius >= 0, let selection = range(in: text),
              let bounds = Range(selection, in: text) else { return nil }
        let prefix = text[..<bounds.lowerBound].suffix(radius)
        let suffix = text[bounds.upperBound...].prefix(radius)
        return (String(prefix) + original + suffix,
                NSRange(location: prefix.utf16.count, length: selection.length))
    }

    /// The selection as originally spelled, or nil if `text` has changed.
    func spelling(in text: String) -> String? {
        range(in: text) == nil ? nil : original
    }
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

    func supplyClip(token: String, path: String) throws {
        try write(["op": "supplyClip", "token": token, "path": path])
    }

    func cancel() { try? write(["op": "cancel"]) }

    private func write(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try input?.write(contentsOf: data)
    }

    private func startIfNeeded() throws {
        guard process == nil else { return }
        guard let root else {
            throw NSError(domain: "Narrator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Finish setting up the voice engine, then try again."])
        }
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
    var onFinish: ((String) -> Void)?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var rangeEnd: Double?
    private var rangeStart = 0.0

    func isPlaying(_ key: String) -> Bool { playing && self.key == key }

    /// Plays a file, or pauses it when it's the one already playing.
    func toggle(_ url: URL, key: String, title: String, detail: String = "", rate: Double = 1) {
        if self.key == key, player?.url == url, player?.rate == Float(rate), rangeEnd == nil { toggle() } else {
            load(url, key: key, title: title, detail: detail, rate: rate, play: true)
        }
    }

    /// Plays only the [start, end] range in seconds, stopping cleanly at `end`.
    func playRange(_ url: URL, key: String, title: String, detail: String = "", start: Double, end: Double) {
        if self.key == key, player?.url == url, let existingEnd = rangeEnd,
           abs(rangeStart - start) < 0.01, abs(existingEnd - end) < 0.01 {
            if playing {
                toggle()
            } else {
                guard let player else { return }
                if player.currentTime >= end - 0.02 || player.currentTime < start { player.currentTime = start }
                time = player.currentTime
                startRangePlayback()
            }
            return
        }
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        let clampedStart = max(0, min(start, max(0, player.duration - 0.02)))
        let clampedEnd = max(clampedStart + 0.02, min(end, player.duration))
        player.enableRate = true
        player.rate = 1.0
        player.delegate = self
        player.currentTime = clampedStart
        self.player = player
        self.key = key
        self.title = title
        self.detail = detail
        self.duration = player.duration
        self.time = clampedStart
        self.rangeStart = clampedStart
        self.rangeEnd = clampedEnd
        startRangePlayback()
    }

    private func startRangePlayback() {
        guard let player else { return }
        player.play()
        playing = player.isPlaying
        timer?.invalidate()
        guard playing else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                if let end = self.rangeEnd, player.currentTime >= end {
                    player.pause()
                    player.currentTime = self.rangeStart
                    self.playing = false
                    self.time = self.rangeStart
                    self.timer?.invalidate()
                    self.timer = nil
                } else {
                    self.time = player.currentTime
                }
            }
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
        rangeStart = 0
        rangeEnd = nil
        if play { toggle() }
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        playing = player.isPlaying
        timer?.invalidate()
        guard playing else { return }
        if rangeEnd != nil {
            startRangePlayback()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let player = self.player { self.time = player.currentTime } }
        }
    }

    func seek(_ to: Double) {
        player?.currentTime = to
        time = to
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        key = nil
        playing = false
        time = 0
        duration = 0
        rangeStart = 0
        rangeEnd = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        let ended = ObjectIdentifier(finished)
        Task { @MainActor in
            guard let player = self.player, ObjectIdentifier(player) == ended else { return }
            let finishedKey = self.key
            self.timer?.invalidate()
            self.playing = false
            self.time = 0
            if flag, let finishedKey {
                self.onFinish?(finishedKey)
            }
        }
    }
}

/// Write a soft 24 kHz mono reference pitch tone (fundamental + gentle 2nd harmonic) for guided singing.
func writeReferenceToneWAV(midi: Int, duration: Double = 0.55) -> URL? {
    let sampleRate = 24000.0
    let clamped = max(40, min(81, midi))
    let freq = 440.0 * pow(2.0, Double(clamped - 69) / 12.0)
    let count = max(1, Int(sampleRate * max(0.15, min(2.0, duration))))
    let fade = min(Int(sampleRate * 0.02), count / 4)
    var pcm = Data(capacity: count * 2)
    for i in 0..<count {
        let t = Double(i) / sampleRate
        var env = 1.0
        if i < fade { env = Double(i) / Double(max(1, fade)) }
        else if i >= count - fade { env = Double(count - 1 - i) / Double(max(1, fade)) }
        let sample = env * 0.28 * (sin(2.0 * .pi * freq * t) + 0.22 * sin(4.0 * .pi * freq * t))
        var s = Int16(max(-32767.0, min(32767.0, (sample * 32767.0).rounded()))).littleEndian
        pcm.append(Data(bytes: &s, count: 2))
    }
    let dataBytes = UInt32(pcm.count)
    var header = Data()
    header.append(contentsOf: "RIFF".utf8)
    var riffSize = (36 + dataBytes).littleEndian; header.append(Data(bytes: &riffSize, count: 4))
    header.append(contentsOf: "WAVEfmt ".utf8)
    var fmtSize: UInt32 = 16; fmtSize = fmtSize.littleEndian; header.append(Data(bytes: &fmtSize, count: 4))
    var format: UInt16 = 1; format = format.littleEndian; header.append(Data(bytes: &format, count: 2))
    var channels: UInt16 = 1; channels = channels.littleEndian; header.append(Data(bytes: &channels, count: 2))
    var rate = UInt32(sampleRate).littleEndian; header.append(Data(bytes: &rate, count: 4))
    var byteRate = UInt32(sampleRate * 2).littleEndian; header.append(Data(bytes: &byteRate, count: 4))
    var blockAlign: UInt16 = 2; blockAlign = blockAlign.littleEndian; header.append(Data(bytes: &blockAlign, count: 2))
    var bits: UInt16 = 16; bits = bits.littleEndian; header.append(Data(bytes: &bits, count: 2))
    header.append(contentsOf: "data".utf8)
    var dSize = dataBytes.littleEndian; header.append(Data(bytes: &dSize, count: 4))
    header.append(pcm)
    let url = FileManager.default.temporaryDirectory.appending(path: "narrator-tone-\(clamped).wav")
    do {
        try header.write(to: url, options: .atomic)
        return url
    } catch {
        return nil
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

/// Copies [start, end] seconds of `source` into a 16-bit PCM WAV file at `destination`.
func trimAudio(from source: URL, start: Double, end: Double, to destination: URL) throws {
    let reader = try AVAudioFile(forReading: source)
    let format = reader.processingFormat
    let rate = format.sampleRate
    let total = reader.length
    guard total > 0, rate > 0 else {
        throw NSError(domain: "Narrator", code: 2, userInfo: [NSLocalizedDescriptionKey: "That audio file is empty."])
    }
    let startFrame = max(0, min(AVAudioFramePosition((start * rate).rounded()), total - 1))
    let endFrame = max(startFrame + 1, min(AVAudioFramePosition((end * rate).rounded()), total))
    let frameCount = endFrame - startFrame
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: rate,
        AVNumberOfChannelsKey: format.channelCount,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let tmp = destination.deletingLastPathComponent().appending(path: ".trim-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: tmp) }
    do {
        let writer = try AVAudioFile(forWriting: tmp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        reader.framePosition = startFrame
        let chunkFrames: AVAudioFrameCount = 65536
        var remaining = frameCount
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw NSError(domain: "Narrator", code: 3, userInfo: [NSLocalizedDescriptionKey: "Couldn't allocate audio buffer."])
        }
        while remaining > 0 {
            let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), remaining))
            try reader.read(into: buffer, frameCount: toRead)
            if buffer.frameLength == 0 { break }
            try writer.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }
    if FileManager.default.fileExists(atPath: destination.path) {
        try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.moveItem(at: tmp, to: destination)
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
