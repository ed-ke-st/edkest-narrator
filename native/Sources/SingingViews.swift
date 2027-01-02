import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: Reusable waveform trimmer and guidance card

private func suggestedTrim(start: Double, end: Double, duration: Double,
                           minLength: Double, maxLength: Double?) -> (start: Double, end: Double)? {
    guard duration > 0, duration.isFinite, start.isFinite, end.isFinite, end > start else { return nil }
    let minimum = min(minLength, duration)
    let lower = max(0, min(start, duration - minimum))
    let upper = min(duration, lower + (maxLength ?? duration))
    return (lower, min(upper, max(lower + minimum, end)))
}

struct WaveformTrimmer: View {
    let url: URL
    let levels: [Double]
    let duration: Double
    @Binding var start: Double
    @Binding var end: Double
    var minLength: Double = 0.15
    var maxLength: Double? = nil
    var playKey: String = "trim-preview"
    var playTitle: String = "Trimmed selection"

    @EnvironmentObject var player: Player
    @EnvironmentObject var store: Store
    @State private var advice: [String: Any] = [:]
    @State private var analysisMessage = ""
    @State private var analysisID = UUID()
    @State private var cursor = 0.0
    @State private var draggingCursor = false
    private var originalPlayKey: String { playKey + "-original" }

    private var clampedStart: Double {
        guard duration > 0 else { return 0 }
        return max(0, min(start, max(0, duration - minLength)))
    }
    private var clampedEnd: Double {
        guard duration > 0 else { return 0 }
        return max(clampedStart + min(minLength, duration), min(end, duration))
    }
    private var kept: Double { max(0, clampedEnd - clampedStart) }
    private var isTrimmed: Bool { clampedStart > 0.01 || (duration > 0 && clampedEnd < duration - 0.01) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    player.playRange(url, key: playKey, title: playTitle,
                                     start: clampedStart, end: clampedEnd)
                } label: { PlayMark(playing: player.isPlaying(playKey), size: 32) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying(playKey) ? "Pause selection" : "Play trimmed selection")
                    .disabled(duration <= 0)

                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    let h = max(1, geo.size.height)
                    let startX = duration > 0 ? (clampedStart / duration) * w : 0
                    let endX = duration > 0 ? (clampedEnd / duration) * w : w
                    ZStack(alignment: .leading) {
                        Wave(levels: levels)
                            .frame(width: w, height: h - 10)
                            .offset(y: 5)
                        // Dim excluded regions
                        Rectangle()
                            .fill(Color.paper.opacity(0.65))
                            .frame(width: max(0, startX), height: h)
                            .allowsHitTesting(false)
                        Rectangle()
                            .fill(Color.paper.opacity(0.65))
                            .frame(width: max(0, w - endX), height: h)
                            .offset(x: endX)
                            .allowsHitTesting(false)
                        // The playhead can be positioned anywhere in the original audio.
                        if duration > 0 {
                            ZStack {
                                Rectangle().fill(Color.ink.opacity(0.8)).frame(width: 2, height: h - 4).allowsHitTesting(false)
                                Circle().fill(Color.ink).frame(width: 11, height: 11)
                            }
                            .frame(width: 18, height: 18)
                            .contentShape(.rect)
                            .offset(x: (max(0, min(cursor, duration)) / duration) * w - 9)
                            .zIndex(1)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("waveform-" + playKey))
                                .onChanged { value in
                                    draggingCursor = true
                                    let position = max(0, min(duration, Double(value.location.x / w) * duration))
                                    cursor = position
                                    if player.key == originalPlayKey {
                                        player.seek(position)
                                    } else if player.key == playKey {
                                        player.stop()
                                    }
                                }
                                .onEnded { _ in draggingCursor = false })
                            .accessibilityElement()
                            .accessibilityLabel("Playhead")
                            .accessibilityValue(String(format: "%.2f seconds", cursor))
                            .accessibilityAdjustableAction { direction in
                                let delta = direction == .increment ? 0.1 : -0.1
                                cursor = max(0, min(duration, cursor + delta))
                                if player.key == originalPlayKey { player.seek(cursor) }
                                else if player.key == playKey { player.stop() }
                            }
                        }
                        // Start marker handle
                        trimHandle(edge: "Start", isStart: true, height: h)
                            .offset(x: max(-8, min(w - 12, startX - 10)))
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                guard duration > 0 else { return }
                                let sec = (value.location.x / w) * duration
                                var next = max(0, min(sec, clampedEnd - min(minLength, duration)))
                                if let maxLength, clampedEnd - next > maxLength {
                                    next = clampedEnd - maxLength
                                }
                                start = (next * 100).rounded() / 100
                            })
                        // End marker handle
                        trimHandle(edge: "End", isStart: false, height: h)
                            .offset(x: max(-8, min(w - 12, endX - 10)))
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                guard duration > 0 else { return }
                                let sec = (value.location.x / w) * duration
                                var next = min(duration, max(sec, clampedStart + min(minLength, duration)))
                                if let maxLength, next - clampedStart > maxLength {
                                    next = clampedStart + maxLength
                                }
                                end = (next * 100).rounded() / 100
                            })
                    }
                    .contentShape(.rect)
                    .coordinateSpace(name: "waveform-" + playKey)
                }
                .frame(height: 54)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.sand, in: .rect(cornerRadius: 10))

            HStack(spacing: 12) {
                Text(String(format: "Playhead %.2f s  ·  Start %.2f s  ·  End %.2f s", cursor, clampedStart, clampedEnd))
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft)
                Spacer()
                Button(player.isPlaying(originalPlayKey) ? "Pause original" : "Play from playhead") {
                    if player.isPlaying(originalPlayKey) { player.toggle() }
                    else {
                        if cursor >= duration - 0.02 { cursor = 0 }
                        player.playRange(url, key: originalPlayKey, title: playTitle,
                                         start: cursor, end: duration)
                    }
                }.buttonStyle(Quiet()).disabled(duration <= 0)
                if isTrimmed {
                    Button("Reset trim") {
                        start = 0
                        end = duration
                    }
                    .buttonStyle(Quiet())
                }
            }
            if !analysisMessage.isEmpty {
                Text(analysisMessage).font(.system(size: 12)).foregroundStyle(Color.soft)
            }
            if let suggestedStart = advice["start"] as? Double, let suggestedEnd = advice["end"] as? Double,
               let trim = suggestedTrim(start: suggestedStart, end: suggestedEnd, duration: duration,
                                        minLength: minLength, maxLength: maxLength) {
                HStack {
                    Button("Use trim \(trim.start, specifier: "%.2f")–\(trim.end, specifier: "%.2f") s") {
                        player.stop()
                        start = trim.start
                        end = trim.end
                        if let bpm = advice["bpm"] as? Double, let offset = advice["offset"] as? Double {
                            var song = store.currentSong
                            let grid = SongProject.validGrid(advice["beatGrid"])
                            if song.bpm != bpm || song.offset != offset || song.beatGrid != grid {
                                store.previousTempo[song.id] = (song.bpm, song.offset, song.beatGrid)
                                song.bpm = bpm
                                song.offset = offset
                                song.beatGrid = grid
                                store.currentSong = song
                            }
                        }
                    }.buttonStyle(Quiet())
                    if let midi = advice["midi"] as? Int, minLength < 1 {
                        Button("Use \(midiName(midi)) for new notes") {
                            store.currentSong.suggestedPitch = midi
                            if store.currentSong.phrases.count == 1, store.currentSong.phrases[0].notes.count == 1,
                               store.currentSong.phrases[0].notes[0].lyric.isEmpty {
                                store.currentSong.phrases[0].notes[0].midi = midi
                            }
                        }.buttonStyle(Quiet())
                    }
                }
            }
        }
        .onChange(of: player.time) { _, value in
            if !draggingCursor && (player.key == playKey || player.key == originalPlayKey) {
                cursor = max(0, min(duration, value))
            }
        }
        .onChange(of: url) { _, _ in cursor = 0 }
        .task(id: url) {
            let request = UUID()
            analysisID = request
            advice = [:]
            analysisMessage = "Analyzing locally…"
            let kind = minLength < 1 ? "clip" : minLength == 1 ? "backing" : "voice"
            store.engine.send("analyze", ["source": url.path, "kind": kind]) { event in
                guard request == analysisID else { return }
                guard event.name == "done" else { analysisMessage = event.message; return }
                advice = event.data
                var details: [String] = []
                if let midi = advice["midi"] as? Int, let hz = advice["hz"] as? Double {
                    details.append("Suggested pitch \(midiName(midi)) · \(hz) Hz")
                } else if let bpm = advice["bpm"] as? Double, let offset = advice["offset"] as? Double {
                    details.append("Estimated \(bpm) BPM · beat 0 at \(offset) s after suggested trim")
                } else {
                    details.append(kind == "backing" ? "No steady beat detected" : "No clear pitch detected")
                }
                if advice["clipping"] as? Bool == true { details.append("Possible clipping") }
                analysisMessage = details.joined(separator: " · ")
            }
        }
    }

    private func trimHandle(edge: String, isStart: Bool, height: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.accent)
                .frame(width: 2.5, height: height)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.accent)
                .frame(width: 12, height: 20)
                .overlay {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 2, height: 8)
                }
                .offset(y: isStart ? -height / 2 + 11 : height / 2 - 11)
        }
        .frame(width: 20, height: height)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel("\(edge) trim marker")
        .accessibilityValue(String(format: "%.2f seconds", isStart ? clampedStart : clampedEnd))
    }
}

struct GuidanceCard: View {
    let title: String
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentText)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.ink)
            }
            ForEach(items, id: \.self) { item in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(Color.accentText)
                    Text(item).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11.5)).foregroundStyle(Color.soft)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sand.opacity(0.75), in: .rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.rule) }
    }
}

// MARK: Active area focus styling

struct ActiveAreaStyle: ViewModifier {
    let active: Bool
    var cornerRadius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(active ? Color.accent : Color.rule, lineWidth: active ? 2.5 : 1)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.14), value: active)
    }
}

// MARK: Singing workspace

struct SingingSidebar: View {
    var onCollapse: (() -> Void)? = nil
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @State private var deletingSong: SongProject?
    @State private var collapsedGroups: Set<String> = []
    @State private var dropTargetGroup: String?
    @State private var dropTargetClip: UUID?
    @FocusState private var focusedClip: UUID?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var selectionAnchor: UUID?
    @State private var confirmingClipDelete = false

    /// The selection in list order, ignoring clips that have since been removed.
    private var selectedClips: [SingingClip] { orderedClips.filter { selection.contains($0.id) } }

    private var orderedClips: [SingingClip] { store.orderedClipsForPlayback() }

    private var activeClipIndex: Int? {
        let list = orderedClips
        if let key = player.key, key.hasPrefix("clip-"),
           let idx = list.firstIndex(where: { "clip-\($0.id)" == key }) {
            return idx
        }
        return list.firstIndex(where: { $0.id == store.selectedClipID })
    }

    private var isClipPlaying: Bool {
        guard let key = player.key else { return false }
        return key.hasPrefix("clip-") && player.playing
    }

    private var unassignedClips: [SingingClip] {
        let known = Set(store.allSingers.map(\.id))
        return store.singingClips.filter { clip in
            clip.singerID == nil || !known.contains(clip.singerID!)
        }
    }

    var body: some View {
        let song = store.currentSong
        let list = orderedClips
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading("Song")
                Spacer()
                Button { store.newSong() } label: { Image(systemName: "plus").font(.system(size: 14)) }
                    .buttonStyle(Quiet()).help("New song").accessibilityLabel("New song")
                if let onCollapse {
                    Button(action: onCollapse) { Image(systemName: "sidebar.left").font(.system(size: 13)) }
                        .buttonStyle(Quiet()).help("Collapse sidebar").accessibilityLabel("Collapse sidebar")
                }
            }
            .padding(.leading, 6).padding(.bottom, 6)
            Select(label: "Song", value: song.displayTitle) {
                ForEach(store.songs) { item in
                    Button { store.currentSongID = item.id } label: {
                        if item.id == song.id { Label(item.displayTitle, systemImage: "checkmark") } else { Text(item.displayTitle) }
                    }
                }
                Divider()
                Button("Delete “\(song.displayTitle)”…", role: .destructive) { deletingSong = song }
                    .disabled(!store.canDeleteSong)
            }
            .padding(.bottom, 16)

            // Syllable clips focusable area
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Heading("Syllable clips")
                    Spacer()
                    Text("\(store.singingClips.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft)
                    Button(selecting ? "Done" : "Select") {
                        store.activeSingingArea = .clips
                        if selecting { endSelection() } else { selecting = true }
                    }
                    .buttonStyle(Quiet()).keyboardShortcut(selecting ? .cancelAction : nil)
                    .disabled(!selecting && list.isEmpty)
                    .help("Select several clips to assign or delete. You can also Command-click or Shift-click clips.")
                    .accessibilityLabel(selecting ? "Done selecting clips" : "Select clips")
                }
                .padding(.horizontal, 4)

