import MiniAmpKit
import SwiftUI

enum LyricsStyle { case pane, full }

struct LyricLine: View {
    let line: Lyrics.Line
    /// Where playback is; nil for unsynced lyrics, every line shown alike.
    let position: LyricsPosition?
    /// Romanization and translation, under the line.
    var extras: [String] = []
    var style: LyricsStyle
    let side: VoiceSide
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let current = position?.isActive(line.id) ?? true
        let elapsed = position?.line.map { line.id < $0 } == true
        let color = lineColor(current: current, elapsed: elapsed)
        VStack(alignment: side.alignment, spacing: style == .full ? Theme.Spacing.xs : Theme.Spacing.xxs) {
            if let label = side.label { VocalistLabel(name: label) }
            text(current: current, color: color).font(lineFont(current: current))
            ForEach(extras, id: \.self) { extra in
                Text(verbatim: extra).font(style == .full ? .title3.weight(.semibold) : .callout)
                    .foregroundStyle(style == .full ? color : (current ? Color.primary : Color.secondary))
            }
        }
        .opacity(style == .pane && elapsed && !current && contrast != .increased ? 0.55 : 1)
        .multilineTextAlignment(side.textAlignment)
        .frame(maxWidth: .infinity, alignment: side.frameAlignment)
        .help(line.time.map { "Play from \(TimeFormat.minutes(Int($0.components.seconds)))" } ?? "")
    }

    private func lineFont(current: Bool) -> Font {
        switch style {
        case .pane: .title3.weight(current ? .bold : .regular)
        // One weight for every line, the current one lit by colour alone: a weight animating
        // between lines was redrawn glyph by glyph on the CPU, a frame at a time.
        case .full: Theme.Typography.fullLyrics
        }
    }

    private func lineColor(current: Bool, elapsed: Bool) -> Color {
        switch style {
        case .pane: current ? .primary : .secondary
        case .full: .primary.opacity(current ? 1 : (contrast == .increased ? 0.85 : (elapsed ? 0.68 : 0.78)))
        }
    }

    @ViewBuilder
    private func text(current: Bool, color: Color) -> some View {
        Group {
            if line.text.isEmpty {
                Text("♪").foregroundStyle(style == .pane && !current ? Color(nsColor: .tertiaryLabelColor) : color)
            } else if current, position != nil, !line.words.isEmpty {
                // Sung words lit; the rest still to come.
                let upcoming = lineColor(current: false, elapsed: false)
                line.words.enumerated().reduce(Text(verbatim: "")) { text, item in
                    let sung = item.offset <= (position?.word(in: line.id) ?? -1)
                    return Text("\(text)\(Text(verbatim: item.element.text).foregroundStyle(sung ? color : upcoming))")
                }
            } else {
                Text(verbatim: line.text).foregroundStyle(color)
            }
        }
    }
}
