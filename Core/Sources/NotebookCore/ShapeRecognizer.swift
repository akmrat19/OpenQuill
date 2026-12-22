#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public enum RecognizedShape: Equatable, Sendable {
    case line(CGPoint, CGPoint)
    case polygon([CGPoint])
    case ellipse(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat)

    /// Points along the outline. Corners and ends are repeated three times because PencilKit
    /// treats points as B-spline controls, which would otherwise round them off.
    public func outline(spacing: CGFloat = 4) -> [CGPoint] {
        switch self {
        case .line(let a, let b):
            return Self.trace([a, b], spacing: spacing)
        case .polygon(let corners):
            return Self.trace(corners + corners.prefix(1), spacing: spacing)
        case .ellipse(let center, let rx, let ry):
            let steps = max(24, Int(2 * .pi * max(rx, ry) / spacing))
            return (0...steps + 2).map { step in
                let angle = 2 * CGFloat.pi * CGFloat(step) / CGFloat(steps)
                return CGPoint(x: center.x + rx * cos(angle), y: center.y + ry * sin(angle))
            }
        }
    }

    private static func trace(_ corners: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        var points = Array(repeating: corners[0], count: 3)
        for (a, b) in zip(corners, corners.dropFirst()) {
            let steps = max(1, Int(a.distance(to: b) / spacing))
            for step in 1..<max(steps, 2) {
                let t = CGFloat(step) / CGFloat(max(steps, 2))
                points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            points += Array(repeating: b, count: 3)
        }
        return points
    }
}

/// Turns one rough stroke into a clean line, ellipse, triangle or quadrilateral.
public enum ShapeRecognizer {
    public static func recognize(_ points: [CGPoint]) -> RecognizedShape? {
        guard points.count >= 3, let first = points.first, let last = points.last else { return nil }
        let bounds = boundingBox(points)
        let diagonal = hypot(bounds.width, bounds.height)
        guard diagonal >= 24 else { return nil }
        let gap = first.distance(to: last)

        if gap > diagonal * 0.8 {
            let deviation = points.map { $0.distance(toSegment: first, last) }.max() ?? 0
            return deviation <= max(3, gap * 0.05) ? straightened(first, last) : nil
        }
        guard gap <= diagonal * 0.25 else { return nil }
        return ellipse(points, in: bounds) ?? polygon(points, diagonal: diagonal)
    }

    private static func straightened(_ a: CGPoint, _ b: CGPoint) -> RecognizedShape {
        let slope = tan(4 * CGFloat.pi / 180)
        let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
        if dy <= dx * slope {
            let y = (a.y + b.y) / 2
            return .line(CGPoint(x: a.x, y: y), CGPoint(x: b.x, y: y))
        }
        if dx <= dy * slope {
            let x = (a.x + b.x) / 2
            return .line(CGPoint(x: x, y: a.y), CGPoint(x: x, y: b.y))
        }
        return .line(a, b)
    }

    private static func ellipse(_ points: [CGPoint], in bounds: CGRect) -> RecognizedShape? {
        var rx = bounds.width / 2, ry = bounds.height / 2
        guard min(rx, ry) >= 6 else { return nil }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let errors = points.map { abs(hypot(($0.x - center.x) / rx, ($0.y - center.y) / ry) - 1) }
        guard errors.reduce(0, +) / CGFloat(errors.count) < 0.085 else { return nil }
        if abs(rx - ry) < 0.12 * max(rx, ry) {
            rx = (rx + ry) / 2
            ry = rx
        }
        return .ellipse(center: center, radiusX: rx, radiusY: ry)
    }

