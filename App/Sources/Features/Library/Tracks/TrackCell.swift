import AppKit
import MiniAmpKit

/// One cell: a text field, plus the playing bars, artwork, or cloud status when needed.
///
/// Laid out by frame, not Auto Layout: a screenful of constraint-based cells took ~40 ms to
/// create and as long again to solve.
final class TrackCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var cloud: CloudStatusView?
    /// The playing column's bars, made the first time this cell shows the song playing.
    private var bars: PlayingBarsView?
    /// The artwork column's cover, while it loads.
    private var artworkKey: String?
    /// The title of the song playing: in the accent colour, unless the row is selected.
    private var isCurrentTitle = false

    private let column: TrackColumn

    init(column: TrackColumn) {
        self.column = column
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(column.rawValue)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = column.alignment
        label.cell?.truncatesLastVisibleLine = true
        icon.isHidden = true
        icon.imageScaling = .scaleProportionallyDown
        textField = label
        imageView = icon
        addSubview(icon)
        addSubview(label)
        label.font = column.font
        label.textColor = column.textColor
        if column == .cloud {
            let view = CloudStatusView()
            addSubview(view)
            cloud = view
        }
        if column == .artwork {
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.wantsLayer = true
            icon.layer?.cornerRadius = Theme.Radius.small
            icon.layer?.masksToBounds = true
            icon.isHidden = false
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyTitleColour() }
    }

    private func applyTitleColour() {
        guard column == .title else { return }
        label.textColor = isCurrentTitle && backgroundStyle != .emphasized ? .controlAccentColor : column.textColor
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if let cloud {
            cloud.frame = bounds
            return
        }
        if column == .artwork {
            let side = TrackColumn.artworkSide
            icon.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
                                width: side, height: side)
            label.frame = .zero
            return
        }
        if column == .playing {
            let side: CGFloat = 14
            icon.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(),
                                width: side, height: side)
            bars?.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - 12) / 2).rounded(),
                                 width: side, height: 12)
            label.frame = .zero
            return
        }
        let height = label.intrinsicContentSize.height
        let y = ((bounds.height - height) / 2).rounded()
        let x: CGFloat = 2
        label.frame = NSRect(x: x, y: y, width: max(bounds.width - x - 2, 0), height: height)
    }

    func show(_ info: TrackInfo, column: TrackColumn, position: Int?, isCurrent: Bool, isPlaying: Bool, isWaiting: Bool,
              artwork: ArtworkCache?) {
        if let cloud { return cloud.show(info.track, waiting: isWaiting) }
        if column == .artwork { return showArtwork(info.track.artworkKey, from: artwork) }
        if column == .title, isCurrentTitle != isCurrent {
            isCurrentTitle = isCurrent
            label.font = isCurrent ? Theme.Typography.playingTrackTitle : column.font
            applyTitleColour()
        }
        if column == .playing {
            if isCurrent, bars == nil {
                let bars = PlayingBarsView()
                addSubview(bars)
                self.bars = bars
                needsLayout = true
            }
            bars?.isHidden = !isCurrent
            bars?.isPlaying = isCurrent && isPlaying
            toolTip = isCurrent ? (isPlaying ? "Now playing" : "Paused") : nil
            return
        }
        let text = column.text(info, position: position)
        if label.stringValue != text { label.stringValue = text }
    }

    private func showArtwork(_ key: String?, from artwork: ArtworkCache?) {
        guard key != artworkKey || icon.image == nil else { return }
        artworkKey = key
        guard let key, let artwork else {
            icon.image = Self.placeholder
            return
        }
        if let image = ArtworkImages.shared.cached(key, .small) {
            icon.image = image
            return
        }
        icon.image = Self.placeholder
        Task { @MainActor [weak self] in
            let image = await ArtworkImages.shared.image(for: key, size: .small, in: artwork)
            guard let self, self.artworkKey == key else { return }
            self.icon.image = image ?? Self.placeholder
        }
    }

    private static let placeholder: NSImage? = {
        let image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(paletteColors: [.tertiaryLabelColor]))
    }()

}
