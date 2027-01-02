import Foundation
import SwiftUI

// Compile against the production project models without instantiating Store,
// touching the user's library, launching SwiftUI or requesting the microphone.
@main
struct NativeSmoke {
    static func checkMelodyUndo() {
        var before = SongProject()
        before.phrases = [SongPhrase(voiceClipID: UUID(), lyrics: "old", notes: [SongNote(lyric: "old", userEdited: true)])]
        before.fittedLyrics = "old"
        before.lastNoteSources = ["clip"]
        var accepted = before
        accepted.phrases = [SongPhrase(notes: [SongNote(midi: 67)])]
        accepted.fittedLyrics = nil
        accepted.lastNoteSources = nil
        accepted.hummedLines = true
        let undo = MelodyUndo(before: before, accepted: accepted)
        precondition(undo.restoration(for: accepted) == before)
        precondition(undo.restoration(for: before) == nil)
        // Whole-song restoration must never overwrite a later non-melody edit.
        let mutations: [(inout SongProject) -> Void] = [
            { $0.title += " revised" }, { $0.bpm += 1 }, { $0.offset += 0.1 },
            { $0.beatGrid = [0, 0.6, 1.3] }, { $0.backingStart += 0.2 },
            { $0.defaultClipID = UUID() }, { $0.fittedLyrics = "updated" },
            { $0.lastNoteSources = ["new"] }, { $0.hummedLines = false },
            { $0.phrases[0].voiceClipID = UUID() }, { $0.phrases[0].lyrics = "edited" },
            { $0.phrases[0].id = UUID() }, { $0.phrases[0].notes[0].id = UUID() },
            { $0.phrases[0].notes[0].beat += 0.25 }, { $0.phrases[0].notes[0].beats += 0.25 },
            { $0.phrases[0].notes[0].midi += 1 }, { $0.phrases[0].notes[0].lyric = "new" },
            { $0.phrases[0].notes[0].userEdited = true }, { $0.phrases.removeAll() }
        ]
        for mutate in mutations {
            var edited = accepted
            mutate(&edited)
            precondition(undo.restoration(for: edited) == nil)
        }
        precondition(MelodyUndo(before: accepted, accepted: accepted).restoration(for: accepted) == nil)
        var other = accepted
        other.id = UUID()
        precondition(undo.restoration(for: other) == nil)
        precondition(MelodyUndo(before: other, accepted: accepted).restoration(for: accepted) == nil)
    }

    static func checkSnap() {
        let names = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
        for (root, name) in names.enumerated() {
            for mode in ["major", "minor"] {
                let allowed = mode == "major" ? [0,2,4,5,7,9,11] : [0,2,3,5,7,8,10,11]
                for pitch in 40...81 {
                    let result = snappedPitch(pitch, key: name + " " + mode)!
                    precondition((40...81).contains(result) && abs(pitch - result) <= 1)
                    precondition(allowed.contains((result - root) % 12))
                    if allowed.contains((pitch - root) % 12) { precondition(result == pitch) }
                }
            }
        }
        precondition(snappedPitch(39, key: "C major") == nil && snappedPitch(60, key: "unknown") == nil)
        let song = SongProject(bpm: 120, beatGrid: [0, 0.4, 1.2, 1.7], offset: 0.1)
        let first = SongPhrase(notes: [SongNote(beat: 0.1, beats: 0.5, midi: 61)])
        let line = SongPhrase(voiceClipID: UUID(), notes: [
            SongNote(beat: 1.05, beats: 0.45, midi: 61, lyric: "a", userEdited: true),
            SongNote(beat: 1.60, beats: 0.40, midi: 62)])
        let phrases = [first, line]
        precondition(adjustedTake(phrases, song: song, target: nil, key: nil, snapBeats: false) == phrases)
        let moved = adjustedTake(phrases, song: song, target: line.id, key: "C major", snapBeats: true)!
        var expected = phrases
        expected[1].notes[0].beat = 1
        expected[1].notes[0].beats = 0.5
        expected[1].notes[0].midi = 60
        precondition(moved == expected)
        let blocked = [SongPhrase(notes: [SongNote(beat: 0, beats: 1.03)]), line]
        precondition(adjustedTake(blocked, song: song, target: line.id, key: nil, snapBeats: true) == blocked)
        let short = [SongPhrase(notes: [SongNote(beat: 1.45, beats: 0.15)])]
        precondition(adjustedTake(short, song: song, target: nil, key: nil, snapBeats: true) == short)

        // The 60 ms window is wall time, independent of tempo. Keep the end
        // fixed even when the nearest half-beat is later than the onset.
        for bpm in [30.0, 60, 90, 120, 180, 240] {
            let fixed = SongProject(bpm: bpm)
            for ms in [-61.0, -60, -59, 59, 60, 61] {
                let start = 2 + ms * bpm / 60000
                let note = SongNote(beat: start, beats: 4 - start, lyric: "test")
                let input = [SongPhrase(notes: [note])]
                let output = adjustedTake(input, song: fixed, target: nil, key: nil, snapBeats: true)!
                let changed = output[0].notes[0]
                precondition(changed.beat == (abs(ms) <= 60 ? 2 : start))
                precondition(abs(changed.beat + changed.beats - 4) < 1e-12)
                precondition(adjustedTake(output, song: fixed, target: nil, key: nil,
                                          snapBeats: true) == output)
            }
        }
        let trimmed = SongProject(bpm: 60, offset: -0.02)
        let opening = [SongPhrase(notes: [SongNote(beat: 0.05, beats: 1)])]
        precondition(adjustedTake(opening, song: trimmed, target: nil, key: nil, snapBeats: true) == opening)
        for invalid in [Double.nan, .infinity, -.infinity, -1] {
            let broken = [first, SongPhrase(notes: [SongNote(beat: invalid)])]
            precondition(adjustedTake(broken, song: song, target: nil, key: nil, snapBeats: true) == nil)
        }
    }

    static func checkOctaves() {
        precondition(safeOctaves([]).isEmpty)
        for pitch in [Int.min, 39, 82, Int.max] {
            precondition(safeOctaves([SongNote(midi: pitch)]).isEmpty)
        }
        for low in 40...81 {
            for high in low...81 {
                let shifts = safeOctaves([SongNote(midi: low), SongNote(midi: high)])
                precondition(shifts.first == 0)
                for shift in -4...4 {
                    let allowed = low + 12 * shift >= 40 && high + 12 * shift <= 81
                    precondition(shifts.contains(shift) == allowed)
                }
            }
        }
        let line = SongPhrase(voiceClipID: UUID(), lyrics: "test", notes: [
            SongNote(beat: 1, beats: 0.5, midi: 52, lyric: "a", userEdited: true),
            SongNote(beat: 2, beats: 0.75, midi: 69, lyric: "b")])
        let song = [SongPhrase(notes: [SongNote(midi: 40)]), line, SongPhrase(notes: [SongNote(midi: 81)])]
        precondition(shiftedMelody(song, target: nil, octaves: 0) == song)
        precondition(shiftedMelody(song, target: nil, octaves: 1) == nil)
        precondition(shiftedMelody(song, target: UUID(), octaves: 1) == nil)
        precondition(shiftedMelody(song, target: line.id, octaves: Int.max) == nil)
        var expected = song
        expected[1].notes[0].midi = 64
        expected[1].notes[1].midi = 81
        precondition(shiftedMelody(song, target: line.id, octaves: 1) == expected)
        precondition(shiftedMelody([line], target: nil, octaves: -1)?.first?.notes.map(\.midi) == [40, 57])
    }

