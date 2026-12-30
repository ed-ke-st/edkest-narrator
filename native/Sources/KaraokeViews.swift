import AVFoundation
import SwiftUI

/// Runs a guided pack hands-free: listen to the note, sing it, keep it if it's close enough, move on.
@MainActor
final class KaraokeRunner: ObservableObject {
    enum Phase: Equatable { case idle, listen, sing, checking, result }

    @Published var phase = Phase.idle
    @Published var progress = 0.0
    @Published var offset: Double? = nil
    @Published var grade: TakeGrade? = nil
    @Published var note = ""
    private var task: Task<Void, Never>?

    var running: Bool { phase != .idle }

    struct Settings {
        var shift = 0
        var tolerance = 60.0
        var headphones = false
    }

    /// `keep` cleans and saves an accepted take. It returns nil on success or a reason to try again.
    func start(pending: [Int], items: [GuidedSyllableItem], settings: Settings, player: Player,
               select: @escaping (Int) -> Void, keep: @escaping (Int, URL) async -> String?) {
        stop(player: player)
        note = ""
        phase = .listen
        task = Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                note = "Allow microphone access in System Settings, then start again."
                phase = .idle
                return
            }
            var queue = pending, misses = 0, silent = 0
            do {
                while let index = queue.first {
                    try Task.checkCancellation()
                    select(index)
                    let midi = items[index].midi.map { $0 + settings.shift }
                    grade = nil; offset = nil; progress = 0
                    phase = .listen
                    if let midi { tone(midi, seconds: 0.9, player: player) }
                    try await Task.sleep(for: .seconds(1.2))
                    player.stop()

                    let mic = MicCapture()
                    try mic.start()
                    defer { _ = mic.stop() }
                    phase = .sing
                    if let midi, settings.headphones { tone(midi, seconds: 2.0, player: player) }
                    let length = 2.5, began = Date()
                    while Date().timeIntervalSince(began) < length {
                        try await Task.sleep(for: .milliseconds(60))
                        progress = min(1, Date().timeIntervalSince(began) / length)
                        offset = midi.flatMap { target in livePitch(mic.recent(0.05), rate: mic.rate).map { pitchOffset($0, target: target) } }
                    }
                    player.stop()
                    let samples = mic.recent(length + 1), rate = mic.rate
                    phase = .checking
                    var result = await Task.detached { gradeTake(samples, rate: rate, target: midi, tolerance: settings.tolerance) }.value
                    if result.passed {
                        let url = FileManager.default.temporaryDirectory.appending(path: "narrator-karaoke-\(UUID()).wav")
                        defer { try? FileManager.default.removeItem(at: url) }
                        try writeMonoWAV(samples, rate: rate, to: url)
                        try Task.checkCancellation()
                        if let reason = await keep(index, url) { result = TakeGrade(passed: false, message: reason) }
                    }
                    try Task.checkCancellation()
                    grade = result
                    phase = .result
                    silent = result.silent ? silent + 1 : 0
                    if result.passed {
                        queue.removeFirst()
                        misses = 0
                    } else {
                        misses += 1
                        // Come back to a stubborn one after the others.
                        if misses >= 3 && queue.count > 1 { queue.append(queue.removeFirst()); misses = 0 }
                    }
                    try await Task.sleep(for: .seconds(result.passed ? 0.7 : 1.5))
                    if silent >= 3 {
                        note = "Paused because I couldn't hear anything. Check the microphone, then start again."
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                note = error.localizedDescription
            }
            phase = .idle
        }
    }

    func stop(player: Player) {
        task?.cancel()
        task = nil
        if player.key == "karaoke-tone" { player.stop() }
        phase = .idle
        offset = nil
    }

    private func tone(_ midi: Int, seconds: Double, player: Player) {
        guard let url = writeReferenceToneWAV(midi: midi, duration: seconds) else { return }
        player.stop()
        player.playRange(url, key: "karaoke-tone", title: "Pitch \(midiName(midi))", start: 0, end: seconds)
    }
}

struct KaraokeCard: View {
    @ObservedObject var runner: KaraokeRunner
    let item: GuidedSyllableItem
    let number: Int
    let total: Int
    let shift: Int

