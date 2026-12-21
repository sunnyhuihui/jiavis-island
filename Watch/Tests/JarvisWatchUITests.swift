import XCTest

final class JarvisWatchUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func start(_ flag: String) {
        app.launchArguments = [flag, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    private func button(_ name: String) -> XCUIElement {
        let target = app.buttons[name].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout:8),name)
        if !target.isHittable { app.swipeUp() }
        return target
    }

    func testPracticeAllow() {
        start("--offline")
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout:5))
        for name in ["connect","practice","reminder"] {
            XCTAssertTrue(app.buttons[name].isHittable,name)
        }
        button("practice").tap()
        XCTAssertEqual(app.staticTexts["operation"].firstMatch.label,"git status")
        button("allow").tap()
        XCTAssertTrue(app.staticTexts["体验 · 已允许一次"].waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons["allow"].exists)
    }

    func testPracticeDeny() {
        start("--demo")
        button("deny").tap()
        XCTAssertTrue(app.staticTexts["体验 · 已拒绝"].waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons["deny"].exists)
    }

    func testAddressValidation() {
        start("--offline")
        button("connect").tap()
        button("enterIP").tap()
        XCTAssertFalse(button("pair").isEnabled)
    }

    func testReminder() {
        start("--offline")
        button("reminder").tap()
        XCTAssertTrue(app.buttons["after5"].waitForExistence(timeout:5))
        for name in ["after5","after15","after30"] { XCTAssertTrue(app.buttons[name].isHittable,name) }
        button("after5").tap()
        let system = XCUIApplication(bundleIdentifier:"com.apple.Carousel")
        if system.alerts.firstMatch.waitForExistence(timeout:3) {
            let allow = system.alerts.buttons.matching(NSPredicate(format:"label IN %@",["Allow","允许"])).firstMatch
            if allow.exists { allow.tap() }
        }
        XCTAssertTrue(app.buttons["cancelReminder"].waitForExistence(timeout:5))
        button("cancelReminder").tap()
        XCTAssertTrue(app.staticTexts["已取消"].waitForExistence(timeout:3))
    }

    func testReminderDelivery() {
        start("--offline")
        button("reminder").tap()
        button("testReminder").tap()
        let system = XCUIApplication(bundleIdentifier:"com.apple.Carousel")
        if system.alerts.firstMatch.waitForExistence(timeout:2) {
            let allow = system.alerts.buttons.matching(NSPredicate(format:"label IN %@",["Allow","允许"])).firstMatch
            if allow.exists { allow.tap() }
        }
        XCTAssertTrue(app.staticTexts["提醒已送达"].waitForExistence(timeout:18))
    }

    /// Optional integration test. Run with make watch-test to start the isolated Mac peer.
    func testLoopback() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The Mac loopback fixture is available only on simulator.")
        #else
        start("--loopback")
        button("pair").tap()
        let allow = app.buttons["allow"].firstMatch
        try XCTSkipUnless(allow.waitForExistence(timeout:18),"Start the local fixture with make watch-test")
        XCTAssertEqual(app.staticTexts["operation"].firstMatch.label,"git status")
        allow.tap()
        XCTAssertTrue(app.staticTexts["Mac · 已允许一次"].waitForExistence(timeout:10))
        XCTAssertTrue(app.buttons["deny"].firstMatch.waitForExistence(timeout:15))
        XCTAssertEqual(app.staticTexts["operation"].firstMatch.label,"ls -la")
        button("deny").tap()
        XCTAssertTrue(app.staticTexts["Mac · 已拒绝"].waitForExistence(timeout:10))

        // The fixture exits after acknowledgement. A clean close returns straight to welcome.
        let retry = app.buttons["retry"].firstMatch
        if retry.waitForExistence(timeout:16) {
            XCTAssertFalse(app.staticTexts["正在同步…"].exists)
            XCTAssertTrue(retry.isHittable)
            XCTAssertTrue(app.buttons["disconnect"].firstMatch.isHittable)
            button("disconnect").tap()
        }
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout:5))
        #endif
    }
}
