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
    /// Last rename/delete problem, shown in the UI instead of failing
    /// silently (a silent failure looks like the routine vanished).
    @Published private(set) var lastError: String?
    /// JSON files in the folder that could not be decoded. They are
    /// not listed as routines, but the user should know they exist —
    /// otherwise a corrupted routine simply disappears from the app.
    @Published private(set) var unreadableCount = 0

    /// Exactly the highlighted routine, or nil. Never fall back to
    /// the first file: Play/Rename/Delete must act on what the user
    /// sees selected, not on a routine they did not pick.
    var selected: RoutineFile? {
        files.first { $0.url == selectedID }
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
        var unreadable = 0
        files = urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let routine = try? JSONDecoder().decode(Routine.self, from: data)
                else {
                    unreadable += 1
                    return nil
                }
                let modified = (try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                return RoutineFile(url: url, routine: routine, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
        unreadableCount = unreadable
        if selectedID == nil || !files.contains(where: { $0.url == selectedID }) {
            selectedID = files.first?.url
        }
    }

    /// Renames a routine: updates the name inside the JSON. The file
    /// name stays stable so nothing else breaks.
    func rename(_ file: RoutineFile, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Two routines with the same name are indistinguishable in
        // the list — exactly when picking the wrong one matters.
        if files.contains(where: {
            $0.url != file.url
                && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            lastError = "Another routine is already called '\(trimmed)'."
            return
        }
        var routine = file.routine
        routine.name = trimmed
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(routine)
            // Atomic: an interrupted write must not leave a truncated
            // JSON file that then vanishes from the library.
            try data.write(to: file.url, options: .atomic)
            lastError = nil
        } catch {
            lastError = "Rename failed: \(error.localizedDescription)"
            return
        }
        reload()
        selectedID = file.url
    }

    /// Saves an edited routine back to its file (e.g. after turning
    /// a typed step into a {{variable}}).
    func save(_ file: RoutineFile, routine: Routine) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(routine) else { return }
        try? data.write(to: file.url, options: .atomic)
        reload()
        selectedID = file.url
    }

    /// Deletes a routine by moving its file to the Trash (recoverable).
    func delete(_ file: RoutineFile) {
        do {
            try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
            lastError = nil
        } catch {
            lastError = "Delete failed: \(error.localizedDescription)"
            return
        }
        if selectedID == file.url { selectedID = nil }
        reload()
    }
}
