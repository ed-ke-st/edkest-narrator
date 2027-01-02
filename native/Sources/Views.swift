import Combine
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@main
struct NarratorApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var store = Store()
    @AppStorage("workspaceMode") private var mode = AppMode.narration

    var body: some Scene {
        let narration = narrationCommandsEnabled(ready: store.ready, mode: mode)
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
                Button("New Project") { store.newProject() }.keyboardShortcut("n").disabled(!narration)
                Button("New Chapter") { store.addChapter() }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!narration)
                Button("Import Text…") { store.importText() }.keyboardShortcut("o").disabled(!narration)
                Divider()
                Button("Record Voice Sample…") { store.sheet = .record }.keyboardShortcut("r").disabled(!narration)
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
        let reading = store?.job != nil
        let singing = store?.singingBusy == true
        guard reading || singing else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = singing && !reading ? "Stop rendering and quit?" : "Stop this reading and quit?"
        alert.informativeText = singing && !reading
            ? "Incomplete singing output is cleaned up, and your edits are saved."
            : "Finished passages are saved, so you can carry on next time."
        alert.addButton(withTitle: singing && !reading ? "Keep Rendering" : "Keep Reading")
        alert.addButton(withTitle: "Stop and Quit")
        if alert.runModal() == .alertSecondButtonReturn {
            if reading { store?.stop() }
            if singing { store?.stopSinging() }
            return .terminateNow
        }
        return .terminateCancel
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @AppStorage("workspaceMode") private var mode = AppMode.narration
    @AppStorage("leftPaneCollapsed") private var leftCollapsed = false
    @AppStorage("rightPaneCollapsed") private var rightCollapsed = false
    @AppStorage("wholeProject") private var wholeProject = false
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?

    var body: some View {
        Group {
            if !store.ready {
                SetupView()
            } else {
                VStack(spacing: 0) {
                    Color.rule.frame(height: 1)
                    HStack(spacing: 0) {
                        if leftCollapsed {
                            CollapsedLeftRail(mode: mode, onExpand: { leftCollapsed = false }).frame(width: 48)
                        } else if mode == .narration {
                            Sidebar(onCollapse: { leftCollapsed = true }).frame(width: 240)
                        } else {
                            SingingSidebar(onCollapse: { leftCollapsed = true }).frame(width: 240)
                        }
                        Color.rule.frame(width: 1)
                        if mode == .narration {
                            EditorView().frame(maxWidth: .infinity)
                        } else {
                            SingingEditorView().frame(maxWidth: .infinity)
                        }
                        Color.rule.frame(width: 1)
                        if rightCollapsed {
                            CollapsedRightRail(mode: mode, whole: $wholeProject, onExpand: { rightCollapsed = false }).frame(width: 48)
                        } else if mode == .narration {
                            SettingsPanel(whole: $wholeProject, onCollapse: { rightCollapsed = true }).frame(width: 310)
                        } else {
                            SingingSettingsPanel(onCollapse: { rightCollapsed = true }).frame(width: 310)
                        }
                    }
                    Color.rule.frame(height: 1)
                    PlayerBar(mode: mode)
                }
                .toolbar { HeaderBar(store: store, mode: $mode) }
            }
        }
        .toolbarBackground(Color.paper, for: .windowToolbar)
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .tint(Color.accent)
        .sheet(item: $store.sheet) { VoiceEditor(mode: $0) }
        .sheet(item: $store.neededClip) { request in
            MissingClipSheet(request: request).id(request.id)
        }
        .sheet(item: $store.singingSheet) { item in
            if case .guidedPack = item {
                GuidedSyllableSheet()
            } else {
                SingingClipEditor(mode: item)
            }
        }
        .alert("Narrator", isPresented: .init(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") {}
        } message: { Text(store.problem ?? "") }
        .onAppear {
            installSpacebarMonitor()
            installMouseMonitor()
        }
        .onDisappear {
            removeSpacebarMonitor()
            removeMouseMonitor()
        }
    }

    private func installSpacebarMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [self] event in
            guard event.keyCode == 49, !event.isARepeat else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return event }
            guard store.ready, store.sheet == nil, store.singingSheet == nil else { return event }
            guard let win = NSApp.keyWindow, win.attachedSheet == nil, win.sheetParent == nil else { return event }
            if win.firstResponder is NSTextView || win.firstResponder is NSText { return event }
            if mode == .singing {
                if store.clipSelectionFocused { return event }
                switch store.activeSingingArea {
                case .backing: store.toggleBackingPlayback()
                case .clips: store.toggleClipSequencePlayback()
                case .melody: store.toggleMelodyPlayback()
                }
                return nil
            } else if store.player.key != nil {
                store.player.toggle()
                return nil
            }
            return event
        }
    }

    private func removeSpacebarMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func installMouseMonitor() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [self] event in
            guard store.sheet == nil, store.singingSheet == nil,
                  let win = event.window, win.attachedSheet == nil else { return event }
            if !(win.firstResponder is NSTextView || win.firstResponder is NSText) {
                return event
            }
            var hit = win.contentView?.hitTest(event.locationInWindow)
            var insideEditable = false
            while let view = hit {
                if let textView = view as? NSTextView, textView.isEditable {
                    insideEditable = true; break
                }
                if let field = view as? NSTextField, field.isEditable {
                    insideEditable = true; break
                }
                hit = view.superview
            }
            if !insideEditable {
                win.makeFirstResponder(nil)
            }
            return event
        }
    }

    private func removeMouseMonitor() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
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
    @Binding var mode: AppMode
    var body: some ToolbarContent {
        // The check on the compiler keeps the macOS 26 call out of builds against older SDKs.
#if compiler(>=6.2)
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { brand }.sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) { switcher }.sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) { actions }.sharedBackgroundVisibility(.hidden)
        } else {
            plainItems
        }
