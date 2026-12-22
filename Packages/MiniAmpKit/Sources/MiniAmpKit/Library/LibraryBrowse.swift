import Foundation
import GRDB

/// An artist with tracks in the library, either as the track artist or as an album's artist.
public struct ArtistSummary: Sendable, Hashable, Identifiable, FetchableRecord, Decodable {
    public var id: Int64
    public var name: String
    public var albumCount: Int
    public var trackCount: Int
    /// A cover from one of their songs, to stand for them.
    public var artworkKey: String?
}

public struct AlbumSummary: Sendable, Hashable, Identifiable, FetchableRecord, Decodable {
    public var id: Int64
    public var title: String
    /// The album artist.
    public var artistId: Int64?
    public var artistName: String?
    public var year: Int?
    /// The album's cover, or else the first track's that has one.
    public var artworkKey: String?
    public var trackCount: Int
    public var durationMs: Int
    /// When its newest track was added.
    public var addedAt: Date
}

public struct PlaylistSummary: Sendable, Hashable, Identifiable, FetchableRecord, Decodable {
    public var id: Int64
    public var name: String
    public var trackCount: Int
}

/// Which tracks a list shows.
public enum TrackScope: Sendable, Hashable {
    case all
    case favorites
    case smart(SmartRules)
    /// Tracks by the artist, or on an album the artist owns, shared credits included.
    case artist(Int64)
    case album(Int64)
    case playlist(Int64)
}

/// A track list's sort order. Ties fall back to album order (album artist, album, disc, track).
public struct TrackSort: Sendable, Hashable {
    public enum Column: String, Sendable, CaseIterable {
        /// Album artist, album, disc, track. The natural order for an album or artist.
        case albumOrder
        /// A playlist's own order. Same as album order outside a playlist.
        case playlistOrder
        /// Best search matches first. Same as album order outside a search.
        case relevance
        case title, artist, album, trackNumber, duration, year, genre, quality, dateAdded
    }

    public var column: Column
    public var ascending: Bool

    public init(_ column: Column, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }

    public static let albumOrder = TrackSort(.albumOrder)

    /// Nulls sort last whichever way the column goes, so untagged tracks don't crowd the top.
    /// `relevance` is the ORDER BY term for search rank, when listing search results.
    func orderBy(inPlaylist: Bool, relevance: String? = nil) -> String {
        let direction = ascending ? "ASC" : "DESC"
        let primary: String
        switch column {
        case .albumOrder: return Self.albumOrder(direction) + ", track.id"
        case .relevance:
            guard let relevance else { return Self.albumOrder(direction) + ", track.id" }
            return "\(relevance) \(direction), track.id"
        case .playlistOrder:
            return inPlaylist ? "playlistItem.position \(direction)" : Self.albumOrder(direction) + ", track.id"
        case .title: primary = "track.title COLLATE NOCASE \(direction)"
        case .artist: primary = "artist.name IS NULL, artist.name COLLATE NOCASE \(direction)"
        case .album: primary = "album.title IS NULL, album.title COLLATE NOCASE \(direction)"
        case .trackNumber: primary = "ifnull(track.discNumber, 1) \(direction), track.trackNumber IS NULL, track.trackNumber \(direction)"
        case .duration: primary = "track.durationMs \(direction)"
        case .year: primary = "ifnull(track.year, album.year) IS NULL, ifnull(track.year, album.year) \(direction)"
        case .genre: primary = "track.genre IS NULL, track.genre COLLATE NOCASE \(direction)"
        case .quality: primary = "track.sampleRate \(direction), ifnull(track.bitsPerSample, 0) \(direction), track.bitrateKbps \(direction)"
        case .dateAdded: primary = "track.addedAt \(direction)"
        }
        return "\(primary), \(Self.albumOrder("ASC")), track.id"
    }

    private static func albumOrder(_ direction: String) -> String {
        """
        ifnull(albumArtist.name, artist.name) IS NULL, ifnull(albumArtist.name, artist.name) COLLATE NOCASE \(direction), \
        album.title IS NULL, album.title COLLATE NOCASE \(direction), \
        ifnull(track.discNumber, 1) \(direction), track.trackNumber IS NULL, track.trackNumber \(direction), \
        track.title COLLATE NOCASE \(direction)
        """
    }
}

extension LibraryQueries {
    /// Artists by name, shared credits split (see ArtistCredits). Counts include tracks on
    /// albums the artist owns.
    ///
    /// One grouped pass over the credits: 5 ms for 10,000 tracks, against 400 ms for a
    /// per-artist subquery (its `OR` across two tables can't use an index).
    public static func artists(_ db: Database) throws -> [ArtistSummary] {
        try ArtistSummary.fetchAll(db, sql: """
            WITH credit(artistId, trackId) AS (
                SELECT artistCredit.artistId, track.id
                FROM track JOIN artistCredit ON artistCredit.creditId = track.artistId
                UNION
                SELECT artistCredit.artistId, track.id
                FROM track JOIN album ON album.id = track.albumId
                JOIN artistCredit ON artistCredit.creditId = album.artistId
            ),
            owned(artistId, albumCount) AS (
                SELECT artistCredit.artistId, count(*)
                FROM album JOIN artistCredit ON artistCredit.creditId = album.artistId
                WHERE EXISTS (SELECT 1 FROM track WHERE track.albumId = album.id)
                GROUP BY artistCredit.artistId
            )
            SELECT artist.id, artist.name, ifnull(owned.albumCount, 0) AS albumCount, tally.trackCount, tally.artworkKey
            FROM artist
            JOIN (SELECT credit.artistId, count(*) AS trackCount, max(track.artworkKey) AS artworkKey
                  FROM credit JOIN track ON track.id = credit.trackId GROUP BY credit.artistId) AS tally
              ON tally.artistId = artist.id
            LEFT JOIN owned ON owned.artistId = artist.id
            ORDER BY artist.name COLLATE NOCASE
            """)
    }

