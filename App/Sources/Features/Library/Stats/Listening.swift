import Foundation

enum Listening {
    /// "3 hr, 20 min".
    static func long(_ duration: Duration) -> String {
        duration < .seconds(60)
            ? duration.formatted(.units(allowed: [.seconds], width: .wide))
            : duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    /// "15.6 h", "120 h" or "45 min", for a tile: tenths of an hour below 100, so it agrees
    /// with `long` beside it ("15 hr, 34 min"), where whole hours would round to 16.
    static func short(_ duration: Duration) -> String {
        let minutes = (duration.components.seconds + 30) / 60
        guard minutes >= 60 else { return "\(minutes) min" }
        let tenths = (minutes * 10 + 30) / 60
        if tenths >= 1000 { return "\((tenths + 5) / 10) h" }
        return tenths % 10 == 0 ? "\(tenths / 10) h" : (Double(tenths) / 10).formatted(.number.precision(.fractionLength(1))) + " h"
    }

    /// Hours when there's a lot, minutes otherwise; the chart's unit.
    static func unit(for values: [Duration]) -> (label: String, value: (Duration) -> Double) {
        (values.max() ?? .zero) >= .seconds(2 * 3600)
            ? ("Hours", { Double($0.components.seconds) / 3600 })
            : ("Minutes", { Double($0.components.seconds) / 60 })
    }
}
