import UIKit
import XCTest

/// Verifies that adding a link returns control immediately: the sheet closes
/// on Add, the save is listed in Inbox at once, and the article can be opened
/// and read without waiting for its offline copy.
final class SaveFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testAddURLReturnsImmediatelyAndRowArrives() throws {
        let app = launchAtLibrary()

        let add = app.buttons["Add"]
        XCTAssertTrue(add.appears(within: 10), "Add menu not found")
        add.tap()

        let addURL = app.buttons["Add URL…"]
        XCTAssertTrue(addURL.appears(within: 5), "Add URL menu item not found")
        addURL.tap()

        // Focus is requested on appear; the simulator with a hardware
        // keyboard does not report it reliably, so tap to be safe.
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.appears(within: 5), "URL field not found")
        sleep(1)
        field.tap()
        field.typeText("https://www.oneusefulthing.org/p/15-times-to-use-ai-and-5-not-to")
        try save(app.screenshot(), name: "save_field_focused")

        let confirm = app.navigationBars["Add URL"].buttons["Add"]
        XCTAssertTrue(confirm.appears(within: 3), "Sheet Add button not found")
        confirm.tap()

        // The sheet must be gone well before any network fetch could finish.
        let sheetGone = field.disappears(within: 3)
        XCTAssertTrue(sheetGone, "Add URL sheet stayed open after Add")
        try save(app.screenshot(), name: "save_queued")

        // The save is listed at once: as a placeholder until the article's
        // text arrives, which can be quick enough that the article itself is
        // what is found here.
        let queuedAt = Date()
        let pending = app.descendants(matching: .any)["pendingSaveRow"].firstMatch
        let article = app.cells.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "15 Times to use AI")
        ).firstMatch
        let listed = pending.appears(within: 3) || article.exists
        XCTAssertTrue(listed, "Save was not listed while it was being fetched")
        try save(app.screenshot(), name: "save_pending_row")

        // The article is there to open as soon as its text is, long before
        // the page has been captured for offline use.
        // A copy from an earlier run is already in the list, and moves to the
        // top when this save lands; until then a tap would chase that row.
        XCTAssertTrue(pending.disappears(within: 20), "The save was still waiting for its text")
        XCTAssertTrue(article.appears(within: 20), "The article could not be opened soon after saving")
        let secondsToReadable = Date().timeIntervalSince(queuedAt)
        print("Article listed \(String(format: "%.1f", secondsToReadable))s after it was queued")
        try save(app.screenshot(), name: "save_row_arrived")

        article.tap()
        XCTAssertTrue(app.webViews.firstMatch.appears(within: 20), "The saved article did not open")
        let body = app.webViews.firstMatch.staticTexts.firstMatch
        XCTAssertTrue(body.appears(within: 20), "The saved article opened with nothing to read")
        try save(app.screenshot(), name: "save_article_readable")
    }

    /// The page draws under the toolbar and pads itself by its height. When
    /// that height arrived while the article was still loading it was lost,
    /// and the article opened with its title behind the toolbar.
    @MainActor
    func testArticleOpensWithItsTitleBelowTheToolbar() throws {
        let app = launchAtLibrary()
        let article = try save("Selvage", in: app)
        for _ in 0..<3 {
            article.tap()
            let title = app.webViews.firstMatch.staticTexts["Selvage"].firstMatch
            XCTAssertTrue(title.appears(within: 20), "The article opened without its title")
            sleep(1)
            let bar = app.navigationBars["Selvage"]
            XCTAssertGreaterThanOrEqual(title.frame.minY, bar.frame.maxY)
            // An iPad shows the library beside the article, with no way back.
            if UIDevice.current.userInterfaceIdiom == .pad { return }
            bar.buttons.firstMatch.tap()
            XCTAssertTrue(article.appears(within: 5), "The library did not come back")
        }
    }

    /// The note is further down the page the reader is already on, but its
    /// address is on Wikipedia, and following it there left the app.
    @MainActor
    func testATappedFootnoteStaysInTheArticle() throws {
        let app = launchAtLibrary()
        // Not a page that another test saves: a save that was cut off when
        // that test ended is only taken up again after ten minutes.
        let article = try save("Bobbin", in: app)
        // The page is loaded again when the whole article has been saved, and
        // a tap at that moment is lost. `QuickCopyLinkTests` covers footnotes
        // in the copy that is shown until then.
        let saving = article.activityIndicators["Refreshing reader view"]
        XCTAssertTrue(saving.disappears(within: 60), "The article was still being saved")
        article.tap()
        let page = app.webViews.firstMatch
        let title = page.staticTexts["Bobbin"].firstMatch
        XCTAssertTrue(title.appears(within: 20), "The article opened without its title")
        let footnote = page.links.matching(NSPredicate(format: "label MATCHES %@", "\\[?1\\]?")).firstMatch
        XCTAssertTrue(footnote.appears(within: 10), "The article has no footnote")
        // Well clear of the notices the app shows at the bottom of the screen.
        let middle = app.windows.firstMatch.frame.midY
        for _ in 0..<8 where !footnote.isHittable || footnote.frame.midY > middle {
            page.swipeUp(velocity: .slow)
        }
        let before = footnote.frame.minY
        footnote.tap()
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "The footnote opened another app")
        XCTAssertTrue(app.navigationBars["Bobbin"].exists, "The footnote left the article")
        XCTAssertNotEqual(footnote.frame.minY, before, "The page did not move to the note")
    }

    /// Saves the Wikipedia page with this title.
    @MainActor
    private func save(_ title: String, in app: XCUIApplication) throws -> XCUIElement {
        app.buttons["Add"].tap()
        app.buttons["Add URL…"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.appears(within: 5), "URL field not found")
        sleep(1)
        field.tap()
        field.typeText("https://en.wikipedia.org/wiki/\(title)")
        app.navigationBars["Add URL"].buttons["Add"].tap()

        // The placeholder row names the address, and is not the article.
        let pending = app.descendants(matching: .any)["pendingSaveRow"].firstMatch
        _ = pending.appears(within: 3)
        XCTAssertTrue(pending.disappears(within: 40), "The save was still waiting for its text")
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        XCTAssertTrue(article.appears(within: 40), "The article was not saved")
        return article
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