    private var caption: String {
        switch runner.phase {
        case .idle: "Press Start and sing each one when the bar moves."
        case .listen: "Listen…"
        case .sing: "Sing and hold it"
        case .checking: "Checking…"
        case .result: runner.grade?.message ?? ""
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("\(number) of \(total)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Color.soft)
            // The held sound fills in as you sing it.
            Text(item.hold)
                .font(.system(size: 42, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(Color.ink.opacity(0.28))
                .overlay(alignment: .leading) {
                    GeometryReader { area in
                        Text(item.hold)
                            .font(.system(size: 42, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(Color.accent)
                            .frame(width: area.size.width, height: area.size.height, alignment: .leading)
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: area.size.width * (runner.phase == .sing ? runner.progress : 0))
                            }
                    }
                }
                .padding(.horizontal, 16)
            Text(item.hint).font(.system(size: 12)).foregroundStyle(Color.soft)
            if let midi = item.midi {
                Text("Note \(midiName(midi + shift))").font(.system(size: 12, weight: .medium)).monospacedDigit()
                // Pitch needle: centre is on the note, one end is two semitones low, the other two high.
                GeometryReader { area in
                    ZStack {
                        Capsule().fill(Color.rule).frame(height: 4)
                        Rectangle().fill(Color.soft).frame(width: 2, height: 16)
                        if let offset = runner.offset {
                            Circle().fill(abs(offset) <= 0.6 ? Color.accent : Color.ink)
                                .frame(width: 14, height: 14)
                                .offset(x: max(-2, min(2, offset)) / 4 * (area.size.width - 14))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(width: 260, height: 18)
                .accessibilityLabel("Pitch meter")
            }
            Text(caption)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(runner.phase == .result && runner.grade?.passed == false ? Color.accentText : Color.ink)
        }
        .padding(.vertical, 16).frame(maxWidth: .infinity)
        .background(Color.sand.opacity(0.75), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.rule) }
    }
}

extension Store {
    /// Splits a phone recording into cleaned clips for one singer. Returns a summary.
    /// A reading only becomes the singer's voice sample if they don't have one already.
    func importPhoneRecording(_ url: URL, singerID: UUID?, newName: String, packName: String,
                              progress: @escaping (String) -> Void) async throws -> (singer: UUID, summary: String) {
        progress("Reading the recording…")
        let recording = try await Task.detached { try readPhoneRecording(url) }.value
        let work = FileManager.default.temporaryDirectory.appending(path: "narrator-import-\(UUID())")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        func slice(_ take: PhoneTake) throws -> URL {
            let file = work.appending(path: "\(take.start).wav")
            try writeMonoWAV(Array(recording.samples[take.start..<take.end]), rate: recording.rate, to: file)
            return file
        }

        var singer = singerID
        var notes: [String] = []
        if let reading = recording.takes.first(where: { $0.kind == "reading" }) {
            let seconds = Double(reading.end - reading.start) / recording.rate
            if voice(singer) != nil {
                notes.append("Kept the singer's existing voice sample.")
            } else if let saved = saveLongerSingerSample(targetSingerID: singer, newName: singer == nil ? newName : nil,
                                                         text: reading.text ?? "", from: try slice(reading), trimStart: 0, trimEnd: min(seconds, 30)) {
                singer = saved.id
                notes.append("Saved the reading as the voice sample.")
            } else {
                notes.append("The reading couldn't be saved.")
            }
        }
        guard let singer = singer ?? addSingingSinger(name: newName)?.id else { throw phoneError("Enter a name for the new singer.") }

        let clips = recording.takes.filter { $0.kind != "reading" }
        let prefix = packName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Phone" : packName
        let group = UUID()
        var saved = 0
        for (number, take) in clips.enumerated() {
            progress("Cleaning \(number + 1) of \(clips.count)…")
            let file = try slice(take)
            let cleaned: Result<(url: URL, meta: [String: Any]), Error> = await withCheckedContinuation { done in
                previewCleanedClip(from: file) { done.resume(returning: $0) }
            }
            guard case .success(let clip) = cleaned else { continue }
            defer { try? FileManager.default.removeItem(at: clip.url) }
            if saveCleanedSingingClip(name: "\(prefix) · \(take.lyric)", lyric: take.lyric, groupID: group, singerID: singer, cleanedURL: clip.url) != nil {
                saved += 1
            }
        }
        notes.insert("Imported \(saved) of \(clips.count) clips.", at: 0)
        return (singer, notes.joined(separator: " "))
    }
}
