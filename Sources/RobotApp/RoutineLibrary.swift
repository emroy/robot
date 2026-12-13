import Foundation
import RobotCore

/// One saved routine file in ~/Documents/Robot/routines/.
struct RoutineFile: Identifiable, Equatable {
    let url: URL
    let routine: Routine
    let modified: Date
    var id: URL { url }
    var name: String { routine.name }
    var stepCount: Int { routine.steps.count }
}

/// The routine library: list, rename, and delete saved routines.
/// Files stay plain JSON in ~/Documents/Robot/routines/ so they can
/// be versioned, shared, or edited by hand.
@MainActor
final class RoutineLibrary: ObservableObject {
    @Published private(set) var files: [RoutineFile] = []
    @Published var selectedID: URL?

    var selected: RoutineFile? {
        files.first { $0.url == selectedID } ?? files.first
    }

    static var folder: URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first!
        return documents.appendingPathComponent("Robot/routines", isDirectory: true)
    }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Self.folder,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let routine = try? JSONDecoder().decode(Routine.self, from: data)
                else { return nil }
                let modified = (try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                return RoutineFile(url: url, routine: routine, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
        if selectedID == nil || !files.contains(where: { $0.url == selectedID }) {
            selectedID = files.first?.url
        }
    }

    /// Renames a routine: updates the name inside the JSON. The file
    /// name stays stable so nothing else breaks.
    func rename(_ file: RoutineFile, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var routine = file.routine
        routine.name = trimmed
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(routine) else { return }
        try? data.write(to: file.url)
        reload()
        selectedID = file.url
    }

    /// Deletes a routine by moving its file to the Trash (recoverable).
    func delete(_ file: RoutineFile) {
        try? FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        if selectedID == file.url { selectedID = nil }
        reload()
    }
}
