import AVFoundation
import Foundation

// Pitch checking and microphone capture for karaoke-style guided recording.

/// Fundamental frequency of one short frame (YIN), or nil when there is no clear pitch.
func framePitch(_ frame: [Float], rate: Double) -> Double? {
    let minLag = max(2, Int(rate / 1000)), maxLag = Int(rate / 70)
    let window = frame.count - maxLag
    guard window > maxLag / 2, maxLag > minLag else { return nil }
    var diff = [Double](repeating: 1, count: maxLag + 1)
    var running = 0.0
    frame.withUnsafeBufferPointer { x in
        for lag in 1...maxLag {
            var sum: Float = 0
            for i in 0..<window { let d = x[i] - x[i + lag]; sum += d * d }
            running += Double(sum)
            diff[lag] = running > 0 ? Double(sum) * Double(lag) / running : 1
        }
    }
    var lag = minLag
    while lag <= maxLag {
        if diff[lag] < 0.15 {
            while lag + 1 <= maxLag && diff[lag + 1] < diff[lag] { lag += 1 }
            var exact = Double(lag)
            if lag > 1 && lag < maxLag {
                let a = diff[lag - 1], b = diff[lag], c = diff[lag + 1]
                let curve = a - 2 * b + c
                if curve > 0 { exact += 0.5 * (a - c) / curve }
            }
            return rate / exact
        }
        lag += 1
    }
    return nil
}

private func halved(_ samples: [Float], _ rate: Double) -> ([Float], Double) {
    guard rate >= 32000 else { return (samples, rate) }
    let pairs: [Float] = (0..<(samples.count / 2)).map { (i: Int) -> Float in
        let sum: Float = samples[i * 2] + samples[i * 2 + 1]
        return sum / 2
    }
    return (pairs, rate / 2)
}

/// The pitch being sung right now, as a fractional MIDI note.
func livePitch(_ samples: [Float], rate: Double) -> Double? {
    let (audio, r) = halved(samples, rate)
    let size = Int(r * 0.045)
    guard audio.count >= size else { return nil }
    let frame = Array(audio.suffix(size))
    let power = frame.reduce(Float(0)) { $0 + $1 * $1 } / Float(size)
    guard power > 0.0001, let hz = framePitch(frame, rate: r) else { return nil }
    return 69 + 12 * log2(hz / 440)
}

struct TakeGrade: Equatable {
    let passed: Bool
    let message: String
    var silent = false
    var cents: Double? = nil
}

/// Distance in semitones to the nearest octave of the target.
func pitchOffset(_ midi: Double, target: Int) -> Double {
    let d = (midi - Double(target)).truncatingRemainder(dividingBy: 12)
    return d >= 6 ? d - 12 : (d < -6 ? d + 12 : d)
}

/// Decides whether a take is close enough to keep. `tolerance` is in cents.
func gradeTake(_ samples: [Float], rate: Double, target: Int?, tolerance: Double) -> TakeGrade {
    if samples.contains(where: { abs($0) >= 0.99 }) {
        return TakeGrade(passed: false, message: "Too loud. Move back from the microphone a little.")
    }
    let (audio, r) = halved(samples, rate)
    let size = Int(r * 0.045), hop = Int(r * 0.02)
    var pitches: [Double] = []
    var start = 0
    var heard = false
    while size > 0 && start + size <= audio.count {
        let frame = Array(audio[start..<(start + size)])
        let power = frame.reduce(Float(0)) { $0 + $1 * $1 } / Float(size)
        if power > 0.0001 {
            heard = true
            if let hz = framePitch(frame, rate: r) { pitches.append(69 + 12 * log2(hz / 440)) }
        }
        start += hop
    }
    if !heard { return TakeGrade(passed: false, message: "I couldn't hear you. Sing a bit louder.", silent: true) }
    if Double(pitches.count) * 0.02 < 0.6 {
        return TakeGrade(passed: false, message: "Hold the vowel longer and more clearly.")
    }
    // Ignore the scoop into the note and the tail off it.
    let edge = pitches.count / 8
    let held = Array(pitches[edge..<(pitches.count - edge)])
    // Fold onto one octave around a typical frame so an octave slip doesn't look like wobble.
    let anchor = Int((held.sorted()[held.count / 2]).rounded())
    let folded = held.map { pitchOffset($0, target: anchor) }.sorted()
    let middle = folded[folded.count / 2]
    let wobble = folded.map { abs($0 - middle) }.sorted()[folded.count / 2] * 100
    var cents: Double? = nil
    if let target {
        cents = pitchOffset(Double(anchor) + middle, target: target) * 100
        if let cents, abs(cents) > tolerance {
            return TakeGrade(passed: false, message: cents < 0 ? "A little low. Aim higher." : "A little high. Aim lower.", cents: cents)
        }
    }
    if wobble > max(tolerance, 50) {
        return TakeGrade(passed: false, message: "Keep the note steadier.", cents: cents)
    }
    return TakeGrade(passed: true, message: "Got it!", cents: cents)
}

