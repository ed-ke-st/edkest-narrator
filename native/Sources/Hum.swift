import AVFoundation
import SwiftUI

/// Plays a count-in and the trimmed backing while recording, and returns the take on the backing's timeline.
@MainActor
final class HumRunner: ObservableObject {
    static let limit = 180.0 // the longest guide the engine accepts

    enum Phase: Equatable { case idle, countIn, singing }

    @Published var phase = Phase.idle
    @Published var seconds = 0.0
    @Published var total = 0.0
    @Published var level = 0.0
    @Published var problem: String?

    private var engine: AVAudioEngine?
    private var mic: MicCapture?
    private var task: Task<Void, Never>?
    private var finishRequested = false

    var running: Bool { phase != .idle }

    func start(backing: URL, from start: Double, to end: Double?, bpm: Double, offset: Double, gain: Double, done: @escaping (URL) -> Void) {
        cancel()
        problem = nil
        phase = .countIn
        task = Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                problem = "Allow microphone access in System Settings, then start again."
                phase = .idle
                return
            }
            do {
                try Task.checkCancellation()
                try await record(backing: backing, from: start, to: end, bpm: bpm, offset: offset, gain: gain, done: done)
            } catch is CancellationError {
                return
            } catch {
                problem = error.localizedDescription
            }
            close()
        }
    }

    /// Keeps what has been sung so far.
    func finish() { finishRequested = true }

    func cancel() {
        task?.cancel()
        task = nil
        close()
    }

    private func close() {
        engine?.stop()
        engine = nil
        _ = mic?.stop()
        mic = nil
        phase = .idle
        level = 0
    }

    private func record(backing: URL, from start: Double, to end: Double?, bpm: Double, offset: Double, gain: Double, done: (URL) -> Void) async throws {
        let file = try AVAudioFile(forReading: backing)
        let format = file.processingFormat, rate = format.sampleRate
        let first = AVAudioFramePosition(max(0, start) * rate)
        let last = min(file.length, end.map { AVAudioFramePosition($0 * rate) } ?? file.length)
        let frames = min(last - first, AVAudioFramePosition(Self.limit * rate))
        guard frames > 0, let clicks = countInBuffer(format: format, bpm: bpm, offset: offset) else {
            throw humError("The trimmed backing track is empty.")
        }

        let mic = MicCapture()
        try mic.start()
        self.mic = mic
        let engine = AVAudioEngine(), node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        self.engine = engine
        node.volume = Float(max(0, min(1, gain)))

        node.scheduleBuffer(clicks, completionHandler: nil)
        node.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(frames), at: nil, completionHandler: nil)
        let lead = 0.3
        let playAt = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: lead)
        guard engine.isRunning, mic.isRunning else { throw humError("Audio device changed. Start again.") }
        node.play(at: AVAudioTime(hostTime: playAt))

        let countIn = Double(clicks.frameLength) / rate
        total = Double(frames) / rate
        seconds = 0
        finishRequested = false
        let began = Date().addingTimeInterval(lead + countIn)
        // Half a second past the end, so a held last note isn't clipped by the delay.
        while Date().timeIntervalSince(began) < total + 0.5 && !finishRequested {
            try await Task.sleep(for: .milliseconds(60))
            guard engine.isRunning, mic.isRunning else { throw humError("Audio device changed. Start again.") }
            let now = Date().timeIntervalSince(began)
            phase = now < 0 ? .countIn : .singing
            seconds = min(total, max(0, now))
            let recent = mic.recent(0.06)
            level = recent.isEmpty ? 0 : min(1, Double(recent.map(abs).max() ?? 0) * 1.5)
        }
        try Task.checkCancellation()

        // The singer hears the backing one output delay late, and their voice arrives one input delay after that.
        let delay = engine.outputNode.presentationLatency + mic.inputLatency
        engine.stop()
        let samples = mic.stop()
        self.mic = nil
        guard let firstHost = mic.firstHostTime else { throw humError("Nothing was recorded. Check the microphone.") }
        let zero = AVAudioTime.seconds(forHostTime: playAt) + countIn + delay
        let aligned = alignTake(samples, rate: mic.rate, lead: zero - AVAudioTime.seconds(forHostTime: firstHost))
        let take = Array(aligned.prefix(Int(min(Self.limit, total + 0.5) * mic.rate)))
        guard take.contains(where: { abs($0) > 0.01 }) else { throw humError("I couldn't hear anything. Check the microphone and try again.") }
        let url = FileManager.default.temporaryDirectory.appending(path: "narrator-hum-\(UUID()).wav")
        try writeMonoWAV(take, rate: mic.rate, to: url)
        done(url)
    }

    /// Four clicks at the song's tempo, the first one higher.
    private func countInBuffer(format: AVAudioFormat, bpm: Double, offset: Double) -> AVAudioPCMBuffer? {
        let beat = 60 / max(30, min(300, bpm)), rate = format.sampleRate
        let remainder = max(0, offset).truncatingRemainder(dividingBy: beat)
        let padding = remainder < 1e-6 ? 0 : beat - remainder
        let count = AVAudioFrameCount((beat * 4 + padding) * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = count
        for channel in 0..<Int(format.channelCount) {
            for i in 0..<Int(count) {
                let t = Double(i) / rate, n = Int(t / beat), into = t - Double(n) * beat
                channels[channel][i] = n < 4 && into < 0.04
                    ? Float(0.4 * sin(2 * .pi * (n == 0 ? 1320 : 880) * into) * (1 - into / 0.04)) : 0
            }
        }
        return buffer
    }

    private func humError(_ message: String) -> NSError {
        NSError(domain: "Narrator", code: 10, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

struct HumSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = HumRunner()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hum the melody").font(.system(size: 22, weight: .semibold)).kerning(-0.5)
                Text("Wear headphones. After four clicks, hum or sing along with the backing. Press Use this take when you've finished.")
                    .font(.system(size: 12.5)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 8) {
                Text(runner.phase == .countIn ? "Get ready…" : runner.phase == .singing ? "Recording" : "Ready")
                    .font(.system(size: 16, weight: .semibold))
                ProgressView(value: runner.seconds, total: max(1, runner.total))
                    .accessibilityLabel("Position in the backing track")
                HStack {
                    ProgressView(value: runner.level).frame(width: 120).accessibilityLabel("Microphone level")
                    Spacer()
                    Text(String(format: "%.0f / %.0f s", runner.seconds, runner.total)).monospacedDigit()
                }
                .font(.system(size: 12)).foregroundStyle(Color.soft)
            }
            .padding(14).frame(maxWidth: .infinity)
            .background(Color.sand.opacity(0.75), in: .rect(cornerRadius: 12))
            if let problem = runner.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(Color.accentText)
            }
            HStack(spacing: 8) {
                if runner.running {
                    Button("Use this take") { runner.finish() }
                        .buttonStyle(Filled(height: 38)).clipShape(.rect(cornerRadius: 8))
                        .disabled(runner.phase != .singing)
                } else {
                    Button("Start") { start() }
                        .buttonStyle(Filled(height: 38)).clipShape(.rect(cornerRadius: 8))
                }
                Spacer()
                Button("Cancel") { runner.cancel(); dismiss() }
                    .buttonStyle(Outlined(height: 38)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 480).background(Color.paper).foregroundStyle(Color.ink)
        .onDisappear { runner.cancel() }
    }

    private func start() {
        let song = store.currentSong
        guard let backing = store.backingURL(of: song) else { return }
        player.stop()
        runner.start(backing: backing, from: song.backingStart, to: song.backingEnd, bpm: song.bpm, offset: song.offset, gain: song.backingGain) { url in
            dismiss()
            guard store.currentSong.id == song.id else { try? FileManager.default.removeItem(at: url); return }
            store.detectMelody(from: url)
        }
    }
}
