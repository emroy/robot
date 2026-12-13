import SwiftUI
import RobotCore

@main
struct RobotApp: App {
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
                        player.play(selected.routine)
                    } else {
                        player.playLatest()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(player.isPlaying ? .red : .green)
                .disabled(recorder.isRecording && !player.isPlaying)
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

                    List(Array(selected.routine.steps.enumerated()), id: \.offset) { index, step in
                        Text("\(index + 1). \(describe(step))")
                            .font(.system(.body, design: .monospaced))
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
        .onChange(of: recorder.isRecording) { _, recording in
            if !recording { library.reload() }
        }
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
