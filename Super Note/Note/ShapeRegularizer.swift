import CoreGraphics
import Foundation

/// Mise au propre des polygones : un triangle presque rectangle le devient,
/// un quadrilatère aux côtés presque parallèles devient parallélogramme ou
/// trapèze, un côté presque horizontal devient horizontal, etc.
nonisolated extension ShapeRecognizer {
    private typealias G = ShapeGeometry

    /// Tolérance pour reconnaître un angle remarquable (90°, 60°…).
    private static let angleTolerance: CGFloat = .pi / 18
    /// Tolérance pour aligner un côté sur l'horizontale ou la verticale.
    private static let axisTolerance: CGFloat = .pi / 24

    static func regularizedPolygon(_ vertices: [CGPoint]) -> (Shape, [CGPoint]) {
        switch vertices.count {
        case 3: triangle(vertices)
        case 4: quadrilateral(vertices)
        case 5: star(vertices).map { (.star, $0) } ?? regularOrNot(vertices, shape: .pentagon)
        case 6: regularOrNot(vertices, shape: .hexagon)
        default: (.closedPath, axisAligned(vertices))
        }
    }

    // MARK: - Triangles

    private static func triangle(_ v: [CGPoint]) -> (Shape, [CGPoint]) {
        let sides = (0..<3).map { G.distance(v[$0], v[($0 + 1) % 3]) }
        let angles = (0..<3).map { interiorAngle(v, at: $0) }

        if (sides.max() ?? 0) / max(sides.min() ?? 1, 1e-6) < 1.15,
           angles.allSatisfy({ abs($0 - .pi / 3) < angleTolerance }) {
            return (.equilateralTriangle, axisAligned(regular(like: v)))
        }
        if let r = angles.firstIndex(where: { abs($0 - .pi / 2) < angleTolerance }) {
            // Angle droit en r : on garde la direction du plus long côté de l'angle.
            let a = v[(r + 1) % 3], b = v[(r + 2) % 3], corner = v[r]
            let legA = G.sub(a, corner), legB = G.sub(b, corner)
            var u = G.unit(G.norm(legA) >= G.norm(legB) ? legA : legB)
            u = G.direction(G.snappedAngle(G.angle(of: u), tolerance: axisTolerance))
            var w = CGPoint(x: -u.y, y: u.x)
            let other = G.norm(legA) >= G.norm(legB) ? legB : legA
            if G.dot(w, other) < 0 { w = G.mul(w, -1) }
            let long = G.add(corner, G.mul(u, max(G.norm(legA), G.norm(legB))))
            let short = G.add(corner, G.mul(w, min(G.norm(legA), G.norm(legB))))
            var result = v
            result[r] = corner
            result[(r + 1) % 3] = G.norm(legA) >= G.norm(legB) ? long : short
            result[(r + 2) % 3] = G.norm(legA) >= G.norm(legB) ? short : long
            return (.rightTriangle, result)
        }
        // Isocèle : le sommet principal revient sur la médiatrice de la base.
        for apex in 0..<3 {
            let left = sides[(apex + 2) % 3], right = sides[apex]
            guard max(left, right) / max(min(left, right), 1e-6) < 1.06 else { continue }
            let b = v[(apex + 1) % 3], c = v[(apex + 2) % 3]
            let mid = G.mul(G.add(b, c), 0.5)
            var normal = G.unit(CGPoint(x: -(c.y - b.y), y: c.x - b.x))
            if G.dot(normal, G.sub(v[apex], mid)) < 0 { normal = G.mul(normal, -1) }
            let height = G.dot(normal, G.sub(v[apex], mid))
            var result = v
            result[apex] = G.add(mid, G.mul(normal, height))
            return (.isoscelesTriangle, axisAligned(result))
        }
        return (.triangle, axisAligned(v))
    }

    // MARK: - Quadrilatères

    private static func quadrilateral(_ v: [CGPoint]) -> (Shape, [CGPoint]) {
        let angles = (0..<4).map { interiorAngle(v, at: $0) }
        let edges = (0..<4).map { G.sub(v[($0 + 1) % 4], v[$0]) }
        let lengths = edges.map(G.norm)
        let mean = lengths.reduce(0, +) / 4

        if angles.allSatisfy({ abs($0 - .pi / 2) < angleTolerance * 1.3 }) {
            let box = rectangle(around: v)
            let width = G.distance(box[0], box[1]), height = G.distance(box[1], box[2])
            if min(width, height) / max(width, height) > 0.87 {
                return (.square, square(from: box))
            }
            return (.rectangle, box)
        }
        func parallel(_ i: Int, _ j: Int) -> Bool {
            abs(G.cross(G.unit(edges[i]), G.unit(edges[j]))) < sin(.pi / 18)
        }
        let pair02 = parallel(0, 2), pair13 = parallel(1, 3)
        // Losange : côtés égaux, diagonales perpendiculaires.
        let diagonals = (G.unit(G.sub(v[2], v[0])), G.unit(G.sub(v[3], v[1])))
        if lengths.allSatisfy({ abs($0 - mean) / mean < 0.18 }), abs(G.dot(diagonals.0, diagonals.1)) < sin(.pi / 15) {
            return (.diamond, rhombus(v))
        }
        if pair02 && pair13 {
            return (.parallelogram, axisAligned(parallelogram(v, edges: edges)))
        }
        if pair02 || pair13 {
            return (.trapezoid, trapezoid(v, base: pair02 ? 0 : 1))
        }
        return (.quadrilateral, axisAligned(v))
    }

    /// Rectangle orienté selon le plus long côté (aligné sur la page s'il en est proche).
    private static func rectangle(around corners: [CGPoint]) -> [CGPoint] {
        var longest = (angle: CGFloat(0), length: CGFloat(0))
        for index in corners.indices {
            let a = corners[index], b = corners[(index + 1) % corners.count]
            let length = G.distance(a, b)
            if length > longest.length { longest = (G.angle(of: G.sub(b, a)), length) }
        }
        let angle = G.snappedAngle(longest.angle, tolerance: axisTolerance)
        let u = G.direction(angle), w = CGPoint(x: -u.y, y: u.x)
        // Côtés à mi-chemin entre les sommets dessinés (moyenne, pas extrêmes).
        let us = corners.map { G.dot($0, u) }.sorted(), ws = corners.map { G.dot($0, w) }.sorted()
        let (u0, u1) = ((us[0] + us[1]) / 2, (us[2] + us[3]) / 2)
        let (w0, w1) = ((ws[0] + ws[1]) / 2, (ws[2] + ws[3]) / 2)
        func point(_ pu: CGFloat, _ pw: CGFloat) -> CGPoint { G.add(G.mul(u, pu), G.mul(w, pw)) }
        return [point(u0, w0), point(u1, w0), point(u1, w1), point(u0, w1)]
    }

    private static func square(from box: [CGPoint]) -> [CGPoint] {
        let center = G.centroid(box)
        let side = (G.distance(box[0], box[1]) + G.distance(box[1], box[2])) / 2
        let u = G.unit(G.sub(box[1], box[0])), w = G.unit(G.sub(box[3], box[0]))
        let h = side / 2
        return [
            G.sub(center, G.add(G.mul(u, h), G.mul(w, h))),
            G.add(center, G.sub(G.mul(u, h), G.mul(w, h))),
            G.add(center, G.add(G.mul(u, h), G.mul(w, h))),
            G.add(center, G.sub(G.mul(w, h), G.mul(u, h))),
        ]
    }

    /// Losange : diagonales perpendiculaires qui se coupent en leur milieu.
    private static func rhombus(_ v: [CGPoint]) -> [CGPoint] {
        let center = G.centroid(v)
        let d1 = G.sub(v[2], v[0]), d2 = G.sub(v[3], v[1])
        // Direction moyenne de d1 et de d2 tournée de 90°.
        var rotated = CGPoint(x: d2.y, y: -d2.x)
        if G.dot(rotated, d1) < 0 { rotated = G.mul(rotated, -1) }
        let angle = G.snappedAngle(G.angle(of: G.add(G.unit(d1), G.unit(rotated))), tolerance: axisTolerance)
        let u = G.direction(angle)
        var w = CGPoint(x: -u.y, y: u.x)
        if G.dot(w, d2) < 0 { w = G.mul(w, -1) }
        let h1 = G.norm(d1) / 2, h2 = G.norm(d2) / 2
        return [G.sub(center, G.mul(u, h1)), G.sub(center, G.mul(w, h2)), G.add(center, G.mul(u, h1)), G.add(center, G.mul(w, h2))]
    }

    private static func parallelogram(_ v: [CGPoint], edges: [CGPoint]) -> [CGPoint] {
        let center = G.centroid(v)
        let e0 = G.mul(G.sub(edges[0], edges[2]), 0.5)
        let e1 = G.mul(G.sub(edges[1], edges[3]), 0.5)
        let start = G.sub(center, G.mul(G.add(e0, e1), 0.5))
        return [start, G.add(start, e0), G.add(G.add(start, e0), e1), G.add(start, e1)]
    }

    /// Trapèze : les deux bases deviennent parallèles ; s'il est presque
    /// isocèle, elles sont centrées l'une sur l'autre.
    private static func trapezoid(_ v: [CGPoint], base i: Int) -> [CGPoint] {
        let a0 = v[i], a1 = v[(i + 1) % 4], b0 = v[(i + 2) % 4], b1 = v[(i + 3) % 4]
        // Bases a0→a1 et b0→b1 (de sens opposés).
        var dir = G.add(G.unit(G.sub(a1, a0)), G.unit(G.sub(b0, b1)))
        dir = G.direction(G.snappedAngle(G.angle(of: dir), tolerance: axisTolerance))
        let baseA = ShapeGeometry.Line(point: G.mul(G.add(a0, a1), 0.5), direction: dir)
        let baseB = ShapeGeometry.Line(point: G.mul(G.add(b0, b1), 0.5), direction: dir)
        let legA = ShapeGeometry.Line(point: a1, direction: G.unit(G.sub(b0, a1)))
        let legB = ShapeGeometry.Line(point: b1, direction: G.unit(G.sub(a0, b1)))
        guard var p0 = legB.intersection(with: baseA), var p1 = baseA.intersection(with: legA),
              var p2 = legA.intersection(with: baseB), var p3 = baseB.intersection(with: legB) else { return axisAligned(v) }
        let leg1 = G.distance(p1, p2), leg2 = G.distance(p3, p0)
        if max(leg1, leg2) / max(min(leg1, leg2), 1e-6) < 1.12 {
            // Isocèle : bases centrées sur le même axe.
            let midA = G.mul(G.add(p0, p1), 0.5), midB = G.mul(G.add(p2, p3), 0.5)
            let axis = G.mul(G.add(midA, midB), 0.5)
            let shiftA = G.mul(dir, G.dot(G.sub(axis, midA), dir))
            let shiftB = G.mul(dir, G.dot(G.sub(axis, midB), dir))
            p0 = G.add(p0, shiftA); p1 = G.add(p1, shiftA)
            p2 = G.add(p2, shiftB); p3 = G.add(p3, shiftB)
        }
        var result = v
        result[i] = p0
        result[(i + 1) % 4] = p1
        result[(i + 2) % 4] = p2
        result[(i + 3) % 4] = p3
        return result
    }

    // MARK: - Polygones réguliers et étoile

    private static func regularOrNot(_ v: [CGPoint], shape: Shape) -> (Shape, [CGPoint]) {
        let n = v.count
        let sides = (0..<n).map { G.distance(v[$0], v[($0 + 1) % n]) }
        let target = CGFloat(n - 2) * .pi / CGFloat(n)
        let isRegular = (sides.max() ?? 0) / max(sides.min() ?? 1, 1e-6) < 1.3
            && (0..<n).allSatisfy { abs(interiorAngle(v, at: $0) - target) < angleTolerance * 1.5 }
        return (shape, axisAligned(isRegular ? regular(like: v) : v))
    }

    /// Étoile à cinq branches tracée d'un trait : cinq virages très serrés,
    /// tous dans le même sens.
    private static func star(_ v: [CGPoint]) -> [CGPoint]? {
        let turns = (0..<5).map { i -> CGFloat in
            let a = G.sub(v[i], v[(i + 4) % 5]), b = G.sub(v[(i + 1) % 5], v[i])
            return atan2(G.cross(a, b), G.dot(a, b))
        }
        guard turns.allSatisfy({ abs($0) > .pi * 0.6 }),
              turns.allSatisfy({ ($0 > 0) == (turns[0] > 0) }) else { return nil }
        let step: CGFloat = (turns[0] > 0 ? 1 : -1) * 4 * CGFloat.pi / 5
        var points = regular(like: v, step: step)
        // Une branche vers le haut si on en est proche.
        let center = G.centroid(points)
        let top = points.map { G.angle(of: G.sub($0, center)) }
            .map { G.wrapped($0 + .pi / 2) }
            .min { abs($0) < abs($1) } ?? 0
        if abs(top) < .pi / 15 {
            points = points.map { G.rotate($0, around: center, by: -top) }
        }
        return points
    }

    /// Polygone régulier de même centre, même taille et même orientation.
    /// `step` : angle entre deux sommets consécutifs (signé).
    private static func regular(like v: [CGPoint], step: CGFloat? = nil) -> [CGPoint] {
        let n = v.count
        let center = G.centroid(v)
        let radius = v.reduce(0) { $0 + G.distance($1, center) } / CGFloat(n)
        let orientation: CGFloat = signedArea(v) > 0 ? 1 : -1
        let step = step ?? orientation * 2 * .pi / CGFloat(n)
        var sx: CGFloat = 0, sy: CGFloat = 0
        for (i, p) in v.enumerated() {
            let a = G.angle(of: G.sub(p, center)) - CGFloat(i) * step
            sx += cos(a); sy += sin(a)
        }
        let start = atan2(sy, sx)
        return (0..<n).map { i in G.add(center, G.mul(G.direction(start + CGFloat(i) * step), radius)) }
    }

    // MARK: - Outils

    /// Tourne le polygone pour qu'un côté presque horizontal ou vertical
    /// (le plus long) le devienne.
    private static func axisAligned(_ v: [CGPoint]) -> [CGPoint] {
        var best: (correction: CGFloat, length: CGFloat)?
        for i in v.indices {
            let edge = G.sub(v[(i + 1) % v.count], v[i])
            let angle = G.angle(of: edge)
            let correction = (angle / (.pi / 2)).rounded() * (.pi / 2) - angle
            let length = G.norm(edge)
            if abs(correction) < axisTolerance, length > best?.length ?? 0 { best = (correction, length) }
        }
        guard let best else { return v }
        let center = G.centroid(v)
        return v.map { G.rotate($0, around: center, by: best.correction) }
    }

    private static func interiorAngle(_ v: [CGPoint], at i: Int) -> CGFloat {
        let n = v.count
        let a = G.sub(v[(i + n - 1) % n], v[i]), b = G.sub(v[(i + 1) % n], v[i])
        return acos(min(max(G.dot(G.unit(a), G.unit(b)), -1), 1))
    }

    private static func signedArea(_ v: [CGPoint]) -> CGFloat {
        v.indices.reduce(0) { sum, i in sum + G.cross(v[i], v[(i + 1) % v.count]) } / 2
    }
}