                // Transport bar above the clip list
                HStack(spacing: 6) {
                    Button { store.activeSingingArea = .clips; store.selectPreviousClip() } label: {
                        Image(systemName: "backward.end.fill").font(.system(size: 11))
                    }
                    .buttonStyle(Quiet())
                    .disabled(list.isEmpty)
                    .accessibilityLabel("Previous clip")

                    Button { store.activeSingingArea = .clips; store.toggleClipSequencePlayback() } label: {
                        Image(systemName: isClipPlaying ? "pause.fill" : "play.fill").font(.system(size: 11))
                    }
                    .buttonStyle(Quiet())
                    .disabled(list.isEmpty)
                    .accessibilityLabel(isClipPlaying ? "Pause clip playback" : "Play clips sequentially")

                    Button { store.activeSingingArea = .clips; store.selectNextClip() } label: {
                        Image(systemName: "forward.end.fill").font(.system(size: 11))
                    }
                    .buttonStyle(Quiet())
                    .disabled(list.isEmpty)
                    .accessibilityLabel("Next clip")

                    if let idx = activeClipIndex, list.indices.contains(idx) {
                        Text("\(idx + 1)/\(list.count) · \(list[idx].lyric)")
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.soft)
                            .lineLimit(1).truncationMode(.tail)
                    } else {
                        Text("Space plays all")
                            .font(.system(size: 10.5)).foregroundStyle(Color.soft).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(Color.sand.opacity(0.8), in: .rect(cornerRadius: 7))

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.singingClips.isEmpty && store.allSingers.isEmpty {
                            Text("Record, import, or use Guided to add a singer and build clean syllable clips.")
                                .font(.system(size: 12)).foregroundStyle(Color.soft)
                                .padding(.horizontal, 6).padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ForEach(store.allSingers) { singer in
                                groupSection(
                                    key: singer.id.uuidString,
                                    title: singer.hasReading ? singer.name : "\(singer.name) (clips)",
                                    singerID: singer.id,
                                    items: clips(forSinger: singer.id, in: store.singingClips)
                                )
                            }
                            if !unassignedClips.isEmpty || store.allSingers.isEmpty {
                                groupSection(
                                    key: "unassigned",
                                    title: "Unassigned",
                                    singerID: nil,
                                    items: unassignedClips
                                )
                            }
                        }
                    }
                }

                if selecting { selectionBar }

                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Button { store.activeSingingArea = .clips; store.singingSheet = .recordClip } label: {
                            HStack(spacing: 5) { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 8, height: 8); Text("Record") }
                        }
                        Button { store.activeSingingArea = .clips; store.importSingingClipFile() } label: { Label("Import", systemImage: "square.and.arrow.up") }
                    }
                    .buttonStyle(Outlined(height: 32, fill: true))
                    Button { store.activeSingingArea = .clips; store.singingSheet = .guidedPack } label: {
                        Label("Record a voice", systemImage: "music.mic")
                    }
                    .buttonStyle(Outlined(height: 32, fill: true))
                }
            }
            .padding(10)
            .background(Color.panel.opacity(0.65), in: .rect(cornerRadius: 12))
            .modifier(ActiveAreaStyle(active: store.activeSingingArea == .clips, cornerRadius: 12))
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded { store.activeSingingArea = .clips })
        }
        .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 16)
        .frame(maxHeight: .infinity).background(Color.tint)
        .onChange(of: focusedClip) { _, id in store.clipSelectionFocused = id != nil }
        .onDisappear { store.clipSelectionFocused = false }
        .confirmationDialog("Move “\(deletingSong?.displayTitle ?? "")” to the Trash?",
                            isPresented: .init(get: { deletingSong != nil }, set: { if !$0 { deletingSong = nil } }),
                            presenting: deletingSong) { item in
            Button("Move to Trash", role: .destructive) { store.deleteSong(item) }
                .disabled(!store.canDeleteSong)
        } message: { _ in Text("Exported files stay where they are.") }
        .confirmationDialog("Move \(selectedClips.count) clip\(selectedClips.count == 1 ? "" : "s") to the Trash?",
                            isPresented: $confirmingClipDelete) {
            Button("Move to Trash", role: .destructive) { deleteSelection() }
        } message: { Text("Lyrics and notes stay in your songs.") }
    }

    private var selectionBar: some View {
        let count = selectedClips.count
        return HStack(spacing: 6) {
            Text("\(count) selected").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Color.ink)
            Spacer(minLength: 0)
            Menu("Assign") {
                ForEach(store.allSingers) { singer in
                    Button(singer.name) { assignSelection(to: singer.id) }
                }
                Divider()
                Button("Unassigned") { assignSelection(to: nil) }
            }
            .menuStyle(.button).buttonStyle(Quiet()).fixedSize().disabled(count == 0)
            .accessibilityLabel("Assign selected clips to a singer")
            Button { confirmingClipDelete = true } label: { Image(systemName: "trash").font(.system(size: 12)) }
                .buttonStyle(Quiet()).disabled(count == 0)
                .help("Delete selected clips").accessibilityLabel("Delete selected clips")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(Color.sand.opacity(0.8), in: .rect(cornerRadius: 7))
    }

    private func endSelection() {
        focusedClip = nil
        store.clipSelectionFocused = false
        selecting = false
        selection = []
        selectionAnchor = nil
    }

    private func toggleSelection(_ id: UUID) {
        if selection.remove(id) == nil { selection.insert(id) }
        selectionAnchor = id
    }

    /// Plain click picks one clip; Command toggles; Shift takes the visible range from the last click.
    private func clickClip(_ id: UUID) {
        store.activeSingingArea = .clips
        let modifiers = NSEvent.modifierFlags
        let previous = selectionAnchor ?? store.selectedClipID
        if modifiers.contains(.shift) {
            let visible = orderedClips.filter { clip in
                let singer = store.allSingers.first { $0.id == clip.singerID }
                return !collapsedGroups.contains(singer?.id.uuidString ?? "unassigned")
            }.map(\.id)
            guard let to = visible.firstIndex(of: id) else { return }
            let from = previous.flatMap { visible.firstIndex(of: $0) } ?? to
            selecting = true
            selection.formUnion(visible[min(from, to)...max(from, to)])
            selectionAnchor = visible[from]
        } else if modifiers.contains(.command) {
            // As in Finder, the clip already highlighted joins the first Command-click.
            if !selecting, let previous, previous != id { selection = [previous] }
            selecting = true
            toggleSelection(id)
        } else if selecting {
            toggleSelection(id)
        } else {
            store.selectedClipID = id
            selectionAnchor = id
        }
    }

    private func assignSelection(to singerID: UUID?) {
        for clip in selectedClips where clip.singerID != singerID {
            store.assignClip(clip.id, toSinger: singerID)
        }
        endSelection()
    }

    private func deleteSelection() {
        for clip in selectedClips {
            if player.key == "clip-\(clip.id)" { player.stop() }
            store.deleteSingingClip(clip)
        }
        // Anything that couldn't be trashed stays selected.
        selection = Set(selectedClips.map(\.id))
        if selection.isEmpty { endSelection() }
    }

    private func groupSection(key: String, title: String, singerID: UUID?, items: [SingingClip]) -> some View {
        let collapsed = collapsedGroups.contains(key)
        let isDrop = dropTargetGroup == key
        let missing = missingSongClips(song: store.currentSong, singerID: singerID, clips: store.singingClips)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if collapsed { collapsedGroups.remove(key) } else { collapsedGroups.insert(key) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.soft)
                    Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(items.count)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Color.soft)
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(isDrop ? Color.chosen : Color.sand.opacity(0.55), in: .rect(cornerRadius: 6))
                .overlay {
                    if isDrop { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accent, lineWidth: 1.5) }
                }
            }
            .buttonStyle(.plain)
            .dropDestination(for: String.self) { strings, _ in
                guard let payload = strings.first, payload.hasPrefix("clip:"),
                      let clipID = UUID(uuidString: String(payload.dropFirst(5))) else { return false }
                store.assignClip(clipID, toSinger: singerID, beforeClipID: nil)
                return true
            } isTargeted: { targeted in
                dropTargetGroup = targeted ? key : (dropTargetGroup == key ? nil : dropTargetGroup)
            }

            if !missing.isEmpty {
                HStack(spacing: 6) {
                    Text("\(missing.count) syllable\(missing.count == 1 ? "" : "s") in this song not recorded")
                        .font(.system(size: 10.5)).foregroundStyle(Color.soft)
                    Spacer(minLength: 0)
                    Button("Record") {
                        store.guidedRequest = (.songMissing, singerID)
                        store.singingSheet = .guidedPack
                    }
                    .buttonStyle(Quiet())
                }
                .help("Optional. These can be generated from a narration sample: " + missing.joined(separator: ", "))
            }
            if selecting && !items.isEmpty {
                let ids = Set(items.map(\.id))
                let all = ids.isSubset(of: selection)
                Button(all ? "Deselect group" : "Select group") {
                    if all { selection.subtract(ids) } else { selection.formUnion(ids) }
                }
                .buttonStyle(Quiet())
                .accessibilityLabel("\(all ? "Deselect" : "Select") all clips in \(title)")
            }
            if !collapsed {
                if items.isEmpty {
                    Text("Drag clips here to assign")
                        .font(.system(size: 10.5)).foregroundStyle(Color.soft)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                } else {
                    ForEach(items) { clip in
                        clipRow(clip, groupSingerID: singerID)
                    }
                }
            }
        }
    }

    private func clipRow(_ clip: SingingClip, groupSingerID: UUID?) -> some View {
        let key = "clip-\(clip.id)"
        let selected = selecting ? selection.contains(clip.id) : (store.selectedClipID == clip.id || player.key == key)
        let isDrop = dropTargetClip == clip.id
        return HStack(spacing: 6) {
            if selecting {
                Button { toggleSelection(clip.id) } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13)).foregroundStyle(selected ? Color.accent : Color.soft)
                }
                .buttonStyle(.plain)
                .focused($focusedClip, equals: clip.id)
                .accessibilityLabel("\(selected ? "Deselect" : "Select") \(clip.name)")
            } else {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9)).foregroundStyle(Color.soft.opacity(0.8))
                    .help("Drag to reorder or assign to a singer")
            }
            Button {
                store.activeSingingArea = .clips
                store.playClip(clip, sequential: false)
            } label: { PlayMark(playing: player.isPlaying(key), size: 24) }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying(key) ? "Pause \(clip.name)" : "Play \(clip.name)")
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.lyric).font(.system(size: 13, weight: selected ? .semibold : .medium)).lineLimit(1)
                Text(clip.name).font(.system(size: 10.5)).foregroundStyle(Color.soft).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: selecting && selected ? "Deselect" : "Select") {
                selecting = true
                toggleSelection(clip.id)
            }
            Spacer(minLength: 0)
            Menu {
                Button {
                    store.assignClip(clip.id, toSinger: nil)
                } label: {
                    if clip.singerID == nil { Label("Unassigned", systemImage: "checkmark") } else { Text("Unassigned") }
                }
                ForEach(store.allSingers) { singer in
                    Button {
                        store.assignClip(clip.id, toSinger: singer.id)
                    } label: {
                        if clip.singerID == singer.id { Label(singer.name, systemImage: "checkmark") } else { Text(singer.name) }
                    }
                }
            } label: { Image(systemName: "person.wave.2").font(.system(size: 11)).frame(width: 20, height: 22) }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Assign clip to singer")
                .accessibilityLabel("Assign \(clip.name) to singer")
            Button { store.activeSingingArea = .clips; store.singingSheet = .editClip(clip) } label: { Image(systemName: "scissors").font(.system(size: 11)) }
                .buttonStyle(Quiet()).help("Edit or trim clip").accessibilityLabel("Edit or trim \(clip.name)")
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(selected ? Color.chosen.opacity(0.65) : Color.field.opacity(0.65), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isDrop ? Color.accent : (selected ? Color.accent.opacity(0.55) : Color.rule), lineWidth: isDrop ? 2 : 1)
        }
        .contentShape(.rect)
        .onTapGesture { clickClip(clip.id) }
        .draggable("clip:\(clip.id.uuidString)")
        .dropDestination(for: String.self) { strings, _ in
            guard let payload = strings.first, payload.hasPrefix("clip:"),
                  let clipID = UUID(uuidString: String(payload.dropFirst(5))) else { return false }
            store.assignClip(clipID, toSinger: groupSingerID, beforeClipID: clip.id)
            return true
        } isTargeted: { targeted in
            dropTargetClip = targeted ? clip.id : (dropTargetClip == clip.id ? nil : dropTargetClip)
        }
    }
}

private struct InstrumentalEditor: View {
    @EnvironmentObject var store: Store
    @Binding var song: SongProject

    private func field(_ area: InstrumentalArea, _ key: WritableKeyPath<InstrumentalArea, Double>) -> Binding<Double> {
        Binding(get: {
            (song.instrumentals?.first { $0.id == area.id } ?? area)[keyPath: key]
        }, set: { value in
            guard let index = song.instrumentals?.firstIndex(where: { $0.id == area.id }) else { return }
            song.instrumentals?[index][keyPath: key] = value
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Parts without singing").bold()
                Button("Suggest") { store.suggestInstrumentals() }
                    .disabled(store.singingBusy || !(song.instrumentals ?? []).isEmpty)
                    .help("Find quieter sections. Clear existing regions to suggest again.")
                Button("Add at playhead") {
                    let end = song.backingEnd ?? song.backingDuration
                    let start = min(max(song.backingStart, song.backingStart + store.melodyPlayhead), max(0, end - 0.1))
                    song.instrumentals = (song.instrumentals ?? []) + [InstrumentalArea(start: start, end: min(end, start + 4))]
                }
                Button("Clear") { song.instrumentals = [] }
                    .disabled((song.instrumentals ?? []).isEmpty)
            }
            Text("Times are seconds in the backing file. Spread over backing keeps notes out of these parts.")
                .font(.caption).foregroundStyle(Color.soft)
            ForEach(song.instrumentals ?? []) { area in
                HStack {
                    Text("From")
                    TextField("Start", value: field(area, \.start), format: .number).frame(width: 82)
                    Text("to")
                    TextField("End", value: field(area, \.end), format: .number).frame(width: 82)
                    Text("s")
                    Button("Go to start") { store.melodyPlayhead = max(0, area.start - song.backingStart) }
                    Button("Remove") { song.instrumentals?.removeAll { $0.id == area.id } }
                }
            }
        }
    }
}

private let allHarmonyKeys: [String] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"].flatMap { ["\($0) major", "\($0) minor"] }

struct SingingEditorView: View {
    @EnvironmentObject var store: Store
    @State private var backingWave: (levels: [Double], seconds: Double)?
    /// By ID, so removing or reordering phrases, or changing song, can't retarget another line.
    @State private var lyricsTargetID: UUID?
    @State private var expandedPhrases: Set<UUID> = []
    @AppStorage("singingTimingTools") private var showTimingTools = false
    @State private var showHum = false
    @State private var dropTargetPhrase: UUID?
    @State private var dropTargetNote: UUID?
    @State private var chordsDraft = ""

    private var songBinding: Binding<SongProject> {
        Binding(get: { store.currentSong }, set: { store.currentSong = $0 })
    }

    private var tempoBinding: Binding<Double> {
        Binding(get: { store.currentSong.bpm }, set: { bpm in
            var song = store.currentSong
            song.bpm = bpm
            song.beatGrid = nil
            store.previousTempo.removeValue(forKey: song.id)
            store.currentSong = song
        })
    }

