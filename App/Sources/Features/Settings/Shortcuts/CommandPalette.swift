import SwiftUI

struct CommandPalette: View {
    let app: AppState
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let actions = AppAction.allCases.filter {
            $0 != .commands && $0.isEnabled(in: app) && (filter.isEmpty || $0.title.localizedStandardContains(filter))
        }
        KeyboardPicker(prompt: "Search commands", query: $query, rows: actions) { action in
            app.commandAfterSheet = action
            dismiss()
        } header: {
            Text("Find a Command").font(.headline)
        } label: { action in
            LabeledContent(action.title, value: action.keys(in: app))
        }
    }
}
