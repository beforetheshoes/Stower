import XCTest

/// The reader's appearance controls have to fit an iPhone and be usable
/// there: every control on screen, and a way to close them.
final class ReaderAppearanceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testAppearanceControlsFitAndClose() async throws {
        let app = launchAtLibrary()
        chooseLibraryList(in: app)

        try await firstArticle(in: app).tap()
        XCTAssertTrue(app.webViews.firstMatch.appears(within: 20), "Reader web view not found")

        let appearance = app.buttons["Appearance"]
        XCTAssertTrue(appearance.appears(within: 5), "Appearance button not found")
        appearance.tap()
        XCTAssertTrue(app.staticTexts["Primary Accent"].appears(within: 5), "Appearance controls did not open")
        try save(app.screenshot(), name: "appearance_panel")

        // The reader's own toolbar has a Done button too, under the panel.
        let done = try XCTUnwrap(
            app.buttons.matching(identifier: "Done").allElementsBoundByIndex.last { $0.isHittable },
            "Appearance controls have no Done button on screen"
        )
        // Every section is on screen without scrolling on this device.
        for label in ["Background", "Primary Accent", "Secondary Accent", "Font Size", "Line Width"] {
            let title = app.staticTexts[label]
            XCTAssertTrue(title.exists && app.windows.firstMatch.frame.contains(title.frame), "\(label) is not on screen")
        }
        // Accent swatches are comfortable to hit.
        let swatch = app.buttons["Blue"].firstMatch
        XCTAssertTrue(swatch.exists, "Accent swatch not found")
        XCTAssertGreaterThanOrEqual(swatch.frame.height, 43.9, "Accent swatch is \(swatch.frame.size)")
        XCTAssertGreaterThanOrEqual(swatch.frame.width, 39.9, "Accent swatch is \(swatch.frame.size)")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(done.frame), "Done is off screen: \(done.frame) in \(window)")
        done.tap()
        XCTAssertTrue(app.staticTexts["Primary Accent"].disappears(within: 5), "Appearance controls stayed open after Done")
    }

    /// An article can be read while the rest of it is still being saved. The
    /// controls stay open when the saved copy replaces the first one.
    @MainActor
    func testAppearanceControlsStayOpenWhenTheArticleFinishesSaving() async throws {
        let site = try LocalArticle(photo: nil)
        let address = try await site.start()
        defer { site.stop() }
        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        addArticle(at: address, in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        XCTAssertTrue(article.appears(within: 30), "The article was not listed")
        article.tap()
        XCTAssertTrue(app.webViews.staticTexts[site.title].firstMatch.appears(within: 20), "The article did not open")
        // The notice comes with the saved copy, which has no photo.
        let notice = app.buttons["reader.notice.close"]
        XCTAssertFalse(notice.exists, "The article was already saved")

        app.buttons["Appearance"].firstMatch.tap()
        let controls = app.staticTexts["Primary Accent"]
        XCTAssertTrue(controls.appears(within: 5), "Appearance controls did not open")

        XCTAssertTrue(notice.appears(within: 90), "The article did not finish saving")
        XCTAssertTrue(controls.exists, "Appearance controls closed by themselves")
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
