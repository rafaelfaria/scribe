import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var store: Store
    @EnvironmentObject var whisper: WhisperEngine
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue
    @AppStorage(Prefs.recordMode) private var recordMode = RecordMode.holdOrTap.rawValue
    @StateObject private var player = ClipPlayer()

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", dictations = "Dictations", files = "Files", errors = "Errors"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var dropTargeted = false
    @State private var confirmClearAll = false

    private var shortcut: Shortcut { Shortcut(rawValue: shortcutRaw) ?? .fn }

    private var items: [HistoryItem] {
        store.history.filter { item in
            switch filter {
            case .all: true
            case .dictations: item.source == .dictation && item.status == .done
            case .files: item.source == .file
            case .errors: item.status == .failed
            }
        }
        .filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)
            || ($0.app ?? "").localizedCaseInsensitiveContains(search) }
    }

    private var groups: [(day: Date, items: [HistoryItem])] {
        let grouped = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.date > $1.date }) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Color.clear.frame(height: 0).id("top")
                    PermissionBanner()
                    HeroCard()
                    bento
                    historySection
                }
                .padding(.horizontal, 32)
                .padding(.top, 40)
                .padding(.bottom, 32)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            // New dictations are inserted at the top; jump to them.
            .onChange(of: store.history.first?.id) { _, _ in
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            state.importFiles(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 22))
                    .overlay(VStack(spacing: 10) {
                        IconTile(symbol: "square.and.arrow.down", size: 52)
                        Text("Drop audio to transcribe").font(.title3.weight(.semibold))
                    })
                    .padding(16)
                    .transition(.opacity)
            }
        }
        .animation(Theme.hover, value: dropTargeted)
        .environmentObject(player)
        .confirmationDialog("Delete all \(store.history.count) items?", isPresented: $confirmClearAll) {
            Button("Delete All", role: .destructive) { store.deleteAll() }
        } message: {
            Text("Transcripts and their recordings are removed. This can't be undone.")
        }
    }

    // MARK: Stats

    private var bento: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                WeekCard().gridCellColumns(2)
                StatTile(value: store.totalWords.formatted(), label: "Words dictated", symbol: "character.cursor.ibeam")
                StatTile(value: store.averageWPM > 0 ? "\(store.averageWPM)" : "–", label: "Words per minute",
                         symbol: "speedometer", color: .blue)
            }
            .frame(maxHeight: .infinity)
            GridRow {
                StatTile(value: "\(store.dayStreak)", label: store.dayStreak == 1 ? "Day streak" : "Day streak",
                         symbol: "flame.fill", color: .orange)
                StatTile(value: "\(store.minutesSaved) min", label: "Saved vs typing", symbol: "clock.arrow.circlepath",
                         color: Theme.success)
                StatTile(value: "\(store.dictations.count)", label: "Dictations", symbol: "waveform", color: .pink)
                StatTile(value: "\(Set(store.dictations.compactMap(\.app)).count)", label: "Apps used",
                         symbol: "square.grid.2x2", color: .teal)
            }
        }
    }

    // MARK: History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                Text("Recent").font(Theme.display(24))
                Spacer()
                Button { pickFiles() } label: { Label("Import audio", systemImage: "square.and.arrow.down") }
                    .buttonStyle(SecondaryButtonStyle())
                Menu {
                    Button("Clear All History…", role: .destructive) { confirmClearAll = true }
                        .disabled(store.history.isEmpty)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                        .background(Theme.fill, in: Circle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More")
            }
            HStack(spacing: 12) {
                PillTabs(options: Filter.allCases, selection: $filter, label: \.rawValue) { option in
                    option == .errors ? store.history.filter { $0.status == .failed }.count : nil
                }
                Spacer()
                SearchField(text: $search, prompt: "Search transcripts").frame(maxWidth: 260)
            }

            if !state.importQueue.isEmpty {
                Card(padding: 14) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Transcribing \(state.importQueue.first?.lastPathComponent ?? "")").fontWeight(.medium)
                        if state.importQueue.count > 1 {
                            Text("+\(state.importQueue.count - 1) queued").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if items.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(groups, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Eyebrow(dayTitle(group.day))
                                Spacer()
                                Text("\(group.items.reduce(0) { $0 + $1.words }) words")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 4)
                            Card(padding: 6) {
                                VStack(spacing: 0) {
                                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 60) }
                                        HistoryRow(item: item)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        Card(padding: 44) {
            VStack(spacing: 12) {
                IconTile(symbol: search.isEmpty ? "waveform" : "magnifyingglass", size: 52)
                Text(search.isEmpty ? "Nothing here yet" : "No matches").font(Theme.display(22))
                Text(search.isEmpty
                     ? "Hold \(shortcut.shortName) in any app and speak. You can also drop audio files here."
                     : "Try a different search.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        panel.prompt = "Transcribe"
        if panel.runModal() == .OK { state.importFiles(panel.urls) }
    }
}

// MARK: - Hero

/// The gradient banner: greeting, how to dictate, engine status, record button.
private struct HeroCard: View {
    @EnvironmentObject var state: AppState
    @AppStorage(Prefs.shortcut) private var shortcutRaw = Shortcut.fn.rawValue
    @AppStorage(Prefs.recordMode) private var recordMode = RecordMode.holdOrTap.rawValue
    @State private var hoveringMic = false

    private var shortcut: Shortcut { Shortcut(rawValue: shortcutRaw) ?? .fn }
    private var isRecording: Bool { if case .recording = state.phase { return true } else { return false } }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text(greeting).font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 10) {
                    Text(recordMode == RecordMode.toggle.rawValue ? "Tap" : "Hold")
                    KeyCap(label: shortcut.shortName).environment(\.colorScheme, .light).scaleEffect(1.25)
                        .padding(.horizontal, 6)
                    Text("and speak")
                }
                .font(Theme.display(32))
                .foregroundStyle(.white)
                Text(recordMode == RecordMode.holdOrTap.rawValue
                     ? "Let go to insert text in any app. Tap once to keep going hands-free."
                     : "Your words land wherever your cursor is.")
                    .foregroundStyle(.white.opacity(0.75))
                EngineChip(onAccent: true).padding(.top, 4)
            }
            Spacer(minLength: 12)
            micButton
        }
        .padding(28)
        .frame(minHeight: 200)
        .background {
            ZStack {
                Theme.accentGradient
                WaveField(opacity: 0.10, bars: 60).padding(.leading, 300)
                RadialGradient(colors: [.white.opacity(0.18), .clear], center: .topLeading, startRadius: 0, endRadius: 380)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: Theme.accent.opacity(0.28), radius: 24, y: 10)
    }

    private var micButton: some View {
        Button { state.toggleRecording() } label: {
            ZStack {
                Circle().fill(.white.opacity(hoveringMic ? 0.28 : 0.18)).frame(width: 104, height: 104)
                Circle().fill(.white).frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                if isRecording {
                    LevelBars(levels: Array(state.levels.suffix(7)), color: Theme.accent, maxHeight: 30, barWidth: 4)
                } else if state.phase == .transcribing {
                    ProgressView().controlSize(.regular)
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.accent)
                }
            }
            .scaleEffect(hoveringMic ? 1.04 : 1)
            .animation(Theme.spring, value: hoveringMic)
        }
        .buttonStyle(.plain)
        .disabled(state.phase == .transcribing)
        .onHover { hoveringMic = $0 }
        .help(isRecording ? "Stop and insert" : "Start dictating")
        .accessibilityLabel(isRecording ? "Stop dictation" : "Start dictation")
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}

/// Words per day for the last seven days.
private struct WeekCard: View {
    @EnvironmentObject var store: Store

    private var days: [(date: Date, words: Int)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            let words = store.dictations
                .filter { calendar.isDate($0.date, inSameDayAs: day) }
                .reduce(0) { $0 + $1.words }
            return (day, words)
        }
    }

    var body: some View {
        let data = days
        let peak = max(data.map(\.words).max() ?? 0, 1)
        Card(padding: 16) {
            HStack(alignment: .bottom, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    IconTile(symbol: "chart.bar.fill", size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.wordsThisWeek.formatted()).font(Theme.number(30)).monospacedDigit()
                            .contentTransition(.numericText())
                        Text("Words this week").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 7) {
                    ForEach(data, id: \.date) { day in
                        let isToday = Calendar.current.isDateInToday(day.date)
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isToday ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.accent.opacity(0.28)))
                                .frame(width: 14, height: max(4, CGFloat(day.words) / CGFloat(peak) * 64))
                            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 10, weight: isToday ? .bold : .medium))
                                .foregroundStyle(isToday ? .primary : .tertiary)
                        }
                        .help("\(day.words) words")
                    }
                }
                .frame(height: 86, alignment: .bottom)
            }
        }
    }
}

