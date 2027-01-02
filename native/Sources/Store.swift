import Combine
import AppKit
import AVFoundation
import SwiftUI

struct Voice: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var text: String
    var file: String
    var created = Date()
}

struct Delivery: Codable, Hashable {
    var temperature = 0.75
    var topP = 1.0
    var topK = 50.0
    var repetition = 1.5
}

/// The delivery settings a style sets together. Takes, voices and the script stay as they are.
struct DeliverySettings: Codable, Hashable {
    var speed = 1.0
    var pauses = 1.0
    var delivery = Delivery()
}

enum NarrationStyle: String, CaseIterable, Identifiable {
    case neutral, calm, clear, energetic

    var id: String { rawValue }
    var name: String {
        switch self {
        case .neutral: "Neutral"
        case .calm: "Calm storytelling"
        case .clear: "Clear instruction"
        case .energetic: "Energetic announcement"
        }
    }
    var summary: String {
        switch self {
        case .neutral: "The original pace, pauses and expressiveness."
        case .calm: "A slower pace, longer pauses and a steadier reading."
        case .clear: "A slightly slower pace, longer pauses and the steadiest reading."
        case .energetic: "A faster pace, shorter pauses and a more varied reading."
        }
    }
    /// Values sit on the sliders' steps. Advanced sampling keeps its defaults.
    var settings: DeliverySettings {
        switch self {
        case .neutral: DeliverySettings()
        case .calm: DeliverySettings(speed: 0.9, pauses: 1.4, delivery: Delivery(temperature: 0.6))
        case .clear: DeliverySettings(speed: 0.95, pauses: 1.2, delivery: Delivery(temperature: 0.45))
        case .energetic: DeliverySettings(speed: 1.1, pauses: 0.8, delivery: Delivery(temperature: 0.95))
        }
    }
}

struct Script: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = ""
    var text = ""
    var language = "en"
    var voiceID: UUID?
    var delivery = Delivery()
    var speed = 1.0
    var pauses = 1.0
    var ending = true
    var author = ""
    var cover: String?
    /// Which take is chosen, and how many exist, for each passage's text.
    var takes: [String: Int] = [:]
    var takeCount: [String: Int] = [:]
    var created = Date()

}

struct VoiceAssignment: Codable, Hashable {
    let text: String
    let occurrence: Int
    let voiceID: UUID
    var take = 0
    var count = 1
    /// The saved reading picked for this passage, when it isn't from the current settings.
    var pin: String?
    /// Identifies an in-flight retake while its passage is rebased after an edit.
    var retakeID: UUID?
}

/// One saved reading of a passage. The file's name is a hash, so what made it is kept here.
struct Reading: Codable, Hashable {
    let file: String
    let delivery: Delivery
    let voiceID: UUID
    let take: Int
    let seconds: Double

    /// The style, or the expressiveness when no style matches. Pace and pauses apply to every reading.
    var settingsLabel: String {
        if let style = NarrationStyle.allCases.first(where: { $0.settings.delivery == delivery }) { return style.name }
        let label = String(format: "Expressiveness %.2f", delivery.temperature)
        return Delivery(temperature: delivery.temperature) == delivery ? label : label + ", custom sampling"
    }
}

/// One occurrence of a line within a chapter.
struct PassageKey: Codable, Hashable {
    let text: String
    let occurrence: Int
}

/// One character edit as the text system reported it. Offsets and lengths are UTF-16 units.
struct TextChange {
    let location: Int
    let removed: Int
    let inserted: Int
    /// The whole text after this edit.
    let result: String
    /// The edit came from undo or redo.
    var restoring = false
}

/// Carries [oldStart, newStart, length] code-point spans through one edit of `current`.
/// Returns nil when the reported range doesn't account for the difference.
private func carry(_ spans: [[Int]], from current: String, through change: TextChange) -> [[Int]]? {
    let old = Array(current.utf16), new = Array(change.result.utf16)
    let start = change.location
    guard start >= 0, change.removed >= 0, change.inserted >= 0,
          change.removed <= old.count, start <= old.count - change.removed,
          change.inserted <= new.count, start <= new.count - change.inserted,
          old.count - change.removed == new.count - change.inserted,
          old[..<start] == new[..<start],
          old[(start + change.removed)...] == new[(start + change.inserted)...] else { return nil }
    // Only whole code points outside the edit survive, even if the range splits a surrogate pair.
    func whole(_ scalars: some Sequence<Unicode.Scalar>, within limit: Int) -> Int {
        var count = 0, used = 0
        for scalar in scalars {
            used += UTF16.width(scalar)
            if used > limit { break }
            count += 1
        }
        return count
    }
    let prefix = whole(current.unicodeScalars, within: start)
    let suffix = whole(current.unicodeScalars.reversed(), within: old.count - start - change.removed)
    let count = current.unicodeScalars.count
    let shift = change.result.unicodeScalars.count - count
    var out: [[Int]] = []
    for span in spans {
        for (lower, upper, move) in [(0, prefix, 0), (count - suffix, count, shift)] {
            let from = max(span[1], lower), to = min(span[1] + span[2], upper)
            guard from < to else { continue }
            let piece = [span[0] + from - span[1], from + move, to - from]
            if let last = out.last, last[0] + last[2] == piece[0], last[1] + last[2] == piece[1] {
                out[out.count - 1][2] += piece[2]
            } else {
                out.append(piece)
            }
        }
    }
    return out
}

struct Chapter: Codable, Identifiable, Hashable {
    var id = UUID()
    var text = ""
    var assignments: [VoiceAssignment]?
    var previousText: String?
    /// Passages whose voice is a guess after an edit.
    var review: [PassageKey]?
    /// Text untouched since `previousText`, as [oldStart, newStart, length] in code points.
    /// Nil when the edits weren't all captured.
    var kept: [[Int]]?

    /// `changes` are the edits reported since the last call, oldest first.
    mutating func edit(_ newText: String, changes: [TextChange] = []) {
        // String equality ignores normalization, which would move code-point offsets.
        func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }
        guard !same(text, newText) else { return }
        let tracked = assignments?.isEmpty == false || review?.isEmpty == false
        if tracked && previousText == nil {
            previousText = text
            kept = Self.unchanged(text)
        }
        if previousText != nil {
            var spans = provenKept
            var current = text
            for change in changes {
                spans = spans.flatMap { carry($0, from: current, through: change) }
                current = change.result
            }
            if !same(current, newText) { spans = nil }
            kept = spans
        } else {
            kept = nil
        }
        text = newText
    }

    private static func unchanged(_ text: String) -> [[Int]] {
        text.isEmpty ? [] : [[0, 0, text.unicodeScalars.count]]
    }

    /// `kept`, provided every span is in order and still matches both texts.
    var provenKept: [[Int]]? {
        guard let previousText, let kept else { return nil }
        let old = Array(previousText.unicodeScalars), new = Array(text.unicodeScalars)
        var oldEnd = 0, newEnd = 0
        for span in kept {
            guard span.count == 3, span[0] >= oldEnd, span[1] >= newEnd, span[2] > 0,
                  span[2] <= old.count, span[0] <= old.count - span[2],
                  span[2] <= new.count, span[1] <= new.count - span[2],
                  old[span[0]..<span[0] + span[2]] == new[span[1]..<span[1] + span[2]] else { return nil }
            (oldEnd, newEnd) = (span[0] + span[2], span[1] + span[2])
        }
        return kept
    }

    mutating func applyAssignments(_ items: [[String: Any]], review flagged: [[String: Any]] = []) {
        let old = assignments ?? []
        let updated: [VoiceAssignment] = items.compactMap { item in
            guard let index = item["ruleIndex"] as? Int, old.indices.contains(index),
                  let text = item["text"] as? String, let occurrence = item["occurrence"] as? Int else { return nil }
            let rule = old[index]
            if text == rule.text { return VoiceAssignment(text: text, occurrence: occurrence, voiceID: rule.voiceID,
                                                            take: rule.take, count: rule.count, pin: rule.pin,
                                                            retakeID: rule.retakeID) }
            return VoiceAssignment(text: text, occurrence: occurrence, voiceID: rule.voiceID)
        }
        assignments = updated.isEmpty ? nil : updated
        let keys: [PassageKey] = flagged.compactMap { item in
            guard let text = item["text"] as? String, let occurrence = item["occurrence"] as? Int else { return nil }
            return PassageKey(text: text, occurrence: occurrence)
        }
        review = keys.isEmpty ? nil : keys
        previousText = nil
        kept = nil
    }

    func needsReview(_ passage: Passage) -> Bool {
        review?.contains(PassageKey(text: passage.text, occurrence: passage.occurrence)) ?? false
    }

    mutating func confirmVoice(of passage: Passage) {
        review?.removeAll { $0.text == passage.text && $0.occurrence == passage.occurrence }
        if review?.isEmpty == true { review = nil }
    }

    func assignment(for passage: Passage) -> VoiceAssignment? {
        assignments?.first { $0.text == passage.text && $0.occurrence == passage.occurrence }
    }

    /// Roll back only the take that is still in the state started by this job.
    mutating func undoTake(from started: VoiceAssignment, to previous: VoiceAssignment) {
        guard let token = started.retakeID,
              let i = assignments?.firstIndex(where: { $0.retakeID == token }) else { return }
        assignments?[i].take = previous.take
        assignments?[i].count = previous.count
        assignments?[i].pin = previous.pin
        assignments?[i].retakeID = nil
    }

    mutating func finishTake(_ token: UUID) {
        guard let i = assignments?.firstIndex(where: { $0.retakeID == token }) else { return }
        assignments?[i].retakeID = nil
    }

    mutating func assign(_ voiceID: UUID?, to passage: Passage) {
        var rules = assignments ?? []
        rules.removeAll { $0.text == passage.text && $0.occurrence == passage.occurrence }
        if let voiceID {
            rules.append(VoiceAssignment(text: passage.text, occurrence: passage.occurrence, voiceID: voiceID))
        }
        assignments = rules.isEmpty ? nil : rules
        confirmVoice(of: passage)
    }

    /// The first line, or the line after the front matter when a wider gap sets it apart.
    var name: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var line = trimmed.prefix { $0 != "\n" }
        if let gap = trimmed.range(of: "\n[ \t]*\n[ \t]*\n", options: .regularExpression),
           trimmed[..<gap.lowerBound].count < 500 {
            line = trimmed[gap.upperBound...].drop { $0.isWhitespace }.prefix { $0 != "\n" }
        }
        let name = line.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r"))
        return name.isEmpty ? "Untitled chapter" : name
    }
}

struct Project: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = ""
    var language = "en"
    /// Chapters for each language the project is read in.
    var editions: [String: [Chapter]] = ["en": [Chapter()]]
    var chapterID: UUID?
    var voiceID: UUID?
    var delivery = Delivery()
    var speed = 1.0
    var pauses = 1.0
    var ending = true
    var author = ""
    var cover: String?
    var takes: [String: Int] = [:]
    var takeCount: [String: Int] = [:]
    var created = Date()
    /// Hand-set delivery from before a style was chosen, so it can be restored.
    var customDelivery: DeliverySettings?
    /// Every saved reading, by language and passage text.
    var readings: [String: [Reading]]?
    /// The reading last in use for a passage text and voice. It stays until the current settings have one.
    var lastReading: [String: String]?
    /// Readings picked for passages in the default voice. Assigned passages keep theirs with the voice.
    var pins: [String: String]?

    func readingKey(_ text: String) -> String { "\(language)|\(text)" }

    private func lastKey(_ text: String, _ voiceID: UUID?) -> String {
        readingKey(text) + "|" + (voiceID?.uuidString ?? "")
    }

    /// Lists each file once, including in lists saved with repeats.
    mutating func record(_ found: [Reading], for text: String) {
        let key = readingKey(text), known = readings?[key] ?? []
        var files = Set<String>()
        let merged = (known + found).filter { files.insert($0.file).inserted }
        if merged == known { return }
        if readings == nil { readings = [:] }
        readings?[key] = merged
    }

    /// An assigned passage keeps its own history, apart from repeats of the same line.
    private func passageKey(_ text: String, _ occurrence: Int, chapterID: UUID, language: String) -> String {
        "\(language)|\(chapterID)|\(occurrence)|\(text)|"
    }

    /// Remembers the reading in use, so it can stand in after the settings or voice change.
    /// Assigned passages only fill gaps in the history shared by their text.
    mutating func remember(_ file: String, for passage: Passage, in chapter: Chapter, voiceID: UUID?) {
        var next = lastReading ?? [:]
        let shared = [lastKey(passage.text, voiceID), lastKey(passage.text, nil)]
        if chapter.assignment(for: passage) == nil {
            for key in shared { next[key] = file }
        } else {
            let own = passageKey(passage.text, passage.occurrence, chapterID: chapter.id, language: language)
            next[own + (voiceID?.uuidString ?? "")] = file
            next[own] = file
            for key in shared where next[key] == nil { next[key] = file }
        }
        if next != lastReading { lastReading = next }
    }

    /// The reading to fall back on, from this voice if there is one.
    func fallback(for text: String, occurrence: Int? = nil, in chapter: Chapter? = nil, voiceID: UUID?) -> String? {
        var own: String?
        if let chapter, let occurrence,
           chapter.assignment(for: Passage(id: 0, text: text, occurrence: occurrence)) != nil {
            own = passageKey(text, occurrence, chapterID: chapter.id, language: language)
        }
        return own.flatMap { lastReading?[$0 + (voiceID?.uuidString ?? "")] }
            ?? lastReading?[lastKey(text, voiceID)]
            ?? readings?[readingKey(text)]?.last { $0.voiceID == voiceID }?.file
            ?? own.flatMap { lastReading?[$0] }
            ?? lastReading?[lastKey(text, nil)]
    }

    /// Applies rebased voice rules. A passage that moved among repeats takes its history with it.
    mutating func applyAssignments(_ items: [[String: Any]], review: [[String: Any]] = [],
                                   toChapter index: Int, language: String) {
        guard var chapter = editions[language]?[index] else { return }
        let old = chapter.assignments ?? []
        chapter.applyAssignments(items, review: review)
        editions[language]?[index] = chapter
        guard let before = lastReading else { return }
        let moves: [(from: String, to: String)] = items.compactMap { item in
            guard let i = item["ruleIndex"] as? Int, old.indices.contains(i),
                  let text = item["text"] as? String, let occurrence = item["occurrence"] as? Int,
                  text == old[i].text, occurrence != old[i].occurrence else { return nil }
            return (passageKey(text, old[i].occurrence, chapterID: chapter.id, language: language),
                    passageKey(text, occurrence, chapterID: chapter.id, language: language))
        }
        // The rest of a key is a voice ID or nothing.
        func belongs(_ key: String, to prefix: String) -> Bool {
            key.hasPrefix(prefix) && !key.dropFirst(prefix.count).contains("|")
        }
        var next = before.filter { entry in
            !moves.contains { belongs(entry.key, to: $0.from) || belongs(entry.key, to: $0.to) }
        }
        for move in moves {
            for (key, file) in before where belongs(key, to: move.from) {
                next[move.to + key.dropFirst(move.from.count)] = file
            }
        }
        if next != before { lastReading = next }
    }

    func pin(for passage: Passage, in chapter: Chapter) -> String? {
        if let rule = chapter.assignment(for: passage) { return rule.pin }
        return pins?[readingKey(passage.text)]
    }

    /// Include saved picks even when a chapter's passage plan is still loading.
    func readingChoices(for texts: Set<String>) -> [String: [String: String]] {
        let prefix = readingKey("")
        let known = Array((pins ?? [:]).keys) + Array((readings ?? [:]).keys)
        let pinned = known.filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        var choices: [String: [String: String]] = [:]
        for text in texts.union(pinned) {
            var choice: [String: String] = [:]
            choice["pin"] = pins?[readingKey(text)]
            choice["last"] = fallback(for: text, voiceID: voiceID)
            if !choice.isEmpty { choices[text] = choice }
        }
        return choices
    }

    /// Picks a reading of a passage in the current chapter. One from the current settings needs no pin.
    mutating func pick(_ reading: Reading, for passage: Passage) {
        let current = passage.currentTakes.contains(reading.file)
        if let i = chapter.assignments?.firstIndex(where: {
            $0.text == passage.text && $0.occurrence == passage.occurrence
        }) {
            if current { chapters[index].assignments?[i].take = reading.take }
            chapters[index].assignments?[i].pin = current ? nil : reading.file
        } else {
            if current { takes[passage.text] = reading.take }
            setPin(current ? nil : reading.file, for: passage.text)
        }
    }

    /// Picks a reading and remembers it as the one in use.
    mutating func select(_ reading: Reading, for passage: Passage) {
        pick(reading, for: passage)
        remember(reading.file, for: passage, in: chapter,
                 voiceID: chapter.assignment(for: passage)?.voiceID ?? voiceID)
    }

    mutating func setPin(_ file: String?, for text: String) {
        var next = pins ?? [:]
        next[readingKey(text)] = file
        pins = next.isEmpty ? nil : next
    }

    /// Prepares the take to read next with the current settings. Without one yet, the take number stands.
    mutating func startTake(of passage: Passage) {
        let another = !passage.currentTakes.isEmpty
        if let i = chapter.assignments?.firstIndex(where: {
            $0.text == passage.text && $0.occurrence == passage.occurrence
        }), var rule = chapter.assignments?[i] {
            if another {
                rule.take = rule.count
                rule.count += 1
            }
            rule.pin = nil
            rule.retakeID = UUID()
            chapters[index].assignments?[i] = rule
        } else {
            if another {
                let next = takeCount[passage.text] ?? 1
                takes[passage.text] = next
                takeCount[passage.text] = next + 1
            }
            setPin(nil, for: passage.text)
        }
    }

    var deliverySettings: DeliverySettings {
        get { DeliverySettings(speed: speed, pauses: pauses, delivery: delivery) }
        set { (speed, pauses, delivery) = (newValue.speed, newValue.pauses, newValue.delivery) }
    }
    /// The style these settings match, or nil when they were set by hand.
    var style: NarrationStyle? { NarrationStyle.allCases.first { $0.settings == deliverySettings } }

    mutating func use(_ style: NarrationStyle) {
        if self.style == nil { customDelivery = deliverySettings }
        deliverySettings = style.settings
    }

    mutating func restoreCustomDelivery() {
        guard style != nil, let customDelivery else { return }
        deliverySettings = customDelivery
    }

    var displayTitle: String { title.isEmpty ? "Untitled project" : title }
    var chapters: [Chapter] {
        get { editions[language] ?? [] }
        set { editions[language] = newValue }
    }
    var index: Int { chapters.firstIndex { $0.id == chapterID } ?? 0 }
    var chapter: Chapter { chapters.indices.contains(index) ? chapters[index] : Chapter() }
    /// Only the last chapter ends with the long pause, as in narrator.py.
    func ends(_ chapter: Chapter) -> Bool { ending && chapters.last?.id == chapter.id }
}

enum AppMode: String, Codable, CaseIterable, Hashable {
    case narration, singing
}

private let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
func midiName(_ midi: Int) -> String {
    let clamped = max(40, min(81, midi))
    let octave = (clamped / 12) - 1
    return "\(noteNames[clamped % 12])\(octave)"
}

// Keys are exactly "<sharp note name> major" or "<sharp note name> minor". Minor accepts both sevenths as in engine/melody.py.
func snappedPitch(_ midi: Int, key: String) -> Int? {
    let range = 40...81
    let parts = key.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    guard range.contains(midi), parts.count == 2,
          let root = noteNames.firstIndex(of: parts[0]),
          parts[1] == "major" || parts[1] == "minor" else { return nil }
    let scale: Set<Int> = parts[1] == "major" ? [0, 2, 4, 5, 7, 9, 11] : [0, 2, 3, 5, 7, 8, 10, 11]
    func inScale(_ pitch: Int) -> Bool { scale.contains((pitch - root + 12) % 12) }
    if inScale(midi) { return midi }
    // Neither scale has two adjacent gaps, so both neighbors of an outside note are in it.
    return range.contains(midi - 1) ? midi - 1 : midi + 1
}