    static func checkBreathLines() throws {
        var song = SongProject(bpm: 60, beatGrid: [0, 0.4, 0.75, 1.35, 2.0])
        let first = SongNote(beat: 0, beats: 1)
        let second = SongNote(beat: 2, beats: 1, midi: 63, userEdited: true)
        precondition(breathGroups([first, second], song: song) == [[first], [second]])
        precondition(breathGroups([first, SongNote(beat: 1.9)], song: song).count == 1)
        precondition(breathGroups([first, SongNote(beat: 0.9)], song: song).isEmpty)
        // A two-minute take exercises accumulated floating point error and
        // repeated threshold crossings independently of the song tempo.
        for tempo in [30.0, 60, 90, 120, 180, 240, 300] {
            let fixed = SongProject(bpm: tempo)
            var notes: [SongNote] = []
            var expected: [[SongNote]] = []
            var elapsedMS = 0
            for i in 0..<240 {
                let gapMS = [0, 349, 350, 351][i % 4]
                elapsedMS += gapMS
                let note = SongNote(beat: Double(elapsedMS) * tempo / 60000,
                                    beats: tempo / 240, userEdited: i % 2 == 0)
                notes.append(note)
                if i == 0 || gapMS >= 350 { expected.append([]) }
                expected[expected.count - 1].append(note)
                elapsedMS += 250
            }
            precondition(breathGroups(notes, song: fixed) == expected)
            notes[239].beats = .nan
            precondition(breathGroups(notes, song: fixed).isEmpty)
        }
        let tail = SongPhrase(voiceClipID: UUID(), lyrics: "stay", notes: [second])
        song.phrases = [SongPhrase(notes: [first]), tail]
        song.hummedLines = true
        let split = fittedHum(song, lines: ["sun rise"], syllables: [["sun", "rise"]], target: 0)!
        precondition(split[1] == tail && split[0].notes.count == 2)
        precondition(split[0].notes[1].beat == 0.5 && split[0].notes[1].beats == 0.5)
        precondition(fittedHum(song, lines: ["sun"], syllables: [["sun"]], target: nil) == nil)
        precondition(fittedHum(song, lines: ["sun"], syllables: [], target: 0) == nil)
        precondition(fittedHum(song, lines: ["short"], syllables: [Array(repeating: "a", count: 5)], target: 0) == nil)
        var short = song
        short.phrases[0].notes[0].beats = 0.75
        let thirds = fittedHum(short, lines: ["a b c"], syllables: [["a", "b", "c"]], target: 0)!
        precondition(thirds[0].notes.allSatisfy { abs($0.beats - 0.25) < 1e-8 })
        precondition(Set(thirds[0].notes.map(\.id)).count == 3 && thirds[1] == tail)
        let baseline = fittedHum(song, lines: ["sun", "stay"], syllables: [["sun"], ["stay"]], target: nil)!
        song.phrases[0].notes.append(SongNote(beat: 1, beats: 0.5))
        let extra = fittedHum(song, lines: ["sun", "stay"], syllables: [["sun"], ["stay"]], target: nil)!
        precondition(extra[0].notes.map(\.lyric) == ["sun", "sun"] && extra[1] == baseline[1])
        let decoded = try JSONDecoder().decode(SongProject.self, from: JSONEncoder().encode(song))
        precondition(decoded == song)
    }

    static func checkLineRedo() throws {
        let middle = SongPhrase(voiceClipID: UUID(), lyrics: "middle", notes: [SongNote(beat: 1)])
        let song = [SongPhrase(notes: [SongNote(beat: 0, userEdited: true)]), middle,
                    SongPhrase(notes: [SongNote(beat: 3, userEdited: true)])]
        let replacement = [SongNote(beat: 1), SongNote(beat: 2)]
        let result = try replacingHummedLine(in: song, snapshot: song, target: middle.id, with: replacement)
        var expected = song
        expected[1].notes = replacement
        precondition(result == expected)
        func rejects(_ reason: HumLineError, _ notes: [SongNote], current: [SongPhrase]? = nil,
                     original: [SongPhrase]? = nil, target: UUID? = nil) throws {
            do {
                _ = try replacingHummedLine(in: current ?? song, snapshot: original ?? song,
                                            target: target ?? middle.id, with: notes)
                fatalError("Expected \(reason)")
            } catch let error as HumLineError { precondition(error == reason) }
        }
        try rejects(.staleSnapshot, replacement, current: result)
        try rejects(.missingTarget, replacement, target: UUID())
        try rejects(.ambiguousTarget, replacement, current: song + [middle], original: song + [middle])
        try rejects(.emptyNotes, [])
        try rejects(.invalidNotes, [SongNote(beat: .nan)])
        try rejects(.invalidNotes, [SongNote(beat: 1, beats: 0)])
        try rejects(.invalidNotes, [SongNote(beat: 1, midi: 82)])
        try rejects(.invalidNotes, [song[0].notes[0]])
        try rejects(.crossesNeighbor, [SongNote(beat: 0.9)])
        try rejects(.crossesNeighbor, [SongNote(beat: 2.1)])
        try rejects(.overlappingNotes, [SongNote(beat: 1), SongNote(beat: 1.5)])

        var sung = song
        sung[1].notes[0].lyric = "keep"
        let redo = try replacingHummedLine(in: sung, snapshot: sung, target: middle.id,
                                           with: [SongNote(beat: 1.5, midi: 66)])
        precondition(redo[1].notes[0].lyric == "keep" && redo[1].notes[0].midi == 66)
        try rejects(.lyricCount, replacement, current: sung, original: sung)
    }

    // Exercise the sequence of model operations behind a phrase redo and undo.
    static func checkHumRoundTrip() throws {
        for grid: [Double]? in [nil, [0, 0.4, 1.0, 1.45, 1.95, 2.6, 3.1]] {
            var song = SongProject(bpm: 120, beatGrid: grid, offset: 0.2)
            let detected = [0.0, 2.0, 4.0].map { SongNote(beat: $0, beats: 1, midi: 60) }
            song.phrases = breathGroups(detected, song: song).map { SongPhrase(voiceClipID: UUID(), notes: $0) }
            precondition(song.phrases.count == 3)
            song.hummedLines = true
            song.phrases = fittedHum(song, lines: ["one", "middle", "end"],
                                     syllables: [["one"], ["mid", "dle"], ["end"]], target: nil)!
            song.phrases[2].notes[0].userEdited = true
            song.lastNoteSources = ["clip", "clip", "clip", "clip"]
            let fingerprint = songRenderFingerprint(song)
            let target = song.phrases[1].id
            let notes = [SongNote(beat: 2.04, beats: 0.46, midi: 61),
                         SongNote(beat: 2.5, beats: 0.5, midi: 64)]
            let redo = try replacingHummedLine(in: song.phrases, snapshot: song.phrases,
                                               target: target, with: notes)
            let shifted = shiftedMelody(redo, target: target, octaves: 1)!
            var accepted = song
            accepted.phrases = adjustedTake(shifted, song: song, target: target, key: "C major", snapBeats: true)!
            accepted.lastNoteSources = nil
            precondition(accepted.scoreWarning == nil)
            precondition(accepted.phrases[0] == song.phrases[0] && accepted.phrases[2] == song.phrases[2])
            let line = accepted.phrases[1]
            precondition(line.voiceClipID == song.phrases[1].voiceClipID && line.id == target)
            precondition(line.notes.map(\.lyric) == ["mid", "dle"])
            precondition(line.notes.map(\.midi) == [72, 76] && line.notes[0].beat == 2)
            let undo = MelodyUndo(before: song, accepted: accepted)
            let restored = undo.restoration(for: accepted)!
            let saved = try JSONEncoder().encode(restored)
            let reopened = try JSONDecoder().decode(SongProject.self, from: saved)
            precondition(reopened == song && songRenderFingerprint(reopened) == fingerprint)
        }
    }

    static func checkHumGuide() {
        precondition(HumGuide(song: SongProject(), target: nil).step(at: 0) == .free)
        let left = SongPhrase(notes: [SongNote(beat: 0, beats: 1)])
        let middle = SongPhrase(notes: [SongNote(beat: 2, beats: 1, lyric: "la"),
                                        SongNote(beat: 4, beats: 1)])
        let right = SongPhrase(notes: [SongNote(beat: 6, beats: 1)])
        var song = SongProject(bpm: 120, offset: 1.3, backingStart: 12, backingEnd: 42,
                               phrases: [left, middle, right])
        let guide = HumGuide(song: song, target: middle.id)
        precondition(guide.cues.count == 2 && guide.cues[0].phrase == 2)
        precondition(guide.cues[0].syllable == "la" && guide.cues[1].syllable == "Hum")
        precondition(abs(guide.cues[0].start - 2.3) < 1e-8)
        precondition(guide.step(at: -2.2) == .wait(0) && guide.step(at: 2.29) == .wait(0))
        precondition(guide.step(at: 2.3) == .hum(0) && guide.step(at: 2.8) == .wait(1))
        precondition(guide.step(at: 3.3) == .hum(1) && guide.step(at: 3.8) == .finished)
        precondition(guide.retry(notes: left.notes, song: song).contains("Wait"))
        precondition(guide.retry(notes: right.notes, song: song).contains("earlier"))
        precondition(HumGuide(song: song, target: nil).cues.count == 4)
        song.bpm = 90
        song.offset = 0.25
        song.beatGrid = [0, 0.5, 1.1, 1.8, 2.4]
        precondition(HumGuide.countInBPM(song) == 120)
        let tracked = HumGuide(song: song, target: middle.id)
        precondition(tracked.step(at: 1.70) == .hum(0))
        precondition(abs(tracked.cues[1].end - 3.25) < 1e-8)
        song.phrases = []
        precondition(HumGuide(song: song, target: nil).step(at: 0) == .free)
    }

