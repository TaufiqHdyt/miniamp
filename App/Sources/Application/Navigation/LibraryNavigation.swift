import AppKit
import MiniAmpKit
import SwiftUI

struct PageSearch: Sendable {
    let query: String
    private let terms: [Substring]

    init(_ text: String = "") {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        terms = query.split(whereSeparator: \.isWhitespace)
    }

    var isActive: Bool { !terms.isEmpty }

    func matches(_ fields: String?...) -> Bool {
        terms.allSatisfy { term in fields.contains { $0?.localizedStandardContains(term) == true } }
    }

    func matches(_ album: AlbumSummary) -> Bool { matches(album.title, album.artistName, album.year.map(String.init)) }

    func matches(_ info: TrackInfo) -> Bool {
        matches(info.track.title, info.artistName, info.albumTitle, info.albumArtistName, info.track.genre)
    }
}

extension EnvironmentValues {
    @Entry var pageSearch = PageSearch()
}

struct LibraryToolbarNavigation: View {
    let title: String
    var count: String?
    @Binding var showsSidebar: Bool
    var goBack: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { showsSidebar.toggle() } label: {
                Label(showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
            }
            .focusable(false)
            .help(showsSidebar ? "Hide Sidebar" : "Show Sidebar")
            if let goBack {
                Button(action: goBack) {
                    Label("Back", systemImage: "chevron.left")
                        .labelStyle(.iconOnly)
                }
                .keyboardShortcut("[", modifiers: .command)
                .focusable(false)
                .accessibilityLabel("Back")
                .help("Back (⌘[)")
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.headline)
                if let count {
                    Text(count)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: 240, alignment: .leading)
            .help(title)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
            .accessibilityAddTraits(.isHeader)
            .id(title)
        }
        .accessibilityElement(children: .contain)
    }
}

struct PageSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let focusRequest: Int?
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchChanged(_:))
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onEscape = onEscape
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.string = text
        }
        field.focusRequest = focusRequest
        field.focusIfRequested()
    }

    final class SearchField: NSSearchField {
        var focusRequest: Int?
        private var handledRequest: Int?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusIfRequested()
        }

        func focusIfRequested() {
            guard let request = focusRequest, handledRequest != request, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, focusRequest == request, handledRequest != request, let window,
                      window.makeFirstResponder(self) else { return }
                handledRequest = request
                selectText(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>?
        var onEscape: (() -> Void)?

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { searchChanged(field) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText(),
                  let window = control.window, window.makeFirstResponder(nil) else { return false }
            onEscape?()
            return true
        }

        @objc func searchChanged(_ field: NSSearchField) {
            if text?.wrappedValue != field.stringValue { text?.wrappedValue = field.stringValue }
        }
    }
}

/// A page opened over a sidebar item: an album or an artist, by id, or all an artist's songs.
enum LibraryDestination: Hashable {
    case album(Int64, title: String?)
    case artist(Int64, name: String)
    case artistSongs(Int64, String)
    case recentlyAdded

    var navigationTitle: String {
        switch self {
        case .album(_, let title): title ?? "Album"
        case .artist(_, let name): name
        case .artistSongs: "Songs"
        case .recentlyAdded: "Recently Added"
        }
    }
}

extension AppState {
    /// The page of the artist a song or album is credited to: the first named, in a shared credit.
    func showArtist(credit: Int64?) {
        guard let credit, let library else { return }
        Task {
            guard let artist = try? await library.leadArtistNamed(ofCredit: credit) else { return }
            show(.artist(artist.id, name: artist.name))
        }
    }

    func showAlbum(of info: TrackInfo) {
        if let id = info.track.albumId { show(.album(id, title: info.albumTitle)) }
    }
}

/// The pages a NavigationStack in the library can open.
struct LibraryDestinationView: View {
    let app: AppState
    let library: Library
    let destination: LibraryDestination

    var body: some View {
        switch destination {
        case .recentlyAdded:
            AlbumsView(app: app, library: library, showsSidebar: .constant(false), recentlyAdded: true) { EmptyView() }
        case .album(let id, let title): AlbumPageView(app: app, library: library, albumID: id, initialTitle: title)
        case .artist(let id, let name): ArtistPageView(app: app, library: library, artistID: id, initialName: name)
        case .artistSongs(let id, let name): TrackListView(app: app, library: library, scope: .artist(id), title: name)
        }
    }
}

