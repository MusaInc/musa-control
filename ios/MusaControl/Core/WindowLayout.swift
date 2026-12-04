import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Window geometry for the virtual desktop, in normalized desktop units
/// (x: fraction of the canvas width, y: fraction of the area above the dock).
/// Pure functions, so placement, snapping and tiling are unit-tested.
enum WindowLayout {
    /// Snap targets while dragging a window by its title bar.
    enum SnapZone: String, Equatable {
        case left, right, maximize, topLeft, topRight, bottomLeft, bottomRight
    }

    /// Geometry constants for a desktop of `canvas` points.
    struct Metrics: Equatable {
        var canvas: CGSize
        /// Smallest useful window, in points (never more than the desktop).
        var minPoints = CGSize(width: 340, height: 240)
        /// Space kept between windows and around the desktop edge, in points.
        var gapPoints: CGFloat = 8
        /// How near (points) an edge must be to pull a dragged window onto it.
        var magnetPoints: CGFloat = 14
        /// How near (points) the pointer must be to an edge to offer a snap.
        var edgeBandPoints: CGFloat = 28

        init(canvas: CGSize) { self.canvas = CGSize(width: max(canvas.width, 1), height: max(canvas.height, 1)) }

        var minSize: CGSize {
            CGSize(width: min(minPoints.width / canvas.width, 1 - 2 * gapX), height: min(minPoints.height / canvas.height, 1 - 2 * gapY))
        }
        var gapX: CGFloat { gapPoints / canvas.width }
        var gapY: CGFloat { gapPoints / canvas.height }
        /// The area windows may occupy.
        var bounds: CGRect { CGRect(x: gapX, y: gapY, width: 1 - 2 * gapX, height: 1 - 2 * gapY) }
    }

    // MARK: Clamping

