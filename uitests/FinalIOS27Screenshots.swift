import XCTest

/// Screenshots for the final iOS 27 tab-bar scheme:
/// 1) expanded, 2) minimized after scrolling down, 3) search page with keyboard.
/// Installed over upstream's CodaIOSUITests.swift by the workflow, so it
/// lives in the existing CodaIOSUITests target (no pbxproj injection).
final class FinalIOS27Screenshots: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testFinalIOS27TabBarStates() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        // Wait for the system tab bar.
        let explore = app.tabBars.buttons["探索"].firstMatch
        XCTAssertTrue(explore.waitForExistence(timeout: 30), "tab bar did not appear")
        explore.tap()
        sleep(2)
        attach("01-expanded")

        // Scroll down to trigger tabBarMinimizeBehavior(.onScrollDown).
        let scrollView = app.scrollViews.firstMatch
        if scrollView.exists {
            scrollView.swipeUp()
            scrollView.swipeUp()
        } else {
            app.swipeUp()
            app.swipeUp()
        }
        sleep(2)
        attach("02-collapsed")

        // Tap the search-role tab: independent search page, keyboard up.
        let search = app.tabBars.buttons["搜索"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "search tab missing")
        search.tap()
        let keyboard = app.keyboards.firstMatch
        _ = keyboard.waitForExistence(timeout: 10)
        sleep(1)
        attach("03-searching")

        // Re-tap search while already on the search page: focus again.
        if search.exists { search.tap() }
        sleep(1)
        attach("04-searching-retap")
    }

    @MainActor
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
