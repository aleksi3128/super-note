import PencilKit
import UIKit

/// Formes parfaites : un trait qu'on termine en gardant le crayon immobile
/// devient une ligne, une ligne brisée (flèche…), un triangle, un rectangle,
/// un quadrilatère, une ellipse ou un cercle.
nonisolated enum ShapeRecognizer {
    enum Shape: Equatable {
        case line
        case polyline
        case triangle
        case rectangle
        case quadrilateral
        case polygon
        case ellipse
        case circle

        var title: String {
            switch self {
            case .line: "Ligne"
            case .polyline: "Ligne brisée"
            case .triangle: "Triangle"
            case .rectangle: "Rectangle"
            case .quadrilateral: "Quadrilatère"
            case .polygon: "Polygone"
            case .ellipse: "Ellipse"
            case .circle: "Cercle"
            }
        }
    }

    /// Le trait redessiné en forme nette, ou nil s'il ne ressemble à aucune forme.
    static func recognize(_ stroke: PKStroke) -> (shape: Shape, stroke: PKStroke)? {
        let raw = stroke.path.map { $0.location.applying(stroke.transform) }
        let points = thinned(raw, minDistance: 1.5)
        guard points.count >= 3, let first = points.first, let last = points.last else { return nil }
        let box = boundingBox(points)
        let diagonal = hypot(box.width, box.height)
        guard diagonal >= 16 else { return nil }
        let length = pathLength(points)
        let isClosed = distance(first, last) < max(diagonal * 0.22, 14) && length > diagonal * 1.6

        let result: (Shape, [CGPoint])?
        if isClosed {
            result = closedShape(points, diagonal: diagonal)
        } else {
            result = openShape(points, diagonal: diagonal)
        }
        guard let (shape, outline) = result, outline.count >= 2 else { return nil }
        return (shape, makeStroke(like: stroke, through: outline))
    }

    // MARK: - Formes ouvertes

    private static func openShape(_ points: [CGPoint], diagonal: CGFloat) -> (Shape, [CGPoint])? {
        guard let a = points.first, let b = points.last else { return nil }
        let chord = distance(a, b)
        let deviation = points.map { distanceToSegment($0, a, b) }.max() ?? 0
        if chord > 12, deviation < max(chord * 0.07, 4) {
            return (.line, sampled(polyline: [a, snappedEnd(from: a, to: b)], closed: false))
        }
        let simplified = rdp(points, epsilon: diagonal * 0.07)
        guard (3...6).contains(simplified.count) else { return nil }
        let error = meanDistance(points, toPolyline: simplified, closed: false) / diagonal
        guard error < 0.035 else { return nil }
        return (.polyline, sampled(polyline: simplified, closed: false))
    }

    // MARK: - Formes fermées

    private static func closedShape(_ points: [CGPoint], diagonal: CGFloat) -> (Shape, [CGPoint])? {
        var corners = rdp(points, epsilon: diagonal * 0.08)
        if corners.count > 2, let f = corners.first, let l = corners.last, distance(f, l) < diagonal * 0.22 {
            corners.removeLast()
        }
        corners = removingFlatCorners(corners)
        let polygonError = corners.count >= 3
            ? meanDistance(points, toPolyline: corners, closed: true) / diagonal
            : .infinity
        let ellipse = fitEllipse(points)

        if (3...4).contains(corners.count), polygonError < 0.04 {
            if corners.count == 3 {
                return (.triangle, sampled(polyline: corners, closed: true))
            }
            if isRoughlyRectangular(corners) {
                return (.rectangle, sampled(polyline: rectangle(around: corners), closed: true))
            }
            return (.quadrilateral, sampled(polyline: corners, closed: true))
        }
        if let ellipse, ellipse.error < 0.13 {
            return ellipse.isCircle ? (.circle, ellipse.outline) : (.ellipse, ellipse.outline)
        }
        if (5...6).contains(corners.count), polygonError < 0.03 {
            return (.polygon, sampled(polyline: corners, closed: true))
        }
        return nil
    }

    private static func removingFlatCorners(_ corners: [CGPoint]) -> [CGPoint] {
        var result = corners
        var changed = true
        while changed && result.count > 3 {
            changed = false
            for index in result.indices {
                let previous = result[(index + result.count - 1) % result.count]
                let next = result[(index + 1) % result.count]
                if turnAngle(previous, result[index], next) < .pi / 9 {
                    result.remove(at: index)
                    changed = true
                    break
                }
            }
        }
        return result
    }

    private static func isRoughlyRectangular(_ corners: [CGPoint]) -> Bool {
        corners.indices.allSatisfy { index in
            let previous = corners[(index + 3) % 4]
            let next = corners[(index + 1) % 4]
            let angle = turnAngle(previous, corners[index], next)
            return abs(angle - .pi / 2) < .pi / 9
        }
    }

    /// Rectangle orienté selon le plus long côté (aligné sur la page s'il en est proche).
    private static func rectangle(around corners: [CGPoint]) -> [CGPoint] {
        var longest = (angle: CGFloat(0), length: CGFloat(0))
        for index in corners.indices {
            let a = corners[index], b = corners[(index + 1) % corners.count]
            let length = distance(a, b)
            if length > longest.length { longest = (atan2(b.y - a.y, b.x - a.x), length) }
        }
        let angle = snappedAngle(longest.angle, tolerance: .pi / 18)
        let u = CGPoint(x: cos(angle), y: sin(angle))
        let v = CGPoint(x: -sin(angle), y: cos(angle))
        let us = corners.map { $0.x * u.x + $0.y * u.y }
        let vs = corners.map { $0.x * v.x + $0.y * v.y }
        let (u0, u1, v0, v1) = (us.min() ?? 0, us.max() ?? 0, vs.min() ?? 0, vs.max() ?? 0)
        func point(_ pu: CGFloat, _ pv: CGFloat) -> CGPoint {
            CGPoint(x: u.x * pu + v.x * pv, y: u.y * pu + v.y * pv)
        }
        return [point(u0, v0), point(u1, v0), point(u1, v1), point(u0, v1)]
    }

    private struct EllipseFit {
        var error: CGFloat
        var isCircle: Bool
        var outline: [CGPoint]
    }

    /// Ellipse orientée (analyse en composantes principales des points).
    private static func fitEllipse(_ points: [CGPoint]) -> EllipseFit? {
        let count = CGFloat(points.count)
        let mean = CGPoint(x: points.map(\.x).reduce(0, +) / count, y: points.map(\.y).reduce(0, +) / count)
        var cxx: CGFloat = 0, cyy: CGFloat = 0, cxy: CGFloat = 0
        for p in points {
            let dx = p.x - mean.x, dy = p.y - mean.y
            cxx += dx * dx
            cyy += dy * dy
            cxy += dx * dy
        }
        let angle = snappedAngle(0.5 * atan2(2 * cxy, cxx - cyy), tolerance: .pi / 22)
        let u = CGPoint(x: cos(angle), y: sin(angle))
        let v = CGPoint(x: -sin(angle), y: cos(angle))
        let us = points.map { ($0.x - mean.x) * u.x + ($0.y - mean.y) * u.y }
        let vs = points.map { ($0.x - mean.x) * v.x + ($0.y - mean.y) * v.y }
        guard let u0 = us.min(), let u1 = us.max(), let v0 = vs.min(), let v1 = vs.max() else { return nil }
        var a = (u1 - u0) / 2, b = (v1 - v0) / 2
        guard a > 4, b > 4 else { return nil }
        let center = CGPoint(
            x: mean.x + u.x * (u0 + u1) / 2 + v.x * (v0 + v1) / 2,
            y: mean.y + u.y * (u0 + u1) / 2 + v.y * (v0 + v1) / 2
        )
        var error: CGFloat = 0
        for p in points {
            let dx = p.x - center.x, dy = p.y - center.y
            let pu = (dx * u.x + dy * u.y) / a
            let pv = (dx * v.x + dy * v.y) / b
            error += abs(sqrt(pu * pu + pv * pv) - 1)
        }
        error /= count
        let isCircle = min(a, b) / max(a, b) > 0.85
        if isCircle {
            let r = (a + b) / 2
            a = r
            b = r
        }
        let perimeter = 2 * .pi * sqrt((a * a + b * b) / 2)
        let steps = max(36, Int(perimeter / 3))
        let outline = (0...steps).map { i -> CGPoint in
            let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
            let pu = a * cos(t), pv = b * sin(t)
            return CGPoint(x: center.x + u.x * pu + v.x * pv, y: center.y + u.y * pu + v.y * pv)
        }
        return EllipseFit(error: error, isCircle: isCircle, outline: outline)
    }

    // MARK: - Construction du trait

    private static func makeStroke(like stroke: PKStroke, through outline: [CGPoint]) -> PKStroke {
        let originals = Array(stroke.path)
        func median(_ values: [CGFloat]) -> CGFloat {
            let sorted = values.sorted()
            return sorted.isEmpty ? 1 : sorted[sorted.count / 2]
        }
        let scale = max(hypot(stroke.transform.a, stroke.transform.b), 0.01)
        let size = CGSize(
            width: median(originals.map(\.size.width)) * scale,
            height: median(originals.map(\.size.height)) * scale
        )
        let opacity = median(originals.map(\.opacity))
        let force = median(originals.map(\.force))
        let reference = originals.first
        let points = outline.enumerated().map { index, location in
            PKStrokePoint(
                location: location, timeOffset: Double(index) * 0.004, size: size,
                opacity: opacity, force: force,
                azimuth: reference?.azimuth ?? 0, altitude: reference?.altitude ?? .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return PKStroke(ink: stroke.ink, path: path)
    }

    /// Points rapprochés le long des segments, pour des angles nets.
    private static func sampled(polyline: [CGPoint], closed: Bool) -> [CGPoint] {
        var vertices = polyline
        if closed, let first = vertices.first { vertices.append(first) }
        guard var previous = vertices.first else { return [] }
        var result = [previous]
        for vertex in vertices.dropFirst() {
            let steps = max(1, Int(distance(previous, vertex) / 3))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                result.append(CGPoint(x: previous.x + (vertex.x - previous.x) * t, y: previous.y + (vertex.y - previous.y) * t))
            }
            previous = vertex
        }
        return result
    }

    /// Fin de ligne alignée à l'horizontale, la verticale ou à 45° si elle en est proche.
    private static func snappedEnd(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let length = distance(a, b)
        let angle = snappedAngle(atan2(b.y - a.y, b.x - a.x), tolerance: .pi / 36, step: .pi / 4)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }

    private static func snappedAngle(_ angle: CGFloat, tolerance: CGFloat, step: CGFloat = .pi / 2) -> CGFloat {
        let nearest = (angle / step).rounded() * step
        return abs(angle - nearest) < tolerance ? nearest : angle
    }

    // MARK: - Géométrie

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private static func thinned(_ points: [CGPoint], minDistance: CGFloat) -> [CGPoint] {
        var result: [CGPoint] = []
        for p in points where result.last.map({ distance($0, p) >= minDistance }) ?? true {
            result.append(p)
        }
        return result
    }

    private static func boundingBox(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    private static func pathLength(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return distance(p, a) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared, 0), 1)
        return distance(p, CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }

    private static func meanDistance(_ points: [CGPoint], toPolyline vertices: [CGPoint], closed: Bool) -> CGFloat {
        var segments = Array(zip(vertices, vertices.dropFirst()))
        if closed, let first = vertices.first, let last = vertices.last { segments.append((last, first)) }
        guard !segments.isEmpty, !points.isEmpty else { return .infinity }
        let total = points.reduce(CGFloat(0)) { sum, p in
            sum + (segments.map { distanceToSegment(p, $0.0, $0.1) }.min() ?? 0)
        }
        return total / CGFloat(points.count)
    }

    /// Angle de virage en un sommet (0 = tout droit, π = demi-tour).
    private static func turnAngle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
        let v1 = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let v2 = CGPoint(x: c.x - b.x, y: c.y - b.y)
        let n1 = hypot(v1.x, v1.y), n2 = hypot(v2.x, v2.y)
        guard n1 > 0, n2 > 0 else { return 0 }
        let cosine = min(max((v1.x * v2.x + v1.y * v2.y) / (n1 * n2), -1), 1)
        return acos(cosine)
    }

    /// Simplification de Ramer–Douglas–Peucker.
    private static func rdp(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var maxDistance: CGFloat = 0
        var index = 0
        for i in 1..<(points.count - 1) {
            let d = distanceToSegment(points[i], first, last)
            if d > maxDistance {
                maxDistance = d
                index = i
            }
        }
        // Trait fermé : le premier et le dernier point se confondent.
        if distance(first, last) < 1 {
            let far = points.indices.max { distance(points[$0], first) < distance(points[$1], first) } ?? index
            if far > 0 && far < points.count - 1 {
                let left = rdp(Array(points[...far]), epsilon: epsilon)
                let right = rdp(Array(points[far...]), epsilon: epsilon)
                return left.dropLast() + right
            }
        }
        guard maxDistance > epsilon else { return [first, last] }
        let left = rdp(Array(points[...index]), epsilon: epsilon)
        let right = rdp(Array(points[index...]), epsilon: epsilon)
        return left.dropLast() + right
    }
}
