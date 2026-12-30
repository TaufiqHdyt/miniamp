import MiniAmpKit
import SwiftUI

/// The upcoming queue, with a separate section for songs picked by Autoplay.
struct NowPlayingView: View {
    let app: AppState
    @Environment(\.pageSearch) private var search
    @State private var showsHistory = false
    @State private var selection: Int?
    @FocusState private var listFocused: Bool
    @State private var results: (key: SearchKey, rows: [Row], entries: [URL: QueueEntry])?
    @State private var resultLimit = upcomingLimit
    private var entries: [URL: QueueEntry] { app.upNextEntries }

    /// Rows shown in Up Next. A whole-library queue is thousands long; nobody scrolls that far.
    static let upcomingLimit = 200

    var body: some View {
        let player = app.player
        let upcoming = player.queue.upcomingRows(limit: search.isActive ? nil : Self.upcomingLimit)
        let key = SearchKey(query: search.query, rows: search.isActive ? upcoming : [], revision: app.library?.revision ?? 0)
        Group {
            if player.queue.current != nil {
                upNext(upcoming: upcoming, key: key)
            } else {
                ContentUnavailableView {
                    Label("Queue Is Empty", systemImage: "list.bullet")
                } actions: {
                    Button("Open Files…") { app.run(.open) }
                        .buttonStyle(.borderedProminent)
                        .focusable(false)
                    Button("Find a Song…") { app.run(.jump) }
                        .focusable(false)
                        .disabled(!AppAction.jump.isEnabled(in: app))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: key) {
            resultLimit = Self.upcomingLimit
            guard search.isActive else { results = nil; return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            // Keep full-queue metadata local to search. Positions and item IDs distinguish
            // repeated occurrences of the same URL, including shuffled queues.
            var known = results?.key.revision == key.revision ? results?.entries ?? [:] : [:]
            if app.upNextEntriesRevision == key.revision { known.merge(entries) { _, new in new } }
            let missing = Array(Set(upcoming.map(\.url)).subtracting(known.keys))
            for start in stride(from: 0, to: missing.count, by: 200) {
                let batch = Array(missing[start..<min(start + 200, missing.count)])
                let loaded = await QueueEntry.load(batch, from: app.library)
                guard !Task.isCancelled else { return }
                known.merge(loaded) { _, new in new }
            }
            let matches = await Task.detached(priority: .userInitiated) { [known, search] in
                upcoming.filter { row in
                    let entry = known[row.url] ?? QueueEntry(fileName: row.url)
                    return search.matches(entry.title, entry.artist, entry.album, row.url.lastPathComponent)
                }
            }.value
            guard !Task.isCancelled else { return }
            results = (key, matches, known)
        }
        // Read the tags of what's shown when the queue moves, or when the library changes (a retag).
        .task(id: Shown(urls: search.isActive ? [] : upcoming.map(\.url), revision: app.library?.revision ?? 0)) {
            guard !search.isActive else { return }
            let urls = upcoming.map(\.url)
            let revision = app.library?.revision ?? 0
            // After a library change, read everything again so retagged files show their new tags.
            let stale = revision != app.upNextEntriesRevision
            let wanted = stale ? urls : urls.filter { entries[$0] == nil }
            guard !wanted.isEmpty else { return }
            let loaded = await QueueEntry.load(wanted, from: app.library)
            guard !Task.isCancelled else { return }
            // Only ever over what's there: a read that comes back short (the library busy
            // recording a play) leaves the rows as they were, not as file names.
            var merged = entries
            if stale {
                let shown = Set(urls)
                merged = merged.filter { shown.contains($0.key) }
                app.upNextEntriesRevision = revision
            }
            merged.merge(loaded.filter { $0.value.inLibrary || merged[$0.key] == nil }) { _, new in new }
            if merged != entries { app.upNextEntries = merged }
        }
    }

    private struct SearchKey: Equatable {
        let query: String
        let rows: [Row]
        let revision: Int
    }

    private func upNext(upcoming: [Row], key: SearchKey) -> some View {
        let player = app.player
        let pending = search.isActive && results?.key != key
        let matches = pending ? [] : results?.rows ?? []
        let shown = search.isActive ? Array(matches.prefix(resultLimit)) : upcoming
        let chosen = shown.filter { !player.autoplayItems.contains($0.item) }
        let autoplayed = shown.filter { player.autoplayItems.contains($0.item) }
        let remaining = search.isActive ? 0 : remainingCount(player.queue, shown: upcoming.count)
        let count = search.isActive ? matches.count : shown.count + remaining
        return VStack(spacing: 0) {
            CollectionHeader(title: "Up Next", count: CountFormat.songs(count)) {
                controls(canClear: !search.isActive && !chosen.isEmpty)
            }
            List(selection: $selection) {
                rows(chosen)
                if remaining > 0, autoplayed.isEmpty { note("\(CountFormat.songs(remaining)) more in the queue") }
                if chosen.isEmpty && !search.isActive {
                    if !autoplayed.isEmpty {
                        note("Use Play Next or Play Last to add your own songs.")
                    } else {
                        switch player.repeatMode {
                        case .off: note("This is the last song.")
                        case .one: note("The current song repeats.")
                        case .all: note("The queue starts over.")
                        }
                    }
                }
                if !autoplayed.isEmpty || !search.isActive {
                    autoplayHeader(canClear: !search.isActive && !autoplayed.isEmpty)
                    rows(autoplayed)
                }
                if remaining > 0, !autoplayed.isEmpty { note("\(CountFormat.songs(remaining)) more in the queue") }
                if search.isActive && matches.count > shown.count {
                    Button("Show More Results") { resultLimit += Self.upcomingLimit }
                }
                if autoplayed.isEmpty && !search.isActive {
                    note(app.autoplays ? "MiniAmp will pick similar songs when Up Next runs out."
                         : "Turn on Autoplay to keep playing similar songs after the queue ends.")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if pending { ProgressView("Searching Queue…") }
                else if search.isActive && shown.isEmpty { ContentUnavailableView.search(text: search.query) }
            }
            .focused($listFocused)
            .onKeyPress(keys: [.return, .delete, .deleteForward, .upArrow, .downArrow], phases: .down) { press in
                guard let row = shown.first(where: { $0.item == selection }) else { return .ignored }
                switch (press.key, press.modifiers) {
                case (.return, []): play(row)
                case (.delete, []), (.deleteForward, []): remove(row)
                case (.upArrow, .option) where !search.isActive: move(row, by: -1, in: chosen.contains(row) ? chosen : autoplayed)
                case (.downArrow, .option) where !search.isActive: move(row, by: 1, in: chosen.contains(row) ? chosen : autoplayed)
                default: return .ignored
                }
                return .handled
            }
        }
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: app.contentFocusRequests, initial: true) {
            guard app.claimContentFocus() else { return }
            listFocused = true
            if selection == nil { selection = shown.first?.item }
        }
        .onChange(of: shown.map(\.item)) {
            if !shown.contains(where: { $0.item == selection }) { selection = shown.first?.item }
        }
    }

    private func remove(_ row: Row) {
        guard let position = stillThere(row) else { return }
        Task { await app.player.removeFromQueue(atPosition: position) }
    }

    private func move(_ row: Row, by step: Int, in rows: [Row]) {
        guard let index = rows.firstIndex(of: row), rows.indices.contains(index + step) else { return }
        move(IndexSet(integer: index), to: step < 0 ? index - 1 : index + 2, in: rows)
    }

    /// Every row's inset from the list's edges; each pads its content by `rowPadding` inside
    /// that, so a song's hover highlight has room and text lines up across rows.
    static let rowInsets = EdgeInsets(top: 1, leading: Theme.Spacing.m, bottom: 1, trailing: Theme.Spacing.m)
    static let rowPadding: CGFloat = Theme.Spacing.m

    private func controls(canClear: Bool) -> some View {
        let player = app.player
        return HStack(spacing: Theme.Spacing.m) {
            if player.queue.isShuffled {
                Image(systemName: "shuffle").accessibilityLabel("Shuffled").help("Shuffled")
            }
            if player.repeatMode != .off {
                let status = player.repeatMode == .one ? "Repeating one" : "Repeating all"
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .accessibilityLabel(status)
                    .help(status)
            }
            Button { showsHistory.toggle() } label: {
                Label("Queue History", systemImage: "clock.arrow.circlepath").labelStyle(.iconOnly)
            }
            .help("Queue history")
            .popover(isPresented: $showsHistory) { QueueHistoryView(app: app) }
            Button { Task { await player.undoQueueEdit() } } label: {
                Label("Undo Queue Edit", systemImage: "arrow.uturn.backward").labelStyle(.iconOnly)
            }
            .keyboardShortcut("z", modifiers: [.command, .option])
            .help("Undo queue edit (⌥⌘Z)")
            .disabled(!player.canUndoQueueEdit)
            if canClear {
                Button("Clear Queued Songs") { Task { await player.clearUpNext() } }
                    .help("Remove queued songs after the current track and keep Autoplay picks")
            }
            AutoplayToggle(app: app)
        }
        .foregroundStyle(.secondary)
    }

    private func autoplayHeader(canClear: Bool) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Divider()
            HStack(spacing: Theme.Spacing.m) {
                Label("Autoplay", systemImage: "infinity")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if canClear {
                    Button("Clear Picks") { Task { await app.player.clearAutoplay() } }
                        .help("Remove Autoplay picks from the queue")
                }
            }
        }
        .padding(.horizontal, Self.rowPadding)
        .padding(.top, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.xs)
        .listRowInsets(Self.rowInsets)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .font(.callout)
            .padding(.horizontal, Self.rowPadding)
            .padding(.vertical, Theme.Spacing.xs)
            .listRowInsets(Self.rowInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
    }

    /// Up Next's rows for `section`, which can be dragged to reorder what plays next.
    private func rows(_ section: [Row]) -> some View {
        let player = app.player
        let artwork = app.library?.artwork
        let currentPosition = player.queue.position ?? -1
        // Each row keeps the file it shows: SwiftUI can still be drawing a row from the
        // queue before (one just replaced by a shorter one), so never index the queue here.
        // Identified by the item, whose index lasts as long as the queue, so a dragged row
        // moves rather than being redrawn as a new one.
        return ForEach(section, id: \.item) { row in
            QueueRow(entry: (search.isActive ? results?.entries[row.url] : entries[row.url]) ?? QueueEntry(fileName: row.url), artwork: artwork,
                     order: row.position - currentPosition)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(Self.rowInsets)
                .tag(row.item)
                .moveDisabled(search.isActive)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { play(row) }
                .accessibilityAction(named: "Play Now") { play(row) }
                .contextMenu {
                    Button("Play Now") { play(row) }
                    Button("Play Next") {
                        guard let position = stillThere(row), position != (player.queue.position ?? -1) + 1 else { return }
                        Task { await player.playNext(fromPosition: position) }
                    }
                    .disabled(row.position == (player.queue.position ?? -1) + 1)
                    Divider()
                    Button("Remove from Up Next") {
                        remove(row)
                    }
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
                }
        }
        .onMove { offsets, destination in move(offsets, to: destination, in: section) }
    }

    /// Where the row's song is in the play order now, if the queue still has it there: it may
    /// have changed under the row.
    private func stillThere(_ row: Row) -> Int? {
        let queue = app.player.queue
        guard queue.order.indices.contains(row.position), queue.order[row.position] == row.item,
              queue.items[row.item] == row.url else { return nil }
        return row.position
    }

    /// Rows dragged from `offsets` to before `destination` (offsets into `upcoming`), as order
    /// positions. Nothing moves if the queue changed under the rows.
    private func move(_ offsets: IndexSet, to destination: Int, in upcoming: [Row]) {
        guard !search.isActive else { return }
        let rows = offsets.map { upcoming[$0] }
        guard rows.allSatisfy({ stillThere($0) != nil }) else { return }
        let to = destination < upcoming.count ? upcoming[destination].position
            : (upcoming.last.map { $0.position + 1 } ?? 0)
        Task { await app.player.moveInQueue(fromPositions: rows.map(\.position), toPosition: to) }
    }

    private func play(_ row: Row) {
        guard stillThere(row) != nil else { return }
        app.perform { [player = app.player] in try await player.jump(toItem: row.item) }
    }

    private typealias Row = PlayQueue<URL>.UpcomingRow

    private struct Shown: Equatable {
        var urls: [URL]
        var revision: Int
    }

    private func remainingCount(_ queue: PlayQueue<URL>, shown: Int) -> Int {
        guard let position = queue.position else { return 0 }
        return queue.order.count - position - 1 - shown
    }
}

/// A queue entry’s artwork, track details, and duration.
private struct QueueRow: View {
    let entry: QueueEntry
    let artwork: ArtworkCache?
    let order: Int
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Text(order.formatted())
                .font(Theme.Typography.timecode)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
                .accessibilityLabel("Queue position \(order)")
            ArtworkView(key: entry.artworkKey, artwork: artwork,
                        fileURL: entry.inLibrary ? nil : entry.url, size: .small, cornerRadius: Theme.Radius.small)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(entry.title).font(Theme.Typography.itemTitle).lineLimit(1)
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .help([entry.title, entry.subtitle].compactMap { $0 }.joined(separator: "\n"))
            Spacer(minLength: 4)
            if let ms = entry.durationMs, ms > 0 {
                Text(TimeFormat.minutes(ms / 1000)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, NowPlayingView.rowPadding)
        .padding(.vertical, Theme.Spacing.xxs)
        .interactiveSurface(hovered: hovering)
        .onHover { hovering = $0 }
        .hoverAnimation(hovering)
        .accessibilityElement(children: .combine)
    }
}

/// Keeps the setting within reach while the queue scrolls.
private struct AutoplayToggle: View {
    @Bindable var app: AppState

    var body: some View {
        Toggle("Autoplay", isOn: $app.autoplays)
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(app.library == nil)
            .help(app.autoplays ? "Autoplay is on: when Up Next runs out, songs like the last ones keep playing"
                                : "Turn on autoplay: when Up Next runs out, keep playing songs like the last ones")
    }
}

private struct QueueHistoryView: View {
    let app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [URL: QueueEntry] = [:]

    var body: some View {
        let player = app.player
        let queue = player.queue
        let history = player.queueHistory.dropFirst(player.queueHistory.first == queue.currentIndex ? 1 : 0)
        let urls = history.map { queue.items[$0] }
        VStack(alignment: .leading) {
            Text("Queue History").font(.headline)
            if urls.isEmpty { Text("No previous songs in this queue.").foregroundStyle(.secondary) }
            else {
                List(Array(history.enumerated()), id: \.offset) { _, item in
                    let url = queue.items[item]
                    let entry = entries[url] ?? QueueEntry(fileName: url)
                    Button {
                        dismiss()
                        app.perform {
                            if player.queue.order.contains(item), player.queue.items[item] == url {
                                try await player.jump(toItem: item)
                            } else {
                                try await player.enqueue([url], next: true)
                                try await player.next()
                            }
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(entry.title).lineLimit(1)
                            if let subtitle = entry.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding()
        .frame(width: 340, height: urls.isEmpty ? 90 : 350)
        .task(id: urls) {
            let found = await QueueEntry.load(Array(Set(urls)), from: app.library)
            if !Task.isCancelled { entries = found }
        }
    }
}