    var body: some View {
        let song = store.currentSong
        let backingURL = store.backingURL(of: song)
        let validation = song.scoreWarning
        let lyricsTarget = song.phrases.firstIndex { $0.id == lyricsTargetID }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                VStack(alignment: .leading, spacing: 6) {
                    Heading("Song title")
                    HStack(spacing: 12) {
                        TextField("Untitled song", text: songBinding.title).textFieldStyle(.plain)
                            .font(.system(size: 22, weight: .semibold)).kerning(-0.6)
                        Menu {
                            Button("Import song file (JSON)…") { store.importSongJSON() }
                            Button("Export song file (JSON)…") { store.exportSongJSON() }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Song file").accessibilityLabel("Song file options")
                    }
                }
                SongSteps(song: song)

                // Backing track card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Heading("Backing track")
                        Spacer()
                        if let name = song.backingName {
                            Text(name).font(.system(size: 12)).foregroundStyle(Color.soft).lineLimit(1)
                        }
                        Button(backingURL == nil ? "Import backing…" : "Replace…") {
                            store.importBackingTrack()
                        }
                        .buttonStyle(Outlined(height: 30))
                    }
                    if let backingURL, let wave = backingWave {
                        WaveformTrimmer(
                            url: backingURL,
                            levels: wave.levels,
                            duration: wave.seconds,
                            start: songBinding.backingStart,
                            end: Binding(
                                get: { song.backingEnd ?? wave.seconds },
                                set: { songBinding.wrappedValue.backingEnd = $0 }
                            ),
                            minLength: 1.0,
                            playKey: "backing-\(song.id)",
                            playTitle: song.backingName ?? "Backing track"
                        )
                    } else {
                        Text("Import an original or authorized instrumental track (WAV, MP3, M4A, FLAC). You can trim its start and end right here.")
                            .font(.system(size: 13)).foregroundStyle(Color.soft)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.sand.opacity(0.6), in: .rect(cornerRadius: 10))
                    }
                    HStack {
                        Button("Update tempo…") { store.changeTempo() }.disabled(backingURL == nil)
                        Button("Half time") { store.changeTempo(factor: 0.5) }.disabled(song.bpm < 60)
                        Button("Double time") { store.changeTempo(factor: 2) }.disabled(song.bpm > 150)
                        if store.previousTempo[song.id] != nil {
                            Button("Undo tempo") { store.undoTempo() }
                        }
                    }
                    HStack(spacing: 24) {
                        HStack(spacing: 8) {
                            Text("BPM").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.soft)
                            TextField("90", value: tempoBinding, format: .number)
                                .textFieldStyle(.plain).font(.system(size: 13)).monospacedDigit()
                                .frame(width: 64).padding(.horizontal, 8).padding(.vertical, 6).modifier(Boxed())
                            Stepper("BPM", value: tempoBinding, in: 30...300, step: 1).labelsHidden()
                        }
                        HStack(spacing: 8) {
                            Text("Beat 0 offset (s)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.soft)
                            TextField("0.0", value: songBinding.offset, format: .number)
                                .textFieldStyle(.plain).font(.system(size: 13)).monospacedDigit()
                                .frame(width: 68).padding(.horizontal, 8).padding(.vertical, 6).modifier(Boxed())
                        }
                        Spacer()
                    }
                }
                .padding(16)
                .background(Color.panel, in: .rect(cornerRadius: 12))
                .modifier(ActiveAreaStyle(active: store.activeSingingArea == .backing, cornerRadius: 12))
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded { store.activeSingingArea = .backing })

                VStack(alignment: .leading, spacing: 8) {
                    Heading("Lyrics")
                    TextEditor(text: Binding(get: { song.lyrics ?? "" }, set: { songBinding.wrappedValue.lyrics = $0 }))
                        .font(.system(size: 15)).scrollContentBackground(.hidden).frame(minHeight: 75)
                        .padding(8).modifier(Boxed()).accessibilityLabel("Song lyrics")
                    HStack {
                        Text(lyricsTarget.map { "Applies to Phrase \($0 + 1) only." } ?? "One line per phrase. Use hyphens to choose your own splits.")
                            .font(.system(size: 12)).foregroundStyle(Color.soft)
                        Spacer()
                        if song.phrases.count > 1 {
                            Picker("Target", selection: Binding(get: { lyricsTarget.map { song.phrases[$0].id } },
                                                                set: { lyricsTargetID = $0 })) {
                                Text("All phrases").tag(Optional<UUID>.none)
                                ForEach(Array(song.phrases.enumerated()), id: \.element.id) { i, phrase in
                                    Text("Phrase \(i + 1)").tag(Optional<UUID>.some(phrase.id))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 130)
                        }
                        Button("Fit lyrics to notes") {
                            store.fitLyrics(targetPhraseIndex: lyricsTarget)
                        }
                        .buttonStyle(Outlined(height: 30))
                        .disabled(song.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                        Button("Create melody") {
                            store.composeMelody(tryAnother: false, keyOverride: "", chordsOverride: "")
                        }
                        .buttonStyle(Outlined(height: 30))
                        .disabled(backingURL == nil || store.singingBusy || song.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                        if song.keyName != nil {
                            Button("Try another") {
                                store.composeMelody(tryAnother: true)
                            }
                            .buttonStyle(Outlined(height: 30))
                            .disabled(backingURL == nil || store.singingBusy || song.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                        }
                        if song.keyName != nil || song.hasWords {
                            Button {
                                store.previewMelodyTone()
                            } label: { Label("Preview tune", systemImage: "play.fill") }
                            .buttonStyle(Outlined(height: 30))
                            .disabled(backingURL == nil || store.singingBusy || song.phrases.allSatisfy { $0.notes.isEmpty })
                        }
                    }
                    if let keyName = song.keyName {
                        HStack(spacing: 12) {
                            HStack(spacing: 6) {
                                Text("Key").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.soft)
                                Picker("Key", selection: Binding(
                                    get: { allHarmonyKeys.contains(keyName) ? keyName : "C major" },
                                    set: { nextKey in store.composeMelody(tryAnother: false, keyOverride: nextKey, chordsOverride: "") }
                                )) {
                                    ForEach(allHarmonyKeys, id: \.self) { k in Text(k).tag(k) }
                                }
                                .labelsHidden().frame(width: 118)
                                .disabled(store.singingBusy)
                            }
                            HStack(spacing: 6) {
                                Text("Chords").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.soft)
                                TextField("C Am F G", text: $chordsDraft)
                                    .textFieldStyle(.plain).font(.system(size: 12.5))
                                    .padding(.horizontal, 8).padding(.vertical, 5).modifier(Boxed())
                                Button("Apply") {
                                    store.composeMelody(tryAnother: false, keyOverride: keyName, chordsOverride: chordsDraft)
                                }
                                .buttonStyle(Outlined(height: 28))
                                .disabled(backingURL == nil || store.singingBusy)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .onChange(of: song.id) { _, _ in chordsDraft = song.chordsText ?? "" }
                .onChange(of: song.chordsText) { _, new in chordsDraft = new ?? "" }
                .onAppear { chordsDraft = song.chordsText ?? "" }
                // Phrases & notes
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Heading("Phrases & melody")
                        if store.isMixOutdated(for: song) {
                            Text("Mix outdated — click Render mix to update")
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .foregroundStyle(Color.accentText)
                                .background(Color.chosen, in: .capsule)
                        }
                        Spacer()
                        Button { addPhrase() } label: { Label("Add phrase", systemImage: "plus") }
                            .buttonStyle(Outlined(height: 30))
                    }
                    DisclosureGroup("Timing tools", isExpanded: $showTimingTools) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Button("Spread over backing") { store.fitTiming(matchBacking: true) }
                                    .disabled(backingURL == nil || store.singingBusy)
                                    .help("Fit lines from the first note to the end of the backing. You see a preview first.")
                                Button("Fix overlaps") { store.fitTiming(phraseIndex: nil) }
                                    .disabled(backingURL == nil || store.singingBusy)
                                    .help("Move overlapping notes forward across the whole song.")
                                Button("Hum the melody…") { showHum = true }
                                    .disabled(backingURL == nil || store.singingBusy)
                                    .help("Sing along with the backing track and turn it into notes.")
                                    .sheet(isPresented: $showHum) { HumSheet() }
                                Button("Melody from a sung guide…") { store.detectMelody() }
                                    .disabled(store.singingBusy)
                                    .help("Take note pitches and timing from a recording of the tune.")
                            }
                            .buttonStyle(Outlined(height: 30))
                            if store.canUndoMelody {
                                HStack(spacing: 8) {
                                    Button("Undo melody") { store.undoMelody() }
                                        .buttonStyle(Outlined(height: 30))
                                        .disabled(store.singingBusy || store.exporting)
                                        .help("Restore the melody from before the last accepted hum or guide. Available until you make further edits.")
                                        .accessibilityHint("Restores the melody from before the last accepted hum or guide. Available until you make further edits.")
                                    Text("Restores the melody from before your last accepted hum or guide, until you make further edits.")
                                        .font(.caption).foregroundStyle(Color.soft)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if backingURL != nil { InstrumentalEditor(song: songBinding) }
                        }
                        .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12, weight: .medium))
                    if let warning = validation, song.hasWords {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.accentText)
                            Text(warning.replacingOccurrences(of: "Use Fit timing.", with: "Press Fix timing."))
                                .font(.system(size: 12)).foregroundStyle(Color.accentText)
                            Spacer()
                            if backingURL != nil {
                                Button("Fix timing") { store.fitTiming(phraseIndex: nil) }
                                    .buttonStyle(Outlined(height: 26)).disabled(store.singingBusy)
                            }
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.chosen.opacity(0.45), in: .rect(cornerRadius: 8))
                    }
                    MelodyRoll(song: songBinding, wave: backingWave)
                    ForEach(Array(song.phrases.enumerated()), id: \.element.id) { pIndex, phrase in
                        phraseCard(pIndex, phrase)
                    }
                }
                .padding(16)
                .background(Color.panel, in: .rect(cornerRadius: 12))
                .modifier(ActiveAreaStyle(active: store.activeSingingArea == .melody, cornerRadius: 12))
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded { store.activeSingingArea = .melody })
            }
            .padding(.horizontal, 34).padding(.vertical, 20)
        }
        .background(Color.paper)
        .task(id: backingURL) {
            backingWave = backingURL.flatMap { waveform($0, bars: 96) }
            if let wave = backingWave, store.currentSong.backingEnd == nil {
                store.currentSong.backingEnd = wave.seconds
            }
        }
    }

    private func phraseCard(_ pIndex: Int, _ phrase: SongPhrase) -> some View {
        let defaultName = store.singerName(store.currentSong.defaultClipID) ?? store.allSingers.first?.name ?? "No singer"
        let selectedName = store.singerName(phrase.voiceClipID) ?? "Default · \(defaultName)"
        let collapsed = !expandedPhrases.contains(phrase.id)
        let isDrop = dropTargetPhrase == phrase.id
        let previewText = phrase.notes.map(\.lyric).filter { !$0.isEmpty }.joined(separator: " ")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11)).foregroundStyle(Color.soft)
                    .help("Drag phrase to reorder")
                Button {
                    if collapsed { expandedPhrases.insert(phrase.id) } else { expandedPhrases.remove(phrase.id) }
                } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.soft)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "Expand phrase \(pIndex + 1)" : "Collapse phrase \(pIndex + 1)")
                Text("Phrase \(pIndex + 1)").font(.system(size: 13, weight: .semibold))
                if collapsed {
                    Text("· \(phrase.notes.count) note\(phrase.notes.count == 1 ? "" : "s")\(previewText.isEmpty ? "" : " · \(previewText)")")
                        .font(.system(size: 12)).foregroundStyle(Color.soft).lineLimit(1)
                }
                Spacer(minLength: 4)
                Menu {
                    Button("Default · \(defaultName)") { setPhraseVoice(pIndex, nil) }
                    ForEach(store.allSingers) { singer in
                        Button(singer.hasReading ? singer.name : "\(singer.name) (clips)") { setPhraseVoice(pIndex, singer.id) }
                    }
                } label: {
                    Label(selectedName, systemImage: "person.wave.2").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(store.allSingers.isEmpty)
                Button("Fit timing") { store.fitTiming(phraseIndex: pIndex) }
                    .buttonStyle(Quiet())
                    .disabled(store.backingURL(of: store.currentSong) == nil || store.singingBusy)
                    .help("Fit timing only for Phrase \(pIndex + 1)")
                Button { addNote(to: pIndex) } label: { Label("Note", systemImage: "plus") }
                    .buttonStyle(Quiet())
                Button { confirmPhraseRemoval(phrase.id) } label: { Image(systemName: "trash").font(.system(size: 12)) }
                    .buttonStyle(Quiet()).disabled(store.currentSong.phrases.count <= 1)
                    .help("Remove phrase").accessibilityLabel("Remove phrase \(pIndex + 1)")
            }
            if !collapsed {
                ForEach(Array(phrase.notes.enumerated()), id: \.element.id) { nIndex, note in
                    let flatIndex = store.currentSong.phrases.prefix(pIndex).reduce(0) { $0 + $1.notes.count } + nIndex
                    noteRow(pIndex, nIndex, flatIndex, phrase.id, note)
                }
            }
        }
        .padding(14)
        .background(Color.panel, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isDrop ? Color.accent : Color.rule, lineWidth: isDrop ? 2 : 1)
        }
        .draggable("phrase:\(phrase.id.uuidString)")
        .dropDestination(for: String.self) { strings, _ in
            guard let payload = strings.first else { return false }
            if payload.hasPrefix("phrase:"), let fromID = UUID(uuidString: String(payload.dropFirst(7))) {
                guard let fromIdx = store.currentSong.phrases.firstIndex(where: { $0.id == fromID }),
                      fromIdx != pIndex else { return false }
                var s = store.currentSong
                s.phrases = reorderPhrases(s.phrases, from: fromIdx, to: pIndex)
                s.lastNoteSources = nil
                store.currentSong = s
                return true
            }
            if payload.hasPrefix("note:") {
                let parts = payload.split(separator: ":").map(String.init)
                guard parts.count == 3, let fromPID = UUID(uuidString: parts[1]), let fromNID = UUID(uuidString: parts[2]),
                      let fromPIdx = store.currentSong.phrases.firstIndex(where: { $0.id == fromPID }),
                      let fromNIdx = store.currentSong.phrases[fromPIdx].notes.firstIndex(where: { $0.id == fromNID }) else { return false }
                var s = store.currentSong
                let targetCount = s.phrases[pIndex].notes.count
                s.phrases = moveSongNote(s.phrases, fromPhrase: fromPIdx, fromNote: fromNIdx, toPhrase: pIndex, toNote: targetCount)
                s.lastNoteSources = nil
                store.currentSong = s
                return true
            }
            return false
        } isTargeted: { targeted in
            dropTargetPhrase = targeted ? phrase.id : (dropTargetPhrase == phrase.id ? nil : dropTargetPhrase)
        }
    }

    private func noteRow(_ pIndex: Int, _ nIndex: Int, _ flatIndex: Int, _ phraseID: UUID, _ note: SongNote) -> some View {
        let isDrop = dropTargetNote == note.id
        let sourceCode: String? = {
            guard let sources = store.currentSong.lastNoteSources, sources.indices.contains(flatIndex) else { return nil }
            return sources[flatIndex]
        }()
        let binding = Binding<SongNote>(
            get: {
                let s = store.currentSong
                guard s.phrases.indices.contains(pIndex), s.phrases[pIndex].notes.indices.contains(nIndex) else { return note }
                return s.phrases[pIndex].notes[nIndex]
            },
            set: { updated in
                var s = store.currentSong
                guard s.phrases.indices.contains(pIndex), s.phrases[pIndex].notes.indices.contains(nIndex) else { return }
                var marked = updated
                if marked.beat != note.beat || marked.beats != note.beats || marked.midi != note.midi {
                    marked.userEdited = true
                }
                s.phrases[pIndex].notes[nIndex] = marked
                store.currentSong = s
            }
        )
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10)).foregroundStyle(Color.soft.opacity(0.8))
                .padding(.top, 14)
                .help("Drag syllable note to reorder or move to another phrase")
            VStack(alignment: .leading, spacing: 2) {
                Text("Beat").font(.system(size: 10)).foregroundStyle(Color.soft)
                TextField("0", value: binding.beat, format: .number)
                    .textFieldStyle(.plain).font(.system(size: 12)).monospacedDigit()
                    .frame(width: 58).padding(.horizontal, 6).padding(.vertical, 5).modifier(Boxed())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Length").font(.system(size: 10)).foregroundStyle(Color.soft)
                TextField("1", value: binding.beats, format: .number)
                    .textFieldStyle(.plain).font(.system(size: 12)).monospacedDigit()
                    .frame(width: 58).padding(.horizontal, 6).padding(.vertical, 5).modifier(Boxed())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Pitch").font(.system(size: 10)).foregroundStyle(Color.soft)
                Picker("Pitch", selection: binding.midi) {
                    ForEach(40...81, id: \.self) { m in
                        Text("\(midiName(m)) (\(m))").tag(m)
                    }
                }
                .labelsHidden().frame(width: 102)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Lyric syllable").font(.system(size: 10)).foregroundStyle(Color.soft)
                HStack(spacing: 4) {
                    TextField("ah", text: binding.lyric)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .padding(.horizontal, 8).padding(.vertical, 5).modifier(Boxed())
                    if !store.singingClips.isEmpty {
                        Menu {
                            ForEach(store.singingClips) { clip in
                                Button("\(clip.lyric) (\(clip.name))") { binding.wrappedValue.lyric = clip.lyric }
                            }
                        } label: { Image(systemName: "chevron.down").font(.system(size: 10)).frame(width: 22, height: 26) }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .help("Pick lyric from clips")
                    }
                }
            }
            if let sourceCode {
                let personal = sourceCode == "clip" || sourceCode == "recording"
                Text(sourceLabel(sourceCode))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .foregroundStyle(personal ? Color.accentText : Color.soft)
                    .background(personal ? Color.chosen : Color.track, in: .capsule)
                    .padding(.top, 14)
                    .accessibilityLabel("Audio source: \(sourceLabel(sourceCode))")
            }
            Spacer(minLength: 0)
            Button { confirmNoteRemoval(phraseID, note.id) } label: { Image(systemName: "minus.circle").font(.system(size: 13)) }
                .buttonStyle(Quiet()).padding(.top, 14)
                .disabled(store.currentSong.phrases[pIndex].notes.count <= 1)
                .accessibilityLabel("Remove note")
        }
        .padding(.vertical, 2).padding(.horizontal, 4)
        .background(isDrop ? Color.chosen.opacity(0.45) : Color.clear, in: .rect(cornerRadius: 6))
        .overlay {
            if isDrop { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accent, lineWidth: 1.5) }
        }
        .draggable("note:\(phraseID.uuidString):\(note.id.uuidString)")
        .dropDestination(for: String.self) { strings, _ in
            guard let payload = strings.first, payload.hasPrefix("note:") else { return false }
            let parts = payload.split(separator: ":").map(String.init)
            guard parts.count == 3, let fromPID = UUID(uuidString: parts[1]), let fromNID = UUID(uuidString: parts[2]),
                  let fromPIdx = store.currentSong.phrases.firstIndex(where: { $0.id == fromPID }),
                  let fromNIdx = store.currentSong.phrases[fromPIdx].notes.firstIndex(where: { $0.id == fromNID }) else { return false }
            if fromPIdx == pIndex && fromNIdx == nIndex { return false }
            var s = store.currentSong
            s.phrases = moveSongNote(s.phrases, fromPhrase: fromPIdx, fromNote: fromNIdx, toPhrase: pIndex, toNote: nIndex)
            s.lastNoteSources = nil
            store.currentSong = s
            return true
        } isTargeted: { targeted in
            dropTargetNote = targeted ? note.id : (dropTargetNote == note.id ? nil : dropTargetNote)
        }
    }

    private func addPhrase() {
        var s = store.currentSong
        let lastEnd = s.phrases.flatMap(\.notes).map { $0.beat + $0.beats }.max() ?? 0
        s.phrases.append(SongPhrase(notes: [SongNote(beat: lastEnd + 0.5, beats: 1, midi: s.suggestedPitch ?? 60, lyric: "")]))
        s.lastNoteSources = nil
        store.currentSong = s
        lyricsTargetID = s.phrases.last?.id
        if let added = s.phrases.last?.id { expandedPhrases.insert(added) }
    }

    private func confirmPhraseRemoval(_ id: UUID) {
        let alert = NSAlert()
        alert.messageText = "Remove this phrase?"
        alert.informativeText = "Its syllables and note settings will be removed."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              let index = store.currentSong.phrases.firstIndex(where: { $0.id == id }) else { return }
        removePhrase(index)
    }

    private func confirmNoteRemoval(_ phraseID: UUID, _ noteID: UUID) {
        let alert = NSAlert()
        alert.messageText = "Remove this syllable?"
        alert.informativeText = "Its note settings will be removed."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              let phrase = store.currentSong.phrases.firstIndex(where: { $0.id == phraseID }),
              let note = store.currentSong.phrases[phrase].notes.firstIndex(where: { $0.id == noteID }) else { return }
        removeNote(phrase, note)
    }

    private func removePhrase(_ idx: Int) {
        var s = store.currentSong
        guard s.phrases.count > 1, s.phrases.indices.contains(idx) else { return }
        s.phrases.remove(at: idx)
        s.lastNoteSources = nil
        store.currentSong = s
    }

    private func setPhraseVoice(_ idx: Int, _ clipID: UUID?) {
        var s = store.currentSong
        guard s.phrases.indices.contains(idx) else { return }
        s.phrases[idx].voiceClipID = clipID
        store.currentSong = s
    }

    private func addNote(to pIndex: Int) {
        var s = store.currentSong
        guard s.phrases.indices.contains(pIndex) else { return }
        expandedPhrases.insert(s.phrases[pIndex].id)
        let lastEnd = s.phrases[pIndex].notes.map { $0.beat + $0.beats }.max() ?? 0
        let lastMidi = s.phrases[pIndex].notes.last?.midi ?? 60
        let lyric = s.phrases[pIndex].voiceClipID.flatMap { store.singingClip($0)?.lyric }
            ?? store.singingClip(s.defaultClipID)?.lyric ?? ""
        s.phrases[pIndex].notes.append(SongNote(beat: lastEnd, beats: 1, midi: lastMidi, lyric: lyric))
        s.lastNoteSources = nil
        store.currentSong = s
    }

    private func removeNote(_ pIndex: Int, _ nIndex: Int) {
        var s = store.currentSong
        guard s.phrases.indices.contains(pIndex), s.phrases[pIndex].notes.count > 1,
              s.phrases[pIndex].notes.indices.contains(nIndex) else { return }
        s.phrases[pIndex].notes.remove(at: nIndex)
        s.lastNoteSources = nil
        store.currentSong = s
    }


}

