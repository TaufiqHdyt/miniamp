import MiniAmpKit
import SwiftUI

private enum ListeningPeriod: Hashable {
    case allTime
    case year(Int)
    var year: Int? { if case .year(let y) = self { y } else { nil } }
}

/// Listening stats from the play history: a year's recap, or all time.
struct StatsView<SearchField: View>: View {
    let app: AppState
    let library: Library
    @ViewBuilder let searchField: () -> SearchField

    @State private var period = ListeningPeriod.year(Calendar.current.component(.year, from: Date()))
    @State private var years: [Int] = []
    @State private var stats: ListeningStats?
    @State private var error: String?

    private struct LoadKey: Equatable {
        var period: ListeningPeriod
        /// Plays are recorded as tracks play, and tracks come and go with the library.
        var trackStarts: Int
        var revision: Int
        var playHistoryRevision: Int
    }

    var body: some View {
        content
            .navigationTitle("Listening Stats")
            .toolbar {
                if app.libraryPath.isEmpty {
                    TrailingToolbarItem {
                        HStack(spacing: Theme.Spacing.m) {
                            PeriodControl(period: $period, years: yearChoices)
                            searchField()
                        }
                    }
                }
            }
        .task(id: LoadKey(period: period, trackStarts: app.player.trackStarts, revision: library.revision,
                          playHistoryRevision: app.playHistoryRevision)) {
            await load()
        }
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if let stats, !stats.isEmpty {
                ScrollView {
                    StatsContent(app: app, library: library, stats: stats)
                        .padding(.horizontal, Theme.Spacing.page)
                        .padding(.top, Theme.Spacing.m)
                        .padding(.bottom, Theme.Spacing.l)
                        .frame(maxWidth: 980)
                        .frame(maxWidth: .infinity)
                }
            } else if let error {
                ContentUnavailableView("Couldn't read the play history", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if stats != nil {
                ContentUnavailableView("No Listening Yet", systemImage: "chart.bar.xaxis",
                                       description: Text(period == .allTime
                                                         ? "Songs played for 30 seconds or more show up here."
                                                         : "Nothing was played in \(String(period.year!))."))
            } else {
                Color.clear
            }
        }
        .frame(maxHeight: .infinity)
        .environment(\.statsChartColor, app.tint ?? .accentColor)
    }

    private func load() async {
        do {
            let wanted = period
            let (years, stats) = try await library.database.writer.read { db in
                (try ListeningStats.years(db), try ListeningStats.compute(year: wanted.year, db))
            }
            guard !Task.isCancelled else { return }
            self.years = years
            self.stats = stats
            error = nil
        } catch {
            self.error = "\(error)"
        }
    }

    /// Years with plays, and this year (so a new year has its, if empty, recap).
    private var yearChoices: [Int] {
        var all = Set(years)
        all.insert(Calendar.current.component(.year, from: Date()))
        if let year = period.year { all.insert(year) }
        return all.sorted(by: >)
    }
}

/// The year shown, stepped through with the arrows (older on the left), or chosen from the
/// menu between them, which also has All Time.
private struct PeriodControl: View {
    @Binding var period: ListeningPeriod
    /// Newest first.
    let years: [Int]

    var body: some View {
        let index = period.year.flatMap { years.firstIndex(of: $0) }
        ControlGroup {
            Button { step(to: index.map { $0 + 1 }) } label: { Label("Previous Year", systemImage: "chevron.left") }
                .disabled(index.map { $0 + 1 >= years.count } ?? true)
                .help(index.flatMap { years.indices.contains($0 + 1) ? "Show \(String(years[$0 + 1]))" : nil } ?? "Previous year")
            Menu {
                Picker("Period", selection: $period) {
                    Text("All Time").tag(ListeningPeriod.allTime)
                    Divider()
                    ForEach(years, id: \.self) { Text(String($0)).tag(ListeningPeriod.year($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(period.year.map { String($0) } ?? "All Time")
                    .monospacedDigit()
                    .frame(minWidth: 64)
            }
            .help("Show a year, or all time")
            Button { step(to: index.map { $0 - 1 }) } label: { Label("Next Year", systemImage: "chevron.right") }
                .disabled(index.map { $0 == 0 } ?? true)
                .help(index.flatMap { $0 > 0 ? "Show \(String(years[$0 - 1]))" : nil } ?? "Next year")
        }
        .controlGroupStyle(.navigation)
    }

    private func step(to index: Int?) {
        guard let index, years.indices.contains(index) else { return }
        period = .year(years[index])
    }
}
