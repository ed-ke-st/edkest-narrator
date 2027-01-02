import AVFoundation
import SwiftUI

/// Plays a count-in and the trimmed backing while recording, and returns the take on the backing's timeline.
@MainActor
final class HumRunner: ObservableObject {
    static let limit = 180.0 // the longest guide the engine accepts

    enum Phase: Equatable { case idle, countIn, singing }

    @Published private(set) var practicing = false
    @Published var phase = Phase.idle
    @Published var cueTime: Double?
    @Published var seconds = 0.0
    @Published var total = 0.0
    @Published var level = 0.0
    @Published var problem: String?
    @Published var pending: UUID?
    @Published var draft: HumDraft?
    var recording = Data()

    func discard() {
        pending = nil
        draft = nil
        recording = Data()
        cancel()
    }

    private var engine: AVAudioEngine?
    private var mic: MicCapture?
    private var task: Task<Void, Never>?
    private var finishRequested = false

    var running: Bool { phase != .idle }

    func start(practice: Bool, backing: URL, from start: Double, to end: Double?, bpm: Double, offset: Double, gain: Double, done: @escaping (URL) -> Void) {
        cancel()
        practicing = practice
        problem = nil
        seconds = 0
        total = 0
        phase = .countIn
        task = Task {
            if !practice {
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                guard !Task.isCancelled else { return }
                guard allowed else {
                    problem = "Allow microphone access in System Settings, then start again."
                    close()
                    return
                }
            }
            do {
                try Task.checkCancellation()
                try await play(practice: practice, backing: backing, from: start, to: end, bpm: bpm, offset: offset, gain: gain, done: done)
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
        practicing = false
        cueTime = nil
        level = 0
    }

    private func play(practice: Bool, backing: URL, from start: Double, to end: Double?, bpm: Double, offset: Double, gain: Double, done: (URL) -> Void) async throws {
        let file = try AVAudioFile(forReading: backing)
        let format = file.processingFormat, rate = format.sampleRate
        let first = AVAudioFramePosition(max(0, start) * rate)
        let last = min(file.length, end.map { AVAudioFramePosition($0 * rate) } ?? file.length)
        let frames = min(last - first, AVAudioFramePosition(Self.limit * rate))
        guard frames > 0, let clicks = countInBuffer(format: format, bpm: bpm, offset: offset) else {
            throw humError("The trimmed backing track is empty.")
        }

        let mic = practice ? nil : MicCapture()
        try mic?.start()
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
        guard engine.isRunning, mic?.isRunning != false else { throw humError("Audio device changed. Start again.") }
        node.play(at: AVAudioTime(hostTime: playAt))

        let countIn = Double(clicks.frameLength) / rate
        total = Double(frames) / rate
        seconds = 0
        finishRequested = false
        // Use the scheduled audio clock for both the display and saved take.
        let audibleZero = AVAudioTime.seconds(forHostTime: playAt) + countIn + engine.outputNode.presentationLatency
        func elapsed() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) - audibleZero }
        // Half a second past the end, so a held last note isn't clipped by the delay.
        let inputDelay = mic?.inputLatency ?? 0
        while elapsed() < total + 0.5 + inputDelay && !finishRequested {
            try await Task.sleep(for: .milliseconds(30))
            guard engine.isRunning, mic?.isRunning != false else { throw humError("Audio device changed. Start again.") }
            let now = elapsed()
            cueTime = now
            phase = now < 0 ? .countIn : .singing
            seconds = min(total, max(0, now))
            let recent = mic?.recent(0.06) ?? []
            level = recent.isEmpty ? 0 : min(1, Double(recent.map(abs).max() ?? 0) * 1.5)
        }
        try Task.checkCancellation()

        guard let mic else { return } // Practice never analyzes or saves a take.
        // The singer hears the backing one output delay late, and their voice arrives one input delay after that.
        if finishRequested && inputDelay > 0 {
            try await Task.sleep(for: .seconds(inputDelay))
            try Task.checkCancellation()
        }
        engine.stop()
        let samples = mic.stop()
        self.mic = nil
        guard let firstHost = mic.firstHostTime else { throw humError("Nothing was recorded. Check the microphone.") }
        let zero = audibleZero + inputDelay
        let aligned = alignTake(samples, rate: mic.rate, lead: zero - AVAudioTime.seconds(forHostTime: firstHost))
        let take = Array(aligned.prefix(Int(min(Self.limit, total + 0.5) * mic.rate)))
        guard take.contains(where: { abs($0) > 0.01 }) else { throw humError("I couldn't hear anything. Check the microphone and try again.") }
        let url = FileManager.default.temporaryDirectory.appending(path: "narrator-hum-\(UUID()).wav")
        do { try writeMonoWAV(take, rate: mic.rate, to: url) }
        catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        done(url)
    }

