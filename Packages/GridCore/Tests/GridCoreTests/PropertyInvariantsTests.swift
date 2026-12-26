import CoreGraphics
import Foundation
import Testing
@testable import GridCore

/// Deterministic SplitMix64 generator so property/fuzz tests are 100% reproducible across runs.
private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(nextUInt64() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    mutating func nextBool() -> Bool {
        (nextUInt64() & 1) == 1
    }

    mutating func nextUUID() -> UUID {
        let hi = nextUInt64()
        let lo = nextUInt64()
        let bytes: uuid_t = (
            UInt8((hi >> 56) & 0xFF), UInt8((hi >> 48) & 0xFF),
            UInt8((hi >> 40) & 0xFF), UInt8((hi >> 32) & 0xFF),
            UInt8((hi >> 24) & 0xFF), UInt8((hi >> 16) & 0xFF),
            UInt8(((hi >> 8) & 0x0F) | 0x40), UInt8(hi & 0xFF),
            UInt8(((lo >> 56) & 0x3F) | 0x80), UInt8((lo >> 48) & 0xFF),
            UInt8((lo >> 40) & 0xFF), UInt8((lo >> 32) & 0xFF),
            UInt8((lo >> 24) & 0xFF), UInt8((lo >> 16) & 0xFF),
            UInt8((lo >> 8) & 0xFF), UInt8(lo & 0xFF)
        )
        return UUID(uuid: bytes)
    }

    mutating func nextContainer() -> CGRect {
        let origins: [(CGFloat, CGFloat)] = [
            (0, 0),
            (0, 38),
            (-2560, 0),
            (-1920, -1080),
            (1920, 25),
            (-1440, 200)
        ]
        let (ox, oy) = origins[nextInt(in: 0...(origins.count - 1))]
        let width = CGFloat(nextInt(in: 960...3840))
        let height = CGFloat(nextInt(in: 640...2160))
        return CGRect(x: ox, y: oy, width: width, height: height)
    }

    mutating func nextRegularLayout(index: Int) -> GridLayout {
        let cols = nextInt(in: 1...6)
        let rows = nextInt(in: 1...5)
        let margin = Double(nextInt(in: 0...24))
        let gap = Double(nextInt(in: 0...18))
        let minTrack = nextDouble(in: 0.08...0.14)

        if nextBool() {
            return GridLayout.uniform(
                id: nextUUID(),
                name: "Uniform-\(index)",
                rows: rows,
                columns: cols,
                outerMargin: margin,
                cellGap: gap,
                minTrackFraction: minTrack
            )
        }

        let rawCols = (0..<max(0, cols - 1)).map { _ in nextDouble(in: 0.05...0.95) }
        let rawRows = (0..<max(0, rows - 1)).map { _ in nextDouble(in: 0.05...0.95) }
        return GridLayout(
            id: nextUUID(),
            name: "Custom-\(index)",
            columnDividers: rawCols,
            rowDividers: rawRows,
            outerMargin: margin,
            cellGap: gap,
            minTrackFraction: minTrack
        )
    }

    mutating func nextMosaicTree(maxLeaves: Int) -> SplitNode {
        var root: SplitNode = .leaf(id: nextUUID())
        let targetLeaves = nextInt(in: 1...maxLeaves)
        for _ in 1..<targetLeaves {
            let ids = root.leafIDs
            let chosen = ids[nextInt(in: 0...(ids.count - 1))]
            let axis: TrackAxis = nextBool() ? .column : .row
            let ratio = nextDouble(in: 0.20...0.80)
            root = root.splittingLeaf(
                chosen,
                axis: axis,
                ratio: ratio,
                newLeafID: nextUUID(),
                newSplitID: nextUUID()
            )
        }
        return root
    }

    mutating func nextMosaicLayout(index: Int, maxLeaves: Int = 8) -> GridLayout {
        let margin = Double(nextInt(in: 0...20))
        let gap = Double(nextInt(in: 0...14))
        let minTrack = nextDouble(in: 0.10...0.16)
        return GridLayout.mosaic(
            id: nextUUID(),
            name: "Mosaic-\(index)",
            root: nextMosaicTree(maxLeaves: maxLeaves),
            outerMargin: margin,
            cellGap: gap,
            minTrackFraction: minTrack
        )
    }
}

