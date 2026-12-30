import MiniAmpKit
import SwiftUI

struct StatsContent: View {
    let app: AppState
    let library: Library
    let stats: ListeningStats
    @Environment(\.pageSearch) private var search
    @State private var width: CGFloat = 0

    var body: some View {
        let tracks = search.isActive ? stats.topTracks.filter { search.matches($0.item) } : stats.topTracks
        let albums = search.isActive ? stats.topAlbums.filter { search.matches($0.item.title, $0.item.artist) } : stats.topAlbums
        let artists = search.isActive ? stats.topArtists.filter { search.matches($0.item) } : stats.topArtists
        let genres = search.isActive ? stats.topGenres.filter { search.matches($0.item) } : stats.topGenres
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if !search.isActive {
                headline
                tiles
                ChartSection(title: stats.year == nil ? "Listening by year" : "Listening by month") {
                    TimelineChart(stats: stats)
                }
                pairedSections {
                    ChartSection(title: "Time of day") { HourChart(byHour: stats.byHour) }
                    ChartSection(title: "Day of the week") { WeekdayChart(byWeekday: stats.byWeekday) }
                }
            }
            if !tracks.isEmpty {
                Shelf(title: "Top songs", contents: tracks.map { AnyHashable($0.item.id) }, horizontalInset: 0) {
                    ForEach(tracks, id: \.item.id) { entry in
                        let card = rankCard(entry.item.track.title, subtitle: entry.item.artistName,
                                            artworkKey: entry.item.track.artworkKey, plays: entry.plays, listened: entry.listened)
                        if let id = entry.item.track.id, id > 0 {
                            Button {
                                let playable = tracks.map(\.item).filter { ($0.track.id ?? 0) > 0 }
                                app.play(playable, from: entry.item.id)
                            } label: { card }
                            .buttonStyle(.plain)
                            .accessibilityHint("Plays the top songs from here")
                        } else {
                            card
                        }
                    }
                }
            }
            if !albums.isEmpty {
                Shelf(title: "Top albums", contents: albums.map { AnyHashable($0.item.id) }, horizontalInset: 0) {
                    ForEach(albums, id: \.item.id) { entry in
                        let card = rankCard(entry.item.title, subtitle: entry.item.artist,
                                            artworkKey: entry.item.artworkKey, plays: entry.plays, listened: entry.listened)
                        if entry.item.isInLibrary {
                            NavigationLink(value: LibraryDestination.album(entry.item.id, title: entry.item.title)) { card }
                                .buttonStyle(.plain)
                        } else {
                            card
                        }
                    }
                }
            }
            if !artists.isEmpty || !genres.isEmpty {
                pairedSections {
                    if !artists.isEmpty {
                        RankedPlayList(title: "Top artists", entries: artists)
                    }
                    if !genres.isEmpty {
                        RankedPlayList(title: "Top genres", entries: genres)
                    }
                }
            }
            if search.isActive && tracks.isEmpty && albums.isEmpty && artists.isEmpty && genres.isEmpty {
                ContentUnavailableView.search(text: search.query)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func rankCard(_ title: String, subtitle: String? = nil, artworkKey: String? = nil,
                          plays: Int, listened: Duration) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ArtworkView(key: artworkKey, artwork: library.artwork, size: .small, cornerRadius: Theme.Radius.medium)
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text(title).font(Theme.Typography.itemTitle).lineLimit(1)
            Text(subtitle ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
                .accessibilityHidden(subtitle == nil)
            Text(plays == 1 ? "1 play" : "\(plays) plays").font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 128, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(Listening.long(listened))
    }

    private func pairedSections(@ViewBuilder content: () -> some View) -> some View {
        let layout = width >= 620
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Spacing.m))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.l))
        return layout { content() }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(stats.year.map { "In \(String($0)), you listened for \(Listening.long(stats.listened))." }
                 ?? "You've listened for \(Listening.long(stats.listened)).")
                .font(.title2.bold())
            Group {
                if let top = stats.topArtists.first, let song = stats.topTracks.first {
                    Text("Mostly \(top.item), and \(song.item.track.title) more than any other song.")
                }
                if let day = stats.busiestDay {
                    Text("Your biggest day was \(day.start.formatted(date: .long, time: .omitted)): \(Listening.long(day.listened)).")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: Theme.Spacing.s)],
                  spacing: Theme.Spacing.s) {
            StatCard(value: Listening.short(stats.listened), label: "Listening")
            StatCard(value: stats.plays.formatted(), label: stats.plays == 1 ? "Play" : "Plays")
            StatCard(value: stats.tracks.formatted(), label: stats.tracks == 1 ? "Song" : "Songs")
            StatCard(value: stats.artists.formatted(), label: stats.artists == 1 ? "Artist" : "Artists")
            if let new = stats.newArtists {
                StatCard(value: new.formatted(), label: new == 1 ? "New artist" : "New artists")
                    .help("Artists first played this year")
            }
            StatCard(value: stats.longestStreak.formatted(), label: "Day streak")
                .help("The most days in a row with something played")
        }
    }
}

private struct RankedPlayList: View {
    let title: String
    let entries: [ListeningStats.Ranked<String>]
    @Environment(\.statsChartColor) private var chartColor

    var body: some View {
        let maxPlays = max(entries.map(\.plays).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(title).font(Theme.Typography.sectionTitle).accessibilityAddTraits(.isHeader)
            ForEach(entries, id: \.item) { entry in
                let plays = entry.plays == 1 ? "1 play" : "\(entry.plays.formatted()) plays"
                let listened = Listening.long(entry.listened)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                        Text(verbatim: entry.item)
                            .font(Theme.Typography.itemTitle)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(plays)
                            .font(Theme.Typography.timecode)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    GeometryReader { geometry in
                        Capsule()
                            .fill(chartColor)
                            .frame(width: geometry.size.width * CGFloat(entry.plays) / CGFloat(maxPlays))
                    }
                    .frame(height: Theme.Spacing.xs)
                    .background(.quaternary, in: Capsule())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: entry.item))
                .accessibilityValue(Text("\(plays), \(listened)"))
                .help("\(entry.item) · \(listened)")
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}
