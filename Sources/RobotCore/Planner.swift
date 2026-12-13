import Foundation

public enum RobotError: Error, Equatable {
    case missingVariable(String)
    case elementNotFound(step: Int)
}

/// Resolves an anchor to a screen point. The macOS app provides the real
/// implementation (AXUIElement / Vision OCR / template matching);
/// tests provide a fake.
public protocol AnchorResolver {
    func resolve(_ anchor: Anchor) -> CGPoint?
}

public struct PlannedAction: Equatable {
    public var description: String
    public var point: CGPoint?
    public var approvalRequired: Bool
}

/// Turns a routine + variable values into a concrete plan.
/// Used for dry-run preview and as the first phase of a real run.
/// Refuses to plan when a variable value is missing, and stops
/// rather than guessing when an element cannot be found.
public struct Planner {
    public init() {}

    public func plan(routine: Routine, values: [String: String],
                     resolver: AnchorResolver) throws -> [PlannedAction] {
        var actions: [PlannedAction] = []
        for (index, step) in routine.steps.enumerated() {
            switch step {
            case .click(let click):
                var resolved: (point: CGPoint, via: String)?
                for anchor in click.anchors {
                    if let point = resolver.resolve(anchor) {
                        resolved = (point, anchor.kind)
                        break
                    }
                }
                guard let resolved else {
                    throw RobotError.elementNotFound(step: index + 1)
                }
                actions.append(PlannedAction(
                    description: "Click at (\(Int(resolved.point.x)),\(Int(resolved.point.y))) via \(resolved.via)",
                    point: resolved.point,
                    approvalRequired: click.approvalRequired))
            case .type(let template):
                actions.append(PlannedAction(
                    description: "Type: '\(try substitute(template, values))'",
                    point: nil, approvalRequired: false))
            case .key(let key):
                actions.append(PlannedAction(
                    description: "Press \(key)", point: nil, approvalRequired: false))
            case .scroll(let deltaY):
                actions.append(PlannedAction(
                    description: "Scroll \(deltaY)", point: nil, approvalRequired: false))
            case .wait(let seconds):
                actions.append(PlannedAction(
                    description: "Wait \(seconds)s", point: nil, approvalRequired: false))
            }
        }
        return actions
    }

    func substitute(_ template: String, _ values: [String: String]) throws -> String {
        var result = template
        let pattern = #"\{\{(\w+)\}\}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let matches = regex.matches(in: template, range: NSRange(template.startIndex..., in: template))
        for match in matches.reversed() {
            let name = String(template[Range(match.range(at: 1), in: template)!])
            guard let value = values[name] else {
                throw RobotError.missingVariable(name)
            }
            result.replaceSubrange(Range(match.range, in: result)!, with: value)
        }
        return result
    }
}