/// What a song's context menu offers outside the songs table: queueing, Get Info, playlists,
/// its album and artist, and the Finder.
struct TrackMenuItems: View {
    let app: AppState
    let tracks: [TrackInfo]
    /// Off on the album's own page.
    var offersAlbum = true
    /// Off on the artist's own page.
    var offersArtist = true

    var body: some View {
        let local = tracks.filter { !$0.track.isEvicted }
        Button("Play Next") { app.enqueue(tracks, next: true) }.disabled(local.isEmpty)
        Button("Play Last") { app.enqueue(tracks, next: false) }.disabled(local.isEmpty)
        Divider()
        let favorite = app.favoriteAction(tracks)
        Button(favorite.title, action: favorite.run)
        Button("Get Info…") { app.editTags(of: local) }.disabled(local.isEmpty)
        Menu("Add to Playlist") {
            Button("New Playlist from Selection") { app.newPlaylist(with: tracks) }
            if !app.playlists.isEmpty { Divider() }
            ForEach(app.playlists) { playlist in
                Button(playlist.name) { app.add(tracks, toPlaylist: playlist.id) }
            }
        }
        if tracks.count == 1, let info = tracks.first {
            Divider()
            if offersAlbum, info.track.albumId != nil {
                Button("Go to Album") { app.showAlbum(of: info) }
            }
            if offersArtist, info.track.artistId != nil {
                Button("Go to Artist") { app.showArtist(credit: info.track.artistId) }
            }
        }
        Divider()
        if tracks.contains(where: \.track.isEvicted) {
            Button("Download from iCloud") { app.download(tracks.map(\.track)) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.track.url)) }
    }
}

/// A song in a short list on a page (an album's songs, an artist's top songs): its number or
/// cover, title, and length, bars while it plays. Double-click plays the list from it.
struct SongRow: View {
    enum Leading { case number, cover }

    let app: AppState
    let info: TrackInfo
    var leading: Leading = .number
    /// The artist, under the title: where it isn't the page's own.
    var showsArtist = false
    /// The album, beside the artist.
    var showsAlbum = false
    var plays: Int? = nil
    /// Whether the menu has Go to Album and Go to Artist: not on that album's or artist's page.
    var offersAlbum = true
    var offersArtist = true
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        let isCurrent = app.currentURL == info.track.url
        HStack(spacing: Theme.Spacing.m) {
            Group {
                switch leading {
                case .number:
                    ZStack {
                        if isCurrent {
                            PlayingBars(isPlaying: app.player.state == .playing)
                        } else if hovering {
                            Image(systemName: "play.fill").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(info.track.trackNumber.map(String.init) ?? "")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .frame(width: 24, alignment: .trailing)
                case .cover:
                    ArtworkView(key: info.track.artworkKey, artwork: app.library?.artwork, size: .small, cornerRadius: Theme.Radius.small)
                        .frame(width: 36, height: 36)
                        .overlay {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: Theme.Radius.small).fill(Theme.Palette.playingArtwork)
                                PlayingBars(isPlaying: app.player.state == .playing)
                            }
                        }
                }
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(info.track.title)
                    .fontWeight(isCurrent ? .semibold : .medium)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                if let line = secondLine {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: Theme.Spacing.s)
            if let plays {
                Text(plays == 1 ? "1 play" : "\(plays.formatted()) plays")
                    .font(.callout).foregroundStyle(.tertiary).monospacedDigit()
            }
            if info.track.isEvicted {
                Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary).help("In iCloud only")
            }
            Text(TimeFormat.minutes(info.track.durationMs / 1000))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, leading == .cover ? Theme.Spacing.xs : Theme.Spacing.s)
        .interactiveSurface(hovered: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: play)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Play", play)
        .contextMenu { TrackMenuItems(app: app, tracks: [info], offersAlbum: offersAlbum, offersArtist: offersArtist) }
    }

    private var secondLine: String? {
        var parts: [String] = []
        if showsArtist, let artist = info.artistName { parts.append(artist) }
        if showsAlbum, let album = info.albumTitle { parts.append(album) }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }
}
