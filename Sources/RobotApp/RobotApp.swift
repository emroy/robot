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
    @State private var routines: [Routine] = []
    @State private var isRecording = false

    var body: some View {
        NavigationSplitView {
            List(routines, id: \.name) { routine in
                Text(routine.name)
            }
            .navigationTitle("Routines")
        } detail: {
            VStack(spacing: 16) {
                Text("Teach it once. It repeats it.")
                    .font(.title2)
                Button(isRecording ? "Stop recording" : "Record a routine") {
                    isRecording.toggle()
                    // TODO: Recorder (CGEventTap) starts/stops here.
                }
                .buttonStyle(.borderedProminent)
                Text("Recorder, player and permission flow are the next spike.")
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
