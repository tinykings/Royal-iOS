import XCTest
@testable import Royal

final class BlockedWordsTests: XCTestCase {
    func testMatchesWholeWordsIgnoringCaseAndAccents() {
        let blocked = BlockedWords(["cat", "election results", "C++", "cafe"])
        XCTAssertTrue(blocked.blocks("My CAT did a thing!"))
        XCTAssertTrue(blocked.blocks("cat"))
        XCTAssertFalse(blocked.blocks("A new category of phone"))
        XCTAssertFalse(blocked.blocks("Bobcats"))
        XCTAssertTrue(blocked.blocks("Live: Election Results tonight"))
        XCTAssertFalse(blocked.blocks("Election day"))
        XCTAssertTrue(blocked.blocks("Learning C++ in 2026"))
        XCTAssertTrue(blocked.blocks("Best Café in town"))
    }

    func testEmptyListBlocksNothing() {
        XCTAssertFalse(BlockedWords([]).blocks("Anything"))
        XCTAssertFalse(BlockedWords(["  ", "\"\"", "“ ”"]).blocks("Anything"))
    }

    func testMatchesThreeWordPhrasesAcrossWhitespace() {
        let blocked = BlockedWords(["election results today"])
        XCTAssertTrue(blocked.blocks("Live: Election Results Today!"))
        XCTAssertTrue(blocked.blocks("Live: Election\u{00a0}Results\t\nToday!"))
        XCTAssertFalse(blocked.blocks("Election Results Tomorrow"))
        XCTAssertFalse(blocked.blocks("Election Results Todayish"))
        XCTAssertFalse(blocked.blocks("Reelection Results Today"))
        XCTAssertFalse(blocked.blocks("Election Results Are In Today"))
    }

    func testMatchesPhrasesWithSurroundingQuotesInStoredEntries() {
        for entry in ["\"election results today\"", "  “ election  results today ”  ",
                      "'election results today'", "‘election results today’"] {
            let blocked = BlockedWords([entry])
            XCTAssertTrue(blocked.blocks("Election Results Today"), entry)
            XCTAssertTrue(blocked.blocks("“Election Results Today”"), entry)
            XCTAssertNil(blocked.normalized("ELECTION RESULTS TODAY"), entry)
        }
        let blocked = BlockedWords(["today's \"final\" results"])
        XCTAssertTrue(blocked.blocks("Today's \"final\" results are in"))
        XCTAssertFalse(blocked.blocks("Today's final results are in"))
    }

    func testNormalizedTrimsAndRejectsDuplicates() {
        let blocked = BlockedWords(["Cat"])
        XCTAssertEqual(blocked.normalized("  big   dog "), "big dog")
        XCTAssertEqual(blocked.normalized("  “big   dog today” "), "“big dog today”")
        XCTAssertNil(blocked.normalized("cat"))
        XCTAssertNil(blocked.normalized("\"cat\""))
        XCTAssertNil(blocked.normalized("“ ”"))
        XCTAssertNil(blocked.normalized("   "))
    }
}
