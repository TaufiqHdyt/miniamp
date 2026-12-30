import Foundation
import GRDB

extension Library {
    public func search(_ text: String, sort: TrackSort = TrackSort(.relevance), limit: Int = 200) async throws -> [TrackInfo] {
        try await database.writer.read { try LibraryQueries.search(text, sort: sort, limit: limit, $0) }
    }

    public func allTracks(limit: Int = 1000) async throws -> [TrackInfo] {
        try await database.writer.read { try LibraryQueries.allTracks(limit: limit, $0) }
    }

    public func artists() async throws -> [ArtistSummary] {
        try await database.writer.read { try LibraryQueries.artists($0) }
    }

    public func albums(artistId: Int64? = nil) async throws -> [AlbumSummary] {
        try await database.writer.read { try LibraryQueries.albums(artistId: artistId, $0) }
    }

    public func home() async throws -> HomeShelves {
        try await database.writer.read { try LibraryQueries.home($0) }
    }

    public func album(_ id: Int64) async throws -> AlbumSummary? {
        try await database.writer.read { try LibraryQueries.album(id, $0) }
    }

    public func leadArtist(ofCredit credit: Int64) async throws -> Int64 {
        try await database.writer.read { try LibraryQueries.leadArtist(ofCredit: credit, $0) }
    }

    /// The lead artist of a credit (see `leadArtist`), with their name.
    public func leadArtistNamed(ofCredit credit: Int64) async throws -> (id: Int64, name: String)? {
        try await database.writer.read { db in
            let id = try LibraryQueries.leadArtist(ofCredit: credit, db)
            return try String.fetchOne(db, sql: "SELECT name FROM artist WHERE id = ?", arguments: [id]).map { (id, $0) }
        }
    }

    public func artistPage(_ id: Int64) async throws -> ArtistPage? {
        try await database.writer.read { try LibraryQueries.artistPage(id, $0) }
    }

    public func recentlyPlayedAlbums() async throws -> [AlbumSummary] {
        try await database.writer.read { db in
            try LibraryQueries.recentlyPlayedAlbums(db)
        }
    }

    public func favoriteIDs() async throws -> Set<Int64> {
        try await database.writer.read { try Set(Int64.fetchAll($0, sql: "SELECT trackId FROM favorite")) }
    }

    public func playlists() async throws -> [PlaylistSummary] {
        try await database.writer.read { try LibraryQueries.playlists($0) }
    }

    public func tracks(in scope: TrackScope, sort: TrackSort = .albumOrder, matching text: String = "") async throws -> [TrackInfo] {
        try await database.writer.read { try LibraryQueries.tracks(in: scope, sort: sort, matching: text, $0) }
    }

    /// Library tracks for these files, by URL (files outside the library are left out).
    public func tracks(at urls: [URL]) async throws -> [URL: TrackInfo] {
        try await database.writer.read { db in
            var found: [URL: TrackInfo] = [:]
            let byPath = Dictionary(urls.map { (LibraryPaths.canonical($0), $0) }, uniquingKeysWith: { a, _ in a })
            let paths = Array(byPath.keys)
            for start in stride(from: 0, to: paths.count, by: 500) {
                let chunk = Array(paths[start..<min(start + 500, paths.count)])
                let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
                for info in try TrackInfo.fetchAll(db, sql: TrackInfo.selectSQL + " WHERE track.path IN (\(placeholders))",
                                                   arguments: StatementArguments(chunk)) {
                    if let url = byPath[info.track.path] { found[url] = info }
                }
            }
            return found
        }
    }
}
