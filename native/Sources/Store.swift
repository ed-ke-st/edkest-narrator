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
}

struct Chapter: Codable, Identifiable, Hashable {
    var id = UUID()
    var text = ""
    var assignments: [VoiceAssignment]?
    var previousText: String?

    mutating func edit(_ newText: String) {
        if assignments?.isEmpty == false && previousText == nil && text != newText {
            previousText = text
        }
        text = newText
    }

    mutating func applyAssignments(_ items: [[String: Any]]) {
        let old = assignments ?? []
        let updated: [VoiceAssignment] = items.compactMap { item in
            guard let index = item["ruleIndex"] as? Int, old.indices.contains(index),
                  let text = item["text"] as? String, let occurrence = item["occurrence"] as? Int else { return nil }
            let rule = old[index]
            if text == rule.text { return VoiceAssignment(text: text, occurrence: occurrence, voiceID: rule.voiceID,
                                                            take: rule.take, count: rule.count) }
            return VoiceAssignment(text: text, occurrence: occurrence, voiceID: rule.voiceID)
        }
        assignments = updated.isEmpty ? nil : updated
        previousText = nil
    }

    func assignment(for passage: Passage) -> VoiceAssignment? {
        assignments?.first { $0.text == passage.text && $0.occurrence == passage.occurrence }
    }

