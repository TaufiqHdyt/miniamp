import AVFoundation
import os

extension Player {
    func preloadNext(after file: TrackFile) {
        preloadAttempted = true
        guard !stopsAfterCurrentTrack else { return }
        guard let next = queue.upcoming(automatic: true) else { return }
        let item = queue.order[next]
        let url = queue.items[item]
        do {
            guard let device = outputDevice else { return }
            let nextFile = try openTrack(url, device: device)
            guard nextFile.canFollow(file) else {
                Self.log.debug("[\(self.playID)] next is \(nextFile.processingFormat, privacy: .public) (\(String(describing: nextFile.kind), privacy: .public)); a different format, so not gapless")
                return
            }
            nextReservedTail = scheduleTrack(nextFile, from: 0, item: item)
            preloadedItem = item
            Self.log.debug("[\(self.playID)] scheduled \(url.lastPathComponent, privacy: .public) gaplessly")
        } catch {
            Self.log.error("[\(self.playID)] can't open next \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// The preloaded segment has started: make it current without touching the engine.
    func advance(to segment: TrackScheduler.Segment) {
        guard segment.nodeStart > currentNodeStart else { return }
        currentNodeStart = segment.nodeStart
        // The rest of the track that's playing (after its held-back end, or a crossfade).
        if segment.continues, segment.token == queue.currentIndex, segment.file === currentFile { return }
        queue.jump(toItem: segment.token)
        recordQueueItem()
        currentFile = segment.file
        preloadedItem = nil
        preloadAttempted = false
        duration = Self.time(segment.file.length, segment.file)
        // The new track has only just started. Without this the playhead keeps the old
        // track's end until the next tick, and anything that reads it now (Control Center)
        // gets that. A tick that got here first sets the exact frame right after.
        // A crossfade can bring a track in past its start (its leading silence skipped).
        lastKnownFrame = segment.startFrame
        setPlayhead(Self.time(segment.startFrame, segment.file), force: true)
        reservedTail = nextReservedTail
        nextReservedTail = nil
        trackStarts += 1
        if let device = outputDevice {
            signalPath = SignalPath(file: segment.file, url: queue.items[segment.token], device: device, engine: engine)
        }
        playID += 1
        trackChanged(to: queue.items[segment.token])
        Self.log.info("[\(self.playID)] → \(self.queue.items[segment.token].lastPathComponent, privacy: .public), without stopping")
    }

    func segmentFinished(_ segment: TrackScheduler.Segment) {
        if let next = scheduler.segments.first {
            advance(to: next)
            return
        }
        // The track's held-back end never got scheduled (the main actor was held up for
        // seconds): pick it up from there.
        if let tail = reservedTail, segment.file === tail.file, state == .playing {
            Self.log.notice("[\(self.playID)] the end of the track wasn't scheduled in time; resuming there")
            seek(to: Self.time(tail.start, tail.file))
            return
        }
        guard state == .playing, segment.nodeStart >= currentNodeStart else { return }
        Self.log.debug("[\(self.playID)] finished playing")
        let gen = generation
        Task {
            // The last frames are rendered but still in the hardware's buffers; let them out
            // before the output is stopped or switched.
            try? await Task.sleep(for: Self.drainTime)
            guard gen == generation else { return }
            await trackEnded()
        }
    }

    /// Nothing was scheduled after the track that just ended: start the next one from scratch
    /// (it has a different format) or stop at the end of the queue.
    private func trackEnded() async {
        if stopsAfterCurrentTrack {
            stopsAfterCurrentTrack = false
            Self.log.debug("[\(self.playID)] stopping after the track, as asked")
            if let next = queue.upcoming(automatic: false), next != queue.position {
                do { try await start(position: next, frame: 0, autoplay: false) } catch { stop() }
            } else {
                stop()
            }
            onStoppedAfterTrack?()
            return
        }
        guard let next = queue.upcoming(automatic: true) else {
            stop()
            return
        }
        do {
            try await start(position: next, frame: 0, autoplay: true)
        } catch {
            Self.log.error("can't continue: \(error, privacy: .public)")
        }
    }
}
