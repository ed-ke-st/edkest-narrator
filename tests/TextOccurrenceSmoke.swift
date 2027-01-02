// Compile alongside native/Sources/Engine.swift.
import Foundation

@main
struct TextOccurrenceSmoke {
    // Each token below is a single composed character. Use their explicit
    // boundaries as an oracle independent of the production Swift iterator.
    static func checkSelectionMatrix() {
        let tokens = ["🧑🏽‍💻", " ", "n", "o", "w", "\r\n", "🇫🇮", "e\u{301}", "\t",
                      "n", "o", "w", "。", "д", "а", " ", "中", "1\u{FE0F}\u{20E3}"]
        let text = tokens.joined()
        let raw = text as NSString
        var boundaries = Set([0])
        var offset = 0
        for token in tokens {
            offset += (token as NSString).length
            boundaries.insert(offset)
        }
        var accepted = 0
        var rejected = 0
        for start in 0...raw.length {
            for end in start...raw.length {
                let range = NSRange(location: start, length: end - start)
                let occurrence = TextOccurrence(source: text, range: range)
                guard boundaries.contains(start), boundaries.contains(end),
                      !raw.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    precondition(occurrence == nil, "Accepted partial or empty selection at \(range)")
                    rejected += 1
                    continue
                }
                let selected = occurrence!
                precondition(selected.range(in: text) == range)
                let offsets = boundaries.sorted()
                let left = offsets.firstIndex(of: start)!
                let right = offsets.firstIndex(of: end)!
                for radius in [0, 1, 3, tokens.count] {
                    let preview = selected.context(in: text, radius: radius)!
                    let low = offsets[max(0, left - radius)]
                    let high = offsets[min(tokens.count, right + radius)]
                    let expected = raw.substring(with: NSRange(location: low, length: high - low))
                    precondition(preview.text.utf16.elementsEqual(expected.utf16))
                    precondition(preview.highlight == NSRange(location: start - low, length: end - start))
                }
                let scalars = Array(text.unicodeScalars)
                let span = selected.scalarRange(in: text)!
                precondition(scalars[span].elementsEqual(raw.substring(with: range).unicodeScalars))
                precondition(selected.spelling(in: text)!.utf16.elementsEqual(raw.substring(with: range).utf16))
                precondition(selected.range(in: text.replacingOccurrences(of: "д", with: "т")) == nil)
                precondition(selected.range(in: text.precomposedStringWithCanonicalMapping) == nil)
                accepted += 1
            }
        }
        print("Selection matrix passed: \(accepted) valid, \(rejected) rejected")
    }

    static func checkSavedSelection() throws {
        let source = "🙂 now now"
        let second = NSRange(location: 7, length: 3)
        let selection = TextOccurrence(source: source, range: second)!
        let data = try JSONEncoder().encode(selection)
        let decoder = JSONDecoder()
        let saved = try decoder.decode(TextOccurrence.self, from: data)
        precondition(saved.range(in: source) == second)
        precondition(saved.scalarRange(in: source) == 6..<9)
        precondition(saved.scalarRange(in: "🙂 now now now") == nil)
        precondition(saved.spelling(in: source) == "now")
        precondition(saved.range(in: "🙂 now") == nil)
        precondition(saved.range(in: "🙂 now now now") == nil)
        let fields = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for (key, value) in [("length", Int.max as Any), ("location", -1 as Any),
                             ("location", 1 as Any), ("location", 3 as Any),
                             ("scalarStart", 2 as Any), ("spelling", "new" as Any),
                             ("source", "🙂 now new" as Any)] {
            var broken = fields
            broken[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: broken)
            precondition((try? decoder.decode(TextOccurrence.self, from: bytes)) == nil)
        }
    }

    static func main() throws {
        try checkSavedSelection()
        checkSelectionMatrix()
        let line = "Now or never, now."
        let second = NSRange(location: 14, length: 3)
        let selected = TextOccurrence(source: line, range: second)!
        precondition(selected.context(in: line, radius: -1) == nil)
        precondition(selected.context(in: line + " ", radius: 2) == nil)
        precondition(selected.context(in: line, radius: Int.max)?.highlight == second)
        precondition(selected.range(in: line) == second)
        precondition(selected.spelling(in: line) == "now")
        precondition(selected.range(in: "Now, now.") == nil)
        precondition(selected.spelling(in: line + " ") == nil)
        let accented = "e\u{301}"
        let whole = TextOccurrence(source: accented, range: NSRange(location: 0, length: 2))!
        precondition(whole.range(in: "é") == nil)
        for (text, start, count) in [(line, 1, Int.max), (line, NSNotFound, 1),
                                     (line, -1, 2), (line, 0, 0), (line, 3, 1),
                                     ("🙂", 0, 1), (accented, 0, 1), ("\r\n", 1, 1)] {
            precondition(TextOccurrence(source: text, range: NSRange(location: start, length: count)) == nil)
        }
    }
}
