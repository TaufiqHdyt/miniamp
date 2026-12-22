import AVFoundation
import Observation
import os

/// Queue playback with two signal paths.
///
/// - Bit-perfect (the default): player node → output node, no mixer, nothing else attached.
/// - DSP mode: player node → EQ unit → output node. The one unit does the EQ bands and, as its
///   global gain, ReplayGain and the preamps. Turning DSP mode off detaches it again.
///
/// Tracks with the same processing format play back to back on one node (gapless). A format
/// change between tracks stops the engine, reconfigures the device, and starts again.
@MainActor
@Observable
public final class Player {
    public enum State: Sendable { case stopped, preparing, playing, paused }

    public internal(set) var state: State = .stopped {
        didSet { if state == .playing { recordQueueItem() } }
    }
    /// Most recent first. Item IDs distinguish two occurrences of the same file.
    public private(set) var queueHistory: [Int] = []
    private var edits: [PlayQueue<URL>] = []

    private func recordQueueItem() {
        guard let item = queue.currentIndex, queueHistory.first != item else { return }
        queueHistory.insert(item, at: 0)
        if queueHistory.count > 101 { queueHistory.removeLast() }
    }

    private func rememberEdit() {
        edits.append(queue)
        if edits.count > 10 { edits.removeFirst() }
    }

    public var canUndoQueueEdit: Bool {
        guard let current = queue.currentIndex, let previous = edits.last else { return false }
        return previous.order.contains(current)
    }

    public func undoQueueEdit() async {
        guard canUndoQueueEdit, let previous = edits.popLast() else { return }
        queue.restoreOrder(from: previous, preserving: autoplayItems)
        await queueChanged()
    }

    public internal(set) var queue = PlayQueue<URL>()
    public internal(set) var signalPath: SignalPath? {
        didSet { if let path = signalPath, path.appVolume != appVolume { signalPath?.appVolume = appVolume } }
    }
    /// Set when the device couldn't be configured for the file; playback continues regardless.
    public internal(set) var deviceWarning: String?
    /// The playhead for display: it changes when the whole second does (and on seek, start,
    /// and stop), not on every tick, since each change re-lays out the views that show it.
    /// Read `currentTime` for the exact value.
    public private(set) var position: Duration = .zero
    /// The exact playhead, updated on every tick. Not observable.
    public var currentTime: Duration { playhead }
    /// The playhead now, read from the render clock rather than the last tick (ticks are a
    /// second apart). For things that follow playback closely, like synced lyrics.
    public var exactTime: Duration {
        guard let file = currentFile else { return playhead }
        return Self.time(currentFrame(), file)
    }
    /// Set false while nothing shows the position (window hidden or covered): `position` then
    /// stops changing, so nothing re-renders. Setting it true brings `position` up to date.
    public var updatesPosition = true {
        didSet { if updatesPosition != oldValue { publishPosition(force: true) } }
    }
    public internal(set) var duration: Duration = .zero
    /// Goes up by one on every seek, so observers that only sync the playhead now and then
    /// (Control Center) know when it jumped.
    public private(set) var seekCount = 0
    /// Goes up by one each time a track begins from its start (a new track, gapless or not, or
    /// the same one again on repeat). Restarting mid-track after a device change doesn't count.
    public internal(set) var trackStarts = 0
    /// The device playback goes to (or would go to, when stopped).
    public internal(set) var outputDevice: AudioDevice?
    public private(set) var availableDevices: [AudioDevice] = []
    /// The output device's own volume, 0...1; nil when it has no volume control.
    public private(set) var volume: Float?

