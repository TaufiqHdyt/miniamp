#if DISCORD
import Foundation

@MainActor
enum DiscordArtwork {
    private struct Results: Decodable {
        struct Album: Decodable {
            let artistName: String?
            let collectionName: String?
            let artworkUrl100: URL?
        }
        let results: [Album]
    }

    private static let cache = NSCache<NSString, NSString>()
    private static let session = URLSession(configuration: .ephemeral)

    static func lookup(_ track: DiscordActivity) async -> String? {
        guard let artist = track.artist, let album = track.album else { return nil }
        let key = "\(artist)\n\(album)" as NSString
        if let hit = cache.object(forKey: key) { return hit as String }
        var request = URLComponents(string: "https://itunes.apple.com/search")
        request?.queryItems = [URLQueryItem(name: "term", value: "\(artist) \(album)"),
                               URLQueryItem(name: "entity", value: "album"), URLQueryItem(name: "limit", value: "5")]
        guard let url = request?.url, !Task.isCancelled,
              let (data, _) = try? await session.data(from: url),
              let matches = try? JSONDecoder().decode(Results.self, from: data),
              let cover = matches.results.first(where: {
                  $0.artistName?.lowercased() == artist.lowercased() && $0.collectionName?.lowercased() == album.lowercased()
              })?.artworkUrl100, cover.scheme == "https", cover.host?.hasSuffix(".mzstatic.com") == true else { return nil }
        cache.setObject(cover.absoluteString as NSString, forKey: key)
        return cover.absoluteString
    }
}
#endif
