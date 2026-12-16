import AppKit
import MiniAmpKit
import SwiftUI

private enum DuplicateMatchMode: String {
    case tags, sound
}

/// Likely duplicates for review, found one of two ways: by tags (same title and artist, about
/// the same length) or by sound (matching Chromaprint fingerprints, whatever the tags say).
/// Each group's best copy (see `Duplicates.isBetter`) is marked Keep.
struct DuplicatesView<SearchField: View>: View {
    let app: AppState
    let library: Library
    @Binding var showsSidebar: Bool
    @ViewBuilder let searchField: () -> SearchField
    @Environment(\.pageSearch) private var search

    @AppStorage("duplicatesMode") private var mode = DuplicateMatchMode.tags
    @State private var groups: [DuplicateGroup]?
    /// Local tracks with no current fingerprint (sound mode).
    @State private var unfingerprinted = 0
    @State private var trashing: Trashing?
    @State private var keepers: [String: Int64] = [:]
    @State private var dismissed: [DuplicateGroup] = []

    private func keeper(_ group: DuplicateGroup) -> Int64? {
        if let chosen = keepers[group.id],
           group.entries.contains(where: { $0.id == chosen && !$0.info.track.isEvicted }) { return chosen }
        return group.entries.first { !$0.info.track.isEvicted }?.id
    }

    private var shownGroups: [DuplicateGroup]? {
        guard search.isActive else { return groups }
        return groups?.filter { group in group.entries.contains { search.matches($0.info) } }
    }

    private struct LoadKey: Equatable {
        var revision: Int
        var mode: DuplicateMatchMode
        var fingerprinting: Bool
    }

    /// Files waiting on the Move to Trash confirmation.
    struct Trashing: Identifiable {
        let id = UUID()
        var tracks: [Track]
        var description: String
    }

