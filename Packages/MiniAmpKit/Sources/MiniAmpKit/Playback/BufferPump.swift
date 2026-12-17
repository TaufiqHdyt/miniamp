import AVFoundation
import os

/// Feeds a player node decoded audio and crossfades in order, as buffers scheduled a
/// second or so ahead of what's rendering. It works on its own queue and refills from the
/// node's sample clock, so a busy main thread doesn't starve playback.
///
/// Jobs play in the order they're appended, back to back. Nothing else may be scheduled on the
/// node while a job is streaming, or it would play out of order.
final class BufferPump: @unchecked Sendable {
    struct Job {
        enum Source {
            case reader(any PCMReading)
            case mix(AVAudioPCMBuffer)
        }
        let source: Source
        let start: AVAudioFramePosition
        let end: AVAudioFramePosition
        /// Called on the pump's queue once the job's last frame has been rendered.
        let onFinished: @Sendable () -> Void
    }

    static let chunkFrames: AVAudioFrameCount = 16_384
    /// Each chunk decoded is an interval in Instruments' Points of Interest.
    static let signposter = OSSignposter(subsystem: "dev.miniamp", category: .pointsOfInterest)
    static let aheadSeconds = 1.0

    private let node: AVAudioPlayerNode
    private let queue = DispatchQueue(label: "dev.miniamp.pump", qos: .userInteractive)

    // Only touched on `queue`.
    private var jobs: [Job] = []
    private var next: AVAudioFramePosition = 0
    private var generation = 0
    private var rendered: AVAudioFramePosition = 0
    private var completions: [(end: AVAudioFramePosition, finish: @Sendable () -> Void)] = []
    private var polling = false
    private var sampleRate = 0.0

    /// Batch refills while the node has plenty of audio. Keep at least 750 ms
    /// in reserve and check promptly near a segment boundary or a short tail.
    static func pollDelay(buffered: Double, untilCompletion: Double) -> Double {
        max(0.1, min(0.4, buffered - 0.75, untilCompletion))
    }
    /// Frames scheduled since the reset, which keeps DoP markers alternating across tracks.
    private var emitted: Int64 = 0

    init(node: AVAudioPlayerNode) {
        self.node = node
    }

    /// Queues `job` after the others, and schedules what fits ahead before returning, so the
    /// node has audio the moment it starts.
    func append(_ job: Job) {
        queue.sync {
            if jobs.isEmpty { next = job.start }
            jobs.append(job)
            fill()
        }
    }

    /// Drops every job. Call before stopping the node: whatever was already scheduled is then
    /// flushed by the stop, and nothing new arrives after it.
    func reset() {
        queue.sync {
            generation += 1
            jobs = []
            polling = false
            completions.removeAll()
            rendered = 0
            emitted = 0
        }
    }

    var isIdle: Bool { queue.sync { jobs.isEmpty } }

    /// Restart clock checks after a pause, including when the graph was
    /// prepared long before playback started.
    func resumePolling() {
        queue.async { [weak self] in
            guard let self, !self.polling else { return }
            // A pause can stop the timer before it accounts for the last burst.
            // Refresh now so repeated short resumes cannot exhaust the buffer.
            self.refresh()
        }
    }

    // In manual real-time mode the node can keep rendering while .dataRendered
    // callbacks stop arriving. Refill and finish jobs from the same sample clock
    // as the playhead. Offline renders can run faster than any timer.
    private func poll(clockUnavailable: Bool = false) {
        guard !polling, !jobs.isEmpty || !completions.isEmpty else { return }
        polling = true
        let generation = self.generation
        let delay: Double
        if !clockUnavailable, sampleRate > 0 {
            let remaining = completions.first.map { Double($0.end - rendered) / sampleRate } ?? .infinity
            delay = Self.pollDelay(buffered: Double(emitted - rendered) / sampleRate, untilCompletion: remaining)
        } else {
            delay = 0.1
        }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.polling = false
            self.refresh()
        }
    }

    private func refresh() {
        guard node.isPlaying else { return }
        if let time = node.lastRenderTime, time.isSampleTimeValid,
           let position = node.playerTime(forNodeTime: time) {
            rendered = max(rendered, min(position.sampleTime, emitted))
            while let first = completions.first, first.end <= rendered {
                completions.removeFirst().finish()
            }
            fill()
        } else {
            // Without a current clock reading the old buffer depth is unreliable.
            poll(clockUnavailable: true)
        }
    }

    private func fill() {
        let realtime = node.engine?.manualRenderingMode == .realtime
        defer { if realtime { poll() } }
        while let job = jobs.first {
            let buffer: AVAudioPCMBuffer
            switch job.source {
            case .mix(let mix):
                buffer = mix
            case .reader(let reader):
                let format = reader.processingFormat
                guard emitted - rendered < AVAudioFramePosition(format.sampleRate * Self.aheadSeconds) else { return }
                let frames = AVAudioFrameCount(min(AVAudioFramePosition(Self.chunkFrames), job.end - next))
                guard frames > 0, let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
                else {
                    jobs.removeFirst()
                    job.onFinished()
                    if let following = jobs.first { next = following.start }
                    continue
                }
                if reader.framePosition != next { reader.framePosition = next }
                (reader as? DSDDecoder)?.markerOffset = emitted - next
                let interval = Self.signposter.beginInterval("Audio chunk", "\(frames) frames")
                do {
                    try reader.read(into: chunk, frameCount: frames)
                } catch {
                    chunk.frameLength = 0
                }
                Self.signposter.endInterval("Audio chunk", interval)
                buffer = chunk
            }
            if buffer.frameLength == 0 {
                // Unreadable: end the job here rather than spin.
                next = job.end
                continue
            }
            let count = AVAudioFramePosition(buffer.frameLength)
            next += count
            emitted += count
            let last = next >= job.end
            if last {
                jobs.removeFirst()
                if let following = jobs.first { next = following.start }
            }
            if realtime {
                sampleRate = buffer.format.sampleRate
                if last { completions.append((emitted, job.onFinished)) }
                node.scheduleBuffer(buffer, completionHandler: nil)
                continue
            }
            let generation = self.generation
            let finished = last ? job.onFinished : nil
            node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataRendered) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    guard generation == self.generation else { return }
                    self.rendered += count
                    finished?()
                    self.fill()
                }
            }
        }
    }
}