struct ClipRegion: Identifiable {
    let id = UUID()
    var start: Double
    var end: Double
    var lyric: String = ""
}

// A text field can outlive its row for a SwiftUI update. Resolve by ID on
// every access so removing or reordering regions never leaves a stale index.
func clipRegionLyricBinding(_ regions: Binding<[ClipRegion]>, id: UUID) -> Binding<String> {
    Binding(
        get: { regions.wrappedValue.first(where: { $0.id == id })?.lyric ?? "" },
        set: { value in
            guard let index = regions.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
            regions.wrappedValue[index].lyric = value
        }
    )
}

struct SingerProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var created = Date()
}

struct SingerOption: Identifiable, Hashable {
    let id: UUID
    let name: String
    let hasReading: Bool
}

let newSingerSentinelID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

func combinedSingers(voices: [Voice], custom: [SingerProfile]) -> [SingerOption] {
    let voiceIDs = Set(voices.map(\.id))
    let fromVoices = voices.map { SingerOption(id: $0.id, name: $0.name, hasReading: true) }
    let fromCustom = custom.filter { !voiceIDs.contains($0.id) }
        .map { SingerOption(id: $0.id, name: $0.name, hasReading: false) }
    return fromVoices + fromCustom
}

/// Resolves a singer reference from score JSON. IDs may name a narration voice, a clip-only
/// singer profile or (in older scores) a clip; other text must exactly match a clip name or lyric.
func importedSingerID(_ name: String?, voices: [Voice], profiles: [SingerProfile], clips: [SingingClip]) -> UUID? {
    guard let name else { return nil }
    if let id = UUID(uuidString: name),
       voices.contains(where: { $0.id == id }) ||
       profiles.contains(where: { $0.id == id }) ||
       clips.contains(where: { $0.id == id }) {
        return id
    }
    return clips.first { $0.name == name || $0.lyric == name }?.id
}

let readingSamplePrompts: [(name: String, text: String)] = [
    ("English · all sounds", "The beautiful voice of a young boy rose through the cold evening air, and she thought we should measure each joyful phrase. Bring your thick yellow scarf, choose five fresh oranges, and sing how far the river goes."),
    ("Russian · all sounds", "Широкая южная ночь окутала город, и мы тихо пели о счастье, весне и любви. Жёлтые фонари цветут вдоль реки, а мальчик играет на флейте и ждёт друзей."),
    ("English", "When I opened the window this morning, someone was playing guitar in the courtyard. I put the kettle on and stayed to listen for a while."),
    ("Russian", "Сегодня утром я открыл окно и услышал, как во дворе кто-то играет на гитаре. Я поставил чайник и решил послушать ещё немного."),
    ("My own words", ""),
]

struct SingingClip: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var lyric: String
    var file: String
    var transcript: String? = nil
    var groupID: UUID? = nil
    var singerID: UUID? = nil
    var renderReplacement: Bool?
    var created = Date()
}

func clips(forSinger singerID: UUID?, in clips: [SingingClip]) -> [SingingClip] {
    clips.filter { $0.singerID == singerID }
}

func assignAndMoveClip(_ clips: [SingingClip], clipID: UUID, toSingerID: UUID?, beforeClipID: UUID?) -> [SingingClip] {
    guard let fromIdx = clips.firstIndex(where: { $0.id == clipID }) else { return clips }
    var result = clips
    var moved = result.remove(at: fromIdx)
    moved.singerID = toSingerID
    if let beforeClipID, beforeClipID != clipID, let toIdx = result.firstIndex(where: { $0.id == beforeClipID }) {
        result.insert(moved, at: toIdx)
    } else {
        result.append(moved)
    }
    return result
}

/// Clips in the saved order. Unlisted clips, including all of them in older libraries,
/// follow by creation date. Unknown and repeated IDs are skipped.
func orderedSingingClips(_ clips: [SingingClip], savedIDs: [UUID]) -> [SingingClip] {
    let chronological = clips.sorted { $0.created < $1.created }
    var remaining = Dictionary(chronological.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let saved = savedIDs.compactMap { remaining.removeValue(forKey: $0) }
    return saved + chronological.filter { remaining[$0.id] != nil }
}

func reorderPhrases(_ phrases: [SongPhrase], from: Int, to: Int) -> [SongPhrase] {
    guard phrases.indices.contains(from), phrases.indices.contains(to), from != to else { return phrases }
    var result = phrases
    let moved = result.remove(at: from)
    result.insert(moved, at: to)
    let origin = phrases.flatMap(\.notes).map(\.beat).min() ?? 0
    var cursor = origin
    for p in result.indices {
        guard !result[p].notes.isEmpty else { continue }
        let firstBeat = result[p].notes.map(\.beat).min() ?? 0
        for n in result[p].notes.indices {
            let rel = max(0, result[p].notes[n].beat - firstBeat)
            result[p].notes[n].beat = cursor + rel
        }
        let maxEnd = result[p].notes.map { $0.beat + $0.beats }.max() ?? cursor
        cursor = maxEnd + 0.5
    }
    return result
}

func moveSongNote(_ phrases: [SongPhrase], fromPhrase: Int, fromNote: Int, toPhrase: Int, toNote: Int) -> [SongPhrase] {
    guard phrases.indices.contains(fromPhrase), phrases[fromPhrase].notes.indices.contains(fromNote),
          phrases.indices.contains(toPhrase) else { return phrases }
    if fromPhrase != toPhrase && phrases[fromPhrase].notes.count <= 1 { return phrases }
    var result = phrases
    var origins: [Int: Double] = [:]
    for index in Set([fromPhrase, toPhrase]) {
        origins[index] = result[index].notes.map(\.beat).min() ?? 0
    }
    let moved = result[fromPhrase].notes.remove(at: fromNote)
    let clamped = max(0, min(result[toPhrase].notes.count, toNote))
    result[toPhrase].notes.insert(moved, at: clamped)
    for p in Set([fromPhrase, toPhrase]) {
        var cursor = origins[p] ?? 0
        for i in result[p].notes.indices {
            result[p].notes[i].beat = cursor
            cursor += result[p].notes[i].beats
        }
    }
    return result
}

func relatedSingingClips(_ clip: SingingClip, in clips: [SingingClip]) -> [SingingClip] {
    guard let group = clip.groupID else { return [clip] }
    return clips.filter { $0.groupID == group }
}

func sourceLabel(_ code: String) -> String {
    switch code {
    case "clip": "Clip"
    case "recording": "Recording"
    case "tts-phrase": "TTS phrase"
    case "tts-word": "TTS word"
    default: code
    }
}

func sourceSummary(_ sources: [String]) -> String {
    let order = ["recording", "clip", "tts-phrase", "tts-word"]
    var counts: [String: Int] = [:]
    for s in sources { counts[s, default: 0] += 1 }
    let parts = order.compactMap { key -> String? in
        guard let n = counts[key], n > 0 else { return nil }
        return "\(n) \(sourceLabel(key))"
    }
    return parts.isEmpty ? "" : "Sources: " + parts.joined(separator: " · ")
}

let rollZoomLevels: [Double] = [32, 48, 64, 96, 128, 160]

func snappedNoteBeats(_ current: Double, deltaPixels: Double, beatWidth: Double) -> Double {
    let step = max(1, beatWidth / 4)
    return max(0.25, (current * 4 + (deltaPixels / step).rounded()) / 4)
}

func rollZoomWidth(current: Double, step: Int) -> Double {
    let idx = rollZoomLevels.enumerated().min(by: { abs($0.element - current) < abs($1.element - current) })?.offset ?? 2
    let next = max(0, min(rollZoomLevels.count - 1, idx + step))
    return rollZoomLevels[next]
}

func clampedRollBeatWidth(_ width: Double) -> Double {
    min(160, max(32, width))
}

/// New, import and record commands belong to a set-up Narration workspace.
func narrationCommandsEnabled(ready: Bool, mode: AppMode) -> Bool {
    ready && mode == .narration
}

func projectDeletionAllowed(_ projectID: UUID, jobProjectID: UUID?, exporting: Bool) -> Bool {
    !exporting && jobProjectID != projectID
}

func songDeletionAllowed(singingBusy: Bool, exporting: Bool) -> Bool {
    !singingBusy && !exporting
}

/// What the "joined" player key was made from.
struct JoinedAudio {
    let projectID: UUID
    let chapterIDs: Set<UUID>
}

/// Whether the player holds audio from any of these chapters.
func narrationPlayback(_ key: String, joined: JoinedAudio?, uses chapterIDs: Set<UUID>) -> Bool {
    if key == "joined" { return joined.map { !$0.chapterIDs.isDisjoint(with: chapterIDs) } ?? false }
    return chapterIDs.contains { key.hasPrefix("\($0)-") }
}

/// Removing a chapter that isn't in the playing audio doesn't count as a change to it.
func playingEditionsChanged(from old: [String: [Chapter]], to new: [String: [Chapter]], playing: Set<UUID>) -> Bool {
    let remaining = Set(new.values.flatMap { $0 }.map(\.id))
    return old.mapValues { $0.filter { remaining.contains($0.id) || playing.contains($0.id) } } != new
}

func songPlaybackUses(_ key: String, songID: UUID) -> Bool {
    let prefixes = ["sing-mix-", "sing-vocal-", "roll-mix-", "roll-backing-", "melody-tone-", "backing-"]
    return prefixes.contains { key == "\($0)\(songID)" } || key == "backing-\(songID)-original"
}

enum SingingArea: String, Hashable {
    case clips, backing, melody
}

struct GuidedSyllableItem: Identifiable, Hashable {
    let id = UUID()
    let lyric: String
    let midi: Int?
    let hint: String

    /// The sound to keep going while the note lasts, such as "d — ohhh" for "do".
    var hold: String {
        let solfege = ["do": "d — ohhh", "re": "r — ehhh", "mi": "m — eeee", "fa": "f — ahhh",
                       "so": "s — ohhh", "la": "l — ahhh", "ti": "t — eeee"]
        if let spelled = solfege[lyric.lowercased()] { return spelled }
        let vowels = "aeiouyаеиоуыэюяё"
        guard let at = lyric.firstIndex(where: { vowels.contains($0.lowercased()) }) else { return lyric + lyric.suffix(1) + lyric.suffix(1) }
        return String(lyric[...at]) + String(repeating: String(lyric[at]), count: 3) + String(lyric[lyric.index(after: at)...])
    }
}

enum GuidedPackKind: String, CaseIterable, Identifiable {
    case solfege, essentials, russian, vowels, profile, songMissing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .solfege: "Solfege (do–ti)"
        case .essentials: "Common English syllables"
        case .russian: "Common Russian syllables"
        case .vowels: "Core vowels"
        case .profile: "Singer profile"
        case .songMissing: "Song's missing syllables"
        }
    }
}

