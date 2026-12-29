import Combine
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@main
struct NarratorApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var store = Store()

    var body: some Scene {
        Window("EdKest Narrator", id: "main") {
            RootView()
                .environmentObject(store)
                .environmentObject(store.player)
                .frame(minWidth: 980, minHeight: 680)
                .onAppear { delegate.store = store }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1250, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") { store.newProject() }.keyboardShortcut("n")
                Button("New Chapter") { store.addChapter() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Import Text…") { store.importText() }.keyboardShortcut("o")
                Divider()
                Button("Record Voice Sample…") { store.sheet = .record }.keyboardShortcut("r")
            }
        }
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    weak var store: Store?
    func applicationDidFinishLaunching(_ notification: Notification) { signal(SIGPIPE, SIG_IGN) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store?.saveNow()
        guard store?.job != nil else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop this reading and quit?"
        alert.informativeText = "Finished passages are saved, so you can carry on next time."
        alert.addButton(withTitle: "Keep Reading")
        alert.addButton(withTitle: "Stop and Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        Group {
            if !store.ready {
                SetupView()
            } else {
                VStack(spacing: 0) {
                    Color.rule.frame(height: 1)
                    HStack(spacing: 0) {
                        Sidebar().frame(width: 240)
                        Color.rule.frame(width: 1)
                        EditorView().frame(maxWidth: .infinity)
                        Color.rule.frame(width: 1)
                        SettingsPanel().frame(width: 310)
                    }
                    Color.rule.frame(height: 1)
                    PlayerBar()
                }
                .toolbar { HeaderBar(store: store) }
            }
        }
        .toolbarBackground(Color.paper, for: .windowToolbar)
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .tint(Color.accent)
        .sheet(item: $store.sheet) { VoiceEditor(mode: $0) }
        .alert("Narrator", isPresented: .init(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") {}
        } message: { Text(store.problem ?? "") }
    }
}

struct SetupView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 16) {
            Text("Set up the voice engine").font(.title2.bold())
            Text("Set Up installs speech packages in Application Support. You need uv or Python 3.11–3.13. The voice model, about 2.5 GB, downloads the first time you generate. Your voice and text stay on this Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            Button(store.setupRunning ? "Setting Up…" : "Set Up") { store.runSetup() }
                .buttonStyle(.borderedProminent).disabled(store.setupRunning)
            if !store.setupLog.isEmpty {
                ScrollView {
                    Text(store.setupLog).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                .defaultScrollAnchor(.bottom).frame(maxWidth: 640, maxHeight: 240)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            }
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HeaderBar: ToolbarContent {
    @ObservedObject var store: Store
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { brand }.sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) { actions }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { brand }
            ToolbarItem { Spacer() }
            ToolbarItem(placement: .primaryAction) { actions }
        }
    }
    private var brand: some View {
        HStack(spacing: 9) {
            Image(systemName: "waveform").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.accent)
                .accessibilityHidden(true)
            (Text("EdKest ").fontWeight(.semibold) + Text("Narrator")).font(.system(size: 19)).kerning(-0.6)
        }
        .foregroundStyle(Color.ink).fixedSize().padding(.leading, 8)
    }
    private var actions: some View {
        HStack(spacing: 14) {
            Text(store.saving ? "Saving…" : "Saved on this Mac").font(.system(size: 12)).foregroundStyle(Color.soft)
            Button { store.showOutput() } label: { Label("Output", systemImage: "folder").labelStyle(.titleAndIcon) }
                .buttonStyle(Outlined(height: 30)).help("Show exported audio in Finder")
        }
        .fixedSize().padding(.trailing, 6)
    }
}

// MARK: Projects and chapters

struct Sidebar: View {
    @EnvironmentObject var store: Store
    @State private var deleting: Project?
    @State private var removing: Chapter?