func writeMonoWAV(_ samples: [Float], rate: Double, to url: URL) throws {
    func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var pcm = Data(capacity: samples.count * 2)
    for s in samples { pcm.append(bytes(Int16(max(-1, min(1, s)) * 32767))) }
    var out = Data("RIFF".utf8)
    out += bytes(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
    out += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
    out += bytes(UInt32(rate)) + bytes(UInt32(rate) * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
    out += Data("data".utf8) + bytes(UInt32(pcm.count)) + pcm
    try out.write(to: url, options: .atomic)
}

/// Microphone samples in memory. The tap runs on the audio thread, so this stays off the main actor.
final class MicCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private(set) var rate = 48000.0
    private var started: UInt64?
    /// Host time of the first sample, for lining a take up with playback.
    var firstHostTime: UInt64? { lock.lock(); defer { lock.unlock() }; return started }
    var isRunning: Bool { engine.isRunning }
    var inputLatency: Double { engine.inputNode.presentationLatency }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Narrator", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone found."])
        }
        rate = format.sampleRate
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, when in
            guard let self, let data = buffer.floatChannelData?[0] else { return }
            self.lock.lock()
            if self.started == nil && when.isHostTimeValid {
                let elapsed = AVAudioTime.hostTime(forSeconds: Double(self.samples.count) / self.rate)
                self.started = when.hostTime - min(when.hostTime, elapsed)
            }
            self.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
            self.lock.unlock()
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
    }

    func recent(_ seconds: Double) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Array(samples.suffix(Int(seconds * rate)))
    }

    func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); defer { lock.unlock() }
        return samples
    }
}

/// Makes sample zero the moment `lead` seconds into the recording: trims a positive lead, pads a negative one.
func alignTake(_ samples: [Float], rate: Double, lead: Double) -> [Float] {
    let shift = Int((lead * rate).rounded())
    if shift >= 0 { return Array(samples.dropFirst(shift)) }
    return [Float](repeating: 0, count: -shift) + samples
}

// A recording made with web/karaoke.html: one mono WAV whose "edks" chunk lists the takes.

struct PhoneTake: Decodable, Equatable {
    let lyric: String
    let kind: String // "syllable", "vowel" or "reading"
    let text: String?
    let start: Int
    let end: Int
}

struct PhoneRecording {
    let samples: [Float]
    let rate: Double
    let takes: [PhoneTake]
}

func phoneError(_ message: String) -> NSError {
    NSError(domain: "Narrator", code: 9, userInfo: [NSLocalizedDescriptionKey: message])
}

func parsePhoneWAV(_ data: Data) throws -> PhoneRecording {
    let bytes = [UInt8](data)
    func number(_ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
    func tag(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
    guard bytes.count > 44, tag(0) == "RIFF", tag(8) == "WAVE" else { throw phoneError("That isn't a WAV file.") }
    struct List: Decodable { let takes: [PhoneTake]; enum CodingKeys: String, CodingKey { case takes = "segments" } }
    var rate = 0.0, samples: [Float] = [], takes: [PhoneTake] = [], mono16 = false
    var at = 12
    while at + 8 <= bytes.count {
        let size = number(at + 4, 4), body = at + 8
        guard size >= 0, body + size <= bytes.count else { throw phoneError("The recording is cut off. Save it again on the phone.") }
        switch tag(at) {
        case "fmt " where size >= 16:
            mono16 = number(body, 2) == 1 && number(body + 2, 2) == 1 && number(body + 14, 2) == 16
            rate = Double(number(body + 4, 4))
        case "data":
            samples = (0..<size / 2).map { Float(Int16(bitPattern: UInt16(number(body + $0 * 2, 2)))) / 32768 }
        case "edks":
            takes = try JSONDecoder().decode(List.self, from: Data(bytes[body..<body + size])).takes
        default: break
        }
        at = body + size + size % 2
    }
    guard mono16, rate > 0, !samples.isEmpty else { throw phoneError("That WAV isn't from the phone recorder.") }
    guard !takes.isEmpty else { throw phoneError("This WAV has no list of takes. Import a file saved by the phone recorder.") }
    guard takes.allSatisfy({ $0.start >= 0 && $0.start < $0.end && $0.end <= samples.count }) else {
        throw phoneError("The list of takes doesn't match the audio.")
    }
    return PhoneRecording(samples: samples, rate: rate, takes: takes)
}

/// Reads the saved zip, or the WAV inside it.
func readPhoneRecording(_ url: URL) throws -> PhoneRecording {
    guard url.pathExtension.lowercased() == "zip" else { return try parsePhoneWAV(Data(contentsOf: url)) }
    let folder = FileManager.default.temporaryDirectory.appending(path: "narrator-phone-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let unzip = Process()
    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    unzip.arguments = ["-x", "-k", url.path, folder.path]
    try unzip.run()
    unzip.waitUntilExit()
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
    guard unzip.terminationStatus == 0, let wav = files.first(where: {
        $0.pathExtension.lowercased() == "wav" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }) else { throw phoneError("No recording was found in that zip.") }
    return try parsePhoneWAV(Data(contentsOf: wav))
}