struct SingingSettingsPanel: View {
    var onCollapse: (() -> Void)? = nil
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @State private var seedVCExpanded = false
    @State private var moreExpanded = false

    private var songBinding: Binding<SongProject> {
        Binding(get: { store.currentSong }, set: { store.currentSong = $0 })
    }

    var body: some View {
        let song = store.currentSong
        let hasMix = song.lastMixPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        let hasVocal = song.lastVocalPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Heading("Default singer")
                        Spacer()
                        if let onCollapse {
                            Button(action: onCollapse) { Image(systemName: "sidebar.right").font(.system(size: 13)) }
                                .buttonStyle(Quiet()).help("Collapse inspector").accessibilityLabel("Collapse inspector")
                        }
                    }
                    .padding(.bottom, 8)
                    let defaultSinger = store.allSingers.first { $0.id == song.defaultClipID } ?? store.allSingers.first
                    Select(label: "Default singer", value: defaultSinger.map { $0.hasReading ? $0.name : "\($0.name) (clips)" } ?? "Choose or add a singer…") {
                        ForEach(store.allSingers) { singer in
                            Button {
                                store.currentSong.defaultClipID = singer.id
                            } label: {
                                let label = singer.hasReading ? singer.name : "\(singer.name) (clips)"
                                if singer.id == defaultSinger?.id {
                                    Label(label, systemImage: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                        if !store.allSingers.isEmpty { Divider() }
                        Button {
                            store.singingSheet = .recordClip
                        } label: {
                            Label("New singer…", systemImage: "plus")
                        }
                    }

                    Color.rule.frame(height: 1).padding(.vertical, 20)
                    Heading("Mix levels").padding(.bottom, 12)
                    VStack(spacing: 14) {
                        Adjust("Backing level", songBinding.backingGain, 0...1, 0.05, format: "%.2f×")
                        Adjust("Vocal level", songBinding.vocalGain, 0...2, 0.05, format: "%.2f×")
                    }

                    Color.rule.frame(height: 1).padding(.vertical, 20)
                    DisclosureGroup("More options", isExpanded: $moreExpanded) {
                        VStack(alignment: .leading, spacing: 10) {
                    Toggle("Use sung vowels", isOn: Binding(
                        get: { song.useSungVowels ?? false },
                        set: { songBinding.wrappedValue.useSungVowels = $0 }
                    ))
                    Text("Blend matching Singer profile vowels into long generated notes. Record them in Guided syllables.")
                        .font(.caption).foregroundStyle(Color.soft)
                    Toggle("Prefer whole phrases", isOn: Binding(
                        get: { song.preferPhrases ?? false },
                        set: { songBinding.wrappedValue.preferPhrases = $0 }
                    ))
                    Text("Choose a Narration voice with a clear, transcribed reading. Fit lyrics first. Individual clips serve as backups.")
                        .font(.caption).foregroundStyle(Color.soft)
                    GuidanceCard(title: "For optimal singing results", items: [
                        "Use one clean, isolated syllable per clip (0.3–1.2 s) with a steady, clear vowel.",
                        "Trim silence, clicks, and breaths tightly using the start and end markers.",
                        "Match BPM and Beat 0 offset to your backing track so notes land on the grid.",
                        "Stay within roughly 5–7 semitones of the clip's spoken pitch for natural tone."
                    ])

                        }
                        .font(.system(size: 12, weight: .regular))
                        .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12, weight: .semibold))

                    Color.rule.frame(height: 1).padding(.vertical, 20)
                    seedVCSection(song: song)
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
            }

            VStack(spacing: 10) {
                if let sources = song.lastNoteSources, !sources.isEmpty {
                    let summary = sourceSummary(sources)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 11.5)).foregroundStyle(Color.soft)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if hasMix || hasVocal {
                    HStack(spacing: 8) {
                        Button {
                            if let path = song.lastMixPath {
                                player.toggle(URL(fileURLWithPath: path), key: "sing-mix-\(song.id)",
                                              title: "\(song.displayTitle) (Mix)", detail: "Singing take")
                            }
                        } label: { Label("Play mix", systemImage: "play") }
                            .disabled(!hasMix)
                        Button {
                            if let path = song.lastVocalPath {
                                player.toggle(URL(fileURLWithPath: path), key: "sing-vocal-\(song.id)",
                                              title: "\(song.displayTitle) (Vocal)", detail: "Vocal stem")
                            }
                        } label: { Label("Play vocal", systemImage: "waveform") }
                            .disabled(!hasVocal)
                    }
                    .buttonStyle(Outlined(height: 36, fill: true))
                }
                let risky = riskySyllables(song: song, clips: store.singingClips)
                if !risky.isEmpty {
                    Text("Check before rendering: " + risky.joined(separator: ", ") + " may lack a vowel. Join each with a neighboring syllable that contains one.")
                        .font(.caption).foregroundStyle(Color.accentText)
                }
                if store.singingBusy && !store.seedVCRefining {
                    VStack(alignment: .leading, spacing: 4) {
                        if let progress = store.singingProgress {
                            ProgressView(value: progress)
                        } else { ProgressView() }
                        Text(store.singingProgressMessage).font(.caption).foregroundStyle(Color.soft)
                    }
                }
                if store.singingBusy {
                    Button(store.singingStopping ? "Stopping…" : "Stop") { store.stopSinging() }
                        .buttonStyle(Outlined(height: 36, fill: true))
                        .disabled(store.singingStopping)
                }
                Button { store.renderCurrentSong() } label: {
                    HStack(spacing: 8) {
                        if store.singingBusy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "music.note") }
                        Text(store.singingBusy ? (store.seedVCRefining ? "Refining with Seed-VC…" : "Rendering mix…") : "Render mix")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(Filled())
                .clipShape(.rect(cornerRadius: 8))
                .disabled(!store.canRenderCurrentSong)

                Menu {
                    Section("Stereo mix") {
                        Button("Export Mix MP3…") { store.exportCurrentSong(stem: "mix", type: "mp3") }
                        Button("Export Mix WAV…") { store.exportCurrentSong(stem: "mix", type: "wav") }
                    }
                    .disabled(!hasMix)
                    Section("Vocal stem") {
                        Button("Export Vocal MP3…") { store.exportCurrentSong(stem: "vocal", type: "mp3") }
                        Button("Export Vocal WAV…") { store.exportCurrentSong(stem: "vocal", type: "wav") }
                    }
                    .disabled(!hasVocal)
                } label: { Label("Export audio", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .menuStyle(.button).buttonStyle(Outlined(height: 36, fill: true)).menuIndicator(.hidden)
                    .disabled(store.exporting || (!hasMix && !hasVocal))
            }
            .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
        }
        .background(Color.panel)
    }

    @ViewBuilder
    private func seedVCSection(song: SongProject) -> some View {
        let hasGuide = song.seedVCGuidePath.map { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) } ?? false
        let hasSource = hasGuide || (song.lastVocalPath.map { FileManager.default.fileExists(atPath: $0) } ?? false)
        let hasBacking = store.backingURL(of: song) != nil
        DisclosureGroup("Voice refinement (External Seed-VC)", isExpanded: $seedVCExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Optional external Seed-VC install (GPL-3.0, not bundled). Runs offline on this Mac.")
                    .font(.system(size: 11)).foregroundStyle(Color.soft)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Seed-VC folder").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.soft)
                    HStack(spacing: 6) {
                        Text(store.seedVC.directory.isEmpty ? "Not set" : URL(fileURLWithPath: store.seedVC.directory).lastPathComponent)
                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(store.seedVC.directory.isEmpty ? Color.soft : Color.ink)
                        Spacer(minLength: 4)
                        Button("Choose…") { store.chooseSeedVCDirectory() }.buttonStyle(Outlined(height: 26))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Seed-VC Python").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.soft)
                    HStack(spacing: 6) {
                        Text(store.seedVC.pythonPath.isEmpty ? "Not set" : store.seedVC.pythonPath)
                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.head)
                            .foregroundStyle(store.seedVC.pythonPath.isEmpty ? Color.soft : Color.ink)
                        Spacer(minLength: 4)
                        Button("Choose…") { store.chooseSeedVCPython() }.buttonStyle(Outlined(height: 26))
                    }
                }

                HStack {
                    Text("Steps").font(.system(size: 12)).foregroundStyle(Color.soft)
                    Spacer()
                    Text("\(store.seedVC.steps)").font(.system(size: 12)).monospacedDigit()
                    Stepper("Steps", value: $store.seedVC.steps, in: 10...50, step: 5).labelsHidden()
                }

                HStack {
                    Text("Pitch shift").font(.system(size: 12)).foregroundStyle(Color.soft)
                    Spacer()
                    Text("\(store.seedVC.semiToneShift > 0 ? "+" : "")\(store.seedVC.semiToneShift) st")
                        .font(.system(size: 12)).monospacedDigit()
                    Stepper("Pitch shift", value: $store.seedVC.semiToneShift, in: -12...12, step: 1).labelsHidden()
                }

                Toggle("Offline only", isOn: $store.seedVC.offlineOnly)
                    .font(.system(size: 12))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Guide vocal (optional)").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.soft)
                    HStack(spacing: 6) {
                        Text(song.seedVCGuidePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Uses rendered Vocal.wav")
                            .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(song.seedVCGuidePath == nil ? Color.soft : Color.ink)
                        Spacer(minLength: 4)
                        Button("Choose guide…") { store.chooseSongGuideFile() }.buttonStyle(Outlined(height: 26))
                        if song.seedVCGuidePath != nil {
                            Button("Clear") { store.currentSong.seedVCGuidePath = nil }.buttonStyle(Quiet())
                        }
                    }
                }

                Button { store.refineCurrentSongWithSeedVC() } label: {
                    HStack(spacing: 6) {
                        if store.seedVCRefining { ProgressView().controlSize(.small) }
                        else { Image(systemName: "wand.and.stars") }
                        Text(store.seedVCRefining ? "Refining…" : "Refine with Seed-VC")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(Outlined(height: 32, fill: true))
                .disabled(store.singingBusy || store.exporting || !store.seedVC.isConfigured || !hasBacking || !hasSource)
            }
            .padding(.top, 8)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color.ink)
    }
}

