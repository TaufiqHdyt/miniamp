#if DISCORD
import MiniAmpKit
import SwiftUI

@MainActor @Observable
final class DiscordPresence {
    var enabled = UserDefaults.standard.bool(forKey: "discordEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "discordEnabled") }
    }
    var covers = UserDefaults.standard.bool(forKey: "discordCovers") {
        didSet { UserDefaults.standard.set(covers, forKey: "discordCovers") }
    }
    private(set) var status = DiscordIPC.Status.disabled
    @ObservationIgnored private lazy var ipc = DiscordBridge { [weak self] in self?.status = $0 }
    @ObservationIgnored private var sharing = false
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var loaded: Key?
    @ObservationIgnored private var tags: TrackTags?
    @ObservationIgnored private var cover: String?

    private struct Key: Equatable {
        let url: URL
        let revision: Int
        let covers: Bool
    }

    init() {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ipc.stop() }
        }
    }

    func observe(_ app: AppState) {
        // Scratch runs must neither publish test tracks nor request online covers.
        guard UserDefaults.standard.string(forKey: "libraryDatabase") == nil else { return }
        withObservationTracking {
            if sharing != enabled {
                sharing = enabled
                if enabled { ipc.start() } else { ipc.stop() }
            }
            guard enabled, app.player.state == .playing, let url = app.currentURL else {
                load?.cancel()
                loaded = nil
                ipc.update(nil)
                return
            }
            let key = Key(url: url, revision: app.library?.revision ?? 0, covers: covers)
            _ = app.player.seekCount
            _ = app.player.trackStarts
            _ = app.player.duration
            if loaded != key {
                load?.cancel()
                // A library edit can bump the revision without changing the song.
                if loaded?.url != url || loaded?.covers != covers { ipc.update(nil) }
                loaded = key
                tags = nil
                cover = nil
                load = Task { [weak self, weak app] in
                    let tags = await Task.detached(priority: .utility) { TagReader.read(url) }.value
                    guard !Task.isCancelled, let self, let app, self.loaded == key else { return }
                    self.tags = tags
                    guard let activity = self.publish(app) else {
                        self.ipc.update(nil)
                        return
                    }
                    guard key.covers, self.covers else { return }
                    let image = await DiscordArtwork.lookup(activity)
                    guard !Task.isCancelled, let image, self.loaded == key, self.covers else { return }
                    self.cover = image
                    self.publish(app)
                }
            } else {
                publish(app)
            }
        } onChange: { [weak self, weak app] in
            Task { @MainActor in
                if let app { self?.observe(app) }
            }
        }
    }

    @discardableResult
    private func publish(_ app: AppState) -> DiscordActivity? {
        let player = app.player
        guard enabled, player.state == .playing, app.currentURL == loaded?.url, let tags,
              var activity = DiscordActivity(title: tags.title, artist: tags.artist, album: tags.album,
                                             elapsed: player.exactTime.seconds,
                                             duration: (player.duration > .zero ? player.duration : tags.duration).seconds)
        else { return nil }
        if covers, let cover { activity.image = cover }
        ipc.update(activity)
        return activity
    }
}

struct DiscordSettings: View {
    @Bindable var discord: DiscordPresence

    var body: some View {
        Form {
            Section {
                Toggle("Show listening activity on Discord", isOn: $discord.enabled)
                LabeledContent("Status", value: discord.status.rawValue)
            } footer: {
                Text("While playing, Discord receives the title, artist, album and timing. Songs without a title tag stay private. Only the Discord helper runs outside the Mac App Sandbox.")
            }
            Section {
                Toggle("Look up album covers online", isOn: $discord.covers)
            } footer: {
                Text("While sharing, send artist and album tags to Apple’s iTunes Search API. Discord receives a public cover URL. Local images and audio stay on this Mac.")
            }
        }
        .formStyle(.grouped)
    }
}
#endif
