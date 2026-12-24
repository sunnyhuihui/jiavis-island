import XCTest

#if targetEnvironment(simulator)
final class MobileUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor private func launch(practice: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-qa"]
        app.launch()
        if practice { tap(app.buttons["practice"]) }
        return app
    }

    @MainActor private func tap(_ item: XCUIElement) {
        XCTAssertTrue(item.waitForExistence(timeout:8), "Control is missing")
        item.tap()
    }

    @MainActor private func sendTyped(_ app: XCUIApplication, _ name: String) {
        // On Duo, typeText may finish while the software keyboard is still
        // entering. A tap at the old position presses Space instead of Send.
        let button = app.buttons[name]
        let keyboard = app.keyboards.firstMatch
        if keyboard.waitForExistence(timeout:3) {
            let visible = NSPredicate { _,_ in
                button.exists && button.isEnabled && button.isHittable &&
                    (!keyboard.exists || button.frame.maxY <= keyboard.frame.minY + 1)
            }
            let ready = XCTNSPredicateExpectation(predicate:visible,object:nil)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:6),.completed,"Send must clear the keyboard")
        }
        tap(button)
    }

    @MainActor func testRelay() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--fixture","--reset-qa"]
        app.launch()
        guard app.staticTexts["phoneFixture"].waitForExistence(timeout:12) else {
            throw XCTSkip("Use the disposable Mac and phone relay fixture")
        }
        tap(app.buttons["inboxShortcut"])
        XCTAssertTrue(app.staticTexts["git status"].waitForExistence(timeout:12))
        tap(app.buttons["allow"].firstMatch)
        tap(app.alerts.buttons["确认允许"].firstMatch)
        XCTAssertTrue(app.staticTexts["ls -la"].waitForExistence(timeout:18))
        tap(app.buttons["deny"].firstMatch)
        XCTAssertTrue(app.staticTexts["已拒绝"].firstMatch.waitForExistence(timeout:18))
        tap(app.buttons["Mac"])
        tap(app.buttons["ping"])
        XCTAssertTrue(app.staticTexts["Mac 已回应"].waitForExistence(timeout:12))
        tap(app.buttons["shortcut-1"])
        tap(app.alerts.buttons["继续"])
        XCTAssertTrue(app.staticTexts["已验证快捷方式"].waitForExistence(timeout:12))
        tap(app.buttons["会话"])
        tap(app.buttons["task-Codex"])
        XCTAssertTrue(app.staticTexts["检查深色模式下的状态显示"].waitForExistence(timeout:12))
        tap(app.buttons["asset-text"])
        XCTAssertTrue(app.staticTexts["textPreview"].waitForExistence(timeout:12))
        XCTAssertEqual(app.staticTexts["textPreview"].label,"synthetic preview")
        tap(app.buttons["closePreview"])
        tap(app.buttons["asset-image"])
        XCTAssertTrue(app.images["attachmentImage"].waitForExistence(timeout:12))
        tap(app.buttons["closePreview"])
        tap(app.buttons["BackButton"])
        tap(app.buttons["newTask"])
        tap(app.buttons["agent-workbuddy"])
        let input = app.descendants(matching:.any)["newInstruction"].firstMatch
        tap(input)
        input.typeText("Offline relay")
        sendTyped(app,"submitTask")
        tap(app.alerts.buttons["确认发送"])
        XCTAssertTrue(app.staticTexts["第一段"].waitForExistence(timeout:12),"A partial response must appear before the final message")
        XCTAssertTrue(app.staticTexts["第一段 · 第二段"].waitForExistence(timeout:18))
        XCTAssertFalse(app.staticTexts["第一段"].exists,"A final message must replace its partial response")
        tap(app.buttons["reusePrompt"])
        let follow = app.descendants(matching:.any)["instruction"].firstMatch
        follow.typeText(" 2")
        sendTyped(app,"send")
        tap(app.alerts.buttons["确认发送"])
        XCTAssertTrue(app.staticTexts["Offline relay 2"].waitForExistence(timeout:14))
        XCTAssertTrue(app.buttons["reusePrompt"].waitForExistence(timeout:15))
    }

    @MainActor func testWelcomeAndApproval() {
        let app = launch(practice:false)
        XCTAssertTrue(app.buttons["scan"].waitForExistence(timeout:8))
        tap(app.buttons["practice"])
        tap(app.buttons["filter"])
        XCTAssertFalse(app.buttons["task-Gemini CLI"].exists)
        tap(app.buttons["filter"])
        tap(app.buttons["inboxShortcut"])
        tap(app.buttons["allow"])
        tap(app.alerts.buttons["确认允许"].firstMatch)
        XCTAssertTrue(app.staticTexts["已允许一次"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["allow"].exists)
    }

    @MainActor func testDenyIsFinal() {
        let app = launch()
        tap(app.buttons["inboxShortcut"])
        tap(app.buttons["deny"])
        XCTAssertTrue(app.staticTexts["已拒绝"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["allow"].exists)
    }

    @MainActor func testTranscriptAndCancelStop() {
        let app = launch()
        tap(app.buttons["task-Codex"])
        XCTAssertTrue(app.staticTexts["检查深色模式下的显示效果"].waitForExistence(timeout:5))
        tap(app.buttons["stop"])
        tap(app.alerts.buttons["取消"])
        XCTAssertTrue(app.buttons["stop"].exists)
    }

    @MainActor func testAttachmentAndResume() {
        let app = launch()
        let task = app.buttons["task-Antigravity"]
        XCTAssertTrue(task.waitForExistence(timeout:6))
        if !task.isHittable { app.swipeUp() }
        tap(task)
        tap(app.buttons["asset-image"])
        XCTAssertTrue(app.images["attachmentImage"].waitForExistence(timeout:5))
        tap(app.buttons["closePreview"])
        tap(app.buttons["asset-text"])
        XCTAssertTrue(app.staticTexts["textPreview"].waitForExistence(timeout:5))
        tap(app.buttons["closePreview"])
        tap(app.buttons["reusePrompt"])
        let input = app.descendants(matching:.any)["instruction"].firstMatch
        XCTAssertTrue((input.value as? String)?.contains("帮我检查") == true)
        input.typeText(" 2")
        sendTyped(app,"send")
        tap(app.alerts.buttons["确认发送"])
        XCTAssertTrue(app.staticTexts["演示流程已完成。没有向真实客户端发送任务。"].waitForExistence(timeout:6))
        XCTAssertTrue(app.staticTexts["帮我检查图片与文档 2"].exists)
    }

    @MainActor func testSelectAgentAndCreate() {
        let app = launch()
        tap(app.buttons["newTask"])
        tap(app.buttons["agent-antigravity"])
        tap(app.buttons["agent-workbuddy"])
        let input = app.descendants(matching:.any)["newInstruction"].firstMatch
        tap(input)
        input.typeText("Review docs")
        sendTyped(app,"submitTask")
        tap(app.alerts.buttons["确认发送"])
        XCTAssertTrue(app.staticTexts["演示流程已完成。没有向真实客户端发送任务。"].waitForExistence(timeout:6))
        XCTAssertTrue(app.staticTexts["WorkBuddy · Jarvis Tasks"].exists)
        XCTAssertTrue(app.buttons["reusePrompt"].exists)
    }

    @MainActor func testStartSeparately() {
        let app = launch()
        let task = app.buttons["task-Gemini CLI"]
        XCTAssertTrue(task.waitForExistence(timeout:6))
        if !task.isHittable { app.swipeUp() }
        tap(task)
        XCTAssertTrue(app.staticTexts["检查深色模式下的显示效果"].waitForExistence(timeout:5))
        tap(app.buttons["copyIntoTask"])
        let input = app.descendants(matching:.any)["newInstruction"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout:6))
        XCTAssertEqual(input.value as? String,"检查深色模式下的显示效果")
        tap(app.buttons["agent-antigravity"])
        tap(app.buttons["submitTask"])
        tap(app.alerts.buttons["确认发送"])
        XCTAssertTrue(app.staticTexts["Antigravity · Jarvis Tasks"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["reusePrompt"].exists)
    }

    @MainActor func testReturnFromHome() {
        let app = launch()
        XCTAssertTrue(app.buttons["inboxShortcut"].waitForExistence(timeout:8))
        XCUIDevice.shared.press(.home)
        if app.state == .runningForeground {
            // Dual-display runtimes may keep Jarvis foreground on the second display.
            XCUIApplication(bundleIdentifier:"com.apple.Preferences").activate()
        }
        let leftApp = app.wait(for:.runningBackground,timeout:5) || app.state == .runningBackgroundSuspended
        let home = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        home.name = "Live activity on simulator"
        home.lifetime = .keepAlways
        add(home)
        XCTAssertTrue(leftApp,"App state after returning home: \(app.state.rawValue)")
        app.activate()
        XCTAssertTrue(app.buttons["inboxShortcut"].waitForExistence(timeout:8))
        tap(app.buttons["inboxShortcut"])
        XCTAssertTrue(app.buttons["allow"].waitForExistence(timeout:5))
    }

    @MainActor func testShortcutsAndIslandSwitch() {
        let app = launch()
        tap(app.buttons["Mac"])
        tap(app.buttons["ping"])
        tap(app.buttons["shortcut-1"])
        tap(app.alerts.buttons["继续"])
        XCTAssertTrue(app.staticTexts["仅演示，未操作 Mac"].waitForExistence(timeout:5))
        tap(app.buttons["设置"])
        let item = app.switches["live"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:6))
        let toggle = item.switches.firstMatch.exists ? item.switches.firstMatch : item
        let initial = toggle.value as? String
        toggle.tap()
        XCTAssertNotEqual(initial,toggle.value as? String)
        toggle.tap()
        XCTAssertEqual(initial,toggle.value as? String)
        tap(app.buttons["disconnect"])
        XCTAssertTrue(app.buttons["scan"].waitForExistence(timeout:5))
    }
}
#endif
