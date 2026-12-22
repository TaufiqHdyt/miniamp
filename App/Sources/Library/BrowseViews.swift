import MiniAmpKit
import SwiftUI

private enum GridSize: String, CaseIterable {
    case small, medium, large

    var albumWidth: CGFloat {
        switch self {
        case .small: 118
        case .medium: 154
        case .large: 200
        }
    }
}

private struct GridSizeMenu: View {
    @Binding var size: GridSize

    var body: some View {
        Menu {
            Picker("Artwork Size", selection: $size) {
                ForEach(GridSize.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Artwork Size", systemImage: "square.grid.2x2")
                .labelStyle(.iconOnly)
        }
        .help("Artwork size")
        .accessibilityValue(size.rawValue.capitalized)
    }
}

/// Every artist, shared credits split, as a grid of round covers. Clicking one opens their page.
struct ArtistsView: View {
    let app: AppState
    let library: Library
    @Binding var showsSidebar: Bool
    @Environment(\.pageSearch) private var search
    @AppStorage("artistGridSize") private var size: GridSize = .medium
    @SceneStorage("artistGridAnchor") private var anchor: String?
    @SceneStorage("selectedArtist") private var selected: String?
    @State private var artists: [ArtistSummary] = []
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        let shown = search.isActive ? artists.filter { search.matches($0.name) } : artists
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size.albumWidth - 24, maximum: size.albumWidth + 26), spacing: Theme.Spacing.l)],
                      spacing: Theme.Spacing.page) {
                ForEach(shown) { artist in
                    Button {
                        selected = String(artist.id)
                        app.show(.artist(artist.id, name: artist.name))
                    } label: {
                        ArtistTile(artist: artist, artwork: library.artwork)
                    }
                    .gridSelection(selected == String(artist.id))
                    .id(String(artist.id))
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Play") { play(artist, shuffled: false) }
                        Button("Shuffle") { play(artist, shuffled: true) }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(Theme.Spacing.page)
        }
        .scrollPosition(id: $anchor, anchor: .top)
        .overlay {
            if let failure, !loaded {
                LibraryLoadError(message: failure) { Task { await reload() } }
            } else if !loaded { ProgressView() }
            else if loaded && shown.isEmpty {
                if search.isActive { ContentUnavailableView.search(text: search.query) }
                else { ContentUnavailableView("No Artists", systemImage: "music.microphone") }
            }
        }
        .toolbar {
            if app.libraryPath.isEmpty {
                ToolbarItem(placement: .navigation) {
                    LibraryToolbarNavigation(title: "Artists", count: loaded ? count(shown.count) : nil,
                                             showsSidebar: $showsSidebar)
                }
                .withoutSharedBackground()
                TrailingToolbarItem { GridSizeMenu(size: $size) }
            }
        }
        .navigationTitle("Artists")
        .task(id: library.revision) { await reload() }
    }

    private func reload() async {
        do {
            let found = try await library.artists()
            guard !Task.isCancelled else { return }
            if found != artists { artists = found }
            loaded = true
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            if loaded && failure == nil { app.error = error.localizedDescription }
            failure = error.localizedDescription
        }
    }

    private func count(_ total: Int) -> String { total == 1 ? "1 artist" : "\(total.formatted()) artists" }

    private func play(_ artist: ArtistSummary, shuffled: Bool) {
        app.perform {
            let tracks = try await library.tracks(in: .artist(artist.id))
            app.play(tracks, from: nil, shuffled: shuffled)
        }
    }
}

/// A round cover from the artist's songs, their name, and how much of theirs there is.
private struct ArtistTile: View {
    let artist: ArtistSummary
    let artwork: ArtworkCache?
    @State private var hovering = false

