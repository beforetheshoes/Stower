import UIKit
import XCTest

/// Shares pages from Safari and opens them in Stower from the share sheet.
///
/// Apple does not document a way for a share extension to open its app, so
/// only a real share shows whether it still works.
final class ShareSheetUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Stower is in the background, showing its library.
    @MainActor
    func testOpenInStowerShowsTheSharedArticle() throws {
        let stower = launchAtLibrary()
        let safari = share("https://en.wikipedia.org/wiki/Selvage")

        openInStower(from: safari)

        assertShows("Selvage", in: stower)
        try save(XCUIScreen.main.screenshot(), name: "share_opened_article")
    }

    /// Stower is not running and would reopen the last article by itself.
    @MainActor
    func testOpenInStowerLaunchesItAtTheSharedArticle() throws {
        let stower = launchAtLibrary()
        let first = share("https://en.wikipedia.org/wiki/Selvage")
        openInStower(from: first)
        assertShows("Selvage", in: stower)
        stower.terminate()

        let safari = share("https://en.wikipedia.org/wiki/Bias_tape")
        openInStower(from: safari)

        assertShows("Bias tape", in: stower)
        try save(XCUIScreen.main.screenshot(), name: "share_launched_article")
    }

    @MainActor
    func testTheShareSheetGoesAwayByItself() throws {
        let stower = launchAtLibrary()
        let safari = share("https://en.wikipedia.org/wiki/Hem")

        let button = safari.buttons["Open in Stower"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "The share sheet has no button to open Stower")
        try save(XCUIScreen.main.screenshot(), name: "share_open_button")

        XCTAssertTrue(button.waitForNonExistence(timeout: 10), "The share sheet stayed up")
        XCTAssertEqual(safari.state, .runningForeground)
        XCTAssertNotEqual(stower.state, .runningForeground, "Stower opened without being asked to")
    }

    @MainActor
    private func openInStower(from safari: XCUIApplication) {
        let button = safari.buttons["Open in Stower"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "The share sheet has no button to open Stower")
        button.tap()
    }

    @MainActor
    private func assertShows(_ title: String, in stower: XCUIApplication) {
        XCTAssertTrue(stower.wait(for: .runningForeground, timeout: 15), "Stower did not open")
        let heading = stower.webViews.firstMatch.staticTexts[title].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 40), "The shared article did not open")
        XCTAssertTrue(stower.navigationBars[title].exists, "Another article is open")
    }

    /// Opens `address` in Safari and picks Stower in its share sheet.
    @MainActor
    private func share(_ address: String) -> XCUIApplication {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.launch()
        safari.open(URL(string: address)!)
        XCTAssertTrue(safari.webViews.firstMatch.waitForExistence(timeout: 20), "The page did not load")
        let share = safari.buttons["ShareButton"]
        // An iPad has Share in Safari's toolbar. An iPhone has it in the page menu.
        if UIDevice.current.userInterfaceIdiom != .pad {
            let menu = safari.buttons["MoreMenuButton"]
            XCTAssertTrue(menu.waitForExistence(timeout: 10), "Safari has no page menu")
            menu.tap()
            // A page that is still settling can swallow the first tap.
            if !share.waitForExistence(timeout: 5) { menu.tap() }
        }
        XCTAssertTrue(share.waitForExistence(timeout: 5), "Safari has no Share button")
        share.tap()
        // The share sheet names the app, which is "Stower Dev" in Debug.
        let stower = safari.cells.matching(
            NSPredicate(format: "identifier == 'shareCell' AND label BEGINSWITH 'Stower'")
        ).firstMatch
        XCTAssertTrue(stower.waitForExistence(timeout: 10), "Stower is not in the share sheet")
        stower.tap()
        return safari
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
