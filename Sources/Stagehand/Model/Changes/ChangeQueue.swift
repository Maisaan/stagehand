@MainActor
final class ChangeQueue<Item> {
    private var items: [Item] = []
    private var task: Task<Void, Never>?
    private(set) var generation = 0

    var isProcessing: Bool { task != nil }
    var count: Int { items.count }
    var first: Item? { items.first }

    func contains(where predicate: (Item) -> Bool) -> Bool { items.contains(where: predicate) }

    func append(_ item: Item) { items.append(item) }

    func removeFirst() -> Item? { items.isEmpty ? nil : items.removeFirst() }

    func startIfIdle(_ process: @escaping @MainActor (Int) async -> Void) {
        guard task == nil else { return }
        generation += 1
        let generation = generation
        task = Task { await process(generation) }
    }

    func isCurrent(_ generation: Int) -> Bool { generation == self.generation && !Task.isCancelled }

    func finish(generation: Int) -> Bool {
        guard isCurrent(generation) else { return false }
        task = nil
        return true
    }

    @discardableResult
    func cancel() -> [Item] {
        generation += 1
        task?.cancel()
        task = nil
        defer { items.removeAll() }
        return items
    }
}