struct SingingClipEditor: View {
    let mode: SingingSheet
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @StateObject private var recorder = Recorder()
    @Environment(\.dismiss) private var dismiss
    @State private var captureMode: Int = 0
    @State private var promptIndex: Int = 0
    @State private var newSingerName = ""
    @State private var name = ""
    @State private var lyric = ""
    @State private var selectedSingerID: UUID? = nil
    @State private var transcript = ""
    @State private var transcribing = false
    @State private var suggestingRegions = false
    @State private var aligningRegions = false
    @State private var regions: [ClipRegion] = []
    @State private var selectedRegion: UUID?
    @State private var regionGroup = UUID()
    @State private var wave: (levels: [Double], seconds: Double)?
    @State private var trimStart = 0.0
    @State private var trimEnd = 0.0
    @State private var message: String?
    @State private var deleting = false

    private var editing: SingingClip? { if case .editClip(let c) = mode { c } else { nil } }
    private var recordingMode: Bool { if case .recordClip = mode { true } else { false } }
    private var isLongMode: Bool { editing == nil && captureMode == 1 }
    private var creatingNewSinger: Bool { selectedSingerID == newSingerSentinelID }
    private var file: URL? {
        switch mode {
        case .recordClip: recorder.file
        case .importClip(let url): url
        case .editClip(let clip): store.audio(of: clip)
        case .guidedPack: nil
        }
    }
    private var kept: Double { max(0, trimEnd - trimStart) }
    private var warning: String? {
        if let message { return message }
        if creatingNewSinger && newSingerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a name for the new singer."
        }
        guard file != nil else { return nil }
        guard wave != nil else { return "That file couldn't be opened as audio." }
        if trimStart < 0 || trimEnd > (wave?.seconds ?? 0) || trimStart >= trimEnd { return "Choose times within the recording." }
        if isLongMode {
            if kept < 3.0 { return "Keep at least 3 seconds — ideally 10 to 15." }
            if kept > 30.4 { return "Trim this sample down to 30 seconds or less (10–15 s is ideal)." }
        } else {
            if kept < 0.15 { return "Keep at least 0.15 seconds containing a clear vowel." }
            if kept > 10.0 { return "Trim this syllable clip down to 10 seconds or less (0.3–1.2 s is ideal)." }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editing != nil ? "Edit syllable clip" : isLongMode ? "Record a singer sample" : recordingMode ? "Record a syllable clip" : "Import a syllable clip")
                .font(.system(size: 22, weight: .semibold)).kerning(-0.5)
            Text(isLongMode
                 ? "Read 10–15 seconds naturally. This creates or upgrades the singer's main voice reference."
                 : "Select parts of the original recording and label them. Listen and adjust each selection before saving.")
                .font(.system(size: 13)).foregroundStyle(Color.soft).padding(.top, 6)

            if editing == nil {
                Segments(items: [(0, "Syllables"), (1, "Longer sample (3–30 s)")], selection: $captureMode)
                    .padding(.top, 12)
                    .onChange(of: captureMode) { _, new in
                        if new == 1 {
                            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                transcript = readingSamplePrompts[promptIndex].text
                            }
                            if selectedSingerID == nil {
                                selectedSingerID = store.allSingers.first?.id ?? newSingerSentinelID
                            }
                            if let wave { trimStart = 0; trimEnd = min(wave.seconds, 30.0) }
                        } else if let wave {
                            trimStart = 0; trimEnd = min(wave.seconds, 10.0)
                        }
                    }
            }

            HStack(spacing: 12) {
                if !isLongMode {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading("Clip name")
                        TextField("Singer A · ah", text: $name).textFieldStyle(.plain).font(.system(size: 14))
                            .padding(10).modifier(Boxed())
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Heading("Lyric syllable")
                        TextField("ah", text: $lyric).textFieldStyle(.plain).font(.system(size: 14))
                            .padding(10).modifier(Boxed())
                    }
                    .frame(width: 110)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Heading("Singer")
                    Picker("Singer", selection: $selectedSingerID) {
                        if !isLongMode {
                            Text("Unassigned").tag(Optional<UUID>.none)
                        }
                        ForEach(store.allSingers) { singer in
                            Text(singer.hasReading ? singer.name : "\(singer.name) (clips)").tag(Optional<UUID>.some(singer.id))
                        }
                        Divider()
                        Text("+ New singer…").tag(Optional<UUID>.some(newSingerSentinelID))
                    }
                    .labelsHidden()
                }
                .frame(minWidth: 165)
                if creatingNewSinger {
                    VStack(alignment: .leading, spacing: 6) {
                        Heading("New singer name")
                        TextField("Alex", text: $newSingerName).textFieldStyle(.plain).font(.system(size: 14))
                            .padding(10).modifier(Boxed())
                    }
                }
            }
            .padding(.top, 14)

            if isLongMode {
                HStack {
                    Heading("Text to read / exact words spoken")
                    Spacer()
                    Menu(readingSamplePrompts[promptIndex].name) {
                        ForEach(readingSamplePrompts.indices, id: \.self) { i in
                            Button(readingSamplePrompts[i].name) {
                                promptIndex = i
                                transcript = readingSamplePrompts[i].text
                            }
                        }
                    }
                    .menuStyle(.button).buttonStyle(Quiet()).fixedSize().disabled(recorder.recording)
                }.padding(.top, 12)
                TextEditor(text: $transcript)
                    .font(.system(size: 16, design: .serif)).lineSpacing(4).scrollContentBackground(.hidden)
                    .padding(8).frame(height: 100).modifier(Boxed())
            } else {
                HStack {
                    Heading("Original recording transcript (edit and review)")
                    Spacer()
                    Button(transcribing ? "Transcribing…" : "Suggest transcript") {
                        guard let source = file else { return }
                        let before = transcript
                        transcribing = true
                        store.engine.send("transcript", ["source": source.path]) { event in
                            transcribing = false
                            if let text = event.data["text"] as? String, transcript == before, file == source { transcript = text }
                            else if event.data["text"] == nil { message = event.message }
                        }
                    }.buttonStyle(Outlined(height: 30)).disabled(file == nil || recorder.recording || transcribing)
                }.padding(.top, 12)
                TextField("Enter or suggest a transcript, then review it", text: $transcript)
                    .textFieldStyle(.roundedBorder)
            }

            Group {
                if recorder.recording {
                    HStack(spacing: 12) {
                        Wave(levels: Array(repeating: 0, count: max(0, 90 - recorder.levels.count)) + recorder.levels)
                        Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                } else if let file, let wave {
                    WaveformTrimmer(
                        url: file,
                        levels: wave.levels,
                        duration: wave.seconds,
                        start: $trimStart,
                        end: $trimEnd,
                        minLength: isLongMode ? 3.0 : 0.15,
                        maxLength: isLongMode ? 30.0 : 10.0,
                        playKey: "clip-sheet",
                        playTitle: isLongMode ? "Singer sample" : (name.isEmpty ? "Syllable clip" : name)
                    )
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "mic").foregroundStyle(Color.soft)
                        Text(recorder.microphone).foregroundStyle(Color.soft)
                        Spacer()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                }
            }
            .padding(.top, 16)

            if wave != nil {
                HStack {
                    Text("Start (s)")
                    TextField("Start", value: $trimStart, format: .number.precision(.fractionLength(2))).textFieldStyle(.roundedBorder).frame(width: 80)
                    Text("End (s)")
                    TextField("End", value: $trimEnd, format: .number.precision(.fractionLength(2))).textFieldStyle(.roundedBorder).frame(width: 80)
                    Spacer()
                }.font(.system(size: 12)).padding(.top, 6)
            }
            if editing == nil, !isLongMode, file != nil, wave != nil {
                HStack {
                    Button(suggestingRegions ? "Analyzing…" : "Suggest regions", action: suggestRegions)
                        .buttonStyle(Outlined(height: 30)).disabled(suggestingRegions || aligningRegions || recorder.recording)
                    Button(aligningRegions ? "Aligning…" : "Align transcript", action: alignTranscriptRegions)
                        .buttonStyle(Outlined(height: 30))
                        .disabled(aligningRegions || suggestingRegions || recorder.recording
                                  || transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Add selected region") {
                        regions.append(ClipRegion(start: trimStart, end: trimEnd, lyric: lyric))
                        selectedRegion = nil
                    }.buttonStyle(Outlined(height: 30)).disabled(warning != nil)
                    if selectedRegion != nil {
                        Button("Update selected") {
                            guard let i = regions.firstIndex(where: { $0.id == selectedRegion }) else { return }
                            regions[i].start = trimStart
                            regions[i].end = trimEnd
                            regions[i].lyric = lyric
                        }.buttonStyle(Outlined(height: 30)).disabled(warning != nil)
                    }
                }.padding(.top, 10)
                Text("Suggest regions finds pauses; Align transcript estimates syllable boundaries from your reviewed transcript for manual review.")
                    .font(.system(size: 11)).foregroundStyle(Color.soft)
                if !regions.isEmpty {
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(regions) { region in
                                HStack {
                                    Button(String(format: "%.2f–%.2f s", region.start, region.end)) {
                                        trimStart = region.start; trimEnd = region.end
                                        lyric = region.lyric; selectedRegion = region.id
                                    }.buttonStyle(Outlined(height: 28))
                                    TextField("Enter syllable", text: clipRegionLyricBinding($regions, id: region.id)).textFieldStyle(.roundedBorder)
                                    Button("Remove") {
                                        regions.removeAll { $0.id == region.id }
                                        if selectedRegion == region.id { selectedRegion = nil }
                                    }.buttonStyle(Outlined(height: 28))
                                }
                            }
                        }
                    }.frame(maxHeight: 125)
                }
            }

            GuidanceCard(title: "For optimal syllable clips", items: [
                "Sing or speak one clear, steady syllable (aim for 0.3–1.2 seconds) with minimal vibrato.",
                "Drag the orange start and end markers to remove silence, mouth clicks, and breaths.",
                "Record in a quiet space close to the mic without clipping or heavy reverb."
            ])
            .padding(.top, 14)

            if recorder.denied {
                Button("Allow microphone access in System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }
            if let warning {
                Text(warning).font(.system(size: 12.5)).foregroundStyle(Color.accentText).padding(.top, 10)
            }

            HStack(spacing: 8) {
                if recordingMode {
                    Button(action: toggleRecord) {
                        HStack(spacing: 8) {
                            if recorder.recording { Image(systemName: "stop.fill").font(.system(size: 10)) }
                            else { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 9, height: 9) }
                            Text(recorder.recording ? "Stop" : file == nil ? "Start recording" : "Record again")
                        }
                    }
                    .buttonStyle(Outlined(height: 40))
                }
                if let clip = editing {
                    Button("Delete…") { deleting = true }.buttonStyle(Outlined(height: 40))
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.audio(of: clip)]) }
                        .buttonStyle(Outlined(height: 40))
                }
                Spacer()
                Button("Cancel") { close() }.buttonStyle(Outlined(height: 40)).keyboardShortcut(.cancelAction)
                if editing == nil && !isLongMode && !regions.isEmpty {
                    Button("Save selected clips", action: saveRegions).buttonStyle(Outlined(height: 40))
                        .disabled(recorder.recording || regions.contains { $0.lyric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
                Button(isLongMode ? "Save singer sample" : (editing == nil ? "Save clip" : "Save changes"), action: save).buttonStyle(Filled(height: 40))
                    .clipShape(.rect(cornerRadius: 8)).keyboardShortcut(.defaultAction)
                    .disabled(file == nil || recorder.recording || warning != nil
                              || (isLongMode ? transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  : ((editing == nil && !regions.isEmpty) || lyric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
            }
            .padding(.top, 18)
        }
        .padding(26).frame(width: 580).background(Color.paper).foregroundStyle(Color.ink)
        .onAppear(perform: begin)
        .onChange(of: recorder.file) { _, new in loadWave(new) }
        .onDisappear { recorder.discard() }
        .interactiveDismissDisabled(recorder.recording)
        .confirmationDialog("Move “\(editing?.name ?? "")” to the Trash?", isPresented: $deleting) {
            Button("Move to Trash", role: .destructive) {
                if let clip = editing { close(); store.deleteSingingClip(clip) }
            }
        }
    }

    private func suggestRegions() {
        guard let source = file else { return }
        suggestingRegions = true
        store.engine.send("clip_regions", ["source": source.path]) { event in
            suggestingRegions = false
            guard file == source else { return }
            guard let found = event.data["regions"] as? [[String: Double]] else {
                message = event.message; return
            }
            for item in found {
                guard let start = item["start"], let end = item["end"], end - start >= 0.15 else { continue }
                regions.append(ClipRegion(start: start, end: min(end, start + 10)))
            }
        }
    }

    private func alignTranscriptRegions() {
        guard let source = file else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        aligningRegions = true
        message = nil
        store.engine.send("align_regions", ["source": source.path, "text": text]) { event in
            aligningRegions = false
            guard file == source else { return }
            guard let found = event.data["regions"] as? [[String: Any]] else {
                message = event.message; return
            }
            for item in found {
                guard let start = (item["start"] as? NSNumber)?.doubleValue,
                      let end = (item["end"] as? NSNumber)?.doubleValue,
                      end - start >= 0.05 else { continue }
                let label = item["lyric"] as? String ?? ""
                regions.append(ClipRegion(start: start, end: min(end, start + 10), lyric: label))
            }
        }
    }

    private func resolveSelectedSingerForSave() -> UUID? {
        if selectedSingerID == newSingerSentinelID {
            guard let created = store.addSingingSinger(name: newSingerName) else { return nil }
            selectedSingerID = created.id
            newSingerName = ""
            return created.id
        }
        return selectedSingerID
    }

    private func saveRegions() {
        guard let file else { return }
        if selectedSingerID == newSingerSentinelID && newSingerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "Enter a name for the new singer."
            return
        }
        let targetSinger = resolveSelectedSingerForSave()
        player.stop()
        while let region = regions.first {
            guard store.addSingingClip(name: name + " · " + region.lyric, lyric: region.lyric,
                  transcript: transcript, groupID: regionGroup, singerID: targetSinger, from: file, trimStart: region.start, trimEnd: region.end) != nil else { return }
            regions.removeFirst()
            selectedRegion = nil
        }
        close()
    }

    private func loadWave(_ url: URL?) {
        regions = []; selectedRegion = nil; regionGroup = UUID()
        wave = url.flatMap { waveform($0, bars: 80) }
        trimStart = 0
        trimEnd = wave.map { min($0.seconds, isLongMode ? 30.0 : 10.0) } ?? 0
    }

    private func begin() {
        player.stop()
        switch mode {
        case .recordClip:
            selectedSingerID = store.allSingers.first { $0.id == store.currentSong.defaultClipID }?.id ?? store.allSingers.first?.id ?? newSingerSentinelID
        case .importClip(let url):
            name = url.deletingPathExtension().lastPathComponent
            lyric = name.components(separatedBy: CharacterSet.alphanumerics.inverted).first(where: { !$0.isEmpty }) ?? ""
            selectedSingerID = store.allSingers.first { $0.id == store.currentSong.defaultClipID }?.id ?? store.allSingers.first?.id ?? newSingerSentinelID
            loadWave(url)
        case .editClip(let clip):
            name = clip.name
            lyric = clip.lyric
            selectedSingerID = clip.singerID
            transcript = clip.transcript ?? ""
            loadWave(store.audio(of: clip))
        case .guidedPack: break
        }
    }

    private func toggleRecord() {
        if recorder.recording { recorder.finish(); return }
        player.stop()
        message = nil
        Task {
            do { try await recorder.start() } catch { message = error.localizedDescription }
        }
    }

    private func save() {
        guard let file, let wave else { return }
        player.stop()
        if isLongMode {
            let targetID = creatingNewSinger ? nil : selectedSingerID
            if store.saveLongerSingerSample(targetSingerID: targetID, newName: creatingNewSinger ? newSingerName : nil, text: transcript, from: file, trimStart: trimStart, trimEnd: trimEnd) != nil {
                close()
            }
            return
        }
        if creatingNewSinger && newSingerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "Enter a name for the new singer."
            return
        }
        let targetSinger = resolveSelectedSingerForSave()
        let trimmed = trimStart > 0.01 || trimEnd < wave.seconds - 0.01
        if var clip = editing {
            clip.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            clip.lyric = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
            clip.singerID = targetSinger
            clip.transcript = transcript
            store.updateSingingClip(clip, trimStart: trimmed ? trimStart : nil, trimEnd: trimmed ? trimEnd : nil)
            close()
        } else if store.addSingingClip(name: name, lyric: lyric, transcript: transcript, singerID: targetSinger, from: file, trimStart: trimStart, trimEnd: trimEnd) != nil {
            close()
        }
    }

    private func close() {
        player.stop()
        dismiss()
    }
}

