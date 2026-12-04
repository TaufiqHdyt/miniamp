import AppKit
import SwiftUI

struct CustomShortcut: Codable, Hashable {
    static let preferenceKey = "customShortcuts"
    static let modifierMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    let key: String
    private let flags: UInt

    init?(key: String, modifiers: NSEvent.ModifierFlags) {
        let key = key.lowercased()
        guard key.count == 1, let character = key.first,
              modifiers.isSubset(of: [.control, .shift]), key != "?",
              !(key == "v" && modifiers == .control) else { return nil }
        let isArrow = [KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow].contains {
            $0.character == character
        }
        let isPrintable = character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol
        guard isPrintable || (isArrow && !modifiers.isEmpty) else { return nil }
        self.key = key
        self.flags = modifiers.rawValue
    }

    var label: String {
        guard let character = key.first else { return "" }
        let modifiers = NSEvent.ModifierFlags(rawValue: flags)
        var swiftUIModifiers: EventModifiers = []
        if modifiers.contains(.control) { swiftUIModifiers.insert(.control) }
        if modifiers.contains(.shift) { swiftUIModifiers.insert(.shift) }
        return AppAction.keyLabel(KeyboardShortcut(KeyEquivalent(character), modifiers: swiftUIModifiers))
    }

    static func saved(in defaults: UserDefaults = .standard) -> [String: Self] {
        guard let data = defaults.data(forKey: preferenceKey),
              let stored = try? JSONDecoder().decode([String: Self].self, from: data) else { return [:] }
        var shortcuts: [String: Self] = [:]
        var used: Set<Self> = []
        for action in AppAction.allCases {
            guard let entry = stored[action.rawValue],
                  let shortcut = Self(key: entry.key, modifiers: .init(rawValue: entry.flags)),
                  used.insert(shortcut).inserted else { continue }
            shortcuts[action.rawValue] = shortcut
        }
        return shortcuts
    }
}

struct KeyboardSettings: View {
    @Bindable var app: AppState
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case help, edit
        var id: Self { self }
    }

    var body: some View {
        Form {
            Section("Shortcut Preset") {
                Picker("Shortcut preset", selection: $app.shortcutPreset) {
                    ForEach(ShortcutPreset.allCases, id: \.self) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(presetDescription)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Key Bindings") {
                LabeledContent {
                    Button("View Shortcuts…") { sheet = .help }
                } label: {
                    Text("Active shortcuts")
                }
                if app.shortcutPreset == .custom {
                    LabeledContent {
                        Button("Edit Shortcuts…") { sheet = .edit }
                    } label: {
                        Text("Custom assignments")
                        Text(customShortcutCount(app.customShortcuts.count))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .help: ShortcutHelp(app: app)
            case .edit: CustomShortcutSettings(app: app)
            }
        }
    }

    private var presetDescription: String {
        switch app.shortcutPreset {
        case .miniamp: "Standard MiniAmp shortcuts, with letter keys available for type-to-select."
        case .winamp: "Winamp-style playback keys and numeric keypad controls."
        case .youtubeMusic: "YouTube Music keys for playback, volume, search, and navigation."
        case .custom: "Use your own keys for MiniAmp commands."
        }
    }
}

private func customShortcutCount(_ count: Int) -> String {
    count == 1 ? "1 key assigned" : "\(count.formatted()) keys assigned"
}

private struct CustomShortcutSettings: View {
    let app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var recording: AppAction?
    @State private var message: String?
    @State private var query = ""

    private var matches: [AppAction] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppAction.allCases.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
    }

    var body: some View {
        let matches = matches
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Custom Shortcuts").font(Theme.Typography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Find a command", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, Theme.Spacing.s)
                .frame(height: Theme.Control.compact)
                .fieldSurface(Theme.Palette.field)
                .disabled(recording != nil)
            }
            .padding(Theme.Spacing.l)
            Divider()
            List {
                ForEach(ShortcutGroup.allCases, id: \.self) { group in
                    let actions = matches.filter { $0.shortcutGroup == group }
                    if !actions.isEmpty {
                        Section(group.rawValue) {
                            ForEach(actions) { shortcutRow($0) }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .overlay {
                if matches.isEmpty {
                    ContentUnavailableView("No Matching Commands", systemImage: "magnifyingglass")
                }
            }
            Divider()
            footer
        }
        .frame(width: 540, height: 500)
        .background(Theme.Palette.window)
        .onExitCommand {
            if recording == nil { dismiss() } else { stopRecording() }
        }
        .background {
            if recording != nil { ShortcutRecorder(onKeyDown: record) }
        }
    }

    private func shortcutRow(_ action: AppAction) -> some View {
        let shortcut = app.customShortcuts[action.rawValue]
        return HStack(spacing: Theme.Spacing.s) {
            Text(action.title)
            Spacer()
            Button {
                recording = action
                message = nil
            } label: {
                Group {
                    if recording == action {
                        Text("Press a key…")
                    } else if let shortcut {
                        Text(shortcut.label).fontDesign(.monospaced)
                    } else {
                        Text("Record…")
                    }
                }
                .frame(minWidth: 84)
            }
            .buttonStyle(.bordered)
            .tint(recording == action ? .accentColor : nil)
            .accessibilityLabel("Record shortcut for \(action.title)")
            .accessibilityValue(recording == action ? "Waiting for a key" : shortcut?.label ?? "Unassigned")
            Button {
                app.customShortcuts.removeValue(forKey: action.rawValue)
                stopRecording()
            } label: {
                Image(systemName: "xmark.circle")
                    .frame(width: 20)
            }
            .buttonStyle(.borderless)
            .disabled(shortcut == nil)
            .opacity(shortcut == nil ? 0 : 1)
            .accessibilityHidden(shortcut == nil)
            .accessibilityLabel("Clear shortcut for \(action.title)")
            .help("Clear shortcut")
        }
        .controlSize(.small)
    }

    private var footer: some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                if let recording {
                    Text("Recording \(recording.title)").font(.callout.weight(.medium))
                    Text(message ?? "Press a key with optional Shift or Control.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(customShortcutCount(app.customShortcuts.count))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if recording != nil {
                Button("Cancel Recording", action: stopRecording)
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(minHeight: 36)
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
    }

    private func stopRecording() {
        recording = nil
        message = nil
    }

    private func record(_ event: NSEvent) -> Bool {
        guard let recording else { return false }
        if event.isARepeat { return true }
        let key = event.charactersIgnoringModifiers ?? ""
        if key == String(KeyEquivalent.escape.character) {
            stopRecording()
            return true
        }
        let modifiers = event.modifierFlags.intersection(CustomShortcut.modifierMask)
        guard event.characters != "?", let shortcut = CustomShortcut(key: key, modifiers: modifiers) else {
            message = "Key unavailable. Try another key or press Esc to cancel."
            return true
        }
        if let conflict = app.customShortcuts.first(where: { $0.key != recording.rawValue && $0.value == shortcut }) {
            message = "\(shortcut.label) is already assigned to \(AppAction(rawValue: conflict.key)?.title ?? conflict.key)."
            return true
        }
        app.customShortcuts[recording.rawValue] = shortcut
        stopRecording()
        return true
    }
}

/// Records the same key and modifiers the player window sees, including on non-US layouts.
private struct ShortcutRecorder: NSViewRepresentable {
    let onKeyDown: (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window else { return event }
            return coordinator?.onKeyDown?(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Coordinator {
        var monitor: Any?
        var onKeyDown: ((NSEvent) -> Bool)?
    }
}
