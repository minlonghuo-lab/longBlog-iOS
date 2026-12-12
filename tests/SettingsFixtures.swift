@main
enum SettingsFixtures {
    @MainActor static func main() {
        if #available(macOS 14.0, *) {
            var modes: [Int] = []
            var fonts: [Bool] = []
            let state = LBPreferenceState(onAppearance: { modes.append($0) }, onFont: { fonts.append($0) })
            // Native raw values must stay independent of the visual row order.
            for (value, mode) in [(0, LBPreferenceMode.system), (1, .light), (2, .dark)] {
                state.update(appearance: value, systemFont: true)
                precondition(state.appearance == mode && state.systemFont)
                state.select(mode)
                state.useSystemFont(true)
            }
            precondition(modes.isEmpty && fonts.isEmpty)
            state.select(.system)
            state.useSystemFont(false)
            precondition(modes == [0] && fonts == [false])
            // Refused writes leave the last confirmed state intact.
            precondition(state.appearance == .dark && state.systemFont)
            state.update(appearance: 0, systemFont: false)
            precondition(state.appearance == .system && !state.systemFont)
            state.update(appearance: 99, systemFont: false)
            precondition(state.appearance == .light && modes == [0] && fonts == [false])
        }
    }
}
