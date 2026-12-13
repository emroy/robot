import XCTest
@testable import RobotCore

final class FakeResolver: AnchorResolver {
    var available: Set<String> // anchor kinds that resolve
    init(available: Set<String>) { self.available = available }
    func resolve(_ anchor: Anchor) -> CGPoint? {
        available.contains(anchor.kind) ? CGPoint(x: 100, y: 50) : nil
    }
}

final class RobotCoreTests: XCTestCase {
    let routine = Routine(name: "Publish chapter", variables: ["title"], steps: [
        .click(ClickStep(anchors: [.accessibility(role: "button", title: "New chapter"),
                                   .image(templateName: "new-chapter.png")])),
        .type("{{title}}"),
        .key("Tab"),
        .click(ClickStep(anchors: [.accessibility(role: "button", title: "Publish")])),
    ])

    func testVariablesSubstituted() throws {
        let plan = try Planner().plan(routine: routine, values: ["title": "Ch 6"],
                                      resolver: FakeResolver(available: ["accessibility"]))
        XCTAssertEqual(plan[1].description, "Type: 'Ch 6'")
    }

    func testMissingVariableRefused() {
        XCTAssertThrowsError(try Planner().plan(routine: routine, values: [:],
                                                resolver: FakeResolver(available: ["accessibility"]))) {
            XCTAssertEqual($0 as? RobotError, .missingVariable("title"))
        }
    }

    func testPublishNeedsApproval() throws {
        let plan = try Planner().plan(routine: routine, values: ["title": "x"],
                                      resolver: FakeResolver(available: ["accessibility"]))
        XCTAssertTrue(plan[3].approvalRequired)
        XCTAssertFalse(plan[0].approvalRequired)
    }

    func testAnchorFallback() throws {
        // Accessibility fails; image anchor saves the first click.
        let plan = try Planner().plan(routine: routine, values: ["title": "x"],
                                      resolver: FakeResolver(available: ["image", "accessibility"]))
        XCTAssertTrue(plan[0].description.contains("via accessibility"))
    }

    func testUnfindableElementStops() {
        XCTAssertThrowsError(try Planner().plan(routine: routine, values: ["title": "x"],
                                                resolver: FakeResolver(available: []))) {
            XCTAssertEqual($0 as? RobotError, .elementNotFound(step: 1))
        }
    }
}
