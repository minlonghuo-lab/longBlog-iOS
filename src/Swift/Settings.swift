#if os(iOS) || LB_SETTINGS_TESTS
import Foundation
import Observation

// Matches LBAppearanceMode. Changes remain requests until LBTheme confirms
// them, so a dismissed page or expired session cannot change local UI state.
enum LBPreferenceMode: Int, CaseIterable {
    case light = 1, dark = 2, system = 0
}

@available(macOS 14.0, *)
@MainActor @Observable
final class LBPreferenceState {
    private(set) var appearance: LBPreferenceMode = .light
    private(set) var systemFont = false
    private let onAppearance: (Int) -> Void
    private let onFont: (Bool) -> Void

    init(onAppearance: @escaping (Int) -> Void, onFont: @escaping (Bool) -> Void) {
        self.onAppearance = onAppearance
        self.onFont = onFont
    }

    func update(appearance value: Int, systemFont enabled: Bool) {
        let next = LBPreferenceMode(rawValue: value) ?? .light
        if appearance != next { appearance = next }
        if systemFont != enabled { systemFont = enabled }
    }

    func select(_ mode: LBPreferenceMode) {
        if mode != appearance { onAppearance(mode.rawValue) }
    }

    func useSystemFont(_ enabled: Bool) {
        if enabled != systemFont { onFont(enabled) }
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

@MainActor
@objc(LBPreferences)
public final class LBPreferences: NSObject {
    private let state: LBPreferenceState
    @objc public let controller: UIViewController

    @objc(initWithFontPage:accent:surface:ink:muted:onAppearance:onFont:)
    public init(fontPage: Bool, accent: UIColor, surface: UIColor, ink: UIColor, muted: UIColor,
                onAppearance: @escaping (Int) -> Void, onFont: @escaping (Bool) -> Void) {
        let state = LBPreferenceState(onAppearance: onAppearance, onFont: onFont)
        self.state = state
        let content = PreferencePage(state: state, fontPage: fontPage, accent: Color(uiColor: accent),
                                     surface: Color(uiColor: surface), ink: Color(uiColor: ink),
                                     muted: Color(uiColor: muted))
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        controller = host
        super.init()
    }

    @objc(updateAppearance:systemFont:)
    public func update(appearance: Int, systemFont: Bool) {
        state.update(appearance: appearance, systemFont: systemFont)
    }
}

private extension LBPreferenceMode {
    var label: String {
        switch self {
        case .light: "浅色"
        case .dark: "深色"
        case .system: "跟随系统"
        }
    }

    var icon: String {
        switch self {
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        case .system: "circle.lefthalf.filled"
        }
    }
}

private struct PreferencePage: View {
    let state: LBPreferenceState
    let fontPage: Bool
    let accent, surface, ink, muted: Color

    private func font(_ style: Font.TextStyle, medium: Bool = false) -> Font {
        if state.systemFont { return .system(style, weight: medium ? .semibold : .regular) }
        return .custom(medium ? "LXGWWenKaiLite-Medium" : "LXGWWenKaiLite-Regular",
                       size: style == .title2 ? 22 : style == .footnote ? 13 : 17, relativeTo: style)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if fontPage { fontSettings } else { appearanceSettings }
                preview
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .foregroundStyle(ink)
        .tint(accent)
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassEffect(.regular.tint(surface.opacity(0.58)), in: .rect(cornerRadius: 22))
    }

    private var appearanceSettings: some View {
        panel {
            Text("外观模式")
                .font(font(.footnote, medium: true))
                .foregroundStyle(muted)
                .accessibilityAddTraits(.isHeader)
            ForEach(LBPreferenceMode.allCases, id: \.rawValue) { mode in
                let selected = state.appearance == mode
                Button {
                    state.select(mode)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: mode.icon)
                            .foregroundStyle(accent)
                            .frame(width: 26)
                            .accessibilityHidden(true)
                        Text(mode.label).font(font(.body, medium: selected))
                        Spacer(minLength: 0)
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("settings.appearance.\(mode)")
            }
        }
    }

    @ViewBuilder
    private var fontSettings: some View {
        panel {
            VStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .font(.title)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text("LJH 专属空间")
                    .font(font(.title2, medium: true))
                    .accessibilityAddTraits(.isHeader)
                Text("为最特别的人准备的专属定制设置。")
                    .font(font(.footnote))
                    .foregroundStyle(muted)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        panel {
            Toggle(isOn: Binding(get: { state.systemFont }, set: { state.useSystemFont($0) })) {
                Text("使用系统默认字体").font(font(.body, medium: true))
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("settings.font.system")
            Text("此设置同时应用于界面、文章与说说，重新打开应用后依然保留。")
                .font(font(.footnote))
                .foregroundStyle(muted)
        }
    }

    private var preview: some View {
        panel {
            Text(state.systemFont ? "阅读预览 · 系统默认字体" : "阅读预览 · 手稿字体")
                .font(font(.footnote, medium: true))
                .foregroundStyle(muted)
                .accessibilityAddTraits(.isHeader)
            Text("你好，愿每一次打开这里的阅读都舒心顺眼。")
                .font(font(.body))
                .lineSpacing(4)
        }
    }
}
#endif
