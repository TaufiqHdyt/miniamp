import Foundation

/// Each connection owns one Discord session. Only tagged activity data crosses XPC.
private final class Session: NSObject, DiscordServiceProtocol, @unchecked Sendable {
    private weak var connection: NSXPCConnection?
    @MainActor private var ipc: DiscordIPC?

    init(_ connection: NSXPCConnection) {
        self.connection = connection
    }

    func updateActivity(_ data: Data?) {
        DispatchQueue.main.async { [self] in
            guard let connection else { return }
            if ipc == nil {
                let client = DiscordIPC { [weak connection] status in
                    let listener = connection?.remoteObjectProxy as? DiscordStatusProtocol
                    listener?.reportStatus(status.rawValue)
                }
                ipc = client
                client.start("1587706989654310964")
            }
            ipc?.update(data.flatMap { try? JSONDecoder().decode(DiscordActivity.self, from: $0) })
        }
    }

    func close() {
        DispatchQueue.main.async { [self] in
            ipc?.stop()
            ipc = nil
        }
    }
}

private final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = Session(connection)
        connection.exportedInterface = NSXPCInterface(with: DiscordServiceProtocol.self)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: DiscordStatusProtocol.self)
        connection.invalidationHandler = { session.close() }
        connection.resume()
        return true
    }
}

private let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
