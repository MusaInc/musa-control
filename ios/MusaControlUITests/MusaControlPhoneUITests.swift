import XCTest

/// iPhone uses the session desktop with one focused app.
final class MusaControlPhoneUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone-only layout tests")
    }

    func launch(orientation: UIDeviceOrientation = .portrait, appearance: String = "dark", extra: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-appearance", appearance, "-desktop.active", "NO"] + extra
        app.launch()
        return app
    }

    func snap(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "iphone-" + name
        a.lifetime = .keepAlways
        add(a)
    }

    func testTabs() {
        for appearance in ["dark", "light"] {
            let app = launch(appearance: appearance)
            for kind in ["chat", "terminal", "files", "browser"] {
                let button = app.buttons["dock." + kind]
                XCTAssertTrue(button.waitForExistence(timeout: 8), "dock." + kind)
                button.tap()
                snap(app, "\(appearance)-\(kind)")
            }
            app.terminate()
        }
    }

    func testNewSessionChooser() {
        let app = launch()
        let add = app.buttons["tab.new"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        XCTAssertTrue(app.buttons["newtab.agent.codex"].waitForExistence(timeout: 5))
        snap(app, "new-session")
    }

    func testLandscape() {
        let app = launch(orientation: .landscapeLeft)
        sleep(3)
        snap(app, "landscape-agents")
        XCUIDevice.shared.orientation = .portrait
    }
}
