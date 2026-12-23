import AppKit
import AVFoundation
import SwiftUI

extension HistoryItem: Identifiable {}

struct HistorySection: Identifiable {
    let id: Date
    let title: String
    let items: [HistoryItem]
}

struct ReplacementRequest: Equatable {
    let itemID: UUID
    let heard: String
    let inDetail: Bool
}

struct HistoryIssue {
    let title: String
    let message: String
}

enum HistoryFormat {
    static func dayTitle(for day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        if !calendar.isDate(day, equalTo: now, toGranularity: .year) { style = style.year() }
        return day.formatted(style)
    }

    static func caption(for item: HistoryItem, includingDate: Bool = false) -> String {
        let when = includingDate
            ? item.createdAt.formatted(date: .long, time: .shortened)
            : item.createdAt.formatted(date: .omitted, time: .shortened)
        var parts = [when, duration(item.duration)]
        if let language = languageName(item.language) { parts.append(language) }
        return parts.joined(separator: " · ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? Int(min(max(seconds, 1), 86_400).rounded()) : 1
        return Duration.seconds(whole).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    // English is the default, and "auto" says nothing about the words.
    static func languageName(_ code: String) -> String? {
        guard !code.isEmpty, code != "en", code != "auto" else { return nil }
        return Config.languages.first(where: { $0.0 == code })?.1
            ?? Locale.current.localizedString(forLanguageCode: code)
    }
}

@MainActor
final class HistoryModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var items: [HistoryItem] = []
    @Published private(set) var sections: [HistorySection] = []
    @Published private(set) var playable: Set<UUID> = []
    @Published var query = "" {
        didSet { if query != oldValue { regroup() } }
    }
    @Published var selection: UUID?
    @Published private(set) var hoveredID: UUID?
    @Published private(set) var playingID: UUID?
    @Published private(set) var copiedID: UUID?
    @Published var detail: HistoryItem?
    @Published var replacement: ReplacementRequest?
    @Published var issue: HistoryIssue?
    @Published var hotkeyTitle: String
    @Published var busy = false
    @Published private(set) var focusRequest = 0

    var onImport: (() -> Void)?
    var onPaste: ((HistoryItem) -> Void)?
    var pasteTargetName: (() -> String?)?

    private let source: () -> [HistoryItem]
    private var visible: [HistoryItem] = []
    private var player: AVAudioPlayer?
    private var copyReset: Task<Void, Never>?

    init(hotkeyTitle: String, source: @escaping () -> [HistoryItem]) {
        self.hotkeyTitle = hotkeyTitle
        self.source = source
        super.init()
        reload()
    }

    var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var selectedItem: HistoryItem? { item(selection) }

    var playbackFraction: Double {
        guard let player, player.duration > 0 else { return 0 }
        return min(max(player.currentTime / player.duration, 0), 1)
    }

    var pasteTitle: String {
        if let name = pasteTargetName?(), !name.isEmpty { return "Paste into \(name)" }
        return "Paste"
    }

    func item(_ id: UUID?) -> HistoryItem? {
        guard let id else { return nil }
        return visible.first { $0.id == id }
    }

    func reload() {
        items = source()
        playable = Set(items.compactMap { item in
            guard item.audioFileName != nil, let url = item.audioURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return item.id
        })
        if let playingID, !playable.contains(playingID) { stopPlayback() }
        if let detail, !items.contains(where: { $0.id == detail.id }) { self.detail = nil }
        regroup()
    }

    private func regroup() {
        let needle = searchText
        let matches = needle.isEmpty ? items : items.filter { $0.text.localizedStandardContains(needle) }
        let calendar = Calendar.current
        let now = Date()
        let days = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.createdAt) }
        sections = days.keys.sorted(by: >).map { day in
            HistorySection(
                id: day,
                title: HistoryFormat.dayTitle(for: day, now: now, calendar: calendar),
                items: (days[day] ?? []).sorted { $0.createdAt > $1.createdAt }
            )
        }
        visible = sections.flatMap(\.items)
        if selection != nil, selectedItem == nil { selection = nil }
        if hoveredID != nil, item(hoveredID) == nil { hoveredID = nil }
        if let replacement, item(replacement.itemID) == nil { self.replacement = nil }
    }

    func hover(_ id: UUID, _ inside: Bool) {
        if inside {
            if hoveredID != id { hoveredID = id }
        } else if hoveredID == id {
            hoveredID = nil
        }
    }

    func copy(_ item: HistoryItem) {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(item.text, forType: .string) else {
            issue = HistoryIssue(title: "Couldn’t Copy Text", message: "The clipboard is unavailable. Try again.")
            return
        }
        flashCopied(item.id)
    }

    func flashCopied(_ id: UUID) {
        copiedID = id
        copyReset?.cancel()
        copyReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.copiedID = nil
        }
    }

    func paste(_ item: HistoryItem) {
        guard !busy else { return }
        onPaste?(item)
    }

    func openDetail(_ id: UUID?) {
        guard let item = item(id) else { return }
        selection = item.id
        detail = item
    }

    func delete(_ item: HistoryItem) {
        let store = HistoryStore.shared
        guard store.delete(id: item.id) else {
            issue = HistoryIssue(title: "Couldn’t Delete Dictation",
                                 message: store.lastError ?? "Please try again.")
            return
        }
        if let error = store.lastError {
            issue = HistoryIssue(title: "Couldn’t Delete Recording", message: error)
        }
        // Keep keyboard deletion flowing by selecting the neighbor, as Mail does.
        if selection == item.id, let index = visible.firstIndex(where: { $0.id == item.id }) {
            let next = index + 1 < visible.count ? visible[index + 1] : (index > 0 ? visible[index - 1] : nil)
            selection = next?.id
        }
        if playingID == item.id { stopPlayback() }
        items.removeAll { $0.id == item.id }
        regroup()
    }

    func togglePlayback(_ item: HistoryItem) {
        if playingID == item.id {
            stopPlayback()
            return
        }
        stopPlayback()
        guard playable.contains(item.id), let url = item.audioURL else { return }
        do {
            let next = try AVAudioPlayer(contentsOf: url)
            next.delegate = self
            guard next.play() else {
                playbackFailed()
                return
            }
            player = next
            playingID = item.id
        } catch {
            playbackFailed(error.localizedDescription)
        }
    }

    private func playbackFailed(_ message: String? = nil) {
        issue = HistoryIssue(title: "Couldn’t Play Recording",
                             message: message ?? "Check your audio output and try again.")
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finished(ObjectIdentifier(player), successfully: flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finished(ObjectIdentifier(player), successfully: false, message: error?.localizedDescription)
    }

    private nonisolated func finished(_ id: ObjectIdentifier, successfully: Bool, message: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == id else { return }
            self.player = nil
            self.playingID = nil
            if !successfully { self.playbackFailed(message) }
        }
    }

    func beginReplacement(for item: HistoryItem, heard: String, inDetail: Bool) {
        replacement = ReplacementRequest(itemID: item.id, heard: heard, inDetail: inDetail)
    }

    func addReplacement(heard: String, writeAs: String) {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let writeAs = writeAs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return }
        VocabularyStore.shared.add(heard: heard, writeAs: writeAs)
        replacement = nil
    }

    func focusList(selectingFirst: Bool) {
        if selectingFirst, selection == nil { selection = visible.first?.id }
        focusRequest += 1
    }

    func windowClosed() {
        stopPlayback()
        hoveredID = nil
        detail = nil
        replacement = nil
    }

    #if DEBUG
    func stageDemo(_ demo: String) {
        let first = visible.first
        switch demo {
        case "select":
            selection = first?.id
            hoveredID = visible.dropFirst().first?.id
            playingID = visible.dropFirst(2).first?.id
        case "detail", "replace":
            detail = first
        case "replace-row":
            selection = first?.id
            if let first { beginReplacement(for: first, heard: "", inDetail: false) }
        default:
            break
        }
    }
    #endif
}

struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    @FocusState private var listFocused: Bool

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.sections) { section in
                Section {
                    ForEach(section.items) { item in
                        HistoryRow(
                            item: item,
                            model: model,
                            isSelected: model.selection == item.id,
                            isHovered: model.hoveredID == item.id,
                            isPlaying: model.playingID == item.id,
                            isCopied: model.copiedID == item.id,
                            canPlay: model.playable.contains(item.id),
                            isReplacing: model.replacement.map { $0.itemID == item.id && !$0.inDetail } ?? false
                        )
                    }
                } header: {
                    Text(section.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                }
            }
        }
        .listStyle(.inset)
        .focused($listFocused)
        .contextMenu(forSelectionType: UUID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            model.openDetail(ids.first)
        }
        .onCopyCommand {
            guard let item = model.selectedItem else { return [] }
            model.flashCopied(item.id)
            return [NSItemProvider(object: item.text as NSString)]
        }
        .onDeleteCommand {
            if let item = model.selectedItem { model.delete(item) }
        }
        .onKeyPress(.space) {
            guard let item = model.selectedItem else { return .ignored }
            model.togglePlayback(item)
            return .handled
        }
        .onKeyPress(.return) {
            guard let id = model.selection else { return .ignored }
            model.openDetail(id)
            return .handled
        }
        .overlay { emptyState }
        .onAppear { listFocused = true }
        .onChange(of: model.focusRequest) { listFocused = true }
        .sheet(item: $model.detail) { item in
            HistoryDetail(item: item, model: model)
        }
        .historyAlert(model, inDetail: false)
    }

    @ViewBuilder private var emptyState: some View {
        if model.items.isEmpty {
            VStack(spacing: 0) {
                WelcomeWaveform()
                Text("Your dictations will appear here")
                    .font(.title2.weight(.semibold))
                    .padding(.top, 20)
                Text("Hold **\(model.hotkeyTitle)** to speak, or double-tap for hands-free dictation.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 7)
                Button { model.onImport?() } label: {
                    Label("Import Audio…", systemImage: "square.and.arrow.down")
                }
                .disabled(model.busy)
                .controlSize(.large)
                .padding(.top, 20)
            }
            .padding(24)
        } else if model.sections.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        }
    }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        if ids.count == 1, let item = model.item(ids.first) {
            Button("Show Transcript") { model.openDetail(item.id) }
            Divider()
            Button("Copy") { model.copy(item) }
            Button(model.pasteTitle) { model.paste(item) }
                .disabled(model.busy)
            Button(model.playingID == item.id ? "Stop" : "Play") { model.togglePlayback(item) }
                .disabled(!model.playable.contains(item.id))
            Divider()
            Button("Add Replacement…") { model.beginReplacement(for: item, heard: "", inDetail: false) }
            Divider()
            Button("Delete", role: .destructive) { model.delete(item) }
        }
    }
}