func guidedSyllableItems(kind: GuidedPackKind, song: SongProject, existingClips: [SingingClip]) -> [GuidedSyllableItem] {
    switch kind {
    case .solfege:
        return [
            GuidedSyllableItem(lyric: "do", midi: 60, hint: "Hold a clear open “oh” on C4"),
            GuidedSyllableItem(lyric: "re", midi: 62, hint: "Soft “r” into steady “eh” on D4"),
            GuidedSyllableItem(lyric: "mi", midi: 64, hint: "Gentle “m” into bright “ee” on E4"),
            GuidedSyllableItem(lyric: "fa", midi: 65, hint: "Light “f” into open “ah” on F4"),
            GuidedSyllableItem(lyric: "so", midi: 67, hint: "Clean “s” into round “oh” on G4"),
            GuidedSyllableItem(lyric: "la", midi: 69, hint: "Easy “l” into steady “ah” on A4"),
            GuidedSyllableItem(lyric: "ti", midi: 71, hint: "Crisp “t” into bright “ee” on B4"),
        ]
    case .essentials:
        return """
        the a I you me my we be so no go oh yeah love to and in it is on of up all your for that this can
        will now down one way day night time heart know see just like don't light new here there ev ry ing er ly
        na la da ba ma ha wa ya
        """.split(whereSeparator: \.isWhitespace).map {
            GuidedSyllableItem(lyric: String($0), midi: 60, hint: "Say “\($0)” as it sounds in a song, on one comfortable note")
        }
    case .russian:
        return "я ты мы он не на но да до по то те ты ме ня бе ве ла ли лю ра ре ро ка ко ни ой ай ей ё ю"
            .split(separator: " ").reduce(into: [String]()) { if !$0.contains(String($1)) { $0.append(String($1)) } }
            .map { GuidedSyllableItem(lyric: $0, midi: 60, hint: "Пропойте «\($0)» на одной удобной ноте") }
    case .vowels:
        return [
            GuidedSyllableItem(lyric: "ah", midi: nil, hint: "Open, relaxed “ah” (as in father)"),
            GuidedSyllableItem(lyric: "eh", midi: nil, hint: "Clear “eh” (as in bed)"),
            GuidedSyllableItem(lyric: "ee", midi: nil, hint: "Bright steady “ee” (as in see)"),
            GuidedSyllableItem(lyric: "oh", midi: nil, hint: "Round “oh” (as in go)"),
            GuidedSyllableItem(lyric: "oo", midi: nil, hint: "Smooth “oo” (as in moon)"),
            GuidedSyllableItem(lyric: "la", midi: nil, hint: "Light “l” into open “ah”"),
            GuidedSyllableItem(lyric: "na", midi: nil, hint: "Soft “n” into open “ah”"),
            GuidedSyllableItem(lyric: "mm", midi: nil, hint: "Steady nasal hum “mm”"),
        ]
    case .profile:
        return Array(guidedSyllableItems(kind: .vowels, song: song, existingClips: []).prefix(5))
    case .songMissing:
        let existing = Set(existingClips.map { $0.lyric.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var seen = Set<String>()
        var items: [GuidedSyllableItem] = []
        for note in song.phrases.flatMap(\.notes) {
            let clean = note.lyric.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let key = clean.lowercased()
            guard !existing.contains(key), !seen.contains(key) else { continue }
            seen.insert(key)
            items.append(GuidedSyllableItem(lyric: clean, midi: note.midi, hint: "Suggested pitch \(midiName(note.midi)) from your song"))
        }
        return items
    }
}

func missingSongClips(song: SongProject, singerID: UUID?, clips: [SingingClip]) -> [String] {
    var seen = Set<String>()
    let available = Set(clips.filter { $0.singerID == singerID }.map { $0.lyric.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    return song.phrases.filter { ($0.voiceClipID ?? song.defaultClipID) == singerID }.flatMap(\.notes).compactMap { note in
        let text = note.lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = text.lowercased()
        guard !text.isEmpty, !available.contains(key), seen.insert(key).inserted else { return nil }
        return text
    }
}

func riskySyllables(song: SongProject, clips: [SingingClip]) -> [String] {
    let vowels = CharacterSet(charactersIn: "aeiouyаеиоуыэюяёAEIOUYАЕИОУЫЭЮЯЁ")
    var seen = Set<String>()
    return song.phrases.flatMap { phrase -> [String] in
        let singer = phrase.voiceClipID ?? song.defaultClipID
        return phrase.notes.compactMap { note in
            let text = note.lyric.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.rangeOfCharacter(from: vowels) == nil,
                  text.rangeOfCharacter(from: .letters) != nil,
                  !clips.contains(where: { $0.singerID == singer && $0.lyric.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(text) == .orderedSame }),
                  seen.insert(text.lowercased()).inserted else { return nil }
            return text
        }
    }
}

func songRenderFingerprint(_ song: SongProject) -> Int {
    var hasher = Hasher()
    hasher.combine(song.useSungVowels ?? false)
    hasher.combine(song.preferPhrases ?? false)
    hasher.combine(song.bpm)
    hasher.combine(song.beatGrid)
    hasher.combine(song.offset)
    hasher.combine(song.backingFile)
    hasher.combine(song.backingStart)
    hasher.combine(song.backingEnd)
    hasher.combine(song.backingGain)
    hasher.combine(song.vocalGain)
    hasher.combine(song.defaultClipID)
    hasher.combine(song.lyrics)
    hasher.combine(song.phrases)
    return hasher.finalize()
}

func jsonBackupURL(for url: URL) -> URL {
    url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".backup")
}

func writeJSONWithBackup(_ data: Data, to url: URL) throws {
    let files = FileManager.default
    if files.fileExists(atPath: url.path), let existing = try? Data(contentsOf: url), !existing.isEmpty {
        try? existing.write(to: jsonBackupURL(for: url), options: .atomic)
    }
    try data.write(to: url, options: .atomic)
}

func loadJSONWithRecovery<T: Decodable>(_ type: T.Type, from url: URL, quarantineDir: URL) -> (value: T?, notice: String?) {
    if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode(type, from: data) {
        return (decoded, nil)
    }
    let files = FileManager.default
    try? files.createDirectory(at: quarantineDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let stamp = Int64(Date().timeIntervalSince1970 * 1000)
    let stem = url.deletingPathExtension().lastPathComponent
    let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
    let corruptCopy = quarantineDir.appending(path: "\(stem)-corrupt-\(stamp).\(ext)")
    if files.fileExists(atPath: url.path) {
        try? files.moveItem(at: url, to: corruptCopy)
    }
    let backup = jsonBackupURL(for: url)
    if let bData = try? Data(contentsOf: backup), let decoded = try? JSONDecoder().decode(type, from: bData) {
        try? bData.write(to: url, options: .atomic)
        return (decoded, "Recovered \(url.lastPathComponent) from backup. The unreadable copy was saved in Corrupt/.")
    }
    return (nil, "Couldn't read \(url.lastPathComponent). The unreadable copy was saved in Corrupt/.")
}

/// Octave shifts that keep every note within MIDI 40...81. Returns [] if there
/// are no notes or any original pitch is already outside that range.
func safeOctaves(_ notes: [SongNote]) -> [Int] {
    let range = 40...81
    // Checking the originals first also keeps the addition below from overflowing.
    guard !notes.isEmpty, notes.allSatisfy({ range.contains($0.midi) }) else { return [] }
    return [0, -1, 1, -2, 2, -3, 3].filter { octave in
        notes.allSatisfy { range.contains($0.midi + octave * 12) }
    }
}

struct SongNote: Codable, Identifiable, Hashable {
    var id = UUID()
    var beat: Double = 0
    var beats: Double = 1
    var midi: Int = 60
    var lyric: String = ""
    var userEdited: Bool? = nil
}

struct SongPhrase: Codable, Identifiable, Hashable {
    var id = UUID()
    var voiceClipID: UUID?
    var lyrics: String? = nil
    var notes: [SongNote] = [SongNote()]
}

/// Shift only the proposed replacement. Reject the entire edit if any note falls outside the renderer.
func shiftedMelody(_ phrases: [SongPhrase], target: UUID?, octaves: Int) -> [SongPhrase]? {
    let indices = phrases.indices.filter { target == nil || phrases[$0].id == target }
    guard target == nil || indices.count == 1,
          safeOctaves(indices.flatMap { phrases[$0].notes }).contains(octaves) else { return nil }
    var result = phrases
    for i in indices {
        for j in result[i].notes.indices {
            result[i].notes[j].midi += 12 * octaves
        }
    }
    return result
}

/// Move only onsets near a half beat. Fixed ends protect the next phrase and the backing trim.
func adjustedTake(_ phrases: [SongPhrase], song: SongProject, target: UUID?,
                  key: String?, snapBeats: Bool) -> [SongPhrase]? {
    guard key != nil || snapBeats else { return phrases }
    var result = phrases
    var previousEnd = 0.0
    for (i, phrase) in phrases.enumerated() {
        for (j, note) in phrase.notes.enumerated() {
            let end = note.beat + note.beats
            guard note.beat.isFinite, note.beat >= 0, end.isFinite, end > note.beat else { return nil }
            let earliest = previousEnd
            previousEnd = max(previousEnd, end)
            guard target == nil || phrase.id == target else { continue }
            if let key {
                guard let pitch = snappedPitch(note.midi, key: key) else { return nil }
                result[i].notes[j].midi = pitch
            }
            guard snapBeats else { continue }
            let candidate = (note.beat * 2).rounded() / 2
            guard candidate.isFinite, candidate >= earliest, candidate != note.beat else { continue }
            let start = song.seconds(at: candidate)
            let duration = song.seconds(at: end) - start
            guard abs(start - song.seconds(at: note.beat)) <= 0.060000001,
                  (0.1...12.0).contains(duration), song.offset + start >= 0 else { continue }
            result[i].notes[j].beat = candidate
            result[i].notes[j].beats = end - candidate
        }
    }
    return result
}

/// Session-only. Never restore a snapshot over a subsequent edit or another song.
struct MelodyUndo {
    let before: SongProject
    let accepted: SongProject

    func restoration(for current: SongProject) -> SongProject? {
        guard current.id == before.id, current == accepted, before != accepted else { return nil }
        return before
    }
}

/// Cue times are seconds from the first audible frame of the trimmed backing.
struct HumGuide {
    struct Cue {
        let start, end: Double
        let phrase, number, count: Int
        let syllable: String
    }
    enum Step: Equatable {
        case wait(Int), hum(Int), finished, free
    }
    let cues: [Cue]
    let targeted: Bool

    init(song: SongProject, target: UUID?) {
        targeted = target != nil
        // New songs contain one empty editor note, not a guide melody.
        if target == nil, song.phrases.count == 1, song.phrases[0].notes.count == 1,
           let note = song.phrases[0].notes.first, note.lyric.isEmpty,
           note.userEdited != true, note.beat == 0, note.beats == 1, song.hummedLines != true {
            cues = []
            return
        }
        var result: [Cue] = []
        for (i, phrase) in song.phrases.enumerated() where target == nil || phrase.id == target {
            for (j, note) in phrase.notes.enumerated() {
                let start = song.offset + song.seconds(at: note.beat)
                let end = song.offset + song.seconds(at: note.beat + note.beats)
                guard start.isFinite, end.isFinite, end > start else { continue }
                let lyric = note.lyric.trimmingCharacters(in: .whitespacesAndNewlines)
                result.append(Cue(start: start, end: end, phrase: i+1, number: j+1,
                                  count: phrase.notes.count, syllable: lyric.isEmpty ? "Hum" : lyric))
            }
        }
        cues = result.sorted { $0.start < $1.start }
    }

    // Continue the opening beat interval backwards through the four clicks.
    static func countInBPM(_ song: SongProject) -> Double {
        let interval = song.seconds(at: 1) - song.seconds(at: 0)
        return (0.2...2.0).contains(interval) ? 60 / interval : song.bpm
    }

    func step(at seconds: Double) -> Step {
        guard !cues.isEmpty else { return .free }
        guard let i = cues.firstIndex(where: { seconds < $0.end }) else { return .finished }
        return seconds < cues[i].start ? .wait(i) : .hum(i)
    }

    func retry(notes: [SongNote], song: SongProject) -> String {
        guard let first = cues.first, let last = cues.last,
              let a = notes.first, let b = notes.last else {
            return "No usable line detected. Hum a clear note on each cue."
        }
        let start = song.offset + song.seconds(at: a.beat)
        let end = song.offset + song.seconds(at: b.beat + b.beats)
        let early = start < first.start
        let late = end > last.end
        let advice = early && late ? "Start later and finish earlier." :
            early ? "Wait for Hum now before starting." :
            late ? "Finish earlier, before the next phrase." : "Check the neighboring notes for overlap."
        return String(format: "Detected %.2f–%.2f s. Aim for %.2f–%.2f s. ", start, end, first.start, last.end) + advice
    }
}

/// Temporary edit buffer. The song is unchanged until the final confirmation.
struct HumDraft {
    let song: SongProject
    let target: UUID?
    let request: UUID
    let tuning: Int?
    var notes: [SongNote]

    var required: Int? {
        guard let phrase = song.phrases.first(where: { $0.id == target }),
              phrase.notes.contains(where: { !$0.lyric.isEmpty }) else { return nil }
        return phrase.notes.count
    }

    var issue: String? {
        guard !notes.isEmpty else { return "No notes yet. Try another take." }
        if let n = required, n != notes.count {
            let count = abs(notes.count - n)
            let action = notes.count > n ? "Remove" : "Add"
            return "\(action) \(count) more \(count == 1 ? "note" : "notes") to keep all \(n) syllables."
        }
        if let problem = hummedNotesProblem(notes, song: song) { return problem }
        if let target {
            do {
                _ = try replacingHummedLine(in: song.phrases, snapshot: song.phrases, target: target, with: notes)
            } catch HumLineError.crossesNeighbor {
                return HumGuide(song: song, target: target).retry(notes: notes, song: song)
            } catch { return "Check for overlapping notes or try another take." }
        } else if breathGroups(notes, song: song).isEmpty {
            return "Check for overlapping notes or try another take."
        }
        return nil
    }

    /// A quiet pitch preview, preserving rests without the initial backing lead-in.
    func previewSamples() -> [Float] {
        guard let first = notes.first, let last = notes.last else { return [] }
        let origin = song.seconds(at: first.beat)
        let duration = song.seconds(at: last.beat + last.beats) - origin
        guard duration > 0, duration <= 181 else { return [] }
        var pcm = [Float](repeating: 0, count: Int(ceil(duration * 16000)))
        for note in notes {
            let a = song.seconds(at: note.beat) - origin
            let b = song.seconds(at: note.beat + note.beats) - origin
            guard a >= 0, b <= duration, b > a, (40...81).contains(note.midi) else { return [] }
            let start = Int(a * 16000), end = Int(b * 16000)
            let step = 2 * Double.pi * 440 * pow(2, Double(note.midi - 69) / 12) / 16000
            for i in start..<end {
                let envelope = min(1.0, Double(min(i - start, end - i)) / 80)
                pcm[i] = Float(0.15 * envelope * sin(Double(i - start) * step))
            }
        }
        return pcm
    }

    /// Divide a sustained detection in elapsed time, preserving its endpoints.
    func splitBeat(_ i: Int) -> Double? {
        guard notes.indices.contains(i) else { return nil }
        let note = notes[i]
        let start = song.seconds(at: note.beat)
        let end = song.seconds(at: note.beat + note.beats)
        guard end - start >= 0.19999 else { return nil }
        let beat = song.beat(at: (start + end) / 2)
        return beat > note.beat && beat < note.beat + note.beats ? beat : nil
    }

    mutating func split(_ i: Int) {
        guard let beat = splitBeat(i) else { return }
        let note = notes[i]
        notes[i].beats = beat - note.beat
        notes.insert(SongNote(beat: beat, beats: note.beat + note.beats - beat, midi: note.midi), at: i+1)
    }

    /// Restore a missing cue at its original time only if its slot is clear.
    var availableCues: [SongNote] {
        guard let target, let phrase = song.phrases.first(where: { $0.id == target }) else { return [] }
        return phrase.notes.filter { cue in
            guard hummedNoteProblem(cue, number: 1, song: song) == nil else { return false }
            return !notes.contains { $0.beat < cue.beat + cue.beats - 1e-9 && cue.beat < $0.beat + $0.beats - 1e-9 }
        }
    }

    mutating func insertCue(_ id: UUID) {
        guard let cue = availableCues.first(where: { $0.id == id }) else { return }
        let note = SongNote(beat: cue.beat, beats: cue.beats, midi: cue.midi)
        notes.insert(note, at: notes.firstIndex { $0.beat > cue.beat } ?? notes.endIndex)
    }
}

/// Keeps a held final detection inside the trimmed backing while preserving its onset.
func clampHummedNotesToBacking(_ notes: [SongNote], song: SongProject) -> [SongNote] {
    let limit = (song.backingEnd ?? song.backingDuration) - song.backingStart
    let playableEnd = limit - song.offset
    guard limit.isFinite, limit > 0, playableEnd.isFinite else { return notes }
    let endBeat = song.beat(at: playableEnd)
    guard endBeat.isFinite else { return notes }
    return notes.map { note in
        guard note.beat.isFinite, note.beats.isFinite, note.beats > 0,
              song.seconds(at: note.beat) < playableEnd,
              song.seconds(at: note.beat + note.beats) > playableEnd,
              endBeat > note.beat else { return note }
        var clipped = note
        clipped.beats = endBeat - note.beat
        return clipped
    }
}

func noteStartsAtOrAfterBacking(_ note: SongNote, song: SongProject) -> Bool {
    let start = song.seconds(at: note.beat)
    return start.isFinite && (song.offset + start).isFinite && song.offset + start >= -0.00001
}

func hummedNoteProblem(_ note: SongNote, number: Int, song: SongProject) -> String? {
    guard note.beat.isFinite, note.beats.isFinite, note.beats > 0,
          (note.beat + note.beats).isFinite else {
        return "Note \(number) has invalid timing. Remove it or try another take."
    }
    guard note.beat >= 0 else {
        return "Note \(number) starts before beat zero. Remove it or try another take."
    }
    let start = song.seconds(at: note.beat)
    let end = song.seconds(at: note.beat + note.beats)
    let duration = end - start
    guard start.isFinite, end.isFinite, duration.isFinite, duration > 0 else {
        return "Note \(number) has invalid timing. Remove it or try another take."
    }
    guard noteStartsAtOrAfterBacking(note, song: song) else {
        return "Note \(number) starts before the backing. Cancel and adjust beat zero, or try another take."
    }
    guard (40...81).contains(note.midi) else {
        return "Note \(number) is outside E2–A5. Adjust its pitch or remove it."
    }
    guard duration >= 0.09999 else {
        return "Note \(number) is shorter than 0.1 seconds. Try another take with an earlier final note."
    }
    guard duration <= 12.00001 else {
        return "Note \(number) is longer than 12 seconds. Split it or try another take."
    }
    let limit = (song.backingEnd ?? song.backingDuration) - song.backingStart
    if limit.isFinite, limit > 0, song.offset + end > limit + 0.00001 {
        return "Note \(number) ends past the backing trim. Try another take ending sooner."
    }
    return nil
}

func hummedNotesProblem(_ notes: [SongNote], song: SongProject) -> String? {
    guard !notes.isEmpty else { return "No notes yet. Try another take." }
    for (index, note) in notes.enumerated() {
        if let problem = hummedNoteProblem(note, number: index + 1, song: song) { return problem }
    }
    return nil
}

enum HumLineError: Error, Equatable {
    case staleSnapshot, missingTarget, ambiguousTarget, emptyNotes, invalidNotes, overlappingNotes, crossesNeighbor, lyricCount
}

/// Replaces the notes of one hummed line. `notes` are in absolute song beats and in singing order.
/// `snapshot` is the phrases as they were when the redo began; any change since then rejects the take.
/// Phrase order is timeline order, so the line must fit between the phrases before it and those after it.
func replacingHummedLine(in current: [SongPhrase], snapshot: [SongPhrase], target: UUID, with notes: [SongNote]) throws -> [SongPhrase] {
    guard current == snapshot else { throw HumLineError.staleSnapshot }
    let matches = current.indices.filter { current[$0].id == target }
    guard let index = matches.first else { throw HumLineError.missingTarget }
    guard matches.count == 1 else { throw HumLineError.ambiguousTarget }
    guard !notes.isEmpty else { throw HumLineError.emptyNotes }

    var ids = Set(current.indices.filter { $0 != index }.flatMap { current[$0].notes.map(\.id) })
    guard notes.allSatisfy({ note in
        note.beat >= 0 && note.beats > 0 && (note.beat + note.beats).isFinite
            && (40...81).contains(note.midi) && ids.insert(note.id).inserted
    }) else { throw HumLineError.invalidNotes }

    let slack = 1e-9 // rounding in summed beat positions
    guard zip(notes, notes.dropFirst()).allSatisfy({ $1.beat >= $0.beat + $0.beats - slack }) else {
        throw HumLineError.overlappingNotes
    }
    let earliest = current[..<index].flatMap(\.notes).map { $0.beat + $0.beats }.max() ?? 0
    let latest = current[(index + 1)...].flatMap(\.notes).map(\.beat).min() ?? .infinity
    guard notes[0].beat >= earliest - slack, notes[notes.count - 1].beat + notes[notes.count - 1].beats <= latest + slack else {
        throw HumLineError.crossesNeighbor
    }

    var result = current
    result[index].notes = notes
    let previous = current[index].notes
    if previous.contains(where: { !$0.lyric.isEmpty }) {
        guard previous.count == notes.count else { throw HumLineError.lyricCount }
        for i in notes.indices { result[index].notes[i].lyric = previous[i].lyric }
    }
    return result
}

struct SeedVCConfig: Codable, Hashable {
    var directory = ""
    var pythonPath = ""
    var steps = 35
    var semiToneShift = 0
    var offlineOnly = true

    var isConfigured: Bool {
        guard !directory.isEmpty, !pythonPath.isEmpty else { return false }
        let fm = FileManager.default
        let inference = URL(fileURLWithPath: directory).appending(path: "inference.py")
        return fm.fileExists(atPath: inference.path) && fm.isExecutableFile(atPath: pythonPath)
    }
}

struct InstrumentalArea: Codable, Identifiable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double

    static func parse(_ data: Any?) -> [Self] {
        ((data as? [[Double]]) ?? []).compactMap { pair in
            guard pair.count == 2 else { return nil }
            return Self(start: pair[0], end: pair[1])
        }
    }
}

struct NeededClip: Identifiable {
    let id: String
    let singer: UUID
    let lyric: String
    let hint: String
    let midi: Int
    let number: Int
    let total: Int
}

/// Splits ordered notes where the silence between them lasts at least 0.35 seconds.
/// Returns an empty result if any note is malformed, out of order or overlapping.
func breathGroups(_ notes: [SongNote], song: SongProject) -> [[SongNote]] {
    var groups: [[SongNote]] = []
    var previousEnd: Double?
    for note in notes {
        let endBeat = note.beat + note.beats
        guard note.beat.isFinite, note.beats.isFinite, endBeat.isFinite,
              note.beat >= 0, note.beats > 0 else { return [] }
        let start = song.seconds(at: note.beat)
        let end = song.seconds(at: endBeat)
        guard start.isFinite, end.isFinite, end > start else { return [] }
        if let previousEnd {
            let gap = start - previousEnd
            // Allow for rounding error in touching notes and exact 0.35 s gaps.
            guard gap >= -0.00001 else { return [] }
            if gap >= 0.35 - 0.00001 {
                groups.append([note])
            } else {
                groups[groups.count - 1].append(note)
            }
        } else {
            groups.append([note])
        }
        previousEnd = end
    }
    return groups
}

/// Keep the worker's syllable labels, but never borrow timing from another line.
func fittedHum(_ song: SongProject, lines: [String], syllables: [[String]], target: Int?) -> [SongPhrase]? {
    let indices = target.map { [$0] } ?? Array(song.phrases.indices)
    guard !indices.isEmpty, indices.count == lines.count, lines.count == syllables.count else { return nil }
    var phrases = song.phrases
    for (row, index) in indices.enumerated() {
        guard phrases.indices.contains(index) else { return nil }
        var notes = phrases[index].notes
        let labels = syllables[row]
        guard !notes.isEmpty, !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty }),
              !breathGroups(notes, song: song).isEmpty else { return nil }
        // Allocate first so three syllables can share a 0.3 s note equally.
        if notes.count < labels.count {
            let durations = notes.map { song.seconds(at: $0.beat + $0.beats) - song.seconds(at: $0.beat) }
            var parts = Array(repeating: 1, count: notes.count)
            func nextDuration(_ i: Int) -> Double { durations[i] / Double(parts[i] + 1) }
            for _ in notes.count..<labels.count {
                guard let i = notes.indices.max(by: { nextDuration($0) < nextDuration($1) }),
                      nextDuration(i) >= 0.09999 else { return nil }
                parts[i] += 1
            }
            var divided: [SongNote] = []
            for (i, note) in notes.enumerated() {
                if parts[i] == 1 { divided.append(note); continue }
                let start = song.seconds(at: note.beat)
                var beat = note.beat
                for part in 1...parts[i] {
                    let end = part == parts[i] ? note.beat + note.beats
                        : song.beat(at: start + durations[i] * Double(part) / Double(parts[i]))
                    var segment = note
                    if part > 1 { segment.id = UUID() }
                    segment.beat = beat
                    segment.beats = end - beat
                    divided.append(segment)
                    beat = end
                }
            }
            notes = divided
        }
        for i in notes.indices {
            notes[i].lyric = labels[min(i, labels.count - 1)]
        }
        phrases[index].notes = notes
        phrases[index].lyrics = lines[row]
    }
    return phrases
}

struct SongProject: Codable, Identifiable, Hashable {
    var scoreWarning: String? {
        let song = self
        if song.bpm < 30 || song.bpm > 300 { return "Tempo must be between 30 and 300 BPM." }
        var prevEnd = 0.0
        let hasAny = song.phrases.flatMap(\.notes).isEmpty == false
        if !hasAny { return "Add at least one note." }
        for phrase in song.phrases {
            for note in phrase.notes {
                if note.lyric.trimmingCharacters(in: .whitespaces).isEmpty {
                    return "Each note needs a lyric syllable."
                }
                let start = song.offset + seconds(at: note.beat)
                let dur = seconds(at: note.beat + note.beats) - seconds(at: note.beat)
                if dur < 0.09999 || dur > 12.00001 { return "“\(note.lyric)” needs a length of 0.1–12 seconds. Use Fit timing." }
                if start < prevEnd - 0.00001 { return "“\(note.lyric)” starts too early at beat \(note.beat). Use Fit timing." }
                prevEnd = start + dur
                let available = (song.backingEnd ?? song.backingDuration) - song.backingStart
                if available > 0 && prevEnd > available + 0.00001 {
                    return String(format: "“%@” ends %.2f s past the trim. Extend the track or use Fit timing.", note.lyric, prevEnd - available)
                }
            }
        }
        return nil
    }

    var id = UUID()
    var title = ""
    var bpm: Double = 90
    var beatGrid: [Double]?

    func seconds(at beat: Double) -> Double {
        guard let grid = beatGrid, grid.count >= 2 else { return beat * 60 / max(30, bpm) }
        let i = Int(max(0, min(Double(grid.count - 2), beat.rounded(.down))))
        return grid[i] + (beat - Double(i)) * (grid[i+1] - grid[i])
    }

    func beat(at seconds: Double) -> Double {
        guard let grid = beatGrid, grid.count >= 2 else { return seconds * max(30, bpm) / 60 }
        var low = 0, high = grid.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if grid[mid] <= seconds { low = mid } else { high = mid }
        }
        return Double(low) + (seconds - grid[low]) / (grid[high] - grid[low])
    }

    static func validGrid(_ value: Any?) -> [Double]? {
        guard let grid = value as? [Double], grid.count >= 2, grid.first == 0,
              grid.allSatisfy({ $0.isFinite }), zip(grid, grid.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        return grid
    }

    var offset: Double = 0
    var instrumentals: [InstrumentalArea]?
    var useSungVowels: Bool?
    var preferPhrases: Bool?
    var backingFile: String?
    var backingName: String?
    var backingDuration: Double = 0
    var backingStart: Double = 0
    var backingEnd: Double?
    var backingGain: Double = 0.7
    var vocalGain: Double = 1.0
    var defaultClipID: UUID?
    var lyrics: String?
    var keyName: String? = nil
    var chordsText: String? = nil
    var melodyVariation: Int? = nil
    var fittedLyrics: String?
    var hummedLines: Bool?
    var suggestedPitch: Int?
    var phrases: [SongPhrase] = [SongPhrase()]
    var lastVocalPath: String?
    var lastMixPath: String?
    var lastDuration: Double = 0
    var lastNoteSources: [String]? = nil
    var seedVCGuidePath: String? = nil
    var created = Date()

    var displayTitle: String { title.isEmpty ? "Untitled song" : title }
}

enum SingingSheet: Identifiable {
    case recordClip, importClip(URL), editClip(SingingClip), guidedPack
    var id: String {
        switch self {
        case .recordClip: "recordClip"
        case .importClip(let url): "import-\(url.path)"
        case .editClip(let clip): "clip-\(clip.id.uuidString)"
        case .guidedPack: "guidedPack"
        }
    }
}

enum Scope { case chapter, project }

/// Preview and generate state, shared by the expanded and collapsed narration inspector.
struct NarrationActions {
    let wholeProject: Bool
    let selected: String
    let chapterPassages: [Passage]
    let scopePassages: [Passage]
    let complete: Bool
    /// A generation job or an export is running.
    let busy: Bool

    var scope: Scope { wholeProject ? .project : .chapter }
    var previewText: String { selected.isEmpty ? chapterPassages.first?.text ?? "" : selected }
    var previewLabel: String { selected.isEmpty ? "Preview passage" : "Preview selection" }
    var previewDisabled: Bool { previewText.isEmpty || busy }
    var primaryLabel: String {
        let noun = wholeProject ? "project" : "chapter"
        if complete { return "Play \(noun)" }
        return scopePassages.contains { $0.file != nil } ? "Finish \(noun)" : "Generate \(noun)"
    }
    var primarySymbol: String { complete ? "play.fill" : "waveform" }
    var primaryDisabled: Bool { scopePassages.isEmpty || busy }
    /// Says which passages would play with something other than the current settings.
    var outdated: Int { scopePassages.filter(\.outdated).count }
    var outdatedNote: String? {
        switch outdated {
        case 0: nil
        case 1: "1 passage uses a take from earlier settings."
        default: "\(outdated) passages use takes from earlier settings."
        }
    }
    var updateDisabled: Bool { outdated == 0 || busy }
}

/// Whether Render mix is available in either form of the singing inspector.
func canRenderMix(busy: Bool, exporting: Bool, hasBacking: Bool, hasClips: Bool, hasVoices: Bool) -> Bool {
    !busy && !exporting && hasBacking && (hasClips || hasVoices)
}

enum VoiceSheet: Identifiable {
    case record, file(URL), details(Voice)
    var id: String {
        switch self {
        case .record: "record"
        case .file(let url): url.path
        case .details(let voice): voice.id.uuidString
        }
    }
}

struct Passage: Identifiable, Hashable {
    var gap: Double = 0
    var id: Int
    var text: String
    var occurrence: Int
    var file: String?
    var seconds: Double?
    /// The file was made with the current voice and settings.
    var current = true
    /// The file is an older reading that was picked on purpose.
    var pinned = false
    /// Names of the saved takes made with the current voice and settings.
    var currentTakes: [String] = []
    /// Every saved reading of this text that still exists.
    var readings: [Reading] = []

    /// Plays an earlier reading only because the current settings don't have one yet.
    var outdated: Bool { file != nil && !current && !pinned }
    var readingIndex: Int? {
        guard let file else { return nil }
        let name = URL(fileURLWithPath: file).lastPathComponent
        return readings.firstIndex { $0.file == name }
    }
}

/// Turns a plan into passages. Lists the readings it reports in the project and fills in the last one used
/// where the current settings have none.
func readPlan(_ items: [[String: Any]], for chapter: Chapter, in project: inout Project,
              search: [(Delivery, UUID)] = [], cache: URL) -> [Passage] {
    func reading(_ item: [String: Any], _ delivery: Delivery, _ voiceID: UUID) -> Reading? {
        guard let file = item["file"] as? String, let take = item["take"] as? Int,
              let seconds = item["seconds"] as? Double else { return nil }
        return Reading(file: file, delivery: delivery, voiceID: voiceID, take: take, seconds: seconds)
    }
    var exists: [String: Bool] = [:]
    func saved(_ file: String) -> Bool {
        if let known = exists[file] { return known }
        let found = FileManager.default.fileExists(atPath: cache.appending(path: file).path)
        exists[file] = found
        return found
    }
    let drafts = items.enumerated().map { i, item -> (Passage, UUID?) in
        var passage = Passage(gap: item["gap"] as? Double ?? 0, id: i, text: item["text"] as? String ?? "",
                              occurrence: item["occurrence"] as? Int ?? 0,
                              file: item["file"] as? String, seconds: item["seconds"] as? Double)
        let voiceID = chapter.assignment(for: passage)?.voiceID ?? project.voiceID
        let found = (item["found"] as? [[String: Any]] ?? []).compactMap { entry -> Reading? in
            guard let j = entry["search"] as? Int, search.indices.contains(j) else { return nil }
            return reading(entry, search[j].0, search[j].1)
        }
        let takes = item["takes"] as? [[String: Any]] ?? []
        let current = voiceID.map { voiceID in takes.compactMap { reading($0, project.delivery, voiceID) } } ?? []
        // The first entry for a file names its voice, so this passage's voice goes first.
        project.record(found.filter { $0.voiceID == voiceID } + current + found.filter { $0.voiceID != voiceID },
                       for: passage.text)
        passage.currentTakes = current.map(\.file)
        passage.current = item["current"] as? Bool ?? true
        if let file = passage.file {
            let name = URL(fileURLWithPath: file).lastPathComponent
            passage.pinned = !passage.current && project.pin(for: passage, in: chapter) == name
            // An assigned passage also holds on to an earlier reading in its own voice.
            let kept = chapter.assignment(for: passage) != nil
                && project.readings?[project.readingKey(passage.text)]?.first { $0.file == name }?.voiceID == voiceID
            if passage.current || kept { project.remember(name, for: passage, in: chapter, voiceID: voiceID) }
        }
        return (passage, voiceID)
    }
    // Fill in after every line is recorded, so repeated lines see the same list.
    return drafts.map { passage, voiceID in
        var passage = passage
        passage.readings = (project.readings?[project.readingKey(passage.text)] ?? []).filter { saved($0.file) }
        if passage.file == nil {
            let last = project.fallback(for: passage.text, occurrence: passage.occurrence, in: chapter, voiceID: voiceID)
            if let reading = passage.readings.first(where: { $0.file == last })
                ?? passage.readings.last(where: { $0.voiceID == voiceID }) ?? passage.readings.last {
                passage.file = cache.appending(path: reading.file).path
                passage.seconds = reading.seconds
                passage.current = false
                // Playback and export ask for the remembered one.
                if reading.voiceID == voiceID || reading.file != last {
                    project.remember(reading.file, for: passage, in: chapter, voiceID: voiceID)
                }
            }
        }
        return passage
    }
}

struct Job {
    var projectID: UUID
    var title: String
    var total: Int
    var finished = 0
    var reading: String?
    var loading = false
    var stopping = false
}

let languages: [(code: String, name: String)] = [
    ("en", "English"), ("ru", "Russian"), ("de", "German"), ("fr", "French"),
    ("es", "Spanish"), ("it", "Italian"), ("pt", "Portuguese"),
]

@MainActor
final class Store: ObservableObject {
    @Published var root: URL?
    @Published var ready = false
    @Published var voices: [Voice] = []
    @Published var projects: [Project] = [] { didSet { projectsChanged(from: oldValue) } }
    @Published var currentID: UUID? { didSet { UserDefaults.standard.set(currentID?.uuidString, forKey: "project"); planCurrent() } }
    @Published var passages: [UUID: [Passage]] = [:]
    @Published var saving = false
    @Published var selected = ""
    var selectionPrefix = ""
    @Published var job: Job?
    @Published var exporting = false
    @Published var problem: String?
    @Published var sheet: VoiceSheet?
    @Published var setupRunning = false
    @Published var setupLog = ""
    // Singing workspace state
    @Published var singingClips: [SingingClip] = []
    @Published var singingSingers: [SingerProfile] = []
    @Published var songs: [SongProject] = [] { didSet { songsChanged(from: oldValue) } }
    @Published var currentSongID: UUID? { didSet { UserDefaults.standard.set(currentSongID?.uuidString, forKey: "song") } }
    @Published var singingSheet: SingingSheet?
    /// Set before opening the guided sheet to record a particular singer's missing syllables.
    var guidedRequest: (pack: GuidedPackKind, singer: UUID?)?
    @Published var neededClip: NeededClip?
    @Published var singingBusy = false
    @Published var singingProgress: Double?
    @Published var singingProgressMessage = ""
    @Published var singingStopping = false
    @Published var seedVCRefining = false
    @Published var seedVC = SeedVCConfig() { didSet { saveSeedVCConfig() } }
    var clipSelectionFocused = false
    @Published var activeSingingArea: SingingArea = .melody
    @Published var selectedClipID: UUID? = nil
    @Published var sequentialClipPlayback = false
    @Published var melodyPlayhead: Double = 0
    @Published var lastRenderedSongFingerprint: [UUID: Int] = [:]

    let engine = Engine()
    let player = Player()
    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var songSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var planTasks: [UUID: Task<Void, Never>] = [:]
    private var planNumber: [UUID: Int] = [:]
    private var planned: [UUID: Int] = [:]
    private var passageText: [UUID: String] = [:]
    private var searchedChapters: Set<String> = []
    /// Only the newest request to listen may put its audio in the player.
    private var listenNumber = 0
    private var joinedAudio: JoinedAudio?
    private var loadingFromDisk = false
    private var activity: NSObjectProtocol?

    private var library: URL { root!.appending(path: "Narrator Library") }
    private var voicesFolder: URL { library.appending(path: "Voices") }
    private var projectsFolder: URL { library.appending(path: "Projects") }
    private var singingFolder: URL { library.appending(path: "Singing") }
    private var singingClipsFolder: URL { singingFolder.appending(path: "Clips") }
    private var singingSongsFolder: URL { singingFolder.appending(path: "Songs") }
    private var singingBackingFolder: URL { singingFolder.appending(path: "Backing") }
    private var singingTakesFolder: URL { singingFolder.appending(path: "Takes") }
    private var corruptFolder: URL { library.appending(path: "Corrupt") }
    var cache: URL { root!.appending(path: "Cache") }

    init() {
        let data = URL.applicationSupportDirectory.appending(path: "EdKest Narrator")
        open(data)
        player.onFinish = { [weak self] finishedKey in
            guard let self, self.sequentialClipPlayback, finishedKey.hasPrefix("clip-") else { return }
            let ordered = self.orderedClipsForPlayback()
            let idStr = String(finishedKey.dropFirst(5))
            guard let idx = ordered.firstIndex(where: { $0.id.uuidString == idStr }) else {
                self.sequentialClipPlayback = false
                return
            }
            let nextIdx = idx + 1
            if ordered.indices.contains(nextIdx) {
                self.playClip(ordered[nextIdx], sequential: true)
            } else {
                self.sequentialClipPlayback = false
            }
        }
    }

    private func open(_ url: URL) {
        root = url
        let files = FileManager.default
        let firstRun = !files.fileExists(atPath: projectsFolder.path)
        for folder in [url, voicesFolder, projectsFolder, cache,
                       singingClipsFolder, singingSongsFolder, singingBackingFolder, singingTakesFolder] {
            try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        loadingFromDisk = true
        if let saved = UserDefaults.standard.data(forKey: "seedVCConfig"),
           let decoded = try? JSONDecoder().decode(SeedVCConfig.self, from: saved) {
            seedVC = decoded
        }
        var notices: [String] = []
        voices = contents(voicesFolder).compactMap { folder in
            let url = folder.appending(path: "voice.json")
            guard files.fileExists(atPath: url.path) else { return nil }
            let res = loadJSONWithRecovery(Voice.self, from: url, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            return res.value
        }.sorted { $0.created < $1.created }
        projects = contents(projectsFolder).filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".backup.json") }.compactMap { url in
            let res = loadJSONWithRecovery(Project.self, from: url, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            return res.value
        }.sorted { $0.created < $1.created }
        singingClips = contents(singingClipsFolder).compactMap { folder in
            let url = folder.appending(path: "clip.json")
            guard files.fileExists(atPath: url.path) else { return nil }
            let res = loadJSONWithRecovery(SingingClip.self, from: url, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            return res.value
        }
        var clipOrder: [UUID] = []
        let clipOrderURL = singingFolder.appending(path: "ClipOrder.json")
        if files.fileExists(atPath: clipOrderURL.path) {
            let res = loadJSONWithRecovery([UUID].self, from: clipOrderURL, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            clipOrder = res.value ?? []
        }
        singingClips = orderedSingingClips(singingClips, savedIDs: clipOrder)
        let singersURL = singingFolder.appending(path: "Singers.json")
        if files.fileExists(atPath: singersURL.path) {
            let res = loadJSONWithRecovery([SingerProfile].self, from: singersURL, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            singingSingers = (res.value ?? []).filter { p in !voices.contains(where: { $0.id == p.id }) }
        }
        songs = contents(singingSongsFolder).filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".backup.json") }.compactMap { url in
            let res = loadJSONWithRecovery(SongProject.self, from: url, quarantineDir: corruptFolder)
            if let msg = res.notice { notices.append(msg) }
            return res.value
        }.sorted { $0.created < $1.created }
        loadingFromDisk = false
        if firstRun {
            addEarlierScripts()
        }
        if projects.isEmpty { newProject() }
        if songs.isEmpty { newSong() }
        let last = UserDefaults.standard.string(forKey: "project").flatMap(UUID.init)
        currentID = projects.first { $0.id == last }?.id ?? projects.first?.id
        let lastSong = UserDefaults.standard.string(forKey: "song").flatMap(UUID.init)
        currentSongID = songs.first { $0.id == lastSong }?.id ?? songs.first?.id
        if !notices.isEmpty {
            problem = notices.joined(separator: "\n")
        }
        checkReady()
    }

    /// Scripts from the first version of this app become one-chapter projects.
    private func addEarlierScripts() {
        for script in contents(library.appending(path: "Scripts")).filter({ $0.pathExtension == "json" })
            .compactMap({ decode(Script.self, $0) }).sorted(by: { $0.created < $1.created }) {
            let chapter = Chapter(text: script.text)
            projects.append(Project(
                title: script.title, language: script.language, editions: [script.language: [chapter]],
                chapterID: chapter.id, voiceID: script.voiceID, delivery: script.delivery, speed: script.speed,
                pauses: script.pauses, ending: script.ending, author: script.author, cover: script.cover,
                takes: script.takes, takeCount: script.takeCount, created: script.created))
        }
    }

    private func readText(_ url: URL) -> String? {
        guard var text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func contents(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    }

    private func decode<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try writeJSONWithBackup(encoder.encode(value), to: url) }
        catch { problem = "Couldn't save. \(error.localizedDescription)" }
    }

    // MARK: Setup

    func checkReady() {
        guard let root else { return }
        let wanted = try? Data(contentsOf: Bundle.main.resourceURL!.appending(path: "requirements.txt"))
        let installed = try? Data(contentsOf: root.appending(path: "Runtime/.ready"))
        let python = FileManager.default.isExecutableFile(atPath: root.appending(path: "Runtime/bin/python").path)
        ready = python && wanted != nil && wanted == installed
        if ready {
            engine.root = root
            planCurrent(force: true)
        }
    }

    /// Use the same runtime as the other clients.
    func runSetup() {
        guard let root, !setupRunning else { return }
        setupRunning = true
        setupLog = ""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [Bundle.main.resourceURL!.appending(path: "setup.zsh").path]
        process.currentDirectoryURL = root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            if text.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor in self.setupLog = String((self.setupLog + text).suffix(4000)) }
        }
        process.terminationHandler = { finished in
            Task { @MainActor in
                self.setupRunning = false
                self.checkReady()
                if !self.ready {
                    self.problem = "Setup stopped with code \(finished.terminationStatus). The log shows why."
                }
            }
        }
        do { try process.run() } catch {
            setupRunning = false
            problem = error.localizedDescription
        }
    }

    // MARK: Voices

    func voice(_ id: UUID?) -> Voice? { voices.first { $0.id == id } }
    func audio(of voice: Voice) -> URL { voicesFolder.appending(path: "\(voice.id)/\(voice.file)") }

    @discardableResult
    func addVoice(id: UUID = UUID(), name: String, text: String, from source: URL, trimStart: Double? = nil, trimEnd: Double? = nil) -> Voice? {
        let shouldTrim = (trimStart != nil && trimEnd != nil)
        let ext = shouldTrim ? "wav" : source.pathExtension.lowercased()
        let voice = Voice(id: id,
                          name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                          text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                          file: "recording." + (ext.isEmpty ? "wav" : ext))
        do {
            let folder = voicesFolder.appending(path: voice.id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: voice.file)
            if let s = trimStart, let e = trimEnd {
                try trimAudio(from: source, start: s, end: e, to: target)
            } else {
                try FileManager.default.copyItem(at: source, to: target)
            }
        } catch {
            problem = "Couldn't keep the recording. \(error.localizedDescription)"
            return nil
        }
        encode(voice, to: voicesFolder.appending(path: "\(voice.id)/voice.json"))
        voices.append(voice)
        // A project with no voice yet picks up the new one.
        for i in projects.indices where self.voice(projects[i].voiceID) == nil { projects[i].voiceID = voice.id }
        return voice
    }

    func replaceVoiceAudio(of voice: Voice, trimStart: Double, trimEnd: Double) -> Voice? {
        guard let i = voices.firstIndex(where: { $0.id == voice.id }) else { return nil }
        let source = audio(of: voices[i])
        let updatedFile = "recording.wav"
        let folder = voicesFolder.appending(path: voice.id.uuidString)
        let target = folder.appending(path: updatedFile)
        let temp = folder.appending(path: ".replace-\(UUID().uuidString).wav")
        do {
            try trimAudio(from: source, start: trimStart, end: trimEnd, to: temp)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: temp, to: target)
            if voices[i].file != updatedFile {
                try? FileManager.default.removeItem(at: source)
            }
            var updated = voice
            updated.file = updatedFile
            voices[i] = updated
            encode(updated, to: folder.appending(path: "voice.json"))
            planCurrent(force: true)
            return updated
        } catch {
            try? FileManager.default.removeItem(at: temp)
            problem = "Couldn't trim the voice sample. \(error.localizedDescription)"
            return nil
        }
    }

    func update(_ voice: Voice) {
        guard let i = voices.firstIndex(where: { $0.id == voice.id }), voices[i] != voice else { return }
        voices[i] = voice
        encode(voice, to: voicesFolder.appending(path: "\(voice.id)/voice.json"))
        planCurrent()
    }

    func delete(_ voice: Voice) {
        do {
            try FileManager.default.trashItem(at: voicesFolder.appending(path: voice.id.uuidString), resultingItemURL: nil)
        } catch { problem = error.localizedDescription; return }
        voices.removeAll { $0.id == voice.id }
        clearSinger(voice.id)
        for i in projects.indices where projects[i].voiceID == voice.id { projects[i].voiceID = voices.first?.id }
        for i in projects.indices {
            for language in projects[i].editions.keys {
                guard var chapters = projects[i].editions[language] else { continue }
                for j in chapters.indices {
                    chapters[j].assignments?.removeAll { $0.voiceID == voice.id }
                }
                projects[i].editions[language] = chapters
            }
        }
    }

    // MARK: Projects

    var current: Project {
        get { projects.first { $0.id == currentID } ?? Project() }
        set { if let i = projects.firstIndex(where: { $0.id == newValue.id }) { projects[i] = newValue } }
    }

    func newProject() {
        let chapter = Chapter()
        let language = projects.isEmpty ? "en" : current.language
        let project = Project(language: language, editions: [language: [chapter]], chapterID: chapter.id,
                              voiceID: voice(current.voiceID)?.id ?? voices.last?.id, author: current.author)
        projects.append(project)
        currentID = project.id
    }

    /// Also decides whether the project's chapters can be removed.
    func canDeleteProject(_ project: Project) -> Bool {
        projectDeletionAllowed(project.id, jobProjectID: job?.projectID, exporting: exporting)
    }

    private func stopNarrationPlayback(of chapterIDs: Set<UUID>) {
        if let key = player.key, narrationPlayback(key, joined: joinedAudio, uses: chapterIDs) { player.stop() }
    }

    func deleteProject(_ project: Project) {
        guard canDeleteProject(project) else {
            problem = "Wait for reading or exporting to finish before deleting this project."
            return
        }
        // The caller's copy can be older than the project's current chapters.
        let chapters = (projects.first { $0.id == project.id } ?? project).editions.values.flatMap { $0 }
        saveTasks[project.id]?.cancel()
        saveTasks[project.id] = nil
        let file = projectsFolder.appending(path: "\(project.id).json")
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            catch { problem = error.localizedDescription; return }
        }
        stopNarrationPlayback(of: Set(chapters.map(\.id)))
        projects.removeAll { $0.id == project.id }
        if projects.isEmpty { newProject() } else if currentID == project.id { currentID = projects.first?.id }
    }

    func setLanguage(_ code: String) {
        var project = current
        project.language = code
        if project.chapters.isEmpty { project.chapters = [Chapter()] }
        project.chapterID = project.chapters.first?.id
        current = project
    }

    func addChapter() {
        var project = current
        let chapter = Chapter()
        project.chapters.append(chapter)
        project.chapterID = chapter.id
        current = project
    }

    func removeChapter(_ chapter: Chapter) {
        var project = current
        guard project.chapters.count > 1, let i = project.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
        guard canDeleteProject(project) else {
            problem = "Wait for reading or exporting to finish before removing this chapter."
            return
        }
        stopNarrationPlayback(of: [chapter.id])
        project.chapters.remove(at: i)
        if project.chapterID == chapter.id { project.chapterID = project.chapters[min(i, project.chapters.count - 1)].id }
        current = project
    }

    func moveChapter(_ chapter: Chapter, by step: Int) {
        var project = current
        guard let i = project.chapters.firstIndex(where: { $0.id == chapter.id }),
              project.chapters.indices.contains(i + step) else { return }
        project.chapters.swapAt(i, i + step)
        current = project
    }

    func importText() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = true
        panel.message = "Choose text files. Each one becomes a chapter in this project."
        guard panel.runModal() == .OK else { return }
        var added: [Chapter] = []
        for url in panel.urls.sorted(by: { $0.path < $1.path }) {
            if let text = readText(url), !text.isEmpty { added.append(Chapter(text: text)) }
            else { problem = "Couldn't read \(url.lastPathComponent). Use a UTF-8 text file with some text in it." }
        }
        guard let first = added.first else { return }
        var project = current
        if project.chapters.count == 1 && project.chapters[0].text.isEmpty { project.chapters = [] }
        project.chapters += added
        project.chapterID = first.id
        current = project
    }

    func importVoice() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK, let url = panel.url { sheet = .file(url) }
    }

    private func projectsChanged(from old: [Project]) {
        guard !loadingFromDisk else { return }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for project in projects where before[project.id] != project {
            let id = project.id
            // Audio already in the player no longer matches these settings.
            if player.key == "joined", let joined = joinedAudio, id == joined.projectID, let last = before[id],
               last.speed != project.speed || last.pauses != project.pauses || last.takes != project.takes || last.pins != project.pins
                || last.delivery != project.delivery || last.voiceID != project.voiceID
                || playingEditionsChanged(from: last.editions, to: project.editions, playing: joined.chapterIDs) { player.stop() }
            saving = true
            saveTasks[id]?.cancel()
            saveTasks[id] = Task {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { save(id) }
            }
        }
        planCurrent()
    }

    private func save(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        if let project = projects.first(where: { $0.id == id }) {
            encode(project, to: projectsFolder.appending(path: "\(id).json"))
        }
        saving = !saveTasks.isEmpty || !songSaveTasks.isEmpty
    }

    func saveNow() {
        for id in Array(saveTasks.keys) { save(id) }
        for id in Array(songSaveTasks.keys) { saveSong(id) }
    }

    // MARK: Singing

    var currentSong: SongProject {
        get { songs.first { $0.id == currentSongID } ?? SongProject() }
        set { if let i = songs.firstIndex(where: { $0.id == newValue.id }) { songs[i] = newValue } }
    }

    var allSingers: [SingerOption] { combinedSingers(voices: voices, custom: singingSingers) }
    func singingClip(_ id: UUID?) -> SingingClip? { singingClips.first { $0.id == id } }
    func singerName(_ id: UUID?) -> String? {
        voice(id)?.name ?? singingSingers.first { $0.id == id }?.name ?? singingClip(id)?.name
    }

    private func saveSingingSingers() {
        encode(singingSingers, to: singingFolder.appending(path: "Singers.json"))
    }

    @discardableResult
    func addSingingSinger(name: String) -> SingerProfile? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            problem = "Enter a name for the new singer."
            return nil
        }
        let profile = SingerProfile(name: clean)
        singingSingers.append(profile)
        saveSingingSingers()
        if let i = songs.firstIndex(where: { $0.id == currentSongID }), songs[i].defaultClipID == nil {
            songs[i].defaultClipID = profile.id
        }
        return profile
    }

    @discardableResult
    func saveLongerSingerSample(targetSingerID: UUID?, newName: String?, text: String, from source: URL, trimStart: Double, trimEnd: Double) -> Voice? {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            problem = "Enter the exact words spoken in this sample."
            return nil
        }
        if let targetSingerID, let existing = voice(targetSingerID) {
            let folder = voicesFolder.appending(path: existing.id.uuidString)
            let target = folder.appending(path: "recording.wav")
            let temp = folder.appending(path: ".replace-\(UUID().uuidString).wav")
            do {
                try trimAudio(from: source, start: trimStart, end: trimEnd, to: temp)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.moveItem(at: temp, to: target)
                let oldSource = audio(of: existing)
                if existing.file != "recording.wav" { try? FileManager.default.removeItem(at: oldSource) }
                var updated = existing
                let cleanNew = newName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !cleanNew.isEmpty { updated.name = cleanNew }
                updated.text = cleanText
                updated.file = "recording.wav"
                if let i = voices.firstIndex(where: { $0.id == existing.id }) { voices[i] = updated }
                encode(updated, to: folder.appending(path: "voice.json"))
                planCurrent(force: true)
                return updated
            } catch {
                try? FileManager.default.removeItem(at: temp)
                problem = "Couldn't save the voice sample. \(error.localizedDescription)"
                return nil
            }
        }
        if let targetSingerID, let custom = singingSingers.first(where: { $0.id == targetSingerID }) {
            let cleanNew = newName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolved = cleanNew.isEmpty ? custom.name : cleanNew
            guard let voice = addVoice(id: custom.id, name: resolved, text: cleanText, from: source, trimStart: trimStart, trimEnd: trimEnd) else {
                return nil
            }
            singingSingers.removeAll { $0.id == custom.id }
            saveSingingSingers()
            return voice
        }
        let cleanName = newName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanName.isEmpty else {
            problem = "Enter a name for the new singer."
            return nil
        }
        guard let voice = addVoice(name: cleanName, text: cleanText, from: source, trimStart: trimStart, trimEnd: trimEnd) else {
            return nil
        }
        if let i = songs.firstIndex(where: { $0.id == currentSongID }),
           songs[i].defaultClipID == nil || singerName(songs[i].defaultClipID) == nil {
            songs[i].defaultClipID = voice.id
        }
        return voice
    }

    @Published private var melodyUndo: MelodyUndo?
    private var melodyRequest: UUID?

    var canUndoMelody: Bool {
        melodyUndo?.restoration(for: currentSong) != nil
    }

    func undoMelody() {
        guard !singingBusy, !exporting,
              let original = melodyUndo?.restoration(for: currentSong) else { return }
        melodyRequest = nil
        melodyUndo = nil
        if let key = player.key, songPlaybackUses(key, songID: original.id) { player.stop() }
        currentSong = original
    }

    /// Reads a guide from `recorded` (a temporary take, removed afterwards), or asks for a file.
    func detectMelody(from recorded: URL? = nil, targetPhraseID: UUID? = nil,
                      review: ((HumDraft?, String?) -> Void)? = nil) {
        let url: URL
        if let recorded {
            url = recorded
        } else {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.audio]
            panel.message = "Choose an isolated guide vocal aligned with the backing track."
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
        }
        let song = currentSong
        let request = UUID()
        melodyRequest = request
        engine.send("melody", ["source": url.path, "bpm": song.bpm, "offset": song.offset, "beatGrid": song.beatGrid ?? []]) { [weak self] event in
            guard ["done", "cancelled", "error"].contains(event.name) else { return }
            defer { if let recorded { try? FileManager.default.removeItem(at: recorded) } }
            guard let self else { return }
            @MainActor func fail(_ message: String) {
                if let review { review(nil, message) } else { self.problem = message }
            }
            guard self.melodyRequest == request, event.name != "cancelled" else {
                review?(nil, "Analysis cancelled. Try another take.")
                return
            }
            let current = self.currentSong
            guard current == song else {
                fail("The song changed during analysis. Try again.")
                return
            }
            guard let phrases = event.data["phrases"] as? [[String: Any]], phrases.count == 1,
                  let items = phrases.first?["notes"] as? [[String: Any]], !items.isEmpty else {
                fail(event.message); return
            }
            let notes = items.compactMap { item -> SongNote? in
                guard let beat = item["beat"] as? Double, let beats = item["beats"] as? Double,
                      let midi = item["midi"] as? Int else { return nil }
                return SongNote(beat: beat, beats: beats, midi: midi)
            }
            guard notes.count == items.count else {
                fail("Some detected notes were incomplete. Try again.")
                return
            }
            let draft = HumDraft(song: song, target: targetPhraseID, request: request,
                                 tuning: (event.data["tuningCents"] as? NSNumber)?.intValue,
                                 notes: clampHummedNotesToBacking(notes, song: song))
            if let review { review(draft, nil) }
            else { _ = self.confirmMelody(draft, hummed: recorded != nil) }
        }
    }

    func confirmMelody(_ draft: HumDraft, hummed: Bool) -> Bool {
        let current = draft.song, targetPhraseID = draft.target, notes = draft.notes, request = draft.request
        guard melodyRequest == request, currentSong == current else {
            problem = "The song or take changed. Record again."
            return false
        }
        if let noteProblem = hummedNotesProblem(notes, song: current) {
            problem = noteProblem
            return false
        }
        var updated = current
        let alert = NSAlert()
        if let target = targetPhraseID {
            do {
                updated.phrases = try replacingHummedLine(in: current.phrases, snapshot: draft.song.phrases,
                                                         target: target, with: notes)
            } catch HumLineError.lyricCount {
                let expected = current.phrases.first { $0.id == target }?.notes.count ?? 0
                self.problem = "Detected \(notes.count) notes. This line needs \(expected) to keep its lyrics. Hum one distinct note per cue."
                return false
            } catch HumLineError.crossesNeighbor {
                self.problem = HumGuide(song: current, target: target).retry(notes: notes, song: current)
                return false
            } catch HumLineError.overlappingNotes {
                self.problem = "Detected overlapping notes. Separate the notes slightly and try again."
                return false
            } catch HumLineError.invalidNotes {
                self.problem = "Check that the notes start after beat zero and stay within E2–A5."
                return false
            } catch {
                self.problem = "Couldn’t match this take to the selected line. Select the phrase again and retry."
                return false
            }
            guard let index = current.phrases.firstIndex(where: { $0.id == target }) else { return false }
            alert.messageText = "Replace phrase \(index + 1)?"
            alert.informativeText = "Replace pitch and timing with \(notes.count) detected notes. Other phrases stay unchanged."
        } else {
            let groups = !hummed ? [notes] : breathGroups(notes, song: current)
            guard !groups.isEmpty else {
                self.problem = "The detected notes overlap or have invalid timing. Try another take."
                return false
            }
            updated.hummedLines = !hummed ? nil : true
            updated.phrases = groups.map { SongPhrase(notes: $0) }
            updated.fittedLyrics = nil
            alert.messageText = "Replace the current melody?"
            let summary = groups.count == 1 ? "one phrase" : "\(groups.count) phrases"
            alert.informativeText = "Detected \(notes.count) notes in \(summary). You can edit their pitches and timing after importing."
        }
        if let cents = draft.tuning, abs(cents) > 30 {
            alert.informativeText += " Guide tuning is about \(abs(cents)) cents \(cents > 0 ? "sharp" : "flat")."
        }
        let shifts = safeOctaves(notes)
        guard let low = notes.map(\.midi).min(), let high = notes.map(\.midi).max(), !shifts.isEmpty else {
            self.problem = "The detected pitch is outside the supported range (E2–A5)."
            return false
        }
        let pitchMenu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 28), pullsDown: false)
        for shift in shifts {
            let bottom = midiName(low + 12 * shift)
            let top = midiName(high + 12 * shift)
            let range = bottom == top ? bottom : "\(bottom)–\(top)"
            let step = abs(shift) == 1 ? "octave" : "octaves"
            let direction = shift < 0 ? "Down" : "Up"
            let label = shift == 0 ? "Original pitch" : "\(direction) \(abs(shift)) \(step)"
            pitchMenu.addItem(withTitle: "\(label)  ·  \(range)")
        }
        pitchMenu.selectItem(at: 0)
        pitchMenu.isEnabled = shifts.count > 1
        let controls = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 118))
        pitchMenu.frame = NSRect(x: 0, y: 88, width: 300, height: 28)
        pitchMenu.setAccessibilityLabel("Octave and range before key correction")
        let keyMenu = NSPopUpButton(frame: NSRect(x: 0, y: 56, width: 300, height: 28), pullsDown: false)
        keyMenu.setAccessibilityLabel("Snap pitch to key")
        keyMenu.addItem(withTitle: "Key correction off")
        let keys = noteNames.flatMap { ["\($0) major", "\($0) minor"] }
        for key in keys {
            let suffix = key == current.keyName ? " (song key)" : ""
            keyMenu.addItem(withTitle: "Snap to \(key)\(suffix)")
        }
        keyMenu.selectItem(at: 0)
        let snap = NSButton(checkboxWithTitle: "Snap starts within 60 ms of a half beat", target: nil, action: nil)
        snap.frame = NSRect(x: 0, y: 30, width: 300, height: 22)
        snap.state = .off
        let hint = NSTextField(labelWithString: "Key correction moves notes by at most one semitone.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 0, y: 5, width: 300, height: 18)
        controls.addSubview(pitchMenu)
        controls.addSubview(keyMenu)
        controls.addSubview(snap)
        controls.addSubview(hint)
        alert.accessoryView = controls
        if shifts.count == 1 {
            alert.informativeText += " Shifting an octave would put notes outside E2–A5."
        }
        alert.addButton(withTitle: targetPhraseID == nil ? "Replace melody" : "Replace phrase").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        guard self.melodyRequest == request, self.currentSong == current else {
            self.problem = "The song or take changed during confirmation. Try again."
            return false
        }
        let choice = pitchMenu.indexOfSelectedItem
        guard shifts.indices.contains(choice),
              let shifted = shiftedMelody(updated.phrases, target: targetPhraseID, octaves: shifts[choice]) else {
            self.problem = "Choose an octave that keeps every note within E2–A5."
            return false
        }
        let keyIndex = keyMenu.indexOfSelectedItem - 1
        let key = keys.indices.contains(keyIndex) ? keys[keyIndex] : nil
        guard let adjusted = adjustedTake(shifted, song: current, target: targetPhraseID,
                                          key: key, snapBeats: snap.state == .on) else {
            self.problem = "Check the detected notes and selected key. No notes changed."
            return false
        }
        updated.phrases = adjusted
        updated.lastNoteSources = nil
        if let key = self.player.key, songPlaybackUses(key, songID: current.id) { self.player.stop() }
        self.currentSong = updated
        self.melodyUndo = MelodyUndo(before: current, accepted: updated)
        melodyRequest = nil
        return true
    }

    func suggestInstrumentals() {
        let song = currentSong
        guard let url = backingURL(of: song) else { return }
        let seconds = (song.backingEnd ?? song.backingDuration) - song.backingStart
        engine.send("timing", ["matchBacking": true, "suggestOnly": true, "backing": url.path,
                               "backingStart": song.backingStart, "seconds": seconds, "bpm": song.bpm]) { [weak self] event in
            guard let self, self.currentSong == song else { return }
            guard let data = event.data["instrumentals"] else { self.problem = event.message; return }
            let areas = InstrumentalArea.parse(data)
            if areas.isEmpty { self.problem = "No clear quiet sections. Add a region at the playhead."; return }
            self.currentSong.instrumentals = areas
        }
    }

    @Published var previousTempo: [UUID: (bpm: Double, offset: Double, grid: [Double]?)] = [:]

    func undoTempo() {
        var song = currentSong
        guard let previous = previousTempo.removeValue(forKey: song.id) else { return }
        song.bpm = previous.bpm
        song.offset = previous.offset
        song.beatGrid = previous.grid
        currentSong = song
    }

    func changeTempo(factor: Double? = nil) {
        let song = currentSong
        let seconds = (song.backingEnd ?? song.backingDuration) - song.backingStart
        var request: [String: Any] = ["bpm": song.bpm, "offset": song.offset,
                                      "beatGrid": song.beatGrid ?? [], "seconds": seconds]
        if let factor {
            request["tempoFactor"] = factor
        } else {
            guard let url = backingURL(of: song) else { return }
            request["gridOnly"] = true
            request["backing"] = url.path
            request["backingStart"] = song.backingStart
        }
        engine.send("timing", request) { [weak self] event in
            guard let self, self.currentSong == song else { return }
            guard let bpm = event.data["bpm"] as? Double, let offset = event.data["offset"] as? Double else {
                self.problem = event.message
                return
            }
            if factor == nil {
                let alert = NSAlert()
                alert.messageText = "Update to \(bpm) BPM and use tracked beats?"
                alert.informativeText = "Note times will change. You can undo this."
                alert.addButton(withTitle: "Update tempo")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn, self.currentSong == song else { return }
            }
            self.previousTempo[song.id] = (song.bpm, song.offset, song.beatGrid)
            var updated = song
            updated.bpm = bpm
            updated.offset = offset
            updated.beatGrid = SongProject.validGrid(event.data["beatGrid"])
            self.currentSong = updated
        }
    }

    func fitTiming(phraseIndex: Int? = nil, matchBacking: Bool = false) {
        let song = currentSong
        if song.phrases.count == 1 || (song.hummedLines == true && !song.phrases.isEmpty),
           song.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
           song.lyrics != song.fittedLyrics,
           song.phrases.allSatisfy({ $0.notes.allSatisfy { $0.lyric.trimmingCharacters(in: .whitespaces).isEmpty } }) {
            fitLyrics(targetPhraseIndex: song.hummedLines == true ? nil : 0) { [weak self] in self?.fitTiming(phraseIndex: phraseIndex, matchBacking: matchBacking) }
            return
        }
        let seconds = (song.backingEnd ?? song.backingDuration) - song.backingStart
        let notes = song.phrases.map { phrase in
            ["notes": phrase.notes.map { ["beat": $0.beat, "beats": $0.beats] }]
        }
        var request: [String: Any] = ["bpm": song.bpm, "offset": song.offset, "beatGrid": song.beatGrid ?? [], "seconds": seconds, "phrases": notes]
        if let phraseIndex { request["phraseIndex"] = phraseIndex }
        if matchBacking {
            guard let url = backingURL(of: song) else { return }
            request["matchBacking"] = true
            request["timingOnly"] = true
            request["instrumentals"] = (song.instrumentals ?? []).map { [$0.start, $0.end] }
            request["backing"] = url.path
            request["backingStart"] = song.backingStart
            request["phrases"] = song.phrases.map { phrase in
                ["notes": phrase.notes.map { ["beat": $0.beat, "beats": $0.beats, "lyric": $0.lyric] as [String: Any] }]
            }
        }
        engine.send("timing", request) { [weak self] event in
            guard let self, self.currentSong == song else { return }
            guard let phrases = event.data["phrases"] as? [[String: [[String: Double]]]] else {
                self.problem = event.message
                return
            }
            var updated = song
            if matchBacking {
                guard let bpm = event.data["bpm"] as? Double, let origin = event.data["offset"] as? Double,
                      let start = event.data["entrance"] as? Double, let end = event.data["finish"] as? Double else { return }
                let alert = NSAlert()
                alert.messageText = "Replace timing across the song?"
                alert.informativeText = String(format: "%.2f BPM · vocals %.2f–%.2f s. This spreads lines across the trimmed backing, replacing manual timing and rests. Pitches and singers stay unchanged.", bpm, start, end)
                alert.addButton(withTitle: "Apply timing")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn, self.currentSong == song else { return }
                updated.bpm = bpm
                updated.offset = origin
                updated.beatGrid = SongProject.validGrid(event.data["beatGrid"])
            }
            if let p = phraseIndex, phrases.indices.contains(p), updated.phrases.indices.contains(p) {
                for (i, note) in (phrases[p]["notes"] ?? []).enumerated() {
                    guard updated.phrases[p].notes.indices.contains(i),
                          let beat = note["beat"], let beats = note["beats"] else { continue }
                    updated.phrases[p].notes[i].beat = beat
                    updated.phrases[p].notes[i].beats = beats
                }
            } else {
                for (p, phrase) in phrases.enumerated() {
                    guard updated.phrases.indices.contains(p) else { continue }
                    for (i, note) in (phrase["notes"] ?? []).enumerated() {
                        guard updated.phrases[p].notes.indices.contains(i),
                              let beat = note["beat"], let beats = note["beats"] else { continue }
                        updated.phrases[p].notes[i].beat = beat
                        updated.phrases[p].notes[i].beats = beats
                    }
                }
            }
            self.currentSong = updated
        }
    }

    func fitLyrics(targetPhraseIndex: Int? = nil, then: (() -> Void)? = nil) {
        let song = currentSong
        let rawText = song.lyrics ?? ""
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            problem = "Enter lyrics first."
            return
        }
        if song.hummedLines == true {
            let lines = rawText.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let selected: [String]
            if let p = targetPhraseIndex, song.phrases.indices.contains(p),
               lines.count == song.phrases.count || lines.count == 1 {
                selected = [lines.count == 1 ? lines[0] : lines[p]]
            } else if targetPhraseIndex == nil, lines.count == song.phrases.count {
                selected = lines
            } else {
                problem = "Enter one lyric line per phrase (\(song.phrases.count) total), or select a phrase and enter just its line."
                return
            }
            engine.send("lyrics", ["text": selected.joined(separator: "\n"), "phrases": []]) { [weak self] event in
                guard let self, self.currentSong == song else { return }
                guard let items = event.data["phrases"] as? [[String: Any]] else {
                    self.problem = event.message
                    return
                }
                let labels = items.map { item in
                    (item["notes"] as? [[String: Any]] ?? []).map { $0["lyric"] as? String ?? "" }
                }
                guard let phrases = fittedHum(song, lines: selected, syllables: labels, target: targetPhraseIndex) else {
                    self.problem = "Check that each line has words and enough note time for its syllables. No notes changed."
                    return
                }
                let indices = targetPhraseIndex.map { [$0] } ?? Array(song.phrases.indices)
                if indices.enumerated().contains(where: { labels[$0.offset].count != song.phrases[$0.element].notes.count }) {
                    let alert = NSAlert()
                    alert.messageText = "Adjust notes within each line?"
                    alert.informativeText = "Extra notes repeat the final syllable. Longer lines split long notes. Other lines keep their timing."
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Fit lyrics")
                    guard alert.runModal() == .alertSecondButtonReturn, self.currentSong == song else { return }
                }
                var updated = song
                updated.phrases = phrases
                updated.fittedLyrics = targetPhraseIndex == nil || phrases.count == 1 ? rawText : nil
                updated.lastNoteSources = nil
                self.currentSong = updated
                then?()
            }
            return
        }
        let payload = buildScoreDictionary(for: song, relativeToClips: false)
        let allPayloadPhrases = payload["phrases"] as? [[String: Any]] ?? []
        let targetPhrases: [[String: Any]] = {
            if let p = targetPhraseIndex, allPayloadPhrases.indices.contains(p) {
                return [allPayloadPhrases[p]]
            }
            return allPayloadPhrases
        }()
        let defaultMidi: Int = {
            if let p = targetPhraseIndex, song.phrases.indices.contains(p),
               let m = song.phrases[p].notes.first?.midi {
                return m
            }
            return song.suggestedPitch ?? song.phrases.first?.notes.first?.midi ?? 60
        }()
        engine.send("lyrics", ["text": rawText, "phrases": targetPhrases, "midi": defaultMidi]) { [weak self] event in
            guard let self, self.currentSong == song else { return }
            guard let items = event.data["phrases"] as? [[String: Any]] else {
                self.problem = event.message
                return
            }
            var updated = song
            if let p = targetPhraseIndex, updated.phrases.indices.contains(p) {
                let prevEnd: Double = p > 0
                    ? (updated.phrases[p - 1].notes.map { $0.beat + $0.beats }.max() ?? 0) + 0.5
                    : 0
                let existingStart = updated.phrases[p].notes.map(\.beat).min() ?? prevEnd
                let baseBeat = p > 0 ? max(prevEnd, existingStart) : existingStart
                var newNotes: [SongNote] = []
                let flatRaw = items.flatMap { $0["notes"] as? [[String: Any]] ?? [] }
                let existingCount = updated.phrases[p].notes.count
                var cursor = baseBeat
                for (i, note) in flatRaw.enumerated() {
                    let beats = note["beats"] as? Double ?? 1
                    let midi = note["midi"] as? Int ?? defaultMidi
                    let lyric = note["lyric"] as? String ?? ""
                    let beat = (i < existingCount) ? (note["beat"] as? Double ?? cursor) : cursor
                    newNotes.append(SongNote(beat: beat, beats: beats, midi: midi, lyric: lyric))
                    cursor = max(cursor, beat + beats)
                }
                if !newNotes.isEmpty {
                    updated.phrases[p].notes = newNotes
                    updated.phrases[p].lyrics = rawText
                }
            } else {
                let lines = rawText.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                updated.phrases = items.enumerated().map { idx, item in
                    let notes = (item["notes"] as? [[String: Any]] ?? []).map { note in
                        SongNote(beat: note["beat"] as? Double ?? 0, beats: note["beats"] as? Double ?? 1,
                                 midi: note["midi"] as? Int ?? 60, lyric: note["lyric"] as? String ?? "")
                    }
                    let lineText = lines.indices.contains(idx) ? lines[idx] : nil
                    return SongPhrase(voiceClipID: (item["voice"] as? String).flatMap(UUID.init), lyrics: lineText, notes: notes)
                }
            }
            updated.fittedLyrics = rawText
            updated.lastNoteSources = nil
            self.currentSong = updated
            then?()
        }
    }

    func composeMelody(tryAnother: Bool = false, keyOverride: String? = nil, chordsOverride: String? = nil) {
        let song = currentSong
        guard let backing = backingURL(of: song) else {
            problem = "Import a backing track first."
            return
        }
        let rawText = song.lyrics ?? ""
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            problem = "Enter lyrics first, one line per phrase."
            return
        }
        let notes = song.phrases.flatMap(\.notes)
        let hasMelody = song.keyName != nil || notes.count > 1 || notes.contains {
            $0.userEdited == true || !$0.lyric.isEmpty || $0.midi != 60 || $0.beat != 0 || $0.beats != 1
        }
        if hasMelody && !tryAnother && keyOverride == "" && chordsOverride == "" {
            let alert = NSAlert()
            alert.messageText = "Replace the current melody?"
            alert.informativeText = "Create melody will generate new notes from the backing and lyrics. Choose Cancel to keep your current notes and timing."
            let replace = alert.addButton(withTitle: "Replace melody")
            replace.keyEquivalent = ""
            let cancel = alert.addButton(withTitle: "Cancel")
            cancel.keyEquivalent = "\r"
            guard alert.runModal() == .alertFirstButtonReturn, currentSong == song else { return }
        }
        let variation = tryAnother ? ((song.melodyVariation ?? 0) + 1) : (song.melodyVariation ?? 0)
        var req: [String: Any] = [
            "backing": backing.path,
            "backingStart": song.backingStart,
            "bpm": song.bpm,
            "offset": song.offset,
            "beatGrid": song.beatGrid ?? [],
            "text": rawText,
            "midi": song.suggestedPitch ?? song.phrases.first?.notes.first?.midi ?? 64,
            "variation": variation,
            "instrumentals": (song.instrumentals ?? []).map { [$0.start, $0.end] },
            "existingPhrases": song.phrases.map { phrase in
                var p: [String: Any] = [
                    "notes": phrase.notes.map { note in
                        [
                            "beat": note.beat,
                            "beats": note.beats,
                            "midi": note.midi,
                            "lyric": note.lyric,
                            "userEdited": note.userEdited ?? false
                        ] as [String: Any]
                    }
                ]
                if let v = phrase.voiceClipID { p["voice"] = v.uuidString }
                return p
            }
        ]
        if let end = song.backingEnd, end > song.backingStart { req["backingEnd"] = end }
        if let key = keyOverride { req["key"] = key }
        else if let key = song.keyName { req["key"] = key }
        if let chords = chordsOverride { req["chords"] = chords }
        singingBusy = true
        engine.send("compose", req) { [weak self] event in
            guard let self else { return }
            self.singingBusy = false
            guard self.currentSong == song else { return }
            guard let items = event.data["phrases"] as? [[String: Any]] else {
                self.problem = event.message
                return
            }
            var updated = song
            updated.hummedLines = nil
            updated.phrases = items.map { item in
                let notes = (item["notes"] as? [[String: Any]] ?? []).map { note in
                    SongNote(
                        beat: (note["beat"] as? NSNumber)?.doubleValue ?? 0,
                        beats: (note["beats"] as? NSNumber)?.doubleValue ?? 1,
                        midi: (note["midi"] as? NSNumber)?.intValue ?? 60,
                        lyric: note["lyric"] as? String ?? "",
                        userEdited: (note["userEdited"] as? Bool) == true ? true : nil
                    )
                }
                return SongPhrase(
                    voiceClipID: (item["voice"] as? String).flatMap(UUID.init),
                    lyrics: item["lyrics"] as? String,
                    notes: notes.isEmpty ? [SongNote()] : notes
                )
            }
            if let bpm = (event.data["bpm"] as? NSNumber)?.doubleValue { updated.bpm = bpm }
            if let off = (event.data["offset"] as? NSNumber)?.doubleValue { updated.offset = off }
            updated.beatGrid = SongProject.validGrid(event.data["beatGrid"])
            if updated.bpm != song.bpm || updated.offset != song.offset || updated.beatGrid != song.beatGrid {
                self.previousTempo[song.id] = (song.bpm, song.offset, song.beatGrid)
            }
            updated.keyName = event.data["key"] as? String
            updated.chordsText = event.data["chordText"] as? String
            updated.melodyVariation = (event.data["variation"] as? NSNumber)?.intValue ?? variation
            updated.fittedLyrics = rawText
            updated.lastNoteSources = nil
            self.currentSong = updated
        }
    }

    func previewMelodyTone() {
        let song = currentSong
        guard let backing = backingURL(of: song) else {
            problem = "Import a backing track first."
            return
        }
        guard song.phrases.contains(where: { !$0.notes.isEmpty }) else {
            problem = "Add or create a melody first."
            return
        }
        let dest = FileManager.default.temporaryDirectory.appending(path: "narrator-melody-preview-\(song.id).wav")
        var req: [String: Any] = [
            "backing": backing.path,
            "backingStart": song.backingStart,
            "bpm": song.bpm,
            "offset": song.offset,
            "beatGrid": song.beatGrid ?? [],
            "backingGain": song.backingGain,
            "output": dest.path,
            "phrases": song.phrases.map { phrase in
                ["notes": phrase.notes.map { ["beat": $0.beat, "beats": $0.beats, "midi": $0.midi] as [String: Any] }]
            }
        ]
        if let end = song.backingEnd, end > song.backingStart { req["backingEnd"] = end }
        singingBusy = true
        engine.send("melody_preview", req) { [weak self] event in
            guard let self else { return }
            self.singingBusy = false
            guard event.name == "done" else {
                self.problem = event.message
                return
            }
            self.player.toggle(dest, key: "melody-tone-\(song.id)", title: "\(song.displayTitle) (Tune preview)", detail: song.keyName ?? "Melody over backing")
        }
    }
    func audio(of clip: SingingClip) -> URL { singingClipsFolder.appending(path: "\(clip.id)/\(clip.file)") }
    func backingURL(of song: SongProject) -> URL? {
        guard let file = song.backingFile else { return nil }
        return singingBackingFolder.appending(path: "\(song.id)/\(file)")
    }

    private func songsChanged(from old: [SongProject]) {
        if let undo = melodyUndo, loadingFromDisk || !songs.contains(undo.accepted) {
            melodyUndo = nil
        }
        guard !loadingFromDisk else { return }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for song in songs where before[song.id] != song {
            let id = song.id
            saving = true
            songSaveTasks[id]?.cancel()
            songSaveTasks[id] = Task {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { saveSong(id) }
            }
        }
    }

    private func saveSong(_ id: UUID) {
        songSaveTasks[id] = nil
        if let song = songs.first(where: { $0.id == id }) {
            encode(song, to: singingSongsFolder.appending(path: "\(id).json"))
        }
        saving = !saveTasks.isEmpty || !songSaveTasks.isEmpty
    }

    func newSong() {
        let song = SongProject(defaultClipID: voices.first?.id)
        songs.append(song)
        currentSongID = song.id
    }

    var canDeleteSong: Bool {
        songDeletionAllowed(singingBusy: singingBusy, exporting: exporting)
    }

    func deleteSong(_ song: SongProject) {
        guard canDeleteSong else {
            problem = "Wait for singing work or exporting to finish before deleting this song."
            return
        }
        if let key = player.key, songPlaybackUses(key, songID: song.id) { player.stop() }
        songSaveTasks[song.id]?.cancel()
        songSaveTasks[song.id] = nil
        let file = singingSongsFolder.appending(path: "\(song.id).json")
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
        let backing = singingBackingFolder.appending(path: song.id.uuidString)
        if FileManager.default.fileExists(atPath: backing.path) {
            try? FileManager.default.trashItem(at: backing, resultingItemURL: nil)
        }
        songs.removeAll { $0.id == song.id }
        if songs.isEmpty { newSong() } else if currentSongID == song.id { currentSongID = songs.first?.id }
    }

    @discardableResult
    func addSingingClip(name: String, lyric: String, transcript: String? = nil, groupID: UUID? = nil, singerID: UUID? = nil, from source: URL, trimStart: Double, trimEnd: Double) -> SingingClip? {
        let cleanLyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = SingingClip(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanLyric : name.trimmingCharacters(in: .whitespacesAndNewlines),
            lyric: cleanLyric,
            file: "clip.wav", transcript: transcript, groupID: groupID, singerID: singerID
        )
        do {
            let folder = singingClipsFolder.appending(path: clip.id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try trimAudio(from: source, start: trimStart, end: trimEnd, to: folder.appending(path: clip.file))
        } catch {
            problem = "Couldn't save the syllable clip. \(error.localizedDescription)"
            return nil
        }
        encode(clip, to: singingClipsFolder.appending(path: "\(clip.id)/clip.json"))
        singingClips.append(clip)
        if selectedClipID == nil { selectedClipID = clip.id }
        return clip
    }

    func assignClip(_ clipID: UUID, toSinger singerID: UUID?, beforeClipID: UUID? = nil) {
        let updated = assignAndMoveClip(singingClips, clipID: clipID, toSingerID: singerID, beforeClipID: beforeClipID)
        singingClips = updated
        if let clip = updated.first(where: { $0.id == clipID }) {
            encode(clip, to: singingClipsFolder.appending(path: "\(clip.id)/clip.json"))
            encode(updated.map(\.id), to: singingFolder.appending(path: "ClipOrder.json"))
        }
    }

    func orderedClipsForPlayback() -> [SingingClip] {
        var result: [SingingClip] = []
        let knownIDs = Set(allSingers.map(\.id))
        for singer in allSingers {
            result.append(contentsOf: clips(forSinger: singer.id, in: singingClips))
        }
        result.append(contentsOf: singingClips.filter { clip in
            clip.singerID == nil || !knownIDs.contains(clip.singerID!)
        })
        return result
    }

    func updateSingingClip(_ clip: SingingClip, trimStart: Double? = nil, trimEnd: Double? = nil) {
        guard let i = singingClips.firstIndex(where: { $0.id == clip.id }) else { return }
        let folder = singingClipsFolder.appending(path: clip.id.uuidString)
        var updated = clip
        if let start = trimStart, let end = trimEnd {
            let source = audio(of: singingClips[i])
            let temp = folder.appending(path: ".trim-\(UUID().uuidString).wav")
            let target = folder.appending(path: "clip.wav")
            do {
                try trimAudio(from: source, start: start, end: end, to: temp)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.moveItem(at: temp, to: target)
                if singingClips[i].file != "clip.wav" { try? FileManager.default.removeItem(at: source) }
                updated.file = "clip.wav"
            } catch {
                try? FileManager.default.removeItem(at: temp)
                problem = "Couldn't trim the syllable clip. \(error.localizedDescription)"
                return
            }
        }
        singingClips[i] = updated
        encode(updated, to: folder.appending(path: "clip.json"))
    }

    func deleteSingingClip(_ clip: SingingClip) {
        do {
            try FileManager.default.trashItem(at: singingClipsFolder.appending(path: clip.id.uuidString), resultingItemURL: nil)
        } catch { problem = error.localizedDescription; return }
        singingClips.removeAll { $0.id == clip.id }
        clearSinger(clip.id)
    }

    private func clearSinger(_ id: UUID) {
        if let prior = melodyUndo?.before,
           prior.defaultClipID == id || prior.phrases.contains(where: { $0.voiceClipID == id }) {
            melodyUndo = nil
        }
        for i in songs.indices {
            if songs[i].defaultClipID == id { songs[i].defaultClipID = voices.first?.id ?? singingClips.first?.id }
            for j in songs[i].phrases.indices where songs[i].phrases[j].voiceClipID == id {
                songs[i].phrases[j].voiceClipID = nil
            }
        }
    }

    func importSingingClipFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a short vocal sample containing a clear syllable."
        if panel.runModal() == .OK, let url = panel.url { singingSheet = .importClip(url) }
    }

    func importBackingTrack() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose an original or authorized instrumental backing track."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var song = currentSong
        let ext = url.pathExtension.lowercased()
        let filename = UUID().uuidString + "." + (ext.isEmpty ? "wav" : ext)
        let folder = singingBackingFolder.appending(path: song.id.uuidString)
        let dest = folder.appending(path: filename)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            problem = "Couldn't copy the backing track. \(error.localizedDescription)"
            return
        }
        let duration = (try? AVAudioFile(forReading: dest)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        song.instrumentals = nil
        song.beatGrid = nil
        previousTempo.removeValue(forKey: song.id)
        song.backingFile = filename
        song.backingName = url.lastPathComponent
        song.backingDuration = duration
        song.backingStart = 0
        song.backingEnd = duration > 0 ? duration : nil
        currentSong = song
        engine.send("analyze", ["source": dest.path, "kind": "backing"]) { [weak self] event in
            guard let self, let i = self.songs.firstIndex(where: { $0.id == song.id }),
                  self.songs[i].backingFile == filename, self.songs[i].bpm == song.bpm,
                  self.songs[i].offset == song.offset, self.songs[i].backingStart == 0,
                  let bpm = event.data["bpm"] as? Double, let offset = event.data["offset"] as? Double,
                  let start = event.data["start"] as? Double else { return }
            self.songs[i].bpm = bpm
            self.songs[i].offset = start + offset
            self.songs[i].beatGrid = SongProject.validGrid(event.data["beatGrid"])
            if self.songs[i].instrumentals == nil {
                self.songs[i].instrumentals = InstrumentalArea.parse(event.data["instrumentals"])
            }
        }
    }

    func importSongJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a singing score.json file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "Narrator", code: 4, userInfo: [NSLocalizedDescriptionKey: "Score JSON must be an object."])
            }
            var song = currentSong
            song.beatGrid = SongProject.validGrid(json["beatGrid"])
            if let bpm = (json["bpm"] as? NSNumber)?.doubleValue { song.bpm = max(30, min(300, bpm)) }
            if let offset = (json["offset"] as? NSNumber)?.doubleValue { song.offset = max(0, offset) }
            if let bg = (json["backingGain"] as? NSNumber)?.doubleValue { song.backingGain = max(0, min(1, bg)) }
            if let vg = (json["vocalGain"] as? NSNumber)?.doubleValue { song.vocalGain = max(0, min(2, vg)) }
            if let rawPhrases = json["phrases"] as? [[String: Any]] {
                let defaultName = json["defaultVoice"] as? String
                func singer(_ name: String?) -> UUID? {
                    importedSingerID(name, voices: voices, profiles: singingSingers, clips: singingClips)
                }
                if let id = singer(defaultName) { song.defaultClipID = id }
                var imported: [SongPhrase] = []
                for p in rawPhrases {
                    let voiceName = p["voice"] as? String
                    let clipID = singer(voiceName)
                    let rawNotes = p["notes"] as? [[String: Any]] ?? []
                    let notes: [SongNote] = rawNotes.compactMap { item in
                        guard let beat = (item["beat"] as? NSNumber)?.doubleValue,
                              let beats = (item["beats"] as? NSNumber)?.doubleValue,
                              let midi = (item["midi"] as? NSNumber)?.intValue,
                              let lyric = item["lyric"] as? String else { return nil }
                        return SongNote(beat: beat, beats: beats, midi: max(40, min(81, midi)), lyric: lyric)
                    }
                    if !notes.isEmpty { imported.append(SongPhrase(voiceClipID: clipID, notes: notes)) }
                }
                if !imported.isEmpty { song.phrases = imported }
            }
            currentSong = song
        } catch {
            problem = "Couldn't import score JSON. \(error.localizedDescription)"
        }
    }

    func exportSongJSON() {
        let song = currentSong
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(song.displayTitle).score.json"
            .replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let payload = buildScoreDictionary(for: song, relativeToClips: true)
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            problem = "Couldn't export score JSON. \(error.localizedDescription)"
        }
    }

    private func buildScoreDictionary(for song: SongProject, relativeToClips: Bool) -> [String: Any] {
        var voicesDict: [String: [String: String]] = [:]
        let defaultVoiceKey = (song.defaultClipID ?? voices.first?.id ?? singingClips.first?.id)?.uuidString ?? "default"
        for singer in allSingers {
            var map: [String: String] = [:]
            for entry in clips(forSinger: singer.id, in: singingClips) where map[entry.lyric] == nil || entry.renderReplacement == true || entry.lyric.hasPrefix("sustain-") {
                map[entry.lyric] = relativeToClips
                    ? "\(entry.id.uuidString)/\(URL(fileURLWithPath: entry.file).lastPathComponent)"
                    : audio(of: entry).path
            }
            voicesDict[singer.id.uuidString] = map
        }
        // Keep legacy clip-ID lookup for any older songs that directly reference a clip ID.
        for clip in singingClips where voicesDict[clip.id.uuidString] == nil {
            let key = clip.id.uuidString
            let related = relatedSingingClips(clip, in: singingClips) + singingClips.filter { $0.singerID == clip.id }
            var map: [String: String] = [:]
            for entry in related where map[entry.lyric] == nil || entry.renderReplacement == true {
                map[entry.lyric] = relativeToClips
                    ? "\(entry.id.uuidString)/\(URL(fileURLWithPath: entry.file).lastPathComponent)"
                    : audio(of: entry).path
            }
            voicesDict[key] = map
        }
        var phrasesOut: [[String: Any]] = []
        for phrase in song.phrases {
            var item: [String: Any] = [
                "notes": phrase.notes.map { [
                    "beat": $0.beat, "beats": $0.beats, "midi": $0.midi, "lyric": $0.lyric
                ] as [String: Any] }
            ]
            if let v = phrase.voiceClipID {
                item["voice"] = v.uuidString
            }
            phrasesOut.append(item)
        }
        var score: [String: Any] = [
            "bpm": song.bpm,
            "offset": song.offset,
            "beatGrid": song.beatGrid ?? [],
            "defaultVoice": defaultVoiceKey,
            "voices": voicesDict,
            "phrases": phrasesOut,
            "backingStart": song.backingStart,
            "backingGain": song.backingGain,
            "vocalGain": song.vocalGain,
        ]
        if let end = song.backingEnd, end > song.backingStart {
            score["backingEnd"] = end
        }
        return score
    }

    func renderCurrentSong() {
        guard ready, !singingBusy else { return }
        let song = currentSong
        if song.phrases.count == 1 || (song.hummedLines == true && !song.phrases.isEmpty),
           song.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
           song.lyrics != song.fittedLyrics,
           song.phrases.allSatisfy({ $0.notes.allSatisfy { $0.lyric.trimmingCharacters(in: .whitespaces).isEmpty } }) {
            fitLyrics(targetPhraseIndex: song.hummedLines == true ? nil : 0) { [weak self] in self?.renderCurrentSong() }
            return
        }
        if let warning = song.scoreWarning { problem = warning; return }
        guard let backing = backingURL(of: song), FileManager.default.fileExists(atPath: backing.path) else {
            problem = "Import a backing track first."
            return
        }
        guard !voices.isEmpty || !singingClips.isEmpty else {
            problem = "Add a voice in Narration first."
            return
        }
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let takeDir = singingTakesFolder.appending(path: "\(song.id)/\(stamp)")
        var score = buildScoreDictionary(for: song, relativeToClips: false)
        let used = Set(song.phrases.compactMap(\.voiceClipID) + [song.defaultClipID ?? voices.first?.id].compactMap { $0 })
        var references: [String: [String: String]] = [:]
        for voice in voices where used.contains(voice.id) {
            references[voice.id.uuidString] = ["audio": audio(of: voice).path, "text": voice.text]
        }
        for custom in singingSingers where used.contains(custom.id) && references[custom.id.uuidString] == nil {
            if let firstClip = clips(forSinger: custom.id, in: singingClips).first {
                references[custom.id.uuidString] = ["audio": audio(of: firstClip).path, "text": firstClip.lyric]
            }
        }
        for clip in singingClips where used.contains(clip.id) {
            references[clip.id.uuidString] = ["audio": audio(of: clip).path, "text": clip.lyric]
        }
        score["references"] = references
        score["useSungVowels"] = song.useSungVowels ?? false
        if song.preferPhrases == true {
            score["phraseVoices"] = voices.map { $0.id.uuidString }
        }
        let phraseLines = song.phrases.compactMap { p -> String? in
            let t = p.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        if phraseLines.count == song.phrases.count && !phraseLines.isEmpty {
            score["phraseText"] = phraseLines.joined(separator: "\n")
        } else if song.lyrics == song.fittedLyrics {
            score["phraseText"] = song.fittedLyrics
        }
        singingBusy = true
        singingStopping = false
        singingProgress = nil
        singingProgressMessage = "Preparing phrases"
        player.stop()
        engine.send("sing", [
            "interactive": true,
            "score": score,
            "backing": backing.path,
            "baseDir": singingClipsFolder.path,
            "output": takeDir.path,
        ]) { [weak self] event in
            guard let self else { return }
            if event.name == "needClip" {
                guard !self.singingStopping,
                      let token = event.data["token"] as? String,
                      let singer = (event.data["voice"] as? String).flatMap(UUID.init(uuidString:)),
                      let lyric = event.data["lyric"] as? String,
                      let hint = event.data["hint"] as? String,
                      let midi = event.data["midi"] as? Int,
                      let index = event.data["index"] as? Int,
                      let total = event.data["total"] as? Int else { self.stopSinging(); return }
                self.singingProgressMessage = "Paused for “\(lyric)”"
                self.neededClip = NeededClip(id: token, singer: singer, lyric: lyric, hint: hint,
                                             midi: midi, number: index+1, total: total)
                return
            }
            if event.name == "progress" {
                self.singingProgressMessage = event.message
                if let done = event.data["done"] as? Int, let total = event.data["total"] as? Int, total > 0 {
                    self.singingProgress = event.message == "Preparing phrases" ? 0.25 * Double(done) / Double(total) : 0.25 + 0.75 * Double(done) / Double(total)
                }
                return
            }
            self.neededClip = nil
            self.singingBusy = false
            self.singingProgress = nil
            self.singingStopping = false
            if event.name == "done" {
                let vocal = event.data["vocal"] as? String
                let mix = event.data["mix"] as? String
                let secs = event.data["seconds"] as? Double ?? 0
                if let i = self.songs.firstIndex(where: { $0.id == song.id }) {
                    self.songs[i].lastVocalPath = vocal
                    self.songs[i].lastMixPath = mix
                    self.songs[i].lastDuration = secs
                    self.songs[i].lastNoteSources = event.data["noteSources"] as? [String]
                    self.lastRenderedSongFingerprint[song.id] = songRenderFingerprint(song)
                }
                if let mix {
                    self.player.load(URL(fileURLWithPath: mix), key: "sing-mix-\(song.id)",
                                     title: "\(song.displayTitle) (Mix)", detail: "Singing take", play: true)
                }
            } else if event.name == "cancelled" {
                // Clean cancellation — no error alert needed.
            } else {
                self.problem = event.message
            }
        }
    }

    func isMixOutdated(for song: SongProject) -> Bool {
        guard song.lastMixPath != nil, let rendered = lastRenderedSongFingerprint[song.id] else { return false }
        return rendered != songRenderFingerprint(song)
    }

    func playClip(_ clip: SingingClip, sequential: Bool) {
        selectedClipID = clip.id
        sequentialClipPlayback = sequential
        player.toggle(audio(of: clip), key: "clip-\(clip.id)", title: clip.name, detail: "Syllable “\(clip.lyric)”")
    }

    func toggleClipSequencePlayback() {
        let ordered = orderedClipsForPlayback()
        guard !ordered.isEmpty else { return }
        if let key = player.key, key.hasPrefix("clip-"), player.playing {
            sequentialClipPlayback = false
            player.toggle()
            return
        }
        let target: SingingClip = {
            if let id = selectedClipID, let match = ordered.first(where: { $0.id == id }) {
                return match
            }
            return ordered[0]
        }()
        playClip(target, sequential: true)
    }

    func selectPreviousClip() {
        let ordered = orderedClipsForPlayback()
        guard !ordered.isEmpty else { return }
        let idx = ordered.firstIndex(where: { $0.id == selectedClipID }) ?? 0
        let prev = (idx - 1 + ordered.count) % ordered.count
        let clip = ordered[prev]
        selectedClipID = clip.id
        let keepPlaying = (player.key?.hasPrefix("clip-") == true && player.playing)
        if keepPlaying {
            playClip(clip, sequential: sequentialClipPlayback)
        }
    }

    func selectNextClip() {
        let ordered = orderedClipsForPlayback()
        guard !ordered.isEmpty else { return }
        let idx = ordered.firstIndex(where: { $0.id == selectedClipID }) ?? -1
        let next = (idx + 1) % ordered.count
        let clip = ordered[next]
        selectedClipID = clip.id
        let keepPlaying = (player.key?.hasPrefix("clip-") == true && player.playing)
        if keepPlaying {
            playClip(clip, sequential: sequentialClipPlayback)
        }
    }

    func toggleBackingPlayback() {
        let song = currentSong
        guard let url = backingURL(of: song) else { return }
        let start = max(0, song.backingStart)
        let end = max(start + 0.1, song.backingEnd ?? song.backingDuration)
        player.playRange(url, key: "backing-\(song.id)",
                         title: song.backingName ?? "Backing track",
                         detail: "Trimmed backing", start: start, end: end)
    }

    func toggleMelodyPlayback() {
        let song = currentSong
        let mixKey = "sing-mix-\(song.id)"
        let vocalKey = "sing-vocal-\(song.id)"
        let rollMixKey = "roll-mix-\(song.id)"
        let rollBackingKey = "roll-backing-\(song.id)"
        if player.isPlaying(rollMixKey) || player.isPlaying(rollBackingKey)
            || player.isPlaying(mixKey) || player.isPlaying(vocalKey) {
            player.toggle()
            return
        }
        let seconds = max(0, (song.backingEnd ?? song.backingDuration) - song.backingStart)
        if let mixPath = song.lastMixPath, FileManager.default.fileExists(atPath: mixPath) {
            let end = max(melodyPlayhead + 0.1, song.lastDuration > 0 ? song.lastDuration : seconds)
            let start = melodyPlayhead >= end - 0.05 ? 0 : melodyPlayhead
            if start == 0 { melodyPlayhead = 0 }
            player.playRange(URL(fileURLWithPath: mixPath), key: rollMixKey,
                             title: "\(song.displayTitle) (Mix)", detail: "Singing take",
                             start: start, end: end)
        } else if let backingURL = backingURL(of: song) {
            let end = song.backingEnd ?? song.backingDuration
            let start = min(max(song.backingStart, song.backingStart + melodyPlayhead), max(song.backingStart, end - 0.1))
            let actualStart = start >= end - 0.05 ? song.backingStart : start
            if actualStart == song.backingStart { melodyPlayhead = 0 }
            player.playRange(backingURL, key: rollBackingKey,
                             title: song.backingName ?? "Backing track", detail: "Backing preview",
                             start: actualStart, end: end)
        }
    }

    func previewCleanedClip(from source: URL, completion: @escaping (Result<(url: URL, meta: [String: Any]), Error>) -> Void) {
        let dest = FileManager.default.temporaryDirectory.appending(path: "guided-clean-\(UUID().uuidString).wav")
        engine.send("clean_clip", ["source": source.path, "output": dest.path]) { event in
            if event.name == "done" {
                completion(.success((dest, event.data)))
            } else {
                let err = NSError(domain: "Narrator", code: 5, userInfo: [NSLocalizedDescriptionKey: event.message])
                completion(.failure(err))
            }
        }
    }

    @discardableResult
    func saveCleanedSingingClip(name: String, lyric: String, groupID: UUID, singerID: UUID? = nil, cleanedURL: URL, replacement: Bool = false) -> SingingClip? {
        let cleanLyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = SingingClip(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? cleanLyric : name.trimmingCharacters(in: .whitespacesAndNewlines),
            lyric: cleanLyric,
            file: "clip.wav",
            transcript: cleanLyric,
            groupID: groupID,
            singerID: singerID,
            renderReplacement: replacement ? true : nil
        )
        do {
            let folder = singingClipsFolder.appending(path: clip.id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: clip.file)
            try FileManager.default.copyItem(at: cleanedURL, to: target)
            try writeJSONWithBackup(JSONEncoder().encode(clip), to: folder.appending(path: "clip.json"))
        } catch {
            problem = "Couldn't save the cleaned clip. \(error.localizedDescription)"
            return nil
        }
        singingClips.append(clip)
        if selectedClipID == nil { selectedClipID = clip.id }
        return clip
    }

    func resumeSinging(_ request: NeededClip, cleaned: URL) {
        guard neededClip?.id == request.id, singingBusy, !singingStopping else { return }
        let legacy = singingClip(request.singer)
        guard let clip = saveCleanedSingingClip(name: "Render · " + request.lyric, lyric: request.lyric,
            groupID: legacy?.groupID ?? UUID(), singerID: legacy?.singerID ?? request.singer,
            cleanedURL: cleaned, replacement: true) else { return }
        do {
            try engine.supplyClip(token: request.id, path: audio(of: clip).path)
            neededClip = nil
            singingProgressMessage = "Rendering notes"
        } catch {
            stopSinging()
            problem = error.localizedDescription
        }
    }

    func stopSinging() {
        neededClip = nil
        guard singingBusy else { return }
        singingStopping = true
        engine.cancel()
    }

    private func saveSeedVCConfig() {
        guard !loadingFromDisk else { return }
        if let data = try? JSONEncoder().encode(seedVC) {
            UserDefaults.standard.set(data, forKey: "seedVCConfig")
        }
    }

    func chooseSeedVCDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose your local Seed-VC folder containing inference.py."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let inference = url.appending(path: "inference.py")
        guard FileManager.default.fileExists(atPath: inference.path) else {
            problem = "That folder does not contain inference.py."
            return
        }
        var next = seedVC
        next.directory = url.path
        let fm = FileManager.default
        if next.pythonPath.isEmpty || !fm.isExecutableFile(atPath: next.pythonPath) {
            let candidates = [
                url.deletingLastPathComponent().appending(path: "seed-vc-env/bin/python"),
                url.appending(path: ".venv/bin/python"),
            ]
            if let match = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) {
                next.pythonPath = match.path
            }
        }
        seedVC = next
    }

    func chooseSeedVCPython() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the Python executable inside your Seed-VC environment."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            problem = "The selected file is not executable."
            return
        }
        seedVC.pythonPath = url.path
    }

    func chooseSongGuideFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an optional guide vocal audio file for Seed-VC refinement."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        currentSong.seedVCGuidePath = url.path
    }

    func refineCurrentSongWithSeedVC() {
        guard ready, !singingBusy else { return }
        let config = seedVC
        guard config.isConfigured else {
            problem = "Choose your external Seed-VC folder and Python executable first."
            return
        }
        let song = currentSong
        guard let backing = backingURL(of: song), FileManager.default.fileExists(atPath: backing.path) else {
            problem = "Import a backing track first."
            return
        }
        let targetID = song.defaultClipID ?? voices.first?.id ?? singingClips.first?.id
        let targetURL: URL? = voice(targetID).map { audio(of: $0) }
            ?? singingClip(targetID).map { audio(of: $0) }
        guard let targetURL, FileManager.default.fileExists(atPath: targetURL.path) else {
            problem = "Choose a default singer with a local audio file first."
            return
        }
        let sourcePath: String? = {
            if let guide = song.seedVCGuidePath, !guide.isEmpty,
               FileManager.default.fileExists(atPath: guide) {
                return guide
            }
            if let vocal = song.lastVocalPath, FileManager.default.fileExists(atPath: vocal) {
                return vocal
            }
            return nil
        }()
        guard let sourcePath else {
            problem = "Render a vocal stem or choose a guide vocal first."
            return
        }
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let takeDir = singingTakesFolder.appending(path: "\(song.id)/\(stamp)-seedvc")
        var payload: [String: Any] = [
            "sourceVocal": sourcePath,
            "targetVoice": targetURL.path,
            "backing": backing.path,
            "output": takeDir.path,
            "seedvcPython": config.pythonPath,
            "seedvcDir": config.directory,
            "steps": max(4, min(100, config.steps)),
            "semiToneShift": max(-12, min(12, config.semiToneShift)),
            "cfgRate": 0.7,
            "backingStart": song.backingStart,
            "backingGain": song.backingGain,
            "vocalGain": song.vocalGain,
            "offline": config.offlineOnly,
        ]
        if let end = song.backingEnd, end > song.backingStart {
            payload["backingEnd"] = end
        }
        singingBusy = true
        seedVCRefining = true
        singingStopping = false
        player.stop()
        engine.send("refine_seedvc", payload) { [weak self] event in
            guard let self else { return }
            self.singingBusy = false
            self.seedVCRefining = false
            self.singingStopping = false
            if event.name == "done" {
                let vocal = event.data["vocal"] as? String
                let mix = event.data["mix"] as? String
                let secs = event.data["seconds"] as? Double ?? 0
                if let i = self.songs.firstIndex(where: { $0.id == song.id }) {
                    self.songs[i].lastVocalPath = vocal
                    self.songs[i].lastMixPath = mix
                    self.songs[i].lastDuration = secs
                    self.lastRenderedSongFingerprint[song.id] = songRenderFingerprint(self.songs[i])
                }
                if let mix {
                    self.player.load(URL(fileURLWithPath: mix), key: "sing-mix-\(song.id)",
                                     title: "\(song.displayTitle) (Mix)", detail: "Refined with Seed-VC", play: true)
                }
            } else if event.name == "cancelled" {
                // Clean cancellation — no error alert needed.
            } else {
                self.problem = event.message
            }
        }
    }

    func exportCurrentSong(stem: String, type: String) {
        guard let root else { return }
        let song = currentSong
        guard let source = (stem == "vocal" ? song.lastVocalPath : song.lastMixPath),
              FileManager.default.fileExists(atPath: source) else {
            problem = "Render a mix first."
            return
        }
        let output = root.appending(path: "Output")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let panel = NSSavePanel()
        panel.directoryURL = output
        let label = stem == "vocal" ? "Vocal" : "Mix"
        panel.nameFieldStringValue = "\(song.displayTitle) \(label)"
            .replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + "." + type
        panel.allowedContentTypes = [type == "mp3" ? .mp3 : .wav]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        exporting = true
        engine.send("export_audio", [
            "source": source,
            "path": dest.path,
            "title": "\(song.displayTitle) \(label)",
            "author": current.author,
        ]) { [weak self] event in
            self?.exporting = false
            if event.name == "done" {
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } else {
                self?.problem = event.message
            }
        }
    }

    // MARK: Engine

    private func request(_ project: Project) -> [String: Any] {
        var out: [String: Any] = [
            "language": project.language, "variants": project.takes, "counts": project.takeCount,
            "settings": settings(project.delivery),
        ]
        if let voice = voice(project.voiceID) {
            out["voice"] = ["audio": audio(of: voice).path, "text": voice.text]
        }
        return out
    }

    private func chapterBody(_ chapter: Chapter, in project: Project) -> [String: Any] {
        let assignments: [[String: Any]] = (chapter.assignments ?? []).enumerated().map { index, rule in
            var item: [String: Any] = ["text": rule.text, "occurrence": rule.occurrence, "variant": rule.take,
                                       "count": rule.count, "ruleIndex": index]
            if let pin = rule.pin { item["pin"] = pin }
            if let last = project.fallback(for: rule.text, occurrence: rule.occurrence, in: chapter,
                                           voiceID: rule.voiceID) { item["last"] = last }
            if let voice = voice(rule.voiceID) {
                item["voice"] = ["audio": audio(of: voice).path, "text": voice.text]
            } else {
                item["voice"] = NSNull()
            }
            return item
        }
        var result: [String: Any] = ["text": chapter.text, "ending": project.ends(chapter), "assignments": assignments]
        if let previousText = chapter.previousText { result["previousText"] = previousText }
        if let kept = chapter.provenKept { result["kept"] = kept }
        if let review = chapter.review { result["review"] = review.map { ["text": $0.text, "occurrence": $0.occurrence] } }
        return result
    }

    private func body(_ project: Project, _ scope: Scope) -> [String: Any] {
        var out = request(project)
        out["chapters"] = (scope == .chapter ? [project.chapter] : project.chapters)
            .map { chapterBody($0, in: project) }
        let scoped = (scope == .chapter ? [project.chapter] : project.chapters).flatMap { passages[$0.id] ?? [] }
        out["readings"] = project.readingChoices(for: Set(scoped.map(\.text)))
        return out
    }

    /// Settings that readings from before the list may have used: the current ones, every style and Custom.
    private func likelySettings(_ project: Project) -> [(Delivery, Voice)] {
        var deliveries = [project.delivery]
        for delivery in NarrationStyle.allCases.map(\.settings.delivery) + [project.customDelivery?.delivery].compactMap({ $0 })
        where !deliveries.contains(delivery) { deliveries.append(delivery) }
        return voices.flatMap { voice in deliveries.map { ($0, voice) } }
    }

    private func settings(_ delivery: Delivery) -> [String: Any] {
        ["temperature": delivery.temperature, "top_p": delivery.topP,
         "top_k": Int(delivery.topK), "repetition_penalty": delivery.repetition]
    }

    /// Refreshes the passage list of every chapter whose text, voice or settings changed.
    func planCurrent(force: Bool = false, containing text: String? = nil) {
        guard ready, let project = projects.first(where: { $0.id == currentID }) else { return }
        for chapter in project.chapters {
            // Row indices refer to the planned text. Hide old rows as soon as the text changes.
            if passageText[chapter.id] != chapter.text { passages[chapter.id] = nil }
            var hasher = Hasher()
            hasher.combine(chapter)
            hasher.combine(project.language)
            hasher.combine(project.ends(chapter))
            hasher.combine(project.delivery)
            hasher.combine(project.takes)
            hasher.combine(project.pins)
            hasher.combine(voice(project.voiceID))
            for rule in chapter.assignments ?? [] { hasher.combine(voice(rule.voiceID)) }
            let key = hasher.finalize()
            let touched = text.map { text in passages[chapter.id]?.contains { $0.text == text } ?? false } ?? false
            guard force || touched || planned[chapter.id] != key else { continue }
            planned[chapter.id] = key
            plan(chapter, in: project, delay: !force && !touched)
        }
    }

    private func plan(_ chapter: Chapter, in project: Project, delay: Bool) {
        let id = chapter.id
        planTasks[id]?.cancel()
        let number = (planNumber[id] ?? 0) + 1
        planNumber[id] = number
        planTasks[id] = Task {
            if delay { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            var body = request(project).merging(chapterBody(chapter, in: project)) { _, value in value }
            let prefix = project.readingKey("")
            body["readings"] = (project.pins ?? [:]).reduce(into: [String: [String: String]]()) { out, pin in
                if pin.key.hasPrefix(prefix) { out[String(pin.key.dropFirst(prefix.count))] = ["pin": pin.value] }
            }
            // Once per chapter and launch, look for readings made before the project listed them.
            let searched = "\(project.language)|\(id)"
            let search = searchedChapters.contains(searched) ? [] : likelySettings(project)
            body["search"] = search.map { delivery, voice in
                ["settings": settings(delivery), "voice": ["audio": audio(of: voice).path, "text": voice.text]] as [String: Any]
            }
            engine.send("plan", body) { event in
                guard self.planNumber[id] == number else { return }
                if event.name == "error" { self.problem = event.message; return }
                if let rules = event.data["assignments"] as? [[String: Any]],
                   let i = self.projects.firstIndex(where: { $0.id == project.id }),
                   let j = self.projects[i].editions[project.language]?.firstIndex(of: chapter) {
                    self.projects[i].applyAssignments(
                        rules, review: event.data["review"] as? [[String: Any]] ?? [],
                        toChapter: j, language: project.language)
                }
                self.searchedChapters.insert(searched)
                let items = event.data["passages"] as? [[String: Any]] ?? []
                guard let i = self.projects.firstIndex(where: { $0.id == project.id }) else { return }
                var next = self.projects[i]
                // The project may have switched language since.
                let shown = next.language
                next.language = project.language
                guard let latest = next.chapters.first(where: { $0.id == id }), latest.text == chapter.text else { return }
                self.passages[id] = readPlan(items, for: latest, in: &next, search: search.map { ($0, $1.id) }, cache: self.cache)
                self.passageText[id] = chapter.text
                next.language = shown
                if next != self.projects[i] { self.projects[i] = next }
            }
        }
    }

    func passages(_ scope: Scope) -> [Passage] {
        let project = current
        return scope == .chapter ? passages[project.chapter.id] ?? [] : project.chapters.flatMap { passages[$0.id] ?? [] }
    }

    func complete(_ scope: Scope) -> Bool {
        let project = current
        return (scope == .chapter ? [project.chapter] : project.chapters).allSatisfy {
            guard let list = passages[$0.id], !list.isEmpty else { return false }
            return list.allSatisfy { $0.file != nil }
        }
    }

    private func start(_ project: Project, _ body: [String: Any], title: String, total: Int,
                       undo: (() -> Void)? = nil, finish: (() -> Void)? = nil, then: (() -> Void)? = nil) {
        guard job == nil else { return }
        guard voice(project.voiceID) != nil else {
            undo?()
            finish?()
            problem = "Choose a voice sample first, or record one."
            return
        }
        player.stop()
        listenNumber += 1
        job = Job(projectID: project.id, title: title, total: max(total, 1))
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Generating narration")
        engine.send("generate", body) { [weak self] event in
            guard let self else { return }
            let text = event.data["text"] as? String
            switch event.name {
            case "loading": self.job?.loading = true
            case "reading":
                self.job?.loading = false
                self.job?.reading = text
            case "passage":
                self.job?.finished += 1
                self.job?.reading = nil
                self.planCurrent(containing: text)
            default:
                if let activity = self.activity { ProcessInfo.processInfo.endActivity(activity) }
                self.activity = nil
                self.job = nil
                if event.name != "done" { undo?() }
                finish?()
                if event.name == "error" { self.problem = event.message }
                self.planCurrent(force: true)
                if event.name == "done" { then?() }
            }
        }
    }

    /// Reads whatever isn't saved yet, then puts the result in the player.
    func generate(_ scope: Scope) {
        let project = current
        if scope == .project, project.chapters.contains(where: { $0.text.allSatisfy(\.isWhitespace) }) {
            problem = "Fill in or remove empty chapters first."
            return
        }
        let inputs = audioInputs(project, scope)
        start(project, body(project, scope), title: name(project, scope), total: passages(scope).count, then: { [weak self] in
            self?.listen(project, scope, inputs: inputs, play: false)
        })
    }

    func confirmVoice(of passage: Passage) {
        var project = current
        project.chapters[project.index].confirmVoice(of: passage)
        current = project
    }

    func assign(_ voiceID: UUID?, to passage: Passage) {
        var project = current
        project.chapters[project.index].assign(voiceID, to: passage)
        player.stop()
        passages[project.chapter.id]?[passage.id].current = false
        current = project
    }

    func generate(passage: Passage) {
        let project = current
        var body = body(project, .chapter)
        body["onlyIndex"] = passage.id
        start(project, body, title: "One passage", total: 1)
    }

    /// Reads a selection, or the opening passage, and plays it.
    func preview(_ text: String) {
        let project = current
        var body = request(project)
        if project.chapter.assignments?.isEmpty == false {
            body = self.body(project, .chapter)
            body["preview"] = ["text": text, "prefix": selected.isEmpty ? "" : selectionPrefix]
        } else {
            body["text"] = text
            body["ending"] = false
        }
        let inputs = audioInputs(project, .chapter)
        start(project, body, title: "Preview", total: 1, then: { [weak self] in
            self?.listen(project, .chapter, inputs: inputs, preview: body, play: true)
        })
    }

    func stop() {
        guard job != nil else { return }
        job?.stopping = true
        engine.cancel()
    }

    /// Uses a saved reading for this passage. The project's settings stay as they are.
    func select(_ reading: Reading, for passage: Passage) {
        var project = current
        project.select(reading, for: passage)
        current = project
        // A pick may change only the history, which the plan key leaves out.
        planCurrent(containing: passage.text)
    }

    /// Reads a passage again with the current settings. Every earlier reading is kept.
    func retake(_ passage: Passage) {
        guard job == nil else { return }
        var project = current
        let text = passage.text, before = project, old = project.chapter
        project.startTake(of: passage)
        let started = project.chapter.assignment(for: passage)
        current = project
        var body = body(project, .chapter)
        body["onlyIndex"] = passage.id
        let id = project.id
        start(project, body, title: "New take", total: 1, undo: { [weak self] in
            guard let self, let i = self.projects.firstIndex(where: { $0.id == id }) else { return }
            if let previous = old.assignment(for: passage), let started {
                guard let j = self.projects[i].editions[project.language]?.firstIndex(where: { $0.id == old.id }) else { return }
                self.projects[i].editions[project.language]?[j].undoTake(from: started, to: previous)
                return
            }
            self.projects[i].takes[text] = before.takes[text]
            self.projects[i].takeCount[text] = before.takeCount[text]
            let key = before.readingKey(text)
            var pins = self.projects[i].pins ?? [:]
            pins[key] = before.pins?[key]
            self.projects[i].pins = pins.isEmpty ? nil : pins
        }, finish: { [weak self] in
            guard let self, let token = started?.retakeID,
                  let i = self.projects.firstIndex(where: { $0.id == id }),
                  let j = self.projects[i].editions[project.language]?.firstIndex(where: { $0.id == old.id }) else { return }
            self.projects[i].editions[project.language]?[j].finishTake(token)
        })
    }

    // MARK: Listening and exporting

    private func name(_ project: Project, _ scope: Scope) -> String {
        scope == .chapter && project.chapters.count > 1 ? project.chapter.name : project.displayTitle
    }

    private func export(_ project: Project, _ body: [String: Any], title: String, to url: URL,
                        then: @escaping (URL) -> Void) {
        var body = body
        body["path"] = url.path
        body["speed"] = project.speed
        body["pauses"] = project.pauses
        body["title"] = title
        body["author"] = project.author
        if let cover = project.cover { body["cover"] = cover }
        exporting = true
        engine.send("export", body) { [weak self] event in
            self?.exporting = false
            if event.name == "done" { then(url) } else { self?.problem = event.message }
        }
    }

    /// Everything that decides how passages sound. Pace and pauses are applied on export, so they're left out.
    /// Planning may renumber or reorder voice rules without changing the audio, so their order is ignored.
    private func audioInputs(_ project: Project, _ scope: Scope) -> NSDictionary {
        var out = request(project)
        out["defaultVoiceID"] = project.voiceID?.uuidString
        out["pins"] = project.pins ?? [:]
        var voiceIDs = [project.voiceID]
        out["chapters"] = (scope == .chapter ? [project.chapter] : project.chapters).map { chapter -> [String: Any] in
            let rules = (chapter.assignments ?? []).sorted { ($0.text, $0.occurrence) < ($1.text, $1.occurrence) }
            voiceIDs += rules.map { rule -> UUID? in rule.voiceID }
            return ["id": chapter.id.uuidString, "text": chapter.text, "ending": project.ends(chapter),
                    "rules": rules.map { rule -> [Any] in
                        [rule.text, rule.occurrence, rule.take, voice(rule.voiceID)?.text ?? "", rule.voiceID.uuidString,
                         rule.pin ?? ""]
                    }]
        }
        // A trimmed or replaced recording can keep its file name.
        out["recordings"] = voiceIDs.map { id -> Any in
            guard let voice = voice(id),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: audio(of: voice).path),
                  let modified = attributes[.modificationDate] as? Date else { return NSNull() }
            return modified
        }
        return out as NSDictionary
    }

    /// The project as it is now, if it's still on screen and its audio still matches `inputs`.
    private func compatible(_ project: Project, _ scope: Scope, _ inputs: NSDictionary) -> Project? {
        guard currentID == project.id else { return nil }
        let now = current
        guard now.language == project.language, scope == .project || now.chapter.id == project.chapter.id,
              audioInputs(now, scope) == inputs else { return nil }
        return now
    }

    /// Joins saved passages and puts them in the player, unless they're out of date or something else is playing.
    private func listen(_ project: Project, _ scope: Scope, inputs: NSDictionary,
                        preview: [String: Any]? = nil, play: Bool) {
        listenNumber += 1
        let number = listenNumber
        guard let now = compatible(project, scope, inputs), !player.playing else { return }
        // The export overwrites the file behind this key.
        if player.key == "joined" { player.stop() }
        let title = preview == nil ? name(now, scope) : "Preview"
        let code = now.language.uppercased()
        export(now, preview ?? body(now, scope), title: title, to: cache.appending(path: "app-preview.wav")) { [weak self] url in
            guard let self, self.listenNumber == number,
                  let latest = self.compatible(project, scope, inputs) else { return }
            if latest.speed != now.speed || latest.pauses != now.pauses {
                self.listen(project, scope, inputs: inputs, preview: preview, play: play)
                return
            }
            guard !self.player.playing else { return }
            let chapters = scope == .chapter ? [latest.chapter] : latest.chapters
            self.joinedAudio = JoinedAudio(projectID: latest.id, chapterIDs: Set(chapters.map(\.id)))
            self.player.load(url, key: "joined", title: title, detail: "\(latest.displayTitle) · \(code)", play: play)
        }
    }

    func load(_ project: Project, _ scope: Scope, play: Bool) {
        player.stop()
        listen(project, scope, inputs: audioInputs(project, scope), play: play)
    }

    func narrationActions(wholeProject: Bool) -> NarrationActions {
        let scope: Scope = wholeProject ? .project : .chapter
        return NarrationActions(wholeProject: wholeProject, selected: selected,
                                chapterPassages: passages(.chapter), scopePassages: passages(scope),
                                complete: complete(scope), busy: job != nil || exporting)
    }

    /// Plays a finished chapter or project, otherwise generates what is missing.
    func performPrimary(_ actions: NarrationActions) {
        if actions.complete { load(current, actions.scope, play: true) } else { generate(actions.scope) }
    }

    var canRenderCurrentSong: Bool {
        canRenderMix(busy: singingBusy, exporting: exporting, hasBacking: backingURL(of: currentSong) != nil,
                     hasClips: !singingClips.isEmpty, hasVoices: !voices.isEmpty)
    }

    func exportFile(_ scope: Scope, type: String, passage: Passage? = nil) {
        guard let root else { return }
        let project = current
        var title = name(project, scope)
        var request = body(project, scope)
        if let passage {
            guard scope == .chapter, passages(.chapter).contains(passage), passage.file != nil else { return }
            title += " · Passage \(passage.id + 1)"
            request["onlyIndex"] = passage.id
        }
        let output = root.appending(path: "Output")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let panel = NSSavePanel()
        panel.directoryURL = output
        let file = "\(title) \(project.language.uppercased())"
        panel.nameFieldStringValue = file.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + "." + type
        panel.allowedContentTypes = [type == "mp3" ? .mp3 : .wav]
        let older = (passage.map { [$0] } ?? passages(scope)).filter(\.outdated).count
        if older > 0 {
            panel.message = older == 1 ? "1 passage uses a take from earlier settings."
                : "\(older) passages use takes from earlier settings."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(project, request, title: title, to: url) {
            NSWorkspace.shared.activateFileViewerSelecting([$0])
        }
    }

    func showOutput() {
        guard let root else { return }
        let output = root.appending(path: "Output")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        NSWorkspace.shared.open(output)
    }
}
