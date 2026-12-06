import CoreGraphics
import Foundation

public struct TreemapTile: Identifiable, Sendable, Equatable {
    public let id: String
    public let entry: AnalyzeEntry
    public let rect: CGRect
    public let colorIndex: Int
    public let share: Double

    public init(entry: AnalyzeEntry, rect: CGRect, colorIndex: Int, share: Double) {
        self.id = entry.id
        self.entry = entry
        self.rect = rect
        self.colorIndex = colorIndex
        self.share = share.isFinite ? min(max(share, 0), 1) : 0
    }

    /// Returns a guaranteed finite, non-null inset rectangle safe for SwiftUI `.frame`/`.position` and `CALayer`.
    /// Returns `nil` for degenerate or sub-point tiles so views can skip them cleanly without crashing.
    public func safeInsetRect(maxInset: CGFloat = 2.5, minimumDimension: CGFloat = 1.0) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.width >= minimumDimension, rect.size.height >= minimumDimension
        else {
            return nil
        }
        let safeMax = max(0, maxInset.isFinite ? maxInset : 0)
        let dx = min(safeMax, rect.size.width * 0.25)
        let dy = min(safeMax, rect.size.height * 0.25)
        let inset = rect.insetBy(dx: dx, dy: dy)
        guard !inset.isNull, !inset.isInfinite,
              inset.origin.x.isFinite, inset.origin.y.isFinite,
              inset.size.width.isFinite, inset.size.height.isFinite,
              inset.midX.isFinite, inset.midY.isFinite,
              inset.size.width >= 0.5, inset.size.height >= 0.5
        else {
            return nil
        }
        return inset
    }
}

