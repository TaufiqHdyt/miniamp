import Foundation
import Synchronization

extension LibraryScanner {
    struct Scanned: Sendable {
        var stat: FileStat
        var tags: TrackTags?
        var artworkKey: String?
    }

    /// Reads tags for `files` in parallel, one task per core.
    func read(_ files: [FileStat], folderArt: FolderArtMemo) async -> [Scanned] {
        let width = max(ProcessInfo.processInfo.activeProcessorCount, 1)
        let artwork = artwork
        return await withTaskGroup(of: Scanned.self) { group in
            var results: [Scanned] = []
            results.reserveCapacity(files.count)
            var next = files.makeIterator()
            func add(_ file: FileStat) {
                group.addTask { Self.read(file, artwork: artwork, folderArt: folderArt) }
            }
            for _ in 0..<width { if let file = next.next() { add(file) } }
            for await result in group {
                results.append(result)
                if let file = next.next() { add(file) }
            }
            return results
        }
    }

    /// Per-scan artwork bookkeeping, so each image is thumbnailed once even though an album's
    /// tracks are read in parallel and all carry the same cover.
    final class FolderArtMemo: Sendable {
        /// Thumbnail keys of folder cover images, by directory.
        fileprivate let keys = Mutex<[String: String?]>([:])
        /// Image keys already stored (or being stored by another task) during this scan.
        private let stored = Mutex<Set<String>>([])

        fileprivate func store(_ data: Data, in cache: ArtworkCache) -> String? {
            let key = ArtworkCache.key(for: data)
            let claimed = stored.withLock { $0.insert(key).inserted }
            // Another task has it; the thumbnail lands under the same key.
            guard claimed else { return key }
            let result = cache.store(data)
            if result == nil { _ = stored.withLock { $0.remove(key) } }
            return result
        }
    }

    private static func read(_ file: FileStat, artwork: ArtworkCache?, folderArt: FolderArtMemo) -> Scanned {
        // A file offloaded since it was listed fails to read (and is retried) rather than downloading.
        CloudFiles.withoutDownloading { readLocal(file, artwork: artwork, folderArt: folderArt) }
    }

    private static func readLocal(_ file: FileStat, artwork: ArtworkCache?, folderArt: FolderArtMemo) -> Scanned {
        let url = URL(fileURLWithPath: file.path, isDirectory: false)
        guard var tags = TagReader.read(url, includeArtwork: artwork != nil) else { return Scanned(stat: file) }
        var key: String?
        if let artwork {
            if let data = tags.artwork { key = folderArt.store(data, in: artwork) }
            tags.artwork = nil
            if key == nil {
                let directory = url.deletingLastPathComponent()
                if let cached = folderArt.keys.withLock({ $0[directory.path] }) {
                    key = cached
                } else {
                    let found = ArtworkCache.folderImage(in: directory)
                        .flatMap { try? Data(contentsOf: $0) }
                        .flatMap { folderArt.store($0, in: artwork) }
                    folderArt.keys.withLock { $0[directory.path] = .some(found) }
                    key = found
                }
            }
        }
        return Scanned(stat: file, tags: tags, artworkKey: key)
    }
}
