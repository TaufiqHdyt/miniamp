import MiniAmpKit
import SwiftUI

/// The first page: shelves of what was added and played lately, this month's most played
/// songs, and albums not heard in a while. All from the library and its play history.
struct HomeView: View {
    let app: AppState
    let library: Library
    @Environment(\.pageSearch) private var search
    @State private var shelves = HomeShelves()
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        let recentlyPlayed = matching(shelves.recentlyPlayed)
        let recentlyAdded = matching(shelves.recentlyAdded)
        let rediscover = matching(shelves.rediscover)
        let topSongs = search.isActive ? shelves.topThisMonth.filter(search.matches) : shelves.topThisMonth
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                if !recentlyPlayed.isEmpty {
                    albumShelf("Recently Played", recentlyPlayed)
                }
                if !topSongs.isEmpty { topThisMonth(topSongs) }
                if !recentlyAdded.isEmpty {
                    albumShelf("Recently Added", recentlyAdded, seeAll: search.isActive ? nil : { app.show(.recentlyAdded) })
                }
                if !rediscover.isEmpty {
                    albumShelf("Rediscover", rediscover)
                }
            }
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.xl)
        }
        .overlay {
            if let failure, !loaded {
                LibraryLoadError(message: failure) { Task { await reload() } }
            } else if !loaded { ProgressView() }
            else if loaded && search.isActive && recentlyPlayed.isEmpty && recentlyAdded.isEmpty && rediscover.isEmpty && topSongs.isEmpty {
                ContentUnavailableView.search(text: search.query)
            } else if loaded && shelves.isEmpty {
                ContentUnavailableView {
                    Label("No Music Yet", systemImage: "music.note.house")
                } actions: {
                    Button("Add Music Folder…") { app.run(.addFolder) }
                    Button("Open Files…") { app.run(.open) }
                }
            }
        }
        .navigationTitle("Home")
        .task(id: [library.revision, app.playHistoryRevision]) {
            // A scan changes the library many times a second; Home needn't keep up with each.
            if loaded { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        // Plays are history, not library changes: read again when the song changes.
        .onChange(of: app.currentURL) {
            Task { await reload() }
        }
    }

    private func reload() async {
        do {
            let found = try await library.home()
            guard !Task.isCancelled else { return }
            if found != shelves { shelves = found }
            loaded = true
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            if loaded && failure == nil { app.error = error.localizedDescription }
            failure = error.localizedDescription
        }
    }

    private func albumShelf(_ title: String, _ albums: [AlbumSummary], seeAll: (() -> Void)? = nil) -> some View {
        Shelf(title: title, seeAll: seeAll, contents: albums.map(\.id)) {
            ForEach(albums) { AlbumLink(app: app, library: library, album: $0) }
        }
    }

    private func matching(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        search.isActive ? albums.filter(search.matches) : albums
    }

    private func topThisMonth(_ songs: [TrackInfo]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Top This Month").font(Theme.Typography.sectionTitle).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Theme.Spacing.page)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Theme.Spacing.l)], spacing: 0) {
                ForEach(songs) { info in
                    SongRow(app: app, info: info, leading: .cover, showsArtist: true) {
                        app.play(songs, from: info.id)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.inset)
        }
    }
}