    var body: some View {
        VStack(spacing: Theme.Spacing.xs) {
            ArtworkView(key: artist.artworkKey, artwork: artwork, size: .medium, cornerRadius: 0)
                .clipShape(Circle())
                .elevation(hovering ? .lifted : .tile)
                .scaleEffect(hovering ? 1.02 : 1)
            Text(artist.name).font(Theme.Typography.itemTitle).lineLimit(1).padding(.top, Theme.Spacing.xs)
            Text(CountFormat.songs(artist.trackCount)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .hoverAnimation(hovering)
    }
}

/// A grid of album covers, sorted and filtered from the toolbar. Clicking one opens its page.
struct AlbumsView<SearchField: View>: View {
    enum Sort: String, CaseIterable, Identifiable {
        case artist, title, year, recentlyAdded
        var id: Self { self }
        var label: String {
            switch self {
            case .artist: "Artist"
            case .title: "Title"
            case .year: "Year"
            case .recentlyAdded: "Recently Added"
            }
        }
    }

    let app: AppState
    let library: Library
    @Binding var showsSidebar: Bool
    var recentlyAdded = false
    @ViewBuilder let searchField: () -> SearchField
    @Environment(\.pageSearch) private var search
    @AppStorage("albumGridSize") private var size: GridSize = .medium
    @SceneStorage("albumGridAnchor") private var albumAnchor: String?
    @SceneStorage("recentGridAnchor") private var recentAnchor: String?
    @SceneStorage("selectedAlbum") private var selected: String?
    @SceneStorage("selectedRecentAlbum") private var selectedRecent: String?
    @State private var albums: [AlbumSummary] = []
    @State private var loaded = false
    @State private var failure: String?
    @AppStorage("albumSort") private var sort: Sort = .artist
    /// A decade (1990 for the 1990s), or 0 for every album.
    @SceneStorage("albumDecade") private var decadeChoice = 0
    private var decade: Int? { recentlyAdded || decadeChoice == 0 ? nil : decadeChoice }

    private var shown: [AlbumSummary] {
        let byDecade = decade.map { d in albums.filter { $0.year.map { $0 / 10 * 10 == d } ?? false } } ?? albums
        let filtered = search.isActive ? byDecade.filter(search.matches) : byDecade
        switch recentlyAdded ? .recentlyAdded : sort {
        case .artist: return filtered
        case .title: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .year: return filtered.sorted { ($0.year ?? .min, $1.title) > ($1.year ?? .min, $0.title) }
        case .recentlyAdded: return filtered.sorted { $0.addedAt > $1.addedAt }
        }
    }

    private var decades: [Int] { Set(albums.compactMap { $0.year.map { $0 / 10 * 10 } }).sorted(by: >) }

    var body: some View {
        let shown = shown
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size.albumWidth, maximum: size.albumWidth + 66), spacing: Theme.Spacing.l)],
                      spacing: Theme.Spacing.xl) {
                ForEach(shown) { album in
                    AlbumLink(app: app, library: library, album: album, width: nil, onOpen: {
                        if recentlyAdded { selectedRecent = String(album.id) }
                        else { selected = String(album.id) }
                    })
                        .gridSelection((recentlyAdded ? selectedRecent : selected) == String(album.id))
                        .id(String(album.id))
                }
            }
            .scrollTargetLayout()
            .padding(Theme.Spacing.page)
        }
        .scrollPosition(id: recentlyAdded ? $recentAnchor : $albumAnchor, anchor: .top)
        .overlay {
            if let failure, !loaded {
                LibraryLoadError(message: failure) { Task { await reload() } }
            } else if !loaded { ProgressView() }
            else if loaded && shown.isEmpty && search.isActive {
                ContentUnavailableView.search(text: search.query)
            } else if loaded && albums.isEmpty {
                ContentUnavailableView("No Albums", systemImage: "square.stack")
            } else if loaded && shown.isEmpty, let decade {
                ContentUnavailableView("No Albums from the \(String(decade))s", systemImage: "square.stack")
            }
        }
        .toolbar {
            if app.libraryPath.isEmpty {
                ToolbarItem(placement: .navigation) {
                    LibraryToolbarNavigation(title: "Albums", count: loaded ? count(shown.count) : nil,
                                             showsSidebar: $showsSidebar)
                }
                .withoutSharedBackground()
                TrailingToolbarItem {
                    HStack(spacing: Theme.Spacing.m) {
                        GridSizeMenu(size: $size)
                        yearFilter
                        sortMenu
                        searchField()
                    }
                }
            }
        }
        .navigationTitle(recentlyAdded ? "Recently Added" : "Albums")
        .task(id: library.revision) { await reload() }
    }

    private func reload() async {
        do {
            let found = try await library.albums()
            guard !Task.isCancelled else { return }
            if found != albums { albums = found }
            loaded = true
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            if loaded && failure == nil { app.error = error.localizedDescription }
            failure = error.localizedDescription
        }
    }

    private var yearFilter: some View {
        let label = decade.map { "\(String($0))s" } ?? "All Years"
        return Menu {
            Picker("Years", selection: $decadeChoice) {
                Text("All Years").tag(0)
                Divider()
                ForEach(decades, id: \.self) { Text("\(String($0))s").tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(label, systemImage: "line.3.horizontal.decrease")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Filter by Year")
        .accessibilityValue(label)
        .help("Filter albums by decade")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(Sort.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(sort.label, systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Sort Albums")
        .accessibilityValue(sort.label)
        .help("Sort albums")
    }

    private func count(_ n: Int) -> String {
        n == 1 ? "1 album" : "\(n.formatted()) albums"
    }
}

struct LibraryLoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn’t Load Music", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again", action: retry)
        }
    }
}

private extension View {
    func gridSelection(_ selected: Bool) -> some View {
        overlay {
            if selected {
                RoundedRectangle(cornerRadius: Theme.Radius.large)
                    .inset(by: -4).stroke(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
