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
                Button(player.isPlaying ? "Stop playback" : "Play latest routine") {
                    if player.isPlaying {
                        player.stop()
                    } else {
                        player.playLatest()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(player.isPlaying ? .red : .green)
                .disabled(recorder.isRecording && !player.isPlaying)
                Toggle("Dry run", isOn: $player.dryRun)
                    .toggleStyle(.switch)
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

            Text("Tip: record a harmless task first, e.g. click in TextEdit and type a sentence. Routines save to ~/Documents/Robot/routines/.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(minWidth: 480, minHeight: 360)
    }

    private func describe(_ step: Step) -> String {
        switch step {
        case .click(let click):
            let label = click.anchors.first.map { anchor -> String in
                switch anchor {
                case .accessibility(let role, let title): return "\(role) '\(title)'"
                case .text(let text): return "text '\(text)'"
                case .image(let name): return "image \(name)"
                case .position(let x, let y): return String(format: "position (%.2f, %.2f)", x, y)
                }
            } ?? "unknown"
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
