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
        // Accessibility fails; the image anchor saves the click.
        // Single-click routine: the shared fixture's Publish step has only
        // an accessibility anchor, so it would (correctly) stop the plan.
        let clickOnly = Routine(name: "Fallback", steps: [
            .click(ClickStep(anchors: [.accessibility(role: "button", title: "New chapter"),
                                       .image(templateName: "new-chapter.png")])),
        ])
        let plan = try Planner().plan(routine: clickOnly, values: [:],
                                      resolver: FakeResolver(available: ["image"]))
        XCTAssertTrue(plan[0].description.contains("via image"))
    }

    func testRoutineJSONRoundTripAndApprovalDefault() throws {
        // A hand-written routine file may omit approvalRequired; decoding
        // must still gate the Publish click.
        let json = """
        {"name":"Publish chapter","variables":["title"],"steps":[
          {"click":{"_0":{"anchors":[
            {"accessibility":{"role":"button","title":"Publish"}}]}}}
        ]}
        """
        let decoded = try JSONDecoder().decode(Routine.self, from: Data(json.utf8))
        guard case .click(let click) = decoded.steps[0] else {
            return XCTFail("expected a click step")
        }
        XCTAssertTrue(click.approvalRequired)

        let reEncoded = try JSONEncoder().encode(decoded)
        XCTAssertEqual(try JSONDecoder().decode(Routine.self, from: reEncoded), decoded)
    }

    func testUnfindableElementStops() {
        XCTAssertThrowsError(try Planner().plan(routine: routine, values: ["title": "x"],
                                                resolver: FakeResolver(available: []))) {
            XCTAssertEqual($0 as? RobotError, .elementNotFound(step: 1))
        }
    }
}
