import Foundation

@main
struct CheckDiscord {
    @MainActor
    static func main() async throws {
        let activity = DiscordActivity(title: "First", artist: "Artist", album: "Album",
                                       elapsed: 25, duration: 100, now: 1000)!
        precondition(activity.start == 975 && activity.end == 1075)
        precondition(DiscordActivity(title: "  ", artist: nil, album: nil, elapsed: 0, duration: 0) == nil)
        let next = DiscordActivity(title: "Next", artist: nil, album: nil, elapsed: 0, duration: 0, now: 2000)!
        precondition(next.end == nil)
        let long = String(repeating: "A", count: 128)
        let track = DiscordActivity(title: long, artist: long, album: nil, elapsed: 0, duration: 0)!
        let details = track.payload["details"] as? String
        precondition(details?.count == 128 && details?.contains(" - ") == true)
        let emoji = String(repeating: "🎵", count: 100)
        let unicode = DiscordActivity(title: emoji, artist: emoji, album: nil, elapsed: 0, duration: 0)!
        let label = unicode.payload["details"] as! String
        precondition(label.utf16.count <= 128 && label.contains(" - "))
        let single = DiscordActivity(title: " Single ", artist: " ", album: "Single", elapsed: 0, duration: 0)!
        precondition(single.payload["state"] == nil && single.payload["details"] as? String == "Single")
        precondition(CommandLine.arguments.count == 2)
        let path = CommandLine.arguments[1]
        var ready = 0
        let client = DiscordIPC(socketPath: { path }) { status in
            if status == .connected { ready += 1 }
        }
        client.start("123456789012345678")
        client.update(activity)
        while ready < 2 { try await Task.sleep(for: .milliseconds(20)) }
        // The server pings before acknowledging the restored activity.
        try await Task.sleep(for: .milliseconds(100))
        client.update(nil)
        try await Task.sleep(for: .milliseconds(150))
        client.update(next)
        try await Task.sleep(for: .milliseconds(150))
        client.stop()
        try await Task.sleep(for: .milliseconds(150))
    }
}
