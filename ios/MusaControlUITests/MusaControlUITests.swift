import XCTest

/// Drives the simplified iPad app with fixture data captured from the real
/// gateway and saves screenshots of Agents, Terminal, Files, Settings and
/// contextual sheets for visual review.
final class MusaControlUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    func launch(orientation: UIDeviceOrientation = .landscapeLeft, appearance: String = "dark", extra: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-appearance", appearance, "-desktop.active", "NO"] + extra
        app.launch()
        XCUIDevice.shared.orientation = orientation
        let landscape = orientation == .landscapeLeft || orientation == .landscapeRight
        let settled = NSPredicate { _, _ in
            let frame = app.windows.firstMatch.frame
            return frame.width > 0 && (landscape ? frame.width > frame.height : frame.height > frame.width)
        }
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 10) == .completed)
        return app
    }

    func snap(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Multi-Agent Desktop Environment renders cleanly in both orientations and appearances.
    func testAgentsCenterpiece() {
        for (orientation, tag) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            for appearance in ["dark", "light"] {
                let app = launch(orientation: orientation, appearance: appearance)
                XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 10), "desktop shell")
                XCTAssertTrue(el(app, "tab.new").waitForExistence(timeout: 8), "new tab button")
                sleep(3)
                snap(app, "\(tag)-\(appearance)-desktop")
                app.terminate()
            }
        }
    }

    func testLiveWorkOpensNativeChatGPTBrowser() {
        let app = launch(extra: ["-live-work"])
        let browser = app.buttons["Open ChatGPT"].firstMatch
        XCTAssertTrue(browser.waitForExistence(timeout: 10))
        browser.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15))
        snap(app, "studio-native-chatgpt-browser")
    }

    /// Dock applications open inside the active Virtual Desktop.
    func testFourSections() {
        let app = launch()
        XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 10))
        for dockId in ["dock.code", "dock.terminal", "dock.files", "dock.photos", "dock.github", "dock.browser", "dock.chat"] {
            let b = el(app, dockId)
            if b.waitForExistence(timeout: 5) {
                b.tap(); sleep(1)
                snap(app, "desktop-\(dockId)")
            }
        }
    }

    /// The full desktop loop: tabs switch independently, a dock click takes Manual
    /// Control, Follow Agent hands control back, the browser navigates, windows
    /// move and resize, and the agent's (fixture) activity keeps animating.
    func testDesktopWorkflow() {
        let app = launch()
        XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 10))
        XCTAssertTrue(el(app, "desktop.agent.status").waitForExistence(timeout: 10), "agent status in the menu bar")
        sleep(4) // let the fixture replay drive the pointer and windows
        snap(app, "workflow-1-agent-control")

        // Switch between agent tabs (each keeps its own desktop).
        let second = app.staticTexts.matching(identifier: "tab.claude:sample-6").firstMatch
        let first = app.staticTexts.matching(identifier: "tab.claude:sample-1").firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), "fixture agents open as tabs")
        second.tap(); sleep(5) // this agent fetches a docs page in the fixture replay
        snap(app, "workflow-2-second-tab")
        first.tap(); sleep(1)

        // A dock click is a manual takeover; Follow Agent returns control.
        el(app, "dock.terminal").tap(); sleep(1)
        XCTAssertTrue(el(app, "desktop.follow.agent").waitForExistence(timeout: 5), "manual control shows Follow Agent")
        snap(app, "workflow-3-manual-terminal")
        el(app, "desktop.follow.agent").tap(); sleep(1)
        XCTAssertTrue(el(app, "desktop.agent.control").waitForExistence(timeout: 5), "back under agent control")

        // Browser: type an address with the keyboard and load it.
        el(app, "dock.browser").tap(); sleep(1)
        let address = el(app, "browser.address")
        if address.waitForExistence(timeout: 5) {
            address.tap()
            address.typeText("https://www.swift.org\n")
            XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15), "page loads in the desktop browser")
            sleep(3)
            snap(app, "workflow-4-browser")
        }

        // Resize the focused window from its corner handle.
        let handle = el(app, "window.browser.resize")
        if handle.waitForExistence(timeout: 3) {
            let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -120, dy: -60)))
            sleep(1)
            snap(app, "workflow-5-resized")
        }

        // Back to following: the fixture agent keeps working on the desktop.
        if el(app, "desktop.follow.agent").exists { el(app, "desktop.follow.agent").tap() }
        sleep(6)
        snap(app, "workflow-6-following-again")
    }

    /// Physical keyboard navigation: ⌘T opens new desktop tab sheet, ⌘K opens quick switcher.
    func testKeyboardShortcuts() {
        let app = launch()
        XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 10))
        app.typeKey("k", modifierFlags: .command); sleep(1)
        snap(app, "keyboard-switcher")
    }

    /// Machines & AI sheet opens from the bottom of the rail.
    func testMachinesSheet() {
        let app = launch()
        el(app, "machine.switcher").tap()
        XCTAssertTrue(app.staticTexts["Musa Studios VPS"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Claude Code"].waitForExistence(timeout: 8))
        snap(app, "machines-sheet")
        app.buttons["Done"].firstMatch.tap()
    }

    /// First run for a new user: welcome → add a computer → SSH form.
    func testOnboardingAndAddComputer() {
        for appearance in ["light", "dark"] {
            let app = launch(appearance: appearance, extra: ["-onboarding"])
            XCTAssertTrue(app.buttons["welcome.ssh"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["welcome.email"].exists)
            snap(app, "onboarding-welcome-\(appearance)")
            if appearance == "light" {
                app.buttons["welcome.ssh"].tap()
                XCTAssertTrue(app.buttons["add.linux"].waitForExistence(timeout: 5))
                app.buttons["add.linux"].tap()
                XCTAssertTrue(app.textFields["ssh.host"].waitForExistence(timeout: 5))
                snap(app, "onboarding-ssh")
            }
            app.terminate()
        }
    }
}
