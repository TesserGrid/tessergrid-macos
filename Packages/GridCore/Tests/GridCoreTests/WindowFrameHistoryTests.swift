import CoreGraphics
import Testing
@testable import GridCore

@Suite("WindowFrameHistory")
struct WindowFrameHistoryTests {
    @Test("Records frames, deduplicates consecutive matches, and pops in LIFO order")
    func recordAndUndo() {
        var history = WindowFrameHistory<String>(maxEntriesPerWindow: 3)
        let f1 = CGRect(x: 100, y: 100, width: 800, height: 600)
        let f2 = CGRect(x: 0, y: 38, width: 400, height: 500)
        let f3 = CGRect(x: 400, y: 38, width: 400, height: 500)
        let f4 = CGRect(x: 800, y: 38, width: 400, height: 500)

        history.record(f1, for: "win-1")
        history.record(CGRect(x: 100.4, y: 99.6, width: 800, height: 600), for: "win-1") // duplicate within 1pt
        history.record(f2, for: "win-1")
        history.record(f3, for: "win-1")
        history.record(f4, for: "win-1") // evicts f1 because maxEntriesPerWindow == 3

        #expect(history.canUndo(for: "win-1"))
        #expect(history.popLast(for: "win-1") == f4)
        #expect(history.popLast(for: "win-1") == f3)
        #expect(history.popLast(for: "win-1") == f2)
        #expect(history.popLast(for: "win-1") == nil)
        #expect(!history.canUndo(for: "win-1"))
    }

    @Test("Evicts oldest tracked windows beyond maxTrackedWindows and supports predicate pruning")
    func evictionAndPredicatePruning() {
        var history = WindowFrameHistory<String>(maxEntriesPerWindow: 5, maxTrackedWindows: 2)
        let frame = CGRect(x: 0, y: 0, width: 500, height: 400)

        history.record(frame, for: "pid1-a")
        history.record(frame, for: "pid2-a")
        history.record(frame, for: "pid1-b") // evicts pid1-a

        #expect(history.trackedWindowCount == 2)
        #expect(!history.canUndo(for: "pid1-a"))
        #expect(history.canUndo(for: "pid2-a"))
        #expect(history.canUndo(for: "pid1-b"))

        history.clear { $0.hasPrefix("pid1-") }
        #expect(history.trackedWindowCount == 1)
        #expect(!history.canUndo(for: "pid1-b"))
        #expect(history.canUndo(for: "pid2-a"))
    }

    @Test("Clamps non-positive limits, respects exact 1pt tolerance, refreshes LRU on duplicate/pop, and clears")
    func capacityClampingToleranceAndLRURefresh() {
        // Non-positive limits clamp to 1
        var tiny = WindowFrameHistory<String>(maxEntriesPerWindow: 0, maxTrackedWindows: -5)
        #expect(tiny.maxEntriesPerWindow == 1)
        #expect(tiny.maxTrackedWindows == 1)

        let base = CGRect(x: 100, y: 200, width: 800, height: 600)
        tiny.record(base, for: "w1")
        // Exact 1.0pt delta is considered duplicate and ignored
        tiny.record(CGRect(x: 101, y: 199, width: 801, height: 599), for: "w1")
        let poppedBase = tiny.popLast(for: "w1")
        #expect(poppedBase == base)
        #expect(tiny.trackedWindowCount == 0)

        // 1.01pt delta is distinct and replaces base when maxEntriesPerWindow == 1
        let shifted = CGRect(x: 101.01, y: 200, width: 800, height: 600)
        tiny.record(base, for: "w1")
        tiny.record(shifted, for: "w1")
        let poppedShifted = tiny.popLast(for: "w1")
        let poppedEmpty = tiny.popLast(for: "w1")
        #expect(poppedShifted == shifted)
        #expect(poppedEmpty == nil)

        // Duplicate record refreshes LRU order so w1 survives eviction when w3 arrives
        var lru = WindowFrameHistory<String>(maxEntriesPerWindow: 4, maxTrackedWindows: 2)
        lru.record(base, for: "w1")
        lru.record(base, for: "w2")
        lru.record(base, for: "w1") // touches w1 -> w2 is now oldest
        lru.record(base, for: "w3") // evicts w2, keeps w1 and w3
        #expect(lru.canUndo(for: "w1"))
        #expect(!lru.canUndo(for: "w2"))
        #expect(lru.canUndo(for: "w3"))

        // Non-empty popLast also refreshes LRU recency
        lru.record(shifted, for: "w1")
        _ = lru.popLast(for: "w1") // w1 still has `base` and is now most recent; w3 is oldest
        lru.record(base, for: "w4") // evicts w3, keeps w1 and w4
        #expect(lru.canUndo(for: "w1"))
        #expect(!lru.canUndo(for: "w3"))
        #expect(lru.canUndo(for: "w4"))

        // clear(for:), clear(where:) with no match, and clearAll()
        lru.clear { _ in false }
        #expect(lru.trackedWindowCount == 2)
        lru.clear(for: "w1")
        #expect(lru.trackedWindowCount == 1)
        lru.clearAll()
        #expect(lru.trackedWindowCount == 0)
        let poppedCleared = lru.popLast(for: "w4")
        #expect(poppedCleared == nil)
    }
}