    /// miniamp's own volume, 0...1, as in Apple Music: separate from the device's (`volume`),
    /// which other apps share. Below 1 the samples are scaled down before they reach the
    /// device, so playback isn't bit-perfect; at 1 they're untouched. Changes apply at once,
    /// ramped over one I/O buffer.
    public var appVolume: Float = 1 {
        didSet {
            // (Setting it here doesn't call didSet again, so this goes on with the clamped value.)
            if !(0...1).contains(appVolume) { appVolume = appVolume.isNaN ? 1 : min(max(appVolume, 0), 1) }
            guard oldValue != appVolume else { return }
            // DoP frames carry DSD bits; scaling them would make noise of them.
            if currentFile?.kind != .dop { output?.setGain(Self.gain(forVolume: appVolume)) }
            signalPath?.appVolume = appVolume
        }
    }

    /// The gain for a volume slider position: a cubic taper, close to how loudness is heard
    /// (75% is about -7.5 dB, 50% about -18 dB, 25% about -36 dB).
    public nonisolated static func gain(forVolume volume: Float) -> Float {
        volume >= 1 ? 1 : max(volume, 0) * max(volume, 0) * max(volume, 0)
    }

    /// The device to play to, by UID. Nil follows the system default output.
    public var preferredDeviceUID: String? {
        didSet { if oldValue != preferredDeviceUID { Task { await reconcileOutput("preferred device changed") } } }
    }

    /// Exclusive access to the output device while playing.
    public var hogMode = false {
        didSet { if oldValue != hogMode { Task { await restartInPlace("hog mode \(hogMode ? "on" : "off")") } } }
    }

    public var repeatMode: PlayQueue<URL>.Repeat {
        get { queue.repeatMode }
        set {
            queue.repeatMode = newValue
            Task { await queueChanged() }
        }
    }

    public var isShuffled: Bool { queue.isShuffled }

    /// Queue items (by index in `queue.items`) that autoplay added when the queue ran out, as
    /// opposed to songs chosen. Up Next shows them apart, and songs added with Play Last go
    /// before them.
    public private(set) var autoplayItems: Set<Int> = []

    /// Send DSD to the device as DoP (DSD over PCM), for DACs that play it. Takes effect in
    /// bit-perfect mode on devices that can run at the DoP rate; elsewhere, and with this off,
    /// DSD is converted to PCM. Off by default: a DAC that doesn't know DoP plays it as noise.
    public var sendsDSDAsDoP = false {
        didSet {
            if oldValue != sendsDSDAsDoP, currentFile?.isDSD == true {
                Task { await restartInPlace("DoP \(sendsDSDAsDoP ? "on" : "off")") }
            }
        }
    }

    /// Stop when the current track ends instead of going on (the sleep timer's "end of song").
    /// The next track is then cued, paused at its start. Resets itself once it has acted.
    public var stopsAfterCurrentTrack = false {
        didSet { if oldValue != stopsAfterCurrentTrack { Task { await queueChanged() } } }
    }
    /// Called when playback stopped because of `stopsAfterCurrentTrack`.
    @ObservationIgnored public var onStoppedAfterTrack: (@MainActor () -> Void)?

    // MARK: DSP settings

    /// DSP mode (EQ and ReplayGain) instead of bit-perfect. Switching restarts playback where it is.
    public var dspMode = false {
        didSet { if oldValue != dspMode { Task { await restartInPlace("DSP mode \(dspMode ? "on" : "off")") } } }
    }
    /// Applies live, in DSP mode only.
    public var equalizer = Equalizer() {
        didSet { if oldValue != equalizer { applyDSP() } }
    }
    public var replayGainMode: ReplayGain.Mode = .off {
        didSet { if oldValue != replayGainMode { applyDSP() } }
    }
    /// dB added to ReplayGain's gain (only while ReplayGain is on).
    public var replayGainPreamp: Double = 0 {
        didSet { if oldValue != replayGainPreamp { applyDSP() } }
    }
    /// Keeps ReplayGain from raising a track past its peak.
    public var preventsClipping = true {
        didSet { if oldValue != preventsClipping { applyDSP() } }
    }
    /// Crossfade into the next track over this many seconds, in DSP mode; 0 is off (gapless).
    /// Applies from the next track scheduled.
    public var crossfadeDuration: Double = 0 {
        didSet {
            if !(0...Self.maximumCrossfade).contains(crossfadeDuration) {
                crossfadeDuration = min(max(crossfadeDuration.isNaN ? 0 : crossfadeDuration, 0), Self.maximumCrossfade)
            }
            if oldValue != crossfadeDuration { applyDSP() }
        }
    }
    /// Start the fade on a beat and bring the next track in on its first (see Crossfade).
    public var crossfadeMatchesBeats = true
    /// Whether to crossfade from one track to the next; nil crossfades every pair. (The app
    /// uses it to keep an album's tracks gapless.)
    @ObservationIgnored public var shouldCrossfade: (@MainActor (URL, URL) -> Bool)?
    public static let maximumCrossfade = 12.0