private struct MelodyRoll: View {
    @Binding var song: SongProject
    let wave: (levels: [Double], seconds: Double)?
    @EnvironmentObject var player: Player
    @EnvironmentObject var store: Store
    @State private var selectedNotes: Set<UUID> = []
    @State private var moving: UUID?
    @State private var delta = CGSize.zero
    @State private var resizing: UUID?
    @State private var resizeDelta: CGFloat = 0
    @State private var beatWidth: Double = 64
    @State private var pinchBaseWidth: Double? = nil
    @State private var draggingCursor = false

    private var mixKey: String { "sing-mix-\(song.id)" }
    private var vocalKey: String { "sing-vocal-\(song.id)" }
    private var rollBackingKey: String { "roll-backing-\(song.id)" }
    private var rollMixKey: String { "roll-mix-\(song.id)" }
    private var isRollPlaying: Bool {
        player.isPlaying(rollMixKey) || player.isPlaying(rollBackingKey)
            || player.isPlaying(mixKey) || player.isPlaying(vocalKey)
    }
    private var rollCursor: Double {
        get { store.melodyPlayhead }
        nonmutating set { store.melodyPlayhead = newValue }
    }

    var body: some View {
        let notes = song.phrases.flatMap(\.notes)
        let high = max(65, (notes.map(\.midi).max() ?? 60) + 2)
        let low = min(55, (notes.map(\.midi).min() ?? 60) - 2)
        let height = CGFloat(high - low + 1) * 16
        let tempo = min(300, max(30, song.bpm))
        let scale = tempo / 60 * beatWidth
        let origin = max(0, song.offset) * scale
        let seconds = max(0, (song.backingEnd ?? song.backingDuration) - song.backingStart)
        let last = notes.map { $0.beat + $0.beats }.max() ?? 0
        let maxTime = max(seconds, max(0, song.offset) + song.seconds(at: last) + 0.5)
        let width = min(100000, max(512, seconds * scale, origin + song.seconds(at: last + 1) * scale))
        let canPlay = (song.lastMixPath.map { FileManager.default.fileExists(atPath: $0) } ?? false)
            || store.backingURL(of: song) != nil

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { togglePlayback(seconds: seconds) } label: {
                    PlayMark(playing: isRollPlaying, size: 26)
                }
                .buttonStyle(.plain)
                .disabled(!canPlay)
                .accessibilityLabel(isRollPlaying ? "Pause melody preview" : "Play from playhead")

                Text(String(format: "%.2f s", rollCursor))
                    .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Color.soft)
                    .frame(minWidth: 46, alignment: .leading)

                Text(song.beatGrid == nil ? "Fixed BPM" : "Tracked beats")
                    .font(.caption).foregroundStyle(Color.soft).fixedSize()
                    .help(song.beatGrid == nil ? "Use Update tempo to track the backing." : "Beat lines follow the detected timing.")
                Text("⌘-click to select · Drag to move · Edge resizes")
                    .font(.caption).foregroundStyle(Color.soft).lineLimit(1)
                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    Button { beatWidth = rollZoomWidth(current: beatWidth, step: -1) } label: {
                        Image(systemName: "minus").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(Quiet())
                    .disabled(beatWidth <= (rollZoomLevels.first ?? 32))
                    .accessibilityLabel("Zoom out melody roll")

                    Button("\(Int((beatWidth / 64 * 100).rounded()))%") { beatWidth = 64 }
                        .buttonStyle(Quiet())
                        .font(.system(size: 11)).monospacedDigit()
                        .help("Reset zoom to 100%")

                    Button { beatWidth = rollZoomWidth(current: beatWidth, step: 1) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(Quiet())
                    .disabled(beatWidth >= (rollZoomLevels.last ?? 160))
                    .accessibilityLabel("Zoom in melody roll")
                }
                .padding(.horizontal, 4)
                .background(Color.track, in: .rect(cornerRadius: 6))
            }

            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        for area in song.instrumentals ?? [] {
                            let a = max(0, area.start - song.backingStart)
                            let b = min(seconds, area.end - song.backingStart)
                            if b > a {
                                context.fill(Path(CGRect(x: a * scale, y: 0, width: (b-a)*scale, height: size.height)),
                                             with: .color(Color.orange.opacity(0.24)))
                            }
                        }
                        let beatCount = Int(max(0, song.beat(at: (width-origin)/scale))) + 1
                        for beat in 0...beatCount {
                            let x = origin + song.seconds(at: Double(beat)) * scale
                            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                                         with: .color(Color.ink.opacity(beat % 4 == 0 ? 0.3 : 0.1)))
                        }
                        for pitch in low...high where [1,3,6,8,10].contains(pitch % 12) {
                            context.fill(Path(CGRect(x: 0, y: (high - pitch) * 16, width: Int(width), height: 16)),
                                         with: .color(Color.ink.opacity(0.06)))
                        }
                        if let wave, wave.seconds > 0 {
                            let barStep = wave.seconds * scale / Double(wave.levels.count)
                            for (i, level) in wave.levels.enumerated() {
                                let x = Double(i) * barStep - song.backingStart * scale
                                guard x >= 0 else { continue }
                                guard x < seconds * scale else { break }
                                let h = min(1, level) * 30
                                context.fill(Path(CGRect(x: x, y: height + 36 - h / 2, width: max(1, barStep - 1), height: h)),
                                             with: .color(Color.soft))
                            }
                        }
                    }
                    .contentShape(.rect)
                    .onTapGesture { loc in
                        let sec = max(0, min(maxTime, loc.x / scale))
                        rollCursor = sec
                        seekActivePlayer(to: sec)
                    }

                    ForEach(notes) { note in
                        let x = origin + song.seconds(at: note.beat) * scale
                        let noteStartSec = max(0, song.offset) + song.seconds(at: note.beat)
                        let noteEndSec = max(0, song.offset) + song.seconds(at: note.beat + note.beats)
                        let isNotePlaying = isRollPlaying && rollCursor >= noteStartSec && rollCursor < noteEndSec
                        let shift = (moving == note.id || (moving != nil && selectedNotes.contains(moving!) && selectedNotes.contains(note.id))) ? delta : .zero
                        let singer = song.phrases.first(where: { $0.notes.contains(where: { $0.id == note.id }) })?.voiceClipID ?? song.defaultClipID
                        let palette: [Color] = [.accent, .blue, .purple, .green, .orange, .pink]
                        let singers = Array(Set(song.phrases.compactMap { $0.voiceClipID ?? song.defaultClipID })).sorted { $0.uuidString < $1.uuidString }
                        let color = palette[(singer.flatMap { singers.firstIndex(of: $0) } ?? 0) % palette.count]
                        let pillWidth = max(16, (noteEndSec - noteStartSec) * scale - 2 + (resizing == note.id ? resizeDelta : 0))
                        ZStack(alignment: .trailing) {
                            HStack(spacing: 0) {
                                Text(midiName(note.midi)).font(.system(size: 10, weight: .medium))
                                    .lineLimit(1).padding(.leading, 4).padding(.trailing, 8)
                                Spacer(minLength: 0)
                            }
                            .frame(width: pillWidth, height: 15)
                            .background(color, in: .rect(cornerRadius: 4))
                            .overlay {
                                if isNotePlaying || selectedNotes.contains(note.id) {
                                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white, lineWidth: 1.5)
                                }
                            }
                            .shadow(color: isNotePlaying ? Color.accent.opacity(0.55) : .clear, radius: isNotePlaying ? 5 : 0)
                            .foregroundStyle(.white)
                            .contentShape(.rect)
                            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                                .onChanged { moving = note.id; delta = $0.translation }
                                .onEnded { value in
                                    moving = nil
                                    delta = .zero
                                    var updated = song
                                    let ids = selectedNotes.contains(note.id) ? selectedNotes : [note.id]
                                    let selected = updated.phrases.flatMap(\.notes).filter { ids.contains($0.id) }
                                    let target = song.beat(at: song.seconds(at: note.beat) + value.translation.width / scale)
                                    let beatDelta = max(-(selected.map(\.beat).min() ?? 0), ((target - note.beat) * 4).rounded() / 4)
                                    let pitchDelta = min(81 - (selected.map(\.midi).max() ?? 81), max(40 - (selected.map(\.midi).min() ?? 40), -Int((value.translation.height / 16).rounded())))
                                    for p in updated.phrases.indices {
                                        for i in updated.phrases[p].notes.indices where ids.contains(updated.phrases[p].notes[i].id) {
                                            updated.phrases[p].notes[i].beat += beatDelta
                                            updated.phrases[p].notes[i].midi += pitchDelta
                                            if beatDelta != 0 || pitchDelta != 0 { updated.phrases[p].notes[i].userEdited = true }
                                        }
                                    }
                                    updated.lastNoteSources = nil
                                    song = updated
                                })

                            .simultaneousGesture(TapGesture().onEnded {
                                if NSEvent.modifierFlags.contains(.command) {
                                    if selectedNotes.contains(note.id) { selectedNotes.remove(note.id) } else { selectedNotes.insert(note.id) }
                                } else { selectedNotes = [note.id] }
                            })

                            // Right-edge length resize handle
                            ZStack {
                                Color.clear
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Color.white.opacity(0.85))
                                    .frame(width: 2, height: 9)
                            }
                            .frame(width: 9, height: 15)
                            .contentShape(.rect)
                            .help("Drag right edge to resize note length")
                            .accessibilityLabel("Resize \(note.lyric.isEmpty ? midiName(note.midi) : note.lyric) length")
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    resizing = note.id
                                    resizeDelta = value.translation.width
                                }
                                .onEnded { value in
                                    resizing = nil
                                    resizeDelta = 0
                                    let end = song.seconds(at: note.beat + note.beats) + value.translation.width / scale
                                    let nextBeats = max(0.25, ((song.beat(at: end) - note.beat) * 4).rounded() / 4)
                                    var updated = song
                                    for p in updated.phrases.indices {
                                        guard let i = updated.phrases[p].notes.firstIndex(where: { $0.id == note.id }) else { continue }
                                        updated.phrases[p].notes[i].beats = nextBeats
                                        updated.phrases[p].notes[i].userEdited = true
                                        song = updated
                                        break
                                    }
                                })
                        }
                        .offset(x: x + shift.width, y: CGFloat(high - note.midi) * 16 + shift.height)

                        Text(note.lyric).font(.caption).lineLimit(1)
                            .frame(width: pillWidth, alignment: .leading)
                            .offset(x: x + shift.width, y: height + 2)
                            .allowsHitTesting(false)
                    }

                    // Draggable interactive playhead across full roll height
                    let playheadX = max(0, min(width, rollCursor * scale))
                    ZStack(alignment: .top) {
                        Rectangle().fill(Color.ink.opacity(0.85)).frame(width: 2, height: height + 54)
                            .allowsHitTesting(false)
                        Circle().fill(Color.ink).frame(width: 11, height: 11)
                            .overlay { Circle().strokeBorder(Color.paper, lineWidth: 1.5) }
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                            .offset(y: -4)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("melody-roll-\(song.id)"))
                                .onChanged { value in
                                    draggingCursor = true
                                    let sec = max(0, min(maxTime, Double(value.location.x / scale)))
                                    rollCursor = sec
                                    seekActivePlayer(to: sec)
                                }
                                .onEnded { _ in draggingCursor = false })
                            .accessibilityElement()
                            .accessibilityLabel("Melody playhead")
                            .accessibilityValue(String(format: "%.2f seconds", rollCursor))
                            .accessibilityAdjustableAction { direction in
                                let deltaSec = direction == .increment ? 0.1 : -0.1
                                let sec = max(0, min(maxTime, rollCursor + deltaSec))
                                rollCursor = sec
                                seekActivePlayer(to: sec)
                            }
                    }
                    .frame(width: 20, height: height + 54, alignment: .top)
                    .offset(x: playheadX - 10)
                    .zIndex(2)
                }
                .frame(width: width, height: height + 54)
                .background(Color.sand)
                .coordinateSpace(name: "melody-roll-\(song.id)")
            }
            .frame(height: min(height + 60, 300))
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        let base = pinchBaseWidth ?? beatWidth
                        if pinchBaseWidth == nil { pinchBaseWidth = base }
                        beatWidth = clampedRollBeatWidth(base * Double(value.magnification))
                    }
                    .onEnded { _ in
                        pinchBaseWidth = nil
                    }
            )
        }
        .onChange(of: player.time) { _, value in
            guard !draggingCursor, let key = player.key else { return }
            if key == "backing-\(song.id)" || key == rollBackingKey {
                rollCursor = max(0, value - song.backingStart)
            } else if key == mixKey || key == vocalKey || key == rollMixKey {
                rollCursor = max(0, value)
            }
        }
        .onChange(of: song.id) { _, _ in rollCursor = 0 }
    }

    private func seekActivePlayer(to seconds: Double) {
        guard let key = player.key else { return }
        if key == "backing-\(song.id)" || key == rollBackingKey {
            player.seek(song.backingStart + seconds)
        } else if key == mixKey || key == vocalKey || key == rollMixKey {
            player.seek(seconds)
        }
    }

    private func togglePlayback(seconds: Double) {
        store.activeSingingArea = .melody
        store.toggleMelodyPlayback()
    }
}