    var body: some View {
        let project = store.current
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading("Project")
                Spacer()
                Button { store.newProject() } label: { Image(systemName: "plus").font(.system(size: 14)) }
                    .buttonStyle(Quiet()).help("New project").accessibilityLabel("New project")
            }
            .padding(.leading, 6).padding(.bottom, 6)
            Select(label: "Project", value: project.displayTitle) {
                ForEach(store.projects) { item in
                    Button { store.currentID = item.id } label: {
                        if item.id == project.id { Label(item.displayTitle, systemImage: "checkmark") } else { Text(item.displayTitle) }
                    }
                }
                Divider()
                Button("Delete “\(project.displayTitle)”…", role: .destructive) { deleting = project }
            }
            editions(project).padding(.top, 12).padding(.bottom, 20)
            HStack {
                Heading("Chapters")
                Spacer()
                Button { store.addChapter() } label: { Image(systemName: "plus").font(.system(size: 14)) }
                    .buttonStyle(Quiet()).help("Add chapter").accessibilityLabel("Add chapter")
            }
            .padding(.leading, 6).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(project.chapters.enumerated()), id: \.element.id) { i, chapter in
                        row(chapter, i, project)
                    }
                }
            }
            .padding(.horizontal, -4)
            Button { store.importText() } label: { Label("Import text", systemImage: "doc.text") }
                .buttonStyle(Outlined(height: 38, fill: true)).padding(.top, 12)
        }
        .padding(.horizontal, 15).padding(.top, 16).padding(.bottom, 20)
        .frame(maxHeight: .infinity).background(Color.tint)
        .confirmationDialog("Move “\(deleting?.displayTitle ?? "")” to the Trash?",
                            isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { item in
            Button("Move to Trash", role: .destructive) { store.deleteProject(item) }
        } message: { _ in Text("Files you've exported stay where they are.") }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?",
                            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { item in
            Button("Remove Chapter", role: .destructive) { store.removeChapter(item) }
        } message: { _ in Text("Its text is deleted from this project. This can't be undone.") }
    }

    private func editions(_ project: Project) -> some View {
        let used = languages.filter { project.editions[$0.code] != nil }
        return HStack(spacing: 6) {
            if used.count <= 2 {
                Segments(items: used.map { ($0.code, $0.name) },
                         selection: Binding(get: { project.language }, set: { store.setLanguage($0) }))
            } else {
                Select(label: "Language", value: languages.first { $0.code == project.language }?.name ?? "") {
                    ForEach(used, id: \.code) { item in Button(item.name) { store.setLanguage(item.code) } }
                }
            }
            Menu {
                Section("Add a language") {
                    ForEach(languages.filter { project.editions[$0.code] == nil }, id: \.code) { item in
                        Button(item.name) { store.setLanguage(item.code) }
                    }
                }
            } label: { Image(systemName: "globe").font(.system(size: 14)).foregroundStyle(Color.soft).frame(width: 24, height: 28) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Add another language").accessibilityLabel("Add a language")
        }
    }

    private func row(_ chapter: Chapter, _ i: Int, _ project: Project) -> some View {
        let active = chapter.id == project.chapter.id
        let list = store.passages[chapter.id] ?? []
        let done = !list.isEmpty && list.allSatisfy { $0.file != nil }
        return Button { store.current.chapterID = chapter.id } label: {
            HStack(spacing: 11) {
                Text(String(format: "%02d", i + 1)).font(.system(size: 11, weight: .medium)).monospacedDigit().opacity(0.75)
                Text(chapter.name).font(.system(size: 13, weight: active ? .semibold : .medium)).lineLimit(1)
                Spacer(minLength: 0)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).help("Audio is ready")
                        .accessibilityLabel("Audio is ready")
                }
            }
            .foregroundStyle(active ? Color.accentText : Color.ink.opacity(0.82))
            .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 40)
            .background(active ? Color.chosen : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect)
        }
        .buttonStyle(.plain).help(chapter.name).accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            Button("Move Up") { store.moveChapter(chapter, by: -1) }.disabled(i == 0)
            Button("Move Down") { store.moveChapter(chapter, by: 1) }.disabled(i == project.chapters.count - 1)
            Divider()
            Button("Remove Chapter…", role: .destructive) { removing = chapter }.disabled(project.chapters.count < 2)
        }
    }
}

