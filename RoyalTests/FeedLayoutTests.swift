import XCTest
@testable import Royal

final class FeedLayoutTests: XCTestCase {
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
