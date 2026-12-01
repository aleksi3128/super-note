import CoreGraphics
import Foundation

/// Graphe d'une fonction usuelle — sinusoïde, puissance, exponentielle,
/// logarithme, hyperbole — reconnu dans un trait, et dont on peut modifier
/// les paramètres après coup.
///
/// La courbe vit dans son propre repère : origine `origin` (coordonnées du
/// tracé), axes parallèles aux bords de la page, ordonnées vers le haut,
/// 1 unité = 1 cm. Dans ce repère, sa forme est réduite :
///
/// - sinusoïde : v = A·cos(ω·u + φ) (origine au début du tracé, sur l'axe médian) ;
/// - puissance : v = A·|u|ⁿ, ou A·sgn(u)·|u|ⁿ si `odd` (origine au sommet) ;
/// - exponentielle : v = A·e^(k·u) (origine sur l'asymptote, au début du tracé) ;
/// - logarithme : v = A·ln|u| (origine au pied de l'asymptote) ;
/// - hyperbole : v = A / u (origine au centre) ;
/// - gaussienne : v = A·e^(−u²/(2σ²)) (origine au sommet, sur l'asymptote) ;
/// - sigmoïde : v = A·tanh(k·u) (origine au centre) ;
/// - oscillation amortie : v = A·e^(−λu)·cos(ω·u + φ) (origine au début, axe médian) ;
/// - fonction : v = f(u), expression tapée (`formula`).
nonisolated struct FunctionCurve: Codable, Sendable, Equatable {
    enum Family: String, Codable, CaseIterable, Sendable {
        case sinusoid, power, exponential, logarithm, hyperbola
        case gaussian, sigmoid, damped
        case expression

        var title: String {
            switch self {
            case .sinusoid: "Sinusoïde"
            case .power: "Puissance"
            case .exponential: "Exponentielle"
            case .logarithm: "Logarithme"
            case .hyperbola: "Hyperbole"
            case .gaussian: "Gaussienne"
            case .sigmoid: "Sigmoïde"
            case .damped: "Oscillation amortie"
            case .expression: "Fonction"
            }
        }

        /// Les familles qu'on sait reconnaître dans un trait (pas l'expression tapée).
        static var fittable: [Family] { allCases.filter { $0 != .expression } }
    }

    /// `horizontal` : y = f(x) ; `vertical` : x = f(y).
    enum Axis: String, Codable, Sendable { case horizontal, vertical }

    /// Points par centimètre sur une page A4 (834 pt pour 210 mm).
    static let centimeter: CGFloat = 834.0 / 21.0

    var family: Family
    var axis: Axis = .horizontal
    /// Origine du repère local, en coordonnées du tracé.
    var origin: CGPoint
    /// Points par unité.
    var unit: CGFloat = FunctionCurve.centimeter
    /// Coefficient A.
    var amplitude: Double
    /// ω (sinusoïde, oscillation), n (puissance), k (exponentielle,
    /// sigmoïde) ou σ (gaussienne).
    var rate: Double = 1
    /// φ (sinusoïde, oscillation).
    var phase: Double = 0
    /// Puissance impaire : A·sgn(u)·|u|ⁿ.
    var odd = false
    /// λ (oscillation amortie).
    var damping: Double = 0
    /// f (famille « fonction »).
    var formula: MathExpression?
    /// Abscisses des extrémités du tracé, dans le repère local.
    var start: Double
    var end: Double

    init(family: Family, axis: Axis = .horizontal, origin: CGPoint, unit: CGFloat = FunctionCurve.centimeter,
         amplitude: Double, rate: Double = 1, phase: Double = 0, odd: Bool = false, damping: Double = 0,
         formula: MathExpression? = nil, start: Double, end: Double) {
        self.family = family
        self.axis = axis
        self.origin = origin
        self.unit = unit
        self.amplitude = amplitude
        self.rate = rate
        self.phase = phase
        self.odd = odd
        self.damping = damping
        self.formula = formula
        self.start = start
        self.end = end
    }

    // Enregistrement : les champs ajoutés après coup sont facultatifs (les
    // courbes déjà enregistrées se relisent), l'expression est gardée en texte.
    private enum CodingKeys: String, CodingKey {
        case family, axis, origin, unit, amplitude, rate, phase, odd, damping, expression, start, end
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        family = try c.decode(Family.self, forKey: .family)
        axis = try c.decodeIfPresent(Axis.self, forKey: .axis) ?? .horizontal
        origin = try c.decode(CGPoint.self, forKey: .origin)
        unit = try c.decodeIfPresent(CGFloat.self, forKey: .unit) ?? Self.centimeter
        amplitude = try c.decodeIfPresent(Double.self, forKey: .amplitude) ?? 1
        rate = try c.decodeIfPresent(Double.self, forKey: .rate) ?? 1
        phase = try c.decodeIfPresent(Double.self, forKey: .phase) ?? 0
        odd = try c.decodeIfPresent(Bool.self, forKey: .odd) ?? false
        damping = try c.decodeIfPresent(Double.self, forKey: .damping) ?? 0
        formula = try c.decodeIfPresent(String.self, forKey: .expression).flatMap { try? MathExpression.parse($0) }
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(family, forKey: .family)
        try c.encode(axis, forKey: .axis)
        try c.encode(origin, forKey: .origin)
        try c.encode(unit, forKey: .unit)
        try c.encode(amplitude, forKey: .amplitude)
        try c.encode(rate, forKey: .rate)
        try c.encode(phase, forKey: .phase)
        try c.encode(odd, forKey: .odd)
        try c.encode(damping, forKey: .damping)
        try c.encodeIfPresent(formula?.preciseText, forKey: .expression)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
    }

    /// Sinusoïde ou oscillation amortie (ondulations régulières).
    var isOscillating: Bool { family == .sinusoid || family == .damped }

    // MARK: - Valeurs

    /// v = f(u), ou nil hors du domaine de définition.
    func value(_ u: Double) -> Double? {
        let v: Double
        switch family {
        case .sinusoid:
            v = amplitude * cos(rate * u + phase)
        case .power:
            let magnitude = pow(abs(u), rate)
            v = amplitude * (odd && u < 0 ? -magnitude : magnitude)
        case .exponential:
            v = amplitude * exp(rate * u)
        case .logarithm:
            guard u != 0 else { return nil }
            v = amplitude * log(abs(u))
        case .hyperbola:
            guard u != 0 else { return nil }
            v = amplitude / u
        case .gaussian:
            v = amplitude * exp(-u * u / (2 * rate * rate))
        case .sigmoid:
            v = amplitude * tanh(rate * u)
        case .damped:
            v = amplitude * exp(-damping * u) * cos(rate * u + phase)
        case .expression:
            guard let formula else { return nil }
            v = formula.evaluate(u)
        }
        return v.isFinite ? v : nil
    }

    /// f'(u).
    func slope(_ u: Double) -> Double {
        let d: Double
        switch family {
        case .sinusoid:
            d = -amplitude * rate * sin(rate * u + phase)
        case .power:
            let magnitude = rate * pow(max(abs(u), 1e-9), rate - 1)
            d = amplitude * (odd || u >= 0 ? magnitude : -magnitude)
        case .exponential:
            d = amplitude * rate * exp(rate * u)
        case .logarithm:
            d = amplitude / (u == 0 ? 1e-9 : u)
        case .hyperbola:
            d = -amplitude / max(u * u, 1e-18)
        case .gaussian:
            d = -amplitude * u / (rate * rate) * exp(-u * u / (2 * rate * rate))
        case .sigmoid:
            let t = tanh(rate * u)
            d = amplitude * rate * (1 - t * t)
        case .damped:
            let e = exp(-damping * u)
            d = amplitude * e * (-damping * cos(rate * u + phase) - rate * sin(rate * u + phase))
        case .expression:
            let h = 1e-5 * max(1, abs(u))
            guard let a = value(u - h), let b = value(u + h) else { return 1e9 }
            d = (b - a) / (2 * h)
        }
        return d.isFinite ? d : 1e9
    }

    /// Point du tracé correspondant à (u, v) dans le repère local.
    func location(u: Double, v: Double) -> CGPoint {
        switch axis {
        case .horizontal: CGPoint(x: origin.x + CGFloat(u) * unit, y: origin.y - CGFloat(v) * unit)
        case .vertical: CGPoint(x: origin.x + CGFloat(v) * unit, y: origin.y - CGFloat(u) * unit)
        }
    }

    /// Coordonnées locales (u, v) d'un point du tracé.
    func coordinates(of p: CGPoint) -> (u: Double, v: Double) {
        switch axis {
        case .horizontal: (Double((p.x - origin.x) / unit), Double((origin.y - p.y) / unit))
        case .vertical: (Double((origin.y - p.y) / unit), Double((p.x - origin.x) / unit))
        }
    }

    /// Distance d'un point du tracé à la courbe (approximation au premier
    /// ordre, perpendiculairement à la courbe), en points.
    func distance(to p: CGPoint) -> CGFloat {
        let (u, v) = coordinates(of: p)
        guard let f = value(u), sameSide(u) else { return .infinity }
        let d = slope(u)
        return CGFloat(abs(v - f) / sqrt(1 + d * d)) * unit
    }

    /// Le logarithme et l'hyperbole ne traversent pas leur asymptote : un
    /// point n'appartient au tracé que du côté du domaine.
    private func sameSide(_ u: Double) -> Bool {
        switch family {
        case .logarithm, .hyperbola: u * (start + end) > 0
        default: true
        }
    }

    /// Le domaine reste du même côté de l'asymptote (logarithme, hyperbole).
    var isValid: Bool {
        guard start.isFinite, end.isFinite, abs(end - start) > 1e-3, amplitude.isFinite, rate.isFinite else { return false }
        switch family {
        case .logarithm, .hyperbola: return start * end > 0
        case .sinusoid, .power, .gaussian, .damped: return rate > 0 && damping.isFinite
        case .sigmoid: return rate != 0
        case .exponential: return true
        case .expression: return formula != nil
        }
    }

    /// Plus petit et plus grand rayons de courbure (points) à l'intérieur du
    /// domaine (hors des 5 % de chaque bout). Un rayon minuscule est un
    /// angle ; des rayons presque égaux, un arc de cercle.
    var radii: (min: CGFloat, max: CGFloat) {
        let count = 200
        var smallest = CGFloat.infinity, largest: CGFloat = 0
        let span = end - start
        for i in 0...count {
            let u = start + span * (0.05 + 0.9 * Double(i) / Double(count))
            let h = abs(span) * 1e-4
            let d1 = slope(u), d2 = (slope(u + h) - slope(u - h)) / (2 * h)
            guard d2.isFinite else { continue }
            let radius = CGFloat(pow(1 + d1 * d1, 1.5) / max(abs(d2), 1e-12)) * unit
            smallest = min(smallest, radius)
            largest = max(largest, radius)
        }
        return (smallest, largest)
    }

    /// Points du graphe, de `start` à `end`, espacés d'environ `spacing`
    /// points : le plus long morceau d'un seul tenant (voir `segments`).
    func points(spacing: CGFloat = 1.5) -> [CGPoint] {
        segments(spacing: spacing).max { $0.points.count < $1.points.count }?.points ?? []
    }

    /// Les morceaux d'un seul tenant du graphe entre `start` et `end`, avec
    /// leurs abscisses. La courbe est coupée là où elle n'est pas définie,
    /// sort de ±`limit` unités, ou saute (tan, 1/x de part et d'autre de 0).
    func segments(spacing: CGFloat = 1.5, limit: Double = 60) -> [(points: [CGPoint], start: Double, end: Double)] {
        guard isValid else { return [] }
        let steps = 4000
        var pieces: [(dense: [CGPoint], start: Double, end: Double)] = []
        var dense: [CGPoint] = []
        var first = start, last = start
        var previous: Double?
        func close() {
            if dense.count >= 2 { pieces.append((dense, first, last)) }
            dense = []
        }
        for i in 0...steps {
            let u = start + (end - start) * Double(i) / Double(steps)
            guard let v = value(u), abs(v) <= limit else {
                close()
                previous = nil
                continue
            }
            // Un saut de plus d'un quart de la plage autorisée : discontinuité.
            if let previous, abs(v - previous) > limit / 4 { close() }
            if dense.isEmpty { first = u }
            dense.append(location(u: u, v: v))
            last = u
            previous = v
        }
        close()
        return pieces.map { piece in
            var result = [piece.dense[0]]
            var travelled: CGFloat = 0
            for (a, b) in zip(piece.dense, piece.dense.dropFirst()) {
                travelled += hypot(b.x - a.x, b.y - a.y)
                if travelled >= spacing {
                    result.append(b)
                    travelled = 0
                }
            }
            if let end = piece.dense.last, result.last != end { result.append(end) }
            return (result, piece.start, piece.end)
        }
    }

    // MARK: - Nom et équation

    /// Nom de la forme reconnue.
    var title: String {
        switch family {
        case .power:
            if rate == 2 { return "Parabole" }
            if rate == 3 { return "Cubique" }
            if rate == 0.5 { return "Racine carrée" }
            return "Fonction puissance"
        default:
            return family.title
        }
    }

    /// Équation dans le repère de la courbe (1 unité = 1 cm), par exemple
    /// « y = 1,2 cos(3,1x + 0,5) ».
    var equation: String {
        let (x, y) = axis == .horizontal ? ("x", "y") : ("y", "x")
        let a = Self.number(amplitude)
        let rhs: String
        switch family {
        case .sinusoid:
            let inner = Self.affine(rate, x, phase)
            rhs = "\(a) cos(\(inner))"
        case .power:
            let positive = min(start, end) >= 0
            let integer = rate == rate.rounded() && rate <= 9
            let exponent = integer ? Self.superscript(Int(rate)) : "^" + Self.number(rate)
            if rate == 0.5, !odd, positive || max(start, end) <= 0 {
                rhs = "\(a) √\(positive ? x : "(−\(x))")"
            } else if positive || (integer && (Int(rate) % 2 == 1) == odd) {
                // Sur u ≥ 0, |u|ⁿ = uⁿ ; un entier de même parité aussi.
                rhs = "\(a) \(x)\(exponent)"
            } else if odd {
                rhs = "\(a) sgn(\(x))·|\(x)|\(exponent)"
            } else {
                rhs = "\(a) |\(x)|\(exponent)"
            }
        case .exponential:
            rhs = "\(a) e^(\(Self.number(rate))\(x))"
        case .logarithm:
            rhs = start + end > 0 ? "\(a) ln \(x)" : "\(a) ln(−\(x))"
        case .hyperbola:
            rhs = "\(a) / \(x)"
        case .gaussian:
            rhs = "\(a) e^(−\(x)²/\(Self.number(2 * rate * rate)))"
        case .sigmoid:
            rhs = "\(a) tanh(\(Self.number(rate))\(x))"
        case .damped:
            let decay = damping >= 0 ? "−\(Self.number(damping))" : Self.number(-damping)
            rhs = "\(a) e^(\(decay)\(x)) cos(\(Self.affine(rate, x, phase)))"
        case .expression:
            rhs = formula?.text(variable: x) ?? "?"
        }
        return "\(y) = \(rhs)"
    }

    /// Nombre à la française (virgule) : trois chiffres significatifs,
    /// deux décimales au plus à partir de 1.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let magnitude = abs(value)
        let decimals = magnitude >= 10 ? 1 : magnitude >= 1 ? 2 : magnitude == 0 ? 0 : min(6, 2 - Int(floor(log10(magnitude))))
        let factor = pow(10, Double(decimals))
        let rounded = (value * factor).rounded() / factor
        var text = String(format: "%.\(decimals)f", abs(rounded))
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        text = text.replacingOccurrences(of: ".", with: ",")
        return (rounded < 0 ? "−" : "") + text
    }

    /// « ωx + φ », sans les termes nuls.
    private static func affine(_ rate: Double, _ x: String, _ phase: Double) -> String {
        let r = number(rate) + x
        guard abs(phase) >= 0.005 else { return r }
        return r + (phase < 0 ? " − " : " + ") + angle(abs(phase))
    }

    /// Angle en radians ; les multiples de π/4 s'écrivent avec π.
    static func angle(_ value: Double) -> String {
        let quarters = value / (.pi / 4)
        guard abs(quarters - quarters.rounded()) < 1e-6, quarters.rounded() != 0 else { return number(value) }
        let q = Int(quarters.rounded())
        let sign = q < 0 ? "−" : ""
        // q/4 réduit : π/4, π/2, 3π/4, π, 5π/4…
        let (n, d) = abs(q) % 4 == 0 ? (abs(q) / 4, 1) : abs(q) % 2 == 0 ? (abs(q) / 2, 2) : (abs(q), 4)
        return sign + (n == 1 ? "" : "\(n)") + "π" + (d == 1 ? "" : "/\(d)")
    }

    private static func superscript(_ n: Int) -> String {
        let digits = ["⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹"]
        return String(n).compactMap { $0.wholeNumberValue.map { digits[$0] } }.joined()
    }

    // MARK: - Paramètres modifiables

    enum Parameter: String, CaseIterable, Identifiable, Sendable {
        /// |A| (le signe se change à part : symétrie).
        case amplitude
        /// Période T = 2π / ω, en cm.
        case period
        /// Phase φ, en radians.
        case phase
        /// Exposant n.
        case exponent
        /// |k|.
        case growth
        /// σ, en cm.
        case width
        /// |k| d'une sigmoïde.
        case steepness
        /// |λ|.
        case damping

        var id: String { rawValue }

        var title: String {
            switch self {
            case .amplitude: "Amplitude A"
            case .period: "Période T"
            case .phase: "Phase φ"
            case .exponent: "Exposant n"
            case .growth: "Taux k"
            case .width: "Largeur σ"
            case .steepness: "Raideur k"
            case .damping: "Amortissement λ"
            }
        }
    }

    var parameters: [Parameter] {
        switch family {
        case .sinusoid: [.amplitude, .period, .phase]
        case .power: [.amplitude, .exponent]
        case .exponential: [.amplitude, .growth]
        case .logarithm, .hyperbola: [.amplitude]
        case .gaussian: [.amplitude, .width]
        case .sigmoid: [.amplitude, .steepness]
        case .damped: [.amplitude, .period, .phase, .damping]
        case .expression: []
        }
    }

    subscript(parameter: Parameter) -> Double {
        get {
            switch parameter {
            case .amplitude: abs(amplitude)
            case .period: 2 * .pi / max(rate, 1e-9)
            case .phase: phase
            case .exponent: rate
            case .growth, .steepness: abs(rate)
            case .width: rate
            case .damping: abs(damping)
            }
        }
        set {
            switch parameter {
            case .amplitude: amplitude = (amplitude < 0 ? -1 : 1) * max(abs(newValue), 1e-6)
            case .period: rate = 2 * .pi / max(newValue, 1e-3)
            case .phase: phase = newValue
            case .exponent: rate = max(newValue, 0.05)
            case .growth, .steepness: rate = (rate < 0 ? -1 : 1) * max(abs(newValue), 1e-4)
            case .width: rate = max(newValue, 1e-3)
            case .damping: damping = (damping < 0 ? -1 : 1) * max(abs(newValue), 1e-4)
            }
        }
    }

    /// Plage du curseur d'un paramètre, autour de sa valeur actuelle.
    func range(of parameter: Parameter) -> ClosedRange<Double> {
        let value = self[parameter]
        switch parameter {
        case .phase: return -Double.pi...Double.pi
        case .exponent: return 0.25...6
        case .amplitude, .period, .growth, .width, .steepness, .damping:
            let base = max(value, 1e-3)
            return base / 4...base * 4
        }
    }

    /// Le curseur avance en échelle logarithmique (grandeurs positives).
    func isLogarithmic(_ parameter: Parameter) -> Bool {
        parameter != .phase && parameter != .exponent
    }

    /// Texte de la valeur d'un paramètre (unité comprise).
    func formatted(_ parameter: Parameter) -> String {
        let value = self[parameter]
        switch parameter {
        case .amplitude: return Self.number(amplitude)
        case .period, .width: return Self.number(value) + " cm"
        case .steepness: return Self.number(rate)
        case .damping: return Self.number(damping)
        case .phase: return Self.angle(value) + (Self.angle(value).contains("π") ? "" : " rad")
        case .exponent, .growth: return Self.number(parameter == .growth ? rate : value)
        }
    }

    /// Valeurs « rondes » vers lesquelles un curseur se cale.
    static func snapped(_ value: Double, for parameter: Parameter) -> Double {
        switch parameter {
        case .exponent:
            for nice in [0.5, 1, 2, 3, 4, 5, 6] where abs(value - nice) < 0.06 { return nice }
        case .phase:
            for k in -2...2 {
                let nice = Double(k) * .pi / 2
                if abs(value - nice) < 0.06 { return nice }
            }
        default:
            break
        }
        return value
    }

    // MARK: - Transformations

    /// Symétrie par rapport à l'axe des abscisses de la courbe (A → −A).
    mutating func flip() {
        amplitude = -amplitude
        formula = formula.map { .negate($0) }
    }

    /// La même courbe après une transformation du tracé faite d'étirements
    /// (positifs) le long des axes et d'une translation ; nil pour une
    /// rotation ou une symétrie, qui ne garderaient pas l'axe de la fonction.
    func transformed(by t: CGAffineTransform) -> FunctionCurve? {
        guard abs(t.b) < 1e-9, abs(t.c) < 1e-9, t.a > 0, t.d > 0 else { return nil }
        var curve = scaled(sx: t.a, sy: t.d, about: .zero)
        curve.origin.x += t.tx
        curve.origin.y += t.ty
        return curve
    }

    /// La même courbe après un étirement de rapports (sx, sy) en coordonnées
    /// du tracé, par rapport au point `anchor`. Reste une courbe de la même famille.
    func scaled(sx: CGFloat, sy: CGFloat, about anchor: CGPoint) -> FunctionCurve {
        var curve = self
        curve.origin = CGPoint(x: anchor.x + (origin.x - anchor.x) * sx, y: anchor.y + (origin.y - anchor.y) * sy)
        // Étirements le long de l'axe des u et de celui des v.
        let (su, sv) = axis == .horizontal ? (Double(sx), Double(sy)) : (Double(sy), Double(sx))
        curve.start = start * su
        curve.end = end * su
        switch family {
        case .sinusoid:
            curve.amplitude = amplitude * sv
            curve.rate = rate / su
        case .power:
            curve.amplitude = amplitude * sv / pow(su, rate)
        case .exponential:
            curve.amplitude = amplitude * sv
            curve.rate = rate / su
        case .logarithm:
            // sv·A·ln|u/su| = sv·A·ln|u| − sv·A·ln(su) : l'origine glisse.
            curve.amplitude = amplitude * sv
            let shift = amplitude * sv * log(su)
            curve.origin = curve.location(u: 0, v: -shift)
        case .hyperbola:
            curve.amplitude = amplitude * sv * su
        case .gaussian:
            curve.amplitude = amplitude * sv
            curve.rate = rate * su
        case .sigmoid:
            curve.amplitude = amplitude * sv
            curve.rate = rate / su
        case .damped:
            curve.amplitude = amplitude * sv
            curve.rate = rate / su
            curve.damping = damping / su
        case .expression:
            curve.formula = formula?.stretched(horizontally: su, vertically: sv)
        }
        return curve
    }
}
