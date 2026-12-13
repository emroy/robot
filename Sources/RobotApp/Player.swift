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
        Task { await play(routine) }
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

    private func play(_ routine: Routine) async {
        isPlaying = true
        stopRequested = false
        log = []
        status = "\(dryRun ? "Dry-running" : "Playing") '\(routine.name)' (\(routine.steps.count) steps)…"
        defer {
            isPlaying = false
            pendingApproval = nil
        }

        for (index, step) in routine.steps.enumerated() {
            if stopRequested {
                status = "Stopped at step \(index + 1)."
                return
            }
            let ok = await perform(step, number: index + 1)
            if !ok { return }
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        status = dryRun ? "Dry run complete — nothing was clicked."
                        : "Routine complete."
    }

    /// Returns false when playback should stop (element not found).
    private func perform(_ step: Step, number: Int) async -> Bool {
        switch step {
        case .click(let click):
            guard let (point, via) = resolve(click.anchors) else {
                status = "Step \(number): element not found — stopping instead of guessing."
                log.append("\(number). ✗ not found")
                return false
            }
            let label = describe(click)
            if click.approvalRequired && !dryRun {
                pendingApproval = "Step \(number): click \(label)?"
                let approved = await withCheckedContinuation { continuation in
                    approvalContinuation = continuation
                }
                if stopRequested { return false }
                if !approved {
                    log.append("\(number). ⏭ skipped \(label) (approval declined)")
                    return true
                }
            }
            log.append("\(number). Click \(label) at (\(Int(point.x)),\(Int(point.y))) via \(via)"
                       + (click.approvalRequired ? " [approval gate]" : ""))
            if !dryRun { postClick(at: point) }
            return true

        case .type(let text):
            log.append("\(number). Type '\(text)'")
            if !dryRun { postType(text) }
            return true

        case .key(let key):
            log.append("\(number). Press \(key)")
            if !dryRun { postKey(key) }
            return true

        case .scroll(let deltaY):
            log.append("\(number). Scroll \(deltaY)")
            if !dryRun { postScroll(deltaY: deltaY) }
            return true

        case .wait(let seconds):
            log.append("\(number). Wait \(seconds)s")
            if !dryRun {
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
        return "element"
    }

    // MARK: - Anchor resolution

    private func resolve(_ anchors: [Anchor]) -> (CGPoint, String)? {
        for anchor in anchors {
            switch anchor {
            case .accessibility(let role, let title):
                if let point = findAccessibilityElement(role: role, title: title) {
                    return (point, "accessibility")
                }
            case .position(let x, let y):
                if let screen = NSScreen.main {
                    return (CGPoint(x: x * screen.frame.width,
                                    y: y * screen.frame.height), "position")
                }
            case .text, .image:
                continue // Not implemented yet.
            }
        }
        return nil
    }

    /// Breadth-first search of every running app's accessibility tree
    /// for an element with the recorded role and title.
    private func findAccessibilityElement(role: String, title: String) -> CGPoint? {
        var visited = 0
        let maxVisited = 20_000
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular || app.bundleIdentifier == "com.apple.dock" {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            var queue: [AXUIElement] = [root]
            while !queue.isEmpty && visited < maxVisited {
                let element = queue.removeFirst()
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
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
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

        let keyCodes: [String: CGKeyCode] = [
            "Tab": 48, "Return": 36, "Escape": 53, "Delete": 51, "Space": 49,
        ]
        let source = CGEventSource(stateID: .hidSystemState)
        if let code = keyCodes[name] {
            for isDown in [true, false] {
                let event = CGEvent(
                    keyboardEventSource: source, virtualKey: code, keyDown: isDown)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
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
