/// Snapshots are value types. A fresh edit discards the redo branch.
public struct UndoStack<State> {
    private var past: [State] = []
    private var future: [State] = []
    private let limit: Int
    public private(set) var current: State

    public init(_ initial: State, limit: Int = 100) {
        self.current = initial
        self.limit = max(0, limit)
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func push(_ state: State) {
        past.append(current)
        if past.count > limit { past.removeFirst() }
        current = state
        future.removeAll(keepingCapacity: true)
    }

    @discardableResult
    public mutating func undo() -> State? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        current = previous
        return current
    }

    @discardableResult
    public mutating func redo() -> State? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        current = next
        return current
    }
}
