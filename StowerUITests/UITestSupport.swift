import UIKit
import XCTest

extension XCUIElement {
    /// Waits until this is there, and returns at once if it already is.
    /// XCTest's own wait only takes its first look after a second.
    @MainActor
    func appears(within timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }

    /// Waits until this is gone, and returns at once if it already is.
    @MainActor
    func disappears(within timeout: TimeInterval) -> Bool {
        !exists || waitForNonExistence(timeout: timeout)
    }
}

extension XCTestCase {
    /// Launches the app with the library showing.
    ///
    /// The app reopens the article that was open when it was last used, so a
    /// test that ended inside the reader would leave the next launch there
    /// too. `ReopenLastArticleUITests` covers that; this launch is told that
    /// no article was open.
    @MainActor
    func launchAtLibrary() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-lastOpenItemID", ""]
        app.launch()
        return app
    }

    /// Shows every saved article. An iPhone keeps the lists in a filter
    /// sheet; an iPad has them in the sidebar, which is closed in portrait.
    @MainActor
    func chooseLibraryList(in app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            let filters = app.buttons["Filters"]
            XCTAssertTrue(filters.appears(within: 10), "Filters button not found")
            filters.tap()
            let library = app.buttons["Library"]
            XCTAssertTrue(library.appears(within: 5), "Library list not found")
            library.tap()
            return
        }
        openSidebar(in: app)
        let library = app.cells.containing(.staticText, identifier: "Library").firstMatch
        XCTAssertTrue(library.appears(within: 5), "Library list not found")
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].appears(within: 5), "The Library list did not open")
        // The list's own toolbar has the button too, under the sidebar.
        app.navigationBars["Stower"].buttons["Hide Sidebar"].tap()
        XCTAssertTrue(app.buttons["Show Sidebar"].firstMatch.appears(within: 5), "The sidebar stayed open")
    }

    /// Opens the iPad's sidebar if it is closed.
    @MainActor
    func openSidebar(in app: XCUIApplication) {
        let either = NSPredicate(format: "identifier IN %@ OR label IN %@", ["Show Sidebar", "Hide Sidebar"], ["Show Sidebar", "Hide Sidebar"])
        XCTAssertTrue(app.buttons.matching(either).firstMatch.appears(within: 10), "No sidebar button")
        let show = app.buttons["Show Sidebar"].firstMatch
        if show.exists { show.tap() }
        XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.appears(within: 5), "The sidebar did not open")
    }

    /// The first article in the list that is showing. A simulator that has
    /// not been used yet has none, and gets one from this machine. An article
    /// that an earlier test left half saved is listed too, but does not open.
    @MainActor
    func firstArticle(in app: XCUIApplication) async throws -> XCUIElement {
        if app.cells.firstMatch.appears(within: 5) {
            let pending = app.descendants(matching: .any).matching(identifier: "pendingSaveRow").count
            let row = app.cells.element(boundBy: pending)
            if row.exists { return row }
        }
        let site = try LocalArticle(photo: Data())
        let address = try await site.start()
        // Served until the tests end: the app goes on saving the page after its
        // text is there to read, and would report a failed import in a later
        // test, over the bottom of the screen.
        addArticle(at: address, in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        XCTAssertTrue(article.appears(within: 30), "No article to open")
        return article
    }

    /// Saves the page at `address`, the way a reader does by hand.
    @MainActor
    func addArticle(at address: String, in app: XCUIApplication) {
        app.buttons["Add"].tap()
        let addURL = app.buttons["Add URL…"]
        XCTAssertTrue(addURL.appears(within: 5), "Add URL menu item not found")
        addURL.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.appears(within: 5), "URL field not found")
        sleep(1)
        field.tap()
        // Sent with the keyboard: the sheet moves as the keyboard comes and goes,
        // and a tap on its Add button can land beside it.
        field.typeText(address + "\n")
        XCTAssertTrue(app.navigationBars["Add URL"].disappears(within: 10), "The address was not sent")
    }
}
