import SwiftUI
import SwitchbackCore

/// "Something wrong?": a note about a trail or route, kept on the phone with the route's id and the data
/// version, for Sharon to copy and pass on. Nothing is sent anywhere.
struct ProblemNote: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var trailId: String
    var trailName: String
    var note: String
    var dataVersion: String

    var text: String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return "\(trailName) [\(trailId)], data \(dataVersion), \(f.string(from: date)): \(note)"
    }
}

enum ProblemNotes {
    private static let key = "problemNotes"
    static func all() -> [ProblemNote] {
        guard let d = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ProblemNote].self, from: d)) ?? []
    }
    static func save(_ list: [ProblemNote]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
    static func add(_ n: ProblemNote) { save(all() + [n]) }
    /// The data version on this phone: the first characters of each downloaded region's bundle hash.
    static var dataVersion: String {
        let v = UserDefaults.standard.dictionaryRepresentation()
            .filter { $0.key.hasPrefix("bundleSha1-") }
            .sorted { $0.key < $1.key }
            .compactMap { ($0.value as? String).map { String($0.prefix(7)) } }
        return v.isEmpty ? "built-in" : v.joined(separator: "+")
    }
}

struct SomethingWrongButton: View {
    let trail: Trail
    @State private var open = false
    var body: some View {
        Button { open = true } label: { Label("Something wrong?", systemImage: "exclamationmark.bubble") }
            .font(.subheadline)
            .accessibilityIdentifier("somethingWrong")
            .sheet(isPresented: $open) { ProblemNoteSheet(trail: trail) }
    }
}

struct ProblemNoteSheet: View {
    let trail: Trail
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var saved: [ProblemNote] = ProblemNotes.all()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What's wrong? (wrong start, ends in the wrong place, crosses a creek, closed trail...)", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                } footer: {
                    Text("Saved on this phone with the route's id and the data version (\(ProblemNotes.dataVersion)). Nothing is sent.")
                }
                if !saved.isEmpty {
                    Section("Saved notes") {
                        ForEach(saved) { n in Text(n.text).font(.caption) }
                            .onDelete { idx in saved.remove(atOffsets: idx); ProblemNotes.save(saved) }
                        Button(copied ? "Copied" : "Copy all notes") {
                            UIPasteboard.general.string = saved.map(\.text).joined(separator: "\n")
                            copied = true
                        }
                    }
                }
            }
            .navigationTitle("Something wrong?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        ProblemNotes.add(ProblemNote(trailId: trail.id, trailName: trail.name,
                                                     note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                                     dataVersion: ProblemNotes.dataVersion))
                        saved = ProblemNotes.all(); note = ""
                    }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
