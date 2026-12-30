#if DISCORD
import Foundation

/// The sandboxed player never opens Discord's socket. The embedded service
/// gets only the activity fields, and runs only when sharing is enabled.
@MainActor
final class DiscordBridge: NSObject, DiscordStatusProtocol {
    private var connection: NSXPCConnection?
    private var reconnect: Task<Void, Never>?
    private var activity: DiscordActivity?
    private let status: (DiscordIPC.Status) -> Void

    init(status: @escaping (DiscordIPC.Status) -> Void) {
        self.status = status
    }

    func start() {
        status(.waiting)
        connect()
    }

    private func connect() {
        let service = NSXPCConnection(serviceName: "dev.miniamp.app.DiscordService")
        connection = service
        service.remoteObjectInterface = NSXPCInterface(with: DiscordServiceProtocol.self)
        service.exportedInterface = NSXPCInterface(with: DiscordStatusProtocol.self)
        service.exportedObject = self
        service.interruptionHandler = { [weak self, weak service] in
            Task { @MainActor in
                guard let self, let service, self.connection === service else { return }
                self.status(.waiting)
                try? await Task.sleep(for: .seconds(2))
                if self.connection === service { self.update(self.activity) }
            }
        }
        service.invalidationHandler = { [weak self, weak service] in
            Task { @MainActor in
                guard let self, let service, self.connection === service else { return }
                self.connection = nil
                self.status(.waiting)
                self.reconnect = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { self?.connect() }
                }
            }
        }
        service.resume()
        update(activity)
    }

    func update(_ activity: DiscordActivity?) {
        self.activity = activity
        let proxy = connection?.remoteObjectProxy as? DiscordServiceProtocol
        proxy?.updateActivity(activity.flatMap { try? JSONEncoder().encode($0) })
    }

    func stop() {
        reconnect?.cancel()
        update(nil)
        connection?.invalidate()
        connection = nil
        status(.disabled)
    }

    nonisolated func reportStatus(_ value: String) {
        Task { @MainActor in
            if connection != nil, let state = DiscordIPC.Status(rawValue: value) { status(state) }
        }
    }
}
#endif
