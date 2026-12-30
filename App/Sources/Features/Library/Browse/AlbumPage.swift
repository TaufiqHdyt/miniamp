import MiniAmpKit
import SwiftUI

/// An album’s artwork, songs by disc, format, duration, and more by the same artist.
struct AlbumPageView: View {
    let app: AppState
    let library: Library
    let albumID: Int64
    let initialTitle: String?
    @Environment(\.pageSearch) private var search
    @State private var album: AlbumSummary?
    @State private var tracks: [TrackInfo] = []
    @State private var more: [AlbumSummary] = []
    /// Whose other albums `more` are: the album's lead artist.
    @State private var moreBy = ""
    @State private var loaded = false
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        let shown = search.isActive ? tracks.filter(search.matches) : tracks
        ScrollView {
            if let album {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    Group {
                        header(album, songs: shown)
                        if search.isActive && shown.isEmpty {
                            ContentUnavailableView.search(text: search.query)
                        } else {
                            songs(album, showing: shown)
                        }
                        footer(album)
                    }
                    if !search.isActive && !more.isEmpty {
                        Shelf(title: "More by \(moreBy)") {
                            ForEach(more) { AlbumLink(app: app, library: library, album: $0, subtitle: .year) }
                        }
                        .padding(.top, Theme.Spacing.s)
                    }
                }
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
        .overlay {
            if let failure, !loaded {
                LibraryLoadError(message: failure) { retry += 1 }
            } else if !loaded { ProgressView() }
            else if album == nil { ContentUnavailableView("This album is no longer in the library", systemImage: "square.stack") }
        }
        .navigationTitle(album?.title ?? initialTitle ?? "Album")
        .task(id: [library.revision, retry]) { await load() }
    }

    private func header(_ album: AlbumSummary, songs tracks: [TrackInfo]) -> some View {
        HeroHeader(kind: kind(album), title: album.title, subtitle: album.artistName ?? "Unknown Artist",
                   openSubtitle: album.artistId == nil ? nil : { app.showArtist(credit: album.artistId) },
                   details: details(album)) {
            ArtworkView(key: album.artworkKey, artwork: library.artwork, size: .medium, cornerRadius: Theme.Radius.large)
        } actions: {
            PlayShuffleButtons(filtered: search.isActive, play: { app.play(tracks, from: nil) }, shuffle: { app.play(tracks, from: nil, shuffled: true) })
                .disabled(tracks.isEmpty)
        }
    }

    @ViewBuilder
    private func songs(_ album: AlbumSummary, showing tracks: [TrackInfo]) -> some View {
        let discs = Dictionary(grouping: tracks) { $0.track.discNumber ?? 1 }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                if discs.count > 1 {
                    Text("Disc \(disc)")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.Spacing.s)
                        .padding(.top, disc == discs.keys.min() ? 0 : Theme.Spacing.m)
                        .padding(.bottom, Theme.Spacing.xs)
                }
                ForEach(discs[disc] ?? []) { info in
                    SongRow(app: app, info: info, showsArtist: info.artistName != album.artistName,
                            offersAlbum: false) { app.play(tracks, from: info.id) }
                    Divider().padding(.leading, 44).opacity(0.5)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.inset)
    }

    private func footer(_ album: AlbumSummary) -> some View {
        var parts: [String] = []
        if let year = album.year { parts.append(String(year)) }
        parts.append(CountFormat.songs(album.trackCount))
        parts.append(Duration.seconds(album.durationMs / 1000).formatted(.units(allowed: [.hours, .minutes], width: .wide)))
        let formats = Set(tracks.map { TrackFormat.short($0.track) })
        if formats.count == 1, let format = formats.first { parts.append(format) } else if formats.count > 1 { parts.append("Mixed formats") }
        return Text(parts.joined(separator: " · "))
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Spacing.page)
    }

    /// From the title, as stores name them ("Routine - Single", "Nights EP"): how many of its
    /// songs are in the library says nothing about what it is.
    private func kind(_ album: AlbumSummary) -> String {
        let title = album.title.lowercased()
        if title.hasSuffix("single") || title.hasSuffix("(single)") { return "Single" }
        if title.hasSuffix(" ep") || title.hasSuffix("(ep)") || title.hasSuffix("- ep") { return "EP" }
        return "Album"
    }

    /// "Various Artists" and the like: a label for compilations, not someone with more albums.
    static func isCompilationArtist(_ name: String?) -> Bool {
        guard let name = name?.lowercased() else { return false }
        return ["various artists", "various", "va", "v.a.", "soundtrack"].contains(name)
    }

    private func details(_ album: AlbumSummary) -> String {
        var parts: [String] = []
        if let genre = tracks.lazy.compactMap(\.track.genre).first(where: { !$0.isEmpty }) { parts.append(genre) }
        if let year = album.year { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        failure = nil
        do {
            let found = try await library.album(albumID)
            guard !Task.isCancelled else { return }
            guard let found else {
                album = nil
                loaded = true
                return
            }
            let albumTracks = try await library.tracks(in: .album(albumID))
            guard !Task.isCancelled else { return }
            tracks = albumTracks
            album = found
            loaded = true
            if let credit = found.artistId, !Self.isCompilationArtist(found.artistName),
               let lead = try await library.leadArtistNamed(ofCredit: credit) {
                let albums = try await library.albums(artistId: lead.id).filter { $0.id != albumID }
                guard !Task.isCancelled else { return }
                more = albums
                moreBy = lead.name
            } else if !Task.isCancelled {
                more = []
            }
        } catch {
            guard !Task.isCancelled else { return }
            if loaded { app.error = error.localizedDescription }
            else { failure = error.localizedDescription }
        }
    }
}

/// An album's cover and name, opening its page; Play on hover, and a menu to queue it.
struct AlbumLink: View {
    enum Subtitle { case artist, year }

    let app: AppState
    let library: Library
    let album: AlbumSummary
    var subtitle: Subtitle = .artist
    var width: CGFloat? = 160
    var selecting = false
    var onSelect: (() -> Void)?
    var onOpen: (() -> Void)?

    var body: some View {
        Button {
            if selecting { onSelect?(); return }
            onOpen?()
            app.show(.album(album.id, title: album.title))
        } label: {
            ArtworkTile(title: album.title, subtitle: subtitleText, artworkKey: album.artworkKey,
                        artwork: library.artwork, showsPlay: !selecting) { play(shuffled: false) }
                .frame(width: width)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Play") { play(shuffled: false) }
            Button("Shuffle") { play(shuffled: true) }
            Divider()
            Button("Play Next") { enqueue(next: true) }
            Button("Play Last") { enqueue(next: false) }
            if album.artistId != nil {
                Divider()
                Button("Go to Artist") { app.showArtist(credit: album.artistId) }
            }
        }
    }

    private var subtitleText: String {
        switch subtitle {
        case .artist: album.artistName ?? "Unknown Artist"
        case .year: album.year.map(String.init) ?? CountFormat.songs(album.trackCount)
        }
    }

    private func play(shuffled: Bool) {
        app.perform {
            let tracks = try await library.tracks(in: .album(album.id))
            app.play(tracks, from: nil, shuffled: shuffled)
        }
    }

    private func enqueue(next: Bool) {
        app.perform {
            let tracks = try await library.tracks(in: .album(album.id))
            app.enqueue(tracks, next: next)
        }
    }
}
