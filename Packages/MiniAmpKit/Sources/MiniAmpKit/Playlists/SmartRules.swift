/// A live intersection of optional, local library filters.
public struct SmartRules: Codable, Hashable, Sendable {
    public var artist = ""
    public var genre = ""
    public var minimumYear: Int?
    public var downloadedOnly = false
    public var favoritesOnly = false

    public init() {}
}
