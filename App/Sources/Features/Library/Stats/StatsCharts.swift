import Charts
import MiniAmpKit
import SwiftUI

struct ChartSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.l)
        .panelSurface()
    }
}

/// A bar's top corners rounded, its base square on the axis.
private let barShape = UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)

/// The hover readout over a bar.
private struct Tooltip: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.bold().monospacedDigit())
        }
        .padding(.horizontal, Theme.Spacing.s).padding(.vertical, Theme.Spacing.xs)
        .background(Theme.Palette.window, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
        .elevation(.card)
    }
}

struct TimelineChart: View {
    let stats: ListeningStats
    @State private var selected: Date?

    @Environment(\.statsChartColor) private var chartColor

    var body: some View {
        let byYear = stats.year == nil
        let unit = Listening.unit(for: stats.timeline.map(\.listened))
        let hovered = selected.flatMap { date in
            stats.timeline.first { Calendar.current.isDate($0.start, equalTo: date, toGranularity: byYear ? .year : .month) }
        }
        Chart {
            ForEach(stats.timeline) { bucket in
                BarMark(x: .value(byYear ? "Year" : "Month", bucket.start, unit: byYear ? .year : .month),
                        y: .value(unit.label, unit.value(bucket.listened)), width: .ratio(0.6))
                    .clipShape(barShape)
                    .foregroundStyle(chartColor.opacity(hovered == nil || hovered?.start == bucket.start ? 1 : 0.45))
            }
            if let hovered {
                RuleMark(x: .value("Selected", hovered.start, unit: byYear ? .year : .month))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Tooltip(title: hovered.start.formatted(byYear ? .dateTime.year() : .dateTime.month(.wide).year()),
                                value: "\(Listening.long(hovered.listened)) · \(hovered.plays) play\(hovered.plays == 1 ? "" : "s")")
                    }
            }
        }
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: .stride(by: byYear ? .year : .month)) { _ in
                AxisValueLabel(format: byYear ? .dateTime.year() : .dateTime.month(.abbreviated), centered: true)
            }
        }
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel()
            }
        }
        .chartYAxisLabel(unit.label)
        .frame(height: 200)
    }
}

struct HourChart: View {
    let byHour: [Duration]
    @State private var selectedX: Double?

    /// The hour under the pointer.
    private var selected: Int? { selectedX.map { min(max(Int($0.rounded()), 0), 23) } }

    @Environment(\.statsChartColor) private var chartColor

    var body: some View {
        let unit = Listening.unit(for: byHour)
        let played = (0..<24).filter { byHour[$0] > .zero }
        Chart {
            // Each bar spans its hour by hand: on a numeric axis, BarMark's ratio width drew
            // no bars at all.
            ForEach(played, id: \.self) { hour in
                bar(hour, unit: unit)
            }
            if let selected {
                RuleMark(x: .value("Selected", Double(selected)))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Tooltip(title: "\(Self.label(selected))–\(Self.label((selected + 1) % 24))",
                                value: Listening.long(byHour[selected]))
                    }
            }
        }
        .chartXSelection(value: $selectedX)
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0.0, 6, 12, 18]) { value in
                AxisValueLabel { if let hour = value.as(Double.self) { Text(Self.label(Int(hour))) } }
            }
        }
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel()
            }
        }
        .chartYAxisLabel(unit.label)
        .frame(height: 160)
    }

    private func bar(_ hour: Int, unit: (label: String, value: (Duration) -> Double)) -> some ChartContent {
        let x = Double(hour)
        let start: Double = x - 0.35
        let end: Double = x + 0.35
        let value: Double = unit.value(byHour[hour])
        return RectangleMark(xStart: .value("Hour", start), xEnd: .value("Hour", end),
                             yStart: .value(unit.label, 0.0), yEnd: .value(unit.label, value))
            .clipShape(barShape)
            .foregroundStyle(chartColor.opacity(selected == nil || selected == hour ? 1 : 0.45))
    }

    /// "6 AM" or "06", as the locale writes hours.
    static func label(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

struct WeekdayChart: View {
    let byWeekday: [Duration]
    @State private var selected: String?

    @Environment(\.statsChartColor) private var chartColor

    var body: some View {
        let calendar = Calendar.current
        // byWeekday is Sunday-first; show the week as the locale starts it.
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 }
        let names = calendar.shortWeekdaySymbols
        let unit = Listening.unit(for: byWeekday)
        Chart {
            ForEach(order, id: \.self) { day in
                BarMark(x: .value("Day", names[day]), y: .value(unit.label, unit.value(byWeekday[day])), width: .ratio(0.6))
                    .clipShape(barShape)
                    .foregroundStyle(chartColor.opacity(selected == nil || selected == names[day] ? 1 : 0.45))
            }
            if let selected, let day = names.firstIndex(of: selected) {
                RuleMark(x: .value("Selected", selected))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Tooltip(title: calendar.weekdaySymbols[day], value: Listening.long(byWeekday[day]))
                    }
            }
        }
        .chartXSelection(value: $selected)
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel()
            }
        }
        .chartYAxisLabel(unit.label)
        .frame(height: 160)
    }
}

extension EnvironmentValues {
    @Entry var statsChartColor: Color = .accentColor
}
