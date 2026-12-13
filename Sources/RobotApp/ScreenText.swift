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
        // Prefer text whose bounds contain the click.
        if let hit = items.first(where: { $0.bounds.insetBy(dx: -4, dy: -4).contains(point) }) {
            return hit.text
        }
        // Otherwise the nearest text within a small radius (icon+label
        // buttons, where the click lands beside the words).
        let nearest = items.min {
            distance($0.center, point) < distance($1.center, point)
        }
        if let nearest, distance(nearest.center, point) < 60 {
            return nearest.text
        }
        return nil
    }

    /// Finds recorded text on screen now. Exact match first, then
    /// case-insensitive containment; duplicates resolve to the one
    /// nearest the recorded position hint.
    static func find(_ target: String, hint: CGPoint?,
                     in items: [ScreenTextItem]) -> CGPoint? {
        let exact = items.filter { $0.text == target }
        let pool = exact.isEmpty
            ? items.filter { $0.text.localizedCaseInsensitiveContains(target) }
            : exact
        guard !pool.isEmpty else { return nil }
        if let hint, pool.count > 1 {
            return pool.min { distance($0.center, hint) < distance($1.center, hint) }?.center
        }
        return pool.first?.center
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func captureMainDisplay() async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else { return nil }
            let filter = SCContentFilter(display: display, excludingWindows: [])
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
