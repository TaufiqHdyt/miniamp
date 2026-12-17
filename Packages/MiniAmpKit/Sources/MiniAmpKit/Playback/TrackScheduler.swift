import AVFoundation

/// Schedules file segments back to back on one player node and maps the node's sample clock
/// back to "which segment, which frame".
///
/// Segments scheduled consecutively on the same node play with no gap between them, which is
/// what makes same-format transitions gapless. The node must be connected with the files'
/// processing format, so all segments in one session share a format.
@MainActor
final class TrackScheduler {
    struct Segment {
        /// Caller's identifier for the segment (the queue position it belongs to).
        let token: Int
        let file: TrackFile
        /// First frame of the file that this segment plays.
        let startFrame: AVAudioFramePosition
        let frameCount: AVAudioFramePosition
        /// Node sample time at which this segment starts playing.
        let nodeStart: AVAudioFramePosition
        /// Carries on the track of the segment before it (the rest of a file split in two),
        /// rather than starting it again.
        var continues = false
    }

    let node: AVAudioPlayerNode
    /// Keep real-time decoding off the node's asynchronous file reader. A successful
    /// render can advance its clock even when that reader has run out of samples.
    private var streamsBuffers: Bool { node.engine?.manualRenderingMode == .realtime }
    let pump: BufferPump
    private(set) var segments: [Segment] = []
    private var scheduledEnd: AVAudioFramePosition = 0
    /// Bumped by reset(); completion callbacks from earlier sessions are ignored.
    private var session = 0
    /// The node's render time when reset() ran. Until the node renders again it keeps reporting
    /// that time, which measured against the new start reads as a wrong position (the end of
    /// the previous track, or a jump).
    private var staleRenderTime: AVAudioFramePosition?

    /// Called on the main actor when a segment's last frame has been rendered (not when it's
    /// cancelled by reset). Rendered, not played back: in manual rendering mode the engine
    /// doesn't know the hardware's latency, so "played back" callbacks never arrive.
    var onSegmentFinished: ((Segment) -> Void)?

    init(node: AVAudioPlayerNode) {
        self.node = node
        pump = BufferPump(node: node)
    }

    /// Stops the node and drops everything scheduled. The node's sample clock restarts at zero.
    func reset() {
        session += 1
        pump.reset()
        node.stop()
        staleRenderTime = node.lastRenderTime.flatMap { $0.isSampleTimeValid ? $0.sampleTime : nil }
        segments = []
        scheduledEnd = 0
    }

    /// Schedules `file` from `startFrame` up to `endFrame` (its end by default), after
    /// everything already scheduled. A DSD file streams through the pump, which must then have
    /// the node to itself: only DSD may follow it until it's done (see TrackFile.canFollow).
    @discardableResult
    func append(_ file: TrackFile, from startFrame: AVAudioFramePosition = 0, to endFrame: AVAudioFramePosition? = nil,
                token: Int, continues: Bool = false) -> Segment? {
        let start = min(max(startFrame, 0), file.length)
        let end = min(max(endFrame ?? file.length, start), file.length)
        let frames = end - start
        guard frames > 0 else { return nil }

        let segment = Segment(token: token, file: file, startFrame: start, frameCount: frames, nodeStart: scheduledEnd,
                              continues: continues)
        let session = self.session
        let nodeStart = segment.nodeStart
        let finished: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.finished(nodeStart: nodeStart, session: session) }
        }
        if let audioFile = file.audioFile, streamsBuffers {
            pump.append(.init(source: .reader(audioFile), start: start, end: end, onFinished: finished))
        } else if let audioFile = file.audioFile {
            node.scheduleSegment(audioFile, startingFrame: start, frameCount: AVAudioFrameCount(frames), at: nil,
                                 completionCallbackType: .dataRendered) { _ in finished() }
        } else if let decoder = try? file.makeDSDDecoder() {
            pump.append(BufferPump.Job(source: .reader(decoder), start: start, end: end, onFinished: finished))
        } else {
            return nil
        }
        segments.append(segment)
        scheduledEnd += frames
        return segment
    }

    /// Schedules a buffer after everything already scheduled, standing for `file`'s frames
    /// from `startFrame` (the crossfade between two tracks, mixed ahead of time).
    @discardableResult
    func append(_ buffer: AVAudioPCMBuffer, standingFor file: TrackFile, from startFrame: AVAudioFramePosition,
                token: Int, continues: Bool = false) -> Segment? {
        let frames = AVAudioFramePosition(buffer.frameLength)
        guard frames > 0 else { return nil }
        let segment = Segment(token: token, file: file, startFrame: startFrame, frameCount: frames, nodeStart: scheduledEnd,
                              continues: continues)
        let session = self.session
        let nodeStart = segment.nodeStart
        let finished: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.finished(nodeStart: nodeStart, session: session) }
        }
        if streamsBuffers {
            // Queue the mix behind any outgoing chunks still waiting to be decoded.
            pump.append(.init(source: .mix(buffer), start: 0, end: frames, onFinished: finished))
        } else {
            node.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { _ in finished() }
        }
        segments.append(segment)
        scheduledEnd += frames
        return segment
    }

    /// Frames played since the last reset, from the node's clock. Nil when the engine isn't
    /// rendering, or hasn't rendered since the reset.
    var playedFrames: AVAudioFramePosition? {
        guard let nodeTime = node.lastRenderTime, nodeTime.isSampleTimeValid else { return nil }
        if let stale = staleRenderTime {
            guard nodeTime.sampleTime != stale else { return nil }
            // It has rendered since the reset. Forget the old time: a clock that restarted at
            // zero (after an engine reset) would otherwise come back round to it.
            staleRenderTime = nil
        }
        guard let playerTime = node.playerTime(forNodeTime: nodeTime) else { return nil }
        return max(playerTime.sampleTime, 0)
    }

    /// The segment playing now and the file frame it has reached.
    func currentPosition() -> (segment: Segment, frame: AVAudioFramePosition)? {
        guard let first = segments.first else { return nil }
        let played = playedFrames ?? first.nodeStart
        let segment = segments.last { $0.nodeStart <= played } ?? first
        let offset = min(max(played - segment.nodeStart, 0), segment.frameCount)
        return (segment, segment.startFrame + offset)
    }

    /// Whether anything is scheduled after the segment playing now.
    var hasQueuedSegment: Bool {
        guard let current = currentPosition()?.segment else { return false }
        return segments.contains { $0.nodeStart > current.nodeStart }
    }

    private func finished(nodeStart: AVAudioFramePosition, session: Int) {
        guard session == self.session, let index = segments.firstIndex(where: { $0.nodeStart == nodeStart })
        else { return }
        let segment = segments.remove(at: index)
        onSegmentFinished?(segment)
    }
}