/// Classic squarified treemap layout (Bruls, Huizing, van Wijk).
/// Entries with `scanStatus == .unavailable` or `size <= 0` receive a modest visual slot
/// so they remain visible and honestly rendered with diagonal stripes rather than disappearing.
public enum SquarifiedTreemap {
    public static func layout(
        entries: [AnalyzeEntry],
        in bounds: CGRect,
        maxTiles: Int = 40,
        measureMode: DiskMeasureMode = .allocated
    ) -> [TreemapTile] {
        guard !bounds.isNull, !bounds.isInfinite,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 2, bounds.height > 2,
              !entries.isEmpty
        else {
            return []
        }

        let measured = entries
            .filter { $0.metricValue(for: measureMode) > 0 }
            .sorted { lhs, rhs in
                let lm = lhs.metricValue(for: measureMode)
                let rm = rhs.metricValue(for: measureMode)
                if lm != rm { return lm > rm }
                return lhs.size > rhs.size
            }
        let unavailable = entries
            .filter { $0.metricValue(for: measureMode) <= 0 }
            .sorted { lhs, rhs in
                // Prioritize genuinely unavailable/partial dirs over 0-byte complete items
                let lu = lhs.scanStatus == .unavailable ? 0 : (lhs.scanStatus == .partial ? 1 : 2)
                let ru = rhs.scanStatus == .unavailable ? 0 : (rhs.scanStatus == .partial ? 1 : 2)
                if lu != ru { return lu < ru }
                return lhs.name < rhs.name
            }

        let measuredTotal = measured.reduce(Double(0)) { $0 + Double($1.metricValue(for: measureMode)) }

        // Give unavailable entries a small honest floor area so users see them clearly.
        let floorWeight: Double = measuredTotal > 0 ? max(1, measuredTotal * 0.03) : 1

        struct WeightedItem {
            let entry: AnalyzeEntry
            let weight: Double
            let colorIndex: Int
        }

        var items: [WeightedItem] = []
        let availableMeasuredSlots = max(1, maxTiles - min(unavailable.count, 6))
        if measured.count > availableMeasuredSlots, availableMeasuredSlots >= 2 {
            let directCount = availableMeasuredSlots - 1
            let directMeasured = Array(measured.prefix(directCount))
            let overflow = Array(measured.dropFirst(directCount))
            for (idx, e) in directMeasured.enumerated() {
                items.append(WeightedItem(entry: e, weight: Double(e.metricValue(for: measureMode)), colorIndex: idx % 8))
            }
            let overflowBytes = overflow.reduce(Int64(0)) { $0 + max(0, $1.size) }
            let overflowApparent = overflow.reduce(Int64(0)) { $0 + max(0, $1.apparentSize ?? $1.size) }
            let overflowFiles = overflow.reduce(Int64(0)) { $0 + max(0, $1.fileCount ?? ($1.isDir ? 0 : 1)) }
            let overflowMetric = overflow.reduce(Int64(0)) { $0 + max(0, $1.metricValue(for: measureMode)) }
            if overflowMetric > 0 {
                let aggregateEntry = AnalyzeEntry(
                    scanStatus: overflow.contains(where: { $0.scanStatus != .complete }) ? .partial : .complete,
                    name: "其他 \(overflow.count) 项",
                    path: "",
                    size: overflowBytes,
                    isDir: false,
                    insight: false,
                    cleanable: false,
                    isAggregate: true,
                    apparentSize: overflowApparent,
                    fileCount: overflowFiles
                )
                items.append(WeightedItem(entry: aggregateEntry, weight: Double(overflowMetric), colorIndex: 7))
            }
        } else {
            let limitedMeasured = Array(measured.prefix(availableMeasuredSlots))
            for (idx, e) in limitedMeasured.enumerated() {
                items.append(WeightedItem(entry: e, weight: Double(e.metricValue(for: measureMode)), colorIndex: idx % 8))
            }
        }
        for e in unavailable.prefix(6) {
            items.append(WeightedItem(entry: e, weight: floorWeight, colorIndex: 7))
        }

        let totalWeight = items.reduce(0.0) { $0 + $1.weight }
        guard totalWeight.isFinite, totalWeight > 0 else { return [] }

        let totalArea = Double(bounds.width) * Double(bounds.height)
        guard totalArea.isFinite, totalArea > 0 else { return [] }

        var scaled: [(WeightedItem, Double)] = items.compactMap { item in
            let area = (item.weight / totalWeight) * totalArea
            guard area.isFinite, area > 0 else { return nil }
            return (item, area)
        }

        var result: [TreemapTile] = []
        var remainingRect = bounds

        while !scaled.isEmpty,
              remainingRect.width.isFinite, remainingRect.height.isFinite,
              remainingRect.width > 0.5, remainingRect.height > 0.5 {
            let shortSide = Double(min(remainingRect.width, remainingRect.height))
            guard shortSide.isFinite, shortSide > 0.1 else { break }

            var row: [(WeightedItem, Double)] = [scaled.removeFirst()]
            var rowSum = row[0].1

            while let next = scaled.first {
                let currentWorst = worstAspectRatio(rowAreas: row.map(\.1), rowSum: rowSum, shortSide: shortSide)
                let candidateAreas = row.map(\.1) + [next.1]
                let candidateWorst = worstAspectRatio(rowAreas: candidateAreas, rowSum: rowSum + next.1, shortSide: shortSide)
                if candidateWorst <= currentWorst {
                    row.append(scaled.removeFirst())
                    rowSum += next.1
                } else {
                    break
                }
            }

            guard rowSum.isFinite, rowSum > 0 else { continue }
            let horizontalStrip = remainingRect.width >= remainingRect.height
            let rawThickness = rowSum / shortSide
            guard rawThickness.isFinite, rawThickness > 0 else { break }
            let stripThickness = CGFloat(rawThickness)

            if horizontalStrip {
                let colWidth = min(remainingRect.width, stripThickness)
                guard colWidth.isFinite, colWidth > 0 else { break }
                var y = remainingRect.minY
                for (item, area) in row {
                    let rawH = CGFloat(area) / colWidth
                    let h = rawH.isFinite ? max(0, min(remainingRect.maxY - y, rawH)) : 0
                    if h > 0, y.isFinite, colWidth > 0 {
                        let tileRect = CGRect(x: remainingRect.minX, y: y, width: colWidth, height: h)
                        if !tileRect.isNull, tileRect.width.isFinite, tileRect.height.isFinite {
                            let val = item.entry.metricValue(for: measureMode)
                            let share = measuredTotal > 0 ? Double(val) / measuredTotal : 0
                            result.append(TreemapTile(entry: item.entry, rect: tileRect, colorIndex: item.colorIndex, share: share))
                        }
                    }
                    y += h
                }
                remainingRect = CGRect(
                    x: remainingRect.minX + colWidth,
                    y: remainingRect.minY,
                    width: max(0, remainingRect.width - colWidth),
                    height: remainingRect.height
                )
            } else {
                let rowHeight = min(remainingRect.height, stripThickness)
                guard rowHeight.isFinite, rowHeight > 0 else { break }
                var x = remainingRect.minX
                for (item, area) in row {
                    let rawW = CGFloat(area) / rowHeight
                    let w = rawW.isFinite ? max(0, min(remainingRect.maxX - x, rawW)) : 0
                    if w > 0, x.isFinite, rowHeight > 0 {
                        let tileRect = CGRect(x: x, y: remainingRect.minY, width: w, height: rowHeight)
                        if !tileRect.isNull, tileRect.width.isFinite, tileRect.height.isFinite {
                            let val = item.entry.metricValue(for: measureMode)
                            let share = measuredTotal > 0 ? Double(val) / measuredTotal : 0
                            result.append(TreemapTile(entry: item.entry, rect: tileRect, colorIndex: item.colorIndex, share: share))
                        }
                    }
                    x += w
                }
                remainingRect = CGRect(
                    x: remainingRect.minX,
                    y: remainingRect.minY + rowHeight,
                    width: remainingRect.width,
                    height: max(0, remainingRect.height - rowHeight)
                )
            }
        }

        return result
    }

    private static func worstAspectRatio(rowAreas: [Double], rowSum: Double, shortSide: Double) -> Double {
        guard !rowAreas.isEmpty, rowSum > 0, shortSide > 0 else { return .infinity }
        let s2 = shortSide * shortSide
        let sum2 = rowSum * rowSum
        guard s2.isFinite, sum2.isFinite, sum2 > 0 else { return .infinity }
        var worst = 0.0
        for a in rowAreas where a > 0 {
            let r1 = (s2 * a) / sum2
            let r2 = sum2 / (s2 * a)
            if r1.isFinite && r2.isFinite {
                worst = max(worst, max(r1, r2))
            }
        }
        return worst
    }
}