#else
        plainItems
#endif
    }
    @ToolbarContentBuilder private var plainItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) { brand }
        ToolbarItem(placement: .principal) { switcher }
        ToolbarItem(placement: .primaryAction) { actions }
    }
    private var switcher: some View {
        Segments(items: [(.narration, "Narration"), (.singing, "Singing")], selection: $mode)
            .frame(width: 220)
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
    var onCollapse: (() -> Void)? = nil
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
                if let onCollapse {
                    Button(action: onCollapse) { Image(systemName: "sidebar.left").font(.system(size: 13)) }
                        .buttonStyle(Quiet()).help("Collapse sidebar").accessibilityLabel("Collapse sidebar")
                }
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
                    .disabled(!store.canDeleteProject(project))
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
                .disabled(!store.canDeleteProject(item))
        } message: { _ in Text("Files you've exported stay where they are.") }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?",
                            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { item in
            Button("Remove Chapter", role: .destructive) { store.removeChapter(item) }
                .disabled(!store.canDeleteProject(project))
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
            Button("Remove Chapter…", role: .destructive) { removing = chapter }
                .disabled(project.chapters.count < 2 || !store.canDeleteProject(project))
        }
    }
}

// MARK: Text and passages

/// Edits reported by the narration editor's text storage, waiting for its binding.
/// A reference type, so recording one doesn't update the view in the middle of an edit.
@MainActor
final class EditLog {
    private var changes: [TextChange] = []
    private var dropped = false

    func record(_ storage: NSTextStorage) {
        // Field editors and sheets hold other text.
        guard storage.editedMask.contains(.editedCharacters),
              let view = NSApp.keyWindow?.firstResponder as? NSTextView, !view.isFieldEditor,
              view.window?.sheetParent == nil, view.textStorage === storage else { return }
        let range = storage.editedRange
        // A dropped edit breaks the chain, so no spans are claimed.
        if changes.count == 64 { changes = []; dropped = true }
        guard !dropped else { return }
        changes.append(TextChange(location: range.location, removed: range.length - storage.changeInLength,
                                  inserted: range.length, result: storage.string,
                                  restoring: view.undoManager.map { $0.isUndoing || $0.isRedoing } ?? false))
    }

    func take() -> [TextChange] {
        defer { changes = []; dropped = false }
        return dropped ? [] : changes
    }
}

struct EditorView: View {
    @EnvironmentObject var store: Store
    @AppStorage("tab") private var tab = 0
    @State private var editorView: NSTextView?
    @State private var marker: NSRange?
    @State private var showGuide = false
    @State private var copyStatus = ""
    @State private var edits = EditLog()
    private let pauses = ["0.25", "0.5", "1"]

