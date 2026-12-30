import AppKit
import Foundation
import MiniAmpKit

/// Playback settings that survive a relaunch.
enum Preferences {
    static let outputDeviceKey = "outputDeviceUID"
    static let hogModeKey = "hogMode"
    static let dspModeKey = "dspMode"
    static let equalizerKey = "equalizer"
    static let replayGainModeKey = "replayGainMode"
    static let replayGainPreampKey = "replayGainPreamp"
    static let preventsClippingKey = "preventsClipping"
    static let appVolumeKey = "appVolume"
    static let sendsDSDAsDoPKey = "sendsDSDAsDoP"
    static let crossfadeDurationKey = "crossfadeDuration"
    static let crossfadeMatchesBeatsKey = "crossfadeMatchesBeats"

    @MainActor
    static func apply(to player: Player) {
        let defaults = UserDefaults.standard
        player.preferredDeviceUID = defaults.string(forKey: outputDeviceKey)
        player.hogMode = defaults.bool(forKey: hogModeKey)
        player.dspMode = defaults.bool(forKey: dspModeKey)
        if let data = defaults.data(forKey: equalizerKey), let eq = try? JSONDecoder().decode(Equalizer.self, from: data) {
            player.equalizer = eq
        }
        player.replayGainMode = defaults.string(forKey: replayGainModeKey).flatMap(ReplayGain.Mode.init) ?? .off
        player.replayGainPreamp = defaults.double(forKey: replayGainPreampKey)
        player.preventsClipping = defaults.object(forKey: preventsClippingKey) as? Bool ?? true
        player.appVolume = (defaults.object(forKey: appVolumeKey) as? NSNumber)?.floatValue ?? 1
        player.sendsDSDAsDoP = defaults.bool(forKey: sendsDSDAsDoPKey)
        player.crossfadeDuration = defaults.double(forKey: crossfadeDurationKey)
        player.crossfadeMatchesBeats = defaults.object(forKey: crossfadeMatchesBeatsKey) as? Bool ?? true
        saveDSPSettings(of: player)
    }

    /// Plays through `uid` (nil follows the system default) and remembers the choice.
    @MainActor
    static func setOutputDevice(_ uid: String?, on player: Player) {
        player.preferredDeviceUID = uid
        UserDefaults.standard.set(uid, forKey: outputDeviceKey)
    }

    /// Saves the DSP settings and the app volume now and whenever they change, wherever from.
    @MainActor
    private static func saveDSPSettings(of player: Player) {
        withObservationTracking {
            let defaults = UserDefaults.standard
            defaults.set(player.dspMode, forKey: dspModeKey)
            defaults.set(try? JSONEncoder().encode(player.equalizer), forKey: equalizerKey)
            defaults.set(player.replayGainMode.rawValue, forKey: replayGainModeKey)
            defaults.set(player.replayGainPreamp, forKey: replayGainPreampKey)
            defaults.set(player.preventsClipping, forKey: preventsClippingKey)
            defaults.set(player.appVolume, forKey: appVolumeKey)
            defaults.set(player.sendsDSDAsDoP, forKey: sendsDSDAsDoPKey)
            defaults.set(player.crossfadeDuration, forKey: crossfadeDurationKey)
            defaults.set(player.crossfadeMatchesBeats, forKey: crossfadeMatchesBeatsKey)
        } onChange: {
            Task { @MainActor in saveDSPSettings(of: player) }
        }
    }

    // MARK: Playback session

    private static let playbackSessionKey = "playbackSession"
    private static let playbackElapsedKey = "playbackElapsed"

    @MainActor
    static func restorePlaybackSession(on player: Player) async throws {
        guard let data = UserDefaults.standard.data(forKey: playbackSessionKey),
              let session = try? JSONDecoder().decode(Player.Session.self, from: data) else { return }
        let elapsed = UserDefaults.standard.data(forKey: playbackElapsedKey).flatMap {
            try? JSONDecoder().decode(Duration.self, from: $0)
        }
        try await player.restoreSession(session, elapsed: elapsed)
    }

    @MainActor
    static func watchPlaybackSession(of player: Player) {
        observePlaybackSession(of: player)
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak player] _ in
            MainActor.assumeIsolated {
                if let player { savePlaybackSession(of: player) }
            }
        }
    }

    @MainActor
    private static func observePlaybackSession(of player: Player) {
        // Structural changes save the full queue. Between those events only the
        // playhead changes, so avoid rebuilding bookmarks and encoding every URL.
        let checkpoint = player.state == .playing ? Task { @MainActor [weak player] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15), tolerance: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled, let player, player.state == .playing else { return }
                if let data = try? JSONEncoder().encode(player.exactTime) {
                    UserDefaults.standard.set(data, forKey: playbackElapsedKey)
                }
            }
        } : nil
        withObservationTracking {
            _ = player.queue
            _ = player.autoplayItems
            _ = player.state
            _ = player.seekCount
        } onChange: { [weak player] in
            checkpoint?.cancel()
            Task { @MainActor in
                guard let player else { return }
                observePlaybackSession(of: player)
                savePlaybackSession(of: player)
            }
        }
    }

    @MainActor
    private static func savePlaybackSession(of player: Player) {
        guard player.state != .preparing, let data = try? JSONEncoder().encode(player.session()) else { return }
        UserDefaults.standard.removeObject(forKey: playbackElapsedKey)
        UserDefaults.standard.set(data, forKey: playbackSessionKey)
    }

    // MARK: Backups

    /// The app's own settings, for a backup: everything in its defaults except what the
    /// system keeps there (window frames, panel state), launch-argument test hooks, and local Discord consent.
    static func exportable() -> [String: Any] {
        guard let domain = Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:)) else { return [:] }
        return domain.filter { key, _ in !excludedPrefixes.contains { key.hasPrefix($0) } && !testHooks.contains(key) }
    }

    /// Applies settings from a backup.
    static func importSettings(_ settings: [String: Any]) {
        let defaults = UserDefaults.standard
        if settings[ShortcutPreset.preferenceKey] == nil, settings[ShortcutPreset.legacyPreferenceKey] is Bool {
            defaults.removeObject(forKey: ShortcutPreset.preferenceKey)
        }
        for (key, value) in settings where !excludedPrefixes.contains(where: { key.hasPrefix($0) }) && !testHooks.contains(key) {
            defaults.set(value, forKey: key)
        }
    }

    private static let excludedPrefixes = ["NS", "Apple", "com.apple.", "discord"]
    private static let testHooks: Set<String> = [playbackSessionKey, playbackElapsedKey, "libraryDatabase", "libraryFolder", "autoplay", "sidebar", "hog",
                                                  "sleepAtEndOfTrack", "logHangs"]
}
