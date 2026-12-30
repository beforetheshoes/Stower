import UIKit
import XCTest

/// Shares pages from Safari and opens them in Stower from the share sheet.
///
/// Apple does not document a way for a share extension to open its app, so
/// only a real share shows whether it still works.
///
/// The pages come from this machine and are small. Every look at Safari's
/// screen reads the whole page, which on a long one takes a second or two, and
/// the sheet does not stay up that long.
final class ShareSheetUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Stower is in the background, showing its library.
    @MainActor
    func testOpenInStowerShowsTheSharedArticle() async throws {
        let (title, address) = try await article()
        let stower = launchAtLibrary()
        let safari = share(address)

        openInStower(from: safari)

        assertShows(title, in: stower)
        try save(XCUIScreen.main.screenshot(), name: "share_opened_article")
    }

    /// Stower is not running and would reopen the last article by itself.
    @MainActor
    func testOpenInStowerLaunchesItAtTheSharedArticle() async throws {
        let (firstTitle, firstAddress) = try await article()
        let (title, address) = try await article()
        let stower = launchAtLibrary()
        let first = share(firstAddress)
        openInStower(from: first)
        assertShows(firstTitle, in: stower)
        stower.terminate()

        let safari = share(address)
        openInStower(from: safari)

        assertShows(title, in: stower)
        try save(XCUIScreen.main.screenshot(), name: "share_launched_article")
    }

    @MainActor
    func testTheShareSheetGoesAwayByItself() async throws {
        let (_, address) = try await article()
        let stower = launchAtLibrary()
        let safari = share(address)

        let button = safari.buttons["Open in Stower"]
        XCTAssertTrue(button.appears(within: 10), "The share sheet has no button to open Stower")
        try save(XCUIScreen.main.screenshot(), name: "share_open_button")

        XCTAssertTrue(button.disappears(within: 10), "The share sheet stayed up")
        XCTAssertEqual(safari.state, .runningForeground)
        XCTAssertNotEqual(stower.state, .runningForeground, "Stower opened without being asked to")
    }

    /// A page to share. It is served until the tests end, because the app may
    /// only save it in a later one.
    @MainActor
    private func article() async throws -> (title: String, address: String) {
        let site = try LocalArticle(photo: Data())
        let address = try await site.start()
        return (site.title, address)
    }

    @MainActor
    private func openInStower(from safari: XCUIApplication) {
        let button = safari.buttons["Open in Stower"]
        XCTAssertTrue(button.appears(within: 10), "The share sheet has no button to open Stower")
        button.tap()
    }

    @MainActor
    private func assertShows(_ title: String, in stower: XCUIApplication) {
        XCTAssertTrue(stower.wait(for: .runningForeground, timeout: 15), "Stower did not open")
        let heading = stower.webViews.firstMatch.staticTexts[title].firstMatch
        XCTAssertTrue(heading.appears(within: 40), "The shared article did not open")
        XCTAssertTrue(stower.navigationBars[title].exists, "Another article is open")
    }

    /// Opens `address` in Safari and picks Stower in its share sheet.
    @MainActor
    private func share(_ address: String) -> XCUIApplication {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        // Started with the page, so that Safari does not load the page it had
        // open before as well.
        safari.terminate()
        safari.open(URL(string: address)!)
        XCTAssertTrue(safari.webViews.firstMatch.appears(within: 20), "The page did not load")
        // A share sheet that is open while the page loads is filled again when
        // it has loaded, and a tap in between is lost.
        XCTAssertTrue(safari.buttons["ReloadButton"].appears(within: 20), "The page is still loading")
        let share = safari.buttons["ShareButton"]
        // An iPad has Share in Safari's toolbar. An iPhone has it in the page menu.
        if UIDevice.current.userInterfaceIdiom != .pad {
            let menu = safari.buttons["MoreMenuButton"]
            XCTAssertTrue(menu.appears(within: 10), "Safari has no page menu")
            menu.tap()
            // A page that is still settling can swallow the first tap.
            if !share.appears(within: 5) { menu.tap() }
        }
        XCTAssertTrue(share.appears(within: 5), "Safari has no Share button")
        share.tap()
        // The share sheet names the app, which is "Stower Dev" in Debug.
        let stower = safari.cells.matching(
            NSPredicate(format: "identifier == 'shareCell' AND label BEGINSWITH 'Stower'")
        ).firstMatch
        XCTAssertTrue(stower.appears(within: 10), "Stower is not in the share sheet")
        stower.tap()
        return safari
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
