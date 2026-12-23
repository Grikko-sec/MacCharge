import SwiftUI

/// Shared layout for every settings page except the dashboard:
/// a header (icon, title, subtitle), then titled groups of rows.
extension PreferencesSection {
    var tint: Color {
        switch self {
        case .dashboard, .popover, .about: .blue
        case .charging, .battery: .green
        case .features: .orange
        case .sleep: .indigo
        case .energy: .teal
        case .shortcuts: .purple
        case .menuBar, .general: .gray
        }
    }
}

struct SettingsPageHeader: View {
    let section: PreferencesSection
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: section.icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(section.tint.gradient, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(section.rawValue).font(.system(size: 22, weight: .bold))
                Text(section.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SettingsPage<Content: View>: View {
    let section: PreferencesSection
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsPageHeader(section: section)
                content
            }
            .font(.system(size: 13))
            .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            ReferenceCard { VStack(alignment: .leading, spacing: 0) { content }.padding(.horizontal, 2) }
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsRow<Accessory: View>: View {
    let icon: String
    let title: String
    var detail: String?
    var tint: Color = .accentColor
    @ViewBuilder let accessory: Accessory
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 28, height: 28).background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.vertical, 7)
    }
}

extension SettingsRow where Accessory == Text {
    /// Read-only value row.
    init(icon: String, title: String, detail: String? = nil, tint: Color = .accentColor, value: String) {
        self.init(icon: icon, title: title, detail: detail, tint: tint) {
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 40) }
}

struct StatusPill: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4).background(tint.opacity(0.12), in: Capsule())
    }
}

/// Charge level with the registered limit marked, as in the popover.
struct LimitBar: View {
    let percentage: Int?
    let limit: Int?
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(nsColor: .separatorColor).opacity(0.35))
                if let percentage {
                    Capsule().fill(Color.green.gradient).frame(width: geometry.size.width * CGFloat(percentage) / 100)
                }
                if let limit {
                    Capsule().fill(Color.primary.opacity(0.85)).frame(width: 3, height: 18)
                        .offset(x: geometry.size.width * CGFloat(limit) / 100 - 1.5)
                }
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}
