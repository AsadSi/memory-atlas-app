import XCTest

/// Walks the main flows on a vault copied into the simulator and keeps a screenshot of each step.
final class FlowTests: XCTestCase {
    private func snap(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        sleep(4)
        return app
    }

    private func button(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func keyboardGone(_ app: XCUIApplication) -> Bool {
        app.keyboards.element.waitForNonExistence(timeout: 2)
    }

    @MainActor
    func testFlows() throws {
        let app = launch()
        snap(app, "1-atlas")

        // Search lights up the sky.
        app.buttons["Search"].tap()
        app.typeText("blender")
        sleep(2)
        snap(app, "2-search")
        button(app, "SHOW").tap()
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

        // Link to several at once.
        app.buttons["+ LINK TO…"].tap()
        sleep(1)
        snap(app, "8-link-picker")
        app.textFields.firstMatch.tap()
        app.typeText("rules")
        let rows = app.scrollViews.buttons.matching(NSPredicate(format: "label CONTAINS '·'"))
        rows.element(boundBy: 0).tap()
        rows.element(boundBy: 1).tap()
        snap(app, "9-link-two-picked")
        app.buttons["LINK 2"].tap()
        sleep(1)
        snap(app, "10-linked")

        // Pin it: it shows up under Pinned in the Library (and in the vault's shared state file).
        app.buttons["Pin"].tap()
        XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout: 2))
        app.swipeDown(velocity: .fast)
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'LIBRARY'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["PINNED"].waitForExistence(timeout: 3))
        snap(app, "11-pinned")
    }

    /// The type row: tap to solo, tap again for everything, hold to hide one.
    @MainActor
    func testTypeFilter() throws {
        let app = launch()
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'ATLAS'")).firstMatch.tap()
        let memories = button(app, "Memories,")
        XCTAssertTrue(memories.waitForExistence(timeout: 3))
        memories.tap()
        sleep(1)
        snap(app, "filter-1-solo-memories")
        XCTAssertTrue(button(app, "Everything,").label.contains("/"))
        memories.tap()
        sleep(1)
        XCTAssertFalse(button(app, "Everything,").label.contains("/"))

        button(app, "History,").press(forDuration: 1)
        app.buttons["Hide History"].tap()
        sleep(1)
        snap(app, "filter-2-history-hidden")
        XCTAssertTrue(button(app, "History,").label.hasSuffix("hidden"))

        // The Library honours the same filter.
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'LIBRARY'")).firstMatch.tap()
        sleep(1)
        snap(app, "filter-3-library")
        button(app, "Everything,").tap()
        sleep(1)
    }

    /// Every field lets go of the keyboard: a Done key, tapping away, scrolling. Drafts survive.
    @MainActor
    func testKeyboardNeverTraps() throws {
        let app = launch()

        // Search: Done hides the keyboard but keeps the results up.
        app.buttons["Search"].tap()
        app.typeText("rules")
        snap(app, "kb-1-search-done-key")
        app.buttons["Hide keyboard"].tap()
        XCTAssertTrue(keyboardGone(app))
        snap(app, "kb-2-search-no-keyboard")
        // Tap away closes search; reopening brings the query back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        sleep(1)
        app.buttons["Search"].tap()
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "rules")
        app.buttons["Close search"].tap()

        // New note: tap away keeps the draft.
        app.buttons["New note"].tap()
        app.typeText("half a thought")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertTrue(keyboardGone(app))
        XCTAssertTrue(app.buttons["New note, draft kept"].waitForExistence(timeout: 2))
        snap(app, "kb-3-capture-draft-kept")
        app.buttons["New note, draft kept"].tap()
        XCTAssertEqual(app.textViews.firstMatch.value as? String, "half a thought")
        app.buttons["Hide keyboard"].tap()
        XCTAssertTrue(keyboardGone(app))

        // Library filter: scrolling puts the keyboard away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'LIBRARY'")).firstMatch.tap()
        sleep(1)
        app.textFields.firstMatch.tap()
        app.typeText("a")
        let list = app.scrollViews["library"]
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        snap(app, "kb-lib-after-swipe")
        XCTAssertTrue(keyboardGone(app))

        // Editor: every field can be left, and the form scrolls with the keyboard up.
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'ATLAS'")).firstMatch.tap()
        sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New note'")).firstMatch.press(forDuration: 1)
        app.buttons["New memory, any type"].tap()
        sleep(1)
        app.typeText("Keyboard test")
        snap(app, "kb-4-editor-title")
        app.keyboards.buttons["next"].firstMatch.tap()  // title → body
        app.typeText("line one\nline two\nline three")
        snap(app, "kb-5-editor-body")
        app.buttons["Hide keyboard"].tap()
        XCTAssertTrue(keyboardGone(app))
        snap(app, "kb-6-editor-no-keyboard")
        app.textFields["Memory titles, separated by commas"].tap()
        sleep(1)
        // The field clears the keyboard and its Done key.
        XCTAssertLessThan(app.textFields["Memory titles, separated by commas"].frame.maxY, app.keyboards.element.frame.minY - 40)
        snap(app, "kb-7-editor-connect")
        app.staticTexts["NEW MEMORY"].tap()  // tap outside the fields
        XCTAssertTrue(keyboardGone(app))
        // Cancelling with typed text warns first instead of dropping it; a second tap discards.
        app.buttons["CANCEL"].tap()
        XCTAssertTrue(app.buttons["DISCARD?"].waitForExistence(timeout: 2))
        snap(app, "kb-8-discard-asks")
        app.buttons["DISCARD?"].tap()
        XCTAssertTrue(app.buttons["Search"].waitForExistence(timeout: 3))
    }

    /// Writing two notes days apart puts both in one collection, found by its name. Works on an empty vault.
    @MainActor
    func testNewNotesSortThemselves() throws {
        let app = launch()
        for text in ["watch naruto", "watch one piece"] {
            button(app, "New note").tap()
            app.typeText(text)
            app.buttons["Save note"].tap()
            sleep(1)
        }
        snap(app, "notes-1-saved")
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Watch list' AND label CONTAINS 'NOTES'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        XCTAssertTrue(card.label.contains("watch one piece") && card.label.contains("watch naruto"))
        card.tap()
        sleep(1)
        snap(app, "notes-2-collection")
        app.buttons["‹ ALL NOTES"].tap()
        // One search: the bottom bar filters the Notes page in place.
        app.buttons["Search"].tap()
        app.typeText("watch list")
        sleep(1)
        snap(app, "notes-3-search-collection")
        XCTAssertTrue(app.staticTexts["WATCH LIST"].exists)
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'watch naruto'")).firstMatch.isHittable)
    }

    /// Works on any vault (empty, 500 notes, the real one): the screens a person sees, for looking at.
    @MainActor
    func testTourAnyVault() throws {
        let app = launch()
        snap(app, "tour-1-atlas")
        app.buttons["Search"].tap()
        app.typeText("a")
        sleep(1)
        snap(app, "tour-2-search")
        app.buttons["Close search"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'LIBRARY'")).firstMatch.tap()
        sleep(1)
        snap(app, "tour-3-library")
        app.scrollViews["library"].swipeUp()
        sleep(1)
        snap(app, "tour-4-library-scrolled")
        let card = app.scrollViews["library"].buttons.matching(NSPredicate(format: "label CONTAINS '·'")).firstMatch
        if card.exists {
            card.tap()
            sleep(2)
            snap(app, "tour-5-note")
            app.buttons["Edit memory"].tap()
            sleep(1)
            snap(app, "tour-6-editor")
            app.buttons["CANCEL"].tap()
        }
    }
}
