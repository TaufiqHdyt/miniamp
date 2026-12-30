#if DISCORD
import Foundation
import Network

@objc protocol DiscordServiceProtocol {
    func updateActivity(_ data: Data?)
}

@objc protocol DiscordStatusProtocol {
    func reportStatus(_ value: String)
}

private extension String {
    // Discord's desktop client counts UTF-16 units. Keep whole characters.
    func limited(to limit: Int) -> String {
        var remaining = limit
        return String(prefix { character in
            remaining -= character.utf16.count
            return remaining >= 0
        })
    }
}

struct DiscordActivity: Codable, Equatable, Sendable {
    let title: String
    let artist: String?
    let album: String?
    let start: Int
    let end: Int?
    var image = "miniamp"

    init?(title: String?, artist: String?, album: String?, elapsed: Double, duration: Double,
          now: Double = Date().timeIntervalSince1970) {
        func tag(_ value: String?) -> String? {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let clipped = text.limited(to: 128)
            return clipped.isEmpty ? nil : clipped
        }
        guard let title = tag(title) else { return nil }
        self.title = title
        self.artist = tag(artist)
        self.album = tag(album)
        start = Int(now - max(0, elapsed))
        end = duration > 0 ? start + max(1, Int(duration.rounded())) : nil
    }

    var payload: [String: Any] {
        var times = ["start": start]
        times["end"] = end
        // Show details in the member list while keeping MiniAmp as the app name.
        var details = title
        if let artist {
            // Leave room for both tags within Discord's 128-character field.
            let artistLimit = max(64, 125 - title.utf16.count)
            let credit = artist.limited(to: artistLimit)
            let song = title.limited(to: 125 - credit.utf16.count)
            if !credit.isEmpty, !song.isEmpty { details = "\(credit) - \(song)" }
        }
        var result: [String: Any] = [
            "type": 2, "status_display_type": 2, "details": details,
            "timestamps": times, "assets": ["large_image": image],
        ]
        // Listening cards display large_text as a third line. Send the album only once.
        if let album, album != details { result["state"] = album }
        return result
    }
}

/// Network.framework performs Unix socket I/O on a background queue. Only the
/// latest desired activity survives a disconnect or an outstanding RPC.
@MainActor
final class DiscordIPC {
    enum Status: String {
        case disabled = "Disabled"
        case waiting = "Waiting for Discord"
        case connected = "Connected"
        case rejected = "Discord rejected the request. Check the application ID."
    }

    private let status: (Status) -> Void
    private var connection: NWConnection?
    private var clientID = ""
    private var ready = false
    private var desired: DiscordActivity?
    private var sent: DiscordActivity?
    private var pending: String?
    private var delay = 1
    private var timer: Task<Void, Never>?

    private let socketPath: () -> String?

    init(socketPath: @escaping () -> String? = DiscordIPC.findSocket, status: @escaping (Status) -> Void) {
        self.socketPath = socketPath
        self.status = status
    }

    nonisolated private static func findSocket() -> String? {
        for index in 0..<10 {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("discord-ipc-\(index)").path
            var info = stat()
            if lstat(path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK { return path }
        }
        return nil
    }

    func start(_ id: String) {
        stop()
        clientID = id
        delay = 1
        connect()
    }

    func stop() {
        if ready, sent != nil, let connection {
            // Queue the clear before closing. Discord also removes activity on EOF.
            sendActivity(nil)
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        } else {
            connection?.cancel()
        }
        connection = nil
        timer?.cancel()
        pending = nil
        sent = nil
        desired = nil
        ready = false
        status(.disabled)
    }

    func update(_ activity: DiscordActivity?) {
        desired = activity
        if ready, pending == nil, sent != desired { sendActivity(desired) }
    }

    private func connect() {
        status(.waiting)
        guard let path = socketPath() else { return retry() }
        let socket = NWConnection(to: .unix(path: path), using: .tcp)
        connection = socket
        socket.start(queue: .global(qos: .utility))
        send(0, ["v": 1, "client_id": clientID])
        timeout()
        receive()
    }

    private func retry(rejected: Bool = false) {
        connection?.cancel()
        connection = nil
        ready = false
        pending = nil
        sent = nil
        status(rejected ? .rejected : .waiting)
        timer?.cancel()
        let seconds = delay
        delay = min(30, delay * 2)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.connect() }
        }
    }

    private func timeout() {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.retry() }
        }
    }

    private func sendActivity(_ activity: DiscordActivity?) {
        let nonce = UUID().uuidString
        pending = nonce
        sent = activity
        let args: [String: Any] = ["pid": getpid(), "activity": activity?.payload as Any? ?? NSNull()]
        send(1, ["cmd": "SET_ACTIVITY", "args": args, "nonce": nonce])
        timeout()
    }

    private func send(_ opcode: UInt32, _ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        write(opcode, data)
    }

    private func write(_ opcode: UInt32, _ body: Data) {
        let header = [opcode.littleEndian, UInt32(body.count).littleEndian].withUnsafeBytes { Data($0) }
        connection?.send(content: header + body, completion: .contentProcessed { _ in })
    }

    private func receive(opcode: UInt32? = nil, count: Int = 8) {
        guard let socket = connection else { return }
        socket.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, _ in
            Task { @MainActor in
                guard let self, self.connection === socket else { return }
                guard let data, data.count == count else { return self.retry() }
                if let opcode {
                    self.handle(opcode, data)
                } else {
                    let header = data.withUnsafeBytes {
                        ($0.loadUnaligned(as: UInt32.self), $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                    }
                    guard (1...65536).contains(header.1) else { return self.retry() }
                    self.receive(opcode: header.0, count: Int(header.1))
                }
            }
        }
    }

    private func handle(_ opcode: UInt32, _ data: Data) {
        if opcode == 3 {
            write(4, data)
        } else if opcode == 1, let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let event = frame["evt"] as? String
            if event == "ERROR" { return retry(rejected: true) }
            if event == "READY" {
                ready = true
                if desired == nil { delay = 1 }
                status(.connected)
            } else if let pending, frame["nonce"] as? String == pending {
                delay = 1
                self.pending = nil
            } else {
                return receive()
            }
            timer?.cancel()
            update(desired)
        } else {
            return retry(rejected: opcode == 2)
        }
        receive()
    }
}
#endif
