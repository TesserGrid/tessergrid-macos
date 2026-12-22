import CoreGraphics

/// Bounded per-window undo stack for restoring pre-snap window frames.
public struct WindowFrameHistory<WindowKey: Hashable>: Sendable where WindowKey: Sendable {
    public let maxEntriesPerWindow: Int
    public let maxTrackedWindows: Int
    private var stacks: [WindowKey: [CGRect]] = [:]
    private var accessOrder: [WindowKey] = []

    public init(maxEntriesPerWindow: Int = 20, maxTrackedWindows: Int = 200) {
        self.maxEntriesPerWindow = max(1, maxEntriesPerWindow)
        self.maxTrackedWindows = max(1, maxTrackedWindows)
    }

    /// Records `frame` for `key`, skipping consecutive duplicates (within 1pt tolerance).
    public mutating func record(_ frame: CGRect, for key: WindowKey) {
        var stack = stacks[key] ?? []
        if let last = stack.last, Self.approximatelyEqual(last, frame) {
            touch(key)
            return
        }
        stack.append(frame)
        if stack.count > maxEntriesPerWindow {
            stack.removeFirst(stack.count - maxEntriesPerWindow)
        }
        stacks[key] = stack
        touch(key)
        evictIfNeeded()
    }

    /// Pops and returns the most recently recorded pre-snap frame for `key`.
    public mutating func popLast(for key: WindowKey) -> CGRect? {
        guard var stack = stacks[key], let last = stack.popLast() else {
            return nil
        }
        if stack.isEmpty {
            stacks.removeValue(forKey: key)
            accessOrder.removeAll { $0 == key }
        } else {
            stacks[key] = stack
            touch(key)
        }
        return last
    }

    public func canUndo(for key: WindowKey) -> Bool {
        !(stacks[key]?.isEmpty ?? true)
    }

    public var trackedWindowCount: Int {
        stacks.count
    }

    public mutating func clear(for key: WindowKey) {
        stacks.removeValue(forKey: key)
        accessOrder.removeAll { $0 == key }
    }

    /// Removes all history entries whose keys match `predicate` (e.g., terminated PIDs).
    public mutating func clear(where predicate: (WindowKey) -> Bool) {
        let keysToRemove = stacks.keys.filter(predicate)
        guard !keysToRemove.isEmpty else { return }
        let removeSet = Set(keysToRemove)
        for key in removeSet {
            stacks.removeValue(forKey: key)
        }
        accessOrder.removeAll { removeSet.contains($0) }
    }

    public mutating func clearAll() {
        stacks.removeAll()
        accessOrder.removeAll()
    }

    private mutating func touch(_ key: WindowKey) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private mutating func evictIfNeeded() {
        while stacks.count > maxTrackedWindows, !accessOrder.isEmpty {
            let oldest = accessOrder.removeFirst()
            stacks.removeValue(forKey: oldest)
        }
    }

    private static func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 1.0) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }
}
