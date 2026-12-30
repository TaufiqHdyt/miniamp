import MiniAmpKit
import SwiftUI

/// An artist: a mosaic of their covers, their most played songs, their albums, and the albums
/// they appear on.
struct ArtistPageView: View {
    let app: AppState
    let library: Library
    let artistID: Int64
    let initialName: String
    @Environment(\.pageSearch) private var search
    @State private var page: ArtistPage?
    @State private var loaded = false
    @State private var failure: String?
    @State private var retry = 0
    @State private var searchFailure: (query: String, message: String)?
    @State private var songMatches: (query: String, tracks: [TrackInfo])?

    var body: some View {
        ScrollView {
            if let page {
                let albums = search.isActive ? page.albums.filter(search.matches) : page.albums
                let appearances = search.isActive ? page.appearsOn.filter(search.matches) : page.appearsOn
                let songs = search.isActive ? (songMatches?.query == search.query ? songMatches?.tracks ?? [] : []) : page.topSongs
                VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    header(page, songs: songs)
                    if !songs.isEmpty { topSongs(page, showing: songs) }
                    if !albums.isEmpty {
                        Shelf(title: "Albums") {
                            ForEach(albums) { AlbumLink(app: app, library: library, album: $0, subtitle: .year) }
                        }
                    }
                    if !appearances.isEmpty {
                        Shelf(title: "Appears On") {
                            ForEach(appearances) { AlbumLink(app: app, library: library, album: $0) }
                        }
                    }
                    if search.isActive, let searchFailure, searchFailure.query == search.query {
                        LibraryLoadError(message: searchFailure.message) { retry += 1 }
                    } else if search.isActive && songs.isEmpty && albums.isEmpty && appearances.isEmpty {
                        if songMatches?.query == search.query {
                            ContentUnavailableView.search(text: search.query)
                        } else {
                            ProgressView().controlSize(.small)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
        .overlay {
            if let failure, !loaded {
                LibraryLoadError(message: failure) { retry += 1 }
            } else if !loaded { ProgressView() }
            else if page == nil { ContentUnavailableView("This artist is no longer in the library", systemImage: "music.microphone") }
        }
        .navigationTitle(page?.artist.name ?? initialName)
        .task(id: SearchKey(query: search.query, revision: library.revision, retry: retry)) {
            searchFailure = nil
            let query = search.query
            guard !query.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let tracks = try await library.tracks(in: .artist(artistID), matching: query)
                if !Task.isCancelled { songMatches = (query, tracks) }
            } catch {
                guard !Task.isCancelled else { return }
                searchFailure = (query, error.localizedDescription)
            }
        }
        .task(id: [library.revision, retry]) {
            failure = nil
            do {
                let found = try await library.artistPage(artistID)
                guard !Task.isCancelled else { return }
                page = found
                loaded = true
            } catch {
                guard !Task.isCancelled else { return }
                if loaded { app.error = error.localizedDescription }
                else { failure = error.localizedDescription }
            }
        }
    }

    private func header(_ page: ArtistPage, songs: [TrackInfo]) -> some View {
        let covers = (page.albums + page.appearsOn).compactMap(\.artworkKey)
        let keys = Array(NSOrderedSet(array: covers).array.compactMap { $0 as? String }.prefix(4))
        return HeroHeader(kind: "Artist", title: page.artist.name, details: details(page.artist)) {
            CoverMosaic(keys: keys.isEmpty ? page.artist.artworkKey.map { [$0] } ?? [] : keys, artwork: library.artwork)
        } actions: {
            if search.isActive {
                PlayShuffleButtons(filtered: true, play: { app.play(songs, from: nil) },
                                   shuffle: { app.play(songs, from: nil, shuffled: true) })
                    .disabled(songs.isEmpty)
            } else {
                PlayShuffleButtons(play: { playAll(shuffled: false) }, shuffle: { playAll(shuffled: true) })
            }
        }
    }

    private struct SearchKey: Equatable {
        let query: String
        let revision: Int
        let retry: Int
    }

    private func topSongs(_ page: ArtistPage, showing songs: [TrackInfo]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(search.isActive || page.plays.isEmpty ? "Songs" : "Top Songs").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !search.isActive {
                    NavigationLink(value: LibraryDestination.artistSongs(artistID, page.artist.name)) { Text("See All") }
                        .buttonStyle(.link)
                }
            }
            .padding(.horizontal, Theme.Spacing.page)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: Theme.Spacing.l)], spacing: 0) {
                ForEach(songs) { info in
                    SongRow(app: app, info: info, leading: .cover, showsAlbum: true, plays: page.plays[info.track.id ?? 0],
                            offersArtist: false) { app.play(songs, from: info.id) }
                }
            }
            .padding(.horizontal, Theme.Spacing.inset)
        }
    }

    private func details(_ artist: ArtistSummary) -> String {
        let songs = CountFormat.songs(artist.trackCount)
        switch artist.albumCount {
        case 0: return songs
        case 1: return "1 album · \(songs)"
        default: return "\(artist.albumCount.formatted()) albums · \(songs)"
        }
    }

    private func playAll(shuffled: Bool) {
        app.perform {
            let tracks = try await library.tracks(in: .artist(artistID))
            app.play(tracks, from: nil, shuffled: shuffled)
        }
    }
}
