import Foundation

extension PlayQueue where Item == URL {
    public struct UpcomingRow: Hashable, Sendable {
        public let position: Int
        public let item: Int
        public let url: URL
    }

    /// Search the full play order when no display limit is given.
    public func upcomingRows(limit: Int? = nil) -> [UpcomingRow] {
        guard let position else { return [] }
        let start = position + 1
        let count = order.count - start
        return (start..<(start + min(count, max(0, limit ?? count)))).map {
            UpcomingRow(position: $0, item: order[$0], url: items[order[$0]])
        }
    }
}
