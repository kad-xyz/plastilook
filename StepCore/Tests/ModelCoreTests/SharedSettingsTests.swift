import XCTest
@testable import ModelCore

final class SharedSettingsTests: XCTestCase {
    func testSuiteNameNeedsAnExpandedValue() {
        XCTAssertEqual(
            SharedSettings.groupName(fromInfoValue: "TEAM.local.steplook"), "TEAM.local.steplook")
        XCTAssertNil(SharedSettings.groupName(fromInfoValue: nil))
        XCTAssertNil(SharedSettings.groupName(fromInfoValue: ""))
        XCTAssertNil(SharedSettings.groupName(fromInfoValue: ".local.steplook"))
        XCTAssertNil(SharedSettings.groupName(fromInfoValue: "$(DEVELOPMENT_TEAM).local.steplook"))
    }

    /// The test bundle has no group name in its Info.plist.
    func testFallsBackToStandardDefaults() {
        XCTAssertNil(SharedSettings.suiteName)
        XCTAssertTrue(SharedSettings.defaults() === UserDefaults.standard)
        XCTAssertTrue(LanguageSetting.defaults() === UserDefaults.standard)
    }
}