    /// The ReplayGain for a file, from the library. Called on the main actor as each track starts.
    @ObservationIgnored public var replayGainLookup: (@MainActor (URL) -> ReplayGain?)?

    // Members without `private` are used by the engine setup in Player+Engine.swift.

    /// Renders on demand (manual rendering mode): decoding, scheduling, and any resampling.
    @ObservationIgnored let engine = AVAudioEngine()
    @ObservationIgnored let node = AVAudioPlayerNode()
    /// DSP mode's EQ and gain. Attached to the engine only in DSP mode.
    @ObservationIgnored let eq = AVAudioUnitEQ(numberOfBands: Equalizer.frequencies.count)
    /// Whether the graph was last connected through `eq`.
    @ObservationIgnored var graphHasDSP = false
    /// The current track's ReplayGain, looked up when it started.
    @ObservationIgnored var currentReplayGain: ReplayGain?
    /// The hardware output, owned by us and bound to one device. Nil only if Core Audio
    /// can't create an output unit at all.
    @ObservationIgnored let output = try? HALOutput()

    /// What's going out, for a visualizer (see SampleTap). Nil without an output.
    public var visualizerTap: SampleTap? { output?.tap }
    /// The device rate playback was set up for; a different rate means someone else changed it.
    @ObservationIgnored var expectedDeviceRate: Double = 0
    @ObservationIgnored var activeDeviceWatcher: Task<Void, Never>?
    @ObservationIgnored let scheduler: TrackScheduler
    /// Bumped on every start/stop so superseded requests are ignored.
    @ObservationIgnored var generation = 0
    /// Counts start requests, for readable traces: "[3] open …" … "[3] stop".
    @ObservationIgnored var playID = 0
    @ObservationIgnored private var recoveredPlayID: Int?
    @ObservationIgnored var currentFile: TrackFile?
    /// Node start time of the segment that's currently playing.
    @ObservationIgnored var currentNodeStart: AVAudioFramePosition = 0
    /// The end of the current track, held back from the node while a crossfade into the next
    /// one is worked out. Nil once it's scheduled, or when crossfade doesn't apply.
    @ObservationIgnored var reservedTail: ReservedTail?
    /// The same for the track scheduled next; it becomes `reservedTail` when that track starts.
    @ObservationIgnored var nextReservedTail: ReservedTail?
    /// Reading and mixing the crossfade, off the main actor.
    @ObservationIgnored var crossfadeTask: Task<Void, Never>?
    /// Item index scheduled after the current one, if any.
    @ObservationIgnored var preloadedItem: Int?
    @ObservationIgnored var preloadAttempted = false
    /// Last position seen while rendering; used when the engine has already stopped.
    @ObservationIgnored var lastKnownFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var playhead: Duration = .zero
    @ObservationIgnored private var scopedURLs: [URL] = []
    @ObservationIgnored private var scopedFolder: URL?
    @ObservationIgnored var ticker: Task<Void, Never>?
    @ObservationIgnored private var deviceWatcher: Task<Void, Never>?
    @ObservationIgnored private var volumeWatcher: Task<Void, Never>?
    @ObservationIgnored private var volumeDevice: AudioDevice?
    /// Name of `outputDevice`, kept because it can't be read once the device is unplugged.
    @ObservationIgnored var outputDeviceName = ""

