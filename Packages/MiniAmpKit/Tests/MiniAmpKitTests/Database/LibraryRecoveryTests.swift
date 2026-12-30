import Foundation
import GRDB
import Testing
@testable import MiniAmpKit

struct LibraryRecoveryTests {
    @Test func failedReadsThrowAndRetryOnTheSameLibrary() async throws {
        let db = try AppDatabase.inMemory()
        let folder = try TestFolder()
        try folder.mp3("test.mp3", title: "Test", artist: "Artist", album: "Album")
        let library = await Library(database: db, artwork: nil)
        await library.open()
        try await library.addFolder(folder.url)
        await library.waitForScans()
        let songs = try await library.tracks(in: .all)
        let album = try #require(try await library.albums().first)
        let artist = try #require(try await library.artists().first)
        #expect(songs.count == 1)

        // Make the table unavailable without removing the rows needed for retry.
        try await db.writer.write { try $0.execute(sql: "ALTER TABLE track RENAME TO unavailable") }
        await #expect(throws: DatabaseError.self) { try await library.home() }
        await #expect(throws: DatabaseError.self) { try await library.tracks(in: .all) }
        await #expect(throws: DatabaseError.self) { try await library.tracks(in: .album(album.id)) }
        await #expect(throws: DatabaseError.self) { try await library.artistPage(artist.id) }

        try await db.writer.write { try $0.execute(sql: "ALTER TABLE unavailable RENAME TO track") }
        #expect(try await library.home().recentlyAdded.first?.id == album.id)
        #expect(try await library.tracks(in: .all).map(\.id) == songs.map(\.id))
        #expect(try await library.tracks(in: .album(album.id)).map(\.id) == songs.map(\.id))
        #expect(try await library.artistPage(artist.id) != nil)
    }

    @MainActor @Test func missingFileFailsPlayShuffleAndEmptyQueueInsertion() async throws {
        let folder = try TestFolder()
        let missing = folder.url.appendingPathComponent("missing.mp3")
        for shuffle in [false, true] {
            let player = Player()
            player.setShuffle(shuffle)
            await #expect(throws: (any Error).self) { try await player.setQueue([missing]) }
        }
        let player = Player()
        await #expect(throws: (any Error).self) { try await player.enqueue([missing], next: true) }
    }
}
