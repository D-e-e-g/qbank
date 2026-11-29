import Foundation

// The geometry of a hot spot question's areas: a port of the server's `area.ts`
// (`packages/questions/src/area.ts`). Every number is a part of the picture: of its width for x,
// from 0 at the left edge to 1 at the right, and of its height for y, from 0 at the top to 1 at the
// bottom. Grading asks whether a mark's point is in an area; the import check asks how large an area
// is, whether a polygon's outline crosses itself, and whether two places share ground.
//
// Every area is closed: a point on its line is in it, and two areas that only touch share ground.
// Nothing is added around an area, so the area a screen draws is exactly the area graded.
//
// Each test uses only + - * /, comparisons and a fixed number of steps, in the server's order, so the
// phone, grading offline, reaches the server's answer to the last bit. Change a step there and change
// it here; `HotspotParityTests` holds both to the server's cases.

extension HotspotArea {
    /// Whether the point is in the area or on its line (`areaCovers`).
    public func contains(_ point: HotspotPoint) -> Bool {
        switch self {
        case .ellipse(let cx, let cy, let rx, let ry):
            let dx = (point.x - cx) / rx
            let dy = (point.y - cy) / ry
            return dx * dx + dy * dy <= 1
        case .rect(let x, let y, let w, let h):
            return x <= point.x && point.x <= x + w && y <= point.y && point.y <= y + h
        case .polygon(let points):
            return HotspotGeometry.inPolygon(points, point.x, point.y)
        }
    }

    /// How wide and how tall the area is, as parts of the picture: a polygon's are those of the box
    /// around it (`areaExtent`).
    var extent: (width: Double, height: Double) {
        switch self {
        case .ellipse(_, _, let rx, let ry): (2 * rx, 2 * ry)
        case .rect(_, _, let w, let h): (w, h)
        case .polygon(let points):
            (
                (points.map(\.x).max() ?? -.infinity) - (points.map(\.x).min() ?? .infinity),
                (points.map(\.y).max() ?? -.infinity) - (points.map(\.y).min() ?? .infinity)
            )
        }
    }

    /// Whether the area reaches past the picture's edges, which are 0 and 1 across and down (`areaOutside`).
    var isOutside: Bool {
        switch self {
        case .ellipse(let x, let y, let rx, let ry): x - rx < 0 || x + rx > 1 || y - ry < 0 || y + ry > 1
        case .rect(let x, let y, let w, let h): x < 0 || y < 0 || x + w > 1 || y + h > 1
        case .polygon(let points): points.contains { $0.x < 0 || $0.x > 1 || $0.y < 0 || $0.y > 1 }
        }
    }

    /// Whether two areas share any point, their lines included (`areasMeet`).
    static func meet(_ first: HotspotArea, _ second: HotspotArea) -> Bool {
        if case .ellipse = first {
            if case .ellipse = second { return HotspotGeometry.ellipsesMeet(first, second) }
            return HotspotGeometry.ellipseMeetsOutline(first, second.outline)
        }
        if case .ellipse = second { return HotspotGeometry.ellipseMeetsOutline(second, first.outline) }
        if case .rect(let x1, let y1, let w1, let h1) = first, case .rect(let x2, let y2, let w2, let h2) = second {
            return x1 <= x2 + w2 && x2 <= x1 + w1 && y1 <= y2 + h2 && y2 <= y1 + h1
        }
        return HotspotGeometry.outlinesMeet(first.outline, second.outline)
    }

    /// A rect's corners clockwise from its top left, or a polygon's own (`outlineOf`). Empty for an ellipse.
    private var outline: [HotspotPoint] {
        switch self {
        case .ellipse: return []
        case .rect(let x, let y, let w, let h):
            let right = x + w
            let bottom = y + h
            return [HotspotPoint(x: x, y: y), HotspotPoint(x: right, y: y), HotspotPoint(x: right, y: bottom), HotspotPoint(x: x, y: bottom)]
        case .polygon(let points): return points
        }
    }
}

/// The steps of `area.ts` that are not about one area.
enum HotspotGeometry {
    /// Whether a polygon's outline crosses or touches itself, or folds back along itself, which leaves
    /// which side is inside unclear (`outlineCrosses`). Two sides that do not meet at a corner may not
    /// meet at all; two that meet at a corner meet only there; and no side has no length.
    static func outlineCrosses(_ points: [HotspotPoint]) -> Bool {
        let count = points.count
        guard count > 0 else { return false }
        func at(_ index: Int) -> HotspotPoint { points[index % count] }
        for side in 0..<count where at(side).x == at(side + 1).x && at(side).y == at(side + 1).y {
            return true
        }
        for first in 0..<count {
            for second in (first + 1)..<count {
                let a = at(first)
                let b = at(first + 1)
                let c = at(second)
                let d = at(second + 1)
                if second == first + 1 {
                    // a-b then b-d: they fold back when d lies on a-b, or a on b-d.
                    if orient(a, b, d) == 0 && (onSegment(a, b, d) || onSegment(b, d, a)) { return true }
                } else if first == 0 && second == count - 1 {
                    // c-a then a-b, the side that closes the outline and the first.
                    if orient(c, a, b) == 0 && (onSegment(c, a, b) || onSegment(a, b, c)) { return true }
                } else if segmentsMeet(a, b, c, d) {
                    return true
                }
            }
        }
        return false
    }

