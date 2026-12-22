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
}