// MARK: Text and passages

struct EditorView: View {
    @EnvironmentObject var store: Store
    @AppStorage("tab") private var tab = 0

    private var text: Binding<String> {
        let id = store.current.chapter.id
        return Binding(get: { store.current.chapters.first { $0.id == id }?.text ?? "" }, set: { new in
            var project = store.current
            guard let i = project.chapters.firstIndex(where: { $0.id == id }) else { return }
            project.chapters[i].edit(new)
            store.current = project
        })
    }

    var body: some View {
        let project = store.current, passages = store.passages(.chapter)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Heading("Project title")
                HStack(spacing: 16) {
                    TextField("Untitled project", text: $store.current.title).textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .semibold)).kerning(-0.6)
                    Segments(items: [(0, "Text"), (1, passages.isEmpty ? "Passages" : "Passages · \(passages.count)")], selection: $tab)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 38).padding(.top, 20).padding(.bottom, 18)
            Color.rule.frame(height: 1).padding(.horizontal, 38)
            if tab == 0 { editor(project) } else { PassageList(passages: passages) }
            HStack {
                Text(stats(project)).monospacedDigit()
                Spacer()
                Text(hint(passages))
            }
            .font(.system(size: 12)).foregroundStyle(Color.soft)
            .padding(.horizontal, 38).padding(.vertical, 16)
        }
        .background(Color.paper)
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let view = note.object as? NSTextView, view.string == store.current.chapter.text else { return }
            let raw = (view.string as NSString).substring(with: view.selectedRange())
            let chosen = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            store.selectionPrefix = (view.string as NSString).substring(to: view.selectedRange().location)
                + raw.prefix(while: { $0.isWhitespace })
            if store.selected != chosen { store.selected = chosen }
        }
        .onChange(of: project.chapter.id) { store.selected = "" }
        .onChange(of: tab) { store.selected = "" }
    }

    private func editor(_ project: Project) -> some View {
        TextEditor(text: text)
            .font(.system(size: 18, design: .serif)).lineSpacing(8).scrollContentBackground(.hidden)
            .id(project.chapter.id).accessibilityLabel("Narration text")
            .padding(.leading, 33).padding(.trailing, 33).padding(.top, 20)
            .overlay(alignment: .topLeading) {
                if project.chapter.text.isEmpty {
                    Text("Write or paste your text here. Leave a blank line between paragraphs.")
                        .font(.system(size: 18, design: .serif)).foregroundStyle(Color.soft.opacity(0.7))
                        .padding(.leading, 38).padding(.top, 20).allowsHitTesting(false)
                }
            }
    }

    private func stats(_ project: Project) -> String {
        let words = project.chapter.text.split(whereSeparator: \.isWhitespace).count
        let passages = store.passages(.chapter)
        if store.complete(.chapter) {
            return "\(words) words · \(clock(passages.compactMap(\.seconds).reduce(0, +) / project.speed)) of speech"
        }
        return "\(words) words · about \(clock(Double(words) * 60 / (145 * project.speed)))"
    }

    private func hint(_ passages: [Passage]) -> String {
        if tab == 0 {
            return store.selected.isEmpty ? "Select text to preview it" : "\(store.selected.count) characters selected"
        }
        let ready = passages.filter { $0.file != nil }.count
        return passages.isEmpty ? "" : ready == passages.count ? "All passages ready" : "\(ready) of \(passages.count) ready"
    }
}

struct PassageList: View {
    let passages: [Passage]
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(passages) { passage in
                    PassageRow(passage: passage)
                    Color.rule.frame(height: 1).padding(.leading, 82).padding(.trailing, 38)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity)
        .overlay {
            if passages.isEmpty { Text("Add some text and it's split into passages here.").foregroundStyle(Color.soft) }
        }
    }
}

