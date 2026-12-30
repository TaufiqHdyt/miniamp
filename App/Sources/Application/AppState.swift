import AppKit
import MiniAmpKit
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

/// What the window, the menus, and the settings share: the player, the library, and the
/// actions that start playback from a list.
@MainActor
@Observable
final class AppState {
    /// What Open can play: audio macOS knows, plus DSD files, which it has no type for.
    static let playableTypes: [UTType] = [.audio] + DSDFile.fileExtensions.compactMap { UTType(filenameExtension: $0) }

    let player: Player
    /// Nil if the database can't be opened; the player still works without it.
    let library: Library?
    let sleepTimer: SleepTimer

    var importingFiles = false
    var addingFolder = false
    var error: String?
    var playHistoryRevision = 0
    var favorites: Set<Int64> = []
    var smartLists = SmartList.saved() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(smartLists), forKey: "smartLists") }
    }

    func favoriteAction(_ tracks: [TrackInfo]) -> (title: String, run: @MainActor @Sendable () -> Void) {
        let ids = Set(tracks.compactMap(\.track.id))
        let add = !ids.isSubset(of: favorites)
        return (add ? "Add to Favorites" : "Remove from Favorites", { [self] in
            perform { [self] in try await library?.setFavorite(ids, enabled: add) }
        })
    }

    /// Whether the main window is on screen: the position is only updated while it shows.
    var mainWindowVisible = true { didSet { player.updatesPosition = mainWindowVisible || miniWindowVisible } }
    var miniWindowVisible = false { didSet { player.updatesPosition = mainWindowVisible || miniWindowVisible } }

    var keyboardSheet: KeyboardSheet?
    var commandAfterSheet: AppAction?
    var equalizerRequests = 0
    var settingsRequests = 0
    var contentFocusRequests = 0
    var pageSearchRequests = 0
    @ObservationIgnored private var handledContentFocusRequests = 0

    func claimContentFocus() -> Bool {
        guard contentFocusRequests > handledContentFocusRequests else { return false }
        handledContentFocusRequests = contentFocusRequests
        return true
    }
    var shortcutPreset = ShortcutPreset.saved() {
        didSet { UserDefaults.standard.set(shortcutPreset.rawValue, forKey: ShortcutPreset.preferenceKey) }
    }
    var customShortcuts = CustomShortcut.saved() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(customShortcuts), forKey: CustomShortcut.preferenceKey) }
    }

    /// The selected Now Playing mode. Each launch starts in the library.
    var fullView: FullView? {
        didSet { if let fullView, fullView != .upNext { lastFullView = fullView } }
    }
    /// The full view open last, which the player bar's cover opens again.
    @ObservationIgnored private var lastFullView: FullView = .lyrics

    /// Up Next's rows' tags, by file. Kept here rather than in the panel, so the rows don't
    /// fall back to file names for a moment when the panel is rebuilt (a song change).
    var upNextEntries: [URL: QueueEntry] = [:]
    /// The library revision `upNextEntries` were last read at.
    @ObservationIgnored var upNextEntriesRevision = 0

    var showsFullLyrics: Bool { fullView == .lyrics }
    var showsVisualizer: Bool { fullView == .visualizer }

    /// No crossfade between songs from the same album, which are often meant to run together
    /// (live albums, DJ mixes). On by default.
    var keepsAlbumsGapless = UserDefaults.standard.object(forKey: "keepsAlbumsGapless") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepsAlbumsGapless, forKey: "keepsAlbumsGapless") }
    }

    /// Ask the lyrics providers that are on when a song has no lyrics of its own. Off until
    /// turned on: it sends what's playing (title, artist, album, duration) to each.
    /// When Up Next runs out (repeat off), keep playing songs like the last ones, picked from
    /// the library on this Mac. Off by default; turning it off takes out what it added.
    var autoplays = UserDefaults.standard.bool(forKey: "autoplaysWhenQueueEnds") {
        didSet {
            UserDefaults.standard.set(autoplays, forKey: "autoplaysWhenQueueEnds")
            if autoplays { extendWithAutoplay() } else { Task { await player.clearAutoplay() } }
        }
    }
    @ObservationIgnored private var autoplayTask: Task<Void, Never>?
    @ObservationIgnored private let autoplayLog = Logger(subsystem: "dev.miniamp", category: "autoplay")
    /// The queue (by its item count) autoplay found nothing more for: not asked again until it grows.
    @ObservationIgnored private var autoplayGaveUpAt: Int?

    var looksUpLyricsOnline = UserDefaults.standard.bool(forKey: "looksUpLyricsOnline") {
        didSet { UserDefaults.standard.set(looksUpLyricsOnline, forKey: "looksUpLyricsOnline") }
    }

    /// The online lyrics providers, in the order they're tried, and which are on.
    var lyricsProviders: LyricsProviderSettings = UserDefaults.standard.data(forKey: "lyricsProviders")
        .flatMap { try? JSONDecoder().decode(LyricsProviderSettings.self, from: $0) } ?? LyricsProviderSettings() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(lyricsProviders), forKey: "lyricsProviders") }
    }

    /// "LRCLIB, then NetEase Cloud Music": the providers that are on, as a phrase.
    var lyricsProviderNames: String {
        let names = lyricsProviders.enabled.map(\.name)
        return names.count <= 1 ? names.first ?? "no provider" : names.dropLast().joined(separator: ", ") + ", then " + names.last!
    }

    @ObservationIgnored let lyricsFinder: LyricsFinder

    /// Lyrics in another script also shown in Latin letters, line by line.
    var showsLyricsRomanization = UserDefaults.standard.bool(forKey: "showsLyricsRomanization") {
        didSet { UserDefaults.standard.set(showsLyricsRomanization, forKey: "showsLyricsRomanization") }
    }
    /// Lyrics in another language also shown translated into the system language, on this Mac.
    var showsLyricsTranslation = UserDefaults.standard.bool(forKey: "showsLyricsTranslation") {
        didSet { UserDefaults.standard.set(showsLyricsTranslation, forKey: "showsLyricsTranslation") }
    }

    /// Use the playing song’s artwork color in listening charts.
    var tintsWithArtwork = UserDefaults.standard.object(forKey: "tintsWithArtwork") as? Bool ?? true {
        didSet { UserDefaults.standard.set(tintsWithArtwork, forKey: "tintsWithArtwork") }
    }
    /// The playing song's cover colour (set by the player bar as the song changes).
    var artworkTint: ArtworkTint?
    /// What to tint with now, if anything.
    var tint: Color? { tintsWithArtwork ? artworkTint?.color : nil }

    /// An offloaded track that was double-clicked: it plays, with the list it was in, once it's downloaded.
    private(set) var waitingToPlay: (id: TrackInfo.ID, list: [TrackInfo])?
    /// The library's playlists, by name; kept current by the window (see `reloadPlaylists`).
    private(set) var playlists: [PlaylistSummary] = []
    /// A sidebar item to show, asked for by something outside the sidebar (a new playlist).
    var sidebarRequest: SidebarItem?
    /// The album and artist pages opened from the sidebar item showing, in order. Cleared
    /// when another sidebar item is chosen.
    var libraryPath: [LibraryDestination] = []
    /// The playlist whose name is being edited in the sidebar.
    var renamingPlaylist: Int64?
    /// The tracks in the Get Info sheet.
    var editingTags: TagEditTarget?
    /// The lyrics editor's song, while it's open.
    var editingLyrics: LyricsEditTarget?
    /// Bumped when lyrics are saved, so what shows them reads them again.
    var lyricsRevision = 0
    #if DISCORD
    let discord = DiscordPresence()
    #endif
    /// Media keys and Control Center.
    @ObservationIgnored private var systemNowPlaying: SystemNowPlaying?
    @ObservationIgnored private var playHistory: PlayHistory?
    /// The Now Playing widget's data.
    @ObservationIgnored private var widgetPublisher: WidgetPublisher?

    init(player: Player, library: Library?) {
        self.player = player
        self.library = library
        sleepTimer = SleepTimer(player: player)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        lyricsFinder = LyricsFinder(database: library?.database,
                                    providers: LyricsFinder.standardProviders(userAgent: "miniamp/\(version)"))
        systemNowPlaying = SystemNowPlaying(app: self)
        #if DISCORD
        discord.observe(self)
        #endif
        widgetPublisher = WidgetPublisher(app: self)
        if let library {
            playHistory = PlayHistory(player: player, database: library.database)
            playHistory?.onRecorded = { [weak self] in self?.playHistoryRevision += 1 }
            // A primary-key read, on the main actor as each track starts (gapless needs it
            // before the boundary, with no time to wait).
            let database = library.database
            player.replayGainLookup = { url in
                try? database.writer.read { try ReplayGains.lookup(path: LibraryPaths.normalized(url.path), $0) }
            }
            player.shouldCrossfade = { [weak self] a, b in
                guard self?.keepsAlbumsGapless ?? false else { return true }
                let same = try? database.writer.read {
                    try LibraryQueries.sameAlbum(LibraryPaths.normalized(a.path), LibraryPaths.normalized(b.path), $0)
                }
                return same != true
            }
            library.onLoudnessMeasured = { [weak player] paths in
                guard let player, let current = player.queue.current,
                      paths.contains(LibraryPaths.normalized(current.path)) else { return }
                player.reloadReplayGain()
            }
            watchQueueForAutoplay()
        }
    }

    @ObservationIgnored private var openedPlaybackSession = false

    func openPlaybackSession() async {
        guard !openedPlaybackSession, UserDefaults.standard.string(forKey: "libraryDatabase") == nil else { return }
        openedPlaybackSession = true
        do {
            try await Preferences.restorePlaybackSession(on: player)
        } catch {
            self.error = error.localizedDescription
        }
        Preferences.watchPlaybackSession(of: player)
    }

    // MARK: Autoplay

    /// Checks when playback starts and when the queue or repeat mode changes.
    private func watchQueueForAutoplay() {
        withObservationTracking {
            _ = player.queue
            _ = player.state
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchQueueForAutoplay() }
        }
        extendWithAutoplay()
    }

    /// Adds a batch of autoplay's picks once the song playing is the last in Up Next, or the
    /// one before it: while it plays, so the next starts gaplessly (or crossfades) as usual.
    private func extendWithAutoplay() {
        let queue = player.queue
        guard autoplays, player.state == .playing else { return }
        guard let library, autoplayTask == nil, player.repeatMode == .off, let position = queue.position else {
            autoplayLog.debug("not now: library \(self.library != nil), busy \(self.autoplayTask != nil), repeat \(self.player.repeatMode.rawValue, privacy: .public), queued \(queue.position != nil)")
            return
        }
        let left = queue.order.count - position - 1
        guard left <= 1 else {
            autoplayLog.debug("\(left) songs left in Up Next; nothing to add yet")
            return
        }
        guard autoplayGaveUpAt != queue.items.count else {
            autoplayLog.debug("found nothing for this queue before; waiting for it to change")
            return
        }
        let seeds = queue.order.map { queue.items[$0] }
        // The song playing and what's still to come. Songs earlier in the queue may come round
        // again, unless they were just played (Autoplay leaves those out by the play history):
        // a queue of the whole library would otherwise leave nothing to pick.
        let upcoming = queue.order[position...].map { queue.items[$0] }
        let itemCount = queue.items.count
        autoplayLog.info("\(left) songs left in Up Next; picking after \(seeds.last?.lastPathComponent ?? "?", privacy: .public)")
        autoplayTask = Task {
            let picks: [Track]
            do {
                picks = try await library.database.writer.read { db in
                    var rng = SystemRandomNumberGenerator()
                    return try Autoplay.picks(after: seeds, excluding: upcoming, using: &rng, db)
                }
            } catch {
                autoplayLog.error("can't pick: \(error, privacy: .public)")
                picks = []
            }
            autoplayLog.info("picked \(picks.count) songs")
            var changed = false
            if autoplays, player.queue.position != nil {
                if player.queue.items.count != itemCount {
                    // Edited while picking: pick again for the queue as it is now.
                    changed = true
                } else if picks.isEmpty {
                    autoplayGaveUpAt = itemCount
                } else {
                    do { try await player.enqueue(picks.map(\.url), next: false, autoplay: true) } catch { self.error = "\(error)" }
                }
            }
            autoplayTask = nil
            if changed { extendWithAutoplay() }
        }
    }

    /// Runs an action and shows any error it throws.
    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch is CancellationError {
            } catch let e {
                error = "\(e)"
            }
        }
    }

    /// Plays `list` from the row `id`. Offloaded tracks are left out of the queue (opening one
    /// would wait on a download mid-playback); starting at one downloads it, then plays it.
    func play(_ list: [TrackInfo], from id: TrackInfo.ID?, shuffled: Bool = false) {
        let start = id.flatMap { id in list.first { $0.id == id } }
        if let start, start.track.isEvicted {
            waitingToPlay = (start.id, list)
            download([start.track])
            return
        }
        waitingToPlay = nil
        let playable = list.filter { !$0.track.isEvicted }
        guard !playable.isEmpty else {
            error = list.isEmpty ? "There are no songs to play." : "Download a song from the cloud before playing this collection."
            return
        }
        let index = start.flatMap { s in playable.firstIndex { $0.id == s.id } } ?? 0
        perform { [player] in
            // The queue keeps the shuffle setting; "Shuffle" turns it on and starts anywhere.
            if shuffled { player.setShuffle(true) }
            try await player.setQueue(playable.map(\.track.url), startAt: shuffled ? Int.random(in: playable.indices) : index)
        }
    }

    func download(_ tracks: [Track]) {
        for track in tracks where track.isEvicted {
            CloudFiles.startDownloading(track.url) { [weak self] message in
                if let waiting = self?.waitingToPlay,
                   waiting.list.contains(where: { $0.id == waiting.id && $0.track.url == track.url }) {
                    self?.waitingToPlay = nil
                }
                self?.error = message
            }
        }
    }

    var waitingToPlayID: TrackInfo.ID? { waitingToPlay?.id }

    /// Adds songs to Up Next: right after the one playing (`next`), or at the end. Songs only
    /// in iCloud are left out, as when playing a list. With nothing queued, they play.
    func enqueue(_ list: [TrackInfo], next: Bool) {
        let urls = list.filter { !$0.track.isEvicted }.map(\.track.url)
        guard !urls.isEmpty else {
            error = list.isEmpty ? "There are no songs to queue." : "Download a song from the cloud before adding it to the queue."
            return
        }
        perform { [player] in try await player.enqueue(urls, next: next) }
    }

    /// Called when the library changes: plays the track being waited on if it's now downloaded.
    func libraryChanged() {
        guard let waiting = waitingToPlay, let library else { return }
        Task {
            let urls = waiting.list.map(\.track.url)
            guard let fresh = try? await library.tracks(at: urls), waitingToPlay?.id == waiting.id else { return }
            let list = waiting.list.map { info in
                var info = info
                if let now = fresh[info.track.url] { info.track = now.track }
                return info
            }
            if let target = list.first(where: { $0.id == waiting.id }), !target.track.isEvicted {
                play(list, from: waiting.id)
            } else {
                waitingToPlay = (waiting.id, list)
            }
        }
    }

    /// Opens an album or artist page over the page showing (from anywhere: the player bar,
    /// a song's menu), leaving full lyrics or the visualizer for it.
    func show(_ destination: LibraryDestination) {
        fullView = nil
        if libraryPath.last != destination { libraryPath.append(destination) }
    }

    /// The URL of what's playing (or paused, or next to play).
    var currentURL: URL? { player.queue.current }

    // MARK: Playlists

    func reloadPlaylists() async -> Bool {
        guard let library else { return false }
        do {
            let lists = try await library.playlists()
            let ids = try await library.favoriteIDs()
            // A scan may have already scheduled a newer sidebar refresh.
            try Task.checkCancellation()
            playlists = lists
            favorites = ids
            return true
        } catch {
            if !Task.isCancelled && !(error is CancellationError) {
                self.error = error.localizedDescription
            }
            return false
        }
    }

    /// The songs being dragged out of a track list, while the drag lasts: a drop in the
    /// sidebar takes these, in their order, rather than looking the files up.
    @ObservationIgnored var draggedTracks: [TrackInfo]?

    // MARK: Lyrics

    var showsUpNext: Bool { fullView == .upNext }

    /// Opens `view` filling the library area (while something is playing), or goes back to the
    /// library (nil): from the full views' switch and back button.
    func showFullView(_ view: FullView?, focus: Bool = true) {
        guard view == nil || view == .upNext || player.queue.current != nil else { return }
        fullView = view
        if focus { contentFocusRequests += 1 }
    }

    /// Opens Now Playing (the full view open last) or goes back to the library: the player
    /// bar's cover.
    func toggleNowPlaying() {
        showFullView(fullView == nil || showsUpNext ? lastFullView : nil)
    }

    func toggleFullLyrics() {
        showFullView(showsFullLyrics ? nil : .lyrics)
    }

    func toggleVisualizer() {
        showFullView(showsVisualizer ? nil : .visualizer)
    }

    /// How far ⌥⌘← and ⌥⌘→ move within the song.
    static let skipStep = 10.0

    /// Moves the playhead `seconds` on (or back), within the song.
    func skip(by seconds: Double) {
        let total = player.duration.seconds
        guard total > 0 else { return }
        player.seek(to: .seconds(min(max(player.currentTime.seconds + seconds, 0), max(total - 1, 0))))
    }

    /// The volume before Mute, to go back to.
    @ObservationIgnored private var volumeBeforeMute: Float = 1

    var isMuted: Bool { player.appVolume <= 0 }

    /// Silences miniamp, or brings back the volume it had.
    func toggleMute() {
        if isMuted {
            player.appVolume = volumeBeforeMute > 0 ? volumeBeforeMute : 1
        } else {
            volumeBeforeMute = player.appVolume
            player.appVolume = 0
        }
    }

    /// Every song's synced lyrics held back this much, for speakers that play the sound late
    /// (Bluetooth): the player's clock is where the audio is rendered, ahead of what's heard.
    /// Settings › Lyrics.
    var lyricsDelay: Duration = .milliseconds(UserDefaults.standard.integer(forKey: "lyricsDelayMs")) {
        didSet { UserDefaults.standard.set(lyricsDelay.wholeMilliseconds, forKey: "lyricsDelayMs") }
    }
    /// Per-song corrections, read from the library (or set) this session, by file. Files
    /// outside the library keep theirs until quit.
    private(set) var lyricsOffsets: [URL: Duration] = [:]
    @ObservationIgnored private var lyricsOffsetSave: Task<Void, Never>?
    static let lyricsStep: Duration = .milliseconds(100)

    /// The song's own correction: positive shows its lyrics sooner.
    func lyricsOffset(for url: URL) -> Duration { lyricsOffsets[url] ?? .zero }

    /// What the lyrics view shifts by: the song's correction, less the delay for every song.
    func totalLyricsOffset(for url: URL) -> Duration { lyricsOffset(for: url) - lyricsDelay }

    func loadLyricsOffset(for url: URL) async {
        guard lyricsOffsets[url] == nil, let library else { return }
        let stored = (try? await library.database.writer.read { try LyricsTiming.offset(for: url, $0) }) ?? .zero
        if lyricsOffsets[url] == nil { lyricsOffsets[url] = stored }
    }

    /// Nudges the current song's lyrics (positive: sooner), or with nil puts them back as they were.
    func adjustLyricsTiming(by delta: Duration?) {
        guard let url = currentURL else { return }
        let value = delta.map { lyricsOffset(for: url) + $0 } ?? .zero
        lyricsOffsets[url] = value
        guard let library else { return }
        // One save at a time, in order, so quick clicks end on the last value.
        let previous = lyricsOffsetSave
        lyricsOffsetSave = Task {
            await previous?.value
            _ = try? await library.database.writer.write { try LyricsTiming.setOffset(value, for: url, $0) }
        }
    }

    // MARK: Equalizer

    /// The window that was in front when the Equalizer opened (Settings, say). When the
    /// Equalizer closes it gets the focus back; left to itself, AppKit raises the main window.
    @ObservationIgnored private weak var windowBeforeEqualizer: NSWindow?
    @ObservationIgnored private var closeObserver: (any NSObjectProtocol)?

    func showEqualizer(_ openWindow: OpenWindowAction) {
        if let front = NSApp.keyWindow, !Self.isEqualizer(front) { windowBeforeEqualizer = front }
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: nil, queue: nil
            ) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.windowWillClose(window) }
            }
        }
        openWindow(id: "equalizer")
    }

    /// SwiftUI names the window after the scene's id ("equalizer-…"); the title is a fallback.
    private static func isEqualizer(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix("equalizer") == true || window.title == "Equalizer"
    }

    /// Runs before the window goes: the earlier window, put just under the Equalizer and made
    /// key, is in front once it's gone, so AppKit has nothing to choose and nothing flickers.
    private func windowWillClose(_ window: NSWindow) {
        if window === windowBeforeEqualizer {
            windowBeforeEqualizer = nil // closed meanwhile: it stays closed
            return
        }
        guard Self.isEqualizer(window), let previous = windowBeforeEqualizer, previous.isVisible else { return }
        windowBeforeEqualizer = nil
        previous.order(.below, relativeTo: window.windowNumber)
        previous.makeKey()
    }

    // MARK: Loudness

    /// Measures ReplayGain for these tracks and the rest of their albums.
    func analyzeLoudness(of tracks: [TrackInfo]) {
        library?.analyzeLoudness(trackIds: tracks.filter { !$0.track.isEvicted }.compactMap(\.track.id))
    }
}

enum FullView: Hashable {
    case lyrics, upNext, visualizer

    var label: String {
        switch self {
        case .lyrics: "Lyrics"
        case .upNext: "Queue"
        case .visualizer: "Visualizer"
        }
    }
}
