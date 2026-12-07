import XCTest

/// End-to-end checks of the core loop on a simulator, against fixture news (no network):
/// swipe the feed, open a story, save it, teach "less like this", change settings, onboard.
@MainActor
final class LumenUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestMode", "-UITestNoTips", "-UITestAppearance", "light"]
    }

    // MARK: Helpers

    /// The headline of the card currently on screen.
    func currentHeadline(timeout: TimeInterval = 15) -> XCUIElement {
        let query = app.staticTexts.matching(identifier: "storyHeadline")
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: timeout), "Feed never showed a story")
        let deadline = Date().addingTimeInterval(5)
        repeat {
            if let hit = query.allElementsBoundByIndex.first(where: { $0.isHittable }) { return hit }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return query.firstMatch
    }

    func hittable(_ id: String) -> XCUIElement {
        let q = app.descendants(matching: .any).matching(identifier: id)
        _ = q.firstMatch.waitForExistence(timeout: 10)
        return q.allElementsBoundByIndex.first(where: { $0.isHittable }) ?? q.firstMatch
    }

    func tab(_ name: String) {
        let button = app.tabBars.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No \(name) tab")
        button.tap()
    }

    // MARK: Tests

    func testSwipeUpMovesToNextStory() {
        app.launch()
        let first = currentHeadline().label
        app.swipeUp(velocity: .fast)
        let deadline = Date().addingTimeInterval(5)
        var now = first
        while now == first && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            now = currentHeadline().label
        }
        XCTAssertNotEqual(first, now, "Swiping up should show the next story")
    }

    func testSaveButtonSavesAndShowsInSaved() {
        app.launch()
        let headline = currentHeadline().label
        let save = hittable("saveButton")
        XCTAssertEqual(save.label, "Save")
        save.tap()
        XCTAssertTrue(hittable("saveButton").label == "Remove from saved"
                      || app.buttons["Remove from saved"].waitForExistence(timeout: 3))
        tab("Saved")
        let predicate = NSPredicate(format: "label CONTAINS %@", String(headline.prefix(24)))
        XCTAssertTrue(app.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: 5),
                      "Saved story should be listed in Saved")
    }

    func testDoubleTapSaves() {
        app.launch()
        currentHeadline().doubleTap()
        XCTAssertTrue(app.buttons["Remove from saved"].waitForExistence(timeout: 5), "Double-tap should save the story")
    }

    func testSwipeRightShowsLessWithUndo() {
        app.launch()
        let card = currentHeadline()
        card.swipeRight(velocity: .fast)
        let toast = app.staticTexts["Showing less like this"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "Swipe right should offer 'Showing less like this'")
        XCTAssertTrue(app.buttons["Undo"].exists)
        app.buttons["Undo"].tap()
    }

    func testOpenStoryAndClose() {
        app.launch()
        _ = currentHeadline()
        hittable("openStoryButton").tap()
        XCTAssertTrue(app.staticTexts["Timeline"].waitForExistence(timeout: 5), "Story detail should show its timeline")
        hittable("closeStory").tap()
        XCTAssertTrue(currentHeadline().exists)
    }

    func testChangeSettings() {
        app.launch()
        _ = currentHeadline()
        tab("Settings")
        app.buttons["Reading"].firstMatch.tap()

        // Summary style: pick "Bullet points".
        let style = app.buttons["Summary style"].firstMatch
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let bullets = app.buttons["Bullet points"].firstMatch
        XCTAssertTrue(bullets.waitForExistence(timeout: 5))
        bullets.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bullet points'")).firstMatch.waitForExistence(timeout: 5))

        // Turn off the "Up next" bar and check the feed no longer shows it.
        let upNext = app.switches["Show the next headline at the bottom"].firstMatch
        XCTAssertTrue(upNext.waitForExistence(timeout: 5))
        upNext.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(upNext.value as? String, "0")
        tab("Feed")
        _ = currentHeadline()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Up next'")).firstMatch.exists)
    }

    func testOnboardingToFeed() {
        app.launchArguments += ["-UITestOnboarding"]
        app.launch()
        let start = app.buttons["Get started"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let tech = app.buttons["topic-technology"]
        XCTAssertTrue(tech.waitForExistence(timeout: 5))
        tech.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue'")).firstMatch.tap()
        let reading = app.buttons["startReading"]
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        reading.tap()
        XCTAssertTrue(currentHeadline().exists)
    }
}
