import UIKit
import XCTest

/// A table saved as a picture is too small to read on a phone until it is
/// opened by itself and zoomed.
final class ReaderImageUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testATappedImageOpensToBeZoomed() async throws {
        let site = try LocalArticle(photo: Self.table())
        let address = try await site.start()
        defer { site.stop() }

        let app = launchAtLibrary()
        chooseLibraryList(in: app)
        addArticle(at: address, in: app)
        let article = app.cells.containing(NSPredicate(format: "label CONTAINS %@", site.title)).firstMatch
        XCTAssertTrue(article.appears(within: 30), "The article was not listed")
        article.tap()

        let photo = app.webViews.firstMatch.images["Heights by lock"].firstMatch
        XCTAssertTrue(photo.appears(within: 30), "The article opened without its picture")
        try save(app.screenshot(), name: "image_in_article")
        photo.tap()

        let close = app.buttons["Close Image"]
        XCTAssertTrue(close.appears(within: 5), "The picture did not open")
        // The article behind it still has its own, smaller one.
        let enlarged = app.otherElements["Enlarged Image"].images["Heights by lock"].firstMatch
        XCTAssertTrue(enlarged.appears(within: 20), "The picture is not shown")
        let fitted = enlarged.frame.width
        try save(app.screenshot(), name: "image_open")

        enlarged.doubleTap()
        let isLarger = NSPredicate { _, _ in enlarged.frame.width > fitted * 1.8 }
        await fulfillment(of: [expectation(for: isLarger, evaluatedWith: nil)], timeout: 5)
        try save(app.screenshot(), name: "image_zoomed")
        enlarged.doubleTap()
        let isFitted = NSPredicate { _, _ in abs(enlarged.frame.width - fitted) < 2 }
        await fulfillment(of: [expectation(for: isFitted, evaluatedWith: nil)], timeout: 5)

        close.tap()
        XCTAssertTrue(close.disappears(within: 5), "The picture did not close")
        XCTAssertTrue(photo.isHittable, "The article is not where it was")

        // Pulled down, it closes as well.
        photo.tap()
        XCTAssertTrue(enlarged.appears(within: 20), "The picture did not open again")
        enlarged.swipeDown()
        XCTAssertTrue(close.disappears(within: 5), "Pulling the picture down did not close it")
    }

    /// Small print, sharp enough to be read once it is enlarged.
    @MainActor
    private static func table() -> Data {
        let size = CGSize(width: 1800, height: 1100)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for row in 0 ..< 25 {
                for column in 0 ..< 9 {
                    let text = row == 0 ? "Lock \(column + 1)" : "\(100 + row * 7 + column * 13) ft"
                    let font = UIFont.systemFont(ofSize: 26, weight: row == 0 ? .bold : .regular)
                    text.draw(at: CGPoint(x: 30 + column * 195, y: 20 + row * 42), withAttributes: [.font: font])
                }
            }
        }
    }

    private func save(_ screenshot: XCUIScreenshot, name: String) throws {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/stower_\(name).png"))
    }
}
