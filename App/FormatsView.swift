import ModelCore
import SwiftUI

/// One switch for every format PlastiLook knows.
struct FormatsView: View {
    let strings: UIStrings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: strings.formatsTitle)
                .font(.headline)

            VStack(spacing: 0) {
                ForEach(AppFormats.registry.formats) { format in
                    if format.id != AppFormats.registry.formats.first?.id { Divider() }
                    FormatRow(format: format)
                }
            }
            .padding(.horizontal, 12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

            Text(verbatim: strings.formatsHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FormatRow: View {
    let format: ModelFormat
    @State private var isOn: Bool

    init(format: ModelFormat) {
        self.format = format
        _isOn = State(initialValue: FormatSetting.isEnabled(format))
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(verbatim: format.displayName)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.vertical, 8)
        .onChange(of: isOn) { _, on in
            FormatSetting.set(format, enabled: on)
        }
    }
}
