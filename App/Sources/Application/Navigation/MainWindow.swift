import AppKit
import MiniAmpKit
import os
import SwiftUI
import UniformTypeIdentifiers

struct MainWindow: View {
    @Bindable var app: AppState
    @AppStorage("showsLibrarySidebar") private var showsSidebar = true
    @AppStorage("lastLibraryPage") private var selection: SidebarItem = .songs
    @State private var searches: [SearchPage: String] = [:]
    @State private var searchFocusRequest: Int?
    @AppStorage("autoHideListeningControls") private var autoHide = false
    @State private var revealPlayer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var hidesControls: Bool {
        autoHide && !voiceOver && (app.showsFullLyrics || app.showsVisualizer)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if app.fullView == nil && showsSidebar {
                    Sidebar(app: app, selection: Binding(get: { selection }, set: {
                        if let item = $0 { selectLibraryPage(item) }
                    }))
                    .frame(width: 210)
                    Divider()
                }
                windowContent.frame(minWidth: 550, maxWidth: .infinity, maxHeight: .infinity)
            }
            if !hidesControls { Divider() }
            ZStack(alignment: .bottom) {
                PlayerBar(app: app)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(hidesControls && !revealPlayer ? 0 : 1)
                    .allowsHitTesting(!hidesControls || revealPlayer)
                    .accessibilityHidden(hidesControls && !revealPlayer)
                if hidesControls && !revealPlayer {
                    Button("Show Player", systemImage: "chevron.up") { revealPlayer = true }
                        .buttonStyle(.plain).font(.caption)
                }
            }
            .frame(height: hidesControls && !revealPlayer ? 20 : nil, alignment: .bottom)
            .contentShape(Rectangle())
            .onHover { inside in revealPlayer = hidesControls && inside }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: revealPlayer)
        }
        .transaction(value: app.fullView) {
            $0.animation = nil
            $0.disablesAnimations = true
        }
        .toolbar(removing: .title)
        .background(Theme.Palette.window)
        .toolbarBackground(Theme.Palette.window, for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .frame(minWidth: 860, minHeight: 520)
        .background(WindowKeyboard(app: app).allowsHitTesting(false))
        .onChange(of: app.equalizerRequests) { app.showEqualizer(openWindow) }
        .onChange(of: app.settingsRequests) { openSettings() }
        .onChange(of: searchPage) {
            searchFocusRequest = nil
        }
        .onChange(of: app.pageSearchRequests) { _, request in
            if searchPage != nil { searchFocusRequest = request }
            else if app.library != nil { app.keyboardSheet = .jumpLibrary }
        }
        .sheet(item: $app.keyboardSheet, onDismiss: {
            guard let action = app.commandAfterSheet else { return }
            app.commandAfterSheet = nil
            app.run(action)
        }) { sheet in
            switch sheet {
            case .jump, .jumpLibrary: JumpView(app: app, startsInLibrary: sheet == .jumpLibrary)
            case .time: JumpTimeView(app: app)
            case .commands: CommandPalette(app: app)
            case .shortcuts: ShortcutHelp(app: app)
            case .output: OutputPanel(player: app.player)
            }
        }
        .fileImporter(isPresented: $app.importingFiles, allowedContentTypes: AppState.playableTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.perform { try await app.player.setQueue(urls) }
            case .failure(let e): app.error = e.localizedDescription
            }
        }
        .fileImporter(isPresented: $app.addingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): app.perform { try await app.library?.addFolder(url) }
            case .failure(let e): app.error = e.localizedDescription
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
            Button("OK") { app.error = nil }
        } message: {
            Text(app.error ?? "")
        }
        .onChange(of: app.library?.revision) { app.libraryChanged() }
        .task(id: app.library?.revision) {
            guard await app.reloadPlaylists() else { return }
            if case .playlist(let id) = selection, !app.playlists.contains(where: { $0.id == id }) {
                selectLibraryPage(.songs)
            }
        }
        .onChange(of: app.player.queue.current == nil) { if app.player.queue.current == nil, app.fullView != .upNext { app.fullView = nil } }
        .onChange(of: app.sidebarRequest) {
            guard let item = app.sidebarRequest else { return }
            selectLibraryPage(item)
            app.contentFocusRequests += 1
            app.sidebarRequest = nil
        }
        .sheet(item: $app.editingTags) { target in
            TagEditor(app: app, tracks: target.tracks)
        }
        .sheet(item: $app.editingLyrics) { target in
            LyricsEditor(app: app, target: target)
        }
        // Nobody sees the position while the window is hidden or covered; stop redrawing it.
        .onWindowVisibilityChange { app.mainWindowVisible = $0 }
        .task { await start() }
    }

    @ViewBuilder
    private var windowContent: some View {
        if app.fullView == .upNext {
            NowPlayingView(app: app)
                .environment(\.pageSearch, search)
                .navigationTitle("Queue")
                .fullViewToolbar(app: app) { pageSearchField }
        } else if let mode = app.fullView, let url = app.currentURL {
            FullPlayingView(app: app, url: url, mode: mode)
        } else {
            detail.toolbar { libraryToolbar }
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        let isLibraryRoot = app.library != nil && app.libraryPath.isEmpty
        let pagesWithCounts: Set<SidebarItem> = [.albums, .artists, .duplicates]
        let pagesWithFilters: Set<SidebarItem> = [.albums, .stats, .duplicates]
        if !isLibraryRoot || !pagesWithCounts.contains(selection) {
            ToolbarItem(placement: .navigation) { libraryNavigation }
                .withoutSharedBackground()
        }
        if !isLibraryRoot || !pagesWithFilters.contains(selection) {
            if searchPage != nil {
                TrailingToolbarItem { pageSearchField }
            }
        }
    }

    private var libraryNavigation: LibraryToolbarNavigation {
        let back: (() -> Void)? = app.libraryPath.isEmpty ? nil : { goBack() }
        return LibraryToolbarNavigation(title: app.libraryPath.last?.navigationTitle ?? libraryPageTitle,
                                        showsSidebar: $showsSidebar, goBack: back)
    }

    private func goBack() {
        if !app.libraryPath.isEmpty { app.libraryPath.removeLast() }
    }

    private var libraryPageTitle: String {
        if case .playlist(let id) = selection {
            return app.playlists.first { $0.id == id }?.name ?? selection.title
        }
        if case .smart(let id) = selection {
            return app.smartLists.first { $0.id == id }?.name ?? selection.title
        }
        return selection.title
    }

    private enum SearchPage: Hashable {
        case sidebar(SidebarItem), destination(LibraryDestination), queue
    }

    private var searchPage: SearchPage? {
        if app.fullView == .upNext { return .queue }
        guard app.fullView == nil, app.library != nil else { return nil }
        if let destination = app.libraryPath.last { return .destination(destination) }
        return .sidebar(selection)
    }

    private var searchText: String { searchPage.flatMap { searches[$0] } ?? "" }
    private var search: PageSearch { PageSearch(searchText) }

    @ViewBuilder
    private var pageSearchField: some View {
        if let searchPage {
            let title = switch searchPage {
            case .sidebar: libraryPageTitle
            case .destination(let destination): destination.navigationTitle
            case .queue: "Queue"
            }
            PageSearchField(text: Binding(get: { searchText }, set: { searches[searchPage] = $0.isEmpty ? nil : $0 }),
                            prompt: "Search \(title)", focusRequest: searchFocusRequest) {
                searchFocusRequest = nil
                app.contentFocusRequests += 1
            }
            .frame(width: 220, height: 24)
            .help("Search \(title) (\(AppAction.find.keys(in: app)))")
        }
    }

    private func selectLibraryPage(_ item: SidebarItem) {
        app.libraryPath = []
        app.fullView = nil
        selection = item
    }

    @ViewBuilder
    private var detail: some View {
        if let library = app.library {
            // Album and artist pages open over the page showing, with Back to return.
            NavigationStack(path: $app.libraryPath) {
                page(library)
                    .environment(\.pageSearch, PageSearch(searches[.sidebar(selection)] ?? ""))
                    .navigationDestination(for: LibraryDestination.self) { destination in
                        LibraryDestinationView(app: app, library: library, destination: destination)
                            .environment(\.pageSearch, PageSearch(searches[.destination(destination)] ?? ""))
                            .navigationBarBackButtonHidden()
                    }
            }
            .transaction(value: selection) {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            .transaction(value: app.libraryPath) {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        } else {
            ContentUnavailableView("The library couldn't be opened", systemImage: "externaldrive.badge.exclamationmark",
                                   description: Text("Open files with File › Open… to play them."))
        }
    }

    @ViewBuilder
    private func page(_ library: Library) -> some View {
        switch selection {
        case .favorites:
            TrackListView(app: app, library: library, scope: .favorites, title: "Favorites")
        case .added, .played:
            AlbumsView(app: app, library: library, showsSidebar: $showsSidebar,
                       recentlyAdded: selection == .added, recentlyPlayed: selection == .played) { EmptyView() }
                .id(selection)
        case .smart(let id):
            if let list = app.smartLists.first(where: { $0.id == id }) {
                TrackListView(app: app, library: library, scope: .smart(list.rules), title: list.name).id(id)
            } else {
                ContentUnavailableView("Smart Playlist Unavailable", systemImage: "gearshape")
            }
        case .home:
            HomeView(app: app, library: library)
        case .songs:
            TrackListView(app: app, library: library, scope: .all, title: "Songs")
        case .artists:
            ArtistsView(app: app, library: library, showsSidebar: $showsSidebar)
        case .albums:
            AlbumsView(app: app, library: library, showsSidebar: $showsSidebar) { pageSearchField }
        case .stats:
            StatsView(app: app, library: library) { pageSearchField }
        case .duplicates:
            DuplicatesView(app: app, library: library, showsSidebar: $showsSidebar) { pageSearchField }
        case .playlist(let id):
            TrackListView(app: app, library: library, scope: .playlist(id),
                          title: app.playlists.first { $0.id == id }?.name ?? selection.title)
                .id(id)
        }
    }

    private func start() async {
        Logger(subsystem: "dev.miniamp", category: "app").debug("window opened")
        let defaults = UserDefaults.standard
        // Hooks for automated checks: in Debug builds, or in any build when a test database
        // is in use (-libraryDatabase), so a Release check never touches the real library.
        //   miniamp -sidebar albums            (home, songs, artists, albums, stats, duplicates, or playlist:<id>)
        //   miniamp -libraryFolder /path/in/container
        var addsFolders = defaults.string(forKey: "libraryDatabase") != nil
        #if DEBUG
        addsFolders = true
        #endif
        if addsFolders, let item = defaults.string(forKey: "sidebar").flatMap(SidebarItem.init(rawValue:)) {
            selection = item
        }
        if addsFolders, defaults.bool(forKey: "showQueue") {
            app.showFullView(.upNext)
        } else {
            app.contentFocusRequests += 1
        }
        await app.library?.open()
        if addsFolders, let path = defaults.string(forKey: "libraryFolder") {
            app.perform { try await app.library?.addFolder(URL(fileURLWithPath: path, isDirectory: true)) }
        }
        //   miniamp -autoplay /path/in/container/file.flac [-hog YES]
        //   miniamp -autoplay '(/path/a.flac, /path/b.flac)' [-sleepAtEndOfTrack YES]
        if addsFolders, let paths = defaults.stringArray(forKey: "autoplay") ?? defaults.string(forKey: "autoplay").map({ [$0] }) {
            if defaults.object(forKey: "hog") != nil { app.player.hogMode = defaults.bool(forKey: "hog") }
            app.perform {
                try await app.player.setQueue(paths.map { URL(fileURLWithPath: $0) })
                //   ... -fullView visualizer   (or lyrics / upNext)
                switch defaults.string(forKey: "fullView") {
                case "visualizer": app.fullView = .visualizer
                case "lyrics": app.fullView = .lyrics
                case "upNext": app.fullView = .upNext
                default: break
                }
                if defaults.bool(forKey: "sleepAtEndOfTrack") { app.sleepTimer.stopAtEndOfTrack() }
            }
        } else {
            await app.openPlaybackSession()
        }
    }
}
