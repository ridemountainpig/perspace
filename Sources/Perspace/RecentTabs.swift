import Foundation

/// The order ⌃Tab follows: a window's folders, most recently shown first (like ⌘Tab for apps).
/// While ⌃ is held the list stays as it was at the first press, so pressing Tab again goes further back instead of
/// bouncing between two folders; releasing ⌃ puts the folder landed on at the front.
struct RecentTabs {
    /// Folders this window has shown, most recent first
    private(set) var order: [UUID] = []
    /// The list being stepped through while ⌃ is held, and where in it we are
    private var cycle: (list: [UUID], position: Int)?

    /// A folder is now the one in use. Ignored for a folder ⌃Tab is only passing through; any other one
    /// (clicked in the sidebar while ⌃ is held, say) ends the switch.
    mutating func note(_ id: UUID) {
        if let cycle, cycle.list[cycle.position] == id { return }
        finish()
        moveToFront(id)
    }

    /// The folder to show next: offset 1 goes to less recently used ones, -1 the other way, wrapping around.
    /// - Parameters:
    ///   - current: the folder shown now
    ///   - tabs: the workspace's folders in sidebar order. Those not shown yet come last, going down the sidebar from the current one.
    ///   - skipped: the folder in the other pane, which can't be shown twice
    /// - Returns: nil when there is no other folder to go to
    mutating func step(_ offset: Int, from current: UUID, in tabs: [UUID], skipping skipped: UUID? = nil) -> UUID? {
        let existing = Set(tabs)
        guard existing.contains(current) else { return nil }
        note(current)
        order.removeAll { !existing.contains($0) }
        if cycle == nil {
            let start = tabs.firstIndex(of: current) ?? 0
            let unseen = (tabs[start...] + tabs[..<start]).filter { !order.contains($0) }
            cycle = (order + unseen, 0)
        }
        guard let (list, from) = cycle else { return nil }
        // A folder can be closed, or move to the other pane, while ⌃ is held
        var position = from
        repeat {
            position = ((position + offset) % list.count + list.count) % list.count
        } while position != from && (!existing.contains(list[position]) || list[position] == skipped)
        guard position != from else { return nil }
        cycle = (list, position)
        return list[position]
    }

    /// ⌃ was released: the folder landed on becomes the most recent one
    mutating func finish() {
        guard let (list, position) = cycle else { return }
        cycle = nil
        moveToFront(list[position])
    }

    private mutating func moveToFront(_ id: UUID) {
        guard order.first != id else { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }
}
