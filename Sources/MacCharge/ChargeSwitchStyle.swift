import SwiftUI

/// Visible state is independent of the system's graphite accent. The binding,
/// disabled state, keyboard button behavior and native toggle AX are preserved.
struct ChargeSwitchStyle: ToggleStyle {
    var showsLabel = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var size: CGSize {
        switch controlSize {
        case .large: CGSize(width: 60, height: 32)
        case .small: CGSize(width: 36, height: 20)
        case .mini: CGSize(width: 30, height: 16)
        default: CGSize(width: 44, height: 24)
        }
    }
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            if showsLabel { configuration.label; Spacer(minLength: 12) }
            Button {
                if reduceMotion { configuration.isOn.toggle() }
                else { withAnimation(.easeOut(duration: 0.12)) { configuration.isOn.toggle() } }
            } label: {
                Capsule()
                    .fill(configuration.isOn ? Color.blue : Color.primary.opacity(scheme == .dark ? 0.12 : 0.14))
                    .overlay(alignment: .leading) {
                        Circle().fill(.white)
                            .shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
                            .frame(width: size.height - 6, height: size.height - 6)
                            .padding(3)
                            .offset(x: configuration.isOn ? size.width - size.height : 0)
                    }
                    .frame(width: size.width, height: size.height)
                    .contentShape(Capsule())
            }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.38)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