    static func checkHumDraft() throws {
        let heldSong = SongProject(bpm: 120, backingDuration: 10)
        let held = SongNote(beat: 19.4, beats: 1.2, midi: 60)
        let clipped = clampHummedNotesToBacking([held], song: heldSong)
        precondition(clipped.count == 1 && abs(heldSong.seconds(at: clipped[0].beat + clipped[0].beats) - 10) < 1e-8)
        precondition(HumDraft(song: heldSong, target: nil, request: UUID(), tuning: nil, notes: clipped).issue == nil)
        precondition(hummedNotesProblem([SongNote(beat: 20.1, beats: 0.2, midi: 60)], song: heldSong) != nil)
        let shortHeld = SongNote(beat: 19.9, beats: 0.2, midi: 60)
        let shortClip = clampHummedNotesToBacking([shortHeld], song: heldSong)
        precondition(hummedNotesProblem(shortClip, song: heldSong)?.contains("earlier final note") == true)

        let tracked = [0.0, 0.46, 1.12, 1.58, 2.31, 2.87, 3.49, 3.98,
                       4.68, 5.26, 5.93, 6.51, 7.18, 7.73, 8.37, 8.91, 9.51, 10.2]
        for grid in [nil, tracked] as [[Double]?] {
            for offset in [-0.05, 0.0, 0.1] {
                for trim in [(0.0, 10.0), (2.0, 12.0)] {
                    let song = SongProject(bpm: 120, beatGrid: grid, offset: offset,
                                           backingStart: trim.0, backingEnd: trim.1)
                    let limit = trim.1 - trim.0
                    let playableEnd = limit - offset
                    let start = song.beat(at: playableEnd - 0.25)
                    let overrun = song.beat(at: playableEnd + 0.25) - start
                    let note = SongNote(beat: start, beats: overrun, midi: 60)
                    let bounded = clampHummedNotesToBacking([note], song: song)
                    let end = song.offset + song.seconds(at: bounded[0].beat + bounded[0].beats)
                    precondition(abs(end - limit) < 1e-7)
                    precondition(hummedNotesProblem(bounded, song: song) == nil)
                }
            }
        }

        let earlyPhrase = SongPhrase(notes: [SongNote(beat: 0, beats: 0.25, midi: 60, lyric: "la")])
        let earlySong = SongProject(bpm: 120, offset: -0.05, phrases: [earlyPhrase])
        let early = earlyPhrase.notes[0]
        precondition(!noteStartsAtOrAfterBacking(early, song: earlySong))
        precondition(HumDraft(song: earlySong, target: earlyPhrase.id, request: UUID(), tuning: nil,
                              notes: [early]).issue?.contains("starts before the backing") == true)

        let zeroCue = SongNote(beat: 2, beats: 0, midi: 60, lyric: "la")
        let zeroPhrase = SongPhrase(notes: [zeroCue])
        var zeroDraft = HumDraft(song: SongProject(phrases: [zeroPhrase]), target: zeroPhrase.id,
                                 request: UUID(), tuning: nil, notes: [])
        precondition(zeroDraft.availableCues.isEmpty)
        zeroDraft.insertCue(zeroCue.id)
        precondition(zeroDraft.notes.isEmpty)

        let unusableCues = [
            SongNote(beat: -1, beats: 1, midi: 60),
            SongNote(beat: 0, beats: 0.25, midi: 60),
            SongNote(beat: 1, beats: 1e-10, midi: 60),
            SongNote(beat: 20, beats: 0.25, midi: 60),
            SongNote(beat: 1, beats: 0.25, midi: 60)
        ]
        let cuePhrase = SongPhrase(notes: unusableCues)
        let cueSong = SongProject(bpm: 120, offset: -0.05, backingDuration: 10, phrases: [cuePhrase])
        let cueDraft = HumDraft(song: cueSong, target: cuePhrase.id, request: UUID(), tuning: nil, notes: [])
        precondition(cueDraft.availableCues == [unusableCues[4]])

        let guide = (0..<9).map { SongNote(beat: Double($0), beats: 1, midi: 60, lyric: "la") }
        let phrase = SongPhrase(notes: guide)
        let song = SongProject(bpm: 120, phrases: [phrase])
        var take = HumDraft(song: song, target: phrase.id, request: UUID(), tuning: nil, notes: guide)
        for i in (0..<5).reversed() { take.split(i) }
        precondition(take.notes.count == 14 && take.issue?.contains("Remove 5") == true)
        for i in (0..<5).reversed() { take.notes.remove(at: i * 2 + 1) }
        precondition(take.issue == nil && take.notes.count == 9)
        let pcm = take.previewSamples()
        precondition(pcm.count == 72000 && pcm[4000..<8000].allSatisfy { $0 == 0 })
        precondition(pcm.contains { abs($0) > 0.1 })
        take.notes.remove(at: 6)
        precondition(take.issue?.contains("Add 1") == true && take.availableCues == [guide[6]])
        take.insertCue(guide[6].id)
        take.insertCue(guide[6].id)
        precondition(take.issue == nil && take.notes.count == 9 && take.notes[6].beat == 6)
        let replaced = try replacingHummedLine(in: song.phrases, snapshot: song.phrases,
                                               target: phrase.id, with: take.notes)
        precondition(replaced[0].notes.map(\.lyric) == guide.map(\.lyric) && song.phrases == [phrase])
        take.notes[0].beats = 0.2
        precondition(take.splitBeat(0) == nil)
        take.notes = []
        precondition(take.issue != nil && take.previewSamples().isEmpty)
    }

