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

            HStack(spacing: 16) {
                Label("Accessibility", systemImage: recorder.accessibilityGranted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(recorder.accessibilityGranted ? .green : .secondary)
                Label("Input Monitoring", systemImage: recorder.inputMonitoringGranted ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(recorder.inputMonitoringGranted ? .green : .secondary)
                Button("Refresh") { recorder.refreshPermissions() }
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
