import Foundation
import Testing
@testable import MiniAmpKit

struct SongsSortTests {
    @Test(arguments: [true, false])
    func freshDefaultsRestoreHeaderAndOrder(ascending: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sort = TrackSort(.title, ascending: ascending)
        defaults.set(SortStorage.encode(["songs": sort]), forKey: "songsSort")
        let restored = SortStorage.songs(UserDefaults(suiteName: suite)?.string(forKey: "songsSort") ?? "")
        #expect(restored == sort)
        let db = try AppDatabase.inMemory()
        try db.writer.write { d in
            for title in ["Bravo", "Alpha"] {
                _ = try SchemaTests.insertTrack(title, artist: "Band", album: "Album", d)
            }
        }
        for text in ["", "Band", ""] {
            let rows = try db.writer.read { try LibraryQueries.tracks(in: .all, sort: restored, matching: text, $0) }
            #expect(rows.map(\.track.title) == (ascending ? ["Alpha", "Bravo"] : ["Bravo", "Alpha"]))
        }
    }

    @Test func obsoletePreferences() {
        for text in ["", "songs=old:1", "songs=title:x", "songs=playlistOrder:0", "album=year:0"] {
            #expect(SortStorage.songs(text) == .albumOrder)
        }
    }
}
