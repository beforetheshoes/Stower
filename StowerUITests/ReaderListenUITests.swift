import XCTest

/// While an article is read aloud, its controls stay over the page, and the
/// page goes along with the reading. None of this waits for the voice, which
/// has to be downloaded first.
final class ReaderListenUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testControlsStayOnScreenAndThePageFollows() async throws {
        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        let site = try LocalArticle(photo: Data(), isVaried: true)
        let address = try await site.start()
        addArticle(at: address, in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        XCTAssertTrue(article.appears(within: 30), "The article was not listed")
        article.tap()
        let title = app.webViews.firstMatch.staticTexts[site.title].firstMatch
        XCTAssertTrue(title.appears(within: 20), "The article did not open")

        openListenPanel(in: app)
        let pause = app.buttons["Pause"].firstMatch
        let next = app.buttons["Next Sentence"].firstMatch
        let stop = app.buttons["Stop"].firstMatch
        XCTAssertTrue(next.appears(within: 5), "There are no controls over the article")
        sleep(1)
        XCTAssertTrue(stop.isHittable, "The controls are covered")
        // Off at the first sentence. The page behind must not get the tap.
        app.buttons["Previous Sentence"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        XCTAssertTrue(app.navigationBars.firstMatch.isHittable, "A tap on the controls reached the page")
        try save(app.screenshot(), name: "listen_start")

        // Far enough that the passage is below the first screen.
        for _ in 0..<25 { next.tap() }
        sleep(1)
        try save(app.screenshot(), name: "listen_followed")
        XCTAssertFalse(title.isHittable, "The page did not follow the reading")
        XCTAssertTrue(stop.isHittable, "The controls went away while the page moved")

        // Once scrolled away, the page stays where the reader put it.
        for _ in 0..<10 where !title.isHittable { app.swipeDown(velocity: .fast) }
        sleep(3)
        XCTAssertTrue(title.isHittable, "The page was pulled away while scrolling")
        let back = app.buttons["Back to Reading"].firstMatch
        XCTAssertTrue(back.appears(within: 10), "There is no way back to what is being read")
        try save(app.screenshot(), name: "listen_scrolled_away")
        back.tap()
        XCTAssertTrue(back.disappears(within: 5))
        sleep(1)
        XCTAssertFalse(title.isHittable, "The page did not go back to the passage")
        try save(app.screenshot(), name: "listen_back")

        stop.tap()
        XCTAssertTrue(next.disappears(within: 5), "The controls stayed after stopping")
        XCTAssertFalse(pause.exists)
        try save(app.screenshot(), name: "listen_stopped")
    }

    @MainActor
    private func openListenPanel(in app: XCUIApplication) {
        let listen = app.buttons.matching(identifier: "Listen")
        if !listen.firstMatch.exists {
            app.buttons["More"].firstMatch.tap()
            XCTAssertTrue(listen.firstMatch.appears(within: 5), "Listen is not in the menu")
        }
        listen.firstMatch.tap()
        let speed = app.staticTexts["Speed"].firstMatch
        XCTAssertTrue(speed.appears(within: 5), "The Listen panel did not open")
        sleep(1)
        listen.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        XCTAssertTrue(speed.disappears(within: 5), "The panel stayed over the article")
    }

    @MainActor
    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
