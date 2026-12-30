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
        XCTAssertTrue(sidebarSettings.appears(within: 5), "No Settings button in the sidebar")
        sidebarSettings.tap()
        XCTAssertTrue(settingsBar.appears(within: 5), "Settings did not open from the sidebar")
        try save(app.screenshot(), name: "settings_from_sidebar")
        settingsBar.buttons["Done"].tap()
        XCTAssertTrue(settingsBar.disappears(within: 5), "Settings stayed open after Done")

        // iPadOS opens its own Settings app on Command-comma unless the app has
        // claimed the shortcut, and an app can only do that while a keyboard is
        // attached. A simulator that has just started has one, so the app does
        // it at launch. The first key XCTest presses detaches it until the next
        // start, which is why Scripts/run-tests.sh starts the iPad anew. After
        // that a keyboard is there for a quarter of a second at each press:
        // Command alone gives the app that long to claim its shortcuts, which
        // is usually enough when this test is run again by itself.
        app.typeKey(.command, modifierFlags: [])

        app.typeKey("n", modifierFlags: .command)
        let addSheet = app.navigationBars["Add URL"]
        XCTAssertTrue(addSheet.appears(within: 5), "Add URL did not open from Command-N")
        addSheet.buttons["Cancel"].tap()
        XCTAssertTrue(addSheet.disappears(within: 5), "Add URL stayed open after Cancel")

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsBar.appears(within: 5), "Settings did not open from Command-comma")
    }

    @MainActor
    private func openSettingsFromTheToolbarAndTheFilterSheet(in app: XCUIApplication, settingsBar: XCUIElement) throws {
        let toolbarSettings = app.buttons["Settings"]
        XCTAssertTrue(toolbarSettings.appears(within: 10), "No Settings button in the library toolbar")
        toolbarSettings.tap()
        XCTAssertTrue(settingsBar.appears(within: 5), "Settings did not open from the toolbar")
        try save(app.screenshot(), name: "settings_from_toolbar")
        settingsBar.buttons["Done"].tap()
        XCTAssertTrue(settingsBar.disappears(within: 5), "Settings stayed open after Done")

        let filters = app.buttons["Filters"]
        XCTAssertTrue(filters.appears(within: 5), "Filters button not found")
        filters.tap()
        let inbox = app.buttons["Inbox"]
        XCTAssertTrue(inbox.appears(within: 5), "Filter sheet did not open")

        // Two buttons are named Settings now: the toolbar's, covered by the
        // sheet, and the sheet's own. The sheet's is the one that can be hit.
        let candidates = app.buttons.matching(identifier: "Settings").allElementsBoundByIndex
        let sheetSettings = try XCTUnwrap(candidates.last { $0.isHittable }, "No Settings button in the filter sheet")
        try save(app.screenshot(), name: "settings_filter_sheet")
        sheetSettings.tap()
        XCTAssertTrue(settingsBar.appears(within: 8), "Settings did not open from the filter sheet")
        XCTAssertFalse(inbox.exists, "Filter sheet is still up behind Settings")
        try save(app.screenshot(), name: "settings_from_filters")
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
