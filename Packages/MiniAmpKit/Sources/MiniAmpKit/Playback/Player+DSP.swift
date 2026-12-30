import AVFoundation

extension Player {
    /// A new track is current: look up its ReplayGain and set the gain for it.
    func trackChanged(to url: URL) {
        currentReplayGain = replayGainLookup?(url)
        applyDSP()
    }

    /// Asks the library again for the current track's ReplayGain (after an analysis measured it).
    public func reloadReplayGain() {
        guard let url = queue.current, state != .stopped else { return }
        trackChanged(to: url)
    }

    /// Sets the EQ unit from the settings, and the signal path's description of it. Safe while
    /// playing: the unit's parameters change without stopping anything.
    func applyDSP() {
        equalizer.configure(eq)
        let gain = dspGain
        eq.globalGain = min(max(Float(gain), -96), 24)
        guard var path = signalPath else { return }
        path.processing = graphHasDSP ? processing(gain: gain) : nil
        if path != signalPath { signalPath = path }
    }

    /// ReplayGain and the preamps, dB.
    private var dspGain: Double {
        var gain = Double(equalizer.isEnabled ? equalizer.preamp : 0)
        if replayGainMode != .off {
            gain += currentReplayGain?.gain(replayGainMode, preamp: replayGainPreamp, preventClipping: preventsClipping)
                ?? replayGainPreamp
        }
        return gain
    }

    func processing(gain: Double? = nil) -> SignalPath.Processing {
        SignalPath.Processing(
            equalizer: equalizer.isShaping ? (equalizer.preset?.name ?? "Custom") : nil,
            replayGain: replayGainMode, trackHasReplayGain: currentReplayGain != nil, gain: gain ?? dspGain,
            crossfade: crossfadeDuration > 0 ? crossfadeDuration : nil)
    }
}
