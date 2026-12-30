import MiniAmpKit
import SwiftUI

enum ShortcutGroup: String, CaseIterable {
    case playback = "Playback"
    case volume = "Volume and Audio"
    case library = "Library"
    case views = "Views and Commands"
}

extension AppAction {
    var shortcutGroup: ShortcutGroup {
        switch self {
        case .previous, .play, .pause, .playPause, .stop, .next, .shuffle, .repeatMode,
             .stopAfterTrack, .seekBack, .seekForward, .seekBackOneSecond, .seekForwardOneSecond, .jumpTime:
            .playback
        case .volumeUp, .volumeDown, .mute, .output, .equalizer:
            .volume
        case .jump, .find, .open, .openFolder, .addFolder, .songs, .home, .albums, .newPlaylist, .stats, .duplicates:
            .library
        case .queue, .toggleQueue, .backToLibrary, .fullScreen, .settings, .nowPlaying, .lyrics, .visualizer, .commands, .shortcuts:
            .views
        }
    }
}

struct ShortcutHelp: View {
    let app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Text("Keyboard Shortcuts").font(Theme.Typography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(app.shortcutPreset.label).foregroundStyle(.secondary)
            }
            .padding(Theme.Spacing.l)
            Divider()
            List {
                ForEach(ShortcutGroup.allCases, id: \.self) { group in
                    let shortcuts = AppAction.allCases.filter { $0.shortcutGroup == group }
                        .map { (action: $0, keys: $0.keys(in: app)) }
                        .filter { !$0.keys.isEmpty }
                    if !shortcuts.isEmpty {
                        Section(group.rawValue) {
                            ForEach(shortcuts, id: \.action) { item in
                                shortcutRow(item.action.title, item.keys)
                            }
                        }
                    }
                }
                if app.shortcutPreset == .winamp {
                    Section("Numeric Keypad") {
                        shortcutRow("Previous / Play / Next", "4 / 5 / 6")
                        shortcutRow("Seek back / forward", "7 / 9")
                        shortcutRow("Volume up / down", "8 / 2")
                        shortcutRow("Open files / Jump to song", "0 / Decimal")
                    }
                }
                Section("Search and Song Lists") {
                    shortcutRow("Move from search to results", "Return")
                    shortcutRow("Close search", "Esc")
                    shortcutRow("Play selection · list", "Return")
                    shortcutRow("Play Next / Play Last · songs", "⌥Return / ⇧⌥Return")
                    shortcutRow("Get Info · songs", "⌘I")
                    shortcutRow("Remove selection · queue or playlist", "Delete")
                    shortcutRow("Move selection · queue or playlist order", "⌥↑ / ↓")
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
        }
        .frame(width: 540, height: 520)
        .background(Theme.Palette.window)
    }

    private func shortcutRow(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.xs) {
                    ForEach(Array(keys.components(separatedBy: " / ").enumerated()), id: \.offset) { _, key in
                        Text(key)
                            .font(.caption.monospaced())
                            .padding(.horizontal, Theme.Spacing.xs)
                            .padding(.vertical, Theme.Spacing.xxs)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                    }
                }
                Text(keys)
                    .font(.caption.monospaced())
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(keys)
        }
    }
}
