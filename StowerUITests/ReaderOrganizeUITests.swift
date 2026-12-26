import UIKit
import XCTest

/// Stars, tags and deletes an article from the screen it is read on.
final class ReaderOrganizeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testStarTagAndDeleteFromTheReader() async throws {
        let article = try LocalArticle(photo: nil)
        let address = try await article.start()
        defer { article.stop() }

        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        addArticle(at: address, in: app)
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", article.title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "The article was not saved")
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), "The reader did not open")

        openMore(in: app)
        attach(app, "menu")
        app.buttons["Star"].firstMatch.tap()

        openMore(in: app)
        XCTAssertTrue(app.buttons["Unstar"].waitForExistence(timeout: 5), "The star was not kept")
        app.buttons["Tags"].firstMatch.tap()
        let newTag = app.buttons["New Tag…"]
        XCTAssertTrue(newTag.waitForExistence(timeout: 5), "New Tag is not in the Tags menu")
        attach(app, "tags")
        newTag.tap()
        let tag = "reader \(UUID().uuidString.prefix(4))"
        let field = app.textFields["Tag name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The New Tag sheet did not open")
        field.tap()
        field.typeText(tag)
        app.buttons["Create"].tap()

        openMore(in: app)
        app.buttons["Tags"].firstMatch.tap()
        let given = app.buttons[tag]
        XCTAssertTrue(given.waitForExistence(timeout: 5), "The new tag is not listed")
        XCTAssertTrue(given.isSelected, "The new tag was not given to the article")
        attach(app, "tagged")
        given.tap()
        dismissMenus(in: app)

        openMore(in: app)
        app.buttons["Delete"].firstMatch.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "Undo was not offered")
        attach(app, "deleted")
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo did not bring the article back")
    }

    @MainActor
    private func openMore(in app: XCUIApplication) {
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "More button not found")
        more.tap()
        XCTAssertTrue(app.buttons["Tags"].waitForExistence(timeout: 5), "The More menu did not open")
    }

    @MainActor
    private func dismissMenus(in app: XCUIApplication) {
        let find = app.buttons["Find in Article"]
        guard find.exists || app.buttons["New Tag…"].exists else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        _ = app.buttons["New Tag…"].waitForNonExistence(timeout: 3)
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
