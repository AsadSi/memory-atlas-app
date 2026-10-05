import XCTest

/// Walks the main flows on a vault copied into the simulator and keeps a screenshot of each step.
final class FlowTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    @MainActor
    func testFlows() throws {
        let app = XCUIApplication()
        app.launch()
        sleep(4)
        snap(app, "1-atlas")

        // Search lights up the sky.
        app.buttons["Search"].tap()
        app.typeText("blender")
        sleep(2)
        snap(app, "2-search")
        app.buttons["SHOW 8 ON MAP"].firstMatch.tap()
        sleep(1)
        snap(app, "3-kept")

        // Library → open a memory in the sheet.
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'LIBRARY'")).firstMatch.tap()
        sleep(1)
        snap(app, "4-library")
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'ask-dont-guess'")).firstMatch.tap()
        sleep(2)
        snap(app, "5-note")
        app.buttons["Show on map"].tap()
        sleep(2)
        snap(app, "6-on-map")
        app.buttons["Edit memory"].tap()
        sleep(1)
        snap(app, "7-editor")
        app.buttons["CANCEL"].tap()
        sleep(1)

        // Capture a line, then delete and undo a memory.
        app.swipeDown(velocity: .fast)
        app.buttons["Capture"].tap()
        app.typeText("zz phone capture test\n")
        sleep(1)
        snap(app, "8-captured")
    }
}
