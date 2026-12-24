import XCTest
@testable import ModelCore

final class LanguageSettingTests: XCTestCase {
    func testDefaultLanguageIsEnglish() throws {
        try withDefaults { defaults in
            XCTAssertEqual(LanguageSetting.current(defaults), .en)
        }
    }

    func testLanguageIsStored() throws {
        try withDefaults { defaults in
            LanguageSetting.set(.ru, defaults)
            XCTAssertEqual(LanguageSetting.current(defaults), .ru)
            LanguageSetting.set(.en, defaults)
            XCTAssertEqual(LanguageSetting.current(defaults), .en)
        }
    }

    func testUnknownLanguageIsEnglish() throws {
        try withDefaults { defaults in
            defaults.set("xx", forKey: LanguageSetting.key)
            XCTAssertEqual(LanguageSetting.current(defaults), .en)
        }
    }

    func testSuiteNameNeedsAnExpandedValue() {
        XCTAssertEqual(
            LanguageSetting.groupName(fromInfoValue: "TEAM.local.steplook"), "TEAM.local.steplook")
        XCTAssertNil(LanguageSetting.groupName(fromInfoValue: nil))
        XCTAssertNil(LanguageSetting.groupName(fromInfoValue: ""))
        XCTAssertNil(LanguageSetting.groupName(fromInfoValue: ".local.steplook"))
        XCTAssertNil(LanguageSetting.groupName(fromInfoValue: "$(DEVELOPMENT_TEAM).local.steplook"))
    }

    /// The test bundle has no group name in its Info.plist.
    func testFallsBackToStandardDefaults() {
        XCTAssertNil(LanguageSetting.suiteName)
        XCTAssertTrue(LanguageSetting.defaults() === UserDefaults.standard)
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "steplook.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