    /// Albums with at least one track, by album artist then title. `artistId` limits them to
    /// albums the artist owns or appears on.
    public static func albums(artistId: Int64? = nil, _ db: Database) throws -> [AlbumSummary] {
        guard let artistId else { return try albumSummaries(db) }
        return try albumSummaries(db, where: """
            album.artistId IN (SELECT creditId FROM artistCredit WHERE artistId = :artist)
            OR EXISTS (SELECT 1 FROM track WHERE track.albumId = album.id
                       AND track.artistId IN (SELECT creditId FROM artistCredit WHERE artistId = :artist))
            """, arguments: ["artist": artistId])
    }

    /// Albums with at least one track. `condition` is on `album` (and its `artist`),
    /// `order` on those, and on the aggregates `addedAt` and `trackCount` by name (in an
    /// expression, `year` means a column: spell out `ifnull(album.year, max(track.year))`).
    static func albumSummaries(_ db: Database, where condition: String? = nil,
                               order: String = "artist.name IS NULL, artist.name COLLATE NOCASE, album.title COLLATE NOCASE",
                               limit: Int? = nil, arguments: StatementArguments = [:]) throws -> [AlbumSummary] {
        try AlbumSummary.fetchAll(db, sql: """
            SELECT album.id, album.title, album.artistId, artist.name AS artistName,
                   ifnull(album.year, max(track.year)) AS year,
                   ifnull(album.artworkKey, min(track.artworkKey)) AS artworkKey,
                   count(track.id) AS trackCount, sum(track.durationMs) AS durationMs,
                   max(track.addedAt) AS addedAt
            FROM album
            JOIN track ON track.albumId = album.id
            LEFT JOIN artist ON artist.id = album.artistId
            \(condition.map { "WHERE " + $0 } ?? "")
            GROUP BY album.id
            ORDER BY \(order)
            \(limit.map { "LIMIT \($0)" } ?? "")
            """, arguments: arguments)
    }

    public static func playlists(_ db: Database) throws -> [PlaylistSummary] {
        try PlaylistSummary.fetchAll(db, sql: """
            SELECT playlist.id, playlist.name,
                   (SELECT count(*) FROM playlistItem WHERE playlistItem.playlistId = playlist.id) AS trackCount
            FROM playlist
            ORDER BY playlist.name COLLATE NOCASE
            """)
    }

    /// The tracks in `scope`, sorted. A playlist can hold a track more than once; each entry
    /// is its own row, identified by its playlist item (see `TrackInfo.id`).
    public static func tracks(in scope: TrackScope, sort: TrackSort = .albumOrder, limit: Int? = nil, matching text: String = "",
                              _ db: Database) throws -> [TrackInfo] {
        var sql = TrackInfo.selectSQL
        var arguments: StatementArguments = [:]
        var conditions: [String] = []
        var inPlaylist = false
        switch scope {
        case .all:
            break
        case .favorites:
            conditions.append("track.id IN (SELECT trackId FROM favorite)")
        case .smart(let rules):
            if !rules.artist.isEmpty {
                conditions.append("instr(lower(artist.name), lower(:credit)) > 0")
                _ = arguments.append(contentsOf: ["credit": rules.artist])
            }
            if !rules.genre.isEmpty {
                conditions.append("instr(lower(track.genre), lower(:genre)) > 0")
                _ = arguments.append(contentsOf: ["genre": rules.genre])
            }
            if let year = rules.minimumYear {
                conditions.append("track.year >= :year")
                _ = arguments.append(contentsOf: ["year": year])
            }
            if rules.downloadedOnly { conditions.append("track.isEvicted = 0") }
            if rules.favoritesOnly { conditions.append("track.id IN (SELECT trackId FROM favorite)") }
        case .artist(let id):
            conditions.append("""
                (track.artistId IN (SELECT creditId FROM artistCredit WHERE artistId = :id)
                 OR album.artistId IN (SELECT creditId FROM artistCredit WHERE artistId = :id))
                """)
            arguments = ["id": id]
        case .album(let id):
            conditions.append("track.albumId = :id")
            arguments = ["id": id]
        case .playlist(let id):
            sql = sql.replacingOccurrences(of: TrackInfo.selectColumns, with: TrackInfo.selectColumns + ", playlistItem.id AS playlistItemId")
            sql += "\nJOIN playlistItem ON playlistItem.trackId = track.id"
            conditions.append("playlistItem.playlistId = :id")
            arguments = ["id": id]
            inPlaylist = true
        }
        if !text.isEmpty {
            guard let query = ftsQuery(text) else { return [] }
            sql += "\nJOIN trackSearch ON trackSearch.rowid = track.id"
            conditions.append("trackSearch MATCH :query")
            _ = arguments.append(contentsOf: ["query": query])
        }
        if !conditions.isEmpty { sql += "\nWHERE " + conditions.joined(separator: " AND ") }
        sql += "\nORDER BY " + sort.orderBy(inPlaylist: inPlaylist)
        if let limit {
            sql += "\nLIMIT :limit"
            _ = arguments.append(contentsOf: ["limit": limit])
        }
        return try TrackInfo.fetchAll(db, sql: sql, arguments: arguments)
    }
}