    /// Seen from the first ellipse, stretched to a circle of radius 1 at 0, the second is still an
    /// ellipse with its sides upright. They meet when the second reaches within 1 of the center.
    static func ellipsesMeet(_ first: HotspotArea, _ second: HotspotArea) -> Bool {
        guard case .ellipse(let x1, let y1, let rx1, let ry1) = first, case .ellipse(let x2, let y2, let rx2, let ry2) = second else { return false }
        let x = (x1 - x2) / rx1
        let y = (y1 - y2) / ry1
        return ellipseDistanceSquared(x, y, rx2 / rx1, ry2 / ry1) <= 1
    }

    /// The squared distance from the point (px, py) to the nearest point of the filled ellipse at 0
    /// with half width a and half height b: 0 inside it or on its line.
    ///
    /// Outside it, the nearest point is (a² x / (a² + t), b² y / (b² + t)), with x and y the point's
    /// distances from the center, for the t at or above 0 that puts it on the line. That t is found
    /// by halving [0, a x + b y] 100 times: inside it the point lies past the line until t is reached.
    static func ellipseDistanceSquared(_ px: Double, _ py: Double, _ a: Double, _ b: Double) -> Double {
        let x = abs(px)
        let y = abs(py)
        let ex = x / a
        let ey = y / b
        if ex * ex + ey * ey <= 1 { return 0 }
        let aa = a * a
        let bb = b * b
        func past(_ t: Double) -> Bool {
            let u = (a * x) / (aa + t)
            let v = (b * y) / (bb + t)
            return u * u + v * v > 1
        }
        var low = 0.0
        var high = a * x + b * y
        for _ in 0..<100 {
            let middle = (low + high) / 2
            if past(middle) {
                low = middle
            } else {
                high = middle
            }
        }
        let dx = (aa * x) / (aa + high) - x
        let dy = (bb * y) / (bb + high) - y
        return dx * dx + dy * dy
    }

    /// Seen from the ellipse, stretched to a circle of radius 1 at 0, the outline is still an outline.
    /// They meet when the center is inside the outline, or a side of it comes within 1 of the center.
    static func ellipseMeetsOutline(_ ellipse: HotspotArea, _ outline: [HotspotPoint]) -> Bool {
        guard case .ellipse(let cx, let cy, let rx, let ry) = ellipse else { return false }
        let seen = outline.map { HotspotPoint(x: ($0.x - cx) / rx, y: ($0.y - cy) / ry) }
        if inPolygon(seen, 0, 0) { return true }
        return seen.indices.contains { index in segmentDistanceSquared(seen[index], seen[(index + 1) % seen.count]) <= 1 }
    }

    /// The squared distance from 0 to the nearest point of the side a-b.
    static func segmentDistanceSquared(_ a: HotspotPoint, _ b: HotspotPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = dx * dx + dy * dy
        var t = length == 0 ? 0 : -(a.x * dx + a.y * dy) / length
        if t < 0 { t = 0 }
        if t > 1 { t = 1 }
        let x = a.x + t * dx
        let y = a.y + t * dy
        return x * x + y * y
    }

    /// Two outlines meet when two of their sides meet, or a corner of one is inside the other.
    static func outlinesMeet(_ first: [HotspotPoint], _ second: [HotspotPoint]) -> Bool {
        for (index, a) in first.enumerated() {
            let b = first[(index + 1) % first.count]
            for (other, c) in second.enumerated() where segmentsMeet(a, b, c, second[(other + 1) % second.count]) {
                return true
            }
        }
        let start = first.first ?? HotspotPoint(x: 0, y: 0)
        let otherStart = second.first ?? HotspotPoint(x: 0, y: 0)
        return inPolygon(second, start.x, start.y) || inPolygon(first, otherStart.x, otherStart.y)
    }

    /// Whether the point (x, y) is inside the outline or on one of its sides. Off the sides, a line
    /// from the point to the right crosses the outline an odd number of times when the point is inside.
    static func inPolygon(_ points: [HotspotPoint], _ x: Double, _ y: Double) -> Bool {
        let point = HotspotPoint(x: x, y: y)
        let count = points.count
        for index in 0..<count {
            let a = points[index]
            let b = points[(index + 1) % count]
            if orient(a, b, point) == 0 && onSegment(a, b, point) { return true }
        }
        var inside = false
        var previous = count - 1
        for index in 0..<count {
            let xi = points[index].x
            let yi = points[index].y
            let xj = points[previous].x
            let yj = points[previous].y
            if (yi > y) != (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi { inside.toggle() }
            previous = index
        }
        return inside
    }

    /// Whether the closed sides a-b and c-d share a point.
    static func segmentsMeet(_ a: HotspotPoint, _ b: HotspotPoint, _ c: HotspotPoint, _ d: HotspotPoint) -> Bool {
        let d1 = orient(c, d, a)
        let d2 = orient(c, d, b)
        let d3 = orient(a, b, c)
        let d4 = orient(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return true }
        return (d1 == 0 && onSegment(c, d, a)) || (d2 == 0 && onSegment(c, d, b)) || (d3 == 0 && onSegment(a, b, c)) || (d4 == 0 && onSegment(a, b, d))
    }

    /// Which side of the line a-b the point p is on: above 0 on one side, below on the other, 0 on it.
    static func orient(_ a: HotspotPoint, _ b: HotspotPoint, _ p: HotspotPoint) -> Double {
        (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
    }

    /// For a point p on the line a-b, whether it is between a and b, ends included.
    static func onSegment(_ a: HotspotPoint, _ b: HotspotPoint, _ p: HotspotPoint) -> Bool {
        min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
    }
}
