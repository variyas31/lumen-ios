import XCTest

/// Captures every main screen in light, dark and very large text, on whatever simulator runs it.
/// CI uploads them as an artifact so layout breaks can be seen without a phone.
/// Names: <variant>-<nn>-<screen>.png
@MainActor
final class ScreenshotTests: XCTestCase {
    struct Variant { let name: String; let args: [String] }
    let variants: [Variant] = [
        Variant(name: "light", args: ["-UITestAppearance", "light"]),
        Variant(name: "dark", args: ["-UITestAppearance", "dark"]),
        Variant(name: "largetext", args: ["-UITestAppearance", "light",
                                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]),
    ]

    override func setUp() { continueAfterFailure = true }

    func snap(_ app: XCUIApplication, _ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))     // let animations settle
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func launch(_ v: Variant, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestMode", "-UITestNoTips"] + v.args + extra
        app.launch()
        return app
    }

    func testAllScreens() {
        for v in variants {
            var app = launch(v)
            _ = app.staticTexts.matching(identifier: "storyHeadline").firstMatch.waitForExistence(timeout: 15)
            snap(app, "\(v.name)-01-feed")

            let open = app.buttons.matching(identifier: "openStoryButton").allElementsBoundByIndex.first { $0.isHittable }
            if let open {
                open.tap()
                _ = app.staticTexts["Timeline"].waitForExistence(timeout: 5)
                snap(app, "\(v.name)-02-story")
                let close = app.buttons.matching(identifier: "closeStory").firstMatch
                if close.waitForExistence(timeout: 3) { close.tap() } else { app.swipeDown(velocity: .fast) }
            }
            for (i, tab) in ["Explore", "Ask", "Library"].enumerated() {
                let bar = app.tabBars.buttons[tab]
                let b = bar.waitForExistence(timeout: 3) ? bar : app.buttons.matching(NSPredicate(format: "label == %@", tab)).firstMatch
                if b.exists { b.tap(); snap(app, "\(v.name)-0\(i + 3)-\(tab.lowercased())") }
            }
            let profile = app.buttons.matching(identifier: "profileButton").allElementsBoundByIndex.first { $0.isHittable }
            profile?.tap()
            snap(app, "\(v.name)-06-settings")
            if app.buttons["settings-Reading"].firstMatch.waitForExistence(timeout: 3) {
                app.buttons["settings-Reading"].firstMatch.tap()
                snap(app, "\(v.name)-07-settings-reading")
            }
            app.terminate()

            // Landscape: headline list + reader.
            app = launch(v)
            _ = app.staticTexts.matching(identifier: "storyHeadline").firstMatch.waitForExistence(timeout: 15)
            XCUIDevice.shared.orientation = .landscapeLeft
            snap(app, "\(v.name)-11-landscape")
            XCUIDevice.shared.orientation = .portrait
            app.terminate()

            app = launch(v, extra: ["-UITestOnboarding"])
            _ = app.buttons["Get started"].waitForExistence(timeout: 10)
            snap(app, "\(v.name)-08-onboarding-welcome")
            app.buttons["Get started"].tap()
            snap(app, "\(v.name)-09-onboarding-topics")
            app.terminate()

            app = launch(v, extra: ["-UITestEmpty"])
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            snap(app, "\(v.name)-10-empty-feed")
            app.terminate()
        }
    }
}
