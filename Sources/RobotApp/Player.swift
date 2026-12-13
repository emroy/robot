import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import RobotCore

/// Replays a recorded Routine: resolves each click's anchors in
/// reliability order (accessibility label, then normalized position;
/// text/image anchors are not implemented yet), pauses at approval
/// gates, and stops instead of guessing when an element is missing.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var status = "Idle"
    @Published private(set) var log: [String] = []
    @Published var dryRun = true
    /// Seconds to pause between steps. Slower is safer: pages and
    /// apps need time to react before the next click lands.
    @Published var stepDelay: Double = 1.5
    /// Set while paused at an approval gate; UI shows Approve/Skip/Stop.
    @Published private(set) var pendingApproval: String?

    private var stopRequested = false
    private var approvalContinuation: CheckedContinuation<Bool, Never>?

    // MARK: - Loading

    func latestRoutine() -> Routine? {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first!
        let folder = documents.appendingPathComponent("Robot/routines", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        let jsonFiles = files.filter { $0.pathExtension == "json" }
        let newest = jsonFiles.max {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            return a < b
        }
        guard let newest, let data = try? Data(contentsOf: newest) else { return nil }
        return try? JSONDecoder().decode(Routine.self, from: data)
    }

    // MARK: - Playback

    func playLatest() {
        guard !isPlaying else { return }
        guard let routine = latestRoutine() else {
            status = "No routine found in ~/Documents/Robot/routines/. Record one first."
            return
        }
        Task { await playRoutine(routine) }
    }

    func play(_ routine: Routine, values: [String: String] = [:]) {
        guard !isPlaying else { return }
        Task { await playRoutine(routine, values: values) }
    }

    static func substitute(_ template: String,
                           _ values: [String: String]) throws -> String {
        var result = template
        let regex = try NSRegularExpression(pattern: #"\{\{(\w+)\}\}"#)
        let matches = regex.matches(
            in: template, range: NSRange(template.startIndex..., in: template))
        for match in matches.reversed() {
            let name = String(template[Range(match.range(at: 1), in: template)!])
            guard let value = values[name],
                  !value.trimmingCharacters(in: .whitespaces).isEmpty
            else { throw RobotError.missingVariable(name) }
            result.replaceSubrange(Range(match.range, in: result)!, with: value)
        }
        return result
    }

    /// Variable names used by a routine's typed steps, in order.
    static func variableNames(in routine: Routine) -> [String] {
        var names: [String] = []
        let regex = try? NSRegularExpression(pattern: #"\{\{(\w+)\}\}"#)
        for step in routine.steps {
            guard case .type(let text) = step, let regex else { continue }
            for match in regex.matches(
                in: text, range: NSRange(text.startIndex..., in: text)) {
                let name = String(text[Range(match.range(at: 1), in: text)!])
                if !names.contains(name) { names.append(name) }
            }
        }
        return names
    }

    func stop() {
        stopRequested = true
        resolveApproval(false)
    }

    func approve() { resolveApproval(true) }
    func skipStep() { resolveApproval(false) }

    private func resolveApproval(_ approved: Bool) {
        pendingApproval = nil
        approvalContinuation?.resume(returning: approved)
        approvalContinuation = nil
    }

    private func playRoutine(_ routine: Routine, values: [String: String] = [:]) async {
        // Capture dry-run once: toggling it mid-playback must not turn a
        // preview into real clicks (or vice versa) halfway through.
        let isDryRun = dryRun
        log = []

        // Substitute {{variables}} in typed steps. Refuse before
        // clicking anything if a value is missing or empty, rather
        // than typing a literal "{{title}}" into the target app.
        var routine = routine
        do {
            routine.steps = try routine.steps.map { step in
                if case .type(let template) = step {
                    return .type(try Self.substitute(template, values))
                }
                return step
            }
        } catch {
            status = "Missing variable value — fill in every {{variable}} field before playing."
            log.append("✗ missing variable value")
            return
        }
        if routine.steps.isEmpty {
            status = "Latest routine '\(routine.name)' has no steps — record a task first."
            return
        }

        isPlaying = true
        stopRequested = false
        status = "\(isDryRun ? "Dry-running" : "Playing") '\(routine.name)' (\(routine.steps.count) steps)…"
        defer {
            isPlaying = false
            pendingApproval = nil
        }

        for (index, step) in routine.steps.enumerated() {
            if stopRequested {
                status = "Stopped at step \(index + 1)."
                return
            }
            let ok = await perform(step, number: index + 1, isDryRun: isDryRun)
            if !ok { return }
            try? await Task.sleep(nanoseconds: UInt64(stepDelay * 1_000_000_000))
        }
        status = isDryRun ? "Dry run complete — nothing was clicked."
                          : "Routine complete."
    }

    /// Returns false when playback should stop (element not found).
    private func perform(_ step: Step, number: Int, isDryRun: Bool) async -> Bool {
        switch step {
        case .click(let click):
            guard let (point, via) = await resolveWithWait(click.anchors, number: number) else {
                if stopRequested {
                    status = "Stopped at step \(number)."
                } else {
                    status = "Step \(number): element not found — stopping instead of guessing."
                    log.append("\(number). ✗ not found")
                }
                return false
            }
            let label = describe(click)
            if click.approvalRequired && !isDryRun {
                pendingApproval = "Step \(number): click \(label)?"
                let approved = await withCheckedContinuation { continuation in
                    approvalContinuation = continuation
                }
                if stopRequested {
                    status = "Stopped at step \(number)."
                    return false
                }
                if !approved {
                    log.append("\(number). ⏭ skipped \(label) (approval declined)")
                    return true
                }
            }
            log.append("\(number). Click \(label) at (\(Int(point.x)),\(Int(point.y))) via \(via)"
                       + (click.approvalRequired ? " [approval gate]" : ""))
            if !isDryRun {
                postClick(at: point)
                // A Dock click may be launching the app; give it time to
                // come forward before the next step clicks or types, so
                // typing cannot land in whatever was behind it.
                if click.anchors.contains(where: {
                    if case .accessibility(let role, _) = $0 { return role == "AXDockItem" }
                    return false
                }) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
            return true

        case .type(let text):
            log.append("\(number). Type '\(text)'")
            if !isDryRun { postType(text) }
            return true

        case .key(let key):
            log.append("\(number). Press \(key)")
            if !isDryRun { postKey(key) }
            return true

        case .scroll(let deltaY):
            log.append("\(number). Scroll \(deltaY)")
            if !isDryRun { postScroll(deltaY: deltaY) }
            return true

        case .wait(let seconds):
            log.append("\(number). Wait \(seconds)s")
            if !isDryRun {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            return true
        }
    }

    private func describe(_ click: ClickStep) -> String {
        for anchor in click.anchors {
            if case .accessibility(let role, let title) = anchor {
                return "\(role) '\(title)'"
            }
        }
        // OCR-only clicks (inside browsers) still deserve a name in the
        // log and approval prompt — "click element?" tells the user
        // nothing at the moment they must decide.
        for anchor in click.anchors {
            if case .text(let text) = anchor {
                return "text '\(text)'"
            }
        }
        return "element"
    }

    // MARK: - Anchor resolution

    /// Resolves a click, waiting briefly for a labelled element to appear
    /// (the previous step may have just launched its app). A click that was
    /// recorded with an accessibility label never falls back to blindly
    /// clicking its old position: if the label is gone, the element moved,
    /// was renamed, or its app is not open, and the old coordinates now
    /// point at something else. Position is only used when it is the sole
    /// anchor recorded (e.g. clicks inside browser content, which expose
    /// no label).
    private func resolveWithWait(_ anchors: [Anchor], number: Int) async -> (CGPoint, String)? {
        let hasLabel = anchors.contains {
            switch $0 {
            case .accessibility, .text: return true
            case .image, .position: return false
            }
        }
        guard hasLabel else { return await resolve(anchors) }

        // Wait up to ~6 seconds of wall time. Attempts are not a fixed
        // count: an OCR attempt itself can take a second or more, so
        // counting attempts would stretch the wait far beyond intent.
        let deadline = Date().addingTimeInterval(6)
        while true {
            if let resolved = await resolve(anchors) { return resolved }
            if stopRequested || Date() >= deadline { return nil }
            status = "Step \(number): waiting for the element to appear…"
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func resolve(_ anchors: [Anchor]) async -> (CGPoint, String)? {
        let hasLabel = anchors.contains {
            switch $0 {
            case .accessibility, .text: return true
            case .image, .position: return false
            }
        }
        // Recorded position doubles as a hint for choosing between
        // duplicate texts on screen.
        var hint: CGPoint?
        if let screen = NSScreen.main {
            for anchor in anchors {
                if case .position(let x, let y) = anchor {
                    hint = CGPoint(x: x * screen.frame.width,
                                   y: y * screen.frame.height)
                }
            }
        }
        for anchor in anchors {
            switch anchor {
            case .accessibility(let role, let title):
                if let point = findAccessibilityElement(role: role, title: title) {
                    return (point, "accessibility")
                }
            case .position(let x, let y):
                // See resolveWithWait: never guess a labelled element's
                // old position.
                if hasLabel { continue }
                if let screen = NSScreen.main {
                    return (CGPoint(x: x * screen.frame.width,
                                    y: y * screen.frame.height), "position")
                }
            case .text(let target):
                let items = await ScreenText.recognize()
                if let point = ScreenText.find(target, hint: hint, in: items) {
                    return (point, "text (OCR)")
                }
            case .image:
                continue // Not implemented yet.
            }
        }
        return nil
    }

    /// Breadth-first search of running apps' accessibility trees for an
    /// element with the recorded role and title. The frontmost app is
    /// searched first (same-titled elements in background apps are not
    /// the intent), and our own window is never a target.
    private func findAccessibilityElement(role: String, title: String) -> CGPoint? {
        var visited = 0
        let maxVisited = 20_000
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter {
                $0.processIdentifier != ownPID
                    && ($0.activationPolicy == .regular
                        || $0.bundleIdentifier == "com.apple.dock")
            }
            .sorted { a, _ in a.processIdentifier == frontmostPID }
        for app in apps {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            var queue: [AXUIElement] = [root]
            var head = 0
            while head < queue.count && visited < maxVisited {
                let element = queue[head]
                head += 1
                visited += 1
                if copyString(element, kAXRoleAttribute) == role {
                    let elementTitle = copyString(element, kAXTitleAttribute)
                        ?? copyString(element, kAXDescriptionAttribute)
                    if elementTitle == title, let center = center(of: element) {
                        return center
                    }
                }
                queue.append(contentsOf: children(of: element))
            }
        }
        return nil
    }

    private func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement]
        else { return [] }
        return children
    }

    private func center(of element: AXUIElement) -> CGPoint? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(
                element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        // A zero-size match is a hidden element; clicking its "center"
        // would land on whatever is actually at that point.
        guard size.width > 0, size.height > 0 else { return nil }
        return CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
    }

    private func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    // MARK: - Synthetic events

    private func postClick(at point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        // Glide to the target in small steps instead of teleporting:
        // hover states and menus react more reliably, and a human
        // watching can follow (and stop) what is happening.
        if let current = CGEvent(source: nil)?.location {
            let steps = 12
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let intermediate = CGPoint(
                    x: current.x + (point.x - current.x) * t,
                    y: current.y + (point.y - current.y) * t)
                CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                        mouseCursorPosition: intermediate, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        Thread.sleep(forTimeInterval: 0.15)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private func postType(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for character in text {
            let utf16 = Array(String(character).utf16)
            for isDown in [true, false] {
                guard let event = CGEvent(
                    keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                else { continue }
                event.keyboardSetUnicodeString(
                    stringLength: utf16.count, unicodeString: utf16)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    private func postKey(_ key: String) {
        // Shortcuts recorded as "Cmd+C", "Ctrl+A", ...
        var flags: CGEventFlags = []
        var name = key
        if key.hasPrefix("Cmd+") {
            flags.insert(.maskCommand)
            name = String(key.dropFirst(4))
        } else if key.hasPrefix("Ctrl+") {
            flags.insert(.maskControl)
            name = String(key.dropFirst(5))
        }

        // "Delete*12" is a coalesced run of deletes recorded while
        // clearing a field; expand it back to that many presses.
        var repeats = 1
        if let star = name.lastIndex(of: "*"),
           let count = Int(name[name.index(after: star)...]) {
            repeats = max(1, count)
            name = String(name[..<star])
        }
        let keyCodes: [String: CGKeyCode] = [
            "Tab": 48, "Return": 36, "Escape": 53, "Delete": 51, "Space": 49,
            "ForwardDelete": 117, "Left": 123, "Right": 124,
            "Down": 125, "Up": 126, "Home": 115, "End": 119,
        ]
        let source = CGEventSource(stateID: .hidSystemState)
        if let code = keyCodes[name] {
          for _ in 0..<repeats {
            for isDown in [true, false] {
                let event = CGEvent(
                    keyboardEventSource: source, virtualKey: code, keyDown: isDown)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
          }
        } else if name.count == 1 {
            // Single-character shortcut: type it with the modifier flags.
            let utf16 = Array(name.lowercased().utf16)
            for isDown in [true, false] {
                guard let event = CGEvent(
                    keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                else { continue }
                event.flags = flags
                event.keyboardSetUnicodeString(
                    stringLength: utf16.count, unicodeString: utf16)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    private func postScroll(deltaY: Int) {
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(scrollWheelEvent2Source: source, units: .line,
                wheelCount: 1, wheel1: Int32(deltaY), wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}
