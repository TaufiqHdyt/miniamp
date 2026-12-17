import Foundation
import Testing
@testable import MiniAmpKit

struct CloudMetadataTests {
    @Test func stalledProviderDoesNotBlockOtherTasksOrReadRecycledRows() async {
        let gate = DispatchSemaphore(value: 0)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let stalled = Task {
            await CloudFiles.readMetadata {
                dispatchPrecondition(condition: .onQueue(CloudFiles.metadataQueue))
                signal.yield()
                #expect(gate.wait(timeout: .now() + 5) == .success)
                return .downloaded
            }
        }
        for await _ in started { break }
        // Simulate scrolling through more rows than there are worker threads.
        let recycled = (0..<64).map { _ in
            Task {
                await CloudFiles.readMetadata {
                    Issue.record("Read metadata after row reuse")
                    return .remote
                }
            }
        }
        for row in recycled { row.cancel() }
        // A cooperative task must still be able to run while the provider waits.
        await Task.detached { _ = gate.signal() }.value
        #expect(await stalled.value == .downloaded)
        for row in recycled { #expect(await row.value == nil) }
        #expect(await CloudFiles.readMetadata { .downloading } == .downloading)
    }
}
