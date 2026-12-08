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

    /// Bottom tab bar on a phone; on the unfolded Duo the same tabs can appear as a top bar or sidebar.
    func tab(_ name: String) {
        let bar = app.tabBars.buttons[name]
        if bar.waitForExistence(timeout: 5) { bar.tap(); return }
        let any = app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(any, "No \(name) tab")
        any?.tap()
    }

    /// Scrolls the frontmost list until the element is on screen.
    @discardableResult
    func reveal(_ element: XCUIElement, maxSwipes: Int = 6) -> Bool {
        if element.waitForExistence(timeout: 3), element.isHittable { return true }
        for _ in 0..<maxSwipes {
            app.swipeUp(velocity: .slow)
            if element.exists && element.isHittable { return true }
        }
        return element.exists
    }

    /// A deliberate full-height drag, like a thumb flicking to the next card.
    func flickToNextCard() {
        // Aim at the deck's column: on the unfolded Duo the screen centre is the reader pane.
        let card = currentHeadline()
        let width = max(1, app.frame.width)
        let dx = card.exists && card.frame.width > 0 ? card.frame.midX / width : 0.5
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.78))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.12))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    override func tearDown() {
        // On failure, print what was on screen so CI logs show why.
        if let run = testRun, run.failureCount > 0, let app {
            print("UI-HIERARCHY-BEGIN\n" + String(app.debugDescription.prefix(8000)) + "\nUI-HIERARCHY-END")
        }
        super.tearDown()
    }

    // MARK: Tests

    func testSwipeUpMovesToNextStory() {
        app.launch()
        let first = currentHeadline().label
        flickToNextCard()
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
        _ = headline
        tab("Library")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(app.staticTexts["Nothing saved yet"].exists, "Saved should list the story, not the empty state")
        XCTAssertGreaterThan(app.cells.count + app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'iPhone'")).count, 0)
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
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
    }

    func testOpenStoryAndClose() {
        app.launch()
        _ = currentHeadline()
        hittable("openStoryButton").tap()
        XCTAssertTrue(app.staticTexts["Timeline"].waitForExistence(timeout: 5), "Story detail should show its timeline")
        // Phone: the story opens in a sheet with a close button. Wide layouts (unfolded Duo) show
        // it in the reader pane beside the deck, so there is no sheet to close.
        let close = app.descendants(matching: .any).matching(identifier: "closeStory").firstMatch
        if close.waitForExistence(timeout: 2) { hittable("closeStory").tap() }
        XCTAssertTrue(currentHeadline().exists)
    }

    func testChangeSettings() {
        app.launch()
        _ = currentHeadline()
        hittable("profileButton").tap()
        let reading = app.buttons["settings-Reading"].firstMatch
        XCTAssertTrue(reveal(reading), "No Reading row in Settings")
        reading.tap()

        // Summary style: pick "Bullet points".
        let style = app.buttons["summaryStylePicker"].firstMatch
        XCTAssertTrue(reveal(style), "No Summary style picker")
        style.tap()
        let bullets = app.buttons["Bullet points"].firstMatch
        XCTAssertTrue(bullets.waitForExistence(timeout: 5))
        bullets.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bullet points'")).firstMatch.waitForExistence(timeout: 5))

        // Turn off the "Up next" bar and check the feed no longer shows it.
        let upNext = app.switches["upNextToggle"].firstMatch
        XCTAssertTrue(reveal(upNext), "No Up next toggle")
        upNext.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(upNext.value as? String, "0")
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap() }
        let done = app.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() } else { app.swipeDown(velocity: .fast) }
        _ = currentHeadline()
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Up next'")).firstMatch.exists)
    }

    // Audit: rotating used to lose the story; wide layouts opened a sheet on top of the reader.
    func testRotationKeepsTheSameStory() {
        app.launch()
        _ = currentHeadline()
        flickToNextCard()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let portraitHeadline = currentHeadline().label
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        // Whatever the landscape layout (headline list + reader on a phone, deck + reader on the
        // unfolded Duo), the same story is still on screen, and no sheet or close button covers it.
        let same = app.staticTexts.matching(NSPredicate(format: "label == %@", portraitHeadline)).firstMatch
        XCTAssertTrue(same.waitForExistence(timeout: 5), "Rotation should keep the story that was on screen")
        XCTAssertFalse(app.buttons["closeStory"].exists, "No sheet over the reader pane")
        // Where landscape shows the headline list, pick another headline and rotate back:
        // the deck lands on it.
        let rows = app.descendants(matching: .any).matching(identifier: "headlineRow").allElementsBoundByIndex.filter { $0.isHittable }
        guard rows.count > 1, let other = rows.last else { return }
        other.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertNotEqual(currentHeadline().label, portraitHeadline, "Portrait should continue from the story picked in landscape")
    }

    func testAskAnswersWithSourcesAndRemembersContext() {
        app.launch()
        _ = currentHeadline()
        tab("Ask")
        let field = app.descendants(matching: .any).matching(identifier: "askField").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("What did Apple launch?\n")
        let citation = app.descendants(matching: .any).matching(identifier: "askCitation").firstMatch
        XCTAssertTrue(citation.waitForExistence(timeout: 15), "Answers list their sources")
        // Test mode has AI off: the reason is stated, not hidden.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "askLimitation").firstMatch.exists)
        // A follow-up keeps the topic.
        field.tap()
        field.typeText("Why does that matter?")
        app.buttons["askSend"].tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let foldable = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'fold'"))
        XCTAssertGreaterThanOrEqual(foldable.count, 2, "Follow-up answer should still be about the foldable iPhone")
    }

    func testAskCanChangeTheApp() {
        app.launch()
        _ = currentHeadline()
        tab("Ask")
        let field = app.descendants(matching: .any).matching(identifier: "askField").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Show me less sport\n")
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Showing less Sport'")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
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