// MARK: - Row

private struct HistoryRow: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: ClipPlayer
    let item: HistoryItem
    @State private var hovering = false
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 5) {
                if item.status == .failed {
                    Text(item.error ?? "Transcription failed").foregroundStyle(Theme.danger)
                } else {
                    Text(item.text)
                        .lineSpacing(2)
                        .lineLimit(expanded ? nil : 3)
                        .textSelection(.enabled)
                        .onTapGesture { expanded.toggle() }
                }
                meta
            }
            Spacer(minLength: 8)
            actions
                .padding(2)
                .background(Theme.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline))
                .opacity(hovering || player.playingID == item.id ? 1 : 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(hovering ? Theme.fill : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .animation(Theme.hover, value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
    }

    @ViewBuilder private var icon: some View {
        if item.source == .file {
            IconTile(symbol: "doc.richtext", color: .orange, size: 32)
        } else {
            AppIcon(bundleID: item.bundleID, size: 32)
        }
    }

    private var meta: some View {
        HStack(spacing: 6) {
            Text(item.date, format: .dateTime.hour().minute())
            if let name = item.source == .file ? item.fileName : item.app { dot; Text(name).lineLimit(1) }
            if item.status == .done { dot; Text("\(item.words) words") }
            if let engine = item.engine { dot; Text(engine) }
            if item.status == .failed { Badge(text: "Failed", color: Theme.danger, symbol: "exclamationmark.triangle.fill") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var dot: some View { Text("·") }

    private var actions: some View {
        HStack(spacing: 2) {
            if store.audioURL(for: item) != nil {
                HoverIconButton(symbol: player.playingID == item.id ? "stop.fill" : "play.fill", help: "Play recording") {
                    player.toggle(item, url: store.audioURL(for: item))
                }
                Menu {
                    ForEach(EngineKind.allCases) { engine in
                        Button("Transcribe again with \(engine.label)") { state.retry(item, engine: engine) }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26).help("Transcribe again")
            }
            if item.status == .done {
                HoverIconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy") {
                    copy(item.text)
                }
            }
            HoverIconButton(symbol: "trash", help: "Delete", tint: Theme.danger) {
                withAnimation { store.delete([item.id]) }
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        if item.status == .done {
            Button("Copy") { copy(item.text) }
            Button("Copy Original Transcript") { copy(item.raw) }
            Button("Paste Into Front App") { Inserter.paste(item.text) }
        }
        if store.audioURL(for: item) != nil {
            Menu("Transcribe Again With") {
                ForEach(EngineKind.allCases) { engine in
                    Button(engine.label) { state.retry(item, engine: engine) }
                }
            }
        }
        Divider()
        Button("Delete", role: .destructive) { store.delete([item.id]) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

// MARK: - Supporting views

/// Shows which engine will transcribe, and Whisper's download/load progress.
struct EngineChip: View {
    var onAccent = false
    @EnvironmentObject var whisper: WhisperEngine
    @EnvironmentObject var parakeet: ParakeetEngine
    @EnvironmentObject var senseVoice: SenseVoiceEngine
    @AppStorage(Prefs.engine) private var engine = EngineKind.whisper.rawValue
    @AppStorage(Prefs.whisperModel) private var model = WhisperModel.turbo.id

    private func tint(_ color: Color) -> Color { onAccent ? .white : color }

    @ViewBuilder private func modelBadge(_ name: String, _ status: ModelStatus) -> some View {
        switch status {
        case .ready: Badge(text: name, color: tint(Theme.success), symbol: "checkmark.circle.fill")
        case .downloading(let f): Badge(text: "Downloading \(name) \(Int(f * 100))%", color: tint(.orange), symbol: "arrow.down.circle")
        case .loading: Badge(text: "Preparing \(name)…", color: tint(.orange), symbol: "hourglass")
        case .failed: Badge(text: "\(name) unavailable · using Apple Speech", color: tint(Theme.danger), symbol: "exclamationmark.triangle")
        case .idle: Badge(text: name, color: tint(.secondary), symbol: "waveform")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            switch EngineKind(rawValue: engine) ?? .whisper {
            case .apple:
                Badge(text: "Apple Speech", color: tint(Theme.accent), symbol: "apple.logo")
            case .parakeet:
                modelBadge("Parakeet \(parakeet.selected.name)", parakeet.selected.status)
            case .senseVoice:
                modelBadge("SenseVoice", senseVoice.model.status)
            case .remote:
                Badge(text: "Remote · \(Prefs.string(Prefs.remoteModel))", color: tint(Theme.accent), symbol: "network")
            case .whisper:
                switch whisper.status {
                case .ready:
                    Badge(text: "Whisper \(WhisperModel.named(model).name)", color: tint(Theme.success), symbol: "checkmark.circle.fill")
                case .downloading(let fraction):
                    if fraction >= 1 {
                        Badge(text: "Preparing Whisper…", color: tint(.orange), symbol: "hourglass")
                    } else {
                        Badge(text: "Downloading Whisper \(Int(fraction * 100))%", color: tint(.orange), symbol: "arrow.down.circle")
                    }
                case .loading:
                    Badge(text: "Loading Whisper…", color: tint(.orange), symbol: "hourglass")
                case .failed:
                    Badge(text: "Whisper unavailable · using Apple Speech", color: tint(Theme.danger), symbol: "exclamationmark.triangle")
                case .idle:
                    Badge(text: "Whisper \(WhisperModel.named(model).name)", color: tint(.secondary), symbol: "waveform")
                }
            }
        }
        .modifier(OnAccent(active: onAccent))
    }
}

/// Re-tints badges for the gradient hero: white text on a frosted pill.
private struct OnAccent: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active {
            content.background(.white.opacity(0.10), in: Capsule())
        } else {
            content
        }
    }
}

struct PermissionBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if !state.microphoneGranted || !state.accessibilityGranted {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Scribe needs a couple of permissions", systemImage: "lock.shield")
                        .font(.headline)
                    if !state.microphoneGranted {
                        row("Microphone", "to hear you", action: "Allow") { state.requestMicrophone() }
                    }
                    if !state.accessibilityGranted {
                        row("Accessibility", "to notice the shortcut and insert text", action: "Open Settings") {
                            state.requestAccessibility()
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.orange.opacity(0.5)))
        }
    }

    private func row(_ title: String, _ detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(title).fontWeight(.medium) + Text(" — \(detail)").foregroundStyle(.secondary)
            Spacer()
            Button(action, action: perform).buttonStyle(SecondaryButtonStyle())
        }
    }
}

/// Plays one kept recording at a time.
@MainActor
final class ClipPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: UUID?
    private var player: AVAudioPlayer?

    func toggle(_ item: HistoryItem, url: URL?) {
        if playingID == item.id { stop(); return }
        stop()
        guard let url, let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.delegate = self
        player.play()
        self.player = player
        playingID = item.id
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
