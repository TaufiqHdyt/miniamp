import Foundation
import Testing
@testable import MiniAmpKit

struct UpcomingRowsTests {
    @Test func searchBeyondFirstPage() {
        var urls = (0...250).map { URL(fileURLWithPath: "/track\($0).flac") }
        urls[249] = urls[3]
        var queue = PlayQueue(urls)
        let normal = queue.upcomingRows(limit: 200)
        #expect(normal.count == 200)
        let all = queue.upcomingRows()
        #expect(all.count == 250)
        #expect(all.filter { $0.url.lastPathComponent == "track201.flac" }.map(\.position) == [201])
        #expect(queue.upcomingRows(limit: 200) == normal)
        let copies = all.filter { $0.url == urls[3] }
        #expect(copies.map(\.item) == [3, 249])
        queue.remove(atPosition: copies[1].position)
        #expect(queue.upcomingRows().filter { $0.url == urls[3] }.map(\.item) == [3])
        queue.setShuffle(true)
        #expect(queue.upcomingRows().map(\.item) == Array(queue.order.dropFirst()))
    }
}
