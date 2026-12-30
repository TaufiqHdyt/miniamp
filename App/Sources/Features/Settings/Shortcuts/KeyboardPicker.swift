import AppKit
import SwiftUI

struct KeyboardPicker<Row: Identifiable, Header: View, RowLabel: View>: View {
    let prompt: String
    @Binding var query: String
    let rows: [Row]
    var actionTitle = "Choose"
    var emptyMessage = "No results"
    var isSearching = false
    var switchScope: (() -> Void)? = nil
    let choose: (Row) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let label: (Row) -> RowLabel
    @State private var selection: Row.ID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header()
            PickerSearchField(prompt: prompt, query: $query, move: move, submit: commit,
                              cancel: { dismiss() }, switchScope: switchScope)
                .frame(height: 24)
            ScrollViewReader { proxy in
                List(rows, selection: $selection) { row in
                    label(row)
                        .tag(row.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { choose(row) }
                        .accessibilityAction(named: Text(actionTitle)) { choose(row) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onKeyPress(.return) {
                    commit()
                    return .handled
                }
                .onKeyPress(keys: [.tab], phases: .down) { press in
                    guard press.modifiers.subtracting(.shift).isEmpty, let switchScope else { return .ignored }
                    switchScope()
                    return .handled
                }
                .onChange(of: selection) {
                    if let selection { proxy.scrollTo(selection) }
                }
                .overlay {
                    if rows.isEmpty {
                        if isSearching {
                            ProgressView("Searching library…").controlSize(.small)
                        } else {
                            Text(emptyMessage).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
            .fieldSurface(Theme.Palette.editor)
            HStack(spacing: Theme.Spacing.s) {
                if switchScope != nil {
                    Text("Tab switches scope")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !rows.isEmpty {
                    Text("↑↓ Move")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(actionTitle, action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(rows.isEmpty)
            }
        }
        .padding(Theme.Spacing.inset)
        .frame(width: 560, height: 440)
        .onChange(of: rows.map(\.id), initial: true) {
            if !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
        }
    }

    private func move(by step: Int) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? -1
        selection = rows[min(max(index + step, 0), rows.count - 1)].id
    }

    private func commit() {
        if let row = rows.first(where: { $0.id == selection }) ?? rows.first { choose(row) }
    }
}

/// The search field's text editor owns text entry and hands list navigation to the picker.
private struct PickerSearchField: NSViewRepresentable {
    let prompt: String
    @Binding var query: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void
    let switchScope: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSearchField {
        let field = SearchField()
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != query { field.stringValue = query }
        context.coordinator.field = self
    }

    private final class SearchField: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.initialFirstResponder = self
            window.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var field: PickerSearchField?

        func controlTextDidChange(_ notification: Notification) {
            if let search = notification.object as? NSSearchField { field?.query = search.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): field?.move(1)
            case #selector(NSResponder.moveUp(_:)): field?.move(-1)
            case #selector(NSResponder.insertNewline(_:)): field?.submit()
            case #selector(NSResponder.cancelOperation(_:)): field?.cancel()
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
                guard let switchScope = field?.switchScope else { return false }
                switchScope()
            default: return false
            }
            return true
        }
    }
}
