import AppKit
import MiniAmpKit
import SwiftUI

/// The tracks in a scope, sorted by a column header, reloaded whenever the library changes.
struct TrackListView: View {
    let app: AppState
    let library: Library
    let scope: TrackScope
    let title: String
    @Environment(\.pageSearch) private var search
    @State private var retry = 0
    @State private var rows = TrackRows()
    private var tracks: [TrackInfo] { rows.tracks }
    @State private var failure: (query: TrackQuery, message: String)?
    /// What `rows` shows, and when it was read: library changes reload at most once a second.
    @State private var shown: TrackQuery?
    @State private var lastLoad: ContinuousClock.Instant?
    /// Sort per kind of list ("songs", "artist", …), so an album keeps album order while Songs is by title.
    @AppStorage("songsSort") private var songsSort = ""
    @SceneStorage("trackSorts") private var savedSorts = ""

    private var playlist: Int64? { if case .playlist(let id) = scope { id } else { nil } }
    private var inPlaylist: Bool { playlist != nil }
    private var isSongsPage: Bool { if case .all = scope { true } else { false } }
    private var query: TrackQuery { TrackQuery(scope: scope, sort: sort, text: search.query) }
    private var matchesSearch: Bool { shown?.text == search.query }
    private static let emptyRows = TrackRows()

    private var sortKey: String {
        switch scope {
        case .all: "songs"
        case .artist: "artist"
        case .album: "album"
        case .playlist: "playlist"
        }
    }

    private var sort: TrackSort {
        get {
            if isSongsPage, !songsSort.isEmpty {
                return SortStorage.decode(songsSort)["songs"] ?? .albumOrder
            }
            return SortStorage.decode(savedSorts)[sortKey] ?? (inPlaylist ? TrackSort(.playlistOrder) : .albumOrder)
        }
        nonmutating set {
            if isSongsPage {
                songsSort = SortStorage.encode(["songs": newValue])
                return
            }
            var all = SortStorage.decode(savedSorts)
            all[sortKey] = newValue
            savedSorts = SortStorage.encode(all)
        }
    }

    var body: some View {
        Group {
            if isSongsPage {
                table
            } else {
                table.pageSummary(matchesSearch ? CountFormat.songs(tracks.count) : "")
            }
        }
        .navigationTitle(title)
        .task(id: LoadKey(query: query, revision: library.revision, retry: retry)) {
            await load(query)
        }
        .task { await cycleSortsIfAsked() }
    }

    private var table: some View {
        TrackTable(app: app, rows: matchesSearch ? rows : Self.emptyRows, playlist: playlist,
                   sort: Binding(get: { sort }, set: { sort = $0 }),
                   allowsReordering: matchesSearch && !search.isActive, centersNowPlaying: isSongsPage)
            .overlay {
                if let failure, failure.query == query {
                    LibraryLoadError(message: failure.message) { retry += 1 }
                } else if !matchesSearch {
                    ProgressView().controlSize(.small)
                } else if matchesSearch && tracks.isEmpty {
                    if search.isActive {
                        ContentUnavailableView.search(text: search.query)
                    } else if library.folders.isEmpty {
                        ContentUnavailableView {
                            Label("No Music Yet", systemImage: "music.note")
                        } actions: {
                            Button("Add Music Folder…") { app.run(.addFolder) }
                            Button("Open Files…") { app.run(.open) }
                        }
                    } else if inPlaylist {
                        ContentUnavailableView("Empty Playlist", systemImage: "music.note.list",
                                               description: Text("Right-click songs and choose Add to Playlist."))
                    } else {
                        ContentUnavailableView("No Songs", systemImage: "music.note")
                    }
                }
            }
    }

    /// For performance checks (`-perfCycleSort YES -logHangs YES`): re-sorts Songs a few
    /// times, so each reload of an on-screen list gets measured.
    private func cycleSortsIfAsked() async {
        guard UserDefaults.standard.bool(forKey: "perfCycleSort"), case .all = scope else { return }
        try? await Task.sleep(for: .seconds(3))
        for column in [TrackSort.Column.title, .artist, .duration, .quality, .year, .albumOrder] {
            sort = TrackSort(column, ascending: column != .duration)
            try? await Task.sleep(for: .seconds(1.5))
        }
    }

    private func load(_ query: TrackQuery) async {
        // A scan commits a batch every fraction of a second. Waiting for a pause would leave
        // the list empty until the scan ends, so reload at most once a second instead. A new
        // scope or sort loads at once.
        if shown == query, let lastLoad {
            try? await Task.sleep(until: lastLoad + .seconds(1))
        } else if !query.text.isEmpty {
            try? await Task.sleep(for: .milliseconds(120))
        }
        guard !Task.isCancelled else { return }
        failure = nil
        lastLoad = .now
        do {
            let found = try await library.tracks(in: query.scope, sort: query.sort, matching: query.text)
            guard !Task.isCancelled else { return }
            let measured = MainThreadWatchdog.measure("show \(found.count) songs")
            if found != rows.tracks { rows = TrackRows(found) }
            shown = query
            failure = nil
            measured()
        } catch {
            guard !Task.isCancelled else { return }
            if shown == query && !tracks.isEmpty { app.error = error.localizedDescription }
            else { failure = (query, error.localizedDescription) }
        }
    }
}

/// A list's rows, held by reference.
///
/// As a plain array in @State, every reload had SwiftUI compare the old and new arrays field by
/// field: about 110 ms of main thread for 10,000 tracks. A reference compares by identity.
final class TrackRows {
    let tracks: [TrackInfo]
    init(_ tracks: [TrackInfo] = []) { self.tracks = tracks }
}

private struct TrackQuery: Equatable {
    var scope: TrackScope
    var sort: TrackSort
    var text: String
}

private struct LoadKey: Equatable {
    var query: TrackQuery
    var revision: Int
    var retry: Int
}

/// "songs=title:1;album=albumOrder:1", for saved table preferences.
private enum SortStorage {
    static func decode(_ text: String) -> [String: TrackSort] {
        var sorts: [String: TrackSort] = [:]
        for entry in text.split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].split(separator: ":")
            guard value.count == 2, value[1] == "1" || value[1] == "0",
                  let column = TrackSort.Column(rawValue: String(value[0])) else { continue }
            sorts[String(parts[0])] = TrackSort(column, ascending: value[1] == "1")
        }
        return sorts
    }

    static func encode(_ sorts: [String: TrackSort]) -> String {
        sorts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.column.rawValue):\($0.value.ascending ? 1 : 0)" }
            .joined(separator: ";")
    }
}