    /// Four clicks at the song's tempo, the first one higher.
    private func countInBuffer(format: AVAudioFormat, bpm: Double, offset: Double) -> AVAudioPCMBuffer? {
        let beat = 60 / max(30, min(300, bpm)), rate = format.sampleRate
        let remainder = offset - floor(offset / beat) * beat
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

private struct HumCuePanel: View {
    let guide: HumGuide
    let time: Double?
    let practice: Bool

    var body: some View {
        VStack(spacing: 6) {
            if let first = guide.cues.first, let last = guide.cues.last {
                if let time {
                    switch guide.step(at: time) {
                    case .wait(let i):
                        let cue = guide.cues[i]
                        Text(i == 0 ? "Wait" : "Rest").foregroundStyle(Color.soft)
                        Text(String(format: "Hum in %.1f s", cue.start - time))
                            .font(.title2.bold()).monospacedDigit()
                        detail(cue)
                    case .hum(let i):
                        let cue = guide.cues[i]
                        Text("Hum now").foregroundStyle(Color.accentText).bold()
                        Text(cue.syllable).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.6)
                        ProgressView(value: min(1, max(0, (time - cue.start) / (cue.end - cue.start))))
                            .tint(Color.accent).accessibilityLabel("Current note")
                        Text("Phrase \(cue.phrase)  ·  Note \(cue.number) of \(cue.count)").foregroundStyle(Color.soft)
                        if i+1 < guide.cues.count {
                            Text("Next · " + guide.cues[i+1].syllable).lineLimit(1)
                        }
                    case .finished:
                        Text(guide.targeted ? "Stop humming" : "End of existing melody").font(.title2.bold())
                        Text(guide.targeted ? "Finishing automatically…" : practice ? "Choose End practice when ready." : "Choose Finish recording when ready.")
                    case .free: EmptyView()
                    }
                } else {
                    Text(String(format: "Aim for %.2f–%.2f s", first.start, last.end))
                        .font(.title3.bold()).monospacedDigit()
                    Text(guide.cues.map(\.syllable).joined(separator: "  ·  ")).lineLimit(2)
                    Text(guide.targeted ? "Follow one note per cue. Stay quiet before and after the line." :
                         "Follow the existing notes as a guide, or hum a new melody.")
                }
            } else {
                Text("Free humming").font(.headline)
                Text(guide.targeted ? "This phrase has no timed notes. Hum only inside the gap between its neighbors." : "Start with the backing and leave a half-second of silence between lines.")
            }
        }
        .font(.callout).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 138)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ cue: HumGuide.Cue) -> some View {
        Text("Phrase \(cue.phrase)  ·  Note \(cue.number) of \(cue.count)  ·  \(cue.syllable)")
            .font(.callout).lineLimit(1).foregroundStyle(Color.soft)
    }
}

