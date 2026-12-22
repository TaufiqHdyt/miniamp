import Darwin
import Foundation
import Synchronization

/// Files whose data lives only in the cloud: iCloud Drive with "Optimize Mac Storage", or any
/// other File Provider (Dropbox, OneDrive, Google Drive) that offloads files. The file is still
/// listed with its real name and size, but reading it starts a download.
///
/// The scanner never triggers those downloads: a library scan shouldn't pull gigabytes from the
/// network, and a read that waits on a download would stall the scan.
public enum CloudFiles {
    /// `SF_DATALESS` from <sys/stat.h>: the file's contents aren't on this Mac.
    static let datalessFlag: UInt32 = 0x4000_0000

    /// True when the file's data isn't local. Checks the file's flags, which doesn't download anything.
    public static func isEvicted(_ path: String) -> Bool {
        var info = Darwin.stat()
        return lstat(path, &info) == 0 && info.st_flags & datalessFlag != 0
    }

    public enum Status: Sendable, Equatable {
        case local, remote, downloading, downloaded, progress(Double), failed(String)

        fileprivate static func read(_ path: String, fallback: Bool) -> Status {
            let file = URL(fileURLWithPath: path)
            let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey])
            if values?.ubiquitousItemIsDownloading == true {
                if let value = NSMetadataItem(url: file)?.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? Double,
                   (0...100).contains(value) { return .progress(value) }
                return .downloading
            }
            if values?.ubiquitousItemDownloadingStatus == .notDownloaded || CloudFiles.isEvicted(path) {
                if let error = values?.ubiquitousItemDownloadingError { return .failed(error.localizedDescription) }
                return .remote
            }
            if values?.isUbiquitousItem == true { return .downloaded }
            return values == nil && fallback ? .remote : .local
        }
    }

    public static func status(at url: URL, fallbackEvicted: Bool) async -> Status? {
        await readMetadata { Status.read(url.path, fallback: fallbackEvicted) }
    }

    // File Provider may wait indefinitely for an XPC reply. Never occupy a Swift
    // cooperative worker per visible row, and skip queued reads for recycled rows.
    static let metadataQueue = DispatchQueue(label: "dev.miniamp.cloud-metadata", qos: .utility)

    static func readMetadata(_ read: @escaping @Sendable () -> Status) async -> Status? {
        let cancelled = Mutex(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                metadataQueue.async {
                    continuation.resume(returning: cancelled.withLock { $0 } ? nil : read())
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Runs `body` with downloads of offloaded files turned off for this thread, so a read of one
    /// fails at once instead of waiting for the network. `body` must not suspend (the policy
    /// belongs to the thread, and an async task can resume on another).
    static func withoutDownloading<R>(_ body: () throws -> R) rethrows -> R {
        let type = Int32(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES)
        let scope = Int32(IOPOL_SCOPE_THREAD)
        let previous = getiopolicy_np(type, scope)
        setiopolicy_np(type, scope, Int32(IOPOL_MATERIALIZE_DATALESS_FILES_OFF))
        defer { if previous >= 0 { setiopolicy_np(type, scope, previous) } }
        return try body()
    }

    /// Asks for the file to be downloaded, without waiting. When the data arrives FSEvents reports
    /// the change, and the library reads the file's tags.
    public static func startDownloading(_ url: URL, onFailure: @escaping @MainActor @Sendable (String) -> Void = { _ in }) {
        DispatchQueue.global(qos: .utility).async {
            do {
                if FileManager.default.isUbiquitousItem(at: url) {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                } else {
                    // Other providers materialize the file on first read.
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    _ = try handle.read(upToCount: 1)
                }
            } catch {
                let message = "Couldn’t download \(url.lastPathComponent). \(error.localizedDescription) Try downloading again."
                Task { @MainActor in onFailure(message) }
            }
        }
    }
}
