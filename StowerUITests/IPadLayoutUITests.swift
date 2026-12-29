import UIKit
import XCTest

/// The regular-width layout: three columns, and a reader toolbar that shows
/// the tools an iPhone keeps in its More menu.
final class IPadLayoutUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad only")
    }

    // Not `async`: after a failed tap, XCTest runs this while the test still
    // holds the main actor, and waiting for that actor would never end.
    override func tearDownWithError() throws {
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor
    func testTheFullScreenButtonHidesBothSidebarsInLandscape() async throws {
        try await checkFullScreen(in: .landscapeLeft, name: "landscape")
    }

    @MainActor
    func testTheFullScreenButtonHidesBothSidebarsInPortrait() async throws {
        try await checkFullScreen(in: .portrait, name: "portrait")
    }

    /// The system's own sidebar button also leaves full screen. The article's
    /// button has to follow, or its next tap would do nothing.
    @MainActor
    func testOpeningTheSidebarLeavesFullScreen() async throws {
        let app = try await openArticle(in: .landscapeLeft)
        app.buttons["Full Screen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Exit Full Screen"].firstMatch.appears(within: 5), "Full screen did not start")

        let sidebar = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(sidebar.appears(within: 5), "No sidebar button in full screen")
        sidebar.tap()

        let fullScreen = app.buttons["Full Screen"].firstMatch
        XCTAssertTrue(fullScreen.appears(within: 5), "The button still offers to leave full screen")
        try save(app.screenshot(), name: "ipad_full_screen_left_by_sidebar")
        fullScreen.tap()
        XCTAssertTrue(app.buttons["Exit Full Screen"].firstMatch.appears(within: 5), "Full screen did not start again")
        XCTAssertTrue(fillsTheWindow(app), "The article does not fill the window the second time")
    }

    @MainActor
    private func checkFullScreen(in orientation: UIDeviceOrientation, name: String) async throws {
        let app = try await openArticle(in: orientation)
        try save(app.screenshot(), name: "ipad_reader_\(name)")

        // Upright, the reader beside the library is narrow: its other tools
        // stay in the More menu, but full screen is one tap away.
        if orientation == .portrait {
            XCTAssertFalse(app.buttons["Find"].exists, "Reader tools should not crowd a narrow toolbar")
        }
        XCTAssertTrue(app.buttons["More"].firstMatch.isHittable, "More menu not found")
        XCTAssertFalse(fillsTheWindow(app), "The article already fills the window")
        let fullScreen = app.buttons["Full Screen"].firstMatch
        XCTAssertTrue(fullScreen.appears(within: 5), "No Full Screen button on the article")
        XCTAssertTrue(fullScreen.isHittable, "The Full Screen button cannot be tapped")
        fullScreen.tap()

        let exit = app.buttons["Exit Full Screen"].firstMatch
        XCTAssertTrue(exit.appears(within: 5), "No way back from full screen")
        XCTAssertTrue(fillsTheWindow(app), "The article does not fill the window")
        try save(app.screenshot(), name: "ipad_reader_\(name)_full_screen")
        XCTAssertFalse(app.cells.firstMatch.isHittable, "The library column is still showing in full screen")
        for tool in ["Find", "Listen", "Article Tools"] {
            XCTAssertTrue(app.buttons[tool].firstMatch.appears(within: 5), "\(tool) is not in the wide reader toolbar")
        }

        XCTAssertTrue(exit.isHittable, "The Exit Full Screen button cannot be tapped")
        exit.tap()
        XCTAssertTrue(app.buttons["Full Screen"].firstMatch.appears(within: 5), "Full screen did not end")
        XCTAssertTrue(app.cells.firstMatch.appears(within: 5), "The library column did not come back")
        XCTAssertTrue(app.cells.firstMatch.isHittable, "The library column did not come back")
        try save(app.screenshot(), name: "ipad_reader_\(name)_after")
    }

    /// Opens the first article, saving one if the library is empty.
    @MainActor
    private func openArticle(in orientation: UIDeviceOrientation) async throws -> XCUIApplication {
        let app = XCUIApplication()
        // Turned first: turning an app that is running also opens or closes
        // its sidebar, a moment later.
        XCUIDevice.shared.orientation = orientation
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.appears(within: 10), "The app has no window")
        XCTAssertEqual(window.frame.width > window.frame.height, orientation.isLandscape, "The app is not turned the right way")
        chooseLibraryList(in: app)

        try await firstArticle(in: app).tap()
        XCTAssertTrue(app.webViews.firstMatch.appears(within: 30), "Reader web view not found")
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
