import Foundation
import Testing
@testable import MiniAmpKit

@MainActor
struct QueueEditTests {
    let urls = (0..<5).map { URL(fileURLWithPath: "/track\($0).flac") }

    @Test func undoClearRetainsNewAutoplayAndRepeat() async throws {
        let player = Player()
        player.queue = PlayQueue(Array(urls.prefix(3)))
        try await player.enqueue([urls[3]], next: false, autoplay: true)
        await player.clearUpNext()
        #expect(player.queue.order == [0, 3])
        try await player.enqueue([urls[4]], next: false, autoplay: true)
        player.repeatMode = .one
        await player.undoQueueEdit()
        #expect(player.queue.order == [0, 1, 2, 3, 4])
        #expect(player.autoplayItems == [3, 4])
        #expect(player.repeatMode == .one)
        #expect(!player.canUndoQueueEdit)
        await player.clearAutoplay()
        #expect(player.queue.order == [0, 1, 2])
        await player.undoQueueEdit()
        #expect(player.queue.order == [0, 1, 2, 3, 4])
    }

    @Test func undoPreservesPlayingOccurrence() async throws {
        let player = Player()
        player.queue = PlayQueue([urls[0], urls[1], urls[1], urls[2]])
        await player.moveInQueue(fromPositions: [3], toPosition: 1)
        await player.removeFromQueue(atPosition: 2)
        player.queue.jump(toItem: 2)
        await player.undoQueueEdit()
        #expect(player.queue.order == [0, 3, 1, 2])
        #expect(player.queue.currentIndex == 2)
        await player.undoQueueEdit()
        #expect(player.queue.order == [0, 1, 2, 3])
        #expect(player.queue.currentIndex == 2)
        try await player.enqueue([urls[4]], next: true)
        await player.undoQueueEdit()
        #expect(player.queue.order == [0, 1, 2, 3])
        player.state = .playing
        player.state = .paused
        player.state = .playing
        player.queue.jump(toItem: 1)
        player.state = .playing
        #expect(player.queueHistory == [1, 2])
        player.state = .stopped
    }
}