struct PassageRow: View {
    let passage: Passage
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    var body: some View {
        let project = store.current
        let key = "\(project.chapter.id)-\(passage.id)"
        let assignment = project.chapter.assignment(for: passage)
        let count = assignment?.count ?? project.takeCount[passage.text] ?? 1
        let take = assignment?.take ?? project.takes[passage.text] ?? 0
        HStack(alignment: .top, spacing: 14) {
            Group {
                if store.job?.projectID == project.id && store.job?.reading == passage.text {
                    ProgressView().controlSize(.small)
                } else if let file = passage.file {
                    Button {
                        player.toggle(URL(fileURLWithPath: file), key: key, title: "Passage \(passage.id + 1)",
                                      detail: project.chapter.name, rate: project.speed)
                    } label: { PlayMark(playing: player.isPlaying(key), size: 28) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying(key) ? "Pause" : "Play passage \(passage.id + 1)")
                } else {
                    Text("\(passage.id + 1)").font(.system(size: 12)).foregroundStyle(Color.soft).monospacedDigit()
                }
            }
            .frame(width: 30, height: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(passage.text).font(.system(size: 15, design: .serif)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(passage.file == nil ? Color.soft : Color.ink)
                Menu {
                    Button("Default · \(store.voice(project.voiceID)?.name ?? "Choose a voice")") {
                        store.assign(nil, to: passage)
                    }
                    ForEach(store.voices) { voice in
                        Button(voice.name) { store.assign(voice.id, to: passage) }
                    }
                } label: {
                    Label(assignment.map { store.voice($0.voiceID)?.name ?? "Missing voice" } ?? "Default voice",
                          systemImage: "person.wave.2")
                }
                .menuStyle(.borderlessButton).lineLimit(1).font(.system(size: 12))
                .accessibilityLabel("Voice for passage \(passage.id + 1)")
                .accessibilityValue(store.voice(assignment?.voiceID ?? project.voiceID)?.name ?? "Choose a voice")
                .disabled(store.job != nil || store.exporting || store.voices.isEmpty)
                if count > 1 {
                    HStack(spacing: 2) {
                        Button { store.selectTake(take - 1, for: passage) } label: { Image(systemName: "chevron.left") }
                            .disabled(take == 0).accessibilityLabel("Previous take")
                        Text("Take \(take + 1) of \(count)").monospacedDigit()
                        Button { store.selectTake(take + 1, for: passage) } label: { Image(systemName: "chevron.right") }
                            .disabled(take >= count - 1).accessibilityLabel("Next take")
                    }
                    .font(.system(size: 12)).buttonStyle(Quiet()).foregroundStyle(Color.soft).disabled(store.job != nil)
                }
            }
            .padding(.top, 4)
            if let seconds = passage.seconds {
                Text(String(format: "%.1f s", seconds / project.speed)).font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(Color.soft).padding(.top, 7)
            }
            Group {
                if passage.file == nil {
                    Button("Generate") { store.generate(passage: passage) }
                } else {
                    Button("New take") { store.retake(passage) }.help("Read this passage again. Earlier takes are kept.")
                }
            }
            .buttonStyle(Outlined(height: 28)).disabled(store.job != nil)
        }
        .padding(.horizontal, 38).padding(.vertical, 12)
    }
}

struct PlayMark: View {
    let playing: Bool
    var size = 32.0
    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: size * 0.36))
            .foregroundStyle(Color.paper).frame(width: size, height: size).background(Color.ink, in: .circle).contentShape(.circle)
    }
}

// MARK: Voice, delivery and generating