    var body: some View {
        let count = shownGroups?.count
        VStack(spacing: 0) {
            if let last = dismissed.last {
                HStack {
                    Text("Dismissed “\(last.title)”").lineLimit(1)
                    Spacer()
                    Button("Undo") {
                        app.perform {
                            try await library.database.writer.write { try Duplicates.restore(last, $0) }
                            dismissed.removeAll { $0.id == last.id }
                            await reload()
                        }
                    }
                }
                .padding(Theme.Spacing.m)
            }
            if mode == .sound { fingerprintBar }
            content
        }
        .navigationTitle("Duplicates")
        .toolbar {
            if app.libraryPath.isEmpty {
                ToolbarItem(placement: .navigation) {
                    LibraryToolbarNavigation(title: "Duplicates", count: count.map { $0 == 1 ? "1 group" : "\($0.formatted()) groups" },
                                             showsSidebar: $showsSidebar)
                }
                .withoutSharedBackground()
                TrailingToolbarItem {
                    HStack(spacing: Theme.Spacing.m) {
                        Picker("Find", selection: $mode) {
                            Text("By Tags").tag(DuplicateMatchMode.tags)
                            Text("By Sound").tag(DuplicateMatchMode.sound)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .help("By tags: same title, artist, and length. By sound: the same audio, whatever the tags say.")
                        searchField()
                    }
                }
            }
        }
        .task(id: LoadKey(revision: library.revision, mode: mode, fingerprinting: library.fingerprintProgress != nil)) {
            await reload()
        }
        .confirmationDialog("Move \(trashing?.description ?? "") to the Trash?", isPresented: Binding(
            get: { trashing != nil }, set: { if !$0 { trashing = nil } }), presenting: trashing
        ) { target in
            Button("Move to Trash", role: .destructive) {
                app.perform { try await library.moveToTrash(target.tracks) }
            }
        } message: { target in
            Text(target.tracks.map(\.path).joined(separator: "\n") + "\n\nUse Put Back in the Trash to restore these files.")
        }
    }

    /// Fingerprinting: how many songs still need it, and the progress while it runs.
    @ViewBuilder
    private var fingerprintBar: some View {
        HStack(spacing: Theme.Spacing.m) {
            if let progress = library.fingerprintProgress {
                ProgressView(value: Double(progress.tracksDone), total: Double(max(progress.tracksTotal, 1)))
                    .frame(maxWidth: 200)
                Text("Listening to \(progress.tracksDone.formatted()) of \(progress.tracksTotal.formatted()) songs…")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Stop") { library.cancelFingerprinting() }
            } else if unfingerprinted > 0 {
                Image(systemName: "waveform").foregroundStyle(.secondary)
                Text("\(unfingerprinted.formatted()) song\(unfingerprinted == 1 ? " hasn't" : "s haven't") been fingerprinted yet. It reads the first two minutes of each, on this Mac.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Fingerprint \(unfingerprinted == 1 ? "It" : "Them")") { library.fingerprintTracks() }
            } else {
                Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                Text("Every song is fingerprinted.").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.callout)
        .padding(.horizontal, Theme.Spacing.inset).padding(.vertical, Theme.Spacing.s)
        .background(Theme.Palette.window)
        Divider()
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if let groups = shownGroups, !groups.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(Theme.Spacing.page)
                }
            } else if groups != nil && search.isActive {
                ContentUnavailableView.search(text: search.query)
            } else if groups != nil {
                ContentUnavailableView("No Duplicates", systemImage: "checkmark.circle",
                                       description: Text(mode == .tags
                                                         ? "No two songs share a title, an artist, and a length."
                                                         : "No two fingerprinted songs sound the same."))
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header(group)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: Theme.Spacing.s)],
                      spacing: Theme.Spacing.s) {
                ForEach(group.entries) { entry in
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        copyCard(entry, in: group, isKeeper: entry.id == keeper(group))
                        if !entry.info.track.isEvicted && entry.id != keeper(group) {
                            Button("Keep This Copy") { keepers[group.id] = entry.id }
                                .buttonStyle(.link)
                                .accessibilityLabel("Keep \(entry.info.track.path)")
                        }
                    }
                }
            }
        }
        .padding(Theme.Spacing.m)
        .panelSurface()
    }

    private func copyCard(_ entry: DuplicateGroup.Entry, in group: DuplicateGroup, isKeeper: Bool) -> some View {
        DuplicateRow(entry: entry, artwork: library.artwork, isKeeper: isKeeper)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { app.play(group.entries.map(\.info), from: entry.info.id) }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Play") { app.play(group.entries.map(\.info), from: entry.info.id) }
            .contextMenu { menu(for: entry, in: group) }
    }

    private func header(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(group.artist).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Text("Recommendation favors local files, then lossless audio, sample rate, bit depth, bitrate, plays and earliest addition.")
                .font(.caption).foregroundStyle(.secondary)
            if group.entries.contains(where: { $0.info.track.isEvicted }) {
                Text("Cloud-only copies stay in the library.").font(.callout)
            }
            groupActions(group)
        }
    }

    private func groupActions(_ group: DuplicateGroup) -> some View {
        let others = keeper(group).map { group.localCopiesToTrash(keeping: $0) } ?? []
        let bytes = others.reduce(Int64.zero) { $0 + $1.fileSize }
        return HStack(spacing: Theme.Spacing.m) {
            Button("Not Duplicates") {
                app.perform {
                    try await library.database.writer.write { try Duplicates.dismiss(group, $0) }
                    dismissed.append(group)
                    await reload()
                }
            }
            .help("Stop showing these together (until another copy turns up)")
            Button(keeper(group) == group.entries.first?.id ? "Keep Best…" : "Keep Selected…") {
                trashing = Trashing(tracks: others, description: others.count == 1 ? "the other copy" : "the other \(others.count) copies")
            }
            .disabled(others.isEmpty)
            .help("Keep the marked copy and move other local copies to the Trash")
            Text(others.isEmpty ? "No other local copies" : "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) reclaimable")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.link)
        .font(.callout)
    }

    @ViewBuilder
    private func menu(for entry: DuplicateGroup.Entry, in group: DuplicateGroup) -> some View {
        Button("Play") { app.play(group.entries.map(\.info), from: entry.info.id) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.info.track.url]) }
        Divider()
        Button("Move to Trash…", role: .destructive) {
            trashing = Trashing(tracks: [entry.info.track], description: "“\(entry.info.track.url.lastPathComponent)”")
        }
        .disabled(entry.info.track.isEvicted)
    }

    private func reload() async {
        let mode = mode
        do {
            let (found, missing) = try await library.database.writer.read { db -> ([DuplicateGroup], Int) in
                switch mode {
                case .tags: (try Duplicates.find(db), 0)
                case .sound: (try Duplicates.findBySound(db), try Fingerprints.unfingerprinted(db).count)
                }
            }
            guard !Task.isCancelled else { return }
            groups = found
            unfingerprinted = missing
        } catch {
            app.error = "\(error)"
        }
    }
}

private struct DuplicateRow: View {
    let entry: DuplicateGroup.Entry
    let artwork: ArtworkCache?
    let isKeeper: Bool

    var body: some View {
        let track = entry.info.track
        HStack(spacing: Theme.Spacing.s) {
            ArtworkView(key: track.artworkKey, artwork: artwork, size: .small)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(TrackFormat.short(track)).font(.callout.weight(.semibold).monospacedDigit())
                    if isKeeper {
                        Text("Keep")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, Theme.Spacing.xs).padding(.vertical, Theme.Spacing.xxs)
                            .background(Theme.Palette.successFill, in: Capsule())
                            .foregroundStyle(Theme.Palette.success)
                    }
                    if track.isEvicted {
                        Image(systemName: "icloud").foregroundStyle(.secondary)
                            .accessibilityLabel("Only in iCloud").help("Only in iCloud")
                    }
                }
                Text(ByteCountFormatter.string(fromByteCount: track.fileSize, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
                Text(track.path)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(track.path)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: Theme.Spacing.xxs) {
                Text(TimeFormat.minutes(track.durationMs / 1000)).monospacedDigit()
                Text("\(entry.plays) play\(entry.plays == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Spacing.s)
        .panelSurface()
    }
}