@Suite("Adversarial & Property-Style Invariants")
struct PropertyInvariantsTests {
    @Test("Regular layouts satisfy strict containment, non-overlap, hit-test, and nearestTarget round-trip across 150 seeded configs")
    func regularGridUniversalInvariants() {
        var rng = SeededRNG(seed: 0x5445_5353_4552_0001)

        for i in 0..<150 {
            let layout = rng.nextRegularLayout(index: i)
            let container = rng.nextContainer()
            let margin = CGFloat(layout.outerMargin)
            let usable = CGRect(
                x: (container.minX + margin).rounded(),
                y: (container.minY + margin).rounded(),
                width: (container.width - 2 * margin).rounded(),
                height: (container.height - 2 * margin).rounded()
            )

            let tiles = FrameCalculator.tiles(for: layout, in: container)
            #expect(tiles.count == layout.tileCount)
            #expect(tiles.map(\.displayIndex) == Array(1...tiles.count))

            // 1. Every tile has positive dimensions and lies strictly inside usable bounds
            for tile in tiles {
                #expect(tile.rect.width > 0 && tile.rect.height > 0)
                #expect(tile.rect.minX >= usable.minX && tile.rect.maxX <= usable.maxX)
                #expect(tile.rect.minY >= usable.minY && tile.rect.maxY <= usable.maxY)

                // Single-tile nearestTarget round-trip
                let target = tile.snapTarget
                let resolvedRect = FrameCalculator.rect(for: target, in: layout, containerRect: container)
                #expect(resolvedRect == tile.rect)
                #expect(FrameCalculator.nearestTarget(for: resolvedRect, in: layout, containerRect: container) == target)

                // Center hit-test with threshold 0 lands on exact tile
                let center = CGPoint(x: tile.rect.midX, y: tile.rect.midY)
                #expect(
                    ZoneHitTester.hitTestTarget(
                        point: center,
                        in: layout,
                        containerRect: container,
                        dividerSpanThreshold: 0
                    ) == target
                )
            }

            // 2. Pairwise non-overlap across all resolved tiles
            for a in 0..<tiles.count {
                for b in (a + 1)..<tiles.count {
                    #expect(!tiles[a].rect.intersects(tiles[b].rect))
                }
            }

            // 3. Multi-tile CellSpan nearestTarget round-trips cleanly (sampled + full grid)
            let fullTarget = layout.fullGridTarget
            let fullRect = FrameCalculator.rect(for: fullTarget, in: layout, containerRect: container)
            #expect(FrameCalculator.nearestTarget(for: fullRect, in: layout, containerRect: container) == fullTarget)

            for _ in 0..<6 {
                let r1 = rng.nextInt(in: 0...(layout.rowCount - 1))
                let r2 = rng.nextInt(in: 0...(layout.rowCount - 1))
                let c1 = rng.nextInt(in: 0...(layout.columnCount - 1))
                let c2 = rng.nextInt(in: 0...(layout.columnCount - 1))
                let spanTarget: SnapTarget = .regular(CellSpan(rowStart: r1, rowEnd: r2, colStart: c1, colEnd: c2))
                let spanRect = FrameCalculator.rect(for: spanTarget, in: layout, containerRect: container)
                #expect(spanRect.minX >= usable.minX && spanRect.maxX <= usable.maxX)
                #expect(spanRect.minY >= usable.minY && spanRect.maxY <= usable.maxY)
                #expect(
                    FrameCalculator.nearestTarget(for: spanRect, in: layout, containerRect: container) == spanTarget
                )
            }
        }
    }

    @Test("Mosaic layouts satisfy strict containment, non-overlap, divider count, and nearestTarget round-trip across 150 seeded trees")
    func mosaicGridUniversalInvariants() {
        var rng = SeededRNG(seed: 0x5445_5353_4552_0002)

        for i in 0..<150 {
            let layout = rng.nextMosaicLayout(index: i, maxLeaves: 7)
            let container = rng.nextContainer()
            let margin = CGFloat(layout.outerMargin)
            let usable = CGRect(
                x: (container.minX + margin).rounded(),
                y: (container.minY + margin).rounded(),
                width: (container.width - 2 * margin).rounded(),
                height: (container.height - 2 * margin).rounded()
            )

            let (tiles, dividers) = FrameCalculator.mosaicGeometry(for: layout, in: container)
            #expect(tiles.count == layout.tileCount)
            #expect(dividers.count == max(0, tiles.count - 1))
            #expect(tiles.map(\.displayIndex) == Array(1...tiles.count))

            // 1. Every tile has positive dimensions, lies strictly inside usable bounds, and round-trips
            for tile in tiles {
                #expect(tile.rect.width > 0 && tile.rect.height > 0)
                #expect(tile.rect.minX >= usable.minX && tile.rect.maxX <= usable.maxX)
                #expect(tile.rect.minY >= usable.minY && tile.rect.maxY <= usable.maxY)

                let target = tile.snapTarget
                let resolvedRect = FrameCalculator.rect(for: target, in: layout, containerRect: container)
                #expect(resolvedRect == tile.rect)
                #expect(FrameCalculator.nearestTarget(for: resolvedRect, in: layout, containerRect: container) == target)

                let center = CGPoint(x: tile.rect.midX, y: tile.rect.midY)
                #expect(
                    ZoneHitTester.hitTestTarget(
                        point: center,
                        in: layout,
                        containerRect: container,
                        dividerSpanThreshold: 0
                    ) == target
                )
            }

            // 2. Pairwise non-overlap
            for a in 0..<tiles.count {
                for b in (a + 1)..<tiles.count {
                    #expect(!tiles[a].rect.intersects(tiles[b].rect))
                }
            }

            // 3. Every split subtree span and fullGridTarget round-trips cleanly through nearestTarget
            if let root = layout.mosaicRoot {
                for divider in dividers {
                    #expect(divider.ratio >= 0.05 && divider.ratio <= 0.95)
                    let subtreeTarget: SnapTarget = .mosaic(root.leafIDs(underSplit: divider.id))
                    let subtreeRect = FrameCalculator.rect(for: subtreeTarget, in: layout, containerRect: container)
                    #expect(
                        FrameCalculator.nearestTarget(for: subtreeRect, in: layout, containerRect: container)
                            == subtreeTarget
                    )
                }
            }
            let fullTarget = layout.fullGridTarget
            let fullRect = FrameCalculator.rect(for: fullTarget, in: layout, containerRect: container)
            #expect(FrameCalculator.nearestTarget(for: fullRect, in: layout, containerRect: container) == fullTarget)
        }
    }

    @Test("Moving and nudging dividers preserves strict ascending order and minTrackFraction across 150 seeded sessions")
    func dividerMovementPreservesOrderingAndMinTrackFraction() {
        var rng = SeededRNG(seed: 0x5445_5353_4552_0003)

        // Regular grid divider fuzzing
        for i in 0..<150 {
            var layout = rng.nextRegularLayout(index: i)
            for _ in 0..<15 {
                let axis: TrackAxis = rng.nextBool() ? .column : .row
                let divs = layout.dividers(for: axis)
                guard !divs.isEmpty else { continue }
                let idx = rng.nextInt(in: 0...(divs.count - 1))
                // Include adversarial out-of-range proposals as well as normal drags/nudges
                let proposal = rng.nextDouble(in: -0.5...1.5)
                let snapStep: Double? = rng.nextBool() ? 0.05 : nil
                let moved = layout.moveDivider(axis: axis, at: idx, to: proposal, snapStep: snapStep)
                #expect(moved != nil)

                let updated = layout.dividers(for: axis)
                #expect(updated.count == divs.count)
                let edges = [0.0] + updated + [1.0]
                for e in 0..<(edges.count - 1) {
                    #expect(edges[e].isFinite && edges[e + 1].isFinite)
                    #expect(edges[e] < edges[e + 1])
                    #expect(edges[e + 1] - edges[e] >= layout.minTrackFraction - 1e-9)
                }
                let fractionSum = (axis == .column ? layout.columnFractions : layout.rowFractions).reduce(0, +)
                #expect(abs(fractionSum - 1.0) < 1e-9)
            }
        }

        // Mosaic divider fuzzing
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        for i in 0..<100 {
            var layout = rng.nextMosaicLayout(index: i, maxLeaves: 6)
            let originalLeaves = layout.mosaicRoot!.leafIDs
            let minRatio = max(layout.minTrackFraction, 0.10)

            for _ in 0..<12 {
                let dividers = FrameCalculator.mosaicDividers(for: layout, in: screen)
                guard !dividers.isEmpty else { continue }
                let chosen = dividers[rng.nextInt(in: 0...(dividers.count - 1))]
                let proposal = rng.nextDouble(in: -0.4...1.4)
                let snapStep: Double? = rng.nextBool() ? 0.05 : nil
                let moved = layout.moveMosaicDivider(chosen.id, to: proposal, snapStep: snapStep)
                #expect(moved)

                let updatedDividers = FrameCalculator.mosaicDividers(for: layout, in: screen)
                #expect(updatedDividers.count == dividers.count)
                for d in updatedDividers {
                    #expect(d.ratio.isFinite)
                    #expect(d.ratio >= minRatio - 1e-9 && d.ratio <= 1.0 - minRatio + 1e-9)
                }
                #expect(layout.mosaicRoot!.leafIDs == originalLeaves)
            }
        }
    }

    @Test("Every starter preset survives encode -> decode -> convertToMosaic -> equalize -> encode -> decode")
    func starterPresetsFullLifecycleRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let monitors: [CGRect] = [
            CGRect(x: 0, y: 38, width: 1920, height: 1042),
            CGRect(x: -2560, y: 0, width: 2560, height: 1440),
            CGRect(x: 1920, y: -300, width: 1080, height: 1920),
            CGRect(x: 0, y: 25, width: 3440, height: 1415)
        ]

        let starters = GridLayout.starterPresets()
        #expect(starters.count == GridLayout.starterPresetNames.count)

        for preset in starters {
            let encoded1 = try encoder.encode(preset)
            let decoded1 = try decoder.decode(GridLayout.self, from: encoded1)
            #expect(decoded1 == preset)

            var mosaic = decoded1.convertedToMosaic()
            #expect(mosaic.isMosaic)
            #expect(mosaic.tileCount == preset.tileCount)

            mosaic.equalize()
            let encoded2 = try encoder.encode(mosaic)
            let decoded2 = try decoder.decode(GridLayout.self, from: encoded2)
            #expect(decoded2 == mosaic)
            #expect(decoded2.tileCount == preset.tileCount)
            #expect(Set(decoded2.mosaicRoot!.leafIDs).count == preset.tileCount)

            // Also verify PresetStore export/import round-trip
            let bundleData = try PresetStore.exportLayoutsData([preset, decoded2])
            let bundleImported = try PresetStore.importLayouts(from: bundleData)
            #expect(bundleImported == [preset, decoded2])

            // Verify valid non-overlapping geometry & nearestTarget round-trip on every monitor
            for monitor in monitors {
                let margin = CGFloat(decoded2.outerMargin)
                let usable = CGRect(
                    x: (monitor.minX + margin).rounded(),
                    y: (monitor.minY + margin).rounded(),
                    width: (monitor.width - 2 * margin).rounded(),
                    height: (monitor.height - 2 * margin).rounded()
                )
                let tiles = FrameCalculator.tiles(for: decoded2, in: monitor)
                #expect(tiles.count == preset.tileCount)

                for tile in tiles {
                    #expect(tile.rect.width > 0 && tile.rect.height > 0)
                    #expect(tile.rect.minX >= usable.minX && tile.rect.maxX <= usable.maxX)
                    #expect(tile.rect.minY >= usable.minY && tile.rect.maxY <= usable.maxY)
                    let target = tile.snapTarget
                    let rect = FrameCalculator.rect(for: target, in: decoded2, containerRect: monitor)
                    #expect(FrameCalculator.nearestTarget(for: rect, in: decoded2, containerRect: monitor) == target)
                }
                for a in 0..<tiles.count {
                    for b in (a + 1)..<tiles.count {
                        #expect(!tiles[a].rect.intersects(tiles[b].rect))
                    }
                }
            }
        }
    }

    @Test("CoordinateConverter is an exact involution across 200 seeded multi-monitor rects and points")
    func coordinateConverterInvolutionProperty() {
        var rng = SeededRNG(seed: 0x5445_5353_4552_0004)

        for _ in 0..<200 {
            let primaryHeight = CGFloat(rng.nextDouble(in: 600...2880))
            let converter = CoordinateConverter(primaryDisplayHeight: primaryHeight)

            let pt = CGPoint(
                x: CGFloat(rng.nextDouble(in: -5000...5000)),
                y: CGFloat(rng.nextDouble(in: -3000...3000))
            )
            let roundTrippedPt = converter.axToAppKit(converter.appKitToAX(pt))
            #expect(abs(roundTrippedPt.x - pt.x) < 1e-9)
            #expect(abs(roundTrippedPt.y - pt.y) < 1e-9)

            let rect = CGRect(
                x: CGFloat(rng.nextDouble(in: -4000...4000)),
                y: CGFloat(rng.nextDouble(in: -2000...2000)),
                width: CGFloat(rng.nextDouble(in: -1200...2400)),
                height: CGFloat(rng.nextDouble(in: -900...1600))
            )
            let std = rect.standardized
            let axRect = converter.appKitToAX(rect)
            #expect(abs(axRect.width - std.width) < 1e-9)
            #expect(abs(axRect.height - std.height) < 1e-9)

            let backToAppKit = converter.axToAppKit(axRect)
            #expect(abs(backToAppKit.minX - std.minX) < 1e-9)
            #expect(abs(backToAppKit.minY - std.minY) < 1e-9)
            #expect(abs(backToAppKit.width - std.width) < 1e-9)
            #expect(abs(backToAppKit.height - std.height) < 1e-9)
        }
    }

    @Test("Adversarial SplitNode sanitization and random split/remove sequences preserve tree invariants")
    func splitNodeMutationAndSanitizationFuzz() {
        var rng = SeededRNG(seed: 0x5445_5353_4552_0005)
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)

        for i in 0..<80 {
            var layout = GridLayout.mosaic(
                id: rng.nextUUID(),
                name: "Fuzz-\(i)",
                root: .leaf(id: rng.nextUUID()),
                outerMargin: 8,
                cellGap: 8
            )

            // Perform 25 random split/remove operations
            for _ in 0..<25 {
                let ids = layout.mosaicRoot!.leafIDs
                let targetID = ids[rng.nextInt(in: 0...(ids.count - 1))]
                if ids.count < 8 && (ids.count == 1 || rng.nextBool()) {
                    let axis: TrackAxis = rng.nextBool() ? .column : .row
                    let ratio = rng.nextDouble(in: -1.0...2.0)
                    let didSplit = layout.splitMosaicTile(targetID, axis: axis, ratio: ratio)
                    #expect(didSplit)
                    #expect(layout.tileCount == ids.count + 1)
                } else {
                    let didRemove = layout.removeMosaicTile(targetID)
                    #expect(didRemove == (ids.count > 1))
                    #expect(layout.tileCount == max(1, ids.count - 1))
                }
                #expect(Set(layout.mosaicRoot!.leafIDs).count == layout.tileCount)
            }

            // Reduce back down to 1 tile and verify last-tile removal is refused
            while layout.tileCount > 1 {
                let idToRemove = layout.mosaicRoot!.leafIDs.last!
                let removed = layout.removeMosaicTile(idToRemove)
                #expect(removed)
            }
            let lastID = layout.mosaicRoot!.leafIDs[0]
            let removedLast = layout.removeMosaicTile(lastID)
            #expect(!removedLast)
            #expect(layout.tileCount == 1)

            // Adversarial unsanitized tree with duplicate IDs and NaN/Inf/extreme ratios
            let sharedLeaf = rng.nextUUID()
            let sharedSplit = rng.nextUUID()
            var wild: SplitNode = .leaf(id: sharedLeaf)
            for depth in 0..<15 {
                let wildRatio: Double = switch depth % 4 {
                case 0: .nan
                case 1: .infinity
                case 2: -.infinity
                default: rng.nextDouble(in: -5.0...5.0)
                }
                wild = .split(
                    id: sharedSplit,
                    axis: rng.nextBool() ? .column : .row,
                    ratio: wildRatio,
                    first: .leaf(id: sharedLeaf),
                    second: wild
                )
            }
            let sanitized = wild.sanitized()
            #expect(Set(sanitized.leafIDs).count == sanitized.leafCount)
            #expect(sanitized.leafCount <= SplitNode.maxAllowedDepth + 1)

            let sanitizedLayout = GridLayout.mosaic(name: "Sanitized-\(i)", root: sanitized, outerMargin: 0, cellGap: 4)
            let tiles = FrameCalculator.tiles(for: sanitizedLayout, in: screen)
            #expect(tiles.count == sanitized.leafCount)
            for tile in tiles {
                #expect(tile.rect.origin.x.isFinite && tile.rect.origin.y.isFinite)
                #expect(tile.rect.width >= 1 && tile.rect.height >= 1)
            }
        }
    }
}
