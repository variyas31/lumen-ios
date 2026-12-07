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
                app.buttons.matching(identifier: "closeStory").firstMatch.tap()
            }
            for (i, tab) in ["Explore", "Finance", "Saved", "Settings"].enumerated() {
                let b = app.tabBars.buttons[tab]
                if b.waitForExistence(timeout: 5) { b.tap(); snap(app, "\(v.name)-0\(i + 3)-\(tab.lowercased())") }
            }
            if app.buttons["Reading"].firstMatch.exists {
                app.buttons["Reading"].firstMatch.tap()
                snap(app, "\(v.name)-07-settings-reading")
            }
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