struct SettingsPanel: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @AppStorage("advanced") private var advanced = false
    @AppStorage("wholeProject") private var whole = false
    @State private var wave: (levels: [Double], seconds: Double)?

    var body: some View {
        let project = store.current, voice = store.voice(project.voiceID)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    voiceSection(project, voice)
                    Color.rule.frame(height: 1).padding(.vertical, 20)
                    delivery(project)
                    Color.rule.frame(height: 1).padding(.vertical, 20)
                    details(project)
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
            }
            actions(project).padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
        }
        .background(Color.panel)
        .task(id: voice) { wave = voice.flatMap { waveform(store.audio(of: $0)) } }
    }

    @ViewBuilder
    private func voiceSection(_ project: Project, _ voice: Voice?) -> some View {
        HStack {
            Heading("Voice sample")
            Spacer()
            if let voice { Button("Details") { store.sheet = .details(voice) }.buttonStyle(Quiet()) }
        }
        Select(label: "Default voice", value: voice?.name ?? "Choose…") {
            ForEach(store.voices) { item in
                Button { store.current.voiceID = item.id } label: {
                    if item.id == voice?.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
            }
        }
        .padding(.top, 8).padding(.bottom, 12)
        if let voice {
            let key = "voice-\(voice.id)"
            HStack(spacing: 11) {
                Button { player.toggle(store.audio(of: voice), key: key, title: voice.name, detail: "Voice sample") } label: {
                    PlayMark(playing: player.isPlaying(key))
                }
                .buttonStyle(.plain).accessibilityLabel(player.isPlaying(key) ? "Pause voice sample" : "Play voice sample")
                Wave(levels: wave?.levels ?? []).frame(height: 48)
                Text(wave.map { String(format: "%.1fs", $0.seconds) } ?? "").font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(Color.soft)
            }
            .padding(12).background(Color.sand, in: .rect(cornerRadius: 10)).padding(.bottom, 12)
        }
        HStack(spacing: 8) {
            Button { store.sheet = .record } label: {
                HStack(spacing: 8) { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 9, height: 9); Text("Record") }
            }
            Button { store.importVoice() } label: { Label("Import", systemImage: "square.and.arrow.up") }
        }
        .buttonStyle(Outlined(height: 38, fill: true))
    }

    @ViewBuilder
    private func delivery(_ project: Project) -> some View {
        let changed = project.delivery != Delivery() || project.speed != 1 || project.pauses != 1
        HStack {
            Heading("Delivery")
            Spacer()
            Button("Reset") {
                var project = store.current
                (project.delivery, project.speed, project.pauses) = (Delivery(), 1, 1)
                store.current = project
            }
            .buttonStyle(Quiet()).disabled(!changed)
        }
        .padding(.bottom, 12)
        VStack(spacing: 14) {
            Adjust("Pace", $store.current.speed, 0.75...1.3, 0.05, format: "%.2f×")
            Adjust("Pauses", $store.current.pauses, 0...2.5, 0.1, format: "%.1f×")
            Adjust("Expressiveness", $store.current.delivery.temperature, 0.3...1.2, 0.05)
            Button { advanced.toggle() } label: {
                HStack {
                    Text("Advanced").font(.system(size: 13)).foregroundStyle(Color.ink)
                    Spacer()
                    Image(systemName: advanced ? "chevron.up" : "chevron.down")
                }
            }
            .buttonStyle(Quiet()).accessibilityValue(advanced ? "Expanded" : "Collapsed")
            if advanced {
                Adjust("Sound variety (top-p)", $store.current.delivery.topP, 0.5...1, 0.05)
                Adjust("Choices per step (top-k)", $store.current.delivery.topK, 5...100, 5, format: "%.0f")
                Adjust("Repetition penalty", $store.current.delivery.repetition, 1.5...2, 0.05)
                Toggle(isOn: $store.current.ending) {
                    Text("Hold before the last paragraph").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.mini)
            }
        }
        Text("Pace and pauses reuse your audio. Expressiveness changes sampling and needs a new reading.")
            .font(.system(size: 12)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
    }

    @ViewBuilder
    private func details(_ project: Project) -> some View {
        Heading("MP3 details").padding(.bottom, 12)
        HStack {
            Text("Author")
            TextField("Optional", text: $store.current.author).textFieldStyle(.plain).multilineTextAlignment(.trailing)
        }
        .font(.system(size: 13)).frame(minHeight: 28)
        HStack {
            Text("Cover")
            Spacer()
            if let cover = project.cover {
                if let image = NSImage(contentsOfFile: cover) {
                    Image(nsImage: image).resizable().scaledToFill().frame(width: 30, height: 30).clipShape(.rect(cornerRadius: 5))
                        .accessibilityLabel(URL(fileURLWithPath: cover).lastPathComponent)
                }
                Button("Remove") { store.current.cover = nil }.buttonStyle(Quiet())
            } else {
                Button("Choose…", action: chooseCover).buttonStyle(Quiet())
            }
        }
        .font(.system(size: 13)).frame(minHeight: 34)
    }

    private func actions(_ project: Project) -> some View {
        let scope: Scope = whole ? .project : .chapter
        let list = store.passages(scope), complete = store.complete(scope)
        let started = list.contains { $0.file != nil }
        let noun = whole ? "project" : "chapter"
        let preview = store.selected.isEmpty ? store.passages(.chapter).first?.text ?? "" : store.selected
        return VStack(spacing: 10) {
            Button { store.preview(preview) } label: {
                Label(store.selected.isEmpty ? "Preview passage" : "Preview selection", systemImage: "play")
            }
            .buttonStyle(Outlined(height: 39, fill: true)).disabled(preview.isEmpty || store.job != nil || store.exporting)
            HStack(spacing: 1) {
                Button {
                    if complete { store.load(project, scope, play: true) } else { store.generate(scope) }
                } label: {
                    Label(complete ? "Play \(noun)" : started ? "Finish \(noun)" : "Generate \(noun)",
                          systemImage: complete ? "play.fill" : "waveform").frame(maxWidth: .infinity)
                }
                .buttonStyle(Filled()).keyboardShortcut(.return, modifiers: .command)
                .disabled(list.isEmpty || store.job != nil || store.exporting)
                Menu {
                    Button("Current chapter") { whole = false }
                    Button("Entire project") { whole = true }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 38, height: 42).background(Color.accent).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Choose what to generate").accessibilityLabel("Choose what to generate")
            }
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        if panel.runModal() == .OK { store.current.cover = panel.url?.path }
    }
}

// MARK: Player

struct PlayerBar: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "waveform").font(.system(size: 19, weight: .medium)).foregroundStyle(Color.paper)
                .frame(width: 43, height: 43).background(Color.ink, in: .rect(cornerRadius: 11)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.soft).lineLimit(1).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let job = store.job {
                ProgressView(value: Double(min(job.finished, job.total)), total: Double(job.total))
                    .tint(Color.accent).frame(width: 320)
                Button(job.stopping ? "Stopping…" : "Stop") { store.stop() }
                    .buttonStyle(Outlined()).disabled(job.stopping)
            } else {
                if player.key != nil {
                    Button { player.toggle() } label: { PlayMark(playing: player.playing, size: 34) }
                        .buttonStyle(.plain).accessibilityLabel(player.playing ? "Pause" : "Play")
                    Text("\(clock(player.time)) / \(clock(player.duration))").font(.system(size: 12)).monospacedDigit()
                        .foregroundStyle(Color.soft).fixedSize()
                    Slider(value: Binding(get: { min(player.time, player.duration) }, set: { player.seek($0) }),
                           in: 0...max(player.duration, 0.1)) { Text("Position") }
                        .labelsHidden().tint(Color.accent).controlSize(.small).frame(width: 260)
                }
                if store.exporting { ProgressView().controlSize(.small) }
                Menu {
                    Section("Current chapter") {
                        Button("MP3…") { store.exportFile(.chapter, type: "mp3") }
                        Button("WAV…") { store.exportFile(.chapter, type: "wav") }
                    }
                    .disabled(!store.complete(.chapter))
                    Section("Entire project") {
                        Button("MP3…") { store.exportFile(.project, type: "mp3") }
                        Button("WAV…") { store.exportFile(.project, type: "wav") }
                    }
                    .disabled(!store.complete(.project))
                } label: { Text("Export") }
                    .menuStyle(.button).buttonStyle(Outlined()).menuIndicator(.hidden).fixedSize()
                    .disabled(store.exporting || !(store.complete(.chapter) || store.complete(.project)))
            }
        }
        .padding(.horizontal, 24).frame(height: 80).background(Color.tint)
    }

    private var title: String {
        if let job = store.job { return job.title }
        if player.key != nil { return player.title }
        return store.complete(.chapter) ? "Ready to play" : "Ready to read"
    }

    private var detail: String {
        if let job = store.job {
            if job.stopping { return "Finishing the current passage" }
            if job.loading { return "Loading the voice model" }
            return "Reading passage \(min(job.finished + 1, job.total)) of \(job.total)"
        }
        if player.key != nil { return player.detail }
        return store.voice(store.current.voiceID) == nil ? "Record or import a voice sample to begin" : "Everything is generated on this Mac"
    }
}

