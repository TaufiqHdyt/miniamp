import MiniAmpKit
import SwiftUI

/// The vocalist labels and alignment shared by playback and the editor preview.
struct LyricVoices {
    let hasMultipleVoices: Bool
    private var labels: [Int: String] = [:]

    init(_ lyrics: Lyrics) {
        let sungLines = lyrics.lines.lazy.filter { !$0.text.isEmpty }
        hasMultipleVoices = Set(sungLines.compactMap(\.voice)).count > 1
        guard hasMultipleVoices else { return }

        let names = lyrics.voiceNames
        var previousVoice: Int?
        for line in sungLines {
            guard let voice = line.voice, voice != previousVoice else { continue }
            labels[line.id] = names[voice] ?? String(localized: "Voice \(voice)")
            previousVoice = voice
        }
    }

    func side(for line: Lyrics.Line) -> VoiceSide {
        VoiceSide(trailing: hasMultipleVoices && line.voice?.isMultiple(of: 2) == true, label: labels[line.id])
    }
}

struct VoiceSide {
    let trailing: Bool
    let label: String?

    var alignment: HorizontalAlignment { trailing ? .trailing : .leading }
    var textAlignment: TextAlignment { trailing ? .trailing : .leading }
    var frameAlignment: Alignment { trailing ? .trailing : .leading }
}

struct VocalistLabel: View {
    let name: String

    var body: some View {
        Text(verbatim: name)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}
