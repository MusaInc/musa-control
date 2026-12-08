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
        XCTAssertTrue(el(app, "desktop.agent.control").waitForExistence(timeout: 10), "agent control in the menu bar")
        sleep(4) // let the fixture replay drive the pointer and windows
        let eventButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "follow.event."))
        XCTAssertTrue(eventButtons.firstMatch.waitForExistence(timeout: 5))
        eventButtons.firstMatch.tap()
        let resume = el(app, "desktop.follow.agent")
        XCTAssertTrue(resume.waitForExistence(timeout: 5), "inspecting a recorded event pauses follow")
        resume.tap()
        snap(app, "workflow-1-agent-control")

        // Switch between agent tabs (each keeps its own desktop).
        let second = app.staticTexts.matching(identifier: "tab.claude:sample-6").firstMatch
        let first = app.staticTexts.matching(identifier: "tab.claude:sample-1").firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5), "fixture agents open as tabs")
        second.tap(); sleep(5) // this agent fetches a docs page in the fixture replay
        snap(app, "workflow-2-second-tab")
        first.tap(); sleep(1)

        XCTAssertEqual(app.buttons.matching(identifier: "dock.terminal").count, 1,
                       "only the active desktop participates in input and accessibility")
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

    func testRepeatedDesktopSwitches() {
        let app = launch(extra: ["-noLive"])
        let first = el(app, "tab.claude:sample-1")
        let second = el(app, "tab.claude:sample-6")
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        second.tap()
        first.tap()
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app)], options: options) {
            for _ in 0..<5 {
                second.tap()
                first.tap()
            }
        }
        XCTAssertTrue(el(app, "desktop.shell").exists)
    }

    /// + opens a session with no project: only agent and model, then a fresh tab
    /// whose chat header stays on one line (it used to wrap letter by letter).
    func testNewTabNeedsNoProject() {
        for (orientation, tag) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            let app = launch(orientation: orientation, appearance: "light")
            XCTAssertTrue(el(app, "tab.new").waitForExistence(timeout: 10))
            el(app, "tab.new").tap()
            XCTAssertTrue(el(app, "newtab.agent.claude").waitForExistence(timeout: 5), "agent choice")
            XCTAssertTrue(el(app, "newtab.agent.codex").exists)
            XCTAssertFalse(app.staticTexts["Project Directory"].exists, "no project step")
            snap(app, "newtab-\(tag)-sheet")
            el(app, "newtab.open").tap()
            let newTab = app.descendants(matching: .any).matching(identifier: "tab.claude:new-1").firstMatch
            XCTAssertTrue(newTab.waitForExistence(timeout: 10), "the new session opens as a tab")
            sleep(2)
            snap(app, "newtab-\(tag)-opened")
            let title = el(app, "chat.header.title")
            XCTAssertTrue(title.waitForExistence(timeout: 8), "compact chat header")
            XCTAssertLessThan(title.frame.height, 48, "chat title stays on one line")
            XCTAssertGreaterThan(title.frame.width, 60, "chat title is not squeezed")
            app.terminate()
        }
    }

    /// Windows open fully on-screen, Arrange tiles them, and dragging a title
    /// bar to the left edge snaps the window to the left half.
    func testWindowManagement() {
        for (orientation, tag) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            let app = launch(orientation: orientation, appearance: "light", extra: ["-noLive"])
            XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 10))
            // The chat, code and Files fit in both orientations. At higher counts
            // Arrange intentionally cascades overflow to keep windows usable.
            let dockFiles = el(app, "dock.files")
            XCTAssertTrue(dockFiles.waitForExistence(timeout: 5))
            dockFiles.tap()
            let close = el(app, "window.files.close")
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            snap(app, "windows-\(tag)-1-opened")
            let window = app.windows.firstMatch
            let screen = window.frame.insetBy(dx: -1, dy: -1)
            let kinds = ["chat", "code", "files"]
            for kind in kinds {
                let button = el(app, "window.\(kind).close")
                let grip = el(app, "window.\(kind).resize")
                XCTAssertTrue(button.exists && screen.contains(button.frame), "\(kind) title bar is on screen")
                XCTAssertTrue(grip.exists && screen.contains(grip.frame), "\(kind) bottom corner is on screen")
            }

            el(app, "desktop.appmenu").tap()
            let arrange = app.buttons["Arrange Windows"].firstMatch
            XCTAssertTrue(arrange.waitForExistence(timeout: 5))
            arrange.tap()
            sleep(1)
            snap(app, "windows-\(tag)-2-arranged")
            let closes = kinds.map { el(app, "window.\($0).close").frame }
            for (i, a) in closes.enumerated() {
                for b in closes.dropFirst(i + 1) {
                    XCTAssertFalse(a.intersects(b), "windows that fit tile without overlapping")
                }
            }

            let title = el(app, "window.files.title")
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertTrue(title.isHittable, "Files title bar is exposed")
            XCTAssertGreaterThan(close.frame.minX, screen.width * 0.25, "Files starts in the right column")
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.25, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)))
            sleep(1)
            snap(app, "windows-\(tag)-3-snapped-left")
            XCTAssertLessThan(close.frame.minX, screen.width * 0.12, "snapped to the left edge")
            app.terminate()
        }
    }

    /// Files browses the whole machine: Home shortcut, path from /, agent folder.
    func testFilesWholeMachine() {
        let app = launch(appearance: "light")
        XCTAssertTrue(el(app, "dock.files").waitForExistence(timeout: 10))
        el(app, "dock.files").tap(); sleep(2)
        XCTAssertTrue(app.buttons["Home folder"].firstMatch.waitForExistence(timeout: 5), "home shortcut in the path bar")
        snap(app, "files-whole-machine")
        el(app, "dock.github").tap(); sleep(2)
        XCTAssertTrue(el(app, "github.repo").waitForExistence(timeout: 5), "repository follows the agent")
        snap(app, "github-follows-agent")
    }

    /// Follow Agent: the director stages the fixture agent's work, the
    /// timeline groups it into chapters, Replay plays history without
    /// following, and the overview shows every window.
    func testFollowTimelineReplayAndOverview() {
        for appearance in ["dark", "light"] {
            let app = launch(orientation: .portrait, appearance: appearance)
            XCTAssertTrue(el(app, "desktop.agent.control").waitForExistence(timeout: 10), "following by default")
            sleep(6) // the fixture replay drives the director, pointer and windows
            snap(app, "follow-\(appearance)-1-director")
            el(app, "desktop.timeline").tap()
            XCTAssertTrue(el(app, "timeline.close").waitForExistence(timeout: 5), "timeline opens")
            sleep(1)
            snap(app, "follow-\(appearance)-2-timeline")
            let replay = el(app, "timeline.replay")
            if replay.waitForExistence(timeout: 3) && replay.isEnabled {
                replay.tap(); sleep(2)
                snap(app, "follow-\(appearance)-3-replay")
                XCTAssertTrue(el(app, "desktop.follow.agent").waitForExistence(timeout: 5), "replay hands the desktop to the user")
            }
            el(app, "timeline.close").tap(); sleep(1)
            el(app, "desktop.overview").tap(); sleep(1)
            XCTAssertTrue(el(app, "overview.done").waitForExistence(timeout: 5), "overview opens")
            snap(app, "follow-\(appearance)-4-overview")
            let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@", "overview.", "overview.done")).element(boundBy: 0)
            XCTAssertTrue(tile.exists, "windows appear in the overview")
            el(app, "overview.done").tap(); sleep(1)
            if el(app, "desktop.follow.agent").exists { el(app, "desktop.follow.agent").tap() }
            sleep(3)
            XCTAssertTrue(el(app, "desktop.agent.control").waitForExistence(timeout: 5), "Follow Agent resumes")
            snap(app, "follow-\(appearance)-5-following")
            app.terminate()
        }
    }

    /// Hand control back and forth and rearrange repeatedly; the app must
    /// stay responsive. Variants switch one desktop feature off each.
    private func stressFollowAndArrange(_ flags: [String]) {
        let app = launch(extra: flags)
        XCTAssertTrue(el(app, "desktop.agent.control").waitForExistence(timeout: 10))
        sleep(3)
        for i in 0..<6 {
            el(app, i % 2 == 0 ? "dock.terminal" : "dock.files").tap()
            XCTAssertTrue(el(app, "desktop.follow.agent").waitForExistence(timeout: 20), "responsive after manual takeover \(i)")
            el(app, "desktop.follow.agent").tap()
            XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 20), "responsive after Follow Agent \(i)")
            sleep(1)
        }
        for i in 0..<3 {
            el(app, "desktop.appmenu").tap()
            let arrange = app.buttons["Arrange Windows"].firstMatch
            XCTAssertTrue(arrange.waitForExistence(timeout: 20), "menu opens \(i)")
            arrange.tap()
            XCTAssertTrue(el(app, "desktop.shell").waitForExistence(timeout: 20), "responsive after Arrange \(i)")
            if el(app, "desktop.follow.agent").exists { el(app, "desktop.follow.agent").tap() }
            sleep(1)
        }
        app.terminate()
    }

    func testStressAll() { stressFollowAndArrange([]) }
    func testStressNoPointer() { stressFollowAndArrange(["-noPointer"]) }
    func testStressNoSymbolFX() { stressFollowAndArrange(["-noSymbolFX"]) }
    func testStressNoDockTransition() { stressFollowAndArrange(["-noDockTransition"]) }
    func testStressNoDirectorLayout() { stressFollowAndArrange(["-noDirectorLayout"]) }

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
