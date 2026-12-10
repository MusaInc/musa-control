import XCTest
import UIKit
import CryptoKit
@testable import MusaControl

final class ModelDecodingTests: XCTestCase {
    /// Every fixture was captured from the real gateway; the app's models must decode all of them.
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: AppModel.self).url(forResource: name, withExtension: "json", subdirectory: "Fixtures"), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }
    func decode<T: Decodable>(_ t: T.Type, _ name: String) throws -> T { try JSONDecoder().decode(T.self, from: fixture(name)) }

    func testGatewayResponsesDecode() throws {
        let o = try decode(Overview.self, "overview")
        XCTAssertFalse(o.system.services.isEmpty)
        XCTAssertFalse(try decode([Project].self, "projects").isEmpty)
        let agents = try decode([Agent].self, "agents")
        XCTAssertFalse(agents.isEmpty)
        _ = try decode([TimelineEvent].self, "agent-timeline")
        _ = try decode([TimelineEvent].self, "timeline")
        _ = try decode(ScreenCapture.self, "agent-screen")
        let d = try decode(ProjectDetail.self, "project-detail")
        XCTAssertFalse(d.commands.isEmpty)
        _ = try decode(DirListing.self, "files")
        _ = try decode(FileContent.self, "file")
        _ = try decode(GitStatus.self, "git-status")
        _ = try decode([Commit].self, "git-log")
        _ = try decode([Branch].self, "git-branches")
        _ = try decode(DiffResponse.self, "git-diff")
        _ = try decode([Revision].self, "revisions")
        _ = try decode(PreviewsResponse.self, "previews")
        _ = try decode([Screenshot].self, "screenshots")
        _ = try decode([Display].self, "displays")
        _ = try decode(TmuxList.self, "tmux")
        _ = try decode([DeviceRow].self, "devices")
        _ = try decode([WorkflowRun].self, "runs")
        _ = try decode(Me.self, "me")
    }
}

final class ParserTests: XCTestCase {
    func testSSEParserDispatchesEvents() {
        var p = SSEParser()
        XCTAssertNil(p.feed(line: "id: 42"))
        XCTAssertNil(p.feed(line: "event: agent.edit"))
        XCTAssertNil(p.feed(line: "data: {\"a\":1}"))
        let m = p.feed(line: "")
        XCTAssertEqual(m, SSEParser.Message(id: "42", event: "agent.edit", data: "{\"a\":1}"))
        XCTAssertNil(p.feed(line: ": ping"))
        XCTAssertNil(p.feed(line: ""))
    }

    func testDiffParserNumbersLines() {
        let diff = """
        diff --git a/src/app.js b/src/app.js
        --- a/src/app.js
        +++ b/src/app.js
        @@ -1,3 +1,3 @@
         one
        -two
        +TWO
         three
        """
        let files = DiffParser.parse(diff)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0].path, "src/app.js")
        XCTAssertEqual(files[0].added, 1)
        XCTAssertEqual(files[0].removed, 1)
        let added = files[0].lines.first { $0.kind == .added }
        XCTAssertEqual(added?.newNo, 2)
        XCTAssertEqual(files[0].lines.first { $0.kind == .removed }?.oldNo, 2)
    }

    func testHighlighterHandlesAllLanguages() {
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for p in ["a.swift", "a.gd", "a.py", "a.json", "a.html", "a.css", "a.sh", "a.md", "a.ts"] {
            let s = SyntaxHighlighter.highlight("let x = \"str\" // comment\n# hash\n/* block */ 42", path: p, font: font)
            XCTAssertGreaterThan(s.length, 0)
        }
    }
}

final class SSHKeyTests: XCTestCase {
    // Vector generated with ssh-keygen -t ed25519 on the VPS.
    let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDmGv2lWwJ49Ematqv9+TlVJj7gX8zd0S/FwAJHKK8l/ vector"
    let fp = "SHA256:ia+hXQvEDUEYmL88G/SF3yoIA9j+w8BosPcSLavKk9s"

    func testFingerprintMatchesSSHKeygen() { XCTAssertEqual(SSHKeys.fingerprint(openSSH: pub), fp) }

    func testPublicBlobMatchesOpenSSHWireFormat() throws {
        let blob = try XCTUnwrap(Data(base64Encoded: String(pub.split(separator: " ")[1])))
        let raw = blob.suffix(32)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        XCTAssertEqual(SSHKeys.publicBlob(key), blob)
    }
}

final class LayoutTests: XCTestCase {
    func testNormaliseKeepsFractionsValid() {
        var l = WorkspaceLayout.standard(portrait: false)
        l.columns[1].panels.removeAll()
        l.normalise()
        XCTAssertEqual(l.columns.count, 1)
        XCTAssertEqual(l.columns.reduce(0) { $0 + $1.width }, 1, accuracy: 0.0001)
        for c in l.columns { XCTAssertEqual(c.heights.reduce(0, +), 1, accuracy: 0.0001) }
    }
    func testLayoutRoundTripsPerProject() {
        var l = WorkspaceLayout.standard(portrait: false)
        l.maximized = l.columns[0].panels[0].id
        WorkspaceLayoutStore.save(l, "unit-test-project", portrait: false)
        XCTAssertEqual(WorkspaceLayoutStore.load("unit-test-project", portrait: false), l)
        XCTAssertNotEqual(WorkspaceLayoutStore.load("another-project", portrait: false), l)
    }

    // MARK: Content-first activity feed

    private func ev(_ id: Int, _ kind: String, _ title: String = "t", _ detail: [String: JSONValue] = [:]) -> TimelineEvent {
        TimelineEvent(id: id, ts: Double(id) * 1000, kind: kind, project: "p", session: "s", title: title, detail: .object(detail), notify: 0)
    }

