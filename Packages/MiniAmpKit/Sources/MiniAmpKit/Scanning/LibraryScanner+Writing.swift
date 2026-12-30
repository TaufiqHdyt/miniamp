import Foundation
import GRDB

extension LibraryScanner {
    enum Change: Sendable {
        case insert(Scanned, TrackTags)
        case update(Int64, Scanned, TrackTags)
        /// An offloaded file: marks a known track (keeping its tags), or adds a placeholder.
        case offloaded(Int64?, FileStat)
    }

    static func apply(_ change: Change, folderId: Int64, _ db: Database) throws {
        switch change {
        case .insert(let file, let tags):
            var track = try makeTrack(file, tags, folderId: folderId, db)
            try track.insert(db)
            try ReplayGains.storeTags(tags.replayGain, trackId: track.id!, db)
        case .update(let id, let file, let tags):
            guard let old = try Track.fetchOne(db, key: id) else { return }
            var track = try makeTrack(file, tags, folderId: folderId, db)
            track.id = id
            track.addedAt = old.addedAt
            if track != old { try track.update(db) }
            try ReplayGains.storeTags(tags.replayGain, trackId: id, db)
            // Different audio (not just new tags): what was measured no longer applies.
            if track.durationMs != old.durationMs || track.sampleRate != old.sampleRate {
                try ReplayGains.forgetScan(trackId: id, db)
            }
        case .offloaded(let id?, let file):
            try db.execute(sql: "UPDATE track SET path = ?, fileSize = ?, modifiedAt = ?, isEvicted = 1 WHERE id = ?",
                           arguments: [file.path, file.size, file.modified, id])
        case .offloaded(nil, let file):
            let url = URL(fileURLWithPath: file.path, isDirectory: false)
            var track = Track(folderId: folderId, path: file.path, fileSize: file.size, modifiedAt: file.modified,
                              title: url.deletingPathExtension().lastPathComponent, durationMs: 0, sampleRate: 0,
                              channels: 0, bitrateKbps: 0, codec: url.pathExtension.uppercased(),
                              addedAt: Date(), isEvicted: true)
            try track.insert(db)
        }
    }

    private static func makeTrack(_ file: Scanned, _ tags: TrackTags, folderId: Int64, _ db: Database) throws -> Track {
        let url = URL(fileURLWithPath: file.stat.path, isDirectory: false)
        let artistId = try artist(named: tags.artist, db)
        let albumArtistId = try tags.albumArtist.nonBlank != nil ? artist(named: tags.albumArtist, db) : artistId
        let albumId = try album(titled: tags.album, artistId: albumArtistId, year: tags.year,
                                artworkKey: file.artworkKey, db)
        return Track(
            folderId: folderId,
            path: file.stat.path,
            fileSize: file.stat.size,
            modifiedAt: file.stat.modified,
            title: tags.title.nonBlank ?? url.deletingPathExtension().lastPathComponent,
            artistId: artistId,
            albumId: albumId,
            genre: tags.genre.nonBlank,
            year: tags.year,
            trackNumber: tags.trackNumber,
            discNumber: tags.discNumber,
            durationMs: tags.duration.wholeMilliseconds,
            sampleRate: tags.sampleRate,
            bitsPerSample: tags.bitsPerSample,
            channels: tags.channels,
            bitrateKbps: tags.bitrateKbps,
            codec: tags.codec.isEmpty ? url.pathExtension.uppercased() : tags.codec,
            artworkKey: file.artworkKey,
            addedAt: Date())
    }

    private static func artist(named name: String?, _ db: Database) throws -> Int64? {
        guard let name = name.nonBlank else { return nil }
        if let id = try Int64.fetchOne(db, sql: "SELECT id FROM artist WHERE name = ?", arguments: [name]) { return id }
        var artist = Artist(name: name)
        try artist.insert(db)
        return artist.id
    }

    private static func album(titled title: String?, artistId: Int64?, year: Int?, artworkKey: String?,
                              _ db: Database) throws -> Int64? {
        guard let title = title.nonBlank else { return nil }
        if var album = try Album.fetchOne(db, sql: "SELECT * FROM album WHERE title = ? AND ifnull(artistId, 0) = ?",
                                          arguments: [title, artistId ?? 0]) {
            // Fill in what earlier tracks of the album didn't have.
            if (album.year == nil && year != nil) || (album.artworkKey == nil && artworkKey != nil) {
                album.year = album.year ?? year
                album.artworkKey = album.artworkKey ?? artworkKey
                try album.update(db)
            }
            return album.id
        }
        var album = Album(title: title, artistId: artistId, year: year, artworkKey: artworkKey)
        try album.insert(db)
        return album.id
    }

    /// Albums with no tracks; then, with shared credits split again, artists with no tracks,
    /// no albums, and no part in a credit.
    static func deleteOrphans(_ db: Database, includingHistory: Bool = true) throws {
        let tracks = includingHistory ? "historyTrack" : "track"
        try db.execute(sql: "DELETE FROM album WHERE id NOT IN (SELECT albumId FROM \(tracks) WHERE albumId IS NOT NULL)")
        try ArtistCredits.rebuild(db, includingHistory: includingHistory)
        try db.execute(sql: """
            DELETE FROM artist
            WHERE id NOT IN (SELECT artistId FROM \(tracks) WHERE artistId IS NOT NULL)
              AND id NOT IN (SELECT artistId FROM album WHERE artistId IS NOT NULL)
              AND id NOT IN (SELECT memberId FROM artistMember);
            """)
    }
}
