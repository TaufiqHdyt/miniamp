import AppKit
import MiniAmpKit
import SwiftUI

/// The tracks in a scope, sorted by a column header, reloaded whenever the library changes.
struct TrackListView: View {
    let app: AppState
    let library: Library
    let scope: TrackScope
    let title: String
    @State private var rows = TrackRows()
    private var tracks: [TrackInfo] { rows.tracks }
    @State private var loaded = false
    /// What `rows` shows, and when it was read: library changes reload at most once a second.
    @State private var shown: (scope: TrackScope, sort: TrackSort)?
    @State private var lastLoad: ContinuousClock.Instant?
    /// Sort per kind of list ("songs", "artist", …), so an album keeps album order while Songs is by title.
    @SceneStorage("trackSorts") private var savedSorts = ""

    private var playlist: Int64? { if case .playlist(let id) = scope { id } else { nil } }
    private var inPlaylist: Bool { playlist != nil }

    private var sortKey: String {
        switch scope {
        case .all: "songs"
        case .artist: "artist"
        case .album: "album"
        case .playlist: "playlist"
        }
    }

    private var sort: TrackSort {
        get { SortStorage.decode(savedSorts)[sortKey] ?? (inPlaylist ? TrackSort(.playlistOrder) : .albumOrder) }
        nonmutating set {
            var all = SortStorage.decode(savedSorts)
            all[sortKey] = newValue
            savedSorts = SortStorage.encode(all)
        }
    }

    var body: some View {
        Group {
            if case .all = scope {
                table
            } else {
                table.pageSummary(loaded ? CountFormat.songs(tracks.count) : "")
            }
        }
        .navigationTitle(title)
        .task(id: TrackQuery(scope: scope, sort: sort, revision: library.revision)) {
            await load()
        }
        .task { await cycleSortsIfAsked() }
    }

    private var table: some View {
        TrackTable(app: app, rows: rows, playlist: playlist,
                   sort: Binding(get: { sort }, set: { sort = $0 }))
            .overlay {
                if loaded && tracks.isEmpty {
                    if library.folders.isEmpty {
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

    private func load() async {
        let scope = scope, sort = sort
        // A scan commits a batch every fraction of a second. Waiting for a pause would leave
        // the list empty until the scan ends, so reload at most once a second instead. A new
        // scope or sort loads at once.
        if let shown, shown.scope == scope, shown.sort == sort, let lastLoad {
            try? await Task.sleep(until: lastLoad + .seconds(1))
            guard !Task.isCancelled else { return }
        }
        lastLoad = .now
        do {
            let found = try await library.tracks(in: scope, sort: sort)
            // Keep the result even if another change came in meanwhile (it's fresh, and
            // dropping it could starve the list during a scan), unless the question changed.
            guard scope == self.scope, sort == self.sort else { return }
            let measured = MainThreadWatchdog.measure("show \(found.count) songs")
            if found != rows.tracks { rows = TrackRows(found) }
            shown = (scope, sort)
            loaded = true
            measured()
        } catch {
            app.error = "\(error)"
        }
    }
}

/// Library search results: best matches first until a header is clicked.
struct SearchResultsView: View {
    let app: AppState
    let library: Library
    let query: String
    @State private var rows = TrackRows()
    private var results: [TrackInfo] { rows.tracks }
    @State private var sort = TrackSort(.relevance)
    @State private var displayedQuery: String?
    @State private var failure: (query: String, message: String)?
    private var matchesQuery: Bool { displayedQuery == query }
    private var showsResults: Bool { matchesQuery && !results.isEmpty }

    static let limit = 1000
    @MainActor private static let emptyRows = TrackRows()

    var body: some View {
        TrackTable(app: app, rows: matchesQuery ? rows : Self.emptyRows, sort: $sort, acceptsRequestedFocus: showsResults)
            .opacity(showsResults ? 1 : 0)
            .allowsHitTesting(showsResults)
            .accessibilityHidden(!showsResults)
            .overlay {
                if let failure, failure.query == query {
                    ContentUnavailableView("Couldn't Search the Library", systemImage: "magnifyingglass",
                                           description: Text(failure.message))
                } else if !matchesQuery {
                    ProgressView("Searching library…").controlSize(.small)
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Search Results")
            .pageSummary("Results for “\(query)”") {
                if showsResults {
                    Text(resultCount)
                        .font(Theme.Typography.timecode)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .task(id: SearchQuery(text: query, sort: sort, revision: library.revision)) {
                failure = nil
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    let found = try await library.search(query, sort: sort, limit: Self.limit)
                    guard !Task.isCancelled else { return }
                    if found != rows.tracks { rows = TrackRows(found) }
                    displayedQuery = query
                } catch is CancellationError {
                } catch {
                    guard !Task.isCancelled else { return }
                    displayedQuery = nil
                    failure = (query, error.localizedDescription)
                }
            }
    }

    private var resultCount: String {
        let count = CountFormat.songs(results.count)
        return results.count == Self.limit ? "First \(count)" : count
    }

    private struct SearchQuery: Equatable {
        var text: String
        var sort: TrackSort
        var revision: Int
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
    var revision: Int
}

/// "songs=title:1;album=albumOrder:1", for SceneStorage.
private enum SortStorage {
    static func decode(_ text: String) -> [String: TrackSort] {
        var sorts: [String: TrackSort] = [:]
        for entry in text.split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].split(separator: ":")
            guard value.count == 2, let column = TrackSort.Column(rawValue: String(value[0])) else { continue }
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