    private var text: Binding<String> {
        let id = store.current.chapter.id
        return Binding(get: { store.current.chapters.first { $0.id == id }?.text ?? "" }, set: { new in
            let changes = edits.take()
            var project = store.current
            guard let i = project.chapters.firstIndex(where: { $0.id == id }) else { return }
            project.chapters[i].edit(new, changes: changes)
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
            if tab == 0 {
                editor(project)
                pauseControls
            } else {
                PassageList(passages: passages)
            }
            HStack {
                Text(stats(project)).monospacedDigit()
                Spacer()
                Text(hint(passages))
            }
            .font(.system(size: 12)).foregroundStyle(Color.soft)
            .padding(.horizontal, 38).padding(.vertical, 16)
        }
        .background(Color.paper)
        // Posted during the edit, before the binding receives the new text.
        .onReceive(NotificationCenter.default.publisher(for: NSTextStorage.willProcessEditingNotification)) { note in
            if let storage = note.object as? NSTextStorage, editorView?.textStorage === storage { edits.record(storage) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let view = note.object as? NSTextView, view.isEditable, !view.isFieldEditor, view.string == store.current.chapter.text else { return }
            editorView = view
            let selection = view.selectedRange()
            let source = view.string as NSString
            marker = pauses.map { source.range(of: "[[pause:\($0)]]", options: .backwards,
                range: NSRange(location: 0, length: min(source.length, selection.location + 14))) }
                .first { $0.location != NSNotFound && $0.location <= selection.location && NSMaxRange($0) >= NSMaxRange(selection) }
            let raw = (view.string as NSString).substring(with: view.selectedRange())
            let chosen = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            store.selectionPrefix = (view.string as NSString).substring(to: view.selectedRange().location)
                + raw.prefix(while: { $0.isWhitespace })
            if store.selected != chosen { store.selected = chosen }
        }
        .onChange(of: project.chapter.id) { clearSelection() }
        .onChange(of: tab) { clearSelection() }
    }

    private func clearSelection() {
        _ = edits.take()
        store.selected = ""
        editorView = nil
        marker = nil
    }

    private var pauseControls: some View {
        HStack(spacing: 10) {
            Menu(marker == nil ? "Insert pause" : "Change pause") {
                ForEach(pauses, id: \.self) { seconds in
                    Button("\(seconds) s") { setPause("[[pause:\(seconds)]]") }
                }
                if marker != nil {
                    Divider()
                    Button("Remove pause") { setPause(" ") }
                }
            }
            .fixedSize()
            .disabled(editorView == nil || (marker == nil && !store.selected.isEmpty))
            Text("Click a pause to edit it.")
                .font(.system(size: 12)).foregroundStyle(Color.soft)
            Spacer()
            Button("Marker guide") {
                copyStatus = ""
                showGuide = true
            }
            .buttonStyle(Quiet())
            .popover(isPresented: $showGuide) {
                VStack(alignment: .leading, spacing: 12) {
                    Heading("Pause markers")
                    Text("Paste your script or choose File → Import Text… to open a UTF-8 file. Put a marker between phrases.")
                    Text("The door opened. [[pause:0.5]] Nobody was there.").monospaced()
                    ForEach(pauses, id: \.self) { seconds in
                        Text("[[pause:\(seconds)]]  ·  \(seconds) seconds").monospaced()
                    }
                    Text("Click a marker to change or remove it. Select both phrases and choose Preview selection. The Pauses slider scales the marked time.")
                    Text("Replace an invalid marker with one above or remove it.")
                    Button("Copy AI prompt", action: copyPrompt)
                    Text(copyStatus.isEmpty ? "Paste the prompt into an AI tool and append your script." : copyStatus)
                        .foregroundStyle(Color.soft)
                }
                .padding(20).frame(width: 420)
            }
        }
        .padding(.horizontal, 38)
    }

    private func copyPrompt() {
        guard let url = Bundle.main.url(forResource: "marker-prompt", withExtension: "txt"),
              let prompt = try? String(contentsOf: url, encoding: .utf8) else {
            copyStatus = "Could not read the prompt."
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        copyStatus = board.setString(prompt, forType: .string) ? "Copied. Append your script after the prompt." : "Could not copy the prompt."
    }

    private func setPause(_ value: String) {
        guard let view = editorView, view.string == text.wrappedValue else { return }
        let selection = view.selectedRange()
        let range = marker ?? selection
        guard marker != nil || selection.length == 0 else { return }
        let source = view.string as NSString
        guard NSMaxRange(range) <= source.length else { return }
        if marker != nil {
            guard pauses.contains(where: { source.substring(with: range) == "[[pause:\($0)]]" }) else { return }
        }
        view.window?.makeFirstResponder(view)
        view.insertText(value, replacementRange: range)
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
        let words = project.chapter.text.replacingOccurrences(of: #"\[\[pause:(0\.25|0\.5|1)\]\]"#, with: " ", options: .regularExpression).split(whereSeparator: \.isWhitespace).count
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
        let unsure = passages.filter { store.current.chapter.needsReview($0) }.count
        if unsure > 0 { return unsure == 1 ? "Check the voice on 1 passage" : "Check the voice on \(unsure) passages" }
        let ready = passages.filter { $0.file != nil }.count
        let older = passages.filter(\.outdated).count
        if older > 0 && ready == passages.count {
            return older == 1 ? "1 passage uses earlier settings" : "\(older) passages use earlier settings"
        }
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
    @State private var previewWords = false
    let passage: Passage
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    var body: some View {
        let project = store.current
        let key = "\(project.chapter.id)-\(passage.id)"
        let assignment = project.chapter.assignment(for: passage)
        let readings = passage.readings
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
                if passage.id > 0 {
                    Text("Pause · \(String(format: "%.2f", passage.gap * project.pauses)) s")
                        .font(.system(size: 12)).foregroundStyle(Color.soft)
                }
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
                if project.chapter.needsReview(passage) {
                    HStack(spacing: 8) {
                        Label("Check this voice after your edit", systemImage: "exclamationmark.circle")
                        Button("Keep") { store.confirmVoice(of: passage) }.buttonStyle(Quiet())
                            .accessibilityLabel("Keep this voice for passage \(passage.id + 1)")
                            .help("Choose another voice above, or keep this one.")
                    }
                    .font(.system(size: 12)).foregroundStyle(Color.accentText)
                }
                if passage.outdated {
                    Label("Made with earlier settings. New take uses the current ones.", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 12)).foregroundStyle(Color.accentText)
                }
                if let i = passage.readingIndex, readings.count > 1 || !passage.current {
                    HStack(spacing: 2) {
                        Button { store.select(readings[i - 1], for: passage) } label: { Image(systemName: "chevron.left") }
                            .disabled(i == 0).accessibilityLabel("Previous take")
                        Text("Take \(i + 1) of \(readings.count)").monospacedDigit()
                        Button { store.select(readings[i + 1], for: passage) } label: { Image(systemName: "chevron.right") }
                            .disabled(i >= readings.count - 1).accessibilityLabel("Next take")
                        Text("\(readings[i].settingsLabel) · \(store.voice(readings[i].voiceID)?.name ?? "Deleted voice")")
                            .lineLimit(1).truncationMode(.tail).padding(.leading, 6)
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
                    Button("Preview word…") {
                        player.stop()
                        previewWords = true
                    }
                    .sheet(isPresented: $previewWords) {
                        if let file = passage.file {
                            WordPreview(text: passage.text, url: URL(fileURLWithPath: file))
                                .id([project.id.uuidString, key, file] + [String(describing: Array(passage.text.utf16))])
                        }
                    }
                    Button("New take") { store.retake(passage) }.help("Read this passage with the current settings. Earlier takes are kept.")
                    Menu {
                        Button("Export WAV…") { store.exportFile(.chapter, type: "wav", passage: passage) }
                        Button("Export MP3…") { store.exportFile(.chapter, type: "mp3", passage: passage) }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .menuIndicator(.hidden)
                    .accessibilityLabel("Export passage \(passage.id + 1)")
                    .help("Export this passage")
                    .disabled(store.exporting)
                }
            }
            .buttonStyle(Outlined(height: 28)).disabled(store.job != nil)
        }
        .padding(.horizontal, 38).padding(.vertical, 12)
    }
}

struct CollapsedLeftRail: View {
    let mode: AppMode
    let onExpand: () -> Void
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    private var isClipPlaying: Bool {
        guard let key = player.key else { return false }
        return key.hasPrefix("clip-") && player.playing
    }

    var body: some View {
        VStack(spacing: 8) {
            railButton("sidebar.left", help: "Expand sidebar", action: onExpand)
            Color.rule.frame(height: 1).padding(.horizontal, 8)
            if mode == .narration {
                railButton("plus", help: "New project") { store.newProject() }
                railButton("doc.badge.plus", help: "Add chapter") { store.addChapter() }
                railButton("doc.text", help: "Import text") { store.importText() }
            } else {
                let hasClips = !store.orderedClipsForPlayback().isEmpty
                railButton("plus", help: "New song") { store.newSong() }
                Color.rule.frame(height: 1).padding(.horizontal, 8)
                railButton("backward.end.fill", help: "Previous clip", disabled: !hasClips) {
                    store.activeSingingArea = .clips; store.selectPreviousClip()
                }
                railButton(isClipPlaying ? "pause.fill" : "play.fill",
                           help: isClipPlaying ? "Pause clips" : "Play clips sequentially",
                           disabled: !hasClips) {
                    store.activeSingingArea = .clips; store.toggleClipSequencePlayback()
                }
                railButton("forward.end.fill", help: "Next clip", disabled: !hasClips) {
                    store.activeSingingArea = .clips; store.selectNextClip()
                }
                Color.rule.frame(height: 1).padding(.horizontal, 8)
                railButton("record.circle", help: "Record syllable or singer") {
                    store.activeSingingArea = .clips; store.singingSheet = .recordClip
                }
                railButton("music.mic", help: "Guided pack (do–re–mi)") {
                    store.activeSingingArea = .clips; store.singingSheet = .guidedPack
                }
                railButton("square.and.arrow.up", help: "Import clip") {
                    store.activeSingingArea = .clips; store.importSingingClipFile()
                }
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.tint)
    }

    private func railButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(Quiet())
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct CollapsedRightRail: View {
    let mode: AppMode
    @Binding var whole: Bool
    let onExpand: () -> Void
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    var body: some View {
        VStack(spacing: 8) {
            railButton("sidebar.right", help: "Expand inspector", action: onExpand)
            Color.rule.frame(height: 1).padding(.horizontal, 8)
            if mode == .narration {
                let voice = store.voice(store.current.voiceID)
                let actions = store.narrationActions(wholeProject: whole)
                railButton(voice.map { player.isPlaying("voice-\($0.id)") } == true ? "pause.fill" : "play.fill",
                           help: "Play voice sample", disabled: voice == nil) {
                    if let voice {
                        player.toggle(store.audio(of: voice), key: "voice-\(voice.id)", title: voice.name, detail: "Voice sample")
                    }
                }
                railButton("record.circle", help: "Record voice sample") { store.sheet = .record }
                railButton("square.and.arrow.up", help: "Import voice sample") { store.importVoice() }
                Spacer()
                railButton("play.circle", help: actions.previewLabel, disabled: actions.previewDisabled) {
                    store.preview(actions.previewText)
                }
                Menu {
                    Picker("Reading scope", selection: $whole) {
                        Text("Current chapter").tag(false)
                        Text("Entire project").tag(true)
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: whole ? "doc.on.doc" : "doc")
                        Text(whole ? "Project" : "Chapter").font(.system(size: 10))
                    }
                    .frame(width: 44, height: 36)
                    .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(Quiet()).menuIndicator(.hidden)
                .help("Choose current chapter or entire project")
                .accessibilityLabel("Reading scope")
                .accessibilityValue(whole ? "Entire project" : "Current chapter")
                if let note = actions.outdatedNote {
                    railButton("clock.arrow.circlepath", help: "Update. \(note)", disabled: actions.updateDisabled) {
                        store.generate(actions.scope)
                    }
                }
                accentButton(actions.primarySymbol, help: actions.primaryLabel, disabled: actions.primaryDisabled) {
                    store.performPrimary(actions)
                }
                .keyboardShortcut(.return, modifiers: .command)
            } else {
                let song = store.currentSong
                let hasMix = song.lastMixPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                let hasVocal = song.lastVocalPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                railButton("play.fill", help: "Play mix", disabled: !hasMix) {
                    if let path = song.lastMixPath {
                        player.toggle(URL(fileURLWithPath: path), key: "sing-mix-\(song.id)", title: "\(song.displayTitle) (Mix)", detail: "Singing take")
                    }
                }
                railButton("waveform", help: "Play vocal", disabled: !hasVocal) {
                    if let path = song.lastVocalPath {
                        player.toggle(URL(fileURLWithPath: path), key: "sing-vocal-\(song.id)", title: "\(song.displayTitle) (Vocal)", detail: "Vocal stem")
                    }
                }
                Spacer()
                if store.singingBusy {
                    railButton("stop.fill", help: "Stop render", disabled: store.singingStopping) { store.stopSinging() }
                }
                accentButton("music.note", help: "Render mix", disabled: !store.canRenderCurrentSong) {
                    store.renderCurrentSong()
                }
                railButton("square.and.arrow.up", help: "Export mix WAV", disabled: store.exporting || !hasMix) {
                    store.exportCurrentSong(stem: "mix", type: "wav")
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.panel)
    }

    private func railButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(Quiet())
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func accentButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.accent.opacity(disabled ? 0.42 : 1.0), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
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
    @Binding var whole: Bool
    var onCollapse: (() -> Void)? = nil
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @AppStorage("advanced") private var advanced = false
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
            actions().padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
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
            if let onCollapse {
                Button(action: onCollapse) { Image(systemName: "sidebar.right").font(.system(size: 13)) }
                    .buttonStyle(Quiet()).help("Collapse inspector").accessibilityLabel("Collapse inspector")
            }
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
        HStack {
            Heading("Delivery")
            Spacer()
            Button("Reset") { store.current.use(.neutral) }
                .buttonStyle(Quiet()).disabled(project.style == .neutral)
        }
        Select(label: "Narration style", value: project.style?.name ?? "Custom") {
            ForEach(NarrationStyle.allCases) { style in
                Button { store.current.use(style) } label: {
                    if project.style == style { Label(style.name, systemImage: "checkmark") } else { Text(style.name) }
                }
            }
            if project.style == nil || project.customDelivery != nil {
                Divider()
                Button { store.current.restoreCustomDelivery() } label: {
                    if project.style == nil { Label("Custom", systemImage: "checkmark") } else { Text("Custom") }
                }
            }
        }
        .padding(.top, 8)
        Text(project.style?.summary ?? "Your own settings. They stay under Custom if you choose a style.")
            .font(.system(size: 12)).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6).padding(.bottom, 14)
        VStack(spacing: 14) {
            Adjust("Pace", $store.current.speed, 0.75...1.3, 0.05, format: "%.2f×",
                       explanation: "Higher values speed up speech. 1× keeps the original speed.")
            Adjust("Pauses", $store.current.pauses, 0...2.5, 0.1, format: "%.1f×",
                       explanation: "Scales silence between passages and at pause markers. 0× removes those gaps.")
            Adjust("Expressiveness", $store.current.delivery.temperature, 0.3...1.2, 0.05,
                       explanation: "Higher values vary the delivery more. Lower values give a steadier reading.")
            Button { advanced.toggle() } label: {
                HStack {
                    Text("Advanced").font(.system(size: 13)).foregroundStyle(Color.ink)
                    Spacer()
                    Image(systemName: advanced ? "chevron.up" : "chevron.down")
                }
            }
            .buttonStyle(Quiet()).accessibilityValue(advanced ? "Expanded" : "Collapsed")
            if advanced {
                Adjust("Sound variety (top-p)", $store.current.delivery.topP, 0.5...1, 0.05,
                       explanation: "Higher values allow less likely sounds. Lower values favor familiar choices.")
                Adjust("Choices per step (top-k)", $store.current.delivery.topK, 5...100, 5, format: "%.0f",
                       explanation: "Limits how many possible sounds the model considers at each step.")
                Adjust("Repetition penalty", $store.current.delivery.repetition, 1.5...2, 0.05,
                       explanation: "Higher values discourage repeating sounds and may change pronunciation.")
                Toggle(isOn: $store.current.ending) {
                    Text("Hold before the last paragraph").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.mini)
                .help("Adds a longer pause before the final paragraph of the last chapter.")
            }
        }
        Text("Pace and pauses reuse your audio. Changes to expressiveness or advanced sampling need a new reading.")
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

    private func actions() -> some View {
        let actions = store.narrationActions(wholeProject: whole)
        return VStack(spacing: 10) {
            Button { store.preview(actions.previewText) } label: {
                Label(actions.previewLabel, systemImage: "play")
            }
            .buttonStyle(Outlined(height: 39, fill: true)).disabled(actions.previewDisabled)
            Segments(items: [(false, "Current chapter"), (true, "Entire project")], selection: $whole)
            if let note = actions.outdatedNote {
                HStack(spacing: 8) {
                    Text(note).font(.system(size: 12)).foregroundStyle(Color.accentText)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Update") { store.generate(actions.scope) }
                        .buttonStyle(Outlined(height: 28)).disabled(actions.updateDisabled)
                        .help("Read these passages with the current settings. Earlier takes are kept.")
                        .accessibilityLabel("Update passages from earlier settings")
                }
            }
            Button { store.performPrimary(actions) } label: {
                Label(actions.primaryLabel, systemImage: actions.primarySymbol).frame(maxWidth: .infinity)
            }
            .buttonStyle(Filled()).keyboardShortcut(.return, modifiers: .command)
            .disabled(actions.primaryDisabled)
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
    var mode: AppMode = .narration
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player

    var body: some View {
        let song = store.currentSong
        let hasMix = song.lastMixPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        let hasVocal = song.lastVocalPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        HStack(spacing: 16) {
            Image(systemName: mode == .singing ? "music.note" : "waveform")
                .font(.system(size: 19, weight: .medium)).foregroundStyle(Color.paper)
                .frame(width: 43, height: 43).background(Color.ink, in: .rect(cornerRadius: 11)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.soft).lineLimit(1).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let job = store.job, mode == .narration {
                ProgressView(value: Double(min(job.finished, job.total)), total: Double(job.total))
                    .tint(Color.accent).frame(width: 320)
                Button(job.stopping ? "Stopping…" : "Stop") { store.stop() }
                    .buttonStyle(Outlined()).disabled(job.stopping)
            } else if mode == .singing && store.singingBusy {
                ProgressView().controlSize(.small)
                Button(store.singingStopping ? "Stopping…" : "Stop") { store.stopSinging() }
                    .buttonStyle(Outlined()).disabled(store.singingStopping)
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
                if mode == .singing {
                    Menu {
                        Section("Stereo mix") {
                            Button("Mix MP3…") { store.exportCurrentSong(stem: "mix", type: "mp3") }
                            Button("Mix WAV…") { store.exportCurrentSong(stem: "mix", type: "wav") }
                        }.disabled(!hasMix)
                        Section("Vocal stem") {
                            Button("Vocal MP3…") { store.exportCurrentSong(stem: "vocal", type: "mp3") }
                            Button("Vocal WAV…") { store.exportCurrentSong(stem: "vocal", type: "wav") }
                        }.disabled(!hasVocal)
                    } label: { Text("Export") }
                        .menuStyle(.button).buttonStyle(Outlined()).menuIndicator(.hidden).fixedSize()
                        .disabled(store.exporting || (!hasMix && !hasVocal))
                } else {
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
        }
        .padding(.horizontal, 24).frame(height: 80).background(Color.tint)
    }

    private var title: String {
        if mode == .singing {
            if store.singingBusy { return "Rendering singing mix…" }
            if player.key != nil { return player.title }
            return store.currentSong.displayTitle
        }
        if let job = store.job { return job.title }
        if player.key != nil { return player.title }
        return store.complete(.chapter) ? "Ready to play" : "Ready to read"
    }

    private var detail: String {
        if mode == .singing {
            if store.singingBusy { return "Fitting syllables to melody and mixing with backing track" }
            if player.key != nil { return player.detail }
            return store.backingURL(of: store.currentSong) == nil ? "Import a backing track and choose a singer" : "Ready to render mix"
        }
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
    @State private var trimStart = 0.0
    @State private var trimEnd = 0.0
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
    private var kept: Double { max(0, trimEnd - trimStart) }
    private var warning: String? {
        if let message { return message }
        guard file != nil else { return nil }
        guard let wave else { return "That file couldn't be opened as audio." }
        if kept < 3 { return "Keep at least 3 seconds — ideally 10 to 15." }
        if kept > 30.4 { return "Trim this clip down to 30 seconds or less (10–15 s is ideal)." }
        if (wave.levels.max() ?? 0) < 0.01 { return "That recording is almost silent. Check the microphone." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editing != nil ? "Voice details" : recordingMode ? "Record a sample" : "Import a sample")
                .font(.system(size: 22, weight: .semibold)).kerning(-0.5)
            Text(recordingMode ? "Read the words below naturally. Drag the orange markers to trim before saving."
                 : "Drag the orange markers to keep 3–30 seconds, and match the transcript to the trimmed clip.")
                .font(.system(size: 13)).foregroundStyle(Color.soft).padding(.top, 8)
            Heading("Name").padding(.top, 18).padding(.bottom, 7)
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
            .padding(.top, 16).padding(.bottom, 7)
            TextEditor(text: $words).font(.system(size: 17, design: .serif)).lineSpacing(4).scrollContentBackground(.hidden)
                .padding(8).frame(height: 120).modifier(Boxed()).accessibilityLabel("Exact words spoken")
            strip.padding(.top, 14)
            GuidanceCard(title: "For optimal narration results", items: [
                "Aim for 10–15 seconds of clear, natural speech in a quiet room.",
                "Trim leading/trailing silence, clicks, and sharp breaths with the orange markers.",
                "Match the transcript word-for-word to only the trimmed slice you keep."
            ])
            .padding(.top, 12)
            if let warning {
                Text(warning).font(.system(size: 13)).foregroundStyle(Color.accentText).padding(.top, 10)
            }
            if recorder.denied {
                HStack {
                    Text("Narrator isn't allowed to use the microphone.").foregroundStyle(Color.accentText)
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                    .buttonStyle(Outlined(height: 28))
                }
                .font(.system(size: 13)).padding(.top, 10)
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
            .padding(.top, 18)
            Text("Only use a voice you have permission to reproduce.").font(.system(size: 12)).foregroundStyle(Color.soft)
                .padding(.top, 12)
        }
        .padding(26).frame(width: 580).background(Color.paper).foregroundStyle(Color.ink)
        .onAppear(perform: begin)
        .onChange(of: recorder.file) { _, new in
            wave = new.flatMap { waveform($0) }
            trimStart = 0
            trimEnd = wave.map { min($0.seconds, 30.0) } ?? 0
        }
        .onDisappear { recorder.discard() }
        .interactiveDismissDisabled(recorder.recording)
        .confirmationDialog("Move “\(editing?.name ?? "")” to the Trash?", isPresented: $deleting) {
            Button("Move to Trash", role: .destructive) {
                if let voice = editing { close(); store.delete(voice) }
            }
        } message: { Text("Projects that use this voice switch to another available sample. Cached audio and exports remain on disk.") }
    }

    @ViewBuilder
    private var strip: some View {
        if recorder.recording {
            HStack(spacing: 12) {
                Wave(levels: Array(repeating: 0, count: max(0, 90 - recorder.levels.count)) + recorder.levels)
                Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit()
            }
            .font(.system(size: 12)).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
            .background(Color.sand, in: .rect(cornerRadius: 10))
        } else if let file, let wave {
            WaveformTrimmer(
                url: file,
                levels: wave.levels,
                duration: wave.seconds,
                start: $trimStart,
                end: $trimEnd,
                minLength: 3.0,
                maxLength: 30.0,
                playKey: "sheet",
                playTitle: name.isEmpty ? "Voice sample" : name
            )
        } else if recordingMode {
            HStack(spacing: 12) {
                Image(systemName: "mic").foregroundStyle(Color.soft)
                Text(recorder.microphone).foregroundStyle(Color.soft)
                Spacer()
            }
            .font(.system(size: 12)).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
            .background(Color.sand, in: .rect(cornerRadius: 10))
        }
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
            trimStart = 0
            trimEnd = wave.map { min($0.seconds, 30.0) } ?? 0
        case .details(let voice):
            (name, words) = (voice.name, voice.text)
            wave = waveform(store.audio(of: voice))
            trimStart = 0
            trimEnd = wave?.seconds ?? 0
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
        let trimmed = wave.map { trimStart > 0.01 || trimEnd < $0.seconds - 0.01 } ?? false
        if var voice = editing {
            voice.name = title
            voice.text = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed {
                if let updated = store.replaceVoiceAudio(of: voice, trimStart: trimStart, trimEnd: trimEnd) {
                    store.update(updated)
                }
            } else {
                store.update(voice)
            }
            close()
        } else if let voice = store.addVoice(name: title, text: words, from: file,
                                             trimStart: trimmed ? trimStart : nil,
                                             trimEnd: trimmed ? trimEnd : nil) {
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
