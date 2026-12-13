import Foundation

/// A teachable, repeatable UI routine. Stored as plain JSON so routines
/// can be versioned in git and shared.
public struct Routine: Codable, Equatable {
    public var name: String
    public var variables: [String]
    public var steps: [Step]

    public init(name: String, variables: [String] = [], steps: [Step]) {
        self.name = name
        self.variables = variables
        self.steps = steps
    }
}

public enum Step: Codable, Equatable {
    case click(ClickStep)
    case type(String)
    case key(String)
    case scroll(deltaY: Int)
    case wait(seconds: Double)
}

public struct ClickStep: Codable, Equatable {
    /// How to find the element, in reliability order.
    public var anchors: [Anchor]
    /// Pause for the user before clicking. Auto-enabled for risky labels.
    public var approvalRequired: Bool

    public init(anchors: [Anchor], approvalRequired: Bool? = nil) {
        self.anchors = anchors
        self.approvalRequired = approvalRequired ?? Self.isRisky(anchors: anchors)
    }

    private enum CodingKeys: String, CodingKey {
        case anchors, approvalRequired
    }

    // Hand-written routine JSON may omit approvalRequired; default it from
    // the label so a "Publish" click is gated even when loaded from disk.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        anchors = try container.decode([Anchor].self, forKey: .anchors)
        approvalRequired = try container.decodeIfPresent(Bool.self, forKey: .approvalRequired)
            ?? Self.isRisky(anchors: anchors)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(anchors, forKey: .anchors)
        try container.encode(approvalRequired, forKey: .approvalRequired)
    }

    static let riskyWords = ["publish", "send", "delete", "pay", "buy", "submit", "confirm"]

    static func isRisky(anchors: [Anchor]) -> Bool {
        for anchor in anchors {
            let label: String?
            switch anchor {
            case .accessibility(let role, let title): label = "\(role) \(title)"
            case .text(let text): label = text
            case .image, .position: label = nil
            }
            if let label, riskyWords.contains(where: { label.lowercased().contains($0) }) {
                return true
            }
        }
        return false
    }
}

/// One way to locate an element on screen. Replay tries them in order:
/// accessibility label, visible text (OCR), image template, position.
public enum Anchor: Codable, Equatable {
    case accessibility(role: String, title: String)
    case text(String)
    case image(templateName: String)
    case position(x: Double, y: Double) // normalized to the display, 0...1, origin top-left

    public var kind: String {
        switch self {
        case .accessibility: return "accessibility"
        case .text: return "text"
        case .image: return "image"
        case .position: return "position"
        }
    }
}
