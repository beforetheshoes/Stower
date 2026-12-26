import UIKit
import XCTest

extension XCTestCase {
    /// Launches the app and makes sure the library is showing.
    ///
    /// The app reopens the article that was open when it was last used, so a
    /// test that ended inside the reader leaves the next launch there too.
    @MainActor
    func launchAtLibrary() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        guard UIDevice.current.userInterfaceIdiom == .phone else { return app }
        if app.webViews.firstMatch.waitForExistence(timeout: 4) {
            app.navigationBars.firstMatch.buttons.firstMatch.tap()
            _ = app.buttons["Filters"].waitForExistence(timeout: 5)
        }
        return app
    }

    /// Shows every saved article. An iPhone keeps the lists in a filter
    /// sheet; an iPad has them in the sidebar, which is closed in portrait.
    @MainActor
    func chooseLibraryList(in app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            let filters = app.buttons["Filters"]
            XCTAssertTrue(filters.waitForExistence(timeout: 10), "Filters button not found")
            filters.tap()
            let library = app.buttons["Library"]
            XCTAssertTrue(library.waitForExistence(timeout: 5), "Library list not found")
            library.tap()
            return
        }
        openSidebar(in: app)
        let library = app.cells.containing(.staticText, identifier: "Library").firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5), "Library list not found")
        library.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5), "The Library list did not open")
        // The list's own toolbar has the button too, under the sidebar.
        app.navigationBars["Stower"].buttons["Hide Sidebar"].tap()
        XCTAssertTrue(app.buttons["Show Sidebar"].firstMatch.waitForExistence(timeout: 5), "The sidebar stayed open")
    }

    /// Opens the iPad's sidebar if it is closed.
    @MainActor
    func openSidebar(in app: XCUIApplication) {
        let show = app.buttons["Show Sidebar"].firstMatch
        if show.waitForExistence(timeout: 10) { show.tap() }
        XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.waitForExistence(timeout: 5), "The sidebar did not open")
    }

    /// Saves the page at `address`, the way a reader does by hand.
    @MainActor
    func addArticle(at address: String, in app: XCUIApplication) {
        app.buttons["Add"].tap()
        let addURL = app.buttons["Add URL…"]
        XCTAssertTrue(addURL.waitForExistence(timeout: 5), "Add URL menu item not found")
        addURL.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "URL field not found")
        sleep(1)
        field.tap()
        // Sent with the keyboard: the sheet moves as the keyboard comes and goes,
        // and a tap on its Add button can land beside it.
        field.typeText(address + "\n")
        XCTAssertTrue(app.navigationBars["Add URL"].waitForNonExistence(timeout: 10), "The address was not sent")
    }
}
