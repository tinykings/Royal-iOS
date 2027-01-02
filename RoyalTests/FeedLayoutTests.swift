import XCTest
@testable import Royal

final class FeedLayoutTests: XCTestCase {
    func testVerticalToolbarTakesItsWidthOnlyFromLeftPane() {
        let original = FeedWidths(available: 951, toolbar: 0, split: true)
        let split = FeedWidths(available: 867, toolbar: 84, split: true)
        XCTAssertEqual(original.right, 475)
        XCTAssertEqual(split.right, original.right)
        XCTAssertEqual(split.left, original.left - 84)
        XCTAssertEqual(split.left + 1 + split.right, 867)
    }

    func testSingleFeedUsesAllAvailableSpace() {
        let widths = FeedWidths(available: 466, toolbar: 0, split: false)
        XCTAssertEqual(widths.left, 466)
        XCTAssertEqual(widths.right, 466)
    }

    @MainActor
    func testInnerDisplayShowsBothFeedsOnlyInLandscape() {
        XCTAssertTrue(ContentView.showsBothFeeds(in: CGSize(width: 951, height: 600)))
        XCTAssertFalse(ContentView.showsBothFeeds(in: CGSize(width: 669, height: 860)))
    }

    @MainActor
    func testCoverDisplayNarrowWindowsAndPhoneLandscapeUsePicker() {
        for size in [CGSize(width: 466, height: 678), CGSize(width: 678, height: 466),
                     CGSize(width: 475, height: 600), CGSize(width: 956, height: 440)] {
            XCTAssertFalse(ContentView.showsBothFeeds(in: size))
        }
    }
}

extension FeedLayoutTests {
    func testBrowsersExpandAndCloseIndependently() throws {
        let home = try XCTUnwrap(URL(string: "https://example.org"))
        let saved = try XCTUnwrap(URL(string: "https://reddit.com"))
        var browsers = FeedBrowsers()
        browsers.open(home, in: .home)
        browsers.open(saved, in: .saved)
        XCTAssertNil(browsers.fullScreenPane(split: true))
        XCTAssertEqual(browsers.fullScreenPane(split: false), .saved)

        browsers.toggleFullscreen(.home)
        XCTAssertEqual(browsers.fullScreenPane(split: true), .home)
        XCTAssertEqual(browsers.fullScreenPane(split: false), .home)
        browsers.toggleFullscreen(.home)
        XCTAssertNil(browsers.fullScreenPane(split: true))
        XCTAssertEqual(browsers.pages, [.home: home, .saved: saved])

        browsers.toggleFullscreen(.saved)
        browsers.close(.saved)
        XCTAssertNil(browsers.fullScreenPane(split: true))
        XCTAssertEqual(browsers.fullScreenPane(split: false), .home)
        XCTAssertEqual(browsers.pages, [.home: home])
        browsers.close(.home)
        XCTAssertNil(browsers.fullScreenPane(split: false))
    }
}
