import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import RobotCore

/// Records clicks, typing and scrolling anywhere on the desktop and
/// turns them into a Routine. Spike scope: single display, left/right
/// clicks, printable typing, Tab/Return/Escape/Delete keys, scrolling.
///
/// Needs two macOS permissions:
/// - Accessibility (to read element labels under the cursor)
/// - Input Monitoring (to receive the event tap)
final class Recorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var steps: [Step] = []
    @Published private(set) var status = "Idle"
    @Published private(set) var lastSavedPath: String?
    /// Set when a routine file has actually been written. The library
    /// reloads on this, not on isRecording flipping false: with OCR
    /// anchors still in flight, Stop returns seconds before the save,
    /// and reloading then shows a list without the new routine.
    @Published private(set) var savedRoutineURL: URL?
    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()
    @Published private(set) var inputMonitoringGranted = CGPreflightListenEventAccess()
    @Published private(set) var screenRecordingGranted = CGPreflightScreenCaptureAccess()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var typedBuffer = ""
    /// True after clicking a secure (password) field: typing is not recorded.
    private var suppressTyping = false
    /// OCR text-anchor lookups still in flight. Saving waits for these,
    /// so stopping right after a click cannot write a routine whose
    /// file lacks anchors the step list later shows.
    private var pendingTextAnchors = 0
    /// Bumped on every start, so a slow OCR result from a previous
    /// recording can never insert itself into the next one.
    private var recordingGeneration = 0
    /// True between Stop and the delayed save finishing.
    private var isFinishingSave = false

    // MARK: - Permissions

    func refreshPermissions(updateStatus: Bool = false) {
        accessibilityGranted = AXIsProcessTrusted()
        inputMonitoringGranted = CGPreflightListenEventAccess()
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        if updateStatus {
            let time = DateFormatter.localizedString(
                from: Date(), dateStyle: .none, timeStyle: .medium)
            status = "Permissions checked at \(time): Accessibility \(accessibilityGranted ? "granted" : "missing"), Input Monitoring \(inputMonitoringGranted ? "granted" : "missing"), Screen Recording \(screenRecordingGranted ? "granted" : "missing")."
        }
    }

    /// Triggers the system prompts for anything missing and refreshes
    /// the published states. Recording is attempted regardless:
    /// preflight checks can lag a fresh grant until the app relaunches,
    /// and the event tap itself is the real test.
    func requestPermissions() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        refreshPermissions()
    }

    // MARK: - Start / stop

    func start() {
        _ = CGRequestScreenCaptureAccess()
        guard !isRecording, !isFinishingSave else { return }
        requestPermissions()

        recordingGeneration += 1
        steps = []
        typedBuffer = ""
        suppressTyping = false
        lastSavedPath = nil

        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let recorder = Unmanaged<Recorder>.fromOpaque(userInfo).takeUnretainedValue()
            recorder.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            refreshPermissions()
            status = "Could not start recording (Accessibility: \(accessibilityGranted ? "granted" : "missing"), Input Monitoring: \(inputMonitoringGranted ? "granted" : "missing")). If you just granted permission, quit the app (Ctrl+C in Terminal) and run it again — macOS applies new grants on relaunch."
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRecording = true
        status = "Recording… do the task, then stop."
    }

    func stop() {
        guard isRecording else { return }
        flushTypedBuffer()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRecording = false
        // Text anchors arrive asynchronously after each click. Wait
        // (briefly) for any still in flight before writing the file,
        // or a quick Stop saves a routine without them.
        if pendingTextAnchors > 0 {
            isFinishingSave = true
            status = "Finishing text anchors…"
            Task { @MainActor in
                var waited = 0
                while self.pendingTextAnchors > 0 && waited < 50 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waited += 1
                }
                self.isFinishingSave = false
                self.status = "Recorded \(self.steps.count) steps."
                self.saveRoutine()
            }
        } else {
            status = "Recorded \(steps.count) steps."
            saveRoutine()
        }
    }

    // MARK: - Event handling

    private func handle(type: CGEventType, event: CGEvent) {
        // The tap can be disabled by the system if it is too slow;
        // re-enable and carry on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            switch type {
            case .leftMouseDown, .rightMouseDown:
                self.flushTypedBuffer()
                self.recordClick(at: event.location)
            case .keyDown:
                self.recordKey(event)
            case .scrollWheel:
                self.flushTypedBuffer()
                let delta = Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
                if delta != 0 {
                    // Trackpads emit a stream of small scroll events;
                    // coalesce consecutive ones into a single step.
                    if case .scroll(let previous) = self.steps.last {
                        self.steps[self.steps.count - 1] = .scroll(deltaY: previous + delta)
                    } else {
                        self.steps.append(.scroll(deltaY: delta))
                    }
                }
            default:
                break
            }
        }
    }

    private func recordClick(at point: CGPoint) {
        var anchors: [Anchor] = []
        // Clicking into a text field/editor: the words under the cursor
        // are document contents, not a button label. They must not be
        // stored as an anchor (privacy, and replay would click that
        // word in a different document).
        var clickedTextField = false

        // Accessibility anchor: role + title of the element under the cursor.
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(
            systemWide, Float(point.x), Float(point.y), &element)
        if result == .success, let element {
            // Never record clicks in our own window — that includes the
            // Stop button itself, which would otherwise be the last step
            // of every routine.
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success,
               pid == ProcessInfo.processInfo.processIdentifier {
                return
            }
            let role = copyStringAttribute(element, kAXRoleAttribute) ?? "unknown"
            let subrole = copyStringAttribute(element, kAXSubroleAttribute)
            suppressTyping = (subrole == kAXSecureTextFieldSubrole)
            clickedTextField = suppressTyping
                || role == kAXTextFieldRole
                || role == kAXTextAreaRole
            // Title/description only, never the element's value: a text
            // field's value is its contents, which do not belong in a
            // routine file.
            let title = copyStringAttribute(element, kAXTitleAttribute)
                ?? copyStringAttribute(element, kAXDescriptionAttribute)
            if let title, !title.isEmpty {
                anchors.append(.accessibility(role: role, title: title))
            }
        } else {
            suppressTyping = false
        }

        // Position anchor: normalized to the main screen (origin
        // top-left, matching CGEvent coordinates), as a fallback.
        if let screen = NSScreen.main {
            let frame = screen.frame
            anchors.append(.position(
                x: Double(point.x / frame.width),
                y: Double(point.y / frame.height)))
        }

        steps.append(.click(ClickStep(anchors: anchors)))
        let stepIndex = steps.count - 1

        // Text anchor: OCR the screen and name what was clicked. This
        // is the anchor that works inside browsers, where elements
        // expose no accessibility label. Inserted before the position
        // anchor so replay prefers words over coordinates.
        guard !clickedTextField else { return }
        let generation = recordingGeneration
        pendingTextAnchors += 1
        Task { @MainActor in
            defer { self.pendingTextAnchors -= 1 }
            let items = await ScreenText.recognize()
            guard generation == self.recordingGeneration,
                  let text = ScreenText.textNear(point, in: items),
                  // A label, not a line of body text: long OCR lines are
                  // contents, and replay matching them is fragile.
                  text.count >= 2, text.count <= 80,
                  self.steps.indices.contains(stepIndex),
                  case .click(var click) = self.steps[stepIndex],
                  !click.anchors.contains(where: {
                      if case .text = $0 { return true }
                      return false
                  })
            else { return }
            let positionIndex = click.anchors.firstIndex {
                if case .position = $0 { return true }
                return false
            } ?? click.anchors.endIndex
            click.anchors.insert(.text(text), at: positionIndex)
            // A risky word seen by OCR gates the click too.
            if ClickStep(anchors: click.anchors).approvalRequired {
                click.approvalRequired = true
            }
            self.steps[stepIndex] = .click(click)
        }
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private func recordKey(_ event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Shortcuts (Cmd+C, Ctrl+A, ...) are key steps, not typed text.
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            flushTypedBuffer()
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(
                maxStringLength: chars.count,
                actualStringLength: &length,
                unicodeString: &chars)
            let key = length > 0
                ? String(utf16CodeUnits: chars, count: length).uppercased()
                : "key\(keyCode)"
            let modifier = flags.contains(.maskCommand) ? "Cmd" : "Ctrl"
            // Arrow/navigation keys report private-use characters,
            // not letters; name them by keycode so Cmd+Left etc.
            // replay as cursor movement, not garbage text.
            let namedKeys: [Int64: String] = [
                48: "Tab", 36: "Return", 53: "Escape", 51: "Delete",
                117: "ForwardDelete", 123: "Left", 124: "Right",
                125: "Down", 126: "Up", 115: "Home", 119: "End",
            ]
            steps.append(.key("\(modifier)+\(namedKeys[keyCode] ?? key)"))
            return
        }
        switch keyCode {
        case 48: flushTypedBuffer(); steps.append(.key("Tab"))
        case 36, 76: flushTypedBuffer(); steps.append(.key("Return"))
        case 53: flushTypedBuffer(); steps.append(.key("Escape"))
        case 51: // Delete (backspace).
            if !typedBuffer.isEmpty {
                // Deleting text typed in this burst just edits the
                // buffer: the net typing is what replay should do.
                typedBuffer.removeLast()
            } else {
                // Deleting text that was already in the field (e.g.
                // last chapter's title on Patreon) must be recorded,
                // or replay types the new value after the old one.
                appendRepeatedKey("Delete")
            }
        case 117: // Forward delete.
            flushTypedBuffer(); appendRepeatedKey("ForwardDelete")
        case 123: flushTypedBuffer(); steps.append(.key("Left"))
        case 124: flushTypedBuffer(); steps.append(.key("Right"))
        case 125: flushTypedBuffer(); steps.append(.key("Down"))
        case 126: flushTypedBuffer(); steps.append(.key("Up"))
        case 115: flushTypedBuffer(); steps.append(.key("Home"))
        case 119: flushTypedBuffer(); steps.append(.key("End"))
        default:
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(
                maxStringLength: chars.count,
                actualStringLength: &length,
                unicodeString: &chars)
            if length > 0, !suppressTyping {
                let text = String(utf16CodeUnits: chars, count: length)
                // Arrow/function keys arrive as private-use characters;
                // they are not text and must not pollute the buffer.
                let isPrivateUse = text.unicodeScalars.contains {
                    (0xE000...0xF8FF).contains($0.value)
                }
                if !isPrivateUse {
                    typedBuffer += text
                }
            }
        }
    }

    /// Consecutive deletes coalesce into one "Delete*N" step, so
    /// clearing a field does not become twenty steps (and twenty
    /// step delays) at replay. Player expands the repeat.
    private func appendRepeatedKey(_ name: String) {
        if case .key(let last) = steps.last {
            if last == name {
                steps[steps.count - 1] = .key("\(name)*2")
                return
            }
            let prefix = "\(name)*"
            if last.hasPrefix(prefix),
               let count = Int(last.dropFirst(prefix.count)) {
                steps[steps.count - 1] = .key("\(name)*\(count + 1)")
                return
            }
        }
        steps.append(.key(name))
    }

    private func flushTypedBuffer() {
        guard !typedBuffer.isEmpty else { return }
        steps.append(.type(typedBuffer))
        typedBuffer = ""
    }

    // MARK: - Saving

    private func saveRoutine() {
        // An empty recording is not a routine; saving it only adds a
        // dead entry the library then offers to play.
        guard !steps.isEmpty else {
            status = "Nothing recorded — no routine saved."
            return
        }
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first!
        let folder = documents.appendingPathComponent("Robot/routines", isDirectory: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = "routine-\(formatter.string(from: Date()))"
        // Second-resolution names collide when two recordings stop in
        // the same second; never overwrite the earlier routine.
        var name = base
        var suffix = 2
        while FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("\(name).json").path) {
            name = "\(base)-\(suffix)"
            suffix += 1
        }
        let routine = Routine(name: name, steps: steps)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(routine) else {
            status = "Recorded \(steps.count) steps, but encoding failed."
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(name).json")
            try data.write(to: file, options: .atomic)
            lastSavedPath = file.path
            savedRoutineURL = file
            status = "Saved \(steps.count) steps to \(file.path)"
        } catch {
            status = "Recorded \(steps.count) steps, but saving failed: \(error.localizedDescription)"
        }
    }
}
