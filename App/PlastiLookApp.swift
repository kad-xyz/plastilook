import AppKit
import SwiftUI

@main
struct PlastiLookApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""

    var body: some Scene {
        // The only window: closing it quits the app. Its size is the size of the content.
        Window(title, id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.applyDockSetting()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Without a Dock icon there is no easy way back to a covered window, and a policy change
    /// can deactivate the app, so the window is brought to the front every time.
    static func applyDockSetting() {
        NSApp.setActivationPolicy(DockSetting.policy(DockSetting.isOn()))
        // On the next turn of the run loop: at launch the window is not on screen yet.
        DispatchQueue.main.async {
            // Plain `activate()` is refused after a launch from Finder: the window opens inactive.
            NSApp.activate(ignoringOtherApps: true)
            // The system may refuse to activate the app; the window must be visible anyway.
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
            }
        }
    }
}
