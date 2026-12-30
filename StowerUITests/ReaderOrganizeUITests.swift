import UIKit
import XCTest

/// Stars, tags and deletes an article from the screen it is read on.
final class ReaderOrganizeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// By itself: Undo is offered for six seconds, and a spinner anywhere in
    /// the list can hold a test up for longer than that after a sheet closes.
    @MainActor
    func testDeleteFromTheReaderAndUndo() async throws {
        let article = try LocalArticle(photo: Self.photo())
        let address = try await article.start()
        defer { article.stop() }
        let app = launchAtLibrary()
        let row = saveAndOpen(article, at: address, in: app)

        openMore(in: app)
        app.buttons["Delete"].firstMatch.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.appears(within: 5), "Undo was not offered")
        attach(app, "deleted")
        XCTAssertFalse(row.exists, "The deleted article is still listed")
        undo.tap()
        XCTAssertTrue(row.appears(within: 5), "Undo did not bring the article back")
    }

    @MainActor
    func testStarAndTagFromTheReader() async throws {
        let article = try LocalArticle(photo: Self.photo())
        let address = try await article.start()
        defer { article.stop() }
        let app = launchAtLibrary()
        _ = saveAndOpen(article, at: address, in: app)

        openMore(in: app)
        attach(app, "menu")
        app.buttons["Star"].firstMatch.tap()

        openMore(in: app)
        XCTAssertTrue(app.buttons["Unstar"].appears(within: 5), "The star was not kept")
        app.buttons["Tags"].firstMatch.tap()
        let newTag = app.buttons["New Tag…"]
        XCTAssertTrue(newTag.appears(within: 5), "New Tag is not in the Tags menu")
        attach(app, "tags")
        newTag.tap()
        let tag = "reader \(UUID().uuidString.prefix(4))"
        let field = app.textFields["Tag name"]
        XCTAssertTrue(field.appears(within: 5), "The New Tag sheet did not open")
        field.tap()
        field.typeText(tag)
        app.buttons["Create"].tap()

        openMore(in: app)
        app.buttons["Tags"].firstMatch.tap()
        let given = app.buttons[tag]
        XCTAssertTrue(given.appears(within: 5), "The new tag is not listed")
        XCTAssertTrue(given.isSelected, "The new tag was not given to the article")
        attach(app, "tagged")
    }

    /// Saves the article, opens it, and returns its row in the list.
    @MainActor
    private func saveAndOpen(_ article: LocalArticle, at address: String, in app: XCUIApplication) -> XCUIElement {
        chooseLibraryList(in: app)
        addArticle(at: address, in: app)
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", article.title)).firstMatch
        XCTAssertTrue(row.appears(within: 60), "The article was not saved")
        // The More menu gains an item once the whole page is saved. If it is
        // open at that moment it is drawn again, and a tap on it is lost.
        let saving = row.activityIndicators["Refreshing reader view"]
        XCTAssertTrue(saving.disappears(within: 30), "The article was still being saved")
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.appears(within: 20), "The reader did not open")
        return row
    }

    @MainActor
    private static func photo() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        }
    }

    @MainActor
    private func openMore(in app: XCUIApplication) {
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.appears(within: 10), "More button not found")
        more.tap()
        XCTAssertTrue(app.buttons["Tags"].appears(within: 5), "The More menu did not open")
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