// MARK: Next step

/// The four things a song needs, with a button for whichever comes next.
private struct SongSteps: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    let song: SongProject

    var body: some View {
        let hasBacking = store.backingURL(of: song) != nil
        let hasSinger = !store.voices.isEmpty || !store.singingClips.isEmpty
        let hasWords = song.hasWords
        let mix = song.lastMixPath.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
        let rendered = mix != nil && !store.isMixOutdated(for: song)
        let steps = [("Backing track", hasBacking), ("Singer", hasSinger), ("Words", hasWords), ("Render", rendered)]
        let next = steps.firstIndex { !$0.1 }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                ForEach(steps.indices, id: \.self) { i in
                    HStack(spacing: 5) {
                        Image(systemName: steps[i].1 ? "checkmark.circle.fill" : "\(i + 1).circle")
                            .foregroundStyle(steps[i].1 || i == next ? Color.accent : Color.soft)
                        Text(steps[i].0).font(.system(size: 12, weight: i == next ? .semibold : .regular))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Step \(i + 1), \(steps[i].0), \(steps[i].1 ? "done" : "to do")")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                switch next {
                case 0:
                    Button("Import backing…") { store.importBackingTrack() }.buttonStyle(Outlined(height: 30))
                    Text("Start with the instrumental you want to sing over.")
                case 1:
                    Button("Record a voice…") { store.singingSheet = .guidedPack }.buttonStyle(Outlined(height: 30))
                    Text("Karaoke mode walks you through it.")
                case 2:
                    Text("Type the words in Lyrics below, one line per phrase.")
                case 3:
                    Button("Render mix") { store.renderCurrentSong() }.buttonStyle(Outlined(height: 30))
                        .disabled(store.singingBusy || store.exporting)
                    Text(store.singingBusy ? "Working on it…" : "New words are fitted to notes for you.")
                default:
                    if let mix {
                        Button("Play mix") { player.toggle(mix, key: "sing-mix-\(song.id)", title: "\(song.displayTitle) (Mix)", detail: "Singing take") }
                            .buttonStyle(Outlined(height: 30))
                    }
                    Text("Your song is ready. Change anything below and render again.")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Color.soft)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sand.opacity(0.7), in: .rect(cornerRadius: 12))
    }
}

extension SongProject {
    var hasWords: Bool {
        lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || phrases.flatMap(\.notes).contains { !$0.lyric.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

// MARK: Guided syllable recording sheet

struct GuidedSyllableSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @StateObject private var recorder = Recorder()
    @Environment(\.dismiss) private var dismiss

    @State private var captureMode: Int = 2 // Karaoke
    @State private var promptIndex: Int = 0
    @State private var readingText: String = readingSamplePrompts[0].text
    @State private var newSingerName = ""
    @State private var longWave: (levels: [Double], seconds: Double)?
    @State private var longTrimStart = 0.0
    @State private var longTrimEnd = 0.0
    @State private var packKind: GuidedPackKind = .solfege
    @State private var packName = "My Voice"
    @State private var selectedSingerID: UUID? = nil
    /// A singer this sheet just made for the current pack; selecting it must not restart the pack.
    @State private var createdSingerID: UUID?
    @State private var items: [GuidedSyllableItem] = []
    @State private var index = 0
    @State private var completed: Set<Int> = []
    @State private var skipped: Set<Int> = []
    @State private var groupID = UUID()
    @State private var autoAdvance = true
    @State private var cleaning = false
    @State private var cleanedURL: URL?
    @State private var cleanedMeta: [String: Any] = [:]
    @State private var statusMessage = ""
    @State private var errorMessage: String?
    @StateObject private var karaoke = KaraokeRunner()
    @State private var octave = 0
    @State private var tolerance = 60.0
    @AppStorage("karaokeHeadphones") private var headphones = false
    @State private var importing = false
    @State private var importStatus = ""

    private var isLongMode: Bool { captureMode == 1 }
    private var isKaraoke: Bool { captureMode == 2 }
    private var creatingNewSinger: Bool { selectedSingerID == newSingerSentinelID }
    private var longKept: Double { max(0, longTrimEnd - longTrimStart) }
    private var longWarning: String? {
        if creatingNewSinger && newSingerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a name for the new singer."
        }
        guard recorder.file != nil else { return nil }
        guard longWave != nil else { return "That recording couldn't be opened as audio." }
        if longKept < 3.0 { return "Keep at least 3 seconds — ideally 10 to 15." }
        if longKept > 30.4 { return "Trim this sample down to 30 seconds or less (10–15 s is ideal)." }
        if readingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter the exact words spoken in this sample."
        }
        return nil
    }

