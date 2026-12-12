import Observation

@main
@available(macOS 14.0, *)
enum DashboardFixtures {
    @MainActor static func main() {
        let state = DashboardState(systemFont: false)
        precondition(state.metrics.map { $0.tab.rawValue } == ["posts", "memos", "inbox", "config"])
        let posts = state.metrics[0], inbox = state.metrics[2]
        state.update(0, value: "128", detail: "最近：3 分钟前")
        state.update(2, value: "12", detail: "进行中的会话")
        state.update(-1, value: "0", detail: "")
        state.update(4, value: "0", detail: "")
        precondition(posts.value == "128" && inbox.value == "12")
        withObservationTracking {
            _ = posts.value
            _ = posts.detail
            _ = inbox.hasUnread
        } onChange: {
            fatalError("Identical values and changes to unrelated fields must not invalidate these observations")
        }
        state.update(0, value: "128", detail: "最近：3 分钟前")
        state.setUnread(false)
        state.update(1, value: "20", detail: "公开说说")
        state.systemFont = true
        precondition(state.metrics[0] === posts && state.systemFont)
        let next = DashboardState(systemFont: true)
        next.setUnread(true)
        precondition(next.metrics[2].hasUnread && !inbox.hasUnread)
        next.setUnread(false)
        precondition(!next.metrics[2].hasUnread && next.metrics[0].value == "…")
    }
}