    private static func polygon(_ points: [CGPoint], diagonal: CGFloat) -> RecognizedShape? {
        let count = CGFloat(points.count)
        let middle = CGPoint(x: points.reduce(0) { $0 + $1.x } / count, y: points.reduce(0) { $0 + $1.y } / count)
        // Start at the point farthest from the middle, which is certain to be a corner.
        guard let start = points.indices.max(by: {
            points[$0].distance(to: middle) < points[$1].distance(to: middle)
        }) else { return nil }
        let loop = Array(points[start...] + points[..<start]) + [points[start]]
        guard let split = loop.indices.max(by: {
            loop[$0].distance(to: loop[0]) < loop[$1].distance(to: loop[0])
        }), split > 0, split < loop.count - 1 else { return nil }

        let tolerance = diagonal * 0.06
        var corners = Array(simplify(loop[0...split], tolerance).dropLast()
            + simplify(loop[split...], tolerance).dropLast())

        var changed = true
        while changed, corners.count > 3 {
            changed = false
            for i in corners.indices {
                let next = (i + 1) % corners.count
                if corners[i].distance(to: corners[next]) < diagonal * 0.12 {
                    corners[i] = CGPoint(x: (corners[i].x + corners[next].x) / 2, y: (corners[i].y + corners[next].y) / 2)
                    corners.remove(at: next)
                    changed = true
                    break
                }
                if angle(at: i, in: corners) > 152 {
                    corners.remove(at: i)
                    changed = true
                    break
                }
            }
        }
        guard corners.count == 3 || corners.count == 4,
              corners.indices.allSatisfy({ angle(at: $0, in: corners) > 15 }) else { return nil }

        let error = points.reduce(0) { total, point in
            total + corners.indices.map {
                point.distance(toSegment: corners[$0], corners[($0 + 1) % corners.count])
            }.min()!
        } / count
        guard error < diagonal * 0.035 else { return nil }

        if corners.count == 4, corners.indices.allSatisfy({ abs(angle(at: $0, in: corners) - 90) < 18 }) {
            return .polygon(rectangle(corners))
        }
        return .polygon(corners)
    }

    /// Squares up four nearly right-angled corners, levelling the result if it is almost level.
    private static func rectangle(_ corners: [CGPoint]) -> [CGPoint] {
        // Averaging the edge directions at four times their angle treats all four sides alike.
        var x: CGFloat = 0, y: CGFloat = 0
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % 4]
            let length = a.distance(to: b), direction = atan2(b.y - a.y, b.x - a.x)
            x += length * cos(4 * direction)
            y += length * sin(4 * direction)
        }
        var tilt = atan2(y, x) / 4
        if abs(tilt) < 8 * CGFloat.pi / 180 { tilt = 0 }

        let center = CGPoint(x: corners.reduce(0) { $0 + $1.x } / 4, y: corners.reduce(0) { $0 + $1.y } / 4)
        let level = corners.map { ($0 - center).rotated(by: -tilt) }
        let halfWidth = level.reduce(0) { $0 + abs($1.x) } / 4
        let halfHeight = level.reduce(0) { $0 + abs($1.y) } / 4
        return [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { (sx: CGFloat, sy: CGFloat) in
            CGPoint(x: sx * halfWidth, y: sy * halfHeight).rotated(by: tilt) + center
        }
    }

    /// Ramer–Douglas–Peucker simplification.
    private static func simplify(_ points: ArraySlice<CGPoint>, _ tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return Array(points) }
        var farthest = points.startIndex, distance: CGFloat = 0
        for i in points.indices {
            let d = points[i].distance(toSegment: first, last)
            if d > distance { (farthest, distance) = (i, d) }
        }
        guard distance > tolerance else { return [first, last] }
        return simplify(points[points.startIndex...farthest], tolerance).dropLast()
            + simplify(points[farthest...], tolerance)
    }

    /// Interior angle in degrees.
    private static func angle(at i: Int, in corners: [CGPoint]) -> CGFloat {
        let a = corners[(i + corners.count - 1) % corners.count] - corners[i]
        let b = corners[(i + 1) % corners.count] - corners[i]
        return abs(atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)) * 180 / .pi
    }

    private static func boundingBox(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }

    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let d = b - a, squared = d.x * d.x + d.y * d.y
        guard squared > 0 else { return distance(to: a) }
        let t = min(1, max(0, ((x - a.x) * d.x + (y - a.y) * d.y) / squared))
        return distance(to: CGPoint(x: a.x + d.x * t, y: a.y + d.y * t))
    }

    func rotated(by angle: CGFloat) -> CGPoint {
        CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
    }
}
