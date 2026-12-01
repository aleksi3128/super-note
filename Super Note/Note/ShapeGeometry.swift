import CoreGraphics
import Foundation

/// Outils géométriques de la reconnaissance de formes : rééchantillonnage,
/// détection des coins et ajustement de modèles (droite, cercle, ellipse,
/// parabole, courbes de Bézier).
nonisolated enum ShapeGeometry {
    // MARK: - Vecteurs

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    static func add(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func sub(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func mul(_ a: CGPoint, _ s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    static func dot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.x + a.y * b.y }
    static func cross(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.y - a.y * b.x }
    static func norm(_ a: CGPoint) -> CGFloat { hypot(a.x, a.y) }

    static func unit(_ a: CGPoint) -> CGPoint {
        let n = norm(a)
        return n > 1e-9 ? CGPoint(x: a.x / n, y: a.y / n) : .zero
    }

    static func direction(_ angle: CGFloat) -> CGPoint { CGPoint(x: cos(angle), y: sin(angle)) }

    static func angle(of v: CGPoint) -> CGFloat { atan2(v.y, v.x) }

    static func rotate(_ p: CGPoint, around c: CGPoint, by angle: CGFloat) -> CGPoint {
        let dx = p.x - c.x, dy = p.y - c.y
        return CGPoint(x: c.x + dx * cos(angle) - dy * sin(angle), y: c.y + dx * sin(angle) + dy * cos(angle))
    }

    static func centroid(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let n = CGFloat(points.count)
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }

    /// Angle ramené dans ]−π, π].
    static func wrapped(_ angle: CGFloat) -> CGFloat {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a <= -.pi { a += 2 * .pi }
        return a
    }

    /// Angle de virage en un sommet (0 = tout droit, π = demi-tour).
    static func turnAngle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
        let v1 = sub(b, a), v2 = sub(c, b)
        let n1 = norm(v1), n2 = norm(v2)
        guard n1 > 1e-9, n2 > 1e-9 else { return 0 }
        return acos(min(max(dot(v1, v2) / (n1 * n2), -1), 1))
    }

    /// Angle aligné sur un multiple de `step` s'il en est à moins de `tolerance`.
    static func snappedAngle(_ angle: CGFloat, tolerance: CGFloat, step: CGFloat = .pi / 2) -> CGFloat {
        let nearest = (angle / step).rounded() * step
        return abs(angle - nearest) < tolerance ? nearest : angle
    }

    // MARK: - Tracés

    static func length(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var (x0, y0, x1, y1) = (first.x, first.y, first.x, first.y)
        for p in points {
            x0 = min(x0, p.x); y0 = min(y0, p.y)
            x1 = max(x1, p.x); y1 = max(y1, p.y)
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func diagonal(_ points: [CGPoint]) -> CGFloat {
        let box = boundingBox(points)
        return hypot(box.width, box.height)
    }

    /// Points régulièrement espacés le long du tracé.
    static func resampled(_ points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard var previous = points.first, points.count > 1, spacing > 0 else { return points }
        var result = [previous]
        var carried: CGFloat = 0
        for point in points.dropFirst() {
            var start = previous
            var remaining = distance(start, point)
            while carried + remaining >= spacing, remaining > 0 {
                let t = (spacing - carried) / remaining
                let q = CGPoint(x: start.x + (point.x - start.x) * t, y: start.y + (point.y - start.y) * t)
                result.append(q)
                start = q
                remaining = distance(start, point)
                carried = 0
            }
            carried += remaining
            previous = point
        }
        if let last = points.last, let end = result.last, distance(end, last) > spacing * 0.35 {
            result.append(last)
        }
        return result
    }

    static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let d = sub(b, a)
        let lengthSquared = dot(d, d)
        guard lengthSquared > 0 else { return distance(p, a) }
        let t = min(max(dot(sub(p, a), d) / lengthSquared, 0), 1)
        return distance(p, add(a, mul(d, t)))
    }

    /// Distance moyenne des points à une ligne brisée (fermée ou non).
    static func meanDistance(_ points: [CGPoint], toPolyline vertices: [CGPoint], closed: Bool) -> CGFloat {
        var segments = Array(zip(vertices, vertices.dropFirst()))
        if closed, let first = vertices.first, let last = vertices.last { segments.append((last, first)) }
        guard !segments.isEmpty, !points.isEmpty else { return .infinity }
        let total = points.reduce(CGFloat(0)) { sum, p in
            sum + (segments.map { distanceToSegment(p, $0.0, $0.1) }.min() ?? 0)
        }
        return total / CGFloat(points.count)
    }

    /// Somme des angles de virage (en valeur absolue), mesurés de `step` en
    /// `step` points : un trait sinueux ou bouclé tourne beaucoup.
    static func totalTurning(_ points: [CGPoint], step: Int, cyclic: Bool = false) -> CGFloat {
        let step = max(step, 1)
        var samples = stride(from: 0, to: points.count, by: step).map { points[$0] }
        if cyclic, let first = samples.first { samples.append(first) }
        else if let last = points.last, samples.last != last { samples.append(last) }
        guard samples.count >= 3 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<(samples.count - 1) {
            total += turnAngle(samples[i - 1], samples[i], samples[i + 1])
        }
        if cyclic, samples.count > 3 {
            total += turnAngle(samples[samples.count - 2], samples[0], samples[1])
        }
        return total
    }

    // MARK: - Coins

    /// Coins possibles du tracé (points régulièrement espacés) : maxima
    /// locaux de l'angle de virage mesuré sur ±k points — assez large pour
    /// englober le coin arrondi d'un tracé rapide —, placés ensuite là où le
    /// virage est le plus serré. Le seuil est bas : c'est l'ajustement des
    /// modèles qui écarte les faux coins.
    static func corners(_ points: [CGPoint], cyclic: Bool, window k: Int) -> [Int] {
        let n = points.count
        func wrap(_ i: Int) -> Int { ((i % n) + n) % n }
        let fine = max(1, k / 3)
        var result: [Int] = []
        for candidate in localMaxima(points, cyclic: cyclic, window: k, threshold: .pi * 0.19) {
            var best = (index: candidate, angle: CGFloat(-1))
            for offset in -(k / 2)...(k / 2) {
                let j = cyclic ? wrap(candidate + offset) : candidate + offset
                guard cyclic || (j - fine >= 0 && j + fine < n) else { continue }
                let angle = turnAngle(points[wrap(j - fine)], points[j], points[wrap(j + fine)])
                if angle > best.angle { best = (j, angle) }
            }
            if !result.contains(best.index) { result.append(best.index) }
        }
        return result.sorted()
    }

    private static func localMaxima(_ p: [CGPoint], cyclic: Bool, window k: Int, threshold: CGFloat) -> [Int] {
        let n = p.count
        guard k >= 1, n > 2 * k + 1 else { return [] }
        func wrap(_ i: Int) -> Int { ((i % n) + n) % n }
        var angles = [CGFloat](repeating: 0, count: n)
        let range = cyclic ? 0..<n : k..<(n - k)
        for i in range {
            angles[i] = turnAngle(p[wrap(i - k)], p[i], p[wrap(i + k)])
        }
        var result: [Int] = []
        for i in range where angles[i] >= threshold {
            var isMaximum = true
            for offset in -k...k where offset != 0 {
                let j = cyclic ? wrap(i + offset) : i + offset
                guard j >= 0, j < n else { continue }
                if angles[j] > angles[i] || (angles[j] == angles[i] && offset < 0) {
                    isMaximum = false
                    break
                }
            }
            if isMaximum { result.append(i) }
        }
        return result
    }

    // MARK: - Droite

    struct Line {
        var point: CGPoint
        var direction: CGPoint

        func distance(to p: CGPoint) -> CGFloat {
            abs(ShapeGeometry.cross(direction, ShapeGeometry.sub(p, point)))
        }

        func project(_ p: CGPoint) -> CGPoint {
            ShapeGeometry.add(point, ShapeGeometry.mul(direction, ShapeGeometry.dot(ShapeGeometry.sub(p, point), direction)))
        }

        func intersection(with other: Line) -> CGPoint? {
            let denominator = ShapeGeometry.cross(direction, other.direction)
            guard abs(denominator) > 0.05 else { return nil }
            let t = ShapeGeometry.cross(ShapeGeometry.sub(other.point, point), other.direction) / denominator
            return ShapeGeometry.add(point, ShapeGeometry.mul(direction, t))
        }
    }

    /// Droite des moindres carrés (orthogonaux), orientée du premier au dernier point.
    static func fitLine(_ points: [CGPoint]) -> Line? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let mean = centroid(points)
        var cxx: CGFloat = 0, cyy: CGFloat = 0, cxy: CGFloat = 0
        for p in points {
            let dx = p.x - mean.x, dy = p.y - mean.y
            cxx += dx * dx; cyy += dy * dy; cxy += dx * dy
        }
        var dir = direction(0.5 * atan2(2 * cxy, cxx - cyy))
        if dot(sub(last, first), dir) < 0 { dir = mul(dir, -1) }
        return Line(point: mean, direction: dir)
    }

    // MARK: - Cercle

    struct Circle {
        var center: CGPoint
        var radius: CGFloat

        func distance(to p: CGPoint) -> CGFloat { abs(ShapeGeometry.distance(p, center) - radius) }
    }

    /// Cercle des moindres carrés algébriques (Kåsa).
    static func fitCircle(_ points: [CGPoint]) -> Circle? {
        guard points.count >= 3 else { return nil }
        let m = centroid(points)
        var suu = 0.0, svv = 0.0, suv = 0.0, suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0
        for p in points {
            let u = Double(p.x - m.x), v = Double(p.y - m.y)
            suu += u * u; svv += v * v; suv += u * v
            suuu += u * u * u; svvv += v * v * v
            suvv += u * v * v; svuu += v * u * u
        }
        let det = suu * svv - suv * suv
        guard abs(det) > 1e-9 else { return nil }
        let bu = 0.5 * (suuu + suvv), bv = 0.5 * (svvv + svuu)
        let uc = (bu * svv - bv * suv) / det
        let vc = (suu * bv - suv * bu) / det
        let n = Double(points.count)
        let radius = sqrt(uc * uc + vc * vc + (suu + svv) / n)
        guard radius.isFinite else { return nil }
        return Circle(center: CGPoint(x: m.x + CGFloat(uc), y: m.y + CGFloat(vc)), radius: CGFloat(radius))
    }

    /// Cercle passant exactement par a et b, au plus près des points.
    static func fitCircle(_ points: [CGPoint], through a: CGPoint, _ b: CGPoint) -> Circle? {
        let mid = mul(add(a, b), 0.5)
        let half = distance(a, b) / 2
        guard half > 1e-6 else { return nil }
        let normal = unit(CGPoint(x: -(b.y - a.y), y: b.x - a.x))
        // |p − c|² − R² est linéaire en t pour c = mid + t·n.
        var numerator: CGFloat = 0, denominator: CGFloat = 0
        for p in points {
            let d = sub(p, mid)
            let w = dot(d, normal)
            numerator += (dot(d, d) - half * half) * w
            denominator += 2 * w * w
        }
        guard denominator > 1e-9 else { return nil }
        let t = numerator / denominator
        let center = add(mid, mul(normal, t))
        return Circle(center: center, radius: distance(a, center))
    }

    /// Angle balayé (signé) par les points autour d'un centre.
    static func sweep(of points: [CGPoint], around center: CGPoint) -> CGFloat {
        var total: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            total += wrapped(angle(of: sub(b, center)) - angle(of: sub(a, center)))
        }
        return total
    }

    /// Points d'un arc (pas ≈ 2 pt).
    static func arcPoints(center: CGPoint, radius: CGFloat, start: CGFloat, sweep: CGFloat) -> [CGPoint] {
        let steps = max(8, Int(abs(sweep) * radius / 2))
        return (0...steps).map { i in
            let t = start + sweep * CGFloat(i) / CGFloat(steps)
            return CGPoint(x: center.x + radius * cos(t), y: center.y + radius * sin(t))
        }
    }

    // MARK: - Ellipse

    struct Ellipse {
        var center: CGPoint
        var a: CGFloat
        var b: CGFloat
        var angle: CGFloat

        /// Distance approchée (Sampson) d'un point à l'ellipse.
        func distance(to p: CGPoint) -> CGFloat {
            let u = ShapeGeometry.direction(angle), v = CGPoint(x: -u.y, y: u.x)
            let d = ShapeGeometry.sub(p, center)
            let pu = ShapeGeometry.dot(d, u), pv = ShapeGeometry.dot(d, v)
            let f = pu * pu / (a * a) + pv * pv / (b * b) - 1
            let gradient = 2 * hypot(pu / (a * a), pv / (b * b))
            return gradient > 1e-9 ? abs(f) / gradient : 0
        }

        func points(startingNear start: CGPoint? = nil) -> [CGPoint] {
            let u = ShapeGeometry.direction(angle), v = CGPoint(x: -u.y, y: u.x)
            var t0: CGFloat = 0
            if let start {
                let d = ShapeGeometry.sub(start, center)
                t0 = atan2(ShapeGeometry.dot(d, v) / b, ShapeGeometry.dot(d, u) / a)
            }
            let perimeter = 2 * .pi * sqrt((a * a + b * b) / 2)
            let steps = max(36, Int(perimeter / 2))
            return (0...steps).map { i in
                let t = t0 + CGFloat(i) / CGFloat(steps) * 2 * .pi
                let pu = a * cos(t), pv = b * sin(t)
                return CGPoint(x: center.x + u.x * pu + v.x * pv, y: center.y + u.y * pu + v.y * pv)
            }
        }
    }

    /// Ellipse d'un contour fermé régulièrement échantillonné : centre et axes
    /// par les moments, demi-axes par moindres carrés.
    static func fitEllipse(_ loop: [CGPoint]) -> Ellipse? {
        guard loop.count >= 8 else { return nil }
        let center = centroid(loop)
        var cxx: CGFloat = 0, cyy: CGFloat = 0, cxy: CGFloat = 0
        for p in loop {
            let dx = p.x - center.x, dy = p.y - center.y
            cxx += dx * dx; cyy += dy * dy; cxy += dx * dy
        }
        let angle = 0.5 * atan2(2 * cxy, cxx - cyy)
        let u = direction(angle), v = CGPoint(x: -u.y, y: u.x)
        // Minimise Σ (A·u² + B·v² − 1)².
        var s40 = 0.0, s22 = 0.0, s04 = 0.0, s20 = 0.0, s02 = 0.0
        for p in loop {
            let d = sub(p, center)
            let pu = Double(dot(d, u)), pv = Double(dot(d, v))
            let uu = pu * pu, vv = pv * pv
            s40 += uu * uu; s22 += uu * vv; s04 += vv * vv; s20 += uu; s02 += vv
        }
        let det = s40 * s04 - s22 * s22
        guard abs(det) > 1e-12 else { return nil }
        let coefA = (s20 * s04 - s02 * s22) / det
        let coefB = (s40 * s02 - s22 * s20) / det
        guard coefA > 0, coefB > 0 else { return nil }
        let a = CGFloat(1 / sqrt(coefA)), b = CGFloat(1 / sqrt(coefB))
        guard a > 2, b > 2 else { return nil }
        return Ellipse(center: center, a: a, b: b, angle: angle)
    }

    /// Système linéaire 3 × 3 (Cramer).
    static func solve3(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
                - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-12 else { return nil }
        return (0..<3).map { column in
            var replaced = m
            for row in 0..<3 { replaced[row][column] = b[row] }
            return det(replaced) / d
        }
    }

    // MARK: - Courbes de Bézier (Schneider, « Graphics Gems »)

    struct Cubic {
        var p0, p1, p2, p3: CGPoint

        func point(_ t: CGFloat) -> CGPoint {
            let s = 1 - t
            let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
            return CGPoint(
                x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                y: a * p0.y + b * p1.y + c * p2.y + d * p3.y
            )
        }

        func derivative(_ t: CGFloat) -> CGPoint {
            let s = 1 - t
            let a = 3 * s * s, b = 6 * s * t, c = 3 * t * t
            return CGPoint(
                x: a * (p1.x - p0.x) + b * (p2.x - p1.x) + c * (p3.x - p2.x),
                y: a * (p1.y - p0.y) + b * (p2.y - p1.y) + c * (p3.y - p2.y)
            )
        }

        func secondDerivative(_ t: CGFloat) -> CGPoint {
            let s = 1 - t
            return CGPoint(
                x: 6 * s * (p2.x - 2 * p1.x + p0.x) + 6 * t * (p3.x - 2 * p2.x + p1.x),
                y: 6 * s * (p2.y - 2 * p1.y + p0.y) + 6 * t * (p3.y - 2 * p2.y + p1.y)
            )
        }

        /// Points de la courbe (pas ≈ 2 pt), le premier compris.
        var sampled: [CGPoint] {
            let approximate = ShapeGeometry.distance(p0, p1) + ShapeGeometry.distance(p1, p2) + ShapeGeometry.distance(p2, p3)
            let steps = max(4, Int(approximate / 2))
            return (0...steps).map { point(CGFloat($0) / CGFloat(steps)) }
        }
    }

    /// Suite de cubiques passant à moins de `tolerance` des points. Les
    /// tangentes aux extrémités sont estimées, sauf si elles sont imposées.
    static func fitCubics(
        _ points: [CGPoint], tolerance: CGFloat,
        startTangent: CGPoint? = nil, endTangent: CGPoint? = nil
    ) -> [Cubic] {
        guard points.count >= 2 else { return [] }
        let n = points.count
        let look = min(max(2, n / 12), n - 1)
        let t1 = startTangent ?? unit(sub(points[look], points[0]))
        let t2 = endTangent ?? unit(sub(points[n - 1 - look], points[n - 1]))
        var result: [Cubic] = []
        fitCubic(points, 0, n - 1, t1, t2, tolerance, depth: 0, into: &result)
        return result
    }

    private static func fitCubic(
        _ p: [CGPoint], _ first: Int, _ last: Int, _ t1: CGPoint, _ t2: CGPoint,
        _ tolerance: CGFloat, depth: Int, into result: inout [Cubic]
    ) {
        let count = last - first + 1
        if count <= 3 {
            let d = distance(p[first], p[last]) / 3
            result.append(Cubic(p0: p[first], p1: add(p[first], mul(t1, d)), p2: add(p[last], mul(t2, d)), p3: p[last]))
            return
        }
        var u = chordParameters(p, first, last)
        var cubic = generateCubic(p, first, last, u, t1, t2)
        var (error, split) = maxError(p, first, last, cubic, u)
        if error < tolerance {
            result.append(cubic)
            return
        }
        if error < tolerance * 3 {
            for _ in 0..<6 {
                u = reparameterized(p, first, last, u, cubic)
                cubic = generateCubic(p, first, last, u, t1, t2)
                (error, split) = maxError(p, first, last, cubic, u)
                if error < tolerance {
                    result.append(cubic)
                    return
                }
            }
        }
        guard depth < 12 else {
            result.append(cubic)
            return
        }
        split = min(max(split, first + 1), last - 1)
        let center = unit(sub(p[split - 1], p[split + 1]))
        fitCubic(p, first, split, t1, center, tolerance, depth: depth + 1, into: &result)
        fitCubic(p, split, last, mul(center, -1), t2, tolerance, depth: depth + 1, into: &result)
    }

    private static func chordParameters(_ p: [CGPoint], _ first: Int, _ last: Int) -> [CGFloat] {
        var u: [CGFloat] = [0]
        for i in (first + 1)...last { u.append(u[u.count - 1] + distance(p[i], p[i - 1])) }
        let total = max(u[u.count - 1], 1e-9)
        return u.map { $0 / total }
    }

    private static func generateCubic(
        _ p: [CGPoint], _ first: Int, _ last: Int, _ u: [CGFloat], _ t1: CGPoint, _ t2: CGPoint
    ) -> Cubic {
        let start = p[first], end = p[last]
        var c00: CGFloat = 0, c01: CGFloat = 0, c11: CGFloat = 0, x0: CGFloat = 0, x1: CGFloat = 0
        for (offset, t) in u.enumerated() {
            let s = 1 - t
            let b0 = s * s * s, b1 = 3 * s * s * t, b2 = 3 * s * t * t, b3 = t * t * t
            let a0 = mul(t1, b1), a1 = mul(t2, b2)
            c00 += dot(a0, a0); c01 += dot(a0, a1); c11 += dot(a1, a1)
            let base = add(mul(start, b0 + b1), mul(end, b2 + b3))
            let tmp = sub(p[first + offset], base)
            x0 += dot(a0, tmp); x1 += dot(a1, tmp)
        }
        let det = c00 * c11 - c01 * c01
        let segment = distance(start, end)
        var alpha1: CGFloat = 0, alpha2: CGFloat = 0
        if abs(det) > 1e-12 {
            alpha1 = (x0 * c11 - x1 * c01) / det
            alpha2 = (c00 * x1 - c01 * x0) / det
        }
        if alpha1 < segment * 1e-3 || alpha2 < segment * 1e-3 {
            alpha1 = segment / 3
            alpha2 = segment / 3
        }
        return Cubic(p0: start, p1: add(start, mul(t1, alpha1)), p2: add(end, mul(t2, alpha2)), p3: end)
    }

    private static func maxError(
        _ p: [CGPoint], _ first: Int, _ last: Int, _ cubic: Cubic, _ u: [CGFloat]
    ) -> (CGFloat, Int) {
        var worst: CGFloat = 0
        var index = (first + last) / 2
        for i in (first + 1)..<last {
            let d = distance(cubic.point(u[i - first]), p[i])
            if d > worst {
                worst = d
                index = i
            }
        }
        return (worst, index)
    }

    private static func reparameterized(
        _ p: [CGPoint], _ first: Int, _ last: Int, _ u: [CGFloat], _ cubic: Cubic
    ) -> [CGFloat] {
        u.enumerated().map { offset, t in
            let q = sub(cubic.point(t), p[first + offset])
            let d1 = cubic.derivative(t), d2 = cubic.secondDerivative(t)
            let numerator = dot(q, d1)
            let denominator = dot(d1, d1) + dot(q, d2)
            guard abs(denominator) > 1e-9 else { return t }
            return min(max(t - numerator / denominator, 0), 1)
        }
    }
}