private struct HumTakeReview: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var draft: HumDraft
    let recording: Data
    let retry: () -> Void
    @State private var history: [[SongNote]] = []
    @State private var audio: AVAudioPlayer?
    @State private var problem: String?

    private var issue: String? {
        store.currentSong == draft.song ? draft.issue : "The song changed. Record a new take."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review your take").font(.title2.bold())
            Text("\(draft.notes.count) notes" + (draft.required.map { "  ·  \($0) syllables" } ?? ""))
                .font(.headline)
            HStack {
                Button("Play recording") { listen() }
                Button("Play edited notes") { playNotes() }.disabled(draft.notes.isEmpty)
                Button("Stop") { stop() }
            }
            Text("Listen to each note. Remove extras, split a long note in two or add a missing cue. The recording stays unchanged.")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(draft.notes.enumerated()), id: \.element.id) { i, note in
                        row(i, note)
                    }
                }
            }.frame(height: 208)
            HStack {
                Button("Undo edit") {
                    stop()
                    if let notes = history.popLast() { draft.notes = notes }
                }.disabled(history.isEmpty)
                let cues = draft.availableCues
                if draft.target != nil {
                    Menu("Add missing cue") {
                        ForEach(cues) { cue in
                            Button("\(cue.lyric)  ·  \(midiName(cue.midi))  ·  \(position(cue))") {
                                edit { $0.insertCue(cue.id) }
                            }
                        }
                    }.disabled(cues.isEmpty).frame(width: 156)
                }
            }
            Text(problem ?? issue ?? "Ready to review pitch and timing.")
                .font(.callout).foregroundStyle(Color.accentText).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Another take") { stop(); retry() }
                Spacer()
                Button("Cancel") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use this take") {
                    stop()
                    if store.confirmMelody(draft, hummed: true) { dismiss() }
                    else if let message = store.problem { problem = message; store.problem = nil }
                }.buttonStyle(Filled(height: 36)).disabled(issue != nil)
            }
        }
        .padding(22).frame(width: 520).background(Color.paper).foregroundStyle(Color.ink)
        .onDisappear { stop() }
    }

    private func position(_ note: SongNote) -> String {
        String(format: "%.2f s", draft.song.offset + draft.song.seconds(at: note.beat))
    }

    private func row(_ i: Int, _ note: SongNote) -> some View {
        HStack(spacing: 10) {
            Button { listen(note) } label: { Image(systemName: "play.fill") }
                .accessibilityLabel("Hear recorded note \(i+1)")
            Text("\(i+1)").monospacedDigit().frame(width: 28)
            Text(position(note)).monospacedDigit()
            Spacer()
            Stepper(midiName(note.midi), value: Binding(get: { note.midi }, set: { pitch in
                edit { $0.notes[i].midi = pitch }
            }), in: 40...81).fixedSize().accessibilityLabel("Pitch of note \(i+1)")
            Button("Split") { edit { $0.split(i) } }.disabled(draft.splitBeat(i) == nil)
            Button("Remove") { edit { $0.notes.remove(at: i) } }
                .accessibilityLabel("Remove note \(i+1)")
        }.padding(.vertical, 3)
    }

    private func edit(_ change: (inout HumDraft) -> Void) {
        stop()
        problem = nil
        if history.count >= 50 { history.removeFirst() }
        history.append(draft.notes)
        change(&draft)
    }

    @State private var stopTask: Task<Void, Never>?
    private func stop() {
        stopTask?.cancel()
        stopTask = nil
        audio?.stop()
        audio = nil
    }

    private func listen(_ note: SongNote? = nil) {
        stop()
        do {
            let sound = try AVAudioPlayer(data: recording)
            if let note {
                let start = draft.song.seconds(at: note.beat)
                sound.currentTime = max(0, draft.song.offset + start)
                let duration = draft.song.seconds(at: note.beat + note.beats) - start
                stopTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(0.01, duration)))
                    if !Task.isCancelled { sound.stop() }
                }
            } else if let target = draft.target,
                      let cue = HumGuide(song: draft.song, target: target).cues.first {
                sound.currentTime = max(0, min(sound.duration - 0.1, cue.start - 0.5))
            }
            audio = sound
            problem = sound.play() ? nil : "Unable to play this recording."
        } catch { problem = "Unable to open the recording." }
    }

    private func playNotes() {
        stop()
        let url = FileManager.default.temporaryDirectory.appending(path: "hum-preview-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let samples = draft.previewSamples()
            guard !samples.isEmpty else { problem = "Check note timing before playing."; return }
            try writeMonoWAV(samples, rate: 16000, to: url)
            let sound = try AVAudioPlayer(data: Data(contentsOf: url))
            audio = sound
            problem = sound.play() ? nil : "Unable to play the notes."
        } catch { problem = "Unable to preview these notes." }
    }
}

