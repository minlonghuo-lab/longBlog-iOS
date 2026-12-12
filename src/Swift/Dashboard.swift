#if os(iOS) || LB_DASHBOARD_TESTS
import Observation

// Only display values cross this boundary. The existing workspace owns account
// changes, refresh scheduling and navigation. Each card observes its own data.
@available(macOS 14.0, *)
@MainActor @Observable
final class DashboardMetric {
    enum Tab: String { case posts, memos, inbox, config }

    let tab: Tab
    let title: String
    let symbol: String
    var value: String
    var detail = ""
    var hasUnread = false

    init(_ tab: Tab, _ title: String, _ symbol: String, _ initial: String) {
        self.tab = tab
        self.title = title
        self.symbol = symbol
        self.value = initial
    }
}

@available(macOS 14.0, *)
@MainActor @Observable
final class DashboardState {
    let metrics = [
        DashboardMetric(.posts, "文章", "doc.richtext", "…"),
        DashboardMetric(.memos, "公开说说", "text.bubble", "…"),
        DashboardMetric(.inbox, "终端留言", "apple.terminal", "—"),
        DashboardMetric(.config, "友链", "link", "—")
    ]
    var systemFont: Bool

    init(systemFont: Bool) {
        self.systemFont = systemFont
    }

    func update(_ index: Int, value: String, detail: String) {
        guard metrics.indices.contains(index) else { return }
        let metric = metrics[index]
        if metric.value != value { metric.value = value }
        if metric.detail != detail { metric.detail = detail }
    }

    func setUnread(_ unread: Bool) {
        let inbox = metrics[2]
        if unread != inbox.hasUnread { inbox.hasUnread = unread }
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

private struct DashboardPalette {
    let ink, muted, accent: Color

    func tint(_ tab: DashboardMetric.Tab) -> Color {
        switch tab {
        case .posts: accent
        case .memos: Color(uiColor: .systemTeal)
        case .inbox: Color(uiColor: .systemIndigo)
        case .config: Color(uiColor: .systemPink)
        }
    }
}

private struct DashboardTile: View {
    let metric: DashboardMetric
    let state: DashboardState
    let palette: DashboardPalette
    let select: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var numberSize = 30.0
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 14.0
    @ScaledMetric(relativeTo: .caption) private var detailSize = 12.0

    private func font(_ size: CGFloat, weight: Font.Weight) -> Font {
        if state.systemFont { return .system(size: size, weight: weight) }
        let family = weight == .regular ? "LXGWWenKaiLite-Regular" : "LXGWWenKaiLite-Medium"
        return .custom(family, fixedSize: size)
    }

    var body: some View {
        let tint = metric.hasUnread ? Color(uiColor: .systemRed) : palette.tint(metric.tab)
        Button {
            if !reduceMotion {
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.75)
            }
            select(metric.tab.rawValue)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: metric.symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(metric.title)
                        .font(font(titleSize, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.muted)
                }
                Text(metric.value)
                    .font(font(numberSize, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, 5)
                Text(metric.detail)
                    .font(font(detailSize, weight: .regular))
                    .foregroundStyle(metric.hasUnread ? tint : palette.muted)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(palette.ink)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .contentShape(Rectangle())
            .glassEffect(.regular.tint(tint.opacity(0.10)).interactive(), in: .rect(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboard." + metric.tab.rawValue)
        .accessibilityLabel(Text(metric.title))
        .accessibilityValue(Text(metric.detail.isEmpty ? metric.value : metric.value + "，" + metric.detail))
        .accessibilityHint("轻点跳转到对应页面")
    }
}

private struct DashboardGrid: View {
    let state: DashboardState
    let palette: DashboardPalette
    let select: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let count = typeSize.isAccessibilitySize ? 1 : 2
        VStack(spacing: 14) {
            ForEach(0..<(state.metrics.count / count), id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(0..<count, id: \.self) { column in
                        DashboardTile(metric: state.metrics[row * count + column], state: state, palette: palette, select: select)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
@objc(LBDashboardStats)
public final class LBDashboardStats: NSObject {
    private let state: DashboardState
    @objc public let controller: UIViewController

    @objc(initWithInk:muted:accent:systemFont:select:)
    public init(ink: UIColor, muted: UIColor, accent: UIColor, systemFont: Bool,
                select: @escaping (String) -> Void) {
        let model = DashboardState(systemFont: systemFont)
        let palette = DashboardPalette(ink: Color(uiColor: ink), muted: Color(uiColor: muted), accent: Color(uiColor: accent))
        let host = UIHostingController(rootView: DashboardGrid(state: model, palette: palette, select: select))
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        state = model
        controller = host
        super.init()
    }

    @objc(update:value:detail:)
    public func update(_ index: Int, value: String, detail: String) {
        state.update(index, value: value, detail: detail)
    }

    @objc public func setUnread(_ unread: Bool) {
        state.setUnread(unread)
    }

    @objc public func setSystemFont(_ enabled: Bool) {
        if state.systemFont != enabled { state.systemFont = enabled }
    }
}
#endif