// MARK: Voice sheet

struct VoiceEditor: View {
    static let prompts: [(name: String, text: String)] = [
        ("English", "When I opened the window this morning, someone was playing guitar in the courtyard. I put the kettle on and stayed to listen for a while."),
        ("Russian", "Сегодня утром я открыл окно и услышал, как во дворе кто-то играет на гитаре. Я поставил чайник и решил послушать ещё немного."),
        ("My own words", ""),
    ]
    let mode: VoiceSheet
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @StateObject private var recorder = Recorder()
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = 0
    @State private var words = ""
    @State private var name = ""
    @State private var wave: (levels: [Double], seconds: Double)?
    @State private var message: String?
    @State private var deleting = false

    private var editing: Voice? { if case .details(let voice) = mode { voice } else { nil } }
    private var recordingMode: Bool { if case .record = mode { true } else { false } }
    private var file: URL? {
        switch mode {
        case .record: recorder.file
        case .file(let url): url
        case .details(let voice): store.audio(of: voice)
        }
    }
    private var warning: String? {
        if let message { return message }
        guard file != nil, editing == nil else { return nil }
        guard let wave else { return "That file couldn't be opened as audio." }
        if wave.seconds < 3 { return "That's too short. Use at least 3 seconds, ideally 10 to 15." }
        if wave.seconds > 30.4 { return "That's longer than 30 seconds. Use a shorter clip." }
        if (wave.levels.max() ?? 0) < 0.01 { return "That recording is almost silent. Check the microphone." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editing != nil ? "Voice details" : recordingMode ? "Record a sample" : "Import a sample")
                .font(.system(size: 22, weight: .semibold)).kerning(-0.5)
            Text(recordingMode ? "Read the words below naturally. Aim for 10 to 15 seconds in a quiet room."
                 : "The words need to match the recording exactly, including any improvising.")
                .font(.system(size: 13)).foregroundStyle(Color.soft).padding(.top, 8)
            Heading("Name").padding(.top, 20).padding(.bottom, 7)
            TextField("Evening reading", text: $name).textFieldStyle(.plain).font(.system(size: 14)).padding(11).modifier(Boxed())
                .accessibilityLabel("Name")
            HStack {
                Heading("Exact words spoken")
                Spacer()
                if recordingMode {
                    Menu(Self.prompts[prompt].name) {
                        ForEach(Self.prompts.indices, id: \.self) { i in
                            Button(Self.prompts[i].name) { prompt = i; words = Self.prompts[i].text }
                        }
                    }
                    .menuStyle(.button).buttonStyle(Quiet()).fixedSize().disabled(recorder.recording)
                    .accessibilityLabel("Text to read")
                }
            }
            .padding(.top, 18).padding(.bottom, 7)
            TextEditor(text: $words).font(.system(size: 17, design: .serif)).lineSpacing(4).scrollContentBackground(.hidden)
                .padding(8).frame(height: 140).modifier(Boxed()).accessibilityLabel("Exact words spoken")
            strip.padding(.top, 14)
            if let warning {
                Text(warning).font(.system(size: 13)).foregroundStyle(Color.accentText).padding(.top, 12)
            }
            if recorder.denied {
                HStack {
                    Text("Narrator isn't allowed to use the microphone.").foregroundStyle(Color.accentText)
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                    .buttonStyle(Outlined(height: 28))
                }
                .font(.system(size: 13)).padding(.top, 12)
            }
            HStack(spacing: 8) {
                if recordingMode {
                    Button(action: toggle) {
                        HStack(spacing: 8) {
                            if recorder.recording { Image(systemName: "stop.fill").font(.system(size: 10)) }
                            else { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 9, height: 9) }
                            Text(recorder.recording ? "Stop" : file == nil ? "Start recording" : "Record again")
                        }
                    }
                    .buttonStyle(Outlined(height: 40))
                }
                if let voice = editing {
                    Button("Delete…") { deleting = true }.buttonStyle(Outlined(height: 40))
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.audio(of: voice)]) }
                        .buttonStyle(Outlined(height: 40))
                }
                Spacer()
                Button("Cancel") { close() }.buttonStyle(Outlined(height: 40)).keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Save sample" : "Save", action: save).buttonStyle(Filled(height: 40))
                    .clipShape(.rect(cornerRadius: 8)).keyboardShortcut(.defaultAction)
                    .disabled(file == nil || recorder.recording || warning != nil
                              || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 20)
            Text("Only use a voice you have permission to reproduce.").font(.system(size: 12)).foregroundStyle(Color.soft)
                .padding(.top, 14)
        }
        .padding(26).frame(width: 540).background(Color.paper).foregroundStyle(Color.ink)
        .onAppear(perform: begin)
        .onChange(of: recorder.file) { _, new in wave = new.flatMap { waveform($0) } }
        .onDisappear { recorder.discard() }
        .interactiveDismissDisabled(recorder.recording)
        .confirmationDialog("Move “\(editing?.name ?? "")” to the Trash?", isPresented: $deleting) {
            Button("Move to Trash", role: .destructive) {
                if let voice = editing { close(); store.delete(voice) }
            }
        } message: { Text("Projects that use this voice switch to another available sample. Cached audio and exports remain on disk.") }
    }

    private var strip: some View {
        HStack(spacing: 12) {
            if recorder.recording {
                Wave(levels: Array(repeating: 0, count: max(0, 90 - recorder.levels.count)) + recorder.levels)
                Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit()
            } else if let file, let wave {
                Button { player.toggle(file, key: "sheet", title: "Voice sample") } label: { PlayMark(playing: player.isPlaying("sheet")) }
                    .buttonStyle(.plain).accessibilityLabel(player.isPlaying("sheet") ? "Pause" : "Play recording")
                Wave(levels: wave.levels)
                Text(String(format: "%.1f s", wave.seconds)).monospacedDigit()
            } else if recordingMode {
                Image(systemName: "mic").foregroundStyle(Color.soft)
                Text(recorder.microphone).foregroundStyle(Color.soft)
                Spacer()
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
        .background(Color.sand, in: .rect(cornerRadius: 10))
    }

    private func begin() {
        player.stop()
        switch mode {
        case .record:
            prompt = store.current.language == "ru" ? 1 : 0
            words = Self.prompts[prompt].text
        case .file(let url):
            name = url.deletingPathExtension().lastPathComponent
            words = (try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)) ?? ""
            wave = waveform(url)
        case .details(let voice):
            (name, words) = (voice.name, voice.text)
            wave = waveform(store.audio(of: voice))
        }
    }

    private func toggle() {
        if recorder.recording { recorder.finish(); return }
        player.stop()
        message = nil
        Task {
            do { try await recorder.start() } catch { message = error.localizedDescription }
        }
    }

    private func save() {
        guard let file else { return }
        player.stop()
        let typed = name.trimmingCharacters(in: .whitespaces)
        let title = typed.isEmpty ? "Sample \(store.voices.count + 1)" : typed
        if var voice = editing {
            voice.name = title
            voice.text = words.trimmingCharacters(in: .whitespacesAndNewlines)
            store.update(voice)
            close()
        } else if let voice = store.addVoice(name: title, text: words, from: file) {
            store.current.voiceID = voice.id
            close()
        }
    }

    private func close() {
        player.stop()
        dismiss()
    }
}

struct Boxed: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Color.field, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule) }
    }
}
