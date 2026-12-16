import StagehandCore

struct HotKeyActionTable {
    private var lastID: UInt32 = 0
    private var actions: [UInt32: NavigationAction] = [:]

    mutating func nextID() -> UInt32 {
        lastID = lastID == .max ? 1 : lastID + 1
        return lastID
    }

    mutating func assign(_ action: NavigationAction, to id: UInt32) {
        actions[id] = action
    }

    mutating func removeAll() {
        actions.removeAll()
    }

    func action(for id: UInt32) -> NavigationAction? {
        actions[id]
    }
}
