/// "songs=title:1;album=albumOrder:1", for saved table preferences.
public enum SortStorage {
    public static func songs(_ text: String) -> TrackSort {
        guard let sort = decode(text)["songs"],
              sort.column != .playlistOrder, sort.column != .relevance, sort.column != .trackNumber else {
            return .albumOrder
        }
        return sort
    }

    public static func decode(_ text: String) -> [String: TrackSort] {
        var sorts: [String: TrackSort] = [:]
        for entry in text.split(separator: ";") {
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].split(separator: ":")
            guard value.count == 2, value[1] == "1" || value[1] == "0",
                  let column = TrackSort.Column(rawValue: String(value[0])) else { continue }
            sorts[String(parts[0])] = TrackSort(column, ascending: value[1] == "1")
        }
        return sorts
    }

    public static func encode(_ sorts: [String: TrackSort]) -> String {
        sorts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.column.rawValue):\($0.value.ascending ? 1 : 0)" }
            .joined(separator: ";")
    }
}
