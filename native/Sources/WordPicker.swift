import AppKit
import AVFoundation
import SwiftUI

/// A read-only passage. The confirmed range is in UTF-16 units of `text`,
/// so each occurrence of a repeated word stays distinct.
struct WordPicker: View {
    private let text: String
    private let onSelect: (NSRange) -> Void
    @State private var selection: Selection?

    init(text: String, onSelect: @escaping (NSRange) -> Void) {
        self.text = text
        self.onSelect = onSelect
    }

    /// A range together with the text it was selected in.
    fileprivate struct Selection {
        let source: String
        let range: NSRange
    }

    private var confirmable: NSRange? {
        guard let selection else { return nil }
        return TextOccurrence(source: selection.source, range: selection.range)?.range(in: text)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            SelectionView(text: text) { selection = $0 }
                .frame(minHeight: 120)
                .background(Color.field, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule) }
            Button("Use selection") {
                if let confirmable { onSelect(confirmable) }
            }
            .buttonStyle(Outlined())
            .disabled(confirmable == nil)
            .accessibilityHint("Confirms the text selected in the passage")
        }
        .onChange(of: Array(text.utf16)) { selection = nil }
    }
}

private struct SelectionView: NSViewRepresentable {
    let text: String
    let onSelection: (WordPicker.Selection?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 8, height: 10)
            view.setAccessibilityLabel("Passage")
            view.setAccessibilityHelp("Select a word or phrase, then choose Use selection")
            view.delegate = context.coordinator
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSelection = onSelection
        guard let view = scroll.documentView as? NSTextView,
              !(view.string as NSString).isEqual(to: text) else { return }
        // Replacing the text moves the selection; do not report that while SwiftUI is updating.
        context.coordinator.replacing = true
        view.string = text
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.font = .systemFont(ofSize: 15)
        view.textColor = NSColor(Color.ink)
        context.coordinator.replacing = false
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelection: (WordPicker.Selection?) -> Void = { _ in }
        var replacing = false

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !replacing, let view = notification.object as? NSTextView else { return }
            // Only one continuous selection can be confirmed.
            onSelection(view.selectedRanges.count == 1
                ? WordPicker.Selection(source: view.string, range: view.selectedRange())
                : nil)
        }
    }
}

/// Audition only. No project changes or writes to the original take.
struct WordPreview: View {
    let text: String
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var selected: TextOccurrence?
    @State private var audio: AVAudioFile?
    @State private var engine: AVAudioEngine?
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var level = 1.0
    @State private var length = 1.0
    @State private var error: String?

    private var duration: Double {
        guard let audio else { return 0 }
        return Double(audio.length) / audio.processingFormat.sampleRate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview a word or phrase").font(.title2.bold())
            Text("Select text, then find its start and end by ear. Timing is manual. Nothing is saved.")
                .fixedSize(horizontal: false, vertical: true)
            WordPicker(text: text) { range in
                stop()
                selected = TextOccurrence(source: text, range: range)
                start = 0
                end = duration
            }.frame(height: 160)
            if let context = selected?.context(in: text, radius: 25),
               let range = Range(context.highlight, in: context.text), duration > 0 {
                Text(context.text[..<range.lowerBound]) +
                    Text(context.text[range]).bold().foregroundColor(.accentColor) +
                    Text(context.text[range.upperBound...])
                control("Start (s)", $start, 0...duration)
                control("End (s)", $end, 0...duration)
                control("Volume", $level, 0.1...1)
                control("Length", $length, 0.7...1.5)
                HStack {
                    Button("Original") { play(adjusted: false) }
                    Button("Adjusted") { play(adjusted: true) }
                }.disabled(start >= end)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Stop") { stop() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 520)
        .onAppear {
            audio = try? AVAudioFile(forReading: url)
            if duration <= 0 { error = "This reading could not be opened." }
        }
        .onDisappear { stop() }
    }

    private func control(_ label: String, _ value: Binding<Double>, _ bounds: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).frame(width: 80, alignment: .leading)
            Slider(value: value, in: bounds).accessibilityLabel(label)
            Text(String(format: "%.3f", value.wrappedValue)).monospacedDigit()
        }.onChange(of: value.wrappedValue) { stop() }
    }

    private func stop() {
        engine?.stop()
        engine = nil
    }

    private func play(adjusted: Bool) {
        stop()
        guard let audio else { return }
        let format = audio.processingFormat
        let first = AVAudioFramePosition(start * format.sampleRate)
        let last = min(audio.length, AVAudioFramePosition(end * format.sampleRate))
        guard last > first, let count = AVAudioFrameCount(exactly: last - first) else {
            error = "Choose a playable time range."
            return
        }
        let graph = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let tempo = AVAudioUnitTimePitch()
        graph.attach(node)
        graph.attach(tempo)
        graph.connect(node, to: tempo, format: format)
        graph.connect(tempo, to: graph.mainMixerNode, format: format)
        node.volume = adjusted ? Float(level) : 1
        tempo.rate = adjusted ? Float(1 / length) : 1
        tempo.bypass = !adjusted || length == 1
        node.scheduleSegment(audio, startingFrame: first, frameCount: count, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak graph] _ in
            DispatchQueue.main.async {
                if let graph, engine === graph { stop() }
            }
        }
        do {
            try graph.start()
            engine = graph
            error = nil
            node.play()
        } catch { self.error = "Unable to play this selection. Check your audio output." }
    }
}
