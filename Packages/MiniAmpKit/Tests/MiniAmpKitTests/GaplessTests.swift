import AVFoundation
import Foundation
import Testing
@testable import MiniAmpKit

/// Issues #7 and #8: tracks scheduled by TrackScheduler join with no gap, seeking starts at the
/// requested frame, and the reported position follows the render clock.
///
/// Rendered offline through the same graph as playback.
@MainActor
@Suite struct GaplessTests {
    @MainActor struct Rig {
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let scheduler: TrackScheduler

        init(format: AVAudioFormat) throws {
            engine.attach(node)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            try Player.connectBitPerfect(node, in: engine, format: format)
            scheduler = TrackScheduler(node: node)
        }

        func start() throws {
            try engine.start()
            try node.startPlayback()
        }

        /// Renders `frames` frames and returns channel 0 and 1.
        func render(_ frames: Int) throws -> [[Float]] {
            var out: [[Float]] = [[], []]
            let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
            while out[0].count < frames {
                let want = AVAudioFrameCount(min(4096, frames - out[0].count))
                let status = try engine.renderOffline(want, to: buffer)
                #expect(status == .success)
                for ch in 0..<2 {
                    out[ch] += UnsafeBufferPointer(start: buffer.floatChannelData![ch], count: Int(buffer.frameLength))
                }
            }
            return out
        }
    }

