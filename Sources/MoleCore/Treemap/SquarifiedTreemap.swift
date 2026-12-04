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
        self.share = share
    }
}

/// Classic squarified treemap layout (Bruls, Huizing, van Wijk).
/// Entries with `scanStatus == .unavailable` or `size <= 0` receive a modest visual slot
/// so they remain visible and honestly rendered with diagonal stripes rather than disappearing.
public enum SquarifiedTreemap {
    public static func layout(entries: [AnalyzeEntry], in bounds: CGRect, maxTiles: Int = 40) -> [TreemapTile] {
        guard bounds.width > 2, bounds.height > 2, !entries.isEmpty else { return [] }

        let measured = entries
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        let unavailable = entries.filter { $0.size <= 0 }

        let measuredTotal = measured.reduce(Double(0)) { $0 + Double($1.size) }

        // Give unavailable entries a small honest floor area (max 12% of total combined) so users see them.
        let floorWeight: Double
        if measuredTotal > 0 {
            floorWeight = max(1, (measuredTotal * 0.03))
        } else {
            floorWeight = 1
        }

        struct WeightedItem {
            let entry: AnalyzeEntry
            let weight: Double
            let colorIndex: Int
        }

        var items: [WeightedItem] = []
        let limitedMeasured = Array(measured.prefix(max(1, maxTiles - min(unavailable.count, 6))))
        for (idx, e) in limitedMeasured.enumerated() {
            items.append(WeightedItem(entry: e, weight: Double(e.size), colorIndex: idx % 8))
        }
        for e in unavailable.prefix(6) {
            items.append(WeightedItem(entry: e, weight: floorWeight, colorIndex: 7))
        }

        let totalWeight = items.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return [] }

        let totalArea = Double(bounds.width * bounds.height)
        var scaled: [(WeightedItem, Double)] = items.map { ($0, ($0.weight / totalWeight) * totalArea) }

        var result: [TreemapTile] = []
        var remainingRect = bounds

        while !scaled.isEmpty, remainingRect.width > 0.5, remainingRect.height > 0.5 {
            let shortSide = Double(min(remainingRect.width, remainingRect.height))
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

            // Lay out `row` along the short side of `remainingRect`.
            let horizontalStrip = remainingRect.width >= remainingRect.height
            let stripThickness = CGFloat(rowSum / max(shortSide, 0.001))

            if horizontalStrip {
                // Vertical column on the left of remainingRect
                let colWidth = min(remainingRect.width, stripThickness)
                var y = remainingRect.minY
                for (item, area) in row {
                    let h = colWidth > 0 ? min(remainingRect.maxY - y, CGFloat(area) / colWidth) : 0
                    let tileRect = CGRect(x: remainingRect.minX, y: y, width: colWidth, height: max(0, h))
                    let share = measuredTotal > 0 ? Double(item.entry.size) / measuredTotal : 0
                    result.append(TreemapTile(entry: item.entry, rect: tileRect, colorIndex: item.colorIndex, share: share))
                    y += h
                }
                remainingRect = CGRect(
                    x: remainingRect.minX + colWidth,
                    y: remainingRect.minY,
                    width: max(0, remainingRect.width - colWidth),
                    height: remainingRect.height
                )
            } else {
                // Horizontal row on the top of remainingRect
                let rowHeight = min(remainingRect.height, stripThickness)
                var x = remainingRect.minX
                for (item, area) in row {
                    let w = rowHeight > 0 ? min(remainingRect.maxX - x, CGFloat(area) / rowHeight) : 0
                    let tileRect = CGRect(x: x, y: remainingRect.minY, width: max(0, w), height: rowHeight)
                    let share = measuredTotal > 0 ? Double(item.entry.size) / measuredTotal : 0
                    result.append(TreemapTile(entry: item.entry, rect: tileRect, colorIndex: item.colorIndex, share: share))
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
        var worst = 0.0
        for a in rowAreas where a > 0 {
            let r1 = (s2 * a) / sum2
            let r2 = sum2 / (s2 * a)
            worst = max(worst, max(r1, r2))
        }
        return worst
    }
}