    func testFeedFoldsRoutineStepsAndKeepsResultsSeparate() {
        let feed = Feed.build([
            ev(1, "agent.prompt", "Do it", ["text": .string("Do it")]),
            ev(2, "agent.command", "$ ls"), ev(3, "agent.command", "$ rg x"), ev(4, "agent.read", "Reading a.swift"),
            ev(5, "agent.edit", "Edited a.swift", ["path": .string("/x/a.swift")]), ev(6, "agent.edit", "Edited b.swift", ["path": .string("/x/b.swift")]),
            ev(7, "agent.command_failed", "Failed (1): make", ["exitCode": .number(1)]),
            ev(8, "agent.test", "Running tests: npm test", ["exitCode": .number(0), "output": .string("12 passed")]),
            ev(9, "agent.message", "Done"),
        ])
        XCTAssertEqual(feed.count, 6)
        if case .steps(let s) = feed[1] { XCTAssertEqual(s.count, 3) } else { XCTFail("routine commands fold into one row") }
        if case .edits(let e) = feed[2] { XCTAssertEqual(e.count, 2) } else { XCTFail("consecutive edits group") }
        if case .single(let f) = feed[3] { XCTAssertEqual(f.kind, "agent.command_failed") } else { XCTFail("failures stand alone") }
        if case .single(let t) = feed[4] { XCTAssertTrue(Feed.isTestResult(t)) } else { XCTFail("test results stand alone") }
    }

    func testAppInstructionAndTranscriptPromptAreOneMessage() {
        let feed = Feed.build([
            ev(1, "agent.instruction", "You: Fix the build", ["text": .string("Fix the build")]),
            ev(2, "agent.prompt", "Fix the build", ["text": .string("Fix the build")]),
        ])
        XCTAssertEqual(feed.count, 1)
    }

    func testMessageSegmentsSplitFencedCode() {
        let segs = MessageText.segments("Intro\n```swift\nlet a = 1\n```\nOutro")
        XCTAssertEqual(segs.count, 3)
        if case .code(let lang, let code) = segs[1] { XCTAssertEqual(lang, "swift"); XCTAssertEqual(code, "let a = 1") } else { XCTFail("code block") }
    }

    func testTestSummaryQuotesOnlyRealOutput() {
        XCTAssertEqual(Feed.testSummary("noise\n44 passed, 1 failed"), "44 passed, 1 failed")
        XCTAssertNil(Feed.testSummary("compiling...\ndone"), "no invented counts")
    }

    func testFeedGroupsConsecutiveImagesAndKeepsDesktopAndBuildsStandalone() {
        let feed = Feed.build([
            ev(1, "agent.image", "Render 1", ["path": .string("/tmp/a.png")]),
            ev(2, "agent.image", "Render 2", ["path": .string("/tmp/b.png")]),
            ev(3, "agent.command", "$ blender -b scene.blend", ["follow": .object(["view": .string("vnc"), "app": .string("blender")])]),
            ev(4, "build.started", "Building app", ["build": .string("b1")]),
            ev(5, "visual.output", "chart.png", ["path": .string("chart.png"), "kind": .string("image")]),
        ])
        XCTAssertEqual(feed.count, 4)
        if case .images(let imgs) = feed[0] { XCTAssertEqual(imgs.count, 2) } else { XCTFail("consecutive images group into gallery") }
        if case .single(let d) = feed[1] { XCTAssertTrue(Feed.isDesktop(d)) } else { XCTFail("desktop events stay standalone") }
        if case .single(let b) = feed[2] { XCTAssertTrue(Feed.isBuild(b)) } else { XCTFail("build events stay standalone") }
        if case .single(let v) = feed[3] { XCTAssertEqual(v.kind, "visual.output") } else { XCTFail("visual artifacts stay standalone") }
    }

    func testNavigationRestrictsToFourPrimarySections() {
        XCTAssertEqual(AppSection.allCases, [.agents, .terminal, .files, .settings])
        XCTAssertEqual(AppSection.agents.title, "Agents")
    }
}