    mutating func assign(_ voiceID: UUID?, to passage: Passage) {
        var rules = assignments ?? []
        rules.removeAll { $0.text == passage.text && $0.occurrence == passage.occurrence }
        if let voiceID {
            rules.append(VoiceAssignment(text: passage.text, occurrence: passage.occurrence, voiceID: voiceID))
        }
        assignments = rules.isEmpty ? nil : rules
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

enum Scope { case chapter, project }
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
    var id: Int
    var text: String
    var occurrence: Int
    var file: String?
    var seconds: Double?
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

    let engine = Engine()
    let player = Player()
    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var planTasks: [UUID: Task<Void, Never>] = [:]
    private var planNumber: [UUID: Int] = [:]
    private var planned: [UUID: Int] = [:]
    private var loadingFromDisk = false
    private var activity: NSObjectProtocol?

    private var library: URL { root!.appending(path: "Narrator Library") }
    private var voicesFolder: URL { library.appending(path: "Voices") }
    private var projectsFolder: URL { library.appending(path: "Projects") }
    var cache: URL { root!.appending(path: "Cache") }

    init() {
        let data = URL.applicationSupportDirectory.appending(path: "EdKest Narrator")
        open(data)
    }

    private func open(_ url: URL) {
        root = url
        let files = FileManager.default
        let firstRun = !files.fileExists(atPath: projectsFolder.path)
        for folder in [url, voicesFolder, projectsFolder, cache] {
            try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        loadingFromDisk = true
        voices = contents(voicesFolder).compactMap { decode(Voice.self, $0.appending(path: "voice.json")) }
            .sorted { $0.created < $1.created }
        projects = contents(projectsFolder).filter { $0.pathExtension == "json" }
            .compactMap { decode(Project.self, $0) }.sorted { $0.created < $1.created }
        loadingFromDisk = false
        if firstRun {
            addEarlierScripts()
        }
        if projects.isEmpty { newProject() }
        let last = UserDefaults.standard.string(forKey: "project").flatMap(UUID.init)
        currentID = projects.first { $0.id == last }?.id ?? projects.first?.id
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
        do { try encoder.encode(value).write(to: url, options: .atomic) }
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
    func addVoice(name: String, text: String, from source: URL) -> Voice? {
        let voice = Voice(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                          text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                          file: "recording." + source.pathExtension.lowercased())
        do {
            let folder = voicesFolder.appending(path: voice.id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: folder.appending(path: voice.file))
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

    func deleteProject(_ project: Project) {
        saveTasks[project.id]?.cancel()
        saveTasks[project.id] = nil
        let file = projectsFolder.appending(path: "\(project.id).json")
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            catch { problem = error.localizedDescription; return }
        }
        if job?.projectID == project.id { stop() }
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
            if player.key == "joined", id == currentID, let last = before[id],
               last.speed != project.speed || last.pauses != project.pauses || last.takes != project.takes
                || last.delivery != project.delivery || last.voiceID != project.voiceID
                || last.editions != project.editions { player.stop() }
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
        saveTasks[id] = nil
        if let project = projects.first(where: { $0.id == id }) {
            encode(project, to: projectsFolder.appending(path: "\(id).json"))
        }
        saving = !saveTasks.isEmpty
    }

    func saveNow() { for id in Array(saveTasks.keys) { save(id) } }

    // MARK: Engine

    private func request(_ project: Project) -> [String: Any] {
        var out: [String: Any] = [
            "language": project.language, "variants": project.takes,
            "settings": ["temperature": project.delivery.temperature, "top_p": project.delivery.topP,
                         "top_k": Int(project.delivery.topK), "repetition_penalty": project.delivery.repetition],
        ]
        if let voice = voice(project.voiceID) {
            out["voice"] = ["audio": audio(of: voice).path, "text": voice.text]
        }
        return out
    }

    private func chapterBody(_ chapter: Chapter, in project: Project) -> [String: Any] {
        let assignments: [[String: Any]] = (chapter.assignments ?? []).enumerated().map { index, rule in
            var item: [String: Any] = ["text": rule.text, "occurrence": rule.occurrence, "variant": rule.take, "ruleIndex": index]
            if let voice = voice(rule.voiceID) {
                item["voice"] = ["audio": audio(of: voice).path, "text": voice.text]
            } else {
                item["voice"] = NSNull()
            }
            return item
        }
        var result: [String: Any] = ["text": chapter.text, "ending": project.ends(chapter), "assignments": assignments]
        if let previousText = chapter.previousText { result["previousText"] = previousText }
        return result
    }

    private func body(_ project: Project, _ scope: Scope) -> [String: Any] {
        var out = request(project)
        out["chapters"] = (scope == .chapter ? [project.chapter] : project.chapters)
            .map { chapterBody($0, in: project) }
        return out
    }

    /// Refreshes the passage list of every chapter whose text, voice or settings changed.
    func planCurrent(force: Bool = false, containing text: String? = nil) {
        guard ready, let project = projects.first(where: { $0.id == currentID }) else { return }
        for chapter in project.chapters {
            var hasher = Hasher()
            hasher.combine(chapter)
            hasher.combine(project.language)
            hasher.combine(project.ends(chapter))
            hasher.combine(project.delivery)
            hasher.combine(project.takes)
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
            let body = request(project).merging(chapterBody(chapter, in: project)) { _, value in value }
            engine.send("plan", body) { event in
                guard self.planNumber[id] == number else { return }
                if event.name == "error" { self.problem = event.message; return }
                if let rules = event.data["assignments"] as? [[String: Any]],
                   let i = self.projects.firstIndex(where: { $0.id == project.id }),
                   let j = self.projects[i].editions[project.language]?.firstIndex(of: chapter) {
                    self.projects[i].editions[project.language]?[j].applyAssignments(rules)
                }
                let items = event.data["passages"] as? [[String: Any]] ?? []
                self.passages[id] = items.enumerated().map { i, item in
                    Passage(id: i, text: item["text"] as? String ?? "",
                            occurrence: item["occurrence"] as? Int ?? 0,
                            file: item["file"] as? String, seconds: item["seconds"] as? Double)
                }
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
                       undo: (() -> Void)? = nil, then: (() -> Void)? = nil) {
        guard job == nil else { return }
        guard voice(project.voiceID) != nil else {
            undo?()
            problem = "Choose a voice sample first, or record one."
            return
        }
        player.stop()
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
        start(project, body(project, scope), title: name(project, scope), total: passages(scope).count, then: { [weak self] in
            self?.load(project, scope, play: false)
        })
    }

    func assign(_ voiceID: UUID?, to passage: Passage) {
        var project = current
        project.chapters[project.index].assign(voiceID, to: passage)
        player.stop()
        passages[project.chapter.id]?[passage.id].file = nil
        passages[project.chapter.id]?[passage.id].seconds = nil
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
        start(project, body, title: "Preview", total: 1, then: { [weak self] in
            self?.listen(project, body, title: "Preview", play: true)
        })
    }

    func stop() {
        guard job != nil else { return }
        job?.stopping = true
        engine.cancel()
    }

    func selectTake(_ take: Int, for passage: Passage) {
        var project = current
        if let i = project.chapter.assignments?.firstIndex(where: {
            $0.text == passage.text && $0.occurrence == passage.occurrence
        }) {
            project.chapters[project.index].assignments?[i].take = take
        } else {
            project.takes[passage.text] = take
        }
        current = project
    }

    func retake(_ passage: Passage) {
        guard job == nil else { return }
        var project = current
        let text = passage.text
        let oldChapter = project.chapter
        let (oldTake, oldCount) = (project.takes[text], project.takeCount[text])
        let next = oldCount ?? 1
        if let i = oldChapter.assignments?.firstIndex(where: {
            $0.text == text && $0.occurrence == passage.occurrence
        }), var rule = oldChapter.assignments?[i] {
            rule.take = rule.count
            rule.count += 1
            project.chapters[project.index].assignments?[i] = rule
        } else {
            project.takes[text] = next
            project.takeCount[text] = next + 1
        }
        current = project
        var body = body(project, .chapter)
        body["onlyIndex"] = passage.id
        let id = project.id
        start(project, body, title: "New take", total: 1, undo: { [weak self] in
            guard let self, let i = self.projects.firstIndex(where: { $0.id == id }) else { return }
            if oldChapter.assignment(for: passage) != nil {
                guard let j = self.projects[i].editions[project.language]?.firstIndex(where: { $0.id == oldChapter.id }) else { return }
                self.projects[i].editions[project.language]?[j].assignments = oldChapter.assignments
                return
            }
            self.projects[i].takes[text] = oldTake
            self.projects[i].takeCount[text] = oldCount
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

    private func listen(_ project: Project, _ body: [String: Any], title: String, play: Bool) {
        player.stop()
        let code = project.language.uppercased()
        export(project, body, title: title, to: cache.appending(path: "app-preview.wav")) { [weak self] url in
            self?.player.load(url, key: "joined", title: title, detail: "\(project.displayTitle) · \(code)", play: play)
        }
    }

    func load(_ project: Project, _ scope: Scope, play: Bool) {
        listen(project, body(project, scope), title: name(project, scope), play: play)
    }

    func exportFile(_ scope: Scope, type: String) {
        guard let root else { return }
        let project = current
        let title = name(project, scope)
        let output = root.appending(path: "Output")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let panel = NSSavePanel()
        panel.directoryURL = output
        let file = "\(title) \(project.language.uppercased())"
        panel.nameFieldStringValue = file.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression) + "." + type
        panel.allowedContentTypes = [type == "mp3" ? .mp3 : .wav]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(project, body(project, scope), title: title, to: url) {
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
