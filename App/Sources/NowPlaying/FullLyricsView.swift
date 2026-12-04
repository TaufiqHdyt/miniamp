import SwiftUI

/// Lyrics and the visualizer fill the main pane above the player bar.
struct FullPlayingView: View {
    let app: AppState
    let url: URL
    let mode: FullView

    var body: some View {
        Group {
            switch mode {
            case .lyrics: LyricsView(app: app, url: url).id(url)
            case .upNext: EmptyView()
            case .visualizer: FullVisualizerView(app: app)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    func fullViewToolbar<Controls: View>(app: AppState, @ViewBuilder controls: () -> Controls) -> some View {
        let controls = controls()
        return toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { app.showFullView(nil) } label: {
                        Label("Library", systemImage: "chevron.left")
                            .labelStyle(.titleAndIcon)
                    }
                    .keyboardShortcut(.cancelAction)
                    .focusable(false)
                    .accessibilityLabel("Back to Library")
                    .help("Back to Library (Esc)")
                }
                .withoutSharedBackground()
                ToolbarItem(placement: .principal) {
                    if app.currentURL != nil {
                        PlaybackModeControl(app: app)
                    } else {
                        Text(FullView.upNext.label)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .withoutSharedBackground()
                if app.fullView == .upNext {
                    TrailingToolbarItem { controls }
                } else {
                    ToolbarItemGroup(placement: .primaryAction) { controls }
                        .withoutSharedBackground()
                }
            }
    }
}

private struct PlaybackModeControl: View {
    let app: AppState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            ForEach([FullView.upNext, .lyrics, .visualizer], id: \.self) { mode in
                let selected = app.fullView == mode
                Button {
                    if !selected { app.showFullView(mode) }
                } label: {
                    Text(mode.label)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(height: Theme.Control.compact - 2 * Theme.Spacing.xxs)
                        .background(selected ? Theme.Palette.selection(contrast) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(Theme.Spacing.xxs)
        .background(Theme.Palette.panel(contrast), in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.Palette.border(contrast)).allowsHitTesting(false) }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback View")
    }
}
