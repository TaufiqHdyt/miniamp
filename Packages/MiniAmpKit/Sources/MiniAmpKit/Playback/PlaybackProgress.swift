import AVFoundation

/// A stopped callback stream produces no render errors. Check the node clock
/// independently of sample amplitudes so silent passages are still valid audio.
struct PlaybackProgress {
    private var frame: AVAudioFramePosition?
    private var since: ContinuousClock.Instant?

    mutating func stalled(at current: AVAudioFramePosition?, now: ContinuousClock.Instant = .now) -> Bool {
        guard let since, frame == current else {
            frame = current
            self.since = now
            return false
        }
        return now - since >= .seconds(1.5)
    }
}
