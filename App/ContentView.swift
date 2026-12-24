import AppKit
import ModelCore
import SwiftUI

struct ContentView: View {
    @Environment(\.openURL) private var openURL
    @State private var showInDock = DockSetting.isOn()
    @State private var language = LanguageSetting.current()

    private var strings: UIStrings { .forLanguage(language) }

    /// General → Login Items & Extensions. The pane itself is titled "Login Items".
    private static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    )!

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)

            Text(verbatim: "PlastiLook")
                .font(.title.weight(.semibold))
                .padding(.top, 4)

            Text(verbatim: strings.appHint(for: AppFormats.registry.formats))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            Button {
                openURL(Self.settingsURL)
            } label: {
                Text(verbatim: strings.openSettings)
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 16)

            FormatsView(strings: strings)
                .padding(.top, 20)

            Toggle(isOn: $showInDock) {
                Text(verbatim: strings.showInDock)
            }
            .padding(.top, 16)
            .onChange(of: showInDock) { _, on in
                DockSetting.set(on)
                AppDelegate.applyDockSetting()
            }

            Picker(selection: $language) {
                ForEach(UILanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.nativeName).tag(language)
                }
            } label: {
                Text(verbatim: "English / Русский")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 16)
            .onChange(of: language) { _, new in
                LanguageSetting.set(new)
            }

            Text(verbatim: "\(strings.versionLabel) \(version)")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 16)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 20)
        .frame(width: 460)
        // The height follows the texts, which differ in length between the languages.
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension UILanguage {
    /// Every language is listed under its own name, so these are not in `UIStrings`.
    fileprivate var nativeName: String {
        switch self {
        case .en: "English"
        case .ru: "Русский"
        }
    }
}
