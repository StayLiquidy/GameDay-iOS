import XCTest
@testable import GameDay

final class GuideNamePolicyTests: XCTestCase {
    func testPlaceholderIDUsesProviderName() {
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: "dummy-4841", importedName: "NFL Network"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: "DUMMY-1", importedName: "NFL Network"))
    }

    func testMissingIDUsesProviderName() {
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: nil, importedName: "NFL Network"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: "", importedName: "NFL Network"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: "   ", importedName: "NFL Network"))
    }

    func testMatchupNameUsesProviderName() {
        let id = "ESPN(ESPN).us"
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: id, importedName: "NCAAF 01: NC State at Wake Forest 7:30pm"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: id, importedName: "NFL: Giants vs Lions"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: id, importedName: "NFL: Giants vs. Lions"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: id, importedName: "RugbyPass 02: Wales v Argentina"))
        XCTAssertTrue(GuideNamePolicy.usesProviderName(tvgID: id, importedName: "NFL: Giants @ Lions"))
    }

    func testOrdinaryChannelKeepsImportedName() {
        XCTAssertFalse(GuideNamePolicy.usesProviderName(tvgID: "nflnetwork.us", importedName: "NFL Network"))
        XCTAssertFalse(GuideNamePolicy.usesProviderName(tvgID: "WANF", importedName: "WANF"))
        XCTAssertFalse(GuideNamePolicy.usesProviderName(tvgID: "espn.us", importedName: "ESPN"))
    }
}