    /// How long before a track ends the next one is opened and scheduled.
    static let preloadLead: Duration = .seconds(5)
    /// "Previous" restarts the current track when it's past this point.
    static let restartThreshold: Duration = .seconds(3)
    /// Time for rendered audio to leave the hardware (I/O buffer plus device latency, with margin).
    static let drainTime: Duration = .milliseconds(100)

    static let log = Logger(subsystem: "dev.miniamp", category: "player")

    public init() {
        engine.attach(node)
        scheduler = TrackScheduler(node: node)
        scheduler.onSegmentFinished = { [weak self] segment in self?.segmentFinished(segment) }

        deviceWatcher = Task { [weak self] in
            for await _ in AudioSystem.deviceChanges() {
                // Plugging and unplugging produce a burst of notifications; let it settle.
                try? await Task.sleep(for: .milliseconds(300))
                await self?.reconcileOutput("devices changed")
            }
        }
        availableDevices = (try? AudioSystem.outputDevices()) ?? []
        if let device = try? resolveDevice() {
            outputDevice = device
            watchVolume(device)
        }
    }

    // MARK: - Queue

    /// Output render callbacks served so far. Diagnostics only.
    public nonisolated static var renderCallCount: Int { HALOutput.renderCalls.load(ordering: .relaxed) }
    /// Diagnostics (miniampctl leaktest): count renders that delivered audio to a device other
    /// than the one playback is bound to. Costs a property read per render, so it's off by default.
    public nonisolated static var verifiesOutputDevice: Bool {
        get { HALOutput.verifyDeviceOnRender.load(ordering: .relaxed) }
        set { HALOutput.verifyDeviceOnRender.store(newValue, ordering: .relaxed) }
    }
    public nonisolated static var misdirectedRenderCount: Int { HALOutput.misdirectedRenders.load(ordering: .relaxed) }

    public func play(_ url: URL) async throws {
        try await setQueue([url])
    }

    /// Replaces the queue and starts playing at `index`.
    public func setQueue(_ urls: [URL], startAt index: Int = 0, accessFolder: URL? = nil) async throws {
        let newScope = accessFolder.flatMap { $0.startAccessingSecurityScopedResource() ? $0 : nil }
        releaseAccess()
        scopedFolder = newScope
        // Files from the open panel need this in the sandbox; plain paths return false and
        // are readable anyway. Access is held for as long as the URLs are queued.
        scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }

        let repeatMode = queue.repeatMode
        let shuffle = queue.isShuffled
        edits.removeAll()
        queueHistory.removeAll()
        queue = PlayQueue(urls, startAt: index)
        autoplayItems = []
        queue.repeatMode = repeatMode
        if shuffle { queue.setShuffle(true) }

