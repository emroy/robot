import AppKit
import SwiftUI
import RobotCore

/// Launched via `swift run`, the process is not a bundled app, so
/// macOS may never make its window key: buttons still click, but
/// keystrokes keep going to Terminal and text fields look dead.
/// Force regular activation and key-window status on launch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
    }
}

@main
struct RobotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var recorder = Recorder()
    @StateObject private var player = Player()
    @StateObject private var library = RoutineLibrary()
    @State private var renameText = ""
    @State private var confirmingDelete = false
    @State private var variableValues: [String: String] = [:]
    @State private var newVariableName = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("Teach it once. It repeats it.")
                .font(.title2)

            Button(recorder.isRecording ? "Stop recording" : "Record a routine") {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(recorder.isRecording ? .red : .accentColor)
            // Never record while playing: the player's synthetic clicks
            // and typing would be captured into the new routine.
            .disabled(player.isPlaying)

            HStack(spacing: 16) {
                Label("Accessibility", systemImage: recorder.accessibilityGranted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(recorder.accessibilityGranted ? .green : .secondary)
                Label("Input Monitoring", systemImage: recorder.inputMonitoringGranted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(recorder.inputMonitoringGranted ? .green : .secondary)
                Label("Screen Recording", systemImage: recorder.screenRecordingGranted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(recorder.screenRecordingGranted ? .green : .secondary)
                Button("Refresh") { recorder.refreshPermissions(updateStatus: true) }
            }
            .font(.callout)

            Text(recorder.status)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !recorder.steps.isEmpty {
                List(Array(recorder.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(describe(step))")
                        .font(.system(.body, design: .monospaced))
                }
                .frame(minHeight: 160)
            }

            Divider()

            HStack(spacing: 12) {
                Button(player.isPlaying ? "Stop playback" : "Play selected routine") {
                    if player.isPlaying {
                        player.stop()
                    } else if let selected = library.selected {
                        player.play(selected.routine, values: variableValues)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(player.isPlaying ? .red : .green)
                // No selection, no playback: silently playing the
                // latest routine instead is how the wrong routine runs.
                .disabled((recorder.isRecording && !player.isPlaying)
                          || (!player.isPlaying && library.selected == nil))
                Toggle("Dry run", isOn: $player.dryRun)
                    .toggleStyle(.switch)
                Stepper("Delay \(player.stepDelay, specifier: "%.1f")s",
                        value: $player.stepDelay, in: 0.3...4.0, step: 0.3)
                    .disabled(player.isPlaying)
            }

            if let pending = player.pendingApproval {
                VStack(spacing: 8) {
                    Text(pending).font(.headline)
                    HStack {
                        Button("Approve") { player.approve() }
                            .buttonStyle(.borderedProminent)
                        Button("Skip step") { player.skipStep() }
                        Button("Stop") { player.stop() }
                    }
                }
                .padding(8)
                .background(Color.yellow.opacity(0.2))
                .cornerRadius(8)
            }

            Text(player.status)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !player.log.isEmpty {
                List(player.log, id: \.self) { line in
                    Text(line).font(.system(.body, design: .monospaced))
                }
                .frame(minHeight: 120)
            }

            Divider()

            HStack {
                Text("Routines").font(.headline)
                Spacer()
                Button("Reload") { library.reload() }
            }

            if let error = library.lastError {
                Text(error)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            if library.unreadableCount > 0 {
                Text("\(library.unreadableCount) routine file(s) in ~/Documents/Robot/routines/ could not be read and are not listed.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }

            if library.files.isEmpty {
                Text("No routines saved yet. Record one above.")
                    .foregroundStyle(.secondary)
            } else {
                List(library.files, selection: $library.selectedID) { file in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(file.name)
                            Text("\(file.stepCount) steps · \(file.modified, style: .date) \(file.modified, style: .time)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .tag(file.url)
                }
                .frame(minHeight: 120)

                if let selected = library.selected {
                    HStack(spacing: 8) {
                        TextField("Rename routine", text: $renameText)
                            .textFieldStyle(.roundedBorder)
                        Button("Rename") {
                            library.rename(selected, to: renameText)
                            renameText = ""
                        }
                        .disabled(renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Delete", role: .destructive) {
                            confirmingDelete = true
                        }
                        .confirmationDialog(
                            "Delete '\(selected.name)'?",
                            isPresented: $confirmingDelete) {
                            Button("Move to Trash", role: .destructive) {
                                library.delete(selected)
                            }
                        } message: {
                            Text("The routine file moves to the Trash and can be restored from there.")
                        }
                    }
                    // Renaming/deleting mid-recording or mid-playback
                    // invites acting on a file that is being written
                    // or run; the list itself stays browsable.
                    .disabled(recorder.isRecording || player.isPlaying)

                    let variables = Player.variableNames(in: selected.routine)
                    if !variables.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Variables").font(.headline)
                            ForEach(variables, id: \.self) { name in
                                HStack {
                                    Text("{{\(name)}}")
                                        .font(.system(.body, design: .monospaced))
                                    TextField(name, text: Binding(
                                        get: { variableValues[name] ?? "" },
                                        set: { variableValues[name] = $0 }))
                                        .textFieldStyle(.roundedBorder)
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Variable name (e.g. chapter)", text: $newVariableName)
                            .textFieldStyle(.roundedBorder)
                        Button("Add Type step") {
                            addTypeStep(selected)
                        }
                        // No name, no step: appending a literal "text"
                        // step nobody asked for only confuses the list.
                        .disabled(newVariableName
                            .trimmingCharacters(in: .whitespaces).isEmpty)
                        Text("or tap → {{var}} on a Type step")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    // Editing a routine's steps mid-recording or
                    // mid-playback invites acting on the wrong file.
                    .disabled(recorder.isRecording || player.isPlaying)

                    List(Array(selected.routine.steps.enumerated()), id: \.offset) { index, step in
                        HStack {
                            Text("\(index + 1). \(describe(step))")
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            if case .type = step {
                                Button("→ {{var}}") {
                                    makeVariable(selected, stepIndex: index)
                                }
                                .disabled(newVariableName.trimmingCharacters(in: .whitespaces).isEmpty
                                          || recorder.isRecording || player.isPlaying)
                            }
                        }
                    }
                    .frame(minHeight: 100)
                }
            }

            Text("Tip: record a harmless task first, e.g. click in TextEdit and type a sentence. Routines save to ~/Documents/Robot/routines/.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(minWidth: 560, minHeight: 640)
        .onAppear { library.reload() }
        // Reload when the file is actually written, not when Stop is
        // pressed: with OCR anchors in flight the save lands seconds
        // later, and reloading on Stop shows a list missing the new
        // routine. Select the routine just recorded.
        .onChange(of: recorder.savedRoutineURL) { _, url in
            library.reload()
            if let url { library.selectedID = url }
        }
        // A rename typed for one routine must not carry over and
        // rename the next one clicked.
        .onChange(of: library.selectedID) { _, _ in
            renameText = ""
            confirmingDelete = false
            // Variable values belong to the routine they were typed
            // for: last run's chapter number must not silently carry
            // into the next routine (or the next run) selected.
            variableValues = [:]
            newVariableName = ""
        }
    }

    /// Turns a typed step into a {{variable}} placeholder, keeping
    /// any surrounding text: "Chapter 12" with the whole step selected
    /// becomes "{{chapter}}" if the step was just the value, or the
    /// recorded text is replaced entirely — edit the JSON for partial
    /// replacements until step editing exists.
    /// Appends a Type step holding a {{variable}} (or placeholder
    /// text) to a routine that was recorded with clicks only, so a
    /// value can be typed at the end of the routine. For typing in
    /// the middle, record it in place.
    private func addTypeStep(_ file: RoutineFile) {
        let name = newVariableName.trimmingCharacters(in: .whitespaces)
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard !name.isEmpty else { return }
        var routine = file.routine
        routine.steps.append(.type("{{\(name)}}"))
        if !routine.variables.contains(name) {
            routine.variables.append(name)
        }
        library.save(file, routine: routine)
        newVariableName = ""
    }

    private func makeVariable(_ file: RoutineFile, stepIndex: Int) {
        let name = newVariableName.trimmingCharacters(in: .whitespaces)
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard !name.isEmpty,
              file.routine.steps.indices.contains(stepIndex),
              case .type = file.routine.steps[stepIndex]
        else { return }
        var routine = file.routine
        routine.steps[stepIndex] = .type("{{\(name)}}")
        if !routine.variables.contains(name) { routine.variables.append(name) }
        library.save(file, routine: routine)
        newVariableName = ""
    }

    private func describe(_ step: Step) -> String {
        switch step {
        case .click(let click):
            // Show every label anchor, not just the first, so a text
            // anchor captured alongside an accessibility label is
            // visible (and checkable) in the step list.
            let labels = click.anchors.compactMap { anchor -> String? in
                switch anchor {
                case .accessibility(let role, let title): return "\(role) '\(title)'"
                case .text(let text): return "text '\(text)'"
                case .image(let name): return "image \(name)"
                case .position: return nil
                }
            }
            let label = labels.isEmpty
                ? click.anchors.first.map { anchor -> String in
                    if case .position(let x, let y) = anchor {
                        return String(format: "position (%.2f, %.2f)", x, y)
                    }
                    return "unknown"
                } ?? "unknown"
                : labels.joined(separator: " + ")
            return "Click \(label)" + (click.approvalRequired ? " [approval gate]" : "")
        case .type(let text):
            return "Type '\(text)'"
        case .key(let key):
            return "Press \(key)"
        case .scroll(let deltaY):
            return "Scroll \(deltaY)"
        case .wait(let seconds):
            return "Wait \(seconds)s"
        }
    }
}