private extension View {
    // Show playback and clipboard errors on the currently active sheet.
    @MainActor
    func historyAlert(_ model: HistoryModel, inDetail: Bool) -> some View {
        let presented = Binding(
            get: { model.issue != nil && (model.detail != nil) == inDetail },
            set: { if !$0 { model.issue = nil } }
        )
        return alert(model.issue?.title ?? "", isPresented: presented, presenting: model.issue) { _ in
            Button("OK") {}
        } message: { issue in
            Text(issue.message)
        }
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    let model: HistoryModel
    let isSelected: Bool
    let isHovered: Bool
    let isPlaying: Bool
    let isCopied: Bool
    let canPlay: Bool
    let isReplacing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            PlaybackButton(model: model, item: item, canPlay: canPlay, isPlaying: isPlaying, isSelected: isSelected)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.text)
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .lineLimit(3)
                    .truncationMode(.tail)
                Text(HistoryFormat.caption(for: item))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityActions {
                Button("Show Transcript") { model.openDetail(item.id) }
                Button("Copy") { model.copy(item) }
                if canPlay { Button(isPlaying ? "Stop" : "Play") { model.togglePlayback(item) } }
                Button("Delete") { model.delete(item) }
            }

            // Reserve the width so a pointer entering a row never rewraps text.
            let visible = isHovered || isSelected || isCopied
            Button { model.copy(item) } label: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(isCopied ? Color.primary : Color.secondary)
            .help("Copy")
            .accessibilityLabel(isCopied ? "Copied" : "Copy")
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { model.hover(item.id, $0) }
        .popover(isPresented: replacing, arrowEdge: .bottom) {
            ReplacementForm(heard: "") { model.addReplacement(heard: $0, writeAs: $1) }
        }
    }

    private var replacing: Binding<Bool> {
        Binding(get: { isReplacing }, set: { if !$0, isReplacing { model.replacement = nil } })
    }
}

private struct PlaybackButton: View {
    let model: HistoryModel
    let item: HistoryItem
    let canPlay: Bool
    let isPlaying: Bool
    var isSelected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String { canPlay ? (isPlaying ? "Stop" : "Play") : "No recording" }