struct HumSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = HumRunner()
    @State private var activeGuide: HumGuide?
    @State private var targetPhraseID: UUID? // nil replaces the whole melody

    var body: some View {
        VStack(spacing: 0) {
            if let draft = runner.draft {
                HumTakeReview(draft: draft, recording: runner.recording) {
                    runner.discard()
                    start(practice: false)
                }.id(draft.request)
            } else if runner.pending != nil {
                VStack(spacing: 16) {
                    ProgressView("Finding notes…")
                    Button("Use this take") {}.disabled(true)
                    Button("Cancel") { runner.discard(); dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(32).frame(width: 400)
            } else {
                capture
            }
        }.onDisappear { runner.discard() }
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hum the melody").font(.system(size: 22, weight: .semibold)).kerning(-0.5)
                Text("Wear headphones. Practice plays the backing without the microphone. Choose Start recording when ready. Follow the cues after four clicks.")
                    .font(.system(size: 12.5)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Melody to replace", selection: $targetPhraseID) {
                    Text("Whole melody").tag(Optional<UUID>.none)
                    ForEach(Array(store.currentSong.phrases.enumerated()), id: \.element.id) { i, phrase in
                        Text(label(for: phrase, number: i + 1)).tag(Optional<UUID>.some(phrase.id))
                    }
                }
                .pickerStyle(.menu)
                .disabled(runner.running)
                if targetPhraseID != nil {
                    Text("Playback starts at the beginning of the trim and stops shortly after the last cue. Review the notes before replacing the line.")
                        .font(.system(size: 12)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 12.5))
            VStack(spacing: 8) {
                Text(runner.phase == .countIn ? "Get ready…" : runner.phase == .singing ? (runner.practicing ? "Practice · mic off" : "Recording") : "Ready")
                    .font(.system(size: 16, weight: .semibold))
                HumCuePanel(guide: activeGuide ?? HumGuide(song: store.currentSong, target: targetPhraseID), time: runner.cueTime, practice: runner.practicing)
                ProgressView(value: runner.seconds, total: max(1, runner.total))
                    .accessibilityLabel("Position in the backing track")
                HStack {
                    if !runner.practicing {
                        ProgressView(value: runner.level).frame(width: 120).accessibilityLabel("Microphone level")
                    }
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
                if runner.practicing {
                    Button("End practice") { runner.cancel() }.buttonStyle(Outlined(height: 38))
                } else if runner.running {
                    Button("Finish recording") { runner.finish() }
                        .buttonStyle(Filled(height: 38)).clipShape(.rect(cornerRadius: 8))
                        .disabled(runner.phase != .singing)
                } else {
                    Button("Practice") { start(practice: true) }.buttonStyle(Outlined(height: 38))
                    Button("Start recording") { start(practice: false) }
                        .buttonStyle(Filled(height: 38)).clipShape(.rect(cornerRadius: 8))
                }
                Spacer()
                Button("Cancel") { runner.cancel(); dismiss() }
                    .buttonStyle(Outlined(height: 38)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 480).background(Color.paper).foregroundStyle(Color.ink)
        .onChange(of: runner.running) { if !runner.running { activeGuide = nil } }
        .onChange(of: targetPhraseID) { runner.problem = nil }

    }

    private func label(for phrase: SongPhrase, number: Int) -> String {
        var text = (phrase.lyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = phrase.notes.map(\.lyric).filter { !$0.isEmpty }.joined(separator: " ") }
        if text.isEmpty { return "Phrase \(number)" }
        return "\(number). \(text.count > 28 ? "\(text.prefix(28))…" : text)"
    }

    private func start(practice: Bool) {
        let song = store.currentSong
        guard let backing = store.backingURL(of: song) else { return }
        let target = targetPhraseID
        let phrase = song.phrases.first { $0.id == target }
        guard target == nil || phrase != nil else {
            targetPhraseID = nil
            runner.problem = "That phrase is no longer in the song. Choose again, then start."
            return
        }
        if let target {
            let guide = HumGuide(song: song, target: target)
            let duration = (song.backingEnd ?? song.backingDuration) - song.backingStart
            let limit = min(HumRunner.limit, duration > 0 ? duration : HumRunner.limit)
            if let last = guide.cues.last, last.end > limit + 0.00001 {
                runner.problem = String(format: "This line ends at %.2f s, beyond the %.2f s recording window. Check the trim or move the phrase earlier.", last.end, limit)
                return
            }
        }
        let guide = HumGuide(song: song, target: target)
        activeGuide = guide
        var end = song.backingEnd
        if target != nil, let last = guide.cues.last {
            end = min(end ?? .infinity, song.backingStart + last.end + 0.5)
        }
        player.stop()
        runner.start(practice: practice, backing: backing, from: song.backingStart, to: end, bpm: HumGuide.countInBPM(song), offset: song.offset + song.seconds(at: 0), gain: song.backingGain) { [weak runner, weak store] url in
            guard let runner, let store else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            // The take only applies to the song and line it was sung for.
            let current = store.currentSong
            guard current == song else {
                try? FileManager.default.removeItem(at: url)
                runner.problem = "The song or phrase changed, so this take was discarded. Start again."
                return
            }
            guard let data = try? Data(contentsOf: url) else {
                try? FileManager.default.removeItem(at: url)
                runner.problem = "Couldn’t open this take. Record again."
                return
            }
            let attempt = UUID()
            runner.pending = attempt
            runner.recording = data
            store.detectMelody(from: url, targetPhraseID: target) { [weak session = runner] draft, message in
                guard let runner = session, runner.pending == attempt else { return }
                runner.pending = nil
                runner.draft = draft
                runner.problem = message
                if draft == nil { runner.recording = Data() }
            }
        }
    }
}
