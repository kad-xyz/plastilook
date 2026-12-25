import ModelCore
import XCTest

/// `AppFormats.swift` is compiled into this bundle, see project.yml.
final class FormatSettingTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suite = "plastilook.tests.\(UUID())"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testDefaultsFollowRegistry() {
        for format in AppFormats.registry.formats {
            XCTAssertEqual(FormatSetting.isEnabled(format, defaults), format.enabledByDefault, format.id)
        }
        var format = ModelFormat.step
        format.enabledByDefault = false
        XCTAssertFalse(FormatSetting.isEnabled(format, defaults))
    }

    func testSetAndReadBack() {
        FormatSetting.set(.step, enabled: false, defaults)
        XCTAssertFalse(FormatSetting.isEnabled(.step, defaults))
        XCTAssertTrue(FormatSetting.isEnabled(.plasticity, defaults))
        XCTAssertEqual(defaults.object(forKey: "format.step.enabled") as? Bool, false)
        FormatSetting.set(.step, enabled: true, defaults)
        XCTAssertTrue(FormatSetting.isEnabled(.step, defaults))
    }

    func testUnknownStoredKeyIsIgnored() {
        defaults.set(false, forKey: "format.unknown.enabled")
        // Not a switch position either.
        defaults.set("off", forKey: "format.step.enabled")
        XCTAssertTrue(FormatSetting.isEnabled(.step, defaults))
        XCTAssertTrue(FormatSetting.isEnabled(.plasticity, defaults))
    }

    func testPreviewIsDeclinedOnlyWhenSwitchedOff() {
        let step = URL(fileURLWithPath: "/a.step"), plasticity = URL(fileURLWithPath: "/a.plasticity")
        XCTAssertFalse(AppFormats.isSwitchedOff(step, defaults))
        FormatSetting.set(.step, enabled: false, defaults)
        XCTAssertTrue(AppFormats.isSwitchedOff(step, defaults))
        XCTAssertFalse(AppFormats.isSwitchedOff(plasticity, defaults))
        // Has no switch: the preview shows its message about the wrong type.
        XCTAssertFalse(AppFormats.isSwitchedOff(URL(fileURLWithPath: "/a.txt"), defaults))
    }

    func testDrawingsHaveASwitch() {
        for format in [ModelFormat.dxf, .dwg] {
            let url = URL(fileURLWithPath: "/a.\(format.id)")
            XCTAssertFalse(AppFormats.isSwitchedOff(url, defaults))
            XCTAssertEqual(AppFormats.thumbnailFormat(for: url, defaults)?.id, format.id)
            FormatSetting.set(format, enabled: false, defaults)
            XCTAssertTrue(AppFormats.isSwitchedOff(url, defaults))
            XCTAssertNil(AppFormats.thumbnailFormat(for: url, defaults))
        }
    }

    func testThumbnailFormat() {
        let step = URL(fileURLWithPath: "/a.step")
        XCTAssertEqual(AppFormats.thumbnailFormat(for: step, defaults)?.id, "step")
        XCTAssertNil(AppFormats.thumbnailFormat(for: URL(fileURLWithPath: "/a.plasticity"), defaults))
        XCTAssertNil(AppFormats.thumbnailFormat(for: URL(fileURLWithPath: "/a.txt"), defaults))
        FormatSetting.set(.step, enabled: false, defaults)
        XCTAssertNil(AppFormats.thumbnailFormat(for: step, defaults))
    }
}