        guard let position = queue.position else { return stop() }
        try await start(position: position, frame: 0, autoplay: true)
    }

    public struct Session: Codable, Sendable {
        fileprivate let queue: PlayQueue<URL>
        fileprivate let elapsed: Duration
        fileprivate let autoplayItems: Set<Int>
        fileprivate let bookmarks: [URL: Data]
        fileprivate let folderBookmark: Data?
    }

    /// Saves the exact order and the underlying unshuffled order, including duplicate entries.
    public func session() -> Session {
        var bookmarks: [URL: Data] = [:]
        let active = Set(queue.order.map { queue.items[$0] })
        for url in scopedURLs where active.contains(url) && bookmarks[url] == nil {
            bookmarks[url] = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                   includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        let folderBookmark = scopedFolder.flatMap {
            try? $0.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                 includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        return Session(queue: queue, elapsed: max(exactTime, .zero),
                       autoplayItems: autoplayItems.intersection(queue.order), bookmarks: bookmarks, folderBookmark: folderBookmark)
    }

    /// Reopens the last track paused. Folder grants must have been reopened by the library first.
    public func restoreSession(_ session: Session, elapsed: Duration? = nil) async throws {
        guard queue.isEmpty, state == .stopped else { return }
        let resolved = session.bookmarks.compactMapValues { data in
            var stale = false
            return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                            relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        if let data = session.folderBookmark {
            var stale = false
            if let folder = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
               folder.startAccessingSecurityScopedResource() {
                scopedFolder = folder
            }
        }
        scopedURLs = resolved.values.filter { $0.startAccessingSecurityScopedResource() }
        var restored = session.queue
        restored.replaceItems(restored.items.map { resolved[$0] ?? $0 })
        autoplayItems = session.autoplayItems.intersection(restored.order)
        edits.removeAll()
        queueHistory.removeAll()
        queue = restored
        guard let url = queue.current else { return }
        // A restored queue has no live graph. Don't configure the device, start
        // the engine or schedule a segment until the user actually presses Play.
        let file = try TrackFile.open(url)
        duration = Self.time(file.length, file)
        let position = elapsed ?? session.elapsed
        setPlayhead(position >= duration ? .zero : max(.zero, position), force: true)
        state = .paused
    }

    public func setShuffle(_ on: Bool) {
        if on != queue.isShuffled { edits.removeAll() }
        queue.setShuffle(on)
        Task { await queueChanged() }
    }

    public func next() async throws {
        guard let position = queue.upcoming(automatic: false) else { return }
        try await start(position: position, frame: 0, autoplay: state != .paused)
    }

    /// Restarts the current track if it's past the first few seconds, otherwise goes back one.
    public func previous() async throws {
        if playhead > Self.restartThreshold || !queue.goBack() {
            seek(to: .zero)
            return
        }
        guard let position = queue.position else { return }
        try await start(position: position, frame: 0, autoplay: state != .paused)
    }

    /// Adds songs right after the one playing (`next`) or at the end of the queue: before
    /// what autoplay added, unless they're `autoplay`'s own. With nothing queued, plays them.
    public func enqueue(_ urls: [URL], next: Bool, autoplay: Bool = false) async throws {
        guard !urls.isEmpty else { return }
        guard queue.position != nil else { return try await setQueue(urls) }
        scopedURLs += urls.filter { $0.startAccessingSecurityScopedResource() }
        if !autoplay { rememberEdit() }
        let added = queue.insert(urls, next: next, before: autoplay ? [] : autoplayItems)
        if autoplay { autoplayItems.formUnion(added) }
        await queueChanged()
    }

    /// Takes the songs chosen for Up Next out of it, leaving the song playing and what
    /// autoplay added.
    public func clearUpNext() async {
        guard let position = queue.position else { return }
        let chosen = Set(queue.order[(position + 1)...].filter { !autoplayItems.contains($0) })
        guard !chosen.isEmpty else { return }
        rememberEdit()
        queue.removeUpcoming(chosen)
        await queueChanged()
    }

    /// Takes what autoplay added out of Up Next. The song playing stays.
    public func clearAutoplay() async {
        guard let position = queue.position,
              queue.order.dropFirst(position + 1).contains(where: autoplayItems.contains) else { return }
        rememberEdit()
        queue.removeUpcoming(autoplayItems)
        await queueChanged()
    }

    /// Takes a song out of Up Next, by its order position. Not the one playing.
    public func removeFromQueue(atPosition p: Int) async {
        guard queue.order.indices.contains(p), p > (queue.position ?? -1) else { return }
        rememberEdit()
        queue.remove(atPosition: p)
        await queueChanged()
    }

    /// Moves songs in Up Next (order positions after the current one) to before position `to`.
    public func moveInQueue(fromPositions from: [Int], toPosition to: Int) async {
        guard from.contains(where: { $0 > (queue.position ?? -1) && queue.order.indices.contains($0) }) else { return }
        rememberEdit()
        queue.move(fromPositions: from, toPosition: to)
        await queueChanged()
    }

    /// Moves a song in Up Next to play after the current one.
    public func playNext(fromPosition p: Int) async {
        guard queue.order.indices.contains(p), p > (queue.position ?? -1) + 1 else { return }
        rememberEdit()
        queue.moveToNext(fromPosition: p)
        await queueChanged()
    }

    public func jump(toItem index: Int) async throws {
        guard let position = queue.order.firstIndex(of: index) else { return }
        try await start(position: position, frame: 0, autoplay: true)
    }

    // MARK: - Transport

    public func togglePlayPause() async throws {
        switch state {
        case .playing: pause()
        case .paused: try await resume()
        case .stopped:
            if let position = queue.position { try await start(position: position, frame: 0, autoplay: true) }
        case .preparing: break
        }
    }

    public func pause() {
        guard state == .playing else { return }
        lastKnownFrame = currentFrame()
        output?.stop()
        node.pause()
        ticker?.cancel()
        state = .paused
        if let file = currentFile { setPlayhead(Self.time(lastKnownFrame, file), force: true) }
        Self.log.debug("[\(self.playID)] pause at \(self.playhead.formatted(), privacy: .public)")
    }

    public func resume() async throws {
        guard state == .paused else { return }
        if currentFile == nil, let position = queue.position {
            try await start(position: position, frame: 0, autoplay: true, restoredTime: playhead)
            return
        }
        try resumePreparedOutput()
    }

    private func resumePreparedOutput() throws {
        guard state == .paused, let output else { return }
        try startOutput(output)
        state = .playing
        startTicker()
        Self.log.debug("[\(self.playID)] resume")
    }

    public func stop() {
        if state != .stopped { Self.log.debug("[\(self.playID)] stop") }
        generation += 1
        ticker?.cancel()
        activeDeviceWatcher?.cancel()
        output?.stop()
        resetScheduling()
        engine.stop()
        releaseHogMode(outputDevice)
        currentFile = nil
        preloadedItem = nil
        lastKnownFrame = 0
        setPlayhead(.zero, force: true)
        state = .stopped
    }

    /// Moves the playhead within the current track. Works while playing or paused.
    public func seek(to time: Duration) {
        if state == .paused, currentFile == nil {
            setPlayhead(min(max(time, .zero), duration), force: true)
            seekCount += 1
            return
        }
        guard state == .playing || state == .paused, let file = currentFile, let item = queue.currentIndex else {
            return
        }
        let frame = min(max(Self.frames(time, file), 0), max(file.length - 1, 0))
        output?.hold()
        defer { output?.release() }
        resetScheduling()
        reservedTail = scheduleTrack(file, from: frame, item: item)
        currentNodeStart = 0
        preloadedItem = nil
        preloadAttempted = false
        lastKnownFrame = frame
        setPlayhead(Self.time(frame, file), force: true)
        seekCount += 1
        if state == .playing {
            do {
                try node.startPlayback()
                scheduler.pump.resumePolling()
            } catch { Self.log.error("seek: \(error, privacy: .public)") }
        }
        Self.log.debug("[\(self.playID)] seek to \(self.playhead.formatted(), privacy: .public)")
    }

    // MARK: - Output

    public func setVolume(_ value: Float) {
        guard let device = outputDevice else { return }
        do {
            try device.setVolume(value)
        } catch {
            Self.log.error("volume: \(error, privacy: .public)")
        }
        volume = device.volume()
    }

    func resolveDevice() throws -> AudioDevice {
        if let uid = preferredDeviceUID, let device = AudioSystem.device(uid: uid) { return device }
        // Hogging a device makes macOS move the default output elsewhere. That change is ours,
        // so following it would hop to the other device, hog it, and bounce back forever.
        if let active = outputDevice, active.hogModeOwner() == getpid(), active.isAlive { return active }
        return try AudioDevice.defaultOutput()
    }

    func watchVolume(_ device: AudioDevice) {
        volume = device.volume()
        guard device != volumeDevice else { return }
        volumeDevice = device
        volumeWatcher?.cancel()
        volumeWatcher = Task { [weak self] in
            for await _ in device.volumeChanges() {
                guard let self, self.volumeDevice == device else { return }
                self.volume = device.volume()
            }
        }
    }

    /// Watches the device we're playing to for removal or a rate change made elsewhere.
    func watchActiveDevice(_ device: AudioDevice) {
        activeDeviceWatcher?.cancel()
        activeDeviceWatcher = Task { [weak self] in
            let changes = HAL.changes(device.id, [
                .init(kAudioDevicePropertyDeviceIsAlive),
                .init(kAudioDevicePropertyNominalSampleRate),
            ])
            for await _ in changes {
                guard !Task.isCancelled else { return }
                // Separate task: reconciling restarts playback, which cancels this watcher,
                // and that cancellation mustn't reach the restart itself.
                Task { await self?.reconcileOutput("output device changed") }
            }
        }
    }

    /// Brings playback in line with the devices that exist now.
    ///
    /// - The active device disappeared (headphones unplugged): pause, and move to the new
    ///   device paused. Audio never jumps to the speakers on its own.
    /// - Another device should be used (default changed, or the preferred one came back):
    ///   move there, keeping play/pause state.
    /// - Same device, but the engine stopped (rate changed by another app): rebuild in place.
    private func reconcileOutput(_ reason: String) async {
        availableDevices = (try? AudioSystem.outputDevices()) ?? []
        let target = try? resolveDevice()

        guard currentFile != nil, state == .playing || state == .paused, let active = outputDevice else {
            if state != .preparing, let target {
                outputDevice = target
                watchVolume(target)
            }
            return
        }
        let wasPlaying = state == .playing
        let frame = currentFrame()

        if !active.isAlive {
            Self.log.notice("\(reason, privacy: .public): \(self.outputDeviceName, privacy: .public) is gone; pausing")
            try? await restart(at: frame, autoplay: false)
        } else if let target, target != active {
            Self.log.notice("\(reason, privacy: .public): moving to \(target.name, privacy: .public)")
            try? await restart(at: frame, autoplay: wasPlaying)
        } else if let rate = try? active.nominalSampleRate(), !FormatSelection.sameRate(rate, expectedDeviceRate) {
            Self.log.notice("\(reason, privacy: .public): another app set \(active.name, privacy: .public) to \(rate) Hz; following it")
            try? await restart(at: frame, autoplay: wasPlaying, keepDeviceRate: true)
        }
    }

    // MARK: - DSP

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

    private func restartInPlace(_ reason: String) async {
        guard currentFile != nil, state == .playing || state == .paused else { return }
        Self.log.debug("\(reason, privacy: .public): restarting at current position")
        try? await restart(at: currentFrame(), autoplay: state == .playing)
    }

    private func restart(at frame: AVAudioFramePosition, autoplay: Bool, keepDeviceRate: Bool = false) async throws {
        guard let position = queue.position else { return }
        try await start(position: position, frame: frame, autoplay: autoplay, keepDeviceRate: keepDeviceRate)
    }

    /// Ticks once a second, just after the playhead reaches each whole second: that's when
    /// the displayed time changes, and a second is plenty for preloading the next track five
    /// seconds ahead. (It ticked every 250 ms, four wakeups a second, for the same display.)
    func startTicker() {
        scheduler.pump.resumePolling()
        ticker?.cancel()
        ticker = Task { [weak self] in
            var progress = PlaybackProgress()
            while !Task.isCancelled {
                guard let delay = self?.tickAndDelay(&progress) else { return }
                try? await Task.sleep(for: delay, tolerance: .milliseconds(50))
            }
        }
    }

    private func tickAndDelay(_ progress: inout PlaybackProgress) -> Duration {
        tick(clockStalled: progress.stalled(at: scheduler.playedFrames))
        let attoseconds = playhead.components.attoseconds
        let toNextSecond = Duration.seconds(1) - .nanoseconds(attoseconds / 1_000_000_000)
        // A little past the boundary, so the next tick lands on the new second.
        return max(toNextSecond + .milliseconds(20), .milliseconds(100))
    }

    /// Updates the position and opens the next track when the current one is nearly over.
    private func tick(clockStalled: Bool) {
        guard state == .playing else { return }
        // Recover the same way as a manual pause/resume. Never follow a disconnected
        // device to another output, or retry indefinitely on a broken audio graph.
        if let output, clockStalled || output.health.stalled(at: output.tap.sampleRate),
           let device = outputDevice, output.currentDevice == device.id, device.isAlive {
            pause()
            guard recoveredPlayID != playID else {
                deviceWarning = "Audio rendering stopped. Check Audio Output and resume playback."
                return
            }
            recoveredPlayID = playID
            Self.log.notice("[\(self.playID)] playback stalled (clock stalled: \(clockStalled)), restarting output")
            do { try resumePreparedOutput() } catch {
                deviceWarning = "Couldn’t restart audio output. \(error.localizedDescription)"
            }
            return
        }
        guard let (segment, frame) = scheduler.currentPosition() else { return }
        if segment.nodeStart > currentNodeStart {
            // The render clock is past a gapless boundary; the completion callback may lag.
            advance(to: segment)
        }
        guard let file = currentFile else { return }
        lastKnownFrame = frame
        setPlayhead(Self.time(frame, file))

        if let tail = reservedTail {
            let left = Double(tail.start - frame) / file.sampleRate
            if crossfadeTask == nil, !preloadAttempted, left <= Self.preloadLead.seconds {
                preloadAttempted = true
                prepareTransition(from: tail)
            } else if crossfadeTask != nil, left <= Self.crossfadeDeadline {
                Self.log.notice("[\(self.playID)] crossfade not ready in time; joining gaplessly")
                crossfadeTask?.cancel()
                crossfadeTask = nil
                scheduleRest(of: tail)
                preloadNext(after: file)
            }
        } else if !preloadAttempted, duration - playhead <= Self.preloadLead {
            preloadNext(after: file)
        }
    }

    func setPlayhead(_ time: Duration, force: Bool = false) {
        playhead = time
        publishPosition(force: force)
    }

    /// Copies the playhead to `position` when the displayed second changes (or when forced).
    private func publishPosition(force: Bool = false) {
        guard updatesPosition else { return }
        if force || Self.wholeSeconds(playhead) != Self.wholeSeconds(position) {
            position = playhead
        }
    }

    static func wholeSeconds(_ time: Duration) -> Int64 { time.components.seconds }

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
    private func advance(to segment: TrackScheduler.Segment) {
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

    private func segmentFinished(_ segment: TrackScheduler.Segment) {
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

    /// Shuffle, repeat or Up Next changed: if the wrong track is already scheduled next, reschedule.
    private func queueChanged() async {
        if crossfadeTask != nil {
            // Worked out for the old next track; do it again for the new one.
            crossfadeTask?.cancel()
            crossfadeTask = nil
            preloadAttempted = false
        }
        let upcoming = stopsAfterCurrentTrack ? nil : queue.upcoming(automatic: true).map { queue.order[$0] }
        if preloadedItem != nil, preloadedItem != upcoming {
            Self.log.debug("[\(self.playID)] queue changed; rescheduling")
            seek(to: playhead)
        } else if preloadedItem == nil {
            preloadAttempted = false
        }
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard state == .playing, let (segment, frame) = scheduler.currentPosition(),
              segment.nodeStart == currentNodeStart else { return lastKnownFrame }
        return frame
    }

    func releaseHogMode(_ device: AudioDevice?) {
        guard let device, device.hogModeOwner() == getpid() else { return }
        do {
            try device.setHogMode(false)
            Self.log.debug("hog mode released on \(device.name, privacy: .public); owner now \(device.hogModeOwner().map(String.init) ?? "none", privacy: .public)")
        } catch {
            Self.log.error("can't release hog mode on \(device.name, privacy: .public): \(error, privacy: .public)")
        }
    }

    private func releaseAccess() {
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs = []
        scopedFolder?.stopAccessingSecurityScopedResource()
        scopedFolder = nil
    }
}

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