final class FixtureTests: XCTestCase {
    func testFixtureTimesAreRebasedToNow() throws {
        let json = #"{"ts": 1794085331848, "mtime": 1794007276402.0845, "id": 9001}"#
        let out = String(decoding: FixtureTransport.rebased(Data(json.utf8), now: 2_000_000_000_000), as: UTF8.self)
        XCTAssertTrue(out.contains(#""ts": 2000000000000"#), out)
        XCTAssertTrue(out.contains(#""mtime": 1999921944554.0845"#), out)
        XCTAssertTrue(out.contains(#""id": 9001"#))
    }
}

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func store() -> WorkspaceStore {
        let ws = WorkspaceStore()
        ws.open(project: "unit-\(UUID().uuidString.prefix(6))")
        ws.apply(.code)
        return ws
    }

    func testRevealReusesAPanelOfThatKind() {
        let ws = store()
        let n = ws.layout.slots.count
        let id = ws.reveal(.terminal, config: ["tmux": "mc-claude-x"]) { $0.config["tmux"] == "mc-claude-x" }
        XCTAssertEqual(ws.layout.slots.count, n + 1, "no terminal showed that session yet")
        let again = ws.reveal(.terminal, config: ["tmux": "mc-claude-x"]) { $0.config["tmux"] == "mc-claude-x" }
        XCTAssertEqual(again, id)
        XCTAssertEqual(ws.layout.slots.count, n + 1)
        XCTAssertEqual(ws.focused, id)
    }

    func testRevealWithoutMatchReusesTheFirstOfItsKind() {
        let ws = store()
        let editor = ws.layout.slots.first { $0.kind == .editor }!.id
        XCTAssertEqual(ws.reveal(.editor), editor)
    }

    func testMinimiseAndRestore() {
        let ws = store()
        let t = ws.layout.slots.first { $0.kind == .terminal }!
        ws.minimize(t.id)
        XCTAssertFalse(ws.layout.slots.contains { $0.id == t.id })
        XCTAssertEqual(ws.layout.minimized.map(\.kind), [.terminal])
        ws.restore(t.id)
        XCTAssertTrue(ws.layout.slots.contains { $0.kind == .terminal })
        XCTAssertTrue(ws.layout.minimized.isEmpty)
    }

    func testDropMovesAPanelBesideAnother() {
        let ws = store()
        let agent = ws.layout.slots.first { $0.kind == .agent }!.id
        let editor = ws.layout.slots.first { $0.kind == .editor }!.id
        let before = ws.layout.columns.count
        ws.drop(agent, on: editor, .left)
        XCTAssertEqual(ws.layout.columns.count, before, "the agent's old column emptied and a new one appeared")
        XCTAssertEqual(ws.layout.columns.first?.panels.first?.id, agent)
        XCTAssertEqual(ws.layout.columns.reduce(0) { $0 + $1.width }, 1, accuracy: 0.0001)
        ws.drop(agent, on: editor, .below)
        let loc = ws.layout.locate(agent)!, el = ws.layout.locate(editor)!
        XCTAssertEqual(loc.0, el.0); XCTAssertEqual(loc.1, el.1 + 1)
    }

    func testLayoutsAreSavedPerProjectAndOrientation() {
        let ws = WorkspaceStore()
        let p = "unit-\(UUID().uuidString.prefix(6))"
        ws.open(project: p)
        ws.apply(.visual)
        let landscape = ws.layout
        ws.setPortrait(true)
        XCTAssertNotEqual(ws.layout.slots.map(\.id), landscape.slots.map(\.id))
        ws.setPortrait(false)
        XCTAssertEqual(ws.layout.slots.map(\.id), landscape.slots.map(\.id))
    }
}

final class VisualiserTests: XCTestCase {
    func testListDecodesAndModelsUseTheViewer() throws {
        let json = #"{"project":"p","dir":"/d","items":[{"path":"runs/1/figure-1.png","name":"figure-1.png","kind":"image","size":10,"mtime":5,"run":"1","linked":false},{"path":"m.glb","name":"m.glb","kind":"model","size":1,"mtime":4,"run":null,"linked":true}]}"#
        let l = try JSONDecoder().decode(VisualList.self, from: Data(json.utf8))
        XCTAssertEqual(l.items.count, 2)
        let model = VisualScheme.url(for: l.items[1], project: "p")
        XCTAssertEqual(model.scheme, "mcvisual")
        XCTAssertTrue(model.absoluteString.contains("/viewer/model.html?ext=glb"), model.absoluteString)
        let image = VisualScheme.url(for: l.items[0], project: "p")
        XCTAssertTrue(image.absoluteString.hasPrefix("mcvisual://x/image?src="))
    }
}

final class MachineTests: XCTestCase {
    override func setUp() {
        for k in ["machines.v1", "machines.active", "machines.migrated", "serverURL"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    func testNewGatewayFieldsDecodeAndOldOnesStillDo() throws {
        let old = #"{"id":"a","name":"iPad","expiresAt":1,"server":{"version":"0.1.0","host":"musastudios.co.uk"}}"#
        let me = try JSONDecoder().decode(Me.self, from: Data(old.utf8))
        XCTAssertNil(me.capabilities)
        XCTAssertEqual(me.server?.host, "musastudios.co.uk")
        let new = #"{"id":"a","name":"iPad","expiresAt":1,"via":"relay","server":{"profile":"companion","name":"box"},"capabilities":{"terminal":true,"relay":"online"}}"#
        let m2 = try JSONDecoder().decode(Me.self, from: Data(new.utf8))
        XCTAssertEqual(m2.via, "relay"); XCTAssertEqual(m2.capabilities?.terminal, true)
        let providers = try JSONDecoder().decode([ProviderInfo].self, from: FixtureTransport.fixture("providers")!)
        XCTAssertEqual(providers.map(\.id), ["claude", "codex", "gemini"])
        XCTAssertEqual(providers[0].npmPackage, "@anthropic-ai/claude-code")
        let ws = try JSONDecoder().decode(WebSession.self, from: Data(#"{"cookie":{"name":"mc_web","value":"v","path":"/","maxAge":10,"secure":false},"base":"http://127.0.0.1:5"}"#.utf8))
        XCTAssertEqual(ws.cookie.secure, false)
    }

    func testLegacyPairingBecomesThePersonalMachineWithoutRepairing() {
        UserDefaults.standard.set("https://example.org/control", forKey: "serverURL")
        MachineStore.migrateIfNeeded(readLegacyToken: { "mc_legacy" })
        let m = MachineStore.active
        XCTAssertEqual(m?.id, Machine.personalId)
        XCTAssertEqual(m?.url, "https://example.org/control")
        XCTAssertEqual(m?.tokenKey, "deviceToken", "keeps the original Keychain item, without copying the secret")
        XCTAssertEqual(MachineStore.scoped("terminalTabs", Machine.personalId), "terminalTabs")
        XCTAssertEqual(MachineStore.scoped("terminalTabs", "ssh-1"), "terminalTabs.ssh-1")
        MachineStore.migrateIfNeeded(readLegacyToken: { XCTFail("migration already completed"); return nil })
        XCTAssertEqual(MachineStore.all.count, 1, "runs once")
    }

    func testMigrationRetriesWhenKeychainIsTemporarilyUnavailable() {
        MachineStore.migrateIfNeeded(readLegacyToken: { nil })
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "machines.migrated"))
        MachineStore.migrateIfNeeded(readLegacyToken: { "mc_legacy" })
        XCTAssertEqual(MachineStore.active?.id, Machine.personalId)
    }

    func testMachinesKeepTheirOwnTokensAndSSHSettings() {
        let a = Machine(id: "ssh-a", name: "A", kind: .ssh, host: "a.example", port: 2222, user: "dev", pins: ["SHA256:x"], remotePort: 8171, platform: "linux", addedAt: 0)
        let b = Machine(id: "relay-b", name: "B", kind: .relay, cloudId: "b-cloud", platform: "darwin", addedAt: 0)
        Keychain.setString("mc_a", for: a.tokenKey)
        MachineStore.upsert(a); MachineStore.upsert(b)
        MachineStore.activeId = a.id
        XCTAssertEqual(SSHSettings.stored?.host, "a.example")
        XCTAssertEqual(SSHSettings.stored?.port, 2222)
        MachineStore.activeId = b.id
        XCTAssertNil(SSHSettings.stored, "relay machines have no SSH; terminals use the relay socket")
        XCTAssertEqual(b.symbol, "laptopcomputer")
        XCTAssertTrue(CloudAuth.machineBase("b-cloud").absoluteString.hasSuffix("/m/b-cloud"))
        MachineStore.remove(a.id)
        XCTAssertNil(Keychain.string("machine.ssh-a.token"), "removing a machine deletes its token")
        MachineStore.remove(b.id)
    }

    func testAppleNonceIsHashedForApple() {
        let raw = Account.randomNonce()
        XCTAssertGreaterThan(raw.count, 20)
        XCTAssertEqual(Account.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // MARK: - Live Activity Engine, Edit Reconstructor & Multi-Agent Desktop

    func testEditReconstructorBuildsGenuineBeforeAndAfter() {
        let current = "line1\nlet value = 42\nline3"
        let rebuilt = EditReconstructor.reconstruct(
            currentFileText: current,
            edits: [EditPair(old: "let value = 1", new: "let value = 42")]
        )
        XCTAssertEqual(rebuilt.beforeLines, ["line1", "let value = 1", "line3"])
        XCTAssertEqual(rebuilt.afterLines, ["line1", "let value = 42", "line3"])
        XCTAssertEqual(rebuilt.firstChangedLine, 2)
        XCTAssertEqual(rebuilt.changedLines, [2])
        XCTAssertTrue(rebuilt.isReconstructed)
        XCTAssertFalse(rebuilt.steps.isEmpty)
    }

    func testLiveActivityInterpreterCoversAllSurfaces() {
        let readEv = TimelineEvent(id: 1, ts: 1000, kind: "agent.read", project: "demo", session: "claude:1", title: "Reading App.swift", detail: ["path": .string("/repo/App.swift"), "startLine": .number(12)], notify: 0)
        let readAct = LiveActivityInterpreter.interpret(readEv)
        XCTAssertEqual(readAct?.surface, .codeEditor)
        XCTAssertEqual(readAct?.origin, .liveStream)

        let editEv = TimelineEvent(id: 2, ts: 2000, kind: "agent.edit", project: "demo", session: "codex:2", title: "Edited App.swift", detail: ["path": .string("/repo/App.swift"), "diff": .string("@@ -1 +1 @@\n-a\n+b")], notify: 0)
        let editAct = LiveActivityInterpreter.interpret(editEv)
        XCTAssertEqual(editAct?.surface, .codeEditor)
        XCTAssertEqual(editAct?.origin, .reconstructed)

        let searchEv = TimelineEvent(id: 3, ts: 3000, kind: "agent.tool", project: "demo", session: "claude:1", title: "Grep foo", detail: ["tool": .string("Grep"), "query": .string("foo"), "follow": .object(["view": .string("search")])], notify: 0)
        XCTAssertEqual(LiveActivityInterpreter.interpret(searchEv)?.surface, .codeSearch)

        let cmdEv = TimelineEvent(id: 4, ts: 4000, kind: "agent.command", project: "demo", session: "codex:2", title: "$ npm test", detail: ["command": .string("npm test")], notify: 0)
        XCTAssertEqual(LiveActivityInterpreter.interpret(cmdEv)?.surface, .terminal)

        let imgEv = TimelineEvent(id: 5, ts: 5000, kind: "agent.image", project: "demo", session: "gemini:3", title: "render.png", detail: ["path": .string("/tmp/render.png")], notify: 0)
        XCTAssertEqual(LiveActivityInterpreter.interpret(imgEv)?.surface, .imageViewer)
    }

    @MainActor
    func testDesktopTabsAreIndependentAndRespectControlModes() {
        let store = DesktopTabStore()
        let tabA = AgentDesktopTab(sessionId: "claude:a", projectId: "projA", agentType: "claude")
        let tabB = AgentDesktopTab(sessionId: "codex:b", projectId: "projB", agentType: "codex")
        store.tabs = [tabA, tabB]
        store.activeTabId = tabA.id

        // Events route strictly to their owning tab
        let evA = TimelineEvent(id: 10, ts: 1000, kind: "agent.command", project: "projA", session: "claude:a", title: "$ npm test", detail: ["command": .string("npm test")], notify: 0)
        let evB = TimelineEvent(id: 11, ts: 1001, kind: "agent.image", project: "projB", session: "codex:b", title: "shot.png", detail: ["path": .string("/tmp/shot.png")], notify: 0)
        store.ingestEvent(evA, projects: [], agents: [])
        store.ingestEvent(evB, projects: [], agents: [])

        XCTAssertEqual(tabA.engine.history.count, 1)
        XCTAssertEqual(tabA.engine.activeSurface, .terminal)
        XCTAssertEqual(tabB.engine.history.count, 1)
        XCTAssertEqual(tabB.engine.activeSurface, .imageViewer)

        // Manual interaction pauses visual following without touching the other tab
        tabA.openApp(.github, userInitiated: true)
        XCTAssertEqual(tabA.controlMode, .manual)
        XCTAssertTrue(tabA.engine.isPaused)
        XCTAssertEqual(tabB.controlMode, .agent)

        // Returning to Agent Control catches up immediately
        tabA.returnToAgentControl()
        XCTAssertEqual(tabA.controlMode, .agent)
        XCTAssertFalse(tabA.engine.isPaused)

        // Reordering and renaming tabs
        store.renameTab(tabA.id, to: "Auth Refactor")
        XCTAssertEqual(tabA.customTitle, "Auth Refactor")
        store.moveTab(from: 0, to: 2)
        XCTAssertEqual(store.tabs.map(\.id), ["codex:b", "claude:a"])

        // Closing active tab selects neighbor
        store.removeTab(tabA.id)
        XCTAssertEqual(store.activeTab?.id, "codex:b")
    }

}

final class DesktopPlaybackTests: XCTestCase {
    private func ev(_ id: Int, _ kind: String, _ detail: [String: JSONValue]) -> TimelineEvent {
        TimelineEvent(id: id, ts: Double(id), kind: kind, project: "demo", session: "claude:1", title: "t\(id)", detail: .object(detail), notify: 0)
    }

    @MainActor
    func testReadThenEditAndCommandResultCoalesceWithoutDiscardingEvidence() {
        let engine = LiveActivityEngine()
        engine.pauseFollowing()
        engine.ingest(ev(1, "agent.read", ["path": .string("/src/main.py")]))
        engine.ingest(ev(2, "agent.edit", ["path": .string("/src/main.py"), "writtenContent": .string("print(1)")]))
        engine.ingest(ev(3, "agent.command", ["command": .string("python main.py")]))
        engine.ingest(ev(4, "agent.command_done", ["command": .string("python main.py"), "ok": .bool(true)]))
        XCTAssertEqual(engine.history.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(engine.pendingQueue.map(\.id), ["2", "4"])
        XCTAssertNil(engine.currentAction)
        engine.catchUpInstantly()
        XCTAssertEqual(engine.currentAction?.id, "4")
        XCTAssertTrue(engine.pendingQueue.isEmpty)
    }

    /// Regression: the queue used to advance only when the code editor finished
    /// an animation, so a burst behind a terminal action stalled the desktop.
    @MainActor
    func testQueuedActionsDrainWithoutTheCodeEditor() async throws {
        let e = LiveActivityEngine()
        e.activeSessionId = "claude:1"
        e.speed = .fast
        e.ingest(ev(1, "agent.command", ["command": .string("npm test")]))
        e.ingest(ev(2, "agent.image", ["path": .string("/tmp/a.png")]))
        e.ingest(ev(3, "agent.read", ["path": .string("/repo/a.swift")]))
        e.ingest(ev(4, "agent.read", ["path": .string("/repo/b.swift")]))
        XCTAssertEqual(e.currentAction?.id, "1")
        XCTAssertEqual(e.queuedCount, 3)
        // Three or more waiting: playback speeds up to catch up.
        XCTAssertGreaterThan(e.effectiveSpeedMultiplier, e.speed.multiplier)
        try await Task.sleep(nanoseconds: 4_500_000_000)
        XCTAssertEqual(e.queuedCount, 0)
        XCTAssertEqual(e.currentAction?.id, "4")
    }

    @MainActor
    func testHistoryInspectionNeverDispatchesDesktopActions() {
        let engine = LiveActivityEngine()
        engine.ingest(ev(1, "agent.read", ["path": .string("/repo/a.swift")]))
        engine.ingest(ev(2, "agent.command", ["command": .string("touch output.txt")]))
        engine.catchUpInstantly()
        var dispatched = 0
        engine.onPresent = { _ in dispatched += 1 }
        engine.stepBack()
        engine.stepForward()
        engine.jumpToHistory(0)
        XCTAssertEqual(engine.historyIndex, 0)
        XCTAssertEqual(dispatched, 0)
    }

    @MainActor
    func testManualControlQueuesAndFollowAgentCatchesUp() {
        let e = LiveActivityEngine()
        e.activeSessionId = "claude:1"
        e.ingest(ev(1, "agent.read", ["path": .string("/repo/a.swift")]))
        e.pauseFollowing()
        e.ingest(ev(2, "agent.command", ["command": .string("git status")]))
        e.ingest(ev(3, "agent.edit", ["path": .string("/repo/a.swift"), "edits": .array([.object(["old": .string("a"), "new": .string("b")])])]))
        XCTAssertEqual(e.currentAction?.id, "1", "manual control must not move the desktop")
        e.catchUpInstantly()
        XCTAssertEqual(e.currentAction?.id, "3")
        XCTAssertEqual(e.queuedCount, 0)
        // An edit that finishes typing hands over to the next action; a read does not cut its own dwell short.
        e.ingest(ev(4, "agent.read", ["path": .string("/repo/b.swift")]))
        e.notifyAnimationFinished()
        XCTAssertEqual(e.currentAction?.id, "4")
        e.ingest(ev(5, "agent.read", ["path": .string("/repo/c.swift")]))
        e.notifyAnimationFinished()
        XCTAssertEqual(e.currentAction?.id, "4")
    }

    func testAgentWebNavigationsMapToTheBrowser() {
        let fetch = LiveActivityInterpreter.interpret(ev(1, "agent.tool", ["tool": .string("WebFetch"), "follow": .object(["view": .string("web"), "url": .string("https://developer.apple.com/documentation")])]))
        XCTAssertEqual(fetch?.surface, .browser)
        XCTAssertEqual(fetch?.payload, .openWeb(url: "https://developer.apple.com/documentation", query: nil, tool: "WebFetch"))
        let search = LiveActivityInterpreter.interpret(ev(2, "agent.tool", ["tool": .string("webSearch"), "follow": .object(["view": .string("web"), "query": .string("swiftui")])]))
        XCTAssertEqual(search?.surface, .browser, "a web search is not a code search")
        // No URL, no query: nothing is invented.
        XCTAssertNil(LiveActivityInterpreter.interpret(ev(3, "agent.tool", ["tool": .string("WebFetch"), "follow": .object(["view": .string("web")])])))
    }

    @MainActor
    func testBrowserResolvesLocalServersAndHoldsSingleUseLinks() {
        XCTAssertEqual(DesktopBrowserState.resolve("http://localhost:5173/app?x=1")?.absoluteString, "mcpreview://5173/app?x=1")
        XCTAssertEqual(DesktopBrowserState.resolve("example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(DesktopBrowserState.resolve("swift concurrency")?.host, "duckduckgo.com")
        XCTAssertNil(DesktopBrowserState.resolve("file:///etc/hosts"))
        XCTAssertTrue(DesktopBrowserState.isSafeToReopen("https://docs.swift.org/guide?lang=en"))
        XCTAssertFalse(DesktopBrowserState.isSafeToReopen("https://example.com/verify?token=abc"))
        XCTAssertFalse(DesktopBrowserState.isSafeToReopen("https://example.com/cb?code=1&state=2"))

        let b = DesktopBrowserState()
        b.showAgentVisit(id: "a1", url: "https://example.com/login?otp=123")
        XCTAssertNil(b.url)
        XCTAssertEqual(b.heldAgentURL, "https://example.com/login?otp=123")
        b.showAgentVisit(id: "a2", url: "https://docs.swift.org/")
        XCTAssertEqual(b.url?.absoluteString, "https://docs.swift.org/")
        XCTAssertEqual(b.source, .agent("a2"))
        XCTAssertNil(b.heldAgentURL)
    }

    @MainActor
    func testTabLayoutsPersistAcrossLaunches() throws {
        let key = "desktop.tabs.test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let agentsJSON = """
        [{"id":"claude:a","agent":"claude","agentName":"Claude","title":"A","status":"idle","statusText":"","lastActivity":0,"controllable":true},
         {"id":"codex:b","agent":"codex","agentName":"Codex","title":"B","status":"idle","statusText":"","lastActivity":0,"controllable":true}]
        """
        let agents = try JSONDecoder().decode([Agent].self, from: Data(agentsJSON.utf8))

        let first = DesktopTabStore()
        first.persistKey = key
        let a = first.openOrSelectTab(for: agents[0])
        let b = first.openOrSelectTab(for: agents[1])
        a.openApp(.terminal, userInitiated: true)
        a.updateWindowRect(.terminal, to: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4), userInitiated: true)
        a.wallpaper = .emberStudio
        first.renameTab(b.id, to: "Release")
        first.moveTab(from: 1, to: 0)
        first.selectTab(a.id)

        let second = DesktopTabStore()
        second.persistKey = key
        second.bootstrapIfNeeded(from: agents)
        XCTAssertEqual(second.tabs.map(\.id), ["codex:b", "claude:a"])
        XCTAssertEqual(second.activeTab?.id, "claude:a")
        let restored = try XCTUnwrap(second.tab(for: "claude:a"))
        XCTAssertEqual(restored.wallpaper, .emberStudio)
        XCTAssertEqual(restored.windows[.terminal]?.isOpen, true)
        XCTAssertEqual(restored.windows[.terminal]?.normalizedRect.origin.x ?? 0, 0.1, accuracy: 0.001)
        XCTAssertEqual(second.tab(for: "codex:b")?.customTitle, "Release")
        XCTAssertTrue(restored.isVisible)
        XCTAssertFalse(second.tab(for: "codex:b")?.isVisible ?? true)
    }
}

/// Lets tests write event details as plain literals (`["path": .string("/a")]`).
extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}


final class DesktopWindowAndPathTests: XCTestCase {
    private let m = WindowLayout.Metrics(canvas: CGSize(width: 1366, height: 900))
    private func inside(_ r: CGRect, _ m: WindowLayout.Metrics) -> Bool {
        let b = m.bounds.insetBy(dx: -1e-9, dy: -1e-9)
        return b.contains(r)
    }

    func testClampKeepsWindowsOnScreenAndUsable() {
        let c = WindowLayout.clamp(CGRect(x: 0.9, y: -0.2, width: 0.05, height: 2), m)
        XCTAssertTrue(inside(c, m))
        XCTAssertGreaterThanOrEqual(c.width * 1366, 339.9, "minimum width")
        let tiny = WindowLayout.Metrics(canvas: CGSize(width: 300, height: 200))
        XCTAssertTrue(inside(WindowLayout.clamp(CGRect(x: 0, y: 0, width: 0.1, height: 0.1), tiny), tiny), "min size never exceeds a small desktop")
    }

    func testSnapZonesAndHalves() {
        XCTAssertEqual(WindowLayout.snapZone(pointer: CGPoint(x: 0.004, y: 0.5), m), .left)
        XCTAssertEqual(WindowLayout.snapZone(pointer: CGPoint(x: 0.996, y: 0.5), m), .right)
        XCTAssertEqual(WindowLayout.snapZone(pointer: CGPoint(x: 0.5, y: 0.004), m), .maximize)
        XCTAssertEqual(WindowLayout.snapZone(pointer: CGPoint(x: 0.004, y: 0.02), m), .topLeft)
        XCTAssertNil(WindowLayout.snapZone(pointer: CGPoint(x: 0.5, y: 0.5), m))
        let l = WindowLayout.rect(for: .left, m), r = WindowLayout.rect(for: .right, m)
        XCTAssertFalse(l.intersects(r.insetBy(dx: 1e-6, dy: 1e-6)))
        XCTAssertEqual(r.maxX, m.bounds.maxX, accuracy: 1e-9)
    }

    func testPlacementAvoidsOccupiedSpotsAndTilingNeverOverlaps() {
        let chat = CGRect(x: 0.01, y: 0.01, width: 0.3, height: 0.98)
        let code = CGRect(x: 0.32, y: 0.01, width: 0.67, height: 0.6)
        let p = WindowLayout.place(preferred: CGRect(x: 0.33, y: 0.05, width: 0.62, height: 0.78), others: [chat, code], m)
        XCTAssertLessThan(WindowLayout.coverage(of: p, by: [chat, code]), 0.5)
        XCTAssertTrue(inside(p, m))
        for canvas in [CGSize(width: 1366, height: 900), CGSize(width: 820, height: 1050)] {
            let mm = WindowLayout.Metrics(canvas: canvas)
            // Up to what fits at minimum size (beyond that, extras cascade).
            for n in 1...5 {
                let t = WindowLayout.tile(count: n, leadColumn: true, mm)
                XCTAssertEqual(t.count, n)
                for r in t { XCTAssertGreaterThanOrEqual(r.width * canvas.width, 339.9, "cell under minimum width (n=\(n))") }
                for (i, a) in t.enumerated() {
                    XCTAssertTrue(inside(a, mm))
                    for b in t[(i + 1)...] { XCTAssertFalse(a.insetBy(dx: 1e-6, dy: 1e-6).intersects(b), "tiles overlap (n=\(n))") }
                }
            }
        }
    }

    func testAnyAbsolutePathHasALocation() {
        let reso = Project(id: "reso", name: "Reso", path: "/home/dev/projects/Reso", kind: "web", git: true, github: nil)
        XCTAssertEqual(Project.locate("/home/dev/projects/Reso/src/a.ts", in: [reso])?.project.id, "reso")
        let elsewhere = Project.locate("/srv/other/repo/x.py", in: [reso])
        XCTAssertEqual(elsewhere?.project.id, Project.computerId)
        XCTAssertEqual(elsewhere?.rel, "srv/other/repo/x.py")
        XCTAssertNil(Project.locate("relative/x", in: [reso]))
        XCTAssertNil(reso.relative("/home/dev/projects/Resolve/x"), "a sibling with the same prefix is not inside")
        XCTAssertEqual(Project.computer.absolute("etc/hosts"), "/etc/hosts")
        XCTAssertEqual(PathText.tilde("/home/dev/x", home: "/home/dev"), "~/x")
    }

    func testFilesystemBrowsingCommandsShowInFiles() {
        XCTAssertEqual(LiveActivityInterpreter.navigationTarget("cd src && ls"), "src")
        XCTAssertEqual(LiveActivityInterpreter.navigationTarget("ls -la docs | head"), "docs")
        XCTAssertNil(LiveActivityInterpreter.navigationTarget("npm test"))
        let ev = TimelineEvent(id: 1, ts: 1, kind: "agent.command", project: nil, session: "claude:1", title: "$ ls", detail: .object(["command": .string("ls -la /srv")]), notify: 0)
        XCTAssertEqual(LiveActivityInterpreter.interpret(ev)?.surface, .fileBrowser)
    }

    @MainActor
    func testTabWindowsPlaceArrangeAndSnap() {
        let tab = AgentDesktopTab(sessionId: "claude:x", projectId: nil, agentType: "claude")
        tab.windowArea = CGSize(width: 1366, height: 820)
        for k in [DesktopAppKind.files, .terminal, .photos, .github] { tab.openApp(k, userInitiated: false) }
        XCTAssertEqual(tab.controlMode, .agent, "agent-opened windows keep agent control")
        for w in tab.windows.values { XCTAssertTrue(inside(w.normalizedRect, tab.metrics), "\(w.id) opened on-screen") }
        tab.arrangeWindows()
        let rects = tab.openWindowsSorted.map(\.normalizedRect)
        for (i, a) in rects.enumerated() { for b in rects[(i + 1)...] { XCTAssertFalse(a.insetBy(dx: 1e-6, dy: 1e-6).intersects(b)) } }
        XCTAssertEqual(tab.windows[.chat]?.normalizedRect.minX ?? 1, tab.metrics.bounds.minX, accuracy: 1e-9, "chat keeps the left column")
        tab.snap(.files, to: .right)
        XCTAssertEqual(tab.windows[.files]?.normalizedRect, WindowLayout.rect(for: .right, tab.metrics))
        XCTAssertEqual(tab.focusedApp, .files)
        // Rotating to a narrow portrait desktop keeps every window fully visible.
        tab.windowArea = CGSize(width: 744, height: 1000)
        for w in tab.windows.values { XCTAssertTrue(inside(w.normalizedRect, tab.metrics), "\(w.id) still on-screen after rotation") }
    }

    func testAgentWorkdirAndRepoDecode() throws {
        let json = #"[{"id":"claude:1","agent":"claude","agentName":"Claude Code","title":"New session","status":"idle","statusText":"","lastActivity":1,"controllable":true,"cwd":"/home/dev","workdir":"/srv/x","repo":{"id":"repo-x","name":"x","path":"/srv/x","github":"org/x"}}]"#
        let a = try JSONDecoder().decode([Agent].self, from: Data(json.utf8))[0]
        XCTAssertNil(a.project)
        XCTAssertEqual(a.workdir, "/srv/x")
        XCTAssertEqual(a.repo?.github, "org/x")
    }
}

final class TerminalBurstTests: XCTestCase {
    @MainActor
    func testScrollbackUnderSustainedANSIOutput() {
        let session = TerminalSession(tmuxName: "performance")
        let bytes = Array(String(repeating: "\u{1B}[32mbuild completed\u{1B}[0m\r\n", count: 8000).utf8)
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: options) {
            for start in stride(from: 0, to: bytes.count, by: 16384) {
                session.view.feed(byteArray: bytes[start..<min(start + 16384, bytes.count)])
            }
        }
        let visible = String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self)
        XCTAssertTrue(visible.contains("build completed"))
    }
}

final class DisplayWakeTests: XCTestCase {
    @MainActor func testForegroundIPadOwnsIdleTimer() {
        let saved = UIApplication.shared.isIdleTimerDisabled
        defer { UIApplication.shared.isIdleTimerDisabled = saved }
        DisplayWakePolicy.apply(active: true, idiom: .pad)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        DisplayWakePolicy.apply(active: false, idiom: .pad)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        DisplayWakePolicy.apply(active: true, idiom: .phone)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
}

/// The Follow Agent director: how real actions are staged, never what they are.
final class ActivityDirectorTests: XCTestCase {
    private func act(_ id: Int, _ kind: String, _ d: [String: JSONValue]) -> LiveAction {
        LiveActivityInterpreter.interpret(TimelineEvent(id: id, ts: Double(id) * 1000, kind: kind, project: "demo", session: "claude:1", title: "t\(id)", detail: .object(d), notify: 0))!
    }

    func testImportanceAndScenes() {
        let read = act(1, "agent.read", ["path": .string("/r/a.swift")])
        let fail = act(2, "agent.command_failed", ["command": .string("npm test"), "output": .string("1 failing")])
        let edit = act(3, "agent.edit", ["path": .string("/r/b.swift"), "writtenContent": .string("y")])
        let pass = act(4, "agent.test", ["command": .string("npm test"), "ok": .bool(true)])
        let cat = act(5, "agent.command", ["command": .string("cat README.md"), "ok": .bool(true), "output": .string("hi")])
        XCTAssertEqual(ActivityDirector.importance(of: read), .routine)
        XCTAssertEqual(ActivityDirector.importance(of: edit), .key)
        XCTAssertEqual(ActivityDirector.importance(of: fail), .key)
        XCTAssertEqual(ActivityDirector.importance(of: cat), .background)
        XCTAssertEqual(ActivityDirector.scene(for: [fail, edit]), .debugging, "a failure followed by edits is debugging")
        XCTAssertEqual(ActivityDirector.scene(for: [fail, edit, pass]), .testing, "a passing run closes debugging")
        XCTAssertEqual(ActivityDirector.scene(for: [read]), .exploring)
    }

    func testDirectorHoldsMinorStepsAndArrangesForDebugging() {
        var d = ActivityDirector()
        let read = act(1, "agent.read", ["path": .string("/r/a.swift")])
        let ls = act(2, "agent.command", ["command": .string("ls -la")])
        let fail = act(3, "agent.command_failed", ["command": .string("npm test")])
        let edit = act(4, "agent.edit", ["path": .string("/r/a.swift"), "writtenContent": .string("x")])
        XCTAssertTrue(d.direct(read, now: 0).bringForward)
        XCTAssertFalse(d.direct(ls, now: 0.3).bringForward, "a routine step doesn't flash another app")
        let cue = d.direct(fail, now: 0.5)
        XCTAssertTrue(cue.bringForward)
        XCTAssertEqual(cue.arrangement, .split(primary: .code, secondary: .terminal, ratio: 0.58))
        let next = d.direct(edit, now: 1)
        XCTAssertNil(next.arrangement, "no rearrangement within one scene")
        XCTAssertTrue(next.caption.hasPrefix("Debugging"))
    }

    func testSkimKeepsEveryMeaningfulStep() {
        let r1 = act(1, "agent.read", ["path": .string("/a")]), r2 = act(2, "agent.read", ["path": .string("/b")])
        let e = act(3, "agent.edit", ["path": .string("/a"), "writtenContent": .string("x")])
        let r3 = act(4, "agent.read", ["path": .string("/c")]), f = act(5, "agent.command_failed", ["command": .string("make")])
        XCTAssertEqual(ActivityDirector.skim([r1, r2, e, r3, f]).map(\.id), [r2.id, e.id, r3.id, f.id])
    }

    func testChaptersGroupAFixedFailure() {
        let h = [act(1, "agent.read", ["path": .string("/r/a.swift")]),
                 act(2, "agent.command_failed", ["command": .string("npm test")]),
                 act(3, "agent.edit", ["path": .string("/r/b.swift"), "writtenContent": .string("y")]),
                 act(4, "agent.test", ["command": .string("npm test"), "ok": .bool(true)])]
        let c = ActivityChapters.build(h)
        XCTAssertEqual(c.map(\.scene), [.exploring, .debugging])
        XCTAssertTrue(c[1].resolved)
        XCTAssertEqual(c[1].indexes, [1, 2, 3])
    }

    func testStageAndOverviewGeometry() {
        let m = WindowLayout.Metrics(canvas: CGSize(width: 1366, height: 900))
        let st = WindowLayout.stage(.split(primary: .code, secondary: .terminal, ratio: 0.58), chatColumn: true, m)
        XCTAssertEqual(Set(st.keys), [.chat, .code, .terminal])
        let rs = Array(st.values)
        for (i, a) in rs.enumerated() { for b in rs[(i + 1)...] { XCTAssertFalse(a.insetBy(dx: 1e-6, dy: 1e-6).intersects(b)) } }
        XCTAssertGreaterThan(st[.code]!.width, st[.terminal]!.width)
        let tall = WindowLayout.stage(.split(primary: .code, secondary: .terminal, ratio: 0.58), chatColumn: true,
                                      WindowLayout.Metrics(canvas: CGSize(width: 820, height: 1100)))
        XCTAssertNil(tall[.chat]); XCTAssertLessThan(tall[.code]!.maxY, tall[.terminal]!.minY)
        let ov = WindowLayout.overview([CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1), CGRect(x: 0, y: 0, width: 1, height: 0.5)], canvas: m.canvas)
        for (i, a) in ov.enumerated() {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(a))
            for b in ov[(i + 1)...] { XCTAssertFalse(a.intersects(b)) }
        }
    }

    func testPointerTravelsAnArcWithFittsTiming() {
        let p = CursorPath(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.9, y: 0.8))
        XCTAssertEqual(p.point(at: 0), p.from); XCTAssertEqual(p.point(at: 1), p.to)
        let size = CGSize(width: 1366, height: 820)
        XCTAssertGreaterThan(p.duration(in: size), CursorPath(from: .zero, to: CGPoint(x: 0.02, y: 0)).duration(in: size))
        XCTAssertLessThanOrEqual(p.duration(in: size), 0.62)
    }

    /// Moving a window by hand stops automatic arrangement until Follow Agent.
    @MainActor
    func testUserLayoutIsNeverRearrangedAndPinnedWindowsStay() {
        let tab = AgentDesktopTab(sessionId: "claude:d", projectId: nil, agentType: "claude")
        tab.windowArea = CGSize(width: 1366, height: 820)
        XCTAssertFalse(tab.canAutoArrange, "off by default in 0.7.0")
        tab.autoArrange = true
        tab.togglePin(.chat)
        let chatRect = tab.windows[.chat]!.normalizedRect
        XCTAssertTrue(tab.canAutoArrange)
        tab.applyArrangement(.split(primary: .code, secondary: .terminal, ratio: 0.6))
        XCTAssertEqual(tab.windows[.chat]?.normalizedRect, chatRect, "pinned window keeps its place")
        XCTAssertEqual(tab.windows[.terminal]?.isOpen, true)
        XCTAssertEqual(tab.openWindowsSorted.last?.id, .chat, "pinned window floats on top")
        tab.updateWindowRect(.code, to: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4), userInitiated: true)
        XCTAssertTrue(tab.layoutHeldByUser)
        XCTAssertFalse(tab.canAutoArrange)
        tab.returnToAgentControl()
        XCTAssertTrue(tab.canAutoArrange)
    }

    /// Replay redraws history without dispatching live desktop navigation.
    @MainActor
    func testReplayStepsHistoryWithoutLiveDispatch() async throws {
        let e = LiveActivityEngine()
        e.speed = .instant
        e.ingest(TimelineEvent(id: 1, ts: 1, kind: "agent.read", project: nil, session: nil, title: "r", detail: .object(["path": .string("/a")]), notify: 0))
        e.ingest(TimelineEvent(id: 2, ts: 2, kind: "agent.read", project: nil, session: nil, title: "r", detail: .object(["path": .string("/b")]), notify: 0))
        e.catchUpInstantly()
        var live = 0, replayed: [String] = []
        e.onPresent = { _ in live += 1 }
        e.onReplayStep = { replayed.append($0.id) }
        e.startReplay(from: 0)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(replayed, ["1", "2"])
        XCTAssertEqual(live, 0)
        XCTAssertFalse(e.isReplaying)
        XCTAssertEqual(e.historyIndex, 1)
    }

    @MainActor
    func testInterleavedCommandOutputTracksProviderReferences() {
        let engine = LiveActivityEngine()
        let session = "codex:parallel"
        engine.activeSessionId = session
        func event(_ id: Int, _ kind: String, _ reference: String, _ result: Bool? = nil) -> TimelineEvent {
            var detail: [String: JSONValue] = ["command": .string("npm test"), "commandRef": .string(reference)]
            if let result { detail["ok"] = .bool(result) }
            return TimelineEvent(id: id, ts: Double(id), kind: kind, project: nil, session: session,
                                 title: "npm test", detail: .object(detail), notify: 0)
        }

        engine.ingest(event(1, "agent.test", "first"))
        engine.ingest(event(2, "agent.command", "second"))
        engine.ingestCommandDelta(sessionId: session, reference: "first", delta: "first output")
        engine.ingestCommandDelta(sessionId: session, reference: "second", delta: "second output")
        engine.ingestCommandDelta(sessionId: "codex:other", reference: "first", delta: "other session")
        engine.ingest(event(3, "agent.test", "first", true))

        XCTAssertEqual(engine.terminalEntries.map(\.output), ["first output", "second output"])
        XCTAssertEqual(engine.terminalEntries.map(\.isRunning), [false, true])
        XCTAssertEqual(engine.activeTerminalEntryId, "1")
        engine.catchUpInstantly()
        XCTAssertEqual(engine.currentAction?.id, "3")
        XCTAssertTrue(engine.isAtLatest)
        engine.ingestCommandDelta(sessionId: session, reference: "third", delta: "early output")
        engine.ingest(event(4, "agent.command", "third"))
        XCTAssertEqual(engine.terminalEntries.last?.output, "early output")
    }
}
