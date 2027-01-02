import XCTest
@testable import Royal

final class VideoPlayerTests: XCTestCase {
    @MainActor
    func testHandoffStartsAtLastWholeSecond() {
        XCTAssertEqual(YouTubePlayer.watchURL(videoId: "abc-123_xyz", position: 272.9).absoluteString,
                       "https://www.youtube.com/watch?v=abc-123_xyz&t=272s")
    }

    @MainActor
    func testHandoffOmitsUnavailableOrInvalidTime() {
        for position: Double? in [nil, -1, 0.5, .nan, .infinity] {
            XCTAssertEqual(YouTubePlayer.watchURL(videoId: "abc", position: position).absoluteString,
                           "https://www.youtube.com/watch?v=abc")
        }
    }
}
