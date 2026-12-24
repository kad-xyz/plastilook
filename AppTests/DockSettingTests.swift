import AppKit
import XCTest

/// `DockSetting.swift` is compiled into this bundle, see project.yml.
final class DockSettingTests: XCTestCase {
    func testDockSettingDefaultsOffAndMapsToPolicy() throws {
        let suite = "plastilook.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(DockSetting.isOn(defaults))
        XCTAssertEqual(DockSetting.policy(false), .accessory)

        DockSetting.set(true, defaults)
        XCTAssertTrue(DockSetting.isOn(defaults))
        XCTAssertEqual(DockSetting.policy(true), .regular)

        DockSetting.set(false, defaults)
        XCTAssertFalse(DockSetting.isOn(defaults))
    }
}
