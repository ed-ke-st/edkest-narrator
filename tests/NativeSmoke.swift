import Foundation
import SwiftUI

// Compile against the production project models without instantiating Store,
// touching the user's library, launching SwiftUI or requesting the microphone.
@main
struct NativeSmoke {
    static func main() throws {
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
