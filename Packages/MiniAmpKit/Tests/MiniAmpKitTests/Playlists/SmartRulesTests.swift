import Foundation
import Testing
@testable import MiniAmpKit

@MainActor
struct SmartRulesTests {
    @Test func liveFavoritesAndRules() async throws {
        let db = try AppDatabase.inMemory()
        let id = try await db.writer.write { d in
            var track = try SchemaTests.insertTrack("Moonlight", artist: "Group", album: "Night", genre: "Jazz", d)
            track.year = 1998
            try track.update(d)
            _ = try SchemaTests.insertTrack("Daylight", artist: "Other", album: "Morning", genre: "Rock", d)
            return track.id!
        }
        let library = Library(database: db, artwork: nil)
        var rules = SmartRules()
        rules.artist = "roup"
        rules.genre = "jazz"
        rules.minimumYear = 1990
        rules.downloadedOnly = true
        rules.favoritesOnly = true
        let scope = TrackScope.smart(rules)
        #expect(try await library.tracks(in: scope).isEmpty)
        try await library.setFavorite([id], enabled: true)
        #expect(try await Library(database: db, artwork: nil).favoriteIDs() == [id])
        #expect(try await library.tracks(in: .favorites).map(\.id) == [id])
        #expect(try await library.tracks(in: scope, matching: "moon").map(\.id) == [id])
        rules.minimumYear = 2000
        #expect(try await library.tracks(in: .smart(rules)).isEmpty)
        try await library.setFavorite([id], enabled: false)
        #expect(try await library.tracks(in: scope).isEmpty)
    }
}