    var body: some View {
        Button { model.togglePlayback(item) } label: {
            ZStack {
                Circle().fill(.foreground.opacity(0.12))
                if isPlaying && !reduceMotion {
                    // Only the active control redraws. Playback position stays
                    // tied to the audio even when the window is obscured.
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Circle()
                            .trim(from: 0, to: model.playbackFraction)
                            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                Image(systemName: canPlay ? (isPlaying ? "stop.fill" : "play.fill") : "text.alignleft")
                    .font(.system(size: 12, weight: .semibold))
                    .offset(x: canPlay && !isPlaying ? 1 : 0)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .frame(width: 32, height: 32)
            .foregroundStyle(canPlay ? (isSelected ? Color.primary : Color.accentColor) : Color.secondary)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canPlay)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct HistoryDetail: View {
    let item: HistoryItem
    @ObservedObject var model: HistoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var transcript = TranscriptHandle()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                PlaybackButton(model: model, item: item, canPlay: model.playable.contains(item.id),
                               isPlaying: model.playingID == item.id)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Transcript")
                        .font(.title3.weight(.semibold))
                    Text(HistoryFormat.caption(for: item, includingDate: true))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            TranscriptView(text: item.text, handle: transcript) { dismiss() }
                .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            HStack {
                Button("Add Replacement…") {
                    model.beginReplacement(for: item, heard: transcript.selectedText, inDetail: true)
                }
                .popover(isPresented: replacing, arrowEdge: .bottom) {
                    ReplacementForm(heard: model.replacement?.heard ?? "") {
                        model.addReplacement(heard: $0, writeAs: $1)
                    }
                }
                Spacer()
                Button { model.copy(item) } label: {
                    Text(model.copiedID == item.id ? "Copied" : "Copy")
                        .frame(minWidth: 48)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .onExitCommand { dismiss() }
        .historyAlert(model, inDetail: true)
    }

    private var replacing: Binding<Bool> {
        Binding(get: { model.replacement?.inDetail == true },
                set: { if !$0, model.replacement?.inDetail == true { model.replacement = nil } })
    }
}

private struct ReplacementForm: View {
    @State private var heard: String
    @State private var writeAs = ""
    @FocusState private var focus: Field?
    let onAdd: (String, String) -> Void

    private enum Field { case heard, writeAs }

    init(heard: String, onAdd: @escaping (String, String) -> Void) {
        _heard = State(initialValue: heard)
        self.onAdd = onAdd
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 14) {
            Form {
                TextField("Heard", text: $heard)
                    .focused($focus, equals: .heard)
                TextField("Write as", text: $writeAs)
                    .focused($focus, equals: .writeAs)
            }
            Button("Add") { onAdd(heard, writeAs) }
                .keyboardShortcut(.defaultAction)
                .disabled(heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { focus = heard.isEmpty ? .heard : .writeAs }
    }
}

// Lets the detail sheet read the transcript's current text selection on demand.
private final class TranscriptHandle {
    weak var textView: NSTextView?

    var selectedText: String {
        guard let textView else { return "" }
        let range = textView.selectedRange()
        guard range.location != NSNotFound, range.length > 0 else { return "" }
        return (textView.string as NSString).substring(with: range)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct TranscriptView: NSViewRepresentable {
    let text: String
    let handle: TranscriptHandle
    let onCancel: () -> Void

    // Keep short phrases compact while letting longer takes scroll.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? NSTextView, let font = view.font else { return nil }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 540
        let inset = view.textContainerInset
        let gutter = inset.width + (view.textContainer?.lineFragmentPadding ?? 0)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: max(1, width - 2 * gutter), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        )
        return CGSize(width: width, height: min(300, max(96, ceil(measured.height) + 2 * inset.height)))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let size = scroll.contentSize
        let textView = CancelableTextView(frame: NSRect(origin: .zero, size: size))
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: size.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 10, height: 14)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.string = text
        textView.font = .systemFont(ofSize: 15)
        textView.textColor = .labelColor
        textView.onCancel = onCancel
        scroll.documentView = textView
        handle.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? CancelableTextView else { return }
        textView.onCancel = onCancel
        handle.textView = textView
        if textView.string != text { textView.string = text }
    }
}

// Read-only text views swallow Escape; the sheet should close instead.
private final class CancelableTextView: NSTextView {
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }
}