    static func samples(_ buffer: AVAudioPCMBuffer, channel: Int) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength)))
    }

    static func firstDifference(_ a: [Float], _ b: [Float]) -> Int? {
        zip(a.indices, zip(a, b)).first { $0.1.0.bitPattern != $0.1.1.bitPattern }?.0
    }

    @Test(arguments: [TestAudio.flac96k24, TestAudio.alac88k24])
    func consecutiveTracksJoinSampleExactly(_ spec: TestAudio.Spec) throws {
        let a = try TestAudio.write(spec, seconds: 0.3)
        let b = try TestAudio.write(spec, seconds: 0.4)
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let refA = try TestAudio.decodeAll(a), refB = try TestAudio.decodeAll(b)

        let fileA = TrackFile(try AVAudioFile(forReading: a))
        let fileB = TrackFile(try AVAudioFile(forReading: b))
        #expect(fileA.processingFormat == fileB.processingFormat)

        let rig = try Rig(format: fileA.processingFormat)
        rig.scheduler.append(fileA, token: 0)
        rig.scheduler.append(fileB, token: 1)
        try rig.start()
        defer { rig.engine.stop() }

        let total = Int(refA.frameLength + refB.frameLength)
        let out = try rig.render(total)
        for ch in 0..<2 {
            let expected = Self.samples(refA, channel: ch) + Self.samples(refB, channel: ch)
            let diff = Self.firstDifference(out[ch], expected)
            #expect(diff == nil, "channel \(ch) differs at frame \(diff ?? -1) (boundary at \(refA.frameLength))")
        }

        // The render clock is now at the end of B: the scheduler should report track B, at its end.
        let now = try #require(rig.scheduler.currentPosition())
        #expect(now.segment.token == 1)
        #expect(now.frame == fileB.length)
    }

    /// Pull from the same real-time block as the device, without opening a speaker.
    @Test(arguments: [0, 11_025])
    func realtimeFLACContinuesPastStartup(start: Int) async throws {
        try await checkRealtimeFLAC(start: start, repeatedPauses: false)
    }

    @Test func shortResumesDoNotDrainTheBuffer() async throws {
        try await checkRealtimeFLAC(start: 0, repeatedPauses: true)
    }

    private func checkRealtimeFLAC(start: Int, repeatedPauses: Bool) async throws {
        var spec = TestAudio.flac44k16
        if start != 0 { spec.bits = 24 }
        let url = try TestAudio.write(spec, seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try TrackFile.open(url)
        let reference = try TestAudio.decodeAll(url)
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        let format = file.processingFormat
        try engine.enableManualRenderingMode(.realtime, format: format, maximumFrameCount: 4096)
        try Player.connectBitPerfect(node, in: engine, format: format)
        let scheduler = TrackScheduler(node: node)
        if start == 0 {
            scheduler.append(file, token: 0)
        } else {
            // A prepared mix must wait for outgoing chunks still in the pump.
            // Use the original samples so any reordering shows up in the comparison.
            scheduler.append(file, from: AVAudioFramePosition(start), to: 66_150, token: 0)
            let mix = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
            let reader = try AVAudioFile(forReading: url)
            reader.framePosition = 66_150
            try reader.read(into: mix)
            scheduler.append(mix, standingFor: file, from: 66_150, token: 1)
            scheduler.append(file, from: 66_150 + AVAudioFramePosition(mix.frameLength), token: 1, continues: true)
        }
        #expect(!scheduler.pump.isIdle)
        engine.prepare()
        try engine.start()
        defer { engine.stop() }
        let render = engine.manualRenderingBlock
        // Simulate a prepared session left paused longer than the refill interval.
        try await Task.sleep(for: .milliseconds(500))
        try node.startPlayback()
        scheduler.pump.resumePolling()
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        var collected = [[Float](), [Float]()]
        for block in 0..<180 {
            // Each burst is shorter than the initial refill delay. Pause long
            // enough for the pending poll to exit before restarting the node.
            if repeatedPauses, block > 0, block.isMultiple(of: 20) {
                node.pause()
                try await Task.sleep(for: .milliseconds(450))
                try node.startPlayback()
                scheduler.pump.resumePolling()
            }
            let status = render(512, buffer.mutableAudioBufferList, nil)
            try #require(status == .success)
            for channel in 0..<2 {
                collected[channel] += UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: 512)
            }
            // Pull at a real device's cadence so the pump can refill.
            try await Task.sleep(for: .seconds(512 / format.sampleRate))
        }
        for channel in 0..<2 {
            // A real-time player can start one or more I/O cycles after play().
            // Match the reference prefix rather than treating a zero sample as a gap.
            let expected = Array(Self.samples(reference, channel: channel).dropFirst(start))
            let offset = try #require((0..<4096).first { index in
                collected[channel][index...].starts(with: expected.prefix(8))
            })
            #expect(collected[channel].prefix(offset).allSatisfy { $0 == 0 })
            #expect(Self.firstDifference(Array(collected[channel].dropFirst(offset)), expected) == nil)
        }
    }

    @Test func frozenClockRequiresSustainedLackOfProgress() {
        let now = ContinuousClock.now
        var progress = PlaybackProgress()
        func stalled(at frame: AVAudioFramePosition?, now: ContinuousClock.Instant) -> Bool {
            progress.stalled(at: frame, now: now)
        }
        #expect(!stalled(at: nil, now: now))
        #expect(stalled(at: nil, now: now + .seconds(2)))
        #expect(!stalled(at: 512, now: now + .seconds(3)))
        #expect(!stalled(at: 512, now: now + .seconds(4)))
        #expect(stalled(at: 512, now: now + .seconds(5)))
        #expect(!stalled(at: 1024, now: now + .seconds(6)))
    }

    @Test func outputStallRequiresConsecutiveFailedFrames() {
        let health = RenderHealth()
        health.failed(11_024)
        #expect(!health.stalled(at: 44_100))
        health.reset()
        health.failed(1)
        #expect(!health.stalled(at: 44_100))
        health.failed(11_024)
        #expect(health.stalled(at: 44_100))
        #expect(!health.stalled(at: 48_000))
        health.reset()
        #expect(!health.stalled(at: 44_100))
        #expect(!health.stalled(at: 0))
    }

    /// A quick change after resuming a paused session must keep producing actual
    /// samples beyond the first second, even when the render clock looks healthy.
    @Test func quickTrackChangeAndResumeKeepRendering() throws {
        let url = try TestAudio.write(TestAudio.flac44k16, seconds: 4)
        defer { try? FileManager.default.removeItem(at: url) }
        let reference = try TestAudio.decodeAll(url)
        let first = try TrackFile.open(url)
        let rig = try Rig(format: first.processingFormat)
        rig.scheduler.append(first, from: 11_025, token: 0)
        try rig.start()
        defer { rig.engine.stop() }
        _ = try rig.render(22_050)
        rig.scheduler.reset()
        let next = try TrackFile.open(url)
        rig.scheduler.append(next, token: 1)
        try rig.node.startPlayback()
        let before = try rig.render(66_150)
        rig.node.pause()
        try rig.node.startPlayback()
        let after = try rig.render(66_150)
        for channel in 0..<2 {
            let expected = Array(Self.samples(reference, channel: channel).prefix(132_300))
            let actual = before[channel] + after[channel]
            #expect(actual.count == expected.count)
            #expect(Self.firstDifference(actual, expected) == nil)
        }
    }

    @Test func refillPollingBatchesOnlyWhenThereIsHeadroom() {
        #expect(BufferPump.pollDelay(buffered: 1, untilCompletion: .infinity) == 0.25)
        #expect(BufferPump.pollDelay(buffered: 2, untilCompletion: .infinity) == 0.4)
        #expect(BufferPump.pollDelay(buffered: 2, untilCompletion: 0.15) == 0.15)
        #expect(BufferPump.pollDelay(buffered: 0.2, untilCompletion: 0.2) == 0.1)
        #expect(BufferPump.pollDelay(buffered: 1, untilCompletion: 0) == 0.1)
    }

    @Test func checkpointOverridesSavedTimeWithoutReplacingTheQueue() async throws {
        let url = try TestAudio.write(TestAudio.flac44k16, seconds: 4)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = Player()
        source.queue = PlayQueue([url, url], startAt: 1)
        source.setPlayhead(.seconds(1), force: true)
        let session = source.session()
        for (elapsed, expected) in [(2.5, 2.5), (-1, 0), (4, 0)] {
            let restored = Player()
            try await restored.restoreSession(session, elapsed: .seconds(elapsed))
            #expect(restored.queue.currentIndex == 1)
            #expect(restored.exactTime == .seconds(expected))
            #expect(!restored.engine.isRunning)
        }
    }

    @Test func relaunchRestoresPositionWithoutStartingOrReschedulingAudio() async throws {
        let url = try TestAudio.write(TestAudio.flac44k16, seconds: 4)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = Player()
        source.queue = PlayQueue([url, url], startAt: 1)
        source.setPlayhead(.seconds(1), force: true)
        let data = try JSONEncoder().encode(source.session())
        let player = Player()
        try await player.restoreSession(JSONDecoder().decode(Player.Session.self, from: data))
        #expect(player.state == .paused)
        #expect(player.queue.currentIndex == 1)
        #expect(player.exactTime == .seconds(1))
        #expect(!player.engine.isRunning)
        #expect(player.scheduler.segments.isEmpty)
        player.seek(to: .seconds(1.5))
        #expect(player.exactTime == .seconds(1.5))
        #expect(player.scheduler.segments.isEmpty)

        let file = try TrackFile.open(url)
        let start = Player.restoredFrame(player.exactTime, in: file)
        #expect(start == 66_150)
        let rig = try Rig(format: file.processingFormat)
        rig.scheduler.append(file, from: start, token: 1)
        try rig.start()
        defer { rig.engine.stop() }
        let audio = try rig.render(88_200)
        let decoded = try TestAudio.decodeAll(url)
        for channel in 0..<2 {
            let expected = Self.samples(decoded, channel: channel).dropFirst(Int(start)).prefix(88_200)
            #expect(Self.firstDifference(audio[channel], Array(expected)) == nil)
        }
    }

    @Test func seekStartsAtRequestedFrame() throws {
        let url = try TestAudio.write(TestAudio.flac44k16, seconds: 0.5)
        defer { try? FileManager.default.removeItem(at: url) }
        let ref = try TestAudio.decodeAll(url)
        let file = TrackFile(try AVAudioFile(forReading: url))

        let rig = try Rig(format: file.processingFormat)
        let seekFrame: AVAudioFramePosition = 12_345
        rig.scheduler.append(file, from: seekFrame, token: 0)
        try rig.start()
        defer { rig.engine.stop() }

        let out = try rig.render(2_000)
        let expected = Array(Self.samples(ref, channel: 0)[Int(seekFrame)..<Int(seekFrame) + 2_000])
        #expect(Self.firstDifference(out[0], expected) == nil)
        #expect(rig.scheduler.currentPosition()?.frame == seekFrame + 2_000)
    }

    /// Player relies on this to start the next track (or stop) when a queue segment ends.
    @Test func segmentCompletionFiresInManualRenderingMode() async throws {
        let url = try TestAudio.write(TestAudio.flac44k16, seconds: 0.3)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = TrackFile(try AVAudioFile(forReading: url))

        let rig = try Rig(format: file.processingFormat)
        var finished: [Int] = []
        rig.scheduler.onSegmentFinished = { finished.append($0.token) }
        rig.scheduler.append(file, token: 5)
        try rig.start()
        defer { rig.engine.stop() }

        _ = try rig.render(Int(file.length) + 1_024)
        for _ in 0..<50 where finished.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finished == [5])
        #expect(rig.scheduler.segments.isEmpty)

        // A reset cancels without reporting a finish.
        rig.scheduler.append(file, token: 6)
        rig.scheduler.reset()
        try await Task.sleep(for: .milliseconds(100))
        #expect(finished == [5])
    }

    @Test func positionFollowsRenderClockAcrossBoundary() throws {
        let a = try TestAudio.write(TestAudio.flac44k16, seconds: 0.2) // 8820 frames
        let b = try TestAudio.write(TestAudio.flac44k16, seconds: 0.2)
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        let fileA = TrackFile(try AVAudioFile(forReading: a)), fileB = TrackFile(try AVAudioFile(forReading: b))

        let rig = try Rig(format: fileA.processingFormat)
        rig.scheduler.append(fileA, token: 7)
        rig.scheduler.append(fileB, token: 8)
        try rig.start()
        defer { rig.engine.stop() }

        _ = try rig.render(4_000)
        var now = try #require(rig.scheduler.currentPosition())
        #expect(now.segment.token == 7)
        #expect(now.frame == 4_000)
        #expect(rig.scheduler.hasQueuedSegment)

        _ = try rig.render(Int(fileA.length)) // now 4000 frames into B
        now = try #require(rig.scheduler.currentPosition())
        #expect(now.segment.token == 8)
        #expect(now.frame == 4_000)
        #expect(!rig.scheduler.hasQueuedSegment)
    }
}