    static func main() throws {
        try checkHumDraft()
        checkHumGuide()
        try checkHumRoundTrip()
        checkMelodyUndo()
        checkSnap()
        checkOctaves()
        try checkBreathLines()
        try checkLineRedo()
        let drifting = SongProject(bpm: 120, beatGrid: [0, 0.45, 1.05])
        precondition(abs(drifting.seconds(at: 1.5) - 0.75) < 1e-9)
        precondition(abs(drifting.beat(at: 0.75) - 1.5) < 1e-9)
        let savedGrid = try JSONDecoder().decode(SongProject.self, from: JSONEncoder().encode(drifting))
        precondition(savedGrid.beatGrid == drifting.beatGrid)
        let first = Chapter(text: "First chapter.\n\nHello.")
        let second = Chapter(text: "Title\n\nBy someone\n\n\nSecond chapter.\n\nOne more line.")
        let ru = Chapter(text: "Вторая глава.\n\nПривет.")
        precondition(first.name == "First chapter")
        precondition(second.name == "Second chapter")
        precondition(Chapter().name == "Untitled chapter")
        var book = Project(title: "Reading", editions: ["en": [first, second], "ru": [ru]],
                           chapterID: second.id)
        precondition(book.index == 1 && book.chapter == second)
        precondition(!book.ends(first) && book.ends(second))
        book.language = "ru"
        precondition(book.chapter == ru && book.chapters.count == 1)
        book.ending = false
        precondition(!book.ends(ru))
        book.takes[ru.text] = 2
        book.takeCount[ru.text] = 3
        let line = Passage(id: 1, text: "Hello.", occurrence: 1)
        let voice = UUID()
        book.chapters[0].assign(voice, to: line)
        let saved = try JSONEncoder().encode(book)
        let loaded = try JSONDecoder().decode(Project.self, from: saved)
        precondition(loaded == book && loaded.editions["en"]?.count == 2)
        precondition(loaded.chapter.assignment(for: line)?.voiceID == voice)
        precondition(loaded.chapter.assignment(for: Passage(id: 0, text: line.text, occurrence: 0)) == nil)
        // Styles change only the delivery, and hand-set values can be restored after saving.
        precondition(book.style == .neutral && Set(NarrationStyle.allCases.map(\.settings)).count == NarrationStyle.allCases.count)
        var styled = book
        styled.use(.calm)
        precondition(styled.style == .calm && styled.customDelivery == nil && styled.speed == 0.9)
        styled.deliverySettings = book.deliverySettings
        precondition(styled == book)
        styled.speed = 1.2
        styled.delivery.topK = 20
        let custom = styled.deliverySettings
        precondition(styled.style == nil)
        styled.use(.clear)
        styled.use(.energetic)
        styled = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(styled))
        precondition(styled.style == .energetic && styled.delivery.topK == 50 && styled.customDelivery == custom)
        precondition(styled.takes == book.takes && styled.takeCount == book.takeCount && styled.editions == book.editions)
        styled.restoreCustomDelivery()
        precondition(styled.style == nil && styled.deliverySettings == custom)
        let legacy = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(first))
        precondition(legacy.assignments == nil)
        var edited = loaded.chapter
        edited.edit("New text")
        edited.edit("New text again")
        precondition(edited.previousText == loaded.chapter.text)
        edited.applyAssignments([["ruleIndex": 0, "text": "New text again", "occurrence": 0]])
        precondition(edited.previousText == nil && edited.assignments?.first?.voiceID == voice)
        precondition(edited.assignments?.first?.text == edited.text)
        // A guessed voice stays flagged through saving and edits until someone settles it.
        precondition(edited.review == nil && legacy.review == nil)
        let guess = Passage(id: 0, text: "Yes.", occurrence: 1)
        var unsure = Chapter(text: "Yes.\n\nYes.")
        unsure.applyAssignments([], review: [["text": "Yes.", "occurrence": 1], ["text": "Yes.", "occurrence": 0]])
        unsure = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(unsure))
        precondition(unsure.needsReview(guess) && unsure.review?.count == 2)
        unsure.edit("Intro.\n\nYes.\n\nYes.")
        precondition(unsure.previousText == "Yes.\n\nYes.")
        unsure.confirmVoice(of: guess)
        precondition(!unsure.needsReview(guess) && unsure.review?.count == 1)
        unsure.assign(voice, to: Passage(id: 0, text: "Yes.", occurrence: 0))
        precondition(unsure.review == nil && unsure.assignments?.count == 1)
        // Kept spans come from reported edits, so identical final texts stay distinct.
        func change(_ location: Int, _ removed: Int, _ inserted: Int, _ result: String,
                    restoring: Bool = false) -> TextChange {
            TextChange(location: location, removed: removed, inserted: inserted, result: result, restoring: restoring)
        }
        let spanChapter = Chapter(text: "Yes.\n\nEnd.",
                             assignments: [VoiceAssignment(text: "Yes.", occurrence: 0, voiceID: voice)],
                             review: [PassageKey(text: "Yes.", occurrence: 0)])
        let doubled = "Yes.\n\nYes.\n\nEnd."
        var above = spanChapter, below = spanChapter
        above.edit(doubled, changes: [change(0, 0, 6, doubled)])
        below.edit(doubled, changes: [change(4, 0, 6, doubled)])
        precondition(above.text == below.text && above.previousText == spanChapter.text)
        precondition(above.provenKept == [[0, 6, 10]] && below.provenKept == [[0, 0, 4], [4, 10, 6]])
        precondition(above.review == spanChapter.review && above.assignments == spanChapter.assignments)
        // Later edits accumulate against the same starting text, and survive saving.
        above = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(above))
        above.edit(doubled + "!", changes: [change(16, 0, 1, doubled + "!")])
        above.edit(doubled + "!", changes: [])
        precondition(above.provenKept == [[0, 6, 10]])
        above.edit("Yes.\n\nEnd.!", changes: [change(0, 6, 0, "Yes.\n\nEnd.!")])
        precondition(above.provenKept == [[0, 0, 10]])
        // Retyped or restored text isn't proven to be the old text.
        var removed = spanChapter
        removed.edit("End.", changes: [change(0, 6, 0, "End.")])
        precondition(removed.provenKept == [[6, 0, 4]])
        var retyped = removed
        retyped.edit(spanChapter.text, changes: [change(0, 0, 6, spanChapter.text)])
        precondition(retyped.provenKept == [[6, 6, 4]])
        removed.edit(spanChapter.text, changes: [change(0, 0, 6, spanChapter.text, restoring: true)])
        precondition(removed.provenKept == [[6, 6, 4]])
        // A missing or inconsistent report gives up, and later reports don't revive it.
        for reports in [[], [change(0, 0, 5, doubled)], [change(-1, 0, 6, doubled)],
                        [change(0, 0, 6, doubled + "?")]] {
            var lost = spanChapter
            lost.edit(doubled, changes: reports)
            precondition(lost.previousText == spanChapter.text && lost.kept == nil)
            lost.edit(doubled + "!", changes: [change(16, 0, 1, doubled + "!")])
            precondition(lost.kept == nil && lost.review == spanChapter.review)
        }
        // Several reports before one update must chain from the saved text.
        var composed = spanChapter
        composed.edit("abYes.\n\nEnd.", changes: [change(0, 0, 1, "aYes.\n\nEnd."),
                                                  change(1, 0, 1, "abYes.\n\nEnd.")])
        precondition(composed.provenKept == [[0, 2, 10]])
        composed.applyAssignments([])
        precondition(composed.previousText == nil && composed.kept == nil)
        // Offsets count code points, and a split surrogate pair is never kept.
        var emoji = Chapter(text: "😀a", review: spanChapter.review)
        emoji.edit("😀ba", changes: [change(2, 0, 1, "😀ba")])
        precondition(emoji.provenKept == [[0, 0, 1], [1, 2, 1]])
        var split = Chapter(text: "😀", review: spanChapter.review)
        split.edit("😁", changes: [change(1, 1, 1, "😁")])
        precondition(split.provenKept == [])
        // An edit saved before spans existed stays unknown.
        var earlierEdit = Chapter(text: "New.", previousText: "Old.", review: spanChapter.review)
        earlierEdit = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(earlierEdit))
        earlierEdit.edit("New!", changes: [change(3, 1, 1, "New!")])
        precondition(earlierEdit.previousText == "Old." && earlierEdit.kept == nil)
        // Singing models and trimAudio helper
        precondition(midiName(60) == "C4" && midiName(40) == "E2" && midiName(81) == "A5")
        // A text field binding can be read after its region is removed.
        var regions = [ClipRegion(start: 0, end: 1, lyric: "ah"),
                       ClipRegion(start: 1, end: 2, lyric: "oh")]
        let collection = Binding<[ClipRegion]>(get: { regions }, set: { regions = $0 })
        let firstRegion = regions[0].id, secondRegion = regions[1].id
        let firstText = clipRegionLyricBinding(collection, id: firstRegion)
        let secondText = clipRegionLyricBinding(collection, id: secondRegion)
        regions.removeFirst()
        precondition(firstText.wrappedValue.isEmpty && secondText.wrappedValue == "oh")
        firstText.wrappedValue = "late update"
        secondText.wrappedValue = "new"
        precondition(regions.count == 1 && regions[0].lyric == "new")
        regions.removeAll()
        precondition(secondText.wrappedValue.isEmpty)
        secondText.wrappedValue = "late update"
        precondition(regions.isEmpty)
        let clip = SingingClip(name: "Lead", lyric: "ah", file: "clip.wav")
        let group = UUID()
        let groupedA = SingingClip(name: "A", lyric: "ah", file: "a.wav", groupID: group)
        let groupedB = SingingClip(name: "B", lyric: "oh", file: "b.wav", groupID: group)
        precondition(relatedSingingClips(groupedA, in: [clip, groupedA, groupedB]).map(\.id) == [groupedA.id, groupedB.id])
        precondition(relatedSingingClips(clip, in: [clip, groupedA]).map(\.id) == [clip.id])
        let groupedData = try JSONEncoder().encode(groupedA)
        let groupedReloaded = try JSONDecoder().decode(SingingClip.self, from: groupedData)
        precondition(groupedReloaded == groupedA)
        let singerID = UUID(), otherID = UUID()
        let syllableClip = SingingClip(name: "A", lyric: "ah", file: "a.wav", singerID: singerID)
        let checkSong = SongProject(defaultClipID: singerID, phrases: [SongPhrase(notes: [SongNote(lyric: "ah"), SongNote(lyric: "s")]), SongPhrase(voiceClipID: otherID, notes: [SongNote(lyric: "ah")])])
        precondition(alignTake([1, 2, 3], rate: 10, lead: 0.1) == [2, 3])
        precondition(alignTake([1, 2], rate: 10, lead: -0.2) == [0, 0, 1, 2])
        precondition(missingSongClips(song: checkSong, singerID: singerID, clips: [syllableClip]) == ["s"])
        precondition(missingSongClips(song: checkSong, singerID: otherID, clips: [syllableClip]) == ["ah"])
        precondition(riskySyllables(song: checkSong, clips: [syllableClip]) == ["s"])
        let consonantClip = SingingClip(name: "S", lyric: " S ", file: "s.wav", singerID: singerID)
        precondition(riskySyllables(song: checkSong, clips: [syllableClip, consonantClip]).isEmpty)
        var otherSinger = checkSong
        otherSinger.phrases[0].voiceClipID = otherID
        precondition(riskySyllables(song: otherSinger, clips: [syllableClip, consonantClip]) == ["s"])
        let song = SongProject(
            title: "Demo", bpm: 110, offset: 0.2,
            backingStart: 0.5, backingEnd: 4.5, backingGain: 0.65, vocalGain: 1.1,
            defaultClipID: clip.id,
            phrases: [SongPhrase(voiceClipID: clip.id, notes: [SongNote(beat: 0, beats: 1, midi: 60, lyric: "ah")])]
        )
        precondition(song.scoreWarning == nil)
        var overlap = song
        overlap.phrases.append(song.phrases[0])
        precondition(overlap.scoreWarning?.contains("Fit timing") == true)
        let songData = try JSONEncoder().encode(song)
        let loadedSong = try JSONDecoder().decode(SongProject.self, from: songData)
        precondition(loadedSong == song && loadedSong.displayTitle == "Demo" && loadedSong.lastNoteSources == nil)
        var sourcedSong = song
        sourcedSong.lastNoteSources = ["recording", "clip", "tts-phrase", "tts-word"]
        let reloadedSourced = try JSONDecoder().decode(SongProject.self, from: try JSONEncoder().encode(sourcedSong))
        precondition(reloadedSourced.lastNoteSources == sourcedSong.lastNoteSources)
        precondition(sourceLabel("recording") == "Recording" && sourceLabel("tts-word") == "TTS word")
        precondition(sourceSummary(sourcedSong.lastNoteSources!) == "Sources: 1 Recording · 1 Clip · 1 TTS phrase · 1 TTS word")
        // Piano roll resize snapping and zoom helpers
        precondition(snappedNoteBeats(1.0, deltaPixels: 16, beatWidth: 64) == 1.25)
        precondition(snappedNoteBeats(0.5, deltaPixels: -100, beatWidth: 64) == 0.25)
        precondition(snappedNoteBeats(1.0, deltaPixels: 32, beatWidth: 128) == 1.25)
        precondition(rollZoomWidth(current: 64, step: 1) == 96)
        precondition(rollZoomWidth(current: 64, step: -1) == 48)
        precondition(rollZoomWidth(current: 32, step: -1) == 32)
        precondition(rollZoomWidth(current: 160, step: 1) == 160)
        // Verify trimAudio on a temporary 2-second synthetic WAV
        let tmp = FileManager.default.temporaryDirectory.appending(path: "smoke-trim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let src = tmp.appending(path: "src.wav"), dst = tmp.appending(path: "dst.wav")
        var header = Data()
        let rate: UInt32 = 24000, samples: UInt32 = 48000
        let dataBytes = samples * 2
        header.append(contentsOf: "RIFF".utf8)
        var riffSize = (36 + dataBytes).littleEndian; header.append(Data(bytes: &riffSize, count: 4))
        header.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize: UInt32 = 16; fmtSize = fmtSize.littleEndian; header.append(Data(bytes: &fmtSize, count: 4))
        var pcm: UInt16 = 1; pcm = pcm.littleEndian; header.append(Data(bytes: &pcm, count: 2))
        var ch: UInt16 = 1; ch = ch.littleEndian; header.append(Data(bytes: &ch, count: 2))
        var sr = rate.littleEndian; header.append(Data(bytes: &sr, count: 4))
        var br = (rate * 2).littleEndian; header.append(Data(bytes: &br, count: 4))
        var ba: UInt16 = 2; ba = ba.littleEndian; header.append(Data(bytes: &ba, count: 2))
        var bits: UInt16 = 16; bits = bits.littleEndian; header.append(Data(bytes: &bits, count: 2))
        header.append(contentsOf: "data".utf8)
        var dSize = dataBytes.littleEndian; header.append(Data(bytes: &dSize, count: 4))
        header.append(Data(count: Int(dataBytes)))
        try header.write(to: src)
        try trimAudio(from: src, start: 0.25, end: 1.25, to: dst)
        let trimmedWave = waveform(dst)
        precondition(trimmedWave != nil && abs((trimmedWave?.seconds ?? 0) - 1.0) < 0.05)
        // Corrupt JSON recovery with backup and without backup
        let recDir = tmp.appending(path: "recovery")
        let quarantine = tmp.appending(path: "Corrupt")
        try FileManager.default.createDirectory(at: recDir, withIntermediateDirectories: true)
        let songURL = recDir.appending(path: "demo.json")
        let validBytes = try JSONEncoder().encode(song)
        try writeJSONWithBackup(validBytes, to: songURL)
        try writeJSONWithBackup(validBytes, to: songURL) // creates .backup
        precondition(FileManager.default.fileExists(atPath: jsonBackupURL(for: songURL).path))
        try Data("{not valid json".utf8).write(to: songURL, options: .atomic)
        let recovered = loadJSONWithRecovery(SongProject.self, from: songURL, quarantineDir: quarantine)
        precondition(recovered.value == song && recovered.notice?.contains("backup") == true)
        let corruptFiles = (try? FileManager.default.contentsOfDirectory(atPath: quarantine.path)) ?? []
        precondition(corruptFiles.count == 1)
        // Without backup
        let orphanURL = recDir.appending(path: "orphan.json")
        try Data("{broken".utf8).write(to: orphanURL, options: .atomic)
        let orphan = loadJSONWithRecovery(SongProject.self, from: orphanURL, quarantineDir: quarantine)
        precondition(orphan.value == nil && orphan.notice?.contains("Corrupt/") == true)
        // Optional external Seed-VC config defaults, validation and Codable round-trip
        let defaultVC = SeedVCConfig()
        precondition(defaultVC.steps == 35 && defaultVC.semiToneShift == 0 && defaultVC.offlineOnly && !defaultVC.isConfigured)
        let fakeVCDir = tmp.appending(path: "fake-seedvc")
        try FileManager.default.createDirectory(at: fakeVCDir, withIntermediateDirectories: true)
        try Data("# mock".utf8).write(to: fakeVCDir.appending(path: "inference.py"))
        let fakePy = tmp.appending(path: "python-mock")
        try Data("#!/bin/sh\n".utf8).write(to: fakePy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePy.path)
        let configuredVC = SeedVCConfig(directory: fakeVCDir.path, pythonPath: fakePy.path, steps: 25, semiToneShift: -2, offlineOnly: true)
        precondition(configuredVC.isConfigured)
        let reloadedVC = try JSONDecoder().decode(SeedVCConfig.self, from: try JSONEncoder().encode(configuredVC))
        precondition(reloadedVC == configuredVC)
        var guidedSong = song
        guidedSong.useSungVowels = true
        guidedSong.seedVCGuidePath = dst.path
        let reloadedGuided = try JSONDecoder().decode(SongProject.self, from: try JSONEncoder().encode(guidedSong))
        precondition(reloadedGuided.seedVCGuidePath == dst.path && reloadedGuided.useSungVowels == true)
        let profile = guidedSyllableItems(kind: .profile, song: song, existingClips: [])
        precondition(profile.map(\.lyric) == ["ah", "eh", "ee", "oh", "oo"])
        // Guided syllable packs, roll zoom clamping, and render fingerprint
        let solfege = guidedSyllableItems(kind: .solfege, song: song, existingClips: [])
        precondition(solfege.count == 7 && solfege.map(\.lyric) == ["do", "re", "mi", "fa", "so", "la", "ti"])
        precondition(solfege.compactMap(\.midi) == [60, 62, 64, 65, 67, 69, 71])
        let vowels = guidedSyllableItems(kind: .vowels, song: song, existingClips: [])
        precondition(vowels.count == 8)
        var missingSong = song
        missingSong.phrases = [SongPhrase(notes: [
            SongNote(beat: 0, beats: 1, midi: 60, lyric: "AH"),
            SongNote(beat: 1, beats: 1, midi: 62, lyric: "new"),
            SongNote(beat: 2, beats: 1, midi: 64, lyric: "New"),
            SongNote(beat: 3, beats: 1, midi: 65, lyric: "day"),
        ])]
        let missing = guidedSyllableItems(kind: .songMissing, song: missingSong, existingClips: [clip])
        precondition(missing.map(\.lyric) == ["new", "day"])
        precondition(clampedRollBeatWidth(10) == 32 && clampedRollBeatWidth(250) == 160 && clampedRollBeatWidth(88) == 88)
        var modifiedSong = song
        modifiedSong.bpm = song.bpm + 5
        precondition(songRenderFingerprint(song) != songRenderFingerprint(modifiedSong))
        // Singer clip grouping, assignment, phrase reordering and note moving
        let singerA = UUID(), singerB = UUID()
        let c1 = SingingClip(name: "A · do", lyric: "do", file: "1.wav", singerID: singerA)
        let c2 = SingingClip(name: "A · re", lyric: "re", file: "2.wav", singerID: singerA)
        let c3 = SingingClip(name: "U · ah", lyric: "ah", file: "3.wav", singerID: nil)
        let reloadedC1 = try JSONDecoder().decode(SingingClip.self, from: try JSONEncoder().encode(c1))
        precondition(reloadedC1.singerID == singerA)
        let reassigned = assignAndMoveClip([c1, c2, c3], clipID: c3.id, toSingerID: singerB, beforeClipID: c2.id)
        precondition(reassigned.map(\.id) == [c1.id, c3.id, c2.id])
        precondition(clips(forSinger: singerB, in: reassigned).map(\.id) == [c3.id])
        // A reordered clip list survives reload; libraries without an order file stay chronological.
        var oldest = c1, middle = c2, newest = c3
        oldest.created = Date(timeIntervalSince1970: 1)
        middle.created = Date(timeIntervalSince1970: 2)
        newest.created = Date(timeIntervalSince1970: 3)
        let onDisk = [newest, oldest, middle]
        precondition(orderedSingingClips(onDisk, savedIDs: []).map(\.id) == [c1.id, c2.id, c3.id])
        let moved = assignAndMoveClip([oldest, middle, newest], clipID: c3.id, toSingerID: singerA, beforeClipID: c1.id)
        let orderURL = tmp.appending(path: "ClipOrder.json")
        try writeJSONWithBackup(JSONEncoder().encode(moved.map(\.id)), to: orderURL)
        let savedOrder = loadJSONWithRecovery([UUID].self, from: orderURL, quarantineDir: quarantine).value ?? []
        let reopened = orderedSingingClips([middle, moved[0], oldest], savedIDs: savedOrder)
        precondition(reopened.map(\.id) == [c3.id, c1.id, c2.id])
        precondition(reopened[0].singerID == singerA && reopened.map(\.created) == [newest.created, oldest.created, middle.created])
        // Stale and repeated IDs are ignored; unlisted clips follow chronologically.
        let partial = orderedSingingClips(onDisk, savedIDs: [UUID(), c2.id, c2.id])
        precondition(partial.map(\.id) == [c2.id, c1.id, c3.id])
        let pA = SongPhrase(notes: [
            SongNote(beat: 0, beats: 1, midi: 60, lyric: "one"),
            SongNote(beat: 1, beats: 0.5, midi: 62, lyric: "two"),
        ])
        let pB = SongPhrase(notes: [
            SongNote(beat: 2, beats: 1, midi: 64, lyric: "three"),
        ])
        let reordered = reorderPhrases([pA, pB], from: 1, to: 0)
        precondition(reordered[0].id == pB.id && reordered[1].id == pA.id)
        precondition(reordered[0].notes[0].beat == 0)
        precondition(reordered[1].notes[0].beat == 1.5 && reordered[1].notes[1].beat == 2.5)
        // Cross-phrase note move + refusing to empty a 1-note phrase
        let refused = moveSongNote([pA, pB], fromPhrase: 1, fromNote: 0, toPhrase: 0, toNote: 0)
        precondition(refused[1].notes.count == 1)
        let samePhrase = moveSongNote([pA, pB], fromPhrase: 0, fromNote: 1, toPhrase: 0, toNote: 0)
        precondition(samePhrase[0].notes.map(\.lyric) == ["two", "one"])
        precondition(samePhrase[0].notes.map(\.beat) == [0, 0.5])
        let movedNote = moveSongNote([pA, pB], fromPhrase: 0, fromNote: 1, toPhrase: 1, toNote: 0)
        precondition(movedNote[0].notes.count == 1 && movedNote[1].notes.count == 2)
        precondition(movedNote[1].notes[0].lyric == "two" && movedNote[1].notes[1].lyric == "three")
        precondition(movedNote[1].notes[0].beat == 2.0 && movedNote[1].notes[1].beat == 2.5)
        // Custom SingerProfile, combinedSingers promotion dedup, and shared reading prompts
        let customSinger = SingerProfile(name: "Clip Singer")
        let reloadedSinger = try JSONDecoder().decode(SingerProfile.self, from: try JSONEncoder().encode(customSinger))
        precondition(reloadedSinger == customSinger)
        let promotedVoice = Voice(id: customSinger.id, name: "Clip Singer", text: "Hello world.", file: "recording.wav")
        let combinedBefore = combinedSingers(voices: [], custom: [customSinger])
        precondition(combinedBefore.count == 1 && !combinedBefore[0].hasReading)
        let combinedAfter = combinedSingers(voices: [promotedVoice], custom: [customSinger])
        precondition(combinedAfter.count == 1 && combinedAfter[0].hasReading && combinedAfter[0].id == customSinger.id)
        // Score JSON import resolves clip-only profiles (default and phrase) and keeps legacy references.
        let phraseSinger = SingerProfile(name: "Phrase Singer")
        let legacyClip = SingingClip(name: "Legacy Clip", lyric: "lo", file: "lo.wav")
        let imported = { (reference: String?) in
            importedSingerID(reference, voices: [], profiles: [customSinger, phraseSinger], clips: [legacyClip])
        }
        precondition(imported(customSinger.id.uuidString) == customSinger.id) // default voice
        precondition(imported(phraseSinger.id.uuidString) == phraseSinger.id) // explicit phrase voice
        precondition(importedSingerID(promotedVoice.id.uuidString, voices: [promotedVoice], profiles: [], clips: []) == promotedVoice.id)
        precondition(imported(legacyClip.id.uuidString) == legacyClip.id)
        precondition(imported("Legacy Clip") == legacyClip.id && imported("lo") == legacyClip.id)
        precondition(imported("legacy clip") == nil && imported("Phrase Singer") == nil)
        precondition(imported(UUID().uuidString) == nil && imported("default") == nil && imported(nil) == nil)
        // Karaoke grading with synthetic tones; no microphone.
        let sung = { (hz: Double, seconds: Double) -> [Float] in (0..<Int(48000 * seconds)).map { Float(0.3 * sin(2 * .pi * hz * Double($0) / 48000)) } }
        precondition(gradeTake(sung(261.63, 2), rate: 48000, target: 60, tolerance: 60).passed)
        precondition(gradeTake(sung(130.81, 2), rate: 48000, target: 60, tolerance: 60).passed)
        precondition((gradeTake(sung(246.94, 2), rate: 48000, target: 60, tolerance: 60).cents ?? 0) < -80)
        precondition(!gradeTake(sung(261.63, 0.3), rate: 48000, target: 60, tolerance: 60).passed)
        precondition(gradeTake(sung(0, 2), rate: 48000, target: 60, tolerance: 60).silent)
        let essentials = guidedSyllableItems(kind: .essentials, song: song, existingClips: [])
        let russian = guidedSyllableItems(kind: .russian, song: song, existingClips: [])
        precondition(essentials.count > 50 && Set(essentials.map(\.lyric)).count == essentials.count)
        precondition(russian.count > 25 && Set(russian.map(\.lyric)).count == russian.count)
        precondition(solfege[0].hold == "d — ohhh" && readingSamplePrompts.allSatisfy { $0.name == "My own words" || !$0.text.isEmpty })

        // A file written by the phone recorder (tests/test_karaoke_web.cjs) splits into its takes.
        if let phoneFile = ProcessInfo.processInfo.environment["NARRATOR_PHONE_ZIP"] {
            let phone = try! readPhoneRecording(URL(fileURLWithPath: phoneFile))
            precondition(phone.rate == 48000 && phone.takes.map(\.kind) == ["syllable", "reading"])
            precondition(phone.takes[0].lyric == "do" && phone.takes[0].end - phone.takes[0].start == 48000)
            precondition(phone.takes[1].text == "Привет, this is a reading." && phone.takes[1].end <= phone.samples.count)
        }
        precondition((try? parsePhoneWAV(Data("RIFF".utf8))) == nil)

        precondition(readingSamplePrompts.count >= 2 && !readingSamplePrompts[0].text.isEmpty && !readingSamplePrompts[1].text.isEmpty)
        precondition(newSingerSentinelID != customSinger.id)

        // Menu commands, deletion eligibility and which playback a deletion stops.
        precondition(narrationCommandsEnabled(ready: true, mode: .narration))
        precondition(!narrationCommandsEnabled(ready: false, mode: .narration))
        precondition(!narrationCommandsEnabled(ready: true, mode: .singing))
        precondition(!narrationCommandsEnabled(ready: false, mode: .singing))
        // Sending before setup fails at once: with no root there is no worker to launch.
        MainActor.assumeIsolated {
            let engine = Engine()
            var events: [EngineEvent] = []
            engine.send("plan", [:]) { events.append($0) }
            precondition(events.count == 1 && events[0].name == "error")
            precondition(events[0].message.contains("Finish setting up the voice engine, then try again."))
        }
        precondition(projectDeletionAllowed(book.id, jobProjectID: nil, exporting: false))
        precondition(projectDeletionAllowed(book.id, jobProjectID: UUID(), exporting: false))
        precondition(!projectDeletionAllowed(book.id, jobProjectID: book.id, exporting: false))
        precondition(!projectDeletionAllowed(book.id, jobProjectID: nil, exporting: true))
        precondition(songDeletionAllowed(singingBusy: false, exporting: false))
        precondition(!songDeletionAllowed(singingBusy: true, exporting: false))
        precondition(!songDeletionAllowed(singingBusy: false, exporting: true))
        let joined = JoinedAudio(projectID: book.id, chapterIDs: [first.id])
        precondition(narrationPlayback("\(first.id)-0", joined: nil, uses: [first.id]))
        precondition(!narrationPlayback("\(second.id)-0", joined: joined, uses: [first.id]))
        precondition(narrationPlayback("joined", joined: joined, uses: [first.id]))
        precondition(!narrationPlayback("joined", joined: joined, uses: [second.id]))
        precondition(!narrationPlayback("joined", joined: nil, uses: [first.id]))
        precondition(!narrationPlayback("voice-\(first.id)", joined: joined, uses: [first.id]))
        let both = ["en": [first, second]]
        precondition(!playingEditionsChanged(from: both, to: ["en": [first]], playing: [first.id]))
        precondition(playingEditionsChanged(from: both, to: ["en": [second]], playing: [first.id]))
        precondition(playingEditionsChanged(from: both, to: ["en": [first]], playing: [first.id, second.id]))
        precondition(playingEditionsChanged(from: ["en": [first]], to: both, playing: [first.id]))
        for key in ["sing-mix-", "sing-vocal-", "roll-mix-", "roll-backing-", "melody-tone-", "backing-"] {
            precondition(songPlaybackUses("\(key)\(song.id)", songID: song.id))
            precondition(!songPlaybackUses("\(key)\(drifting.id)", songID: song.id))
        }
        precondition(songPlaybackUses("backing-\(song.id)-original", songID: song.id))
        precondition(!songPlaybackUses("clip-\(clip.id)", songID: song.id) && !songPlaybackUses("joined", songID: song.id))
        // Narration inspector actions, shared by its expanded and collapsed forms.
        let opening = Passage(id: 0, text: "Opening.", occurrence: 0)
        var rendered = opening
        rendered.file = "take.wav"
        // Default arguments cannot capture locals, so nil stands for the opening passage.
        func inspector(whole: Bool = false, selected: String = "", chapter: [Passage]? = nil,
                       scope: [Passage]? = nil, complete: Bool = false, busy: Bool = false) -> NarrationActions {
            NarrationActions(wholeProject: whole, selected: selected, chapterPassages: chapter ?? [opening],
                             scopePassages: scope ?? [opening], complete: complete, busy: busy)
        }
        let fresh = inspector()
        precondition(fresh.scope == .chapter && fresh.previewText == "Opening." && fresh.previewLabel == "Preview passage")
        precondition(fresh.primaryLabel == "Generate chapter" && fresh.primarySymbol == "waveform")
        precondition(!fresh.previewDisabled && !fresh.primaryDisabled)
        let selection = inspector(whole: true, selected: "Picked.", scope: [rendered, opening])
        precondition(selection.scope == .project && selection.previewText == "Picked.")
        precondition(selection.previewLabel == "Preview selection" && selection.primaryLabel == "Finish project")
        let finished = inspector(scope: [rendered], complete: true)
        precondition(finished.primaryLabel == "Play chapter" && finished.primarySymbol == "play.fill")
        let working = inspector(busy: true)
        precondition(working.previewDisabled && working.primaryDisabled)
        let empty = inspector(chapter: [], scope: [])
        precondition(empty.previewDisabled && empty.primaryDisabled)
        // Older readings stay listed and playable after the settings change.
        let cache = FileManager.default.temporaryDirectory.appending(path: "narrator-smoke-\(UUID())")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        for name in ["old.wav", "new.wav", "bob.wav"] { try Data().write(to: cache.appending(path: name)) }
        func planned(_ text: String, _ occurrence: Int = 0, file: String? = nil, current: Bool = true,
                     takes: [(Int, String)] = [], found: [[String: Any]] = []) -> [String: Any] {
            var item: [String: Any] = ["text": text, "occurrence": occurrence, "found": found,
                                       "takes": takes.map { ["take": $0.0, "file": $0.1, "seconds": 2.0] as [String: Any] }]
            if let file {
                item["file"] = cache.appending(path: file).path
                item["seconds"] = 2.0
                item["current"] = current
            }
            return item
        }
        let anna = UUID(), bob = UUID()
        var kept = Project(editions: ["en": [Chapter(text: "Line.")]], voiceID: anna)
        kept.chapterID = kept.chapters[0].id
        var row = readPlan([planned("Line.", file: "old.wav", takes: [(0, "old.wav")])],
                           for: kept.chapter, in: &kept, cache: cache)[0]
        precondition(row.current && !row.outdated && row.readings.count == 1 && row.readings[0].settingsLabel == "Neutral")
        kept.use(.calm)
        row = readPlan([planned("Line.")], for: kept.chapter, in: &kept, cache: cache)[0]
        precondition(row.outdated && row.file?.hasSuffix("old.wav") == true && row.seconds == 2)
        precondition(inspector(scope: [row, row]).outdated == 2 && inspector(scope: [row]).outdatedNote != nil)
        // The first take with new settings keeps its number. Another one adds to the count.
        var first0 = kept
        first0.startTake(of: row)
        precondition(first0.takes["Line."] == nil && first0.takeCount["Line."] == nil)
        row = readPlan([planned("Line.", file: "new.wav", takes: [(0, "new.wav"), (1, "gone.wav")])],
                       for: kept.chapter, in: &kept, cache: cache)[0]
        precondition(!row.outdated && row.readings.map(\.file) == ["old.wav", "new.wav"] && row.readingIndex == 1)
        precondition(row.readings[1].settingsLabel == "Calm storytelling")
        first0 = kept
        first0.startTake(of: row)
        precondition(first0.takes["Line."] == 1 && first0.takeCount["Line."] == 2)
        // Picking an older one pins it without touching the settings. Picking a current one lets go.
        kept.pick(row.readings[0], for: row)
        precondition(kept.style == .calm && kept.pins?["en|Line."] == "old.wav")
        // A project action must carry an unplanned chapter's saved pick too.
        precondition(kept.readingChoices(for: [])["Line."]?["pin"] == "old.wav")
        kept.pins?["en|Line | two."] = "other.wav"
        kept.pins?["ru|Line."] = "russian.wav"
        let pendingChoices = kept.readingChoices(for: [])
        precondition(pendingChoices["Line | two."]?["pin"] == "other.wav")
        precondition(pendingChoices.count == 2)
        kept.pins?["en|Line | two."] = nil
        kept.pins?["ru|Line."] = nil
        kept = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(kept))
        row = readPlan([planned("Line.", file: "old.wav", current: false, takes: [(0, "new.wav")])],
                       for: kept.chapter, in: &kept, cache: cache)[0]
        precondition(row.pinned && !row.outdated && row.readingIndex == 0)
        kept.pick(row.readings[1], for: row)
        precondition(kept.pins == nil && kept.takes["Line."] == 0)
        // An assigned repeat has its own pick, and readings found by searching name their settings and voice.
        let repeated = Passage(id: 1, text: "Line.", occurrence: 1)
        kept.chapters[0].assign(bob, to: repeated)
        let rows = readPlan([planned("Line.", file: "new.wav", takes: [(0, "new.wav")]),
                             planned("Line.", 1, found: [["search": 0, "take": 0, "file": "bob.wav", "seconds": 1.0]])],
                            for: kept.chapter, in: &kept, search: [(Delivery(temperature: 0.85), bob)], cache: cache)
        precondition(rows[0].readings.count == 3 && rows[1].outdated)
        precondition(rows[0].readings[2].voiceID == bob && rows[0].readings[2].settingsLabel == "Expressiveness 0.85")
        kept.pick(rows[1].readings[0], for: rows[1])
        precondition(kept.pins == nil && kept.chapter.assignment(for: repeated)?.pin == "old.wav")
        // A discovered reading that is also a current take is listed once, and saved repeats are dropped.
        for name in ["anna.wav", "one.wav", "two.wav", "three.wav"] { try Data().write(to: cache.appending(path: name)) }
        func discovered(_ search: Int, _ file: String) -> [String: Any] {
            ["search": search, "take": 0, "file": file, "seconds": 1.0]
        }
        var overlapping = Project(voiceID: anna)
        let once = readPlan([planned("Dup.", file: "old.wav", takes: [(0, "old.wav")],
                                     found: [discovered(0, "old.wav"), discovered(0, "old.wav")])],
                            for: overlapping.chapter, in: &overlapping, search: [(Delivery(), anna)], cache: cache)[0]
        precondition(once.readings.map(\.file) == ["old.wav"] && overlapping.readings?["en|Dup."]?.count == 1)
        overlapping.readings?["en|Dup."] = [once.readings[0], once.readings[0]]
        overlapping.record([], for: "Dup.")
        precondition(overlapping.readings?["en|Dup."] == [once.readings[0]])
        // Old readings in the passage's own voice win over those listed later.
        var voiced = Project(editions: ["en": [Chapter(text: "Old.\n\nOld.")]], voiceID: anna)
        voiced.chapters[0].assign(bob, to: Passage(id: 1, text: "Old.", occurrence: 1))
        let earlier = [discovered(0, "anna.wav"), discovered(1, "bob.wav")]
        let own = readPlan([planned("Old.", found: earlier), planned("Old.", 1, found: earlier)], for: voiced.chapter,
                           in: &voiced, search: [(Delivery(), anna), (Delivery(), bob)], cache: cache)
        precondition(own[0].file?.hasSuffix("anna.wav") == true && own[1].file?.hasSuffix("bob.wav") == true)
        // Assigned repeats keep their own fallback across chapters and voice changes.
        var echoes = Project(editions: ["en": [Chapter(text: "Echo.\n\nEcho."), Chapter(text: "Echo.")]], voiceID: anna)
        let echo = Passage(id: 0, text: "Echo.", occurrence: 0), again = Passage(id: 1, text: "Echo.", occurrence: 1)
        echoes.chapters[0].assign(bob, to: echo)
        echoes.chapters[0].assign(bob, to: again)
        echoes.chapters[1].assign(bob, to: echo)
        func spoken(_ chapter: Int, _ items: [[String: Any]]) -> [String] {
            readPlan(items, for: echoes.chapters[chapter], in: &echoes, cache: cache)
                .map { URL(fileURLWithPath: $0.file ?? "none").lastPathComponent }
        }
        let unread = [planned("Echo."), planned("Echo.", 1)]
        _ = spoken(0, [planned("Echo.", file: "one.wav", takes: [(0, "one.wav")]),
                       planned("Echo.", 1, file: "two.wav", takes: [(1, "two.wav")])])
        _ = spoken(1, [planned("Echo.", file: "three.wav", takes: [(2, "three.wav")])])
        precondition(spoken(0, unread) == ["one.wav", "two.wav"] && spoken(1, [planned("Echo.")]) == ["three.wav"])
        echoes.chapters[0].assign(anna, to: again)
        precondition(spoken(0, unread) == ["one.wav", "two.wav"])
        echoes.chapters[0].assign(bob, to: again)
        precondition(spoken(0, unread) == ["one.wav", "two.wav"])
        func last(_ occurrence: Int) -> String? {
            echoes.fallback(for: "Echo.", occurrence: occurrence, in: echoes.chapters[0], voiceID: bob)
        }
        precondition(last(0) == "one.wav" && last(1) == "two.wav")
        // A repeat inserted above moves each history with its passage.
        let shifted = echoes.chapters[0].assignments!.enumerated().map { i, rule in
            ["ruleIndex": i, "text": rule.text, "occurrence": rule.occurrence + 1] as [String: Any]
        }
        echoes.applyAssignments(shifted, toChapter: 0, language: "en")
        precondition(last(1) == "one.wav" && last(2) == "two.wav")
        // Selecting a reading replaces only that passage's fallback.
        echoes.chapterID = echoes.chapters[0].id
        let choice = echoes.readings!["en|Echo."]!.first { $0.file == "three.wav" }!
        echoes.select(choice, for: Passage(id: 1, text: "Echo.", occurrence: 1))
        precondition(last(1) == "three.wav" && last(2) == "two.wav")
        // Cancelling a take restores only that unchanged rule, never the whole edited chapter.
        let prior = VoiceAssignment(text: "Before.", occurrence: 0, voiceID: anna)
        var started = prior
        started.take = 1
        started.count = 2
        started.retakeID = UUID()
        let untouched = VoiceAssignment(text: "Other.", occurrence: 0, voiceID: bob)
        var cancellationChapter = Chapter(text: "After. Other.", assignments: [started, untouched])
        cancellationChapter.undoTake(from: started, to: prior)
        precondition(cancellationChapter.assignments == [prior, untouched])
        let rebased = VoiceAssignment(text: "After.", occurrence: 0, voiceID: anna)
        cancellationChapter.assignments = [rebased, untouched]
        cancellationChapter.undoTake(from: started, to: prior)
        precondition(cancellationChapter.assignments == [rebased, untouched])
        // A cancelled take follows its assigned line when an identical line is inserted before it.
        cancellationChapter.assignments = [started, untouched]
        cancellationChapter.applyAssignments([
            ["ruleIndex": 0, "text": "Before.", "occurrence": 1],
            ["ruleIndex": 1, "text": "Other.", "occurrence": 0],
        ])
        cancellationChapter.undoTake(from: started, to: prior)
        precondition(cancellationChapter.assignments?[0].occurrence == 1)
        precondition(cancellationChapter.assignments?[0].take == 0 && cancellationChapter.assignments?[0].count == 1)
        precondition(cancellationChapter.assignments?[0].retakeID == nil)
        // Stop may arrive either side of the refreshed plan. The inserted
        // default copy can get its own take without changing the saved pick.
        for stopFirst in [true, false] {
            var sample = Project()
            let line = "Echo."
            let oldPick = VoiceAssignment(text: line, occurrence: 1, voiceID: anna,
                                          take: 1, count: 3, pin: "saved.wav")
            sample.chapters[sample.index].assignments = [oldPick]
            sample.startTake(of: Passage(id: 2, text: line, occurrence: 1))
            let active = sample.chapter.assignments![0]
            precondition(active.pin == nil && active.retakeID != nil)
            var chapter = sample.chapter
            if stopFirst { chapter.undoTake(from: active, to: oldPick) }
            chapter.applyAssignments([["ruleIndex": 0, "text": line, "occurrence": 2]])
            if !stopFirst { chapter.undoTake(from: active, to: oldPick) }
            sample.chapters[sample.index] = chapter
            let middle = Passage(id: 2, text: line, occurrence: 1)
            sample.startTake(of: middle)
            precondition(sample.chapter.assignment(for: middle) == nil)
            precondition(sample.chapter.assignments == [
                VoiceAssignment(text: line, occurrence: 2, voiceID: anna,
                                take: 1, count: 3, pin: "saved.wav")
            ])
        }
        cancellationChapter.assignments = [started, untouched]
        cancellationChapter.finishTake(started.retakeID!)
        precondition(cancellationChapter.assignments?[0].take == 1 && cancellationChapter.assignments?[0].retakeID == nil)
        // A pause edit changes the line's text. Its voice follows, but the old audio's take
        // and pick don't, and a late Stop must not bring them back. Other lines keep theirs.
        var spoken1 = started, spoken2 = untouched
        spoken1.pin = "before.wav"
        spoken2.take = 2
        spoken2.count = 3
        spoken2.pin = "other.wav"
        let marked = "Be [[pause:0.5]] fore."
        var pausedChapter = Chapter(text: marked + " Other.", assignments: [spoken1, spoken2])
        pausedChapter.applyAssignments([
            ["ruleIndex": 0, "text": marked, "occurrence": 0],
            ["ruleIndex": 1, "text": "Other.", "occurrence": 0],
        ])
        let rebasedRules = [VoiceAssignment(text: marked, occurrence: 0, voiceID: anna), spoken2]
        precondition(pausedChapter.assignments == rebasedRules)
        pausedChapter.undoTake(from: spoken1, to: prior)
        precondition(pausedChapter.assignments == rebasedRules)
        var oldProject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Project())) as! [String: Any]
        for key in ["readings", "lastReading", "pins", "customDelivery"] { oldProject[key] = nil }
        let opened = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: oldProject))
        precondition(opened.readings == nil && opened.pins == nil)
        // Render mix needs a backing track and at least one clip or voice.
        precondition(!canRenderMix(busy: false, exporting: false, hasBacking: true, hasClips: false, hasVoices: false))
        precondition(canRenderMix(busy: false, exporting: false, hasBacking: true, hasClips: true, hasVoices: false))
        precondition(canRenderMix(busy: false, exporting: false, hasBacking: true, hasClips: false, hasVoices: true))
        precondition(!canRenderMix(busy: false, exporting: false, hasBacking: false, hasClips: true, hasVoices: true))
        precondition(!canRenderMix(busy: true, exporting: false, hasBacking: true, hasClips: true, hasVoices: true))
        precondition(!canRenderMix(busy: false, exporting: true, hasBacking: true, hasClips: true, hasVoices: true))
        print("Native chapter names, language switching, ending, singing models, trimAudio, recovery, SeedVCConfig, guided packs, grouping/drag helpers, singer profiles and project persistence passed.")
    }
}
