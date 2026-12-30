import AppKit
import MiniAmpKit

/// Only materialized table cells request metadata. Never read audio to determine availability.
final class CloudStatusView: NSView {
    private let button = NSButton()
    private let spinner = NSProgressIndicator()
    private var url: URL?
    private var observation: Task<Void, Never>?
    private var waiting = false
    private var evicted = false
    private var requestError: String?
    private var requestID = UUID()

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(download)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(button)
        addSubview(spinner)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        button.frame = bounds
        spinner.frame = NSRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        observe()
    }

    @objc private func visibilityChanged() { observe() }

    override func viewDidHide() {
        super.viewDidHide()
        observation?.cancel()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        observe()
    }

    func show(_ track: Track, waiting: Bool) {
        if url == track.url, evicted == track.isEvicted, self.waiting == waiting { return }
        if url != track.url { requestError = nil }
        url = track.url
        evicted = track.isEvicted
        self.waiting = waiting
        observe()
    }

    private func observe(request: Bool = false) {
        observation?.cancel()
        guard let url, window?.occlusionState.contains(.visible) == true,
              !isHiddenOrHasHiddenAncestor else { return }
        if request || waiting { render(.downloading) }
        else if evicted { render(.remote) }
        else { render(.local) }
        observation = Task { [weak self, evicted] in
            try? await Task.sleep(for: .milliseconds(request ? 800 : 100))
            var remoteDelay = 3
            while !Task.isCancelled {
                guard let status = await CloudFiles.status(at: url, fallbackEvicted: evicted),
                      !Task.isCancelled, self != nil else { return }
                if status == .remote, let error = self?.requestError {
                    self?.render(.failed(error))
                } else {
                    if status == .downloaded || status == .progress(100) { self?.requestError = nil }
                    self?.render(status)
                }
                // The library watcher refreshes local rows after eviction.
                if status == .local || status == .downloaded { return }
                // FSEvents reports completed downloads. Back off for unchanged
                // cloud placeholders, but keep active downloads responsive.
                let delay: Int
                switch status {
                case .remote: delay = self?.waiting == true ? 1 : remoteDelay
                case .failed: delay = remoteDelay
                default: delay = 1
                }
                remoteDelay = delay > 1 ? min(30, remoteDelay * 2) : 3
                try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(250))
            }
        }
    }

    @objc private func download() {
        guard let url else { return }
        requestError = nil
        let id = UUID()
        requestID = id
        CloudFiles.startDownloading(url) { [weak self] message in
            guard self?.url == url, self?.requestID == id else { return }
            self?.requestError = message
            self?.render(.failed(message))
        }
        observe(request: true)
    }

    private func render(_ status: CloudFiles.Status) {
        spinner.stopAnimation(nil)
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        button.isHidden = status == .local
        button.isEnabled = status == .remote
        switch status {
        case .local: toolTip = nil
        case .remote:
            toolTip = "Not downloaded. Click to download."
            button.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: toolTip)
        case .failed(let message):
            button.isEnabled = true
            toolTip = "\(message) Click to retry."
            button.image = NSImage(systemSymbolName: "exclamationmark.icloud", accessibilityDescription: toolTip)
        case .progress(let percent):
            button.isHidden = true
            spinner.isIndeterminate = false
            spinner.isDisplayedWhenStopped = true
            spinner.doubleValue = percent
            toolTip = "Downloading \(Int(percent))%"
            spinner.setAccessibilityLabel(toolTip)
        case .downloading:
            button.isHidden = true
            spinner.startAnimation(nil)
            toolTip = waiting ? "Downloading. Plays when ready." : "Downloading"
            spinner.setAccessibilityLabel(toolTip)
        case .downloaded:
            toolTip = "Downloaded"
            button.image = NSImage(systemSymbolName: "checkmark.icloud", accessibilityDescription: toolTip)
        }
        button.setAccessibilityLabel(toolTip)
    }
}
