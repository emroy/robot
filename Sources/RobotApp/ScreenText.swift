import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Vision

/// One piece of text found on screen, with its center in screen points
/// (origin top-left, matching CGEvent coordinates).
struct ScreenTextItem {
    let text: String
    let center: CGPoint
    let bounds: CGRect
}

/// Screenshots the main display and reads its text with the Vision
/// framework. This is how clicks inside browsers and other apps that
/// expose no accessibility label get a durable anchor: the words on
/// the button, wherever they move. Needs Screen Recording permission;
/// without it, capture returns nil and callers fall back gracefully.
enum ScreenText {
    static func recognize() async -> [ScreenTextItem] {
        guard let image = await captureMainDisplay(),
              let screen = NSScreen.main
        else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        guard let observations = request.results else { return [] }

        // Vision boxes are normalized with a bottom-left origin;
        // convert to screen points with a top-left origin.
        let width = screen.frame.width
        let height = screen.frame.height
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            let rect = CGRect(
                x: box.minX * width,
                y: (1 - box.maxY) * height,
                width: box.width * width,
                height: box.height * height)
            return ScreenTextItem(
                text: candidate.string,
                center: CGPoint(x: rect.midX, y: rect.midY),
                bounds: rect)
        }
    }

    /// The text at (or nearest to) a point — used at record time to
    /// name what was clicked.
    static func textNear(_ point: CGPoint, in items: [ScreenTextItem]) -> String? {
        // Prefer text whose bounds contain the click; if several lines
        // overlap the point, the smallest box is the most specific.
        let containing = items.filter {
            $0.bounds.insetBy(dx: -4, dy: -4).contains(point)
        }
        if let hit = containing.min(by: {
            $0.bounds.width * $0.bounds.height
                < $1.bounds.width * $1.bounds.height
        }) {
            return hit.text
        }
        // Otherwise the nearest text within a small radius (icon+label
        // buttons, where the click lands beside the words). Kept tight:
        // a wider net grabs unrelated nearby headings, and a wrong
        // anchor is worse than none — replay would click those words.
        let nearest = items.min {
            distance($0.center, point) < distance($1.center, point)
        }
        if let nearest, distance(nearest.center, point) < 36 {
            return nearest.text
        }
        return nil
    }

    /// Finds recorded text on screen now. Normalized exact match first
    /// (case/punctuation may OCR differently between runs), then the
    /// target appearing as whole words inside a longer line;
    /// duplicates resolve to the one nearest the recorded position
    /// hint. Plain substring matching is deliberately avoided:
    /// "Publish" must not match "Unpublish" or "Published chapters",
    /// and "Delete" must not match "Deleted items".
    static func find(_ target: String, hint: CGPoint?,
                     in items: [ScreenTextItem]) -> CGPoint? {
        let wanted = normalized(target)
        guard !wanted.isEmpty else { return nil }
        let exact = items.filter { normalized($0.text) == wanted }
        let pool = exact.isEmpty
            ? items.filter { " \(normalized($0.text)) ".contains(" \(wanted) ") }
            : exact
        guard !pool.isEmpty else { return nil }
        if let hint, pool.count > 1 {
            return pool.min { distance($0.center, hint) < distance($1.center, hint) }?.center
        }
        return pool.first?.center
    }

    /// Lowercased words separated by single spaces, punctuation dropped.
    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func captureMainDisplay() async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else { return nil }
            // Exclude our own windows: the step list and playback log
            // display the very words being searched for ("Publish"),
            // so OCR would otherwise find — and replay would click —
            // Robot's own window instead of the target app.
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let ownWindows = content.windows.filter {
                $0.owningApplication?.processID == ownPID
            }
            let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
            let configuration = SCStreamConfiguration()
            configuration.width = display.width
            configuration.height = display.height
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
        } catch {
            return nil
        }
    }
}
