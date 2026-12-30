import AppKit
import MiniAmpKit
import SwiftUI

struct CommandPalette: View {
    let app: AppState
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let actions = AppAction.allCases.filter {
            $0 != .commands && $0.isEnabled(in: app) && (filter.isEmpty || $0.title.localizedStandardContains(filter))
        }
        KeyboardPicker(prompt: "Search commands", query: $query, rows: actions) { action in
            app.commandAfterSheet = action
            dismiss()
        } header: {
            Text("Find a Command").font(.headline)
        } label: { action in
            LabeledContent(action.title, value: action.keys(in: app))
        }
    }
}

struct JumpView: View {
    let app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var scope: Scope
    @State private var libraryMatches: (query: String, tracks: [TrackInfo])?
    private struct CatalogKey: Equatable {
        let scope: Scope
        let revision: Int
    }
    @State private var loadedCatalog: CatalogKey?
    @State private var albums: [AlbumSummary] = []
    @State private var artists: [ArtistSummary] = []
    @State private var queueMetadata: [URL: QueueEntry] = [:]

    private enum Scope: String, CaseIterable {
        case queue = "Queue"
        case library = "Songs"
        case albums = "Albums"
        case artists = "Artists"
    }

    init(app: AppState, startsInLibrary: Bool) {
        self.app = app
        _scope = State(initialValue: app.library != nil && (startsInLibrary || app.player.queue.isEmpty) ? .library : .queue)
    }

    private struct Result: Identifiable {
        enum ID: Hashable {
            case queue(Int)
            case library(TrackInfo.ID)
            case destination(LibraryDestination)
        }

        let id: ID
        var entry: QueueEntry?
        var artwork: String?
        var track: TrackInfo? = nil
    }

    var body: some View {
        let queue = app.player.queue
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let libraryQuery = scope == .library ? needle : ""
        let libraryResults = libraryMatches?.query == libraryQuery ? libraryMatches?.tracks ?? [] : []
        let catalogKey = CatalogKey(scope: scope, revision: app.library?.revision ?? 0)
        let isSearching = (!libraryQuery.isEmpty && libraryMatches?.query != libraryQuery)
            || ((scope == .albums || scope == .artists) && loadedCatalog != catalogKey)
        let results: [Result]
        switch scope {
        case .queue: results = queueResults(queue, matching: needle)
        case .library:
            results = libraryResults.map {
                Result(id: .library($0.id), entry: QueueEntry($0, url: $0.track.url), track: $0)
            }
        case .albums:
            let search = PageSearch(needle)
            results = albums.lazy.filter(search.matches).prefix(1000).map {
                Result(id: .destination(.album($0.id, title: $0.title)), artwork: $0.artworkKey)
            }
        case .artists:
            let search = PageSearch(needle)
            results = artists.lazy.filter { search.matches($0.name) }.prefix(1000).map {
                Result(id: .destination(.artist($0.id, name: $0.name)), artwork: $0.artworkKey)
            }
        }
        let switchScope: (() -> Void)? = app.library == nil ? nil : {
            let all = Scope.allCases
            scope = all[((all.firstIndex(of: scope) ?? 0) + 1) % all.count]
        }
        return KeyboardPicker(prompt: "Search by title, artist, or album", query: $query, rows: results,
                              actionTitle: scope == .albums || scope == .artists ? "Open" : "Play", emptyMessage: emptyMessage(queueIsEmpty: queue.isEmpty, needle: needle),
                              isSearching: isSearching, switchScope: switchScope) { result in
            switch result.id {
            case .destination(let page): app.show(page)
            case .queue(let item):
                let player = app.player
                guard player.queue.order.contains(item), player.queue.items[item] == result.entry?.url else { return }
                app.perform { try await player.jump(toItem: item) }
            case .library(let id):
                guard let track = result.track else { return }
                app.play([track], from: id)
            }
            dismiss()
        } header: {
            HStack(spacing: Theme.Spacing.m) {
                Text(scope == .queue ? "Jump to Song" : "Jump to Library").font(.headline)
                Spacer()
                if app.library != nil {
                    Picker("Search in", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 310)
                }
            }
        } label: { result in
            resultRow(result, current: queue.currentIndex)
        }
        .id(scope)
        .task(id: libraryQuery) {
            guard !libraryQuery.isEmpty, let library = app.library else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let matches = try await library.search(libraryQuery, limit: 1000)
                if !Task.isCancelled { libraryMatches = (libraryQuery, matches) }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                libraryMatches = (libraryQuery, [])
                app.error = error.localizedDescription
            }
        }
        .task(id: catalogKey) {
            guard let library = app.library, loadedCatalog != catalogKey else { return }
            do {
                switch scope {
                case .albums:
                    let found = try await library.albums()
                    guard !Task.isCancelled else { return }
                    albums = found
                case .artists:
                    let found = try await library.artists()
                    guard !Task.isCancelled else { return }
                    artists = found
                default: return
                }
                loadedCatalog = catalogKey
            } catch {
                if !Task.isCancelled {
                    loadedCatalog = catalogKey
                    app.error = error.localizedDescription
                }
            }
        }
        .task(id: scope == .queue ? queue.items : []) {
            guard scope == .queue else { return }
            let urls = Array(Set(queue.items))
            if let library = app.library, let found = try? await library.tracks(at: urls), !Task.isCancelled {
                queueMetadata = Dictionary(uniqueKeysWithValues: found.map { ($0.key, QueueEntry($0.value, url: $0.key)) })
            }
            let external = urls.filter { queueMetadata[$0] == nil && app.upNextEntries[$0] == nil }
            for start in stride(from: 0, to: external.count, by: 64) {
                guard !Task.isCancelled else { break }
                let batch = Array(external[start..<min(start + 64, external.count)])
                let entries = await QueueEntry.load(batch, from: nil)
                if !Task.isCancelled { queueMetadata.merge(entries, uniquingKeysWith: { _, new in new }) }
            }
        }
    }

    private func emptyMessage(queueIsEmpty: Bool, needle: String) -> String {
        if scope == .queue && queueIsEmpty { return "The queue is empty." }
        if scope == .library && needle.isEmpty { return "Type to search your library." }
        return scope == .queue ? "No matching songs." : "No matching " + scope.rawValue.lowercased() + "."
    }

    @ViewBuilder
    private func resultRow(_ result: Result, current: Int?) -> some View {
        if case .destination(let page) = result.id {
            HStack {
                ArtworkView(key: result.artwork, artwork: app.library?.artwork, size: .small)
                    .frame(width: Theme.Control.compact, height: Theme.Control.compact)
                Text(page.navigationTitle).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
        } else if let entry = result.entry {
            songRow(entry, isCurrent: current.map { result.id == .queue($0) } ?? false)
        }
    }

    private func songRow(_ entry: QueueEntry, isCurrent: Bool) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            ArtworkView(key: entry.artworkKey, artwork: app.library?.artwork, size: .small)
                .frame(width: Theme.Control.compact, height: Theme.Control.compact)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(entry.title).font(Theme.Typography.itemTitle).lineLimit(1)
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: "speaker.wave.2.fill")
                    .accessibilityLabel("Current song")
                    .help("Current song")
            }
            if let ms = entry.durationMs, ms > 0 {
                Text(TimeFormat.minutes(ms / 1000))
                    .font(Theme.Typography.timecode)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.vertical, Theme.Spacing.xxs)
    }

    private func queueResults(_ queue: PlayQueue<URL>, matching needle: String) -> [Result] {
        var results: [Result] = []
        for item in queue.order {
            let url = queue.items[item]
            let entry = queueMetadata[url] ?? app.upNextEntries[url] ?? QueueEntry(fileName: url)
            if needle.isEmpty || [entry.title, entry.subtitle ?? "", url.lastPathComponent]
                .contains(where: { $0.localizedStandardContains(needle) }) {
                results.append(Result(id: .queue(item), entry: entry))
                if results.count == 300 { break }
            }
        }
        return results
    }
}

