import Network
import XCTest

/// The notice above an article that could not be saved whole: it goes with
/// the page, and once closed it stays closed.
final class ReaderNoticeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testNoticeScrollsAwayAndStaysClosed() async throws {
        let site = try PageWithMissingPhoto()
        let address = try await site.start()
        defer { site.stop() }

        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        add(address, in: app)
        XCTAssertTrue(article.waitForExistence(timeout: 30), "The article was not listed")
        // The photo is waited for before the article is called incomplete.
        let incomplete = article.descendants(matching: .any)["Partial capture"].firstMatch
        XCTAssertTrue(incomplete.waitForExistence(timeout: 90), "The article was not saved as incomplete")

        article.tap()
        let title = app.webViews.firstMatch.staticTexts[site.title].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The article did not open")
        let close = app.buttons["reader.notice.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "There is no way to close the notice")
        sleep(1)
        try save(app.screenshot(), name: "notice")
        XCTAssertGreaterThan(title.frame.minY, close.frame.maxY, "The notice covers the article")
        let titleWithNotice = title.frame.minY

        app.swipeUp()
        sleep(1)
        try save(app.screenshot(), name: "notice_scrolled")
        XCTAssertFalse(close.isHittable, "The notice stayed on screen while reading")
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(close.waitForExistence(timeout: 5))

        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The notice did not close")
        sleep(1)
        try save(app.screenshot(), name: "notice_closed")
        XCTAssertLessThan(title.frame.minY, titleWithNotice, "The notice left a gap")

        // It is closed for good, and the menu still has it.
        app.terminate()
        let again = launchAtLibrary()
        chooseLibraryList(in: again)
        article.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 20), "The article did not open again")
        sleep(1)
        XCTAssertFalse(close.exists, "The closed notice came back")
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        again.buttons["More"].firstMatch.tap()
        again.buttons["What’s Missing"].firstMatch.tap()
        let alert = again.alerts["This Article Is Incomplete"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "The menu does not say what is missing")
        XCTAssertTrue(alert.buttons["Refresh"].exists)
        try save(again.screenshot(), name: "notice_menu")
        alert.buttons["Close"].tap()
    }

    @MainActor
    private func add(_ address: String, in app: XCUIApplication) {
        app.buttons["Add"].tap()
        let addURL = app.buttons["Add URL…"]
        XCTAssertTrue(addURL.waitForExistence(timeout: 5), "Add URL menu item not found")
        addURL.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "URL field not found")
        sleep(1)
        field.tap()
        field.typeText(address)
        app.navigationBars["Add URL"].buttons["Add"].tap()
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}

/// One page on this machine, with a photo that never arrives.
private final class PageWithMissingPhoto: Sendable {
    let title = "The Surveyor’s Marks \(UUID().uuidString.prefix(4))"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "PageWithMissingPhoto")

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> String {
        let text = String(repeating: "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>", count: 40)
        let page = """
            <!doctype html><html><head><title>\(title)</title></head><body><article><h1>\(title)</h1>\
            \(text)<figure><img src="/photo.jpg" width="640" height="480"></figure>\(text)</article></body></html>
            """
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                // Nobody answers for the photo.
                guard !request.hasPrefix("GET /photo.jpg") else { return }
                let body = Data(page.utf8)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { continuation.resume(returning: listener.port?.rawValue ?? 0) }
            }
            listener.start(queue: queue)
        }
        return "http://localhost:\(port)/\(title.suffix(4))"
    }

    func stop() {
        listener.cancel()
    }
}
