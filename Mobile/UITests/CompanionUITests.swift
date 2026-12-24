import XCTest

final class CompanionUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor func testShell() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["Jarvis"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["watchRefresh"].exists)
    }

    #if targetEnvironment(simulator)
    @MainActor func testTaskList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--packet-test"]
        app.launch()
        XCTAssertTrue(app.staticTexts["watchFixture"].waitForExistence(timeout:18))
        let active = app.buttons["watchActive"]
        let history = app.buttons["watchHistory"]
        XCTAssertTrue(active.exists && history.exists)
        XCTAssertTrue(active.label.contains("3") && history.label.contains("2"))
        XCTAssertTrue(app.staticTexts["watchSample"].exists)
        history.tap()
        XCTAssertTrue(app.buttons["watchTask-completed"].firstMatch.waitForExistence(timeout:6))
        XCTAssertTrue(app.buttons["watchTask-completed"].firstMatch.label.contains("校对手表端文案"))
        active.tap()
        XCTAssertTrue(app.buttons["watchTask-working"].firstMatch.waitForExistence(timeout:6))
        XCTAssertTrue(app.buttons["watchTask-waiting"].firstMatch.exists)
        app.buttons["watchRefresh"].tap()
        XCTAssertTrue(app.buttons["watchActive"].exists)
        let allow = app.buttons["watchAllow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout:8))
        allow.tap()
        let confirm = app.buttons["confirmOnce"].firstMatch
        if confirm.waitForExistence(timeout:2) { confirm.tap() }
        else { app.buttons["确认允许"].firstMatch.tap() }
        XCTAssertTrue(app.staticTexts["已允许一次"].waitForExistence(timeout:14))
        XCTAssertFalse(app.buttons["watchTask-waiting"].firstMatch.exists)
        XCTAssertFalse(allow.exists)
    }

    /// Only a synthetic, freshly paired fixture may receive test decisions.
    @MainActor func testRelay() throws { try checkDecisions(emulated:false) }

    @MainActor func testPacketBridge() throws { try checkDecisions(emulated:true) }

    @MainActor private func checkDecisions(emulated: Bool) throws {
        let app = XCUIApplication()
        if emulated { app.launchArguments = ["--packet-test"] }
        app.launch()
        guard app.staticTexts["watchFixture"].waitForExistence(timeout:25) else {
            throw XCTSkip("Use the disposable Mac + iPhone simulator fixture")
        }
        let allow = app.buttons["watchAllow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout:14))
        XCTAssertTrue(app.staticTexts["git status"].exists)
        allow.tap()
        let confirm = app.buttons["confirmOnce"].firstMatch
        if confirm.waitForExistence(timeout:2) { confirm.tap() }
        else { app.buttons["确认允许"].firstMatch.tap() }
        XCTAssertTrue(app.staticTexts["ls -la"].waitForExistence(timeout:19))
        let deny = app.buttons["watchDeny"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout:8))
        deny.tap()
        XCTAssertTrue(app.staticTexts["已拒绝"].waitForExistence(timeout:19))
        XCTAssertTrue(app.staticTexts["已允许一次"].exists)
    }
    #endif
}