private struct KeyboardPicker<Row: Identifiable, Header: View, RowLabel: View>: View {
    let prompt: String
    @Binding var query: String
    let rows: [Row]
    var actionTitle = "Choose"
    var emptyMessage = "No results"
    var isSearching = false
    var switchScope: (() -> Void)? = nil
    let choose: (Row) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let label: (Row) -> RowLabel
    @State private var selection: Row.ID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header()
            PickerSearchField(prompt: prompt, query: $query, move: move, submit: commit,
                              cancel: { dismiss() }, switchScope: switchScope)
                .frame(height: 24)
            ScrollViewReader { proxy in
                List(rows, selection: $selection) { row in
                    label(row)
                        .tag(row.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { choose(row) }
                        .accessibilityAction(named: Text(actionTitle)) { choose(row) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onKeyPress(.return) {
                    commit()
                    return .handled
                }
                .onKeyPress(keys: [.tab], phases: .down) { press in
                    guard press.modifiers.subtracting(.shift).isEmpty, let switchScope else { return .ignored }
                    switchScope()
                    return .handled
                }
                .onChange(of: selection) {
                    if let selection { proxy.scrollTo(selection) }
                }
                .overlay {
                    if rows.isEmpty {
                        if isSearching {
                            ProgressView("Searching library…").controlSize(.small)
                        } else {
                            Text(emptyMessage).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
            .fieldSurface(Theme.Palette.editor)
            HStack(spacing: Theme.Spacing.s) {
                if switchScope != nil {
                    Text("Tab switches scope")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !rows.isEmpty {
                    Text("↑↓ Move")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(actionTitle, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(rows.isEmpty)
            }
        }
        .padding(Theme.Spacing.inset)
        .frame(width: 560, height: 440)
        .onChange(of: rows.map(\.id), initial: true) {
            if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
        }
    }

    private func move(by step: Int) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? -1
        selection = rows[min(max(index + step, 0), rows.count - 1)].id
    }

    private func commit() {
        if let row = rows.first(where: { $0.id == selection }) ?? rows.first { choose(row) }
    }
}

/// The search field's text editor owns text entry and hands list navigation to the picker.
private struct PickerSearchField: NSViewRepresentable {
    let prompt: String
    @Binding var query: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    let switchScope: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSearchField {
        let field = SearchField()
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != query { field.stringValue = query }
        context.coordinator.field = self
    }

    private final class SearchField: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.initialFirstResponder = self
            window.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var field: PickerSearchField?

        func controlTextDidChange(_ notification: Notification) {
            if let search = notification.object as? NSSearchField { field?.query = search.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): field?.move(1)
            case #selector(NSResponder.moveUp(_:)): field?.move(-1)
            case #selector(NSResponder.insertNewline(_:)): field?.submit()
            case #selector(NSResponder.cancelOperation(_:)): field?.cancel()
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                guard let switchScope = field?.switchScope else { return false }
                switchScope()
            default: return false
            }
            return true
        }
    }
}

struct JumpTimeView: View {
    let app: AppState
    @State private var time = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Jump to Time").font(.headline)
            TextField("Seconds or minutes:seconds", text: $time)
                .focused($focused)
                .onSubmit(jump)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Jump", action: jump).keyboardShortcut(.defaultAction).disabled(seconds == nil)
            }
        }
        .padding()
        .frame(width: 320)
        .onAppear { focused = true }
    }

    private var seconds: Double? {
        let parts = time.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count, (1...3).contains(values.count),
              values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              values.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let total = values.reduce(0) { $0 * 60 + $1 }
        return total <= app.player.duration.seconds ? total : nil
    }

    private func jump() {
        guard let seconds else { return }
        app.player.seek(to: .seconds(seconds))
        dismiss()
    }
}

enum ShortcutGroup: String, CaseIterable {
    case playback = "Playback"
    case volume = "Volume and Audio"
    case library = "Library"
    case views = "Views and Commands"
}

extension AppAction {
    var shortcutGroup: ShortcutGroup {
        switch self {
        case .previous, .play, .pause, .playPause, .stop, .next, .shuffle, .repeatMode,
             .stopAfterTrack, .seekBack, .seekForward, .seekBackOneSecond, .seekForwardOneSecond, .jumpTime:
            .playback
        case .volumeUp, .volumeDown, .mute, .output, .equalizer:
            .volume
        case .jump, .find, .open, .openFolder, .addFolder, .songs, .home, .albums, .newPlaylist, .stats, .duplicates:
            .library
        case .queue, .toggleQueue, .backToLibrary, .fullScreen, .settings, .nowPlaying, .lyrics, .visualizer, .commands, .shortcuts:
            .views
        }
    }
}

struct ShortcutHelp: View {
    let app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Text("Keyboard Shortcuts").font(Theme.Typography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(app.shortcutPreset.label).foregroundStyle(.secondary)
            }
            .padding(Theme.Spacing.l)
            Divider()
            List {
                ForEach(ShortcutGroup.allCases, id: \.self) { group in
                    let shortcuts = AppAction.allCases.filter { $0.shortcutGroup == group }
                        .map { (action: $0, keys: $0.keys(in: app)) }
                        .filter { !$0.keys.isEmpty }
                    if !shortcuts.isEmpty {
                        Section(group.rawValue) {
                            ForEach(shortcuts, id: \.action) { item in
                                shortcutRow(item.action.title, item.keys)
                            }
                        }
                    }
                }
                if app.shortcutPreset == .winamp {
                    Section("Numeric Keypad") {
                        shortcutRow("Previous / Play / Next", "4 / 5 / 6")
                        shortcutRow("Seek back / forward", "7 / 9")
                        shortcutRow("Volume up / down", "8 / 2")
                        shortcutRow("Open files / Jump to song", "0 / Decimal")
                    }
                }
                Section("Search and Song Lists") {
                    shortcutRow("Move from search to results", "Return")
                    shortcutRow("Close search", "Esc")
                    shortcutRow("Play selection · list", "Return")
                    shortcutRow("Play Next / Play Last · songs", "⌥Return / ⇧⌥Return")
                    shortcutRow("Get Info · songs", "⌘I")
                    shortcutRow("Remove selection · queue or playlist", "Delete")
                    shortcutRow("Move selection · queue or playlist order", "⌥↑ / ↓")
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
        }
        .frame(width: 540, height: 520)
        .background(Theme.Palette.window)
    }

    private func shortcutRow(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.xs) {
                    ForEach(Array(keys.components(separatedBy: " / ").enumerated()), id: \.offset) { _, key in
                        Text(key)
                            .font(.caption.monospaced())
                            .padding(.horizontal, Theme.Spacing.xs)
                            .padding(.vertical, Theme.Spacing.xxs)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                    }
                }
                Text(keys)
                    .font(.caption.monospaced())
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(keys)
        }
    }
}
