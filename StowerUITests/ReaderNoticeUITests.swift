import XCTest

/// The notice above an article that could not be saved whole: it goes with
/// the page, and once closed it stays closed.
final class ReaderNoticeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testNoticeScrollsAwayAndStaysClosed() async throws {
        let site = try LocalArticle(photo: nil)
        let address = try await site.start()
        defer { site.stop() }

        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        addArticle(at: address, in: app)
        XCTAssertTrue(article.waitForExistence(timeout: 30), "The article was not listed")
        // The photo is waited for before the article is called incomplete.
        let incomplete = article.descendants(matching: .any)["Partial capture"].firstMatch
        XCTAssertTrue(incomplete.waitForExistence(timeout: 90), "The article was not saved as incomplete")

        article.tap()
        let title = app.webViews.firstMatch.staticTexts[site.title].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The article did not open")
        let close = app.buttons["reader.notice.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "There is no way to close the notice")
        sleep(1)
        try save(app.screenshot(), name: "notice")
        XCTAssertGreaterThan(title.frame.minY, close.frame.maxY, "The notice covers the article")
        let titleWithNotice = title.frame.minY

        app.swipeUp()
        sleep(1)
        try save(app.screenshot(), name: "notice_scrolled")
        XCTAssertFalse(close.isHittable, "The notice stayed on screen while reading")
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(close.waitForExistence(timeout: 5))

        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The notice did not close")
        sleep(1)
        try save(app.screenshot(), name: "notice_closed")
        XCTAssertLessThan(title.frame.minY, titleWithNotice, "The notice left a gap")

        // It is closed for good, and the menu still has it.
        app.terminate()
        let again = launchAtLibrary()
        chooseLibraryList(in: again)
        article.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The article did not open again")
        sleep(1)
        XCTAssertFalse(close.exists, "The closed notice came back")
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        again.buttons["More"].firstMatch.tap()
        again.buttons["What’s Missing"].firstMatch.tap()
        let alert = again.alerts["This Article Is Incomplete"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "The menu does not say what is missing")
        XCTAssertTrue(alert.buttons["Refresh"].exists)
        try save(again.screenshot(), name: "notice_menu")
        alert.buttons["Close"].tap()
    }

    /// Reaching the end marks the article as done, which redraws the screen
    /// behind the reader.
    @MainActor
    func testNoticeStaysAwayWhenTheArticleIsFinished() async throws {
        let site = try LocalArticle(photo: nil, length: 6)
        let address = try await site.start()
        defer { site.stop() }

        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        addArticle(at: address, in: app)
        XCTAssertTrue(article.waitForExistence(timeout: 30), "The article was not listed")
        let incomplete = article.descendants(matching: .any)["Partial capture"].firstMatch
        XCTAssertTrue(incomplete.waitForExistence(timeout: 90), "The article was not saved as incomplete")

        article.tap()
        let title = app.webViews.firstMatch.staticTexts[site.title].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The article did not open")
        let close = app.buttons["reader.notice.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        sleep(1)
        let titleAtFirst = title.frame.minY

        let undo = app.buttons["Undo"]
        for _ in 0..<4 where !undo.exists {
            app.swipeUp()
        }
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "The article was not marked as done")
        try save(app.screenshot(), name: "notice_finished")
        XCTAssertFalse(close.isHittable, "The notice came back over the end of the article")

        for _ in 0..<4 {
            app.swipeDown()
        }
        sleep(1)
        XCTAssertTrue(close.isHittable, "The notice did not come back with the top of the article")
        XCTAssertEqual(title.frame.minY, titleAtFirst, accuracy: 2, "The page no longer leaves room for the notice")
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