    private var currentItem: GuidedSyllableItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    private var allDone: Bool {
        !items.isEmpty && (completed.count + skipped.count) >= items.count && !items.indices.contains(index)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isLongMode ? "Record a singer sample" : "Record a voice")
                        .font(.system(size: 22, weight: .semibold)).kerning(-0.5)
                    Text(isLongMode
                         ? "Read 10–15 seconds naturally. Save to create or upgrade the singer, then continue to syllables."
                         : isKaraoke ? "Hands-free: hear the note, sing it, and each close-enough take is saved as a clip."
                         : (packKind == .profile
                            ? "Select a Narration voice with a transcribed reading. Sing each vowel for 1–2 seconds on a comfortable steady pitch."
                            : "Say each syllable steadily. Silence and low rumble are trimmed automatically."))
                        .font(.system(size: 12.5)).foregroundStyle(Color.soft)
                }
                Spacer()
            }

            Segments(items: [(0, "Syllables"), (2, "Karaoke"), (1, "Longer sample (3–30 s)")], selection: $captureMode)
                .disabled(recorder.recording || cleaning || karaoke.running)

            HStack(spacing: 12) {
                if !isLongMode {
                    VStack(alignment: .leading, spacing: 4) {
                        Heading("Pack")
                        Picker("Pack", selection: $packKind) {
                            ForEach(GuidedPackKind.allCases) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 195)
                        .disabled(recorder.recording || cleaning || karaoke.running)
                    }
                    if !isKaraoke {
                        VStack(alignment: .leading, spacing: 4) {
                            Heading("Pack name")
                            TextField("My Voice", text: $packName)
                                .textFieldStyle(.plain).font(.system(size: 13))
                                .padding(.horizontal, 10).padding(.vertical, 6).modifier(Boxed())
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Heading("Singer")
                    Picker("Singer", selection: $selectedSingerID) {
                        if !isLongMode { Text("Unassigned").tag(Optional<UUID>.none) }
                        ForEach(store.allSingers) { singer in
                            Text(singer.hasReading ? singer.name : "\(singer.name) (clips)").tag(Optional<UUID>.some(singer.id))
                        }
                        Divider()
                        Text("+ New singer…").tag(Optional<UUID>.some(newSingerSentinelID))
                    }
                    .labelsHidden()
                    .frame(minWidth: 155)
                    .disabled(recorder.recording || cleaning || karaoke.running || (!isLongMode && cleanedURL != nil))
                }
                if creatingNewSinger {
                    VStack(alignment: .leading, spacing: 4) {
                        Heading("New singer name")
                        TextField("Alex", text: $newSingerName)
                            .textFieldStyle(.plain).font(.system(size: 13))
                            .padding(.horizontal, 10).padding(.vertical, 6).modifier(Boxed())
                    }
                }
            }

            if isLongMode {
                HStack {
                    Heading("Text to read / exact words spoken")
                    Spacer()
                    Menu(readingSamplePrompts[promptIndex].name) {
                        ForEach(readingSamplePrompts.indices, id: \.self) { i in
                            Button(readingSamplePrompts[i].name) {
                                promptIndex = i
                                readingText = readingSamplePrompts[i].text
                            }
                        }
                    }
                    .menuStyle(.button).buttonStyle(Quiet()).fixedSize().disabled(recorder.recording)
                }
                TextEditor(text: $readingText)
                    .font(.system(size: 16, design: .serif)).lineSpacing(4).scrollContentBackground(.hidden)
                    .padding(8).frame(height: 100).modifier(Boxed())

                if recorder.recording {
                    HStack(spacing: 12) {
                        Wave(levels: Array(repeating: 0, count: max(0, 90 - recorder.levels.count)) + recorder.levels)
                        Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                } else if let file = recorder.file, let longWave {
                    WaveformTrimmer(
                        url: file,
                        levels: longWave.levels,
                        duration: longWave.seconds,
                        start: $longTrimStart,
                        end: $longTrimEnd,
                        minLength: 3.0,
                        maxLength: 30.0,
                        playKey: "guided-long",
                        playTitle: "Singer sample"
                    )
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "mic").foregroundStyle(Color.soft)
                        Text(recorder.microphone).foregroundStyle(Color.soft)
                        Spacer()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                }

                if let warn = longWarning {
                    Text(warn).font(.system(size: 12)).foregroundStyle(Color.accentText)
                }
                if let errorMessage {
                    Text(errorMessage).font(.system(size: 12)).foregroundStyle(Color.accentText)
                }
                if recorder.denied {
                    Button("Allow microphone access in System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }

                HStack(spacing: 8) {
                    Button(action: toggleRecord) {
                        HStack(spacing: 8) {
                            if recorder.recording { Image(systemName: "stop.fill").font(.system(size: 10)) }
                            else { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 9, height: 9) }
                            Text(recorder.recording ? "Stop" : (recorder.file != nil ? "Record again" : "Start recording"))
                        }
                    }
                    .buttonStyle(Outlined(height: 38))
                    Spacer()
                    Button("Close") { close() }.buttonStyle(Outlined(height: 38))
                    Button("Save sample") { saveLongSample(continueToSyllables: false) }
                        .buttonStyle(Outlined(height: 38))
                        .disabled(recorder.file == nil || recorder.recording || longWarning != nil)
                    Button("Save & continue to syllables →") { saveLongSample(continueToSyllables: true) }
                        .buttonStyle(Filled(height: 38))
                        .clipShape(.rect(cornerRadius: 8))
                        .disabled(recorder.file == nil || recorder.recording || longWarning != nil)
                }
            } else {
            // Syllable progress pills
            if !items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            let isDone = completed.contains(i)
                            let isCurrent = i == index
                            Button {
                                guard !recorder.recording, !cleaning, !karaoke.running else { return }
                                index = i
                                clearPreview()
                            } label: {
                                HStack(spacing: 4) {
                                    if isDone { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                                    Text(item.lyric).font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .foregroundStyle(isCurrent ? .white : (isDone ? Color.accentText : Color.ink))
                                .background(isCurrent ? Color.accent : (isDone ? Color.chosen : Color.sand), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if items.isEmpty {
                VStack(spacing: 10) {
                    Text(packKind == .songMissing
                         ? "Your current song has no missing syllable clips. Try Solfege (do–ti) or Core vowels."
                         : "Choose a singer with a transcribed Narration reading first.")
                        .font(.system(size: 13)).foregroundStyle(Color.soft)
                    if packKind == .profile {
                        Button("Record longer sample first") {
                            captureMode = 1
                        }
                        .buttonStyle(Outlined(height: 32))
                    }
                }
                .padding(20).frame(maxWidth: .infinity)
                .background(Color.sand.opacity(0.65), in: .rect(cornerRadius: 12))
            } else if allDone {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundStyle(Color.accent)
                    Text("All done! Saved \(completed.count) syllable clip\(completed.count == 1 ? "" : "s") as one singer group.")
                        .font(.system(size: 14, weight: .medium))
                    Text(packKind == .profile ? "Enable Use sung vowels in the song to blend matching sustained vowels." : "Selecting any clip from this pack lets the song reuse all of its syllables.")
                        .font(.system(size: 12)).foregroundStyle(Color.soft)
                }
                .padding(24).frame(maxWidth: .infinity)
                .background(Color.sand.opacity(0.7), in: .rect(cornerRadius: 12))
            } else if isKaraoke, let item = currentItem {
                KaraokeCard(runner: karaoke, item: item, number: index + 1, total: items.count, shift: octave)
                HStack(spacing: 16) {
                    Picker("Octave", selection: $octave) {
                        Text("Lower").tag(-12)
                        Text("Middle").tag(0)
                        Text("Higher").tag(12)
                    }
                    Picker("Pass mark", selection: $tolerance) {
                        Text("Relaxed").tag(100.0)
                        Text("Normal").tag(60.0)
                        Text("Strict").tag(35.0)
                    }
                }
                .font(.system(size: 12)).disabled(karaoke.running)
                Toggle("I'm wearing headphones: keep the tone playing while I sing", isOn: $headphones)
                    .font(.system(size: 12)).disabled(karaoke.running)
                if !karaoke.note.isEmpty {
                    Text(karaoke.note).font(.system(size: 12)).foregroundStyle(Color.accentText)
                }
            } else if let item = currentItem {
                VStack(spacing: 10) {
                    Text("\(index + 1) of \(items.count)")
                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Color.soft)
                    Text(item.lyric)
                        .font(.system(size: 46, weight: .bold)).kerning(-1)
                        .foregroundStyle(Color.ink)
                    Text(item.hint)
                        .font(.system(size: 12.5)).foregroundStyle(Color.soft)
                    if let midi = item.midi {
                        Button { playPitch(midi) } label: {
                            Label("Play pitch (\(midiName(midi)))", systemImage: "tuningfork")
                        }
                        .buttonStyle(Outlined(height: 30))
                    }
                }
                .padding(.vertical, 18).frame(maxWidth: .infinity)
                .background(Color.sand.opacity(0.75), in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.rule) }

                // Live meter / cleaning indicator
                if recorder.recording {
                    HStack(spacing: 12) {
                        Wave(levels: Array(repeating: 0, count: max(0, 90 - recorder.levels.count)) + recorder.levels)
                        Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit()
                    }
                    .font(.system(size: 12)).padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                } else if cleaning {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Trimming silence and cleaning audio…").font(.system(size: 12.5)).foregroundStyle(Color.soft)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                } else if let cleanedURL {
                    HStack(spacing: 10) {
                        Button {
                            player.toggle(cleanedURL, key: "guided-clean", title: "Cleaned “\(item.lyric)”")
                        } label: { PlayMark(playing: player.isPlaying("guided-clean"), size: 30) }
                        .buttonStyle(.plain)
                        Text(statusMessage.isEmpty ? "Ready to save" : statusMessage)
                            .font(.system(size: 12)).foregroundStyle(Color.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(Color.sand, in: .rect(cornerRadius: 10))
                }
            }

            if let errorMessage {
                Text(errorMessage).font(.system(size: 12)).foregroundStyle(Color.accentText)
            }
            if isKaraoke && !importStatus.isEmpty {
                Text(importStatus).font(.system(size: 12))
            }
            if recorder.denied {
                Button("Allow microphone access in System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }

            if !isKaraoke {
                Toggle("Auto-save & advance after cleaning", isOn: $autoAdvance)
                    .font(.system(size: 12))
            }

            HStack(spacing: 8) {
                if isKaraoke && !items.isEmpty && completed.count < items.count {
                    Button(karaoke.running ? "Stop" : (completed.isEmpty ? "Start karaoke" : "Continue")) {
                        if karaoke.running { karaoke.stop(player: player) } else { startKaraoke() }
                    }
                    .buttonStyle(Filled(height: 38))
                    .clipShape(.rect(cornerRadius: 8))
                    .disabled(importing)
                } else if !isKaraoke && currentItem != nil && !allDone {
                    Button(action: toggleRecord) {
                        HStack(spacing: 8) {
                            if recorder.recording { Image(systemName: "stop.fill").font(.system(size: 10)) }
                            else { Circle().fill(Color(0xDF482C, 0xDF482C)).frame(width: 9, height: 9) }
                            Text(recorder.recording ? "Stop" : (cleanedURL != nil ? "Re-record" : "Start recording"))
                        }
                    }
                    .buttonStyle(Outlined(height: 38))
                    .disabled(cleaning)

                    Button("Skip") { skipCurrent() }
                        .buttonStyle(Outlined(height: 38))
                        .disabled(recorder.recording || cleaning)
                }
                if isKaraoke {
                    Button("Import from phone…") { importFromPhone() }
                        .buttonStyle(Outlined(height: 38))
                        .disabled(karaoke.running || importing)
                }
                Spacer()
                Button(allDone ? "Done" : "Close") { close() }
                    .buttonStyle(Outlined(height: 38))
                if let _ = currentItem, !isKaraoke, !allDone, cleanedURL != nil {
                    Button("Save & Next") { saveCurrentAndAdvance() }
                        .buttonStyle(Filled(height: 38))
                        .clipShape(.rect(cornerRadius: 8))
                        .disabled(recorder.recording || cleaning)
                }
            }
            }
        }
        .padding(24).frame(width: 580).background(Color.paper).foregroundStyle(Color.ink)
        .onAppear {
            selectedSingerID = store.allSingers.first { $0.id == store.currentSong.defaultClipID }?.id ?? store.allSingers.first?.id ?? newSingerSentinelID
            if let request = store.guidedRequest {
                store.guidedRequest = nil
                packKind = request.pack
                selectedSingerID = request.singer // nil is the Unassigned group
            }
            resetPack()
        }
        .onChange(of: captureMode) { _, new in
            karaoke.stop(player: player)
            clearPreview()
            errorMessage = nil
            if new == 1 {
                if selectedSingerID == nil {
                    selectedSingerID = store.allSingers.first?.id ?? newSingerSentinelID
                }
                if let url = recorder.file {
                    longWave = waveform(url, bars: 80)
                    longTrimStart = 0
                    longTrimEnd = longWave.map { min($0.seconds, 30.0) } ?? 0
                }
            }
        }
        .onChange(of: packKind) { _, _ in resetPack() }
        .onChange(of: selectedSingerID) { old, new in
            guard old != new, !isLongMode, packKind == .songMissing || packKind == .profile else { return }
            if new != nil && new == createdSingerID { createdSingerID = nil; return }
            if recorder.recording || cleaning || cleanedURL != nil {
                selectedSingerID = old
                errorMessage = "Finish or save the current recording before changing singer."
            } else { resetPack() }
        }
        .onChange(of: recorder.file) { _, newURL in
            guard let url = newURL else { return }
            if isLongMode {
                longWave = waveform(url, bars: 80)
                longTrimStart = 0
                longTrimEnd = longWave.map { min($0.seconds, 30.0) } ?? 0
            } else {
                cleanRecording(url)
            }
        }
        .onDisappear {
            karaoke.stop(player: player)
            recorder.discard()
            clearPreview()
        }
        .interactiveDismissDisabled(recorder.recording || cleaning || karaoke.running || importing)
    }

    private func importFromPhone() {
        errorMessage = nil
        let name = newSingerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !creatingNewSinger || !name.isEmpty else { errorMessage = "Enter a name for the new singer."; return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, .wav]
        panel.message = "Choose the file saved by the phone karaoke recorder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let result = try await store.importPhoneRecording(
                    url, singerID: creatingNewSinger ? nil : selectedSingerID, newName: name, packName: packName,
                    progress: { importStatus = $0 })
                selectedSingerID = result.singer
                newSingerName = ""
                importStatus = result.summary
            } catch {
                importStatus = ""
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startKaraoke() {
        errorMessage = nil
        clearPreview()
        var singer = selectedSingerID
        if creatingNewSinger {
            let name = newSingerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { errorMessage = "Enter a name for the new singer."; return }
            guard let created = store.addSingingSinger(name: name) else { return }
            singer = created.id
            createdSingerID = created.id
            selectedSingerID = created.id
            newSingerName = ""
        }
        let pack = items, kind = packKind, group = groupID
        let prefix = packName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Guided" : packName.trimmingCharacters(in: .whitespacesAndNewlines)
        skipped = []
        karaoke.start(
            pending: pack.indices.filter { !completed.contains($0) }, items: pack,
            settings: .init(shift: octave, tolerance: tolerance, headphones: headphones), player: player,
            select: { index = $0 },
            keep: { i, url in
                let cleaned: Result<(url: URL, meta: [String: Any]), Error> = await withCheckedContinuation { done in
                    store.previewCleanedClip(from: url) { done.resume(returning: $0) }
                }
                switch cleaned {
                case .failure(let error): return error.localizedDescription
                case .success(let take):
                    defer { try? FileManager.default.removeItem(at: take.url) }
                    if kind == .profile && ((take.meta["voicedSeconds"] as? NSNumber)?.doubleValue ?? 0) < 0.5 {
                        return "Hold the vowel a little longer."
                    }
                    let lyric = pack[i].lyric
                    guard store.saveCleanedSingingClip(name: "\(prefix) · \(lyric)", lyric: kind == .profile ? "sustain-" + lyric : lyric,
                                                       groupID: group, singerID: singer, cleanedURL: take.url) != nil else { return "Couldn't save that take." }
                    completed.insert(i)
                    if completed.count == pack.count { index = pack.count }
                    return nil
                }
            })
    }

    private func resetPack() {
        karaoke.stop(player: player)
        clearPreview()
        var song = store.currentSong
        if packKind == .songMissing {
            // Match the sidebar count: only this singer's lines. A singer with no lines yet gets the whole song.
            let own = song.phrases.filter { ($0.voiceClipID ?? song.defaultClipID) == selectedSingerID }
            if !own.isEmpty { song.phrases = own }
        }
        items = guidedSyllableItems(kind: packKind, song: song, existingClips: store.singingClips.filter { $0.singerID == selectedSingerID })
        if packKind == .profile && store.voice(selectedSingerID)?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            items = []
        }
        index = 0
        completed = []
        skipped = []
        groupID = UUID()
        errorMessage = nil
        statusMessage = ""
    }

    private func clearPreview() {
        if player.key == "guided-clean" || player.key == "guided-tone" { player.stop() }
        if let url = cleanedURL { try? FileManager.default.removeItem(at: url) }
        cleanedURL = nil
        cleanedMeta = [:]
        statusMessage = ""
    }

    private func playPitch(_ midi: Int) {
        guard let url = writeReferenceToneWAV(midi: midi) else { return }
        player.playRange(url, key: "guided-tone", title: "Pitch \(midiName(midi))", start: 0, end: 0.55)
    }

    private func toggleRecord() {
        if recorder.recording { recorder.finish(); return }
        clearPreview()
        errorMessage = nil
        Task {
            do { try await recorder.start() } catch { errorMessage = error.localizedDescription }
        }
    }

    private func cleanRecording(_ url: URL) {
        guard let item = currentItem else { return }
        cleaning = true
        errorMessage = nil
        store.previewCleanedClip(from: url) { result in
            cleaning = false
            switch result {
            case .failure(let err):
                errorMessage = err.localizedDescription
            case .success(let payload):
                if packKind == .profile && ((payload.meta["voicedSeconds"] as? NSNumber)?.doubleValue ?? 0) < 0.5 {
                    try? FileManager.default.removeItem(at: payload.url)
                    errorMessage = "Hold one steady vowel for at least a second and try again."
                    return
                }
                cleanedURL = payload.url
                cleanedMeta = payload.meta
                let dur = (payload.meta["duration"] as? NSNumber)?.doubleValue ?? 0
                let pitch = (payload.meta["midi"] as? NSNumber).map { " · \(midiName($0.intValue))" } ?? ""
                statusMessage = String(format: "Cleaned %.2f s%@ — peak normalized", dur, pitch)
                if autoAdvance && currentItem?.id == item.id {
                    saveCurrentAndAdvance()
                }
            }
        }
    }

    private func saveLongSample(continueToSyllables: Bool) {
        guard let url = recorder.file else { return }
        let targetID = creatingNewSinger ? nil : selectedSingerID
        guard let saved = store.saveLongerSingerSample(
            targetSingerID: targetID,
            newName: creatingNewSinger ? newSingerName : nil,
            text: readingText,
            from: url,
            trimStart: longTrimStart,
            trimEnd: longTrimEnd
        ) else { return }
        selectedSingerID = saved.id
        newSingerName = ""
        recorder.discard()
        longWave = nil
        if continueToSyllables {
            captureMode = 0
            resetPack()
        } else {
            close()
        }
    }

    private func saveCurrentAndAdvance() {
        guard let item = currentItem, let cleanedURL else { return }
        var targetSinger = selectedSingerID
        if targetSinger == newSingerSentinelID {
            let cleanNew = newSingerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanNew.isEmpty else {
                errorMessage = "Enter a name for the new singer."
                return
            }
            guard let created = store.addSingingSinger(name: cleanNew) else { return }
            createdSingerID = created.id
            selectedSingerID = created.id
            newSingerName = ""
            targetSinger = created.id
        }
        let prefix = packName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Guided" : packName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.saveCleanedSingingClip(name: "\(prefix) · \(item.lyric)", lyric: packKind == .profile ? "sustain-" + item.lyric : item.lyric, groupID: groupID, singerID: targetSinger, cleanedURL: cleanedURL) != nil else {
            return
        }
        completed.insert(index)
        skipped.remove(index)
        clearPreview()
        advanceIndex()
    }

    private func skipCurrent() {
        skipped.insert(index)
        clearPreview()
        advanceIndex()
    }

    private func advanceIndex() {
        if let next = ((index + 1)..<items.count).first(where: { !completed.contains($0) && !skipped.contains($0) }) {
            index = next
        } else if let earlier = (0..<items.count).first(where: { !completed.contains($0) && !skipped.contains($0) }) {
            index = earlier
        } else {
            index = items.count
        }
    }

    private func close() {
        player.stop()
        dismiss()
    }
}

struct MissingClipSheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @StateObject private var recorder = Recorder()
    let request: NeededClip
    @State private var cleaned: URL?
    @State private var busy = false
    @State private var message = ""

    private func clearTake() {
        player.stop()
        if let cleaned { try? FileManager.default.removeItem(at: cleaned) }
        cleaned = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Render paused · note \(request.number) of \(request.total)").font(.headline)
            Text(store.singerName(request.singer) ?? "Assigned singer").foregroundStyle(Color.soft)
            Text(request.lyric).font(.system(size: 38, weight: .bold))
            Text(request.hint)
            Text("Target pitch \(midiName(request.midi)) · Saved as “\(request.lyric)”")
            if recorder.recording {
                Text(String(format: "Recording %.1f s", recorder.seconds)).monospacedDigit()
            }
            if busy { ProgressView() }
            if recorder.denied { Text("Allow microphone access in System Settings to record this syllable.") }
            if !message.isEmpty { Text(message).foregroundStyle(Color.accentText) }
            HStack {
                Button("Cancel render") { store.stopSinging() }
                Spacer()
                Button(recorder.recording ? "Stop" : (cleaned == nil ? "Record" : "Re-record")) {
                    if recorder.recording { recorder.finish(); return }
                    clearTake()
                    message = ""
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await recorder.start() } catch { message = error.localizedDescription }
                    }
                }.disabled(busy)
                if let cleaned {
                    Button("Preview") { player.toggle(cleaned, key: "missing-clip", title: request.lyric, detail: "Preview") }
                    Button("Save & resume") { player.stop(); store.resumeSinging(request, cleaned: cleaned) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24).frame(width: 490).background(Color.paper).foregroundStyle(Color.ink)
        .interactiveDismissDisabled()
        .onChange(of: recorder.file) { _, url in
            guard let url, store.neededClip?.id == request.id else { return }
            busy = true
            store.previewCleanedClip(from: url) { result in
                busy = false
                switch result {
                case .failure(let error): message = error.localizedDescription
                case .success(let take):
                    guard store.neededClip?.id == request.id else {
                        try? FileManager.default.removeItem(at: take.url)
                        return
                    }
                    cleaned = take.url
                }
            }
        }
        .onDisappear { recorder.discard(); clearTake() }
    }
}
