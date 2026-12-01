import CoreGraphics
import Foundation

/// Ajuste les graphes de fonctions usuelles sur un trait : y = f(x) (ou
/// x = f(y)) pour une sinusoïde, une puissance, une exponentielle, un
/// logarithme ou une hyperbole.
///
/// Chaque famille s'écrit Y ≈ a·g(X; θ) + c (+ b·g₂ pour la sinusoïde) : à θ
/// fixé (pulsation, exposant et sommet, taux, asymptote), les coefficients
/// a, b, c sont des moindres carrés linéaires. θ est cherché sur une grille,
/// puis affiné. Les écarts sont pondérés par 1 / (1 + pente²) : on mesure la
/// distance à la courbe, pas l'écart vertical (énorme près d'une asymptote).
nonisolated enum FunctionFitter {
    typealias Family = FunctionCurve.Family
    typealias Axis = FunctionCurve.Axis

    struct Fit {
        var curve: FunctionCurve
        /// Écarts moyen et maximal au trait, en points.
        var mean: CGFloat
        var worst: CGFloat
        /// Nombre de paramètres ajustés (position comprise).
        var freedom: Int
        /// Valeurs rondes (exposant entier, phase multiple de π/2) : à
        /// préférer si elles suivent presque aussi bien le trait.
        var nice = false

        /// `nice` l'emporte sur `other` s'il est presque aussi fidèle.
        static func prefersNice(_ nice: Fit, over other: Fit) -> Bool {
            nice.mean <= other.mean * 1.25 + 0.5
        }
    }

    /// Pour chaque famille, le graphe le plus fidèle, ou sa version aux
    /// valeurs rondes si elle l'est presque autant. S'il n'est pas accepté,
    /// le suivant de la famille (du plus fidèle au moins fidèle).
    static func bestPerFamily(_ fits: [Fit], accepting ok: (Fit) -> Bool = { _ in true }) -> [Fit] {
        Family.fittable.compactMap { family in
            let mine = fits.filter { $0.curve.family == family }.sorted { $0.mean < $1.mean }
            guard let best = mine.first else { return nil }
            let preferred = mine.first { $0.nice && Fit.prefersNice($0, over: best) }
            return ((preferred.map { [$0] } ?? []) + mine).first(where: ok)
        }
    }

    /// Les graphes candidats de chaque famille : y = f(x) si le trait avance
    /// de gauche à droite (ou l'inverse), sinon x = f(y). Jamais les deux : un
    /// même trait serait à la fois y = ln x et x = eʸ, y = √x et x = y².
    static func fits(_ points: [CGPoint], unit: CGFloat = FunctionCurve.centimeter) -> [Fit] {
        guard let samples = Samples(points, axis: .horizontal) ?? Samples(points, axis: .vertical) else { return [] }
        return Family.fittable.flatMap { candidates(samples, points: points, family: $0, unit: unit) }
    }

    /// Le meilleur graphe d'une famille imposée (changement de type d'une
    /// courbe), selon l'axe qui convient au trait.
    static func fit(_ points: [CGPoint], family: Family, unit: CGFloat = FunctionCurve.centimeter) -> Fit? {
        guard let samples = Samples(points, axis: .horizontal) ?? Samples(points, axis: .vertical) else { return nil }
        return bestPerFamily(candidates(samples, points: points, family: family, unit: unit)).first
    }

    private struct Candidate {
        var curve: FunctionCurve
        var freedom: Int
        var nice = false
    }

    private static func candidates(_ s: Samples, points: [CGPoint], family: Family, unit: CGFloat) -> [Fit] {
        let candidates: [Candidate]
        switch family {
        case .sinusoid: candidates = sinusoid(s, unit: unit)
        case .power: candidates = power(s, unit: unit)
        case .exponential: candidates = exponential(s, unit: unit).map { [Candidate(curve: $0, freedom: 3)] } ?? []
        case .logarithm: candidates = asymptotic(s, unit: unit, family: .logarithm).map { [Candidate(curve: $0, freedom: 3)] } ?? []
        case .hyperbola: candidates = asymptotic(s, unit: unit, family: .hyperbola).map { [Candidate(curve: $0, freedom: 3)] } ?? []
        case .gaussian: candidates = bell(s, unit: unit, family: .gaussian).map { [Candidate(curve: $0, freedom: 4)] } ?? []
        case .sigmoid: candidates = bell(s, unit: unit, family: .sigmoid).map { [Candidate(curve: $0, freedom: 4)] } ?? []
        case .damped: candidates = damped(s, unit: unit).map { [Candidate(curve: $0, freedom: 5)] } ?? []
        case .expression: candidates = []
        }
        return candidates.compactMap { c in
            var fit = evaluate(c.curve, freedom: c.freedom, on: points)
            fit?.nice = c.nice
            return fit
        }
    }

    private static func evaluate(_ curve: FunctionCurve, freedom: Int, on points: [CGPoint]) -> Fit? {
        guard curve.isValid, !points.isEmpty else { return nil }
        var total: CGFloat = 0, worst: CGFloat = 0
        for p in points {
            let d = curve.distance(to: p)
            guard d.isFinite else { return nil }
            total += d
            worst = max(worst, d)
        }
        return Fit(curve: curve, mean: total / CGFloat(points.count), worst: worst, freedom: freedom)
    }

    // MARK: - Données normalisées

    /// Le trait dans le repère (t, s) de l'axe choisi — t le long de l'axe,
    /// s vers le haut (ou la droite) —, centré et réduit : X ∈ [−1, 1].
    private struct Samples {
        let axis: Axis
        var X: [Double] = []
        var Y: [Double] = []
        var W: [Double] = []
        /// Centre et demi-étendue (points).
        let tm: Double, sm: Double, L: Double
        /// X des extrémités, dans l'ordre du tracé.
        let first: Double, last: Double

        init?(_ points: [CGPoint], axis: Axis, maxCount: Int = 110) {
            guard points.count >= 8 else { return nil }
            self.axis = axis
            let ts = points.map { Double(axis == .horizontal ? $0.x : -$0.y) }
            let ss = points.map { Double(axis == .horizontal ? -$0.y : $0.x) }
            guard let t0 = ts.first, let t1 = ts.last, let lo = ts.min(), let hi = ts.max(), hi - lo > 8 else { return nil }
            // Graphe d'une fonction : le trait avance dans un seul sens.
            let sign: Double = t1 > t0 ? 1 : -1
            var backwards = 0.0
            for (a, b) in zip(ts, ts.dropFirst()) where (b - a) * sign < 0 { backwards += abs(b - a) }
            guard backwards < (hi - lo) * 0.04, abs(t1 - t0) > (hi - lo) * 0.9 else { return nil }

            tm = (hi + lo) / 2
            L = (hi - lo) / 2
            sm = ss.reduce(0, +) / Double(ss.count)
            first = (t0 - tm) / L
            last = (t1 - tm) / L
            let step = max(1, points.count / maxCount)
            var xs: [Double] = [], ys: [Double] = []
            for i in stride(from: 0, to: points.count, by: step) {
                xs.append((ts[i] - tm) / L)
                ys.append((ss[i] - sm) / L)
            }
            X = xs
            Y = ys
            // Pente locale du trait : poids ≈ 1 / (1 + pente²).
            let n = xs.count
            W = (0..<n).map { i in
                let a = max(0, i - 2), b = min(n - 1, i + 2)
                let dx = xs[b] - xs[a], dy = ys[b] - ys[a]
                let slope = abs(dx) < 1e-9 ? 100 : min(abs(dy / dx), 100)
                return 1 / (1 + slope * slope)
            }
        }

        /// Point du tracé de coordonnées (t, s) (en points, non réduites).
        func point(t: Double, s: Double) -> CGPoint {
            axis == .horizontal ? CGPoint(x: t, y: -s) : CGPoint(x: s, y: -t)
        }
    }

    // MARK: - Moindres carrés linéaires

    /// Y ≈ a·g + c (pondéré) : coefficients et somme des carrés des écarts.
    private static func linear(_ s: Samples, _ g: [Double]) -> (a: Double, c: Double, sse: Double)? {
        linear(s, count: g.count) { g[$0] }
    }

    private static func linear(_ s: Samples, count: Int, _ g: (Int) -> Double) -> (a: Double, c: Double, sse: Double)? {
        var sw = 0.0, sg = 0.0, sgg = 0.0, sy = 0.0, sgy = 0.0, syy = 0.0
        for i in 0..<count {
            let w = s.W[i], gi = g(i), yi = s.Y[i]
            sw += w; sg += w * gi; sgg += w * gi * gi
            sy += w * yi; sgy += w * gi * yi; syy += w * yi * yi
        }
        let det = sgg * sw - sg * sg
        guard abs(det) > 1e-12 * max(sgg * sw, 1e-12) else { return nil }
        let a = (sgy * sw - sg * sy) / det
        let c = (sgg * sy - sg * sgy) / det
        let sse = max(syy - a * sgy - c * sy, 0)
        guard a.isFinite, c.isFinite else { return nil }
        return (a, c, sse)
    }

    /// Y ≈ a·g₁ + b·g₂ + c (pondéré). Sommes accumulées une à une, sans
    /// tableau intermédiaire : cette fonction est appelée des milliers de fois.
    private static func linear(_ s: Samples, _ g1: [Double], _ g2: [Double]) -> (a: Double, b: Double, c: Double, sse: Double)? {
        linear(s, count: g1.count) { (g1[$0], g2[$0]) }
    }

    private static func linear(_ s: Samples, count: Int, _ g: (Int) -> (Double, Double)) -> (a: Double, b: Double, c: Double, sse: Double)? {
        var m00 = 0.0, m01 = 0.0, m02 = 0.0, m11 = 0.0, m12 = 0.0, m22 = 0.0
        var r0 = 0.0, r1 = 0.0, r2 = 0.0, syy = 0.0
        for i in 0..<count {
            let w = s.W[i], y = s.Y[i]
            let (u, v) = g(i)
            let wu = w * u, wv = w * v
            m00 += wu * u; m01 += wu * v; m02 += wu; m11 += wv * v; m12 += wv; m22 += w
            r0 += wu * y; r1 += wv * y; r2 += w * y; syy += w * y * y
        }
        // Cramer, comme `ShapeGeometry.solve3`, sans tableaux.
        let det = m00 * (m11 * m22 - m12 * m12) - m01 * (m01 * m22 - m12 * m02) + m02 * (m01 * m12 - m11 * m02)
        guard abs(det) > 1e-12 else { return nil }
        let a = (r0 * (m11 * m22 - m12 * m12) - m01 * (r1 * m22 - m12 * r2) + m02 * (r1 * m12 - m11 * r2)) / det
        let b = (m00 * (r1 * m22 - m12 * r2) - r0 * (m01 * m22 - m12 * m02) + m02 * (m01 * r2 - r1 * m02)) / det
        let c = (m00 * (m11 * r2 - r1 * m12) - m01 * (m01 * r2 - r1 * m02) + r0 * (m01 * m12 - m11 * m02)) / det
        guard a.isFinite, b.isFinite, c.isFinite else { return nil }
        return (a, b, c, max(syy - a * r0 - b * r1 - c * r2, 0))
    }

    /// Minimum d'une fonction d'une variable sur [lo, hi] (section dorée).
    private static func minimize(_ lo: Double, _ hi: Double, iterations: Int = 28, _ f: (Double) -> Double) -> Double {
        let ratio = (sqrt(5.0) - 1) / 2
        var a = lo, b = hi
        var c = b - ratio * (b - a), d = a + ratio * (b - a)
        var fc = f(c), fd = f(d)
        for _ in 0..<iterations {
            if fc < fd {
                b = d; d = c; fd = fc
                c = b - ratio * (b - a); fc = f(c)
            } else {
                a = c; c = d; fc = fd
                d = a + ratio * (b - a); fd = f(d)
            }
        }
        return fc < fd ? c : d
    }

    private static func logSpace(_ lo: Double, _ hi: Double, count: Int) -> [Double] {
        (0..<count).map { lo * pow(hi / lo, Double($0) / Double(count - 1)) }
    }

    // MARK: - Sinusoïde

    /// Y = a·cos(wX) + b·sin(wX) + c, de 0,6 à 16 périodes sur le trait.
    private static func sinusoid(_ s: Samples, unit: CGFloat) -> [Candidate] {
        func sse(_ w: Double) -> Double {
            linear(s, count: s.X.count) { (cos(w * s.X[$0]), sin(w * s.X[$0])) }?.sse ?? .infinity
        }
        var best = (w: 0.0, sse: Double.infinity)
        // Pulsation w = π·P pour P périodes sur X ∈ [−1, 1].
        for periods in stride(from: 0.6, through: 16, by: 0.04) {
            let w = .pi * periods
            let e = sse(w)
            if e < best.sse { best = (w, e) }
        }
        guard best.sse.isFinite else { return [] }
        let w = minimize(best.w - 0.04 * .pi, best.w + 0.04 * .pi, sse)
        guard let r = linear(s, s.X.map { cos(w * $0) }, s.X.map { sin(w * $0) }) else { return [] }

        // a·cos + b·sin = R·cos(wX − δ). Origine : début du tracé, axe médian.
        let R = hypot(r.a, r.b), delta = atan2(r.b, r.a)
        let U = Double(unit), L = s.L
        var curve = FunctionCurve(
            family: .sinusoid, axis: s.axis,
            origin: s.point(t: s.tm + L * s.first, s: s.sm + L * r.c),
            unit: unit, amplitude: L * R / U, rate: w * U / L,
            phase: wrapped(w * s.first - delta),
            start: 0, end: (s.last - s.first) * L / U
        )
        var result = [Candidate(curve: curve, freedom: 4)]
        // Phase ronde (le tracé commence sur un sommet ou sur l'axe).
        let nice = (curve.phase / (.pi / 2)).rounded() * .pi / 2
        if abs(nice - curve.phase) < 0.25 {
            let psi = nice - w * s.first
            if let fixed = linear(s, s.X.map { cos(w * $0 + psi) }) {
                curve.amplitude = L * fixed.a / U
                curve.phase = wrapped(nice)
                curve.origin = s.point(t: s.tm + L * s.first, s: s.sm + L * fixed.c)
                if curve.amplitude < 0 {
                    curve.amplitude = -curve.amplitude
                    curve.phase = wrapped(curve.phase + .pi)
                }
                result.append(Candidate(curve: curve, freedom: 3, nice: true))
            }
        }
        return result
    }

    private static func wrapped(_ angle: Double) -> Double {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a > .pi { a -= 2 * .pi }
        if a <= -.pi { a += 2 * .pi }
        return a
    }

    // MARK: - Puissance

    /// Y = a·|X − h|ⁿ + c, ou a·(X − h)ⁿ + c pour n = 3 ou 5 (impaire, en S).
    /// Un exposant proche de 1 est exclu : c'est un « V » ou une droite.
    private static func power(_ s: Samples, unit: CGFloat) -> [Candidate] {
        let exponents = Array(stride(from: 0.3, through: 0.8, by: 0.1))
            + Array(stride(from: 1.3, through: 3, by: 0.1)) + Array(stride(from: 3.25, through: 6, by: 0.25))
        func allowed(_ n: Double) -> Bool { (0.25...0.85).contains(n) || (1.25...6.5).contains(n) }

        func basis(_ h: Double, _ n: Double, odd: Bool) -> [Double] {
            s.X.map { x in
                let d = x - h
                let m = pow(max(abs(d), 1e-12), n)
                return odd && d < 0 ? -m : m
            }
        }
        // Sommet dans le tracé ou à son bout : on trace x³ depuis son sommet.
        // Plus loin, la courbe imiterait une exponentielle.
        func sse(_ h: Double, _ n: Double, odd: Bool) -> Double {
            guard allowed(n), abs(h) <= 1.06 else { return .infinity }
            return linear(s, count: s.X.count) { i in
                let d = s.X[i] - h
                let m = pow(max(abs(d), 1e-12), n)
                return odd && d < 0 ? -m : m
            }?.sse ?? .infinity
        }
        func curve(h: Double, n: Double, odd: Bool) -> FunctionCurve? {
            guard let r = linear(s, basis(h, n, odd: odd)) else { return nil }
            let U = Double(unit), L = s.L
            return FunctionCurve(
                family: .power, axis: s.axis,
                origin: s.point(t: s.tm + L * h, s: s.sm + L * r.c),
                unit: unit, amplitude: r.a * pow(U / L, n - 1), rate: n, odd: odd,
                start: (s.first - h) * L / U,
                end: (s.last - h) * L / U
            )
        }

        // Forme paire |X − h|ⁿ : grille sur (h, n), puis recherche par motifs.
        var best = (h: 0.0, n: 2.0, sse: Double.infinity)
        for h in stride(from: -1.05, through: 1.05, by: 0.1) {
            let logs = s.X.map { log(max(abs($0 - h), 1e-12)) }
            for n in exponents {
                if let e = linear(s, count: logs.count, { exp(n * logs[$0]) })?.sse, e < best.sse { best = (h, n, e) }
            }
        }
        var result: [Candidate] = []
        if best.sse.isFinite {
            var (h, n, e) = best
            var dh = 0.025, dn = 0.05
            while dh > 2e-4 {
                var moved = false
                for (ch, cn) in [(dh, 0.0), (-dh, 0), (0, dn), (0, -dn)] {
                    let candidate = sse(h + ch, n + cn, odd: false)
                    if candidate < e { h += ch; n += cn; e = candidate; moved = true }
                }
                if !moved { dh /= 2; dn /= 2 }
            }
            // Un exposant collé aux bornes voudrait valoir 1 : un « V ».
            let pinned = abs(n - 0.85) < 0.03 || abs(n - 1.25) < 0.03
            if !pinned, let free = curve(h: h, n: n, odd: false) {
                result.append(Candidate(curve: free, freedom: 4))
                // Exposants ronds : entier ou racine carrée. Sommet hors du
                // tracé : la parité naturelle (x³ plutôt que |x|³) est la même courbe.
                let outside = abs(h) >= 1
                var nice: [(Double, Bool)] = []
                let m = n.rounded()
                if n >= 1.25, abs(n - m) <= 0.35, (2...6).contains(m) { nice.append((m, outside && Int(m) % 2 == 1)) }
                if abs(n - 0.5) <= 0.15 { nice.append((0.5, false)) }
                for (n, odd) in nice {
                    let h = minimize(h - 0.3, h + 0.3) { sse($0, n, odd: odd) }
                    if let c = curve(h: h, n: n, odd: odd) { result.append(Candidate(curve: c, freedom: 3, nice: true)) }
                }
            }
        }
        // Formes impaires en S : x³ et x⁵, centre dans le tracé.
        for n in [3.0, 5.0] {
            var start = (h: 0.0, sse: Double.infinity)
            for h in stride(from: -0.95, through: 0.95, by: 0.05) {
                let e = sse(h, n, odd: true)
                if e < start.sse { start = (h, e) }
            }
            guard start.sse.isFinite else { continue }
            let h = minimize(start.h - 0.05, start.h + 0.05) { sse($0, n, odd: true) }
            if let c = curve(h: h, n: n, odd: true) { result.append(Candidate(curve: c, freedom: 3, nice: true)) }
        }
        return result
    }

    // MARK: - Exponentielle

    /// Y = a·e^(kX) + c, la courbure variant nettement d'un bout à l'autre.
    private static func exponential(_ s: Samples, unit: CGFloat) -> FunctionCurve? {
        func sse(_ k: Double) -> Double {
            linear(s, count: s.X.count) { exp(k * s.X[$0]) }?.sse ?? .infinity
        }
        let magnitudes = logSpace(0.6, 7, count: 50)
        var best = (k: 0.0, sse: Double.infinity)
        for k in magnitudes + magnitudes.map({ -$0 }) {
            let e = sse(k)
            if e < best.sse { best = (k, e) }
        }
        guard best.sse.isFinite else { return nil }
        let k = minimize(best.k * 0.92, best.k * 1.08, sse)
        guard abs(k) >= 0.55, let r = linear(s, s.X.map { exp(k * $0) }) else { return nil }
        let U = Double(unit), L = s.L
        let curve = FunctionCurve(
            family: .exponential, axis: s.axis,
            origin: s.point(t: s.tm + L * s.first, s: s.sm + L * r.c),
            unit: unit, amplitude: L * r.a / U * exp(k * s.first), rate: k * U / L,
            start: 0, end: (s.last - s.first) * L / U
        )
        return curve
    }

    // MARK: - Logarithme et hyperbole

    /// Y = a·ln|X − h| + c ou Y = a / (X − h) + c, l'asymptote X = h étant
    /// juste hors du tracé, d'un côté ou de l'autre.
    private static func asymptotic(_ s: Samples, unit: CGFloat, family: Family) -> FunctionCurve? {
        func g(_ h: Double) -> [Double] {
            s.X.map { x in
                let d = x - h
                return family == .logarithm ? log(abs(d)) : 1 / d
            }
        }
        /// side = −1 : asymptote à gauche (h = −1 − d) ; +1 : à droite.
        func sse(_ side: Double, _ logDistance: Double) -> Double {
            let h = side * (1 + exp(logDistance))
            let logarithm = family == .logarithm
            return linear(s, count: s.X.count) { i in
                let d = s.X[i] - h
                return logarithm ? log(abs(d)) : 1 / d
            }?.sse ?? .infinity
        }
        var best = (side: 0.0, logDistance: 0.0, sse: Double.infinity)
        for side in [-1.0, 1.0] {
            for d in logSpace(0.002, 2.5, count: 60) {
                let e = sse(side, log(d))
                if e < best.sse { best = (side, log(d), e) }
            }
        }
        guard best.sse.isFinite else { return nil }
        let step = log(2.5 / 0.002) / 59
        let logDistance = minimize(best.logDistance - step, best.logDistance + step) { sse(best.side, $0) }
        let h = best.side * (1 + exp(logDistance))
        guard let r = linear(s, g(h)) else { return nil }
        let U = Double(unit), L = s.L
        let amplitude: Double, base: Double
        if family == .logarithm {
            // a·ln(|u|·U/L) = a·ln|u| + a·ln(U/L) : la constante passe dans l'origine.
            amplitude = L * r.a / U
            base = s.sm + L * r.c + L * r.a * log(U / L)
        } else {
            amplitude = L * L * r.a / (U * U)
            base = s.sm + L * r.c
        }
        let curve = FunctionCurve(
            family: family, axis: s.axis,
            origin: s.point(t: s.tm + L * h, s: base),
            unit: unit, amplitude: amplitude,
            start: (s.first - h) * L / U, end: (s.last - h) * L / U
        )
        return curve
    }

    // MARK: - Gaussienne et sigmoïde

    /// Y = a·g((X − h)/w) + c, avec g(z) = e^(−z²/2) (cloche, largeur w = σ)
    /// ou g(z) = tanh(z) (S, w = 1/k). La forme doit se voir en entier : les
    /// deux pieds de la cloche, les deux paliers du S.
    private static func bell(_ s: Samples, unit: CGFloat, family: Family) -> FunctionCurve? {
        let gaussian = family == .gaussian
        func g(_ z: Double) -> Double { gaussian ? exp(-z * z / 2) : tanh(z) }
        func sse(_ h: Double, _ w: Double) -> Double {
            guard abs(h) <= 0.9, w > 0.02, w < 2 else { return .infinity }
            return linear(s, count: s.X.count) { g((s.X[$0] - h) / w) }?.sse ?? .infinity
        }
        var best = (h: 0.0, w: 0.3, sse: Double.infinity)
        for h in stride(from: -0.85, through: 0.85, by: 0.1) {
            for w in logSpace(0.04, 1.2, count: 20) {
                let e = sse(h, w)
                if e < best.sse { best = (h, w, e) }
            }
        }
        guard best.sse.isFinite else { return nil }
        var (h, w, e) = best
        var dh = 0.025, dw = 0.06
        while dh > 2e-4 {
            var moved = false
            for (ch, cw) in [(dh, 0.0), (-dh, 0), (0, dw), (0, -dw)] {
                let candidate = sse(h + ch, w * exp(cw))
                if candidate < e { h += ch; w *= exp(cw); e = candidate; moved = true }
            }
            if !moved { dh /= 2; dw /= 2 }
        }
        // Les deux pieds (à 1,5 σ) ou les deux paliers (tanh ≥ 0,9) sont tracés.
        let reach = gaussian ? 1.5 : 1.5
        guard (h + 1) / w >= reach, (1 - h) / w >= reach,
              let r = linear(s, s.X.map { g(($0 - h) / w) }) else { return nil }
        let U = Double(unit), L = s.L
        return FunctionCurve(
            family: family, axis: s.axis,
            origin: s.point(t: s.tm + L * h, s: s.sm + L * r.c),
            unit: unit, amplitude: L * r.a / U,
            // σ (cm) pour la cloche, k (par cm) pour le S.
            rate: gaussian ? w * L / U : U / (w * L),
            start: (s.first - h) * L / U, end: (s.last - h) * L / U
        )
    }

    // MARK: - Oscillation amortie

    /// Y = e^(−λX)·(a·cos ωX + b·sin ωX) + c : une sinusoïde dont l'amplitude
    /// décroît (ou croît) nettement d'un bout à l'autre.
    private static func damped(_ s: Samples, unit: CGFloat) -> FunctionCurve? {
        let n = s.X.count
        func sse(_ w: Double, _ lambda: Double) -> Double {
            linear(s, count: n) { i in
                let x = s.X[i], e = exp(-lambda * x)
                return (e * cos(w * x), e * sin(w * x))
            }?.sse ?? .infinity
        }
        // Grille : cosinus et enveloppes calculés une fois pour toutes.
        var best = (w: 0.0, lambda: 0.0, sse: Double.infinity)
        let lambdas = [0.3, 0.7, 1.2, 1.9].flatMap { [$0, -$0] }
        let envelopes = lambdas.map { lambda in s.X.map { exp(-lambda * $0) } }
        for periods in stride(from: 0.9, through: 12, by: 0.08) {
            let w = .pi * periods
            let cosines = s.X.map { cos(w * $0) }, sines = s.X.map { sin(w * $0) }
            for (lambda, envelope) in zip(lambdas, envelopes) {
                let e = linear(s, count: n) { (envelope[$0] * cosines[$0], envelope[$0] * sines[$0]) }?.sse ?? .infinity
                if e < best.sse { best = (w, lambda, e) }
            }
        }
        guard best.sse.isFinite else { return nil }
        var (w, lambda, e) = best
        var dw = 0.03 * .pi, dl = 0.15
        while dl > 1e-3 {
            var moved = false
            for (cw, cl) in [(dw, 0.0), (-dw, 0), (0, dl), (0, -dl)] {
                let candidate = sse(w + cw, lambda + cl)
                if candidate < e { w += cw; lambda += cl; e = candidate; moved = true }
            }
            if !moved { dw /= 2; dl /= 2 }
        }
        // Amortissement visible : l'amplitude change d'au moins 60 % sur le tracé.
        let envelope = s.X.map { exp(-lambda * $0) }
        guard abs(lambda) * 2 >= 0.47, w > 0,
              let r = linear(s, zip(s.X, envelope).map { $1 * cos(w * $0) }, zip(s.X, envelope).map { $1 * sin(w * $0) })
        else { return nil }
        let R = hypot(r.a, r.b), delta = atan2(r.b, r.a)
        let U = Double(unit), L = s.L
        return FunctionCurve(
            family: .damped, axis: s.axis,
            origin: s.point(t: s.tm + L * s.first, s: s.sm + L * r.c),
            unit: unit, amplitude: L * R / U * exp(-lambda * s.first), rate: w * U / L,
            phase: wrapped(w * s.first - delta), damping: lambda * U / L,
            start: 0, end: (s.last - s.first) * L / U
        )
    }
}