    /// The rect resized to at least the minimum size (and at most the desktop)
    /// and moved fully inside the desktop: a window never opens or ends a drag
    /// partly off-screen.
    static func clamp(_ r: CGRect, _ m: Metrics) -> CGRect {
        let b = m.bounds, minS = m.minSize
        let w = min(max(r.width.isFinite ? r.width : minS.width, minS.width), b.width)
        let h = min(max(r.height.isFinite ? r.height : minS.height, minS.height), b.height)
        let x = min(max(r.minX.isFinite ? r.minX : b.minX, b.minX), b.maxX - w)
        let y = min(max(r.minY.isFinite ? r.minY : b.minY, b.minY), b.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Snapping

    /// The snap zone for a pointer at `p` (normalized) near the desktop edges.
    static func snapZone(pointer p: CGPoint, _ m: Metrics) -> SnapZone? {
        let bx = m.edgeBandPoints / m.canvas.width, by = m.edgeBandPoints / m.canvas.height
        let left = p.x <= bx, right = p.x >= 1 - bx, top = p.y <= by, bottom = p.y >= 1 - by
        // Corners use a larger band along the other axis so they are easy to hit.
        let cornerX = 0.12, cornerY = 0.16
        if top && p.x <= cornerX || left && p.y <= cornerY { return .topLeft }
        if top && p.x >= 1 - cornerX || right && p.y <= cornerY { return .topRight }
        if left && p.y >= 1 - cornerY || bottom && p.x <= cornerX { return .bottomLeft }
        if right && p.y >= 1 - cornerY || bottom && p.x >= 1 - cornerX { return .bottomRight }
        if top { return .maximize }
        if left { return .left }
        if right { return .right }
        return nil
    }

    /// The window rect a snap zone produces.
    static func rect(for zone: SnapZone, _ m: Metrics) -> CGRect {
        let b = m.bounds
        let halfW = (b.width - m.gapX) / 2, halfH = (b.height - m.gapY) / 2
        let rightX = b.minX + halfW + m.gapX, lowerY = b.minY + halfH + m.gapY
        switch zone {
        case .maximize: return b
        case .left: return CGRect(x: b.minX, y: b.minY, width: halfW, height: b.height)
        case .right: return CGRect(x: rightX, y: b.minY, width: halfW, height: b.height)
        case .topLeft: return CGRect(x: b.minX, y: b.minY, width: halfW, height: halfH)
        case .topRight: return CGRect(x: rightX, y: b.minY, width: halfW, height: halfH)
        case .bottomLeft: return CGRect(x: b.minX, y: lowerY, width: halfW, height: halfH)
        case .bottomRight: return CGRect(x: rightX, y: lowerY, width: halfW, height: halfH)
        }
    }

    /// Pulls a moved window's edges onto nearby desktop edges and onto the
    /// edges of other windows (leaving the standard gap), like a magnet.
    static func magnet(_ r: CGRect, others: [CGRect], _ m: Metrics) -> CGRect {
        let b = m.bounds
        let dx = m.magnetPoints / m.canvas.width, dy = m.magnetPoints / m.canvas.height
        var xs: [CGFloat] = [b.minX], xe: [CGFloat] = [b.maxX], ys: [CGFloat] = [b.minY], ye: [CGFloat] = [b.maxY]
        for o in others {
            xs += [o.maxX + m.gapX, o.minX]; xe += [o.minX - m.gapX, o.maxX]
            ys += [o.maxY + m.gapY, o.minY]; ye += [o.minY - m.gapY, o.maxY]
        }
        var out = r
        func nearest(_ v: CGFloat, _ targets: [CGFloat], _ d: CGFloat) -> CGFloat? {
            targets.map { ($0, abs($0 - v)) }.filter { $0.1 <= d }.min { $0.1 < $1.1 }?.0
        }
        let sx = nearest(r.minX, xs, dx).map { $0 - r.minX }
        let ex = nearest(r.maxX, xe, dx).map { $0 - r.maxX }
        if let shift = [sx, ex].compactMap({ $0 }).min(by: { abs($0) < abs($1) }) { out.origin.x += shift }
        let sy = nearest(r.minY, ys, dy).map { $0 - r.minY }
        let ey = nearest(r.maxY, ye, dy).map { $0 - r.maxY }
        if let shift = [sy, ey].compactMap({ $0 }).min(by: { abs($0) < abs($1) }) { out.origin.y += shift }
        return clamp(out, m)
    }

    // MARK: Placement & tiling

    /// Fraction of `r` covered by the other windows (overlaps counted once each).
    static func coverage(of r: CGRect, by others: [CGRect]) -> CGFloat {
        let area = r.width * r.height
        guard area > 0 else { return 0 }
        let covered = others.reduce(CGFloat(0)) { acc, o in
            let i = r.intersection(o)
            return acc + (i.isNull ? 0 : i.width * i.height)
        }
        return min(covered / area, 1)
    }

    /// Where a newly opened window goes: its preferred spot when that is mostly
    /// free, else the free-est of a set of candidate spots of the same size
    /// (then smaller ones), so windows don't pile on each other needlessly.
    static func place(preferred: CGRect, others: [CGRect], _ m: Metrics) -> CGRect {
        let p = clamp(preferred, m)
        if others.isEmpty || coverage(of: p, by: others) < 0.12 { return p }
        let b = m.bounds
        var best = p, bestScore = coverage(of: p, by: others)
        for scale in [1.0, 0.8, 0.62] as [CGFloat] {
            let w = max(p.width * scale, m.minSize.width), h = max(p.height * scale, m.minSize.height)
            for fy in [0, 0.5, 1] as [CGFloat] {
                for fx in [0, 0.25, 0.5, 0.75, 1] as [CGFloat] {
                    let c = clamp(CGRect(x: b.minX + (b.width - w) * fx, y: b.minY + (b.height - h) * fy, width: w, height: h), m)
                    // Prefer free space, then bigger windows, then the preferred spot.
                    let score = coverage(of: c, by: others) + (1 - scale) * 0.15
                        + hypot(c.midX - p.midX, c.midY - p.midY) * 0.02
                    if score < bestScore - 0.0001 { best = c; bestScore = score }
                }
            }
            if bestScore < 0.12 { break }
        }
        return best
    }

    /// Arranges `count` windows to fill the desktop without overlapping. With
    /// `leadColumn`, the first window (the agent chat) gets a full-height
    /// column on the left and the rest share the remaining space. No cell is
    /// smaller than the minimum window size (so nothing gets widened into its
    /// neighbour); only when even that can't fit do extra windows cascade.
    static func tile(count: Int, leadColumn: Bool, _ m: Metrics) -> [CGRect] {
        guard count > 0 else { return [] }
        let b = m.bounds, minS = m.minSize
        if count == 1 { return [b] }
        func fits(_ n: CGFloat, _ size: CGFloat, _ gap: CGFloat) -> Int { max(1, Int(((n + gap) / (size + gap)) + 1e-9)) }
        var rects: [CGRect] = []
        var area = b
        var remaining = count
        if leadColumn {
            // About a third of the width, readable but never dominant, and
            // never so wide that the other windows drop below minimum width.
            var w = min(max(b.width * 0.34, minS.width), b.width * 0.5)
            w = min(w, b.width - minS.width - m.gapX)
            if w >= minS.width - 1e-9 {
                rects.append(CGRect(x: b.minX, y: b.minY, width: w, height: b.height))
                area = CGRect(x: b.minX + w + m.gapX, y: b.minY, width: b.width - w - m.gapX, height: b.height)
                remaining -= 1
            }
        }
        let maxCols = fits(area.width, minS.width, m.gapX), maxRows = fits(area.height, minS.height, m.gapY)
        let gridCount = min(remaining, maxCols * maxRows)
        // Grid: more columns on wide areas, more rows on tall ones.
        let aspect = (area.width * m.canvas.width) / max(area.height * m.canvas.height, 1)
        var cols = max(1, Int((Double(gridCount) * Double(aspect)).squareRoot().rounded()))
        cols = min(cols, gridCount, maxCols)
        var rows = Int((Double(gridCount) / Double(cols)).rounded(.up))
        if rows > maxRows { rows = maxRows; cols = min(maxCols, Int((Double(gridCount) / Double(rows)).rounded(.up))) }
        let cellH = (area.height - CGFloat(rows - 1) * m.gapY) / CGFloat(rows)
        var cells: [CGRect] = []
        for i in 0..<gridCount {
            let row = i / cols
            // The last row's windows widen to fill it.
            let inRow = row == rows - 1 ? gridCount - row * cols : cols
            let col = i - row * cols
            let cellW = (area.width - CGFloat(inRow - 1) * m.gapX) / CGFloat(inRow)
            cells.append(CGRect(x: area.minX + CGFloat(col) * (cellW + m.gapX), y: area.minY + CGFloat(row) * (cellH + m.gapY), width: cellW, height: cellH))
        }
        rects += cells
        // Too many windows for the screen: the rest cascade over the grid.
        for j in 0..<(remaining - gridCount) {
            let base = cells[j % cells.count]
            let off = CGFloat(j / cells.count + 1) * 24
            rects.append(clamp(base.offsetBy(dx: off / m.canvas.width, dy: off / m.canvas.height), m))
        }
        return rects
    }
}
