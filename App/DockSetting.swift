import AppKit

/// Whether the app shows a Dock icon and a menu bar. Off until the user turns it on.
enum DockSetting {
    static let key = "showInDock"

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    static func set(_ on: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key)
    }

    static func policy(_ on: Bool) -> NSApplication.ActivationPolicy {
        on ? .regular : .accessory
    }
}
