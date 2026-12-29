import Foundation

// Compile against the production project models without instantiating Store,
// touching the user's library, launching SwiftUI or requesting the microphone.
@main
struct NativeSmoke {
    static func main() throws {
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
        let legacy = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(first))
        precondition(legacy.assignments == nil)
        var edited = loaded.chapter
        edited.edit("New text")
        edited.edit("New text again")
        precondition(edited.previousText == loaded.chapter.text)
        edited.applyAssignments([["ruleIndex": 0, "text": "New text again", "occurrence": 0]])
        precondition(edited.previousText == nil && edited.assignments?.first?.voiceID == voice)
        precondition(edited.assignments?.first?.text == edited.text)
        print("Native chapter names, language switching, ending and project persistence passed.")
    }
}
