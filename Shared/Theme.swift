import SwiftUI

/// Design tokens shared by the app and the Now Playing widget.
enum Theme {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let inset: CGFloat = 16
        static let l: CGFloat = 20
        static let page: CGFloat = 24
        static let xl: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 4
        static let medium: CGFloat = 8
        static let large: CGFloat = 12
    }

    enum Typography {
        static let itemTitle = Font.callout.weight(.semibold)
        static let sectionTitle = Font.title2.weight(.semibold)
        static let pageTitle = Font.system(size: 36, weight: .bold)
        static let pageTitleTracking: CGFloat = -0.8
        static let timecode = Font.caption.monospacedDigit()
        static let playbackFormat = Font.system(size: 11, weight: .medium).monospacedDigit()
        static let controlIcon = Font.system(size: 14, weight: .medium)
        static let transportIcon = Font.title2
        static let fullLyrics = Font.system(size: 30, weight: .bold)

        @MainActor static let track = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        @MainActor static let trackTitle = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        @MainActor static let playingTrackTitle = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        @MainActor static let trackNumber = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        @MainActor static let trackFormat = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    }

    enum Palette {
        static let window = Color(nsColor: .windowBackgroundColor)
        static let field = Color(nsColor: .controlBackgroundColor)
        static let editor = Color(nsColor: .textBackgroundColor)

        static let success = Color.green
        static let warning = Color.orange
        static let processing = Color.blue
        static let successFill = success.opacity(0.18)

        static let artworkHover = Color.black.opacity(0.18)
        static let artworkControl = Color.black.opacity(0.55)
        static let playingArtwork = Color.black.opacity(0.4)

        static func border(_ contrast: ColorSchemeContrast) -> Color {
            .primary.opacity(contrast == .increased ? 0.4 : 0.12)
        }

        static func panel(_ contrast: ColorSchemeContrast) -> Color {
            .primary.opacity(contrast == .increased ? 0.08 : 0.035)
        }

        static func hover(_ contrast: ColorSchemeContrast) -> Color {
            .primary.opacity(contrast == .increased ? 0.16 : 0.08)
        }

        static func selection(_ contrast: ColorSchemeContrast) -> Color {
            .accentColor.opacity(contrast == .increased ? 0.28 : 0.14)
        }
    }

    enum Control {
        static let compact: CGFloat = 30
    }

    enum Motion {
        static let hover = Animation.easeOut(duration: 0.12)
    }

    struct Elevation {
        let opacity: Double
        let radius: CGFloat
        let y: CGFloat

        static let hairline = Self(opacity: 0.15, radius: 1.5, y: 0.5)
        static let tile = Self(opacity: 0.15, radius: 2, y: 1)
        static let lifted = Self(opacity: 0.25, radius: 4, y: 1)
        static let card = Self(opacity: 0.2, radius: 3, y: 1)
        static let panel = Self(opacity: 0.35, radius: 12, y: 4)
    }
}
