import MiniAmpKit
import SwiftUI

struct SmartList: Identifiable, Codable {
    var id = UUID()
    var name = ""
    var rules = SmartRules()

    static func saved() -> [Self] {
        guard let data = UserDefaults.standard.data(forKey: "smartLists") else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
}

struct SmartListEditor: View {
    let app: AppState
    @State var list: SmartList
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            Form {
                TextField("Name", text: $list.name)
                Section("Match all specified rules") {
                    TextField("Artist contains", text: $list.rules.artist)
                    TextField("Genre contains", text: $list.rules.genre)
                    TextField("Year from", value: $list.rules.minimumYear, format: .number.grouping(.never))
                    Toggle("Downloaded only", isOn: $list.rules.downloadedOnly)
                    Toggle("Favorites only", isOn: $list.rules.favoritesOnly)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    list.name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    list.rules.artist = list.rules.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                    list.rules.genre = list.rules.genre.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let i = app.smartLists.firstIndex(where: { $0.id == list.id }) { app.smartLists[i] = list }
                    else { app.smartLists.append(list) }
                    app.sidebarRequest = .smart(list.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(list.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .frame(width: 410, height: 390)
    }
}
