import UIKit
import XCTest

/// The regular-width layout: three columns, and a reader toolbar that shows
/// the tools an iPhone keeps in its More menu.
final class IPadLayoutUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor
    func testTheFullScreenButtonHidesBothSidebarsInLandscape() throws {
        try checkFullScreen(in: .landscapeLeft, name: "landscape")
    }

    @MainActor
    func testTheFullScreenButtonHidesBothSidebarsInPortrait() throws {
        try checkFullScreen(in: .portrait, name: "portrait")
    }

    /// The system's own sidebar button also leaves full screen. The article's
    /// button has to follow, or its next tap would do nothing.
    @MainActor
    func testOpeningTheSidebarLeavesFullScreen() throws {
        let app = try openArticle(in: .landscapeLeft)
        app.buttons["Full Screen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Exit Full Screen"].firstMatch.waitForExistence(timeout: 5), "Full screen did not start")

        let sidebar = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5), "No sidebar button in full screen")
        sidebar.tap()

        let fullScreen = app.buttons["Full Screen"].firstMatch
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 5), "The button still offers to leave full screen")
        try save(app.screenshot(), name: "ipad_full_screen_left_by_sidebar")
        fullScreen.tap()
        XCTAssertTrue(app.buttons["Exit Full Screen"].firstMatch.waitForExistence(timeout: 5), "Full screen did not start again")
        XCTAssertTrue(fillsTheWindow(app), "The article does not fill the window the second time")
    }

    @MainActor
    private func checkFullScreen(in orientation: UIDeviceOrientation, name: String) throws {
        let app = try openArticle(in: orientation)
        try save(app.screenshot(), name: "ipad_reader_\(name)")

        // Upright, the reader beside the library is narrow: its other tools
        // stay in the More menu, but full screen is one tap away.
        if orientation == .portrait {
            XCTAssertFalse(app.buttons["Find"].exists, "Reader tools should not crowd a narrow toolbar")
        }
        XCTAssertTrue(app.buttons["More"].firstMatch.isHittable, "More menu not found")
        XCTAssertFalse(fillsTheWindow(app), "The article already fills the window")
        let fullScreen = app.buttons["Full Screen"].firstMatch
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 5), "No Full Screen button on the article")
        XCTAssertTrue(fullScreen.isHittable, "The Full Screen button cannot be tapped")
        fullScreen.tap()

        let exit = app.buttons["Exit Full Screen"].firstMatch
        XCTAssertTrue(exit.waitForExistence(timeout: 5), "No way back from full screen")
        XCTAssertTrue(fillsTheWindow(app), "The article does not fill the window")
        try save(app.screenshot(), name: "ipad_reader_\(name)_full_screen")
        XCTAssertFalse(app.cells.firstMatch.isHittable, "The library column is still showing in full screen")
        for tool in ["Find", "Listen", "Article Tools"] {
            XCTAssertTrue(app.buttons[tool].firstMatch.waitForExistence(timeout: 5), "\(tool) is not in the wide reader toolbar")
        }

        XCTAssertTrue(exit.isHittable, "The Exit Full Screen button cannot be tapped")
        exit.tap()
        XCTAssertTrue(app.buttons["Full Screen"].firstMatch.waitForExistence(timeout: 5), "Full screen did not end")
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 5), "The library column did not come back")
        XCTAssertTrue(app.cells.firstMatch.isHittable, "The library column did not come back")
        try save(app.screenshot(), name: "ipad_reader_\(name)_after")
    }

    /// Opens the first article, saving one if the library is empty.
    @MainActor
    private func openArticle(in orientation: UIDeviceOrientation) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.orientation = orientation
        chooseLibraryList(in: app)

        if !app.cells.firstMatch.waitForExistence(timeout: 5) {
            addArticle(at: "https://www.oneusefulthing.org/p/15-times-to-use-ai-and-5-not-to", in: app)
        }
        let row = app.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 120), "No article to open")
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30), "Reader web view not found")
        return app
    }

    /// Whether the article's page reaches both side edges of the window.
    @MainActor
    private func fillsTheWindow(_ app: XCUIApplication) -> Bool {
        let window = app.windows.firstMatch
        let page = app.webViews.firstMatch
        let fills = NSPredicate { _, _ in
            abs(page.frame.width - window.frame.width) < 1 && abs(page.frame.minX - window.frame.minX) < 1
        }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: fills, object: nil)], timeout: 3) == .completed
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
