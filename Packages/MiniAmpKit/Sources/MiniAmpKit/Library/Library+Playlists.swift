import GRDB

extension Library {
    // Playlist edits (see Playlists). Each one bumps `revision` once it's committed.

    @discardableResult
    public func createPlaylist(named name: String, trackIds: [Int64] = []) async throws -> Int64 {
        try await database.writer.write { try Playlists.create(named: name, trackIds: trackIds, $0) }
    }

    public func renamePlaylist(_ id: Int64, to name: String) async throws {
        try await database.writer.write { try Playlists.rename(id, to: name, $0) }
    }

    public func deletePlaylist(_ id: Int64) async throws {
        try await database.writer.write { try Playlists.delete(id, $0) }
    }

    public func addToPlaylist(_ id: Int64, trackIds: [Int64], at index: Int? = nil) async throws {
        try await database.writer.write { try Playlists.add(trackIds, to: id, at: index, $0) }
    }

    public func removeFromPlaylist(_ id: Int64, itemIds: [Int64]) async throws {
        try await database.writer.write { try Playlists.remove(itemIds, from: id, $0) }
    }

    public func movePlaylistItems(_ itemIds: [Int64], in id: Int64, to index: Int) async throws {
        try await database.writer.write { try Playlists.move(itemIds, in: id, to: index, $0) }
    }
}
