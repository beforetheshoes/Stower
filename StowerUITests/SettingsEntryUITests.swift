import UIKit
import XCTest

/// Settings can be reached two ways on each device. An iPhone has it in the
/// library toolbar and inside the filter sheet; the second replaces one sheet
/// with another, which is the kind of hand-off SwiftUI drops when it is done
/// in the wrong order. An iPad has it in the sidebar and on Command-comma.
final class SettingsEntryUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testSettingsOpensFromBothOfItsPlaces() throws {
        let app = launchAtLibrary()
        let settingsBar = app.navigationBars["Settings"]
        if UIDevice.current.userInterfaceIdiom == .pad {
            try openSettingsFromTheSidebarAndTheKeyboard(in: app, settingsBar: settingsBar)
        } else {
            try openSettingsFromTheToolbarAndTheFilterSheet(in: app, settingsBar: settingsBar)
        }
    }

    @MainActor
    private func openSettingsFromTheSidebarAndTheKeyboard(in app: XCUIApplication, settingsBar: XCUIElement) throws {
        openSidebar(in: app)
        let sidebarSettings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(sidebarSettings.waitForExistence(timeout: 5), "No Settings button in the sidebar")
        sidebarSettings.tap()
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 5), "Settings did not open from the sidebar")
        try save(app.screenshot(), name: "settings_from_sidebar")
        settingsBar.buttons["Done"].tap()
        XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 5), "Settings stayed open after Done")

        // Command-N goes first because iPadOS keeps Command-comma for its own
        // Settings app until the app has been sent a key: pressed before any
        // other, the shortcut leaves the app, and nothing in the app is asked.
        app.typeKey("n", modifierFlags: .command)
        let addSheet = app.navigationBars["Add URL"]
        XCTAssertTrue(addSheet.waitForExistence(timeout: 5), "Add URL did not open from Command-N")
        addSheet.buttons["Cancel"].tap()
        XCTAssertTrue(addSheet.waitForNonExistence(timeout: 5), "Add URL stayed open after Cancel")

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 5), "Settings did not open from Command-comma")
    }

    @MainActor
    private func openSettingsFromTheToolbarAndTheFilterSheet(in app: XCUIApplication, settingsBar: XCUIElement) throws {
        let toolbarSettings = app.buttons["Settings"]
        XCTAssertTrue(toolbarSettings.waitForExistence(timeout: 10), "No Settings button in the library toolbar")
        toolbarSettings.tap()
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 5), "Settings did not open from the toolbar")
        try save(app.screenshot(), name: "settings_from_toolbar")
        settingsBar.buttons["Done"].tap()
        XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 5), "Settings stayed open after Done")

        let filters = app.buttons["Filters"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5), "Filters button not found")
        filters.tap()
        let inbox = app.buttons["Inbox"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), "Filter sheet did not open")

        // Two buttons are named Settings now: the toolbar's, covered by the
        // sheet, and the sheet's own. The sheet's is the one that can be hit.
        let candidates = app.buttons.matching(identifier: "Settings").allElementsBoundByIndex
        let sheetSettings = try XCTUnwrap(candidates.last { $0.isHittable }, "No Settings button in the filter sheet")
        try save(app.screenshot(), name: "settings_filter_sheet")
        sheetSettings.tap()
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 8), "Settings did not open from the filter sheet")
        XCTAssertFalse(inbox.exists, "Filter sheet is still up behind Settings")
        try save(app.screenshot(), name: "settings_from_filters")
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
