import PencilKit

/// Formes parfaites : un trait qu'on termine en gardant le crayon immobile
/// est remplacé par la forme nette qu'il représente.
///
/// Le tracé est rééchantillonné, ses coins francs sont repérés, puis
/// plusieurs modèles sont ajustés (polygone, ellipse, arc, parabole, courbe
/// de Bézier) : on garde le plus fidèle. Un carré ne devient donc pas un
/// cercle : ses côtés droits et ses coins collent bien mieux au polygone.
nonisolated enum ShapeRecognizer {
    private typealias G = ShapeGeometry

    enum Shape: Equatable {
        case line, arrow, arrowhead, polyline, arc, parabola, curve, path
        case triangle, rightTriangle, isoscelesTriangle, equilateralTriangle
        case square, rectangle, diamond, parallelogram, trapezoid, quadrilateral
        case pentagon, hexagon, star
        case circle, ellipse, semicircle, closedPath, closedCurve
        case sinusoid, cubic, squareRoot, power, exponential, logarithm, hyperbola
        case gaussian, sigmoid, damped, plotted

        /// Nom d'un graphe de fonction (« Parabole » pour x², etc.).
        init(_ curve: FunctionCurve) {
            switch curve.family {
            case .sinusoid: self = .sinusoid
            case .exponential: self = .exponential
            case .logarithm: self = .logarithm
            case .hyperbola: self = .hyperbola
            case .gaussian: self = .gaussian
            case .sigmoid: self = .sigmoid
            case .damped: self = .damped
            case .expression: self = .plotted
            case .power:
                switch curve.rate {
                case 2: self = .parabola
                case 3: self = .cubic
                case 0.5: self = .squareRoot
                default: self = .power
                }
            }
        }

        var title: String {
            switch self {
            case .line: "Ligne"
            case .arrow: "Flèche"
            case .arrowhead: "Pointe de flèche"
            case .polyline: "Ligne brisée"
            case .arc: "Arc"
            case .parabola: "Parabole"
            case .curve: "Courbe"
            case .path: "Tracé"
            case .triangle: "Triangle"
            case .rightTriangle: "Triangle rectangle"
            case .isoscelesTriangle: "Triangle isocèle"
            case .equilateralTriangle: "Triangle équilatéral"
            case .square: "Carré"
            case .rectangle: "Rectangle"
            case .diamond: "Losange"
            case .parallelogram: "Parallélogramme"
            case .trapezoid: "Trapèze"
            case .quadrilateral: "Quadrilatère"
            case .pentagon: "Pentagone"
            case .hexagon: "Hexagone"
            case .star: "Étoile"
            case .circle: "Cercle"
            case .ellipse: "Ellipse"
            case .semicircle: "Demi-cercle"
            case .closedPath: "Forme"
            case .closedCurve: "Courbe fermée"
            case .sinusoid: "Sinusoïde"
            case .cubic: "Cubique"
            case .squareRoot: "Racine carrée"
            case .power: "Fonction puissance"
            case .exponential: "Exponentielle"
            case .logarithm: "Logarithme"
            case .hyperbola: "Hyperbole"
            case .gaussian: "Gaussienne"
            case .sigmoid: "Sigmoïde"
            case .damped: "Oscillation amortie"
            case .plotted: "Fonction"
            }
        }

        var symbol: String {
            switch self {
            case .line: "line.diagonal"
            case .arrow, .arrowhead: "arrow.up.right"
            case .polyline: "point.3.connected.trianglepath.dotted"
            case .arc, .parabola, .curve, .path: "point.topleft.down.to.point.bottomright.curvepath"
            case .triangle, .rightTriangle, .isoscelesTriangle, .equilateralTriangle: "triangle"
            case .square: "square"
            case .rectangle: "rectangle"
            case .diamond: "diamond"
            case .parallelogram, .trapezoid, .quadrilateral: "parallelogram"
            case .pentagon: "pentagon"
            case .hexagon: "hexagon"
            case .star: "star"
            case .circle: "circle"
            case .ellipse: "oval"
            case .semicircle: "circle.bottomhalf.filled"
            case .closedPath, .closedCurve: "scribble.variable"
            case .sinusoid, .damped: "waveform.path"
            case .cubic, .squareRoot, .power, .exponential, .logarithm, .hyperbola, .gaussian, .sigmoid, .plotted: "function"
            }
        }
    }

    /// Contour de la forme : points rapprochés, et indices des angles vifs.
    struct Outline {
        var points: [CGPoint]
        var corners: Set<Int>
        /// Graphe de fonction dont le contour est le tracé (paramètres modifiables).
        var function: FunctionCurve?

        init(start: CGPoint) {
            points = [start]
            corners = [0]
        }

        mutating func markCorner() { corners.insert(points.count - 1) }

        /// Segment jusqu'à `end` (pas ≈ 2 pt), terminé par un angle vif.
        mutating func line(to end: CGPoint) {
            guard let start = points.last else { return }
            let steps = max(1, Int(G.distance(start, end) / 2))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                points.append(CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            }
            markCorner()
        }

        /// Courbe dont le premier point prolonge le contour.
        mutating func append(curve: [CGPoint]) {
            guard let first = curve.first else { return }
            if let last = points.last, G.distance(last, first) > 0.5 { line(to: first) }
            points.append(contentsOf: curve.dropFirst())
        }

        static func polygon(_ vertices: [CGPoint], closed: Bool) -> Outline {
            var outline = Outline(start: vertices[0])
            for vertex in vertices.dropFirst() { outline.line(to: vertex) }
            if closed { outline.line(to: vertices[0]) }
            return outline
        }

        static func curve(_ points: [CGPoint]) -> Outline {
            var outline = Outline(start: points[0])
            outline.points.append(contentsOf: points.dropFirst())
            outline.markCorner()
            return outline
        }

        static func graph(_ function: FunctionCurve) -> Outline? {
            let points = function.points()
            guard points.count >= 2 else { return nil }
            var outline = curve(points)
            outline.function = function
            return outline
        }
    }

    /// Échelle du tracé : les tolérances suivent sa taille.
    struct Scale {
        var diagonal: CGFloat
        var spacing: CGFloat

        /// Demi-fenêtre (en points du tracé) pour mesurer les angles.
        var window: Int { max(2, Int((max(diagonal * 0.07, 6) / spacing).rounded())) }
    }

    // MARK: - Reconnaissance

    struct Recognition {
        var shape: Shape
        var stroke: PKStroke
        /// Graphe de fonction reconnu (ses paramètres restent modifiables).
        var function: FunctionCurve?
    }

    /// Le trait redessiné en forme nette, ou nil s'il ne ressemble à aucune
    /// forme. `nearby` : traits voisins (une pointe de flèche s'y accroche).
    static func recognize(_ stroke: PKStroke, nearby: [PKStroke] = []) -> Recognition? {
        let raw = stroke.path.map { $0.location.applying(stroke.transform) }
        let others = nearby.map { other in other.path.map { $0.location.applying(other.transform) } }
        guard let (shape, outline) = recognize(points: raw, nearby: others) else { return nil }
        return Recognition(shape: shape, stroke: makeStroke(like: stroke, along: outline), function: outline.function)
    }

    /// Axe gradué : de `a` à `b`, une graduation tous les `step` points à
    /// partir de `zero` (repère de l'axe), une flèche au bout. Un seul trait.
    static func axis(like template: PKStroke, from a: CGPoint, to b: CGPoint, zero: CGPoint, step: CGFloat) -> PKStroke {
        let length = G.distance(a, b)
        let direction = G.unit(G.sub(b, a))
        let normal = CGPoint(x: -direction.y, y: direction.x)
        var outline = Outline(start: a)
        if step > 4, length > 0 {
            // Graduations : abscisses (depuis a) des multiples de `step` comptés depuis zero.
            let offset = G.dot(G.sub(zero, a), direction)
            var k = ceil((0 - offset) / step)
            while offset + k * step < length - step * 0.6 {
                let t = offset + k * step
                if t > 1 {
                    let foot = G.add(a, G.mul(direction, t))
                    outline.line(to: foot)
                    outline.line(to: G.add(foot, G.mul(normal, 3)))
                    outline.line(to: G.add(foot, G.mul(normal, -3)))
                    outline.line(to: foot)
                }
                k += 1
            }
        }
        outline.line(to: b)
        let back = G.mul(direction, -1)
        let head = min(9, length * 0.2)
        outline.line(to: G.add(b, G.mul(G.direction(G.angle(of: back) + .pi / 7), head)))
        outline.line(to: b)
        outline.line(to: G.add(b, G.mul(G.direction(G.angle(of: back) - .pi / 7), head)))
        let path = PKStrokePath(controlPoints: strokePoints(like: template, along: outline, sizeScale: 1), creationDate: .now)
        return PKStroke(ink: template.ink, path: path, transform: template.transform, mask: nil)
    }

    /// Le trait d'une courbe redessiné après modification de ses paramètres :
    /// même encre, même épaisseur, même transformation (la courbe est
    /// exprimée dans le repère du tracé).
    static func redrawn(_ stroke: PKStroke, as function: FunctionCurve, creationDate: Date = .now) -> PKStroke? {
        guard let outline = Outline.graph(function) else { return nil }
        let points = strokePoints(like: stroke, along: outline, sizeScale: 1)
        let path = PKStrokePath(controlPoints: points, creationDate: creationDate)
        return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: nil)
    }

    static func recognize(points raw: [CGPoint], nearby: [[CGPoint]] = []) -> (Shape, Outline)? {
        let points = withoutPause(raw)
        guard points.count >= 3 else { return nil }
        let diagonal = G.diagonal(points)
        guard diagonal >= 12 else { return nil }
        let spacing = min(max(G.length(points) / 240, 0.75), 4)
        let samples = G.resampled(points, spacing: spacing)
        guard samples.count >= 6 else { return nil }
        let scale = Scale(diagonal: diagonal, spacing: spacing)
        if let loop = closedLoop(samples, scale), let result = closedShape(loop, scale) {
            return result
        }
        // Avant de retirer les crochets : le retour en arrière en serait un.
        if let arrow = retracedArrow(samples, scale) { return arrow }
        return openShape(dehooked(samples, scale), nearby: nearby, scale)
    }

    /// Retire les points où le crayon reste posé à la fin du trait.
    private static func withoutPause(_ raw: [CGPoint]) -> [CGPoint] {
        var points: [CGPoint] = []
        for p in raw where points.last.map({ G.distance($0, p) >= 0.5 }) ?? true { points.append(p) }
        // Le crayon reste dans un rayon de 3 pt pendant l'appui (HoldDetector) :
        // tout ce paquet de points final n'en fait qu'un.
        guard let last = points.last,
              let moving = points.lastIndex(where: { G.distance($0, last) > 3.5 }) else { return points }
        return Array(points[...moving]) + [last]
    }

    /// Retire les petits crochets aux extrémités (pose et levée du crayon).
    private static func dehooked(_ p: [CGPoint], _ scale: Scale) -> [CGPoint] {
        let m = max(2, Int((min(max(scale.diagonal * 0.03, 3), 8) / scale.spacing).rounded()))
        guard p.count > 6 * m else { return p }
        var result = p
        let n = result.count
        if G.turnAngle(result[n - 1 - 3 * m], result[n - 1 - m], result[n - 1]) > .pi / 3.5 {
            result.removeLast(m)
        }
        if G.turnAngle(result[0], result[m], result[3 * m]) > .pi / 3.5 {
            result.removeFirst(m)
        }
        return result
    }

    // MARK: - Formes fermées

    /// Le contour fermé (points régulièrement espacés, sans répéter le
    /// premier), si le trait revient à son point de départ. Un dépassement
    /// en fin de trait est coupé.
    private static func closedLoop(_ p: [CGPoint], _ scale: Scale) -> [CGPoint]? {
        let n = p.count
        let head = max(1, n / 5), tail = n * 3 / 4
        var best = (i: 0, j: n - 1, d: CGFloat.infinity)
        for i in 0..<head {
            for j in tail..<n {
                let d = G.distance(p[i], p[j])
                if d < best.d { best = (i, j, d) }
            }
        }
        guard best.d < max(scale.diagonal * 0.3, 8) else { return nil }
        let loop = Array(p[best.i...best.j])
        let diagonal = G.diagonal(loop)
        guard G.length(loop) > diagonal * 1.7 else { return nil }
        var closed = G.resampled(loop + [loop[0]], spacing: scale.spacing)
        if let first = closed.first, let last = closed.last, G.distance(first, last) < scale.spacing * 0.6 {
            closed.removeLast()
        }
        return closed.count >= 12 ? closed : nil
    }

    private static func closedShape(_ loop: [CGPoint], _ scale: Scale) -> (Shape, Outline)? {
        let diagonal = G.diagonal(loop)
        let k = scale.window
        let corners = G.corners(loop, cyclic: true, window: k)
        let ellipse = G.fitEllipse(loop)
        let ellipseError = ellipse.map { e in meanDistance(loop) { e.distance(to: $0) } / diagonal } ?? .infinity
        let polygon = fitPolygon(loop, corners: corners, window: k, diagonal: diagonal)

        if let polygon, polygon.error < 0.035, polygon.error < ellipseError * 0.85 {
            let (shape, vertices) = regularizedPolygon(polygon.vertices)
            return (shape, Outline.polygon(vertices, closed: true))
        }
        // Segments et arcs (demi-cercle…) : à préférer à l'ellipse s'ils
        // suivent nettement mieux le tracé.
        if let composite = closedComposite(loop, corners: corners, window: k, diagonal: diagonal) {
            let error = meanDistance(loop) { p in composite.1.points.map { G.distance($0, p) }.min() ?? .infinity } / diagonal
            if error < 0.018, error < ellipseError * 0.85 { return composite }
        }
        if let ellipse, ellipseError < 0.03 {
            return ellipseShape(ellipse, start: loop[0])
        }
        // Tracé fermé lisse (une bulle, un nuage…), sans boucles ni zigzags.
        guard diagonal >= 24, corners.count <= 6,
              G.totalTurning(loop, step: k, cyclic: true) < 4 * .pi,
              let outline = smoothCurve(loop, corners: sharpCorners(loop, corners: corners, window: k, cyclic: true),
                                        closed: true, diagonal: diagonal, maxPieces: 9)
        else { return nil }
        return (.closedCurve, outline)
    }

    private static func ellipseShape(_ fit: ShapeGeometry.Ellipse, start: CGPoint) -> (Shape, Outline) {
        var ellipse = fit
        if min(ellipse.a, ellipse.b) / max(ellipse.a, ellipse.b) > 0.8 {
            let radius = (ellipse.a + ellipse.b) / 2
            ellipse.a = radius
            ellipse.b = radius
            return (.circle, Outline.curve(ellipse.points(startingNear: start)))
        }
        ellipse.angle = G.snappedAngle(ellipse.angle, tolerance: .pi / 22)
        return (.ellipse, Outline.curve(ellipse.points(startingNear: start)))
    }

    struct PolygonFit {
        var vertices: [CGPoint]
        var error: CGFloat
    }

    /// Polygone aux côtés droits passant par les coins du tracé. Les sommets
    /// sont les intersections des côtés : un coin arrondi redevient vif.
    static func fitPolygon(_ loop: [CGPoint], corners: [Int], window k: Int, diagonal: CGFloat) -> PolygonFit? {
        var cs = corners
        let n = loop.count
        guard (3...12).contains(cs.count) else { return nil }
        var splits = 0
        func edge(_ i: Int) -> [CGPoint] {
            let start = cs[i], span = (cs[(i + 1) % cs.count] - start + n) % n
            return (0...span).map { loop[(start + $0) % n] }
        }
        /// Un coin très ouvert (quadrilatère quelconque) a pu échapper à la
        /// détection : on coupe le côté là où il s'écarte le plus de sa corde.
        /// Seulement vers un quadrilatère, pour ne pas facetter un cercle.
        func split(_ i: Int) -> Bool {
            let points = edge(i)
            guard splits < 2, cs.count <= 3, let first = points.first, let last = points.last,
                  let far = points.indices.max(by: {
                      G.distanceToSegment(points[$0], first, last) < G.distanceToSegment(points[$1], first, last)
                  }),
                  G.distanceToSegment(points[far], first, last) > diagonal * 0.03,
                  far > k, far < points.count - 1 - k else { return false }
            splits += 1
            cs.append((cs[i] + far) % n)
            cs.sort()
            return true
        }
        attempt: while true {
            var lines: [ShapeGeometry.Line] = []
            while true {
                guard cs.count >= 3 else { return nil }
                lines = []
                for i in cs.indices {
                    guard let line = straightLine(through: edge(i), window: k, diagonal: diagonal) else {
                        if split(i) { continue attempt }
                        return nil
                    }
                    lines.append(line)
                }
                // Deux côtés presque alignés n'en font qu'un.
                var weakest: (index: Int, angle: CGFloat)?
                for i in cs.indices {
                    let previous = lines[(i + cs.count - 1) % cs.count].direction
                    let turn = acos(min(max(G.dot(previous, lines[i].direction), -1), 1))
                    if turn < weakest?.angle ?? .infinity { weakest = (i, turn) }
                }
                guard let weakest, weakest.angle < .pi / 8 else { break }
                cs.remove(at: weakest.index)
            }
            guard cs.count <= 6 else { return nil }
            var vertices: [CGPoint] = []
            var valid = true
            for i in cs.indices {
                let previous = lines[(i + cs.count - 1) % cs.count]
                guard let vertex = previous.intersection(with: lines[i]),
                      G.distance(vertex, loop[cs[i]]) < diagonal * 0.2 else { valid = false; break }
                vertices.append(vertex)
            }
            if valid {
                for i in vertices.indices {
                    let previous = vertices[(i + cs.count - 1) % cs.count], next = vertices[(i + 1) % cs.count]
                    if !isSharp(vertices[i], between: previous, next, points: loop, diagonal: diagonal) { valid = false }
                }
            }
            if !valid {
                // Le côté le moins droit cache peut-être un coin.
                let bendiest = cs.indices.max { a, b in
                    func bend(_ i: Int) -> CGFloat {
                        let points = edge(i)
                        guard let first = points.first, let last = points.last else { return 0 }
                        let worst = points.map { G.distanceToSegment($0, first, last) }.max() ?? 0
                        return worst / max(G.distance(first, last), 1)
                    }
                    return bend(a) < bend(b)
                }
                if let bendiest, split(bendiest) { continue attempt }
                return nil
            }
            let error = G.meanDistance(loop, toPolyline: vertices, closed: true) / diagonal
            return PolygonFit(vertices: vertices, error: error)
        }
    }

    /// Un sommet est un vrai coin si le tracé passe près de lui. Un virage
    /// arrondi (sommet d'une parabole, cercle découpé en hexagone) en reste
    /// loin, relativement à la longueur des côtés ; un coin dessiné vite,
    /// même un peu arrondi, non. Un coin aigu arrondi s'écarte davantage de
    /// son sommet : la tolérance grandit quand l'angle se referme.
    private static func isSharp(_ vertex: CGPoint, between previous: CGPoint, _ next: CGPoint, points: [CGPoint], diagonal: CGFloat) -> Bool {
        let gap = points.map { G.distance($0, vertex) }.min() ?? .infinity
        let a = G.sub(previous, vertex), b = G.sub(next, vertex)
        let sides = sqrt(G.norm(a) * G.norm(b))
        let opening = acos(min(max(G.dot(G.unit(a), G.unit(b)), -1), 1))
        return gap <= (sides * 0.07 + diagonal * 0.005 + 0.5) / max(sin(opening / 2), 0.2)
    }

    /// Droite d'un côté, si ses points (hors des coins) sont alignés.
    private static func straightLine(through edge: [CGPoint], window k: Int, diagonal: CGFloat) -> ShapeGeometry.Line? {
        guard edge.count >= 3, let first = edge.first, let last = edge.last else { return nil }
        let margin = min(max(k / 2, edge.count / 6), (edge.count - 2) / 2)
        let inner = Array(edge[margin...(edge.count - 1 - margin)])
        guard let line = G.fitLine(inner.count >= 2 ? inner : edge) else { return nil }
        let deviation = inner.map(line.distance).max() ?? 0
        return deviation <= G.distance(first, last) * 0.06 + diagonal * 0.012 ? line : nil
    }

    /// Forme fermée faite de segments et d'arcs (demi-cercle, secteur…).
    private static func closedComposite(_ loop: [CGPoint], corners: [Int], window k: Int, diagonal: CGFloat) -> (Shape, Outline)? {
        guard (1...6).contains(corners.count) else { return nil }
        let n = loop.count
        var pieces: [[CGPoint]] = []
        for i in corners.indices {
            let start = corners[i], end = corners[(i + 1) % corners.count]
            let span = corners.count == 1 ? n : (end - start + n) % n
            pieces.append((0...span).map { loop[(start + $0) % n] })
        }
        let kinds = pieces.map { classify($0, window: k, diagonal: diagonal) }
        // Au moins un segment droit : un cercle bancal n'est pas une suite d'arcs.
        guard kinds.allSatisfy({ $0 != .curve }), kinds.contains(where: \.isArc),
              kinds.contains(where: \.isLine) else { return nil }
        // De vrais arcs, pas deux côtés droits dont le coin a échappé.
        for kind in kinds {
            if case .arc(let sweep) = kind, abs(sweep) < .pi * 0.28 { return nil }
        }

        var vertices = corners.map { loop[$0] }
        for i in corners.indices {
            let before = (i + corners.count - 1) % corners.count
            if case .line(let a) = kinds[before], case .line(let b) = kinds[i], let v = a.intersection(with: b) {
                vertices[i] = v
            }
        }

        // Demi-cercle : un diamètre et un arc d'environ 180°.
        if kinds.count == 2, let lineIndex = kinds.firstIndex(where: { !$0.isArc }) {
            let arcIndex = 1 - lineIndex
            let p = vertices[lineIndex], q = vertices[arcIndex]
            if let circle = G.fitCircle(pieces[arcIndex], through: q, p) {
                let sweep = G.sweep(of: [q] + pieces[arcIndex] + [p], around: circle.center)
                if abs(abs(sweep) - .pi) < .pi / 7 {
                    return (.semicircle, semicircle(diameter: p, q, bulgingTowards: pieces[arcIndex][pieces[arcIndex].count / 2]))
                }
            }
        }

        var outline = Outline(start: vertices[0])
        for i in pieces.indices {
            let a = vertices[i], b = vertices[(i + 1) % vertices.count]
            if kinds[i].isArc, let arc = arc(pieces[i], from: a, to: b) {
                outline.append(curve: arc)
                outline.markCorner()
            } else {
                outline.line(to: b)
            }
        }
        return (.closedPath, outline)
    }

    private static func semicircle(diameter p: CGPoint, _ q: CGPoint, bulgingTowards side: CGPoint) -> Outline {
        let center = G.mul(G.add(p, q), 0.5)
        let angle = G.snappedAngle(G.angle(of: G.sub(q, p)), tolerance: .pi / 22)
        let radius = G.distance(p, q) / 2
        let a = G.sub(center, G.mul(G.direction(angle), radius))
        let b = G.add(center, G.mul(G.direction(angle), radius))
        let bulge: CGFloat = G.cross(G.sub(b, a), G.sub(side, a)) > 0 ? 1 : -1
        var outline = Outline(start: a)
        outline.append(curve: G.arcPoints(center: center, radius: radius, start: angle + .pi, sweep: -bulge * .pi))
        outline.markCorner()
        outline.line(to: a)
        return outline
    }

    // MARK: - Formes ouvertes

    private static func openShape(_ p: [CGPoint], nearby: [[CGPoint]], _ scale: Scale) -> (Shape, Outline)? {
        guard p.count >= 4 else { return nil }
        let diagonal = G.diagonal(p)
        guard diagonal >= 12 else { return nil }
        if let line = straightSegment(p) {
            return (.line, Outline.polygon([line.0, line.1], closed: false))
        }
        // Un arc ou le graphe d'une fonction d'un seul tenant, avant de
        // chercher des coins : le sommet serré d'une parabole n'est pas un angle.
        let k = scale.window
        // Un « > » au bout d'un trait voisin est une pointe de flèche, même
        // s'il ressemble à une cloche étroite.
        if let head = arrowhead(p, nearby: nearby) { return head }
        if let smooth = arcOrFunction(p, diagonal: diagonal, window: k) { return smooth }

        var p = p
        var corners = G.corners(p, cyclic: false, window: k)
        // Un crochet en bout de trait (pose ou levée du crayon) n'est pas un côté.
        let tiny = max(3, min(diagonal * 0.06, 10))
        if let last = corners.last, G.length(Array(p[last...])) < tiny {
            p.removeSubrange((last + 1)...)
            corners.removeLast()
        }
        if let first = corners.first, G.length(Array(p[...first])) < tiny {
            p.removeSubrange(..<first)
            corners = corners.dropFirst().map { $0 - first }
        }
        guard corners.count <= 8 else { return nil }
        let pieces = split(p, at: corners)
        let kinds = pieces.map { classify($0, window: k, diagonal: diagonal) }

        if let arrow = arrow(p, scale) { return arrow }
        if kinds.allSatisfy(\.isLine), pieces.count >= 2 {
            let groups = mergedCollinear(pieces)
            // Des sommets arrondis qu'une courbe lisse suit avec aussi peu de
            // morceaux : c'est une courbe (sinusoïde…), pas une ligne brisée.
            let smooth = groups.count >= 3
                ? smoothCurve(p, corners: [], closed: false, diagonal: diagonal, maxPieces: groups.count + (groups.count >= 4 ? 1 : 0)) : nil
            if smooth == nil, let polyline = polyline(groups, points: p, diagonal: diagonal) { return polyline }
        }

        let turning = G.totalTurning(p, step: k)
        guard turning < 4 * .pi else { return nil }
        let sharp = sharpCorners(p, corners: corners, window: k)
        if sharp.count == corners.count, pieces.count > 1, kinds.allSatisfy({ $0 != .curve }), !kinds.allSatisfy(\.isLine) {
            return (.path, openComposite(pieces, kinds: kinds))
        }
        guard diagonal >= 24, sharp.count <= 4,
              let outline = smoothCurve(p, corners: sharp, closed: false, diagonal: diagonal, maxPieces: 8)
        else { return nil }
        return (.curve, outline)
    }

    /// Extrémités d'un trait droit (alignées à 0°, 45°, 90°… si proches).
    private static func straightSegment(_ p: [CGPoint]) -> (CGPoint, CGPoint)? {
        guard let a = p.first, let b = p.last else { return nil }
        let chord = G.distance(a, b)
        guard chord > 8, var line = G.fitLine(p) else { return nil }
        let deviation = p.map(line.distance).max() ?? 0
        guard deviation < chord * 0.045 + 1.2 else { return nil }
        line.direction = G.direction(G.snappedAngle(G.angle(of: line.direction), tolerance: .pi / 36, step: .pi / 4))
        return (line.project(a), line.project(b))
    }

    private static func split(_ p: [CGPoint], at corners: [Int]) -> [[CGPoint]] {
        let bounds = [0] + corners + [p.count - 1]
        return zip(bounds, bounds.dropFirst()).map { Array(p[$0...$1]) }
    }

    enum PieceKind: Equatable {
        case line(ShapeGeometry.Line)
        case arc(CGFloat)
        case curve

        var isArc: Bool { if case .arc = self { true } else { false } }
        var isLine: Bool { if case .line = self { true } else { false } }

        static func == (lhs: PieceKind, rhs: PieceKind) -> Bool {
            switch (lhs, rhs) {
            case (.line, .line), (.arc, .arc), (.curve, .curve): true
            default: false
            }
        }
    }

    /// Un morceau entre deux coins : droit, arc de cercle, ou courbe libre.
    private static func classify(_ piece: [CGPoint], window k: Int, diagonal: CGFloat) -> PieceKind {
        if let line = straightLine(through: piece, window: k, diagonal: diagonal * 0.6) { return .line(line) }
        if let circle = G.fitCircle(piece), circle.radius < diagonal * 4 {
            let mean = meanDistance(piece) { circle.distance(to: $0) }
            let worst = piece.map { circle.distance(to: $0) }.max() ?? 0
            let sweep = G.sweep(of: piece, around: circle.center)
            if mean < diagonal * 0.014, worst < diagonal * 0.045, abs(sweep) > .pi / 8 { return .arc(sweep) }
        }
        return .curve
    }

    /// Arc de cercle passant exactement par a et b, du côté du tracé.
    private static func arc(_ piece: [CGPoint], from a: CGPoint, to b: CGPoint) -> [CGPoint]? {
        guard let circle = G.fitCircle(piece, through: a, b) else { return nil }
        let sweep = G.sweep(of: [a] + piece + [b], around: circle.center)
        return G.arcPoints(center: circle.center, radius: circle.radius, start: G.angle(of: G.sub(a, circle.center)), sweep: sweep)
    }

    /// Arc de cercle ou graphe de fonction (parabole, sinusoïde, puissance,
    /// exponentielle, logarithme, hyperbole ; y = f(x) ou x = f(y)) qui suit
    /// fidèlement tout le trait. Les modèles sont mis en concurrence : le plus
    /// fidèle l'emporte, un paramètre de plus devant se payer d'un meilleur
    /// ajustement ; l'arc, le plus courant, est un peu favorisé.
    private static func arcOrFunction(_ p: [CGPoint], diagonal: CGFloat, window k: Int) -> (Shape, Outline)? {
        guard let a = p.first else { return nil }
        var arc: (circle: ShapeGeometry.Circle, sweep: CGFloat, mean: CGFloat)?
        if let circle = G.fitCircle(p), circle.radius < diagonal * 3 {
            let sweep = G.sweep(of: p, around: circle.center)
            let mean = meanDistance(p) { circle.distance(to: $0) }
            let worst = p.map { circle.distance(to: $0) }.max() ?? 0
            if mean < diagonal * 0.015, worst < diagonal * 0.045, abs(sweep) > .pi / 7 { arc = (circle, sweep, mean) }
        }
        let cornered = !sharpCorners(p, corners: G.corners(p, cyclic: false, window: k), window: k).isEmpty
        // Par famille, le plus fidèle (ou sa version aux valeurs rondes),
        // s'il est vraisemblable.
        // Ondulations et cloches ont des sommets serrés mais arrondis : au
        // lieu du test des coins, on vérifie que ce n'est pas une ligne brisée
        // (zigzag, chevron « < »).
        var zigzag: Bool?
        var polylineError: CGFloat??
        let fits = FunctionFitter.bestPerFamily(FunctionFitter.fits(p)) { fit in
            if fit.curve.isOscillating {
                guard isPlausible(fit, diagonal: diagonal, cornered: false) else { return false }
                if zigzag == nil { zigzag = isZigzag(p, window: k, diagonal: diagonal) }
                return zigzag == false
            }
            if fit.curve.family == .gaussian {
                // Une cloche étroite et un « Λ » se ressemblent : la cloche doit
                // suivre le trait mieux que la ligne brisée.
                guard isPlausible(fit, diagonal: diagonal, cornered: false) else { return false }
                if polylineError == nil { polylineError = .some(zigzagError(p, window: k, diagonal: diagonal)) }
                guard let error = polylineError ?? nil else { return true }
                return fit.mean < error
            }
            return isPlausible(fit, diagonal: diagonal, cornered: cornered)
        }
        // Le plus fidèle, un paramètre de plus devant se payer.
        func score(_ fit: FunctionFitter.Fit) -> CGFloat {
            var score = fit.mean * (1 + 0.12 * CGFloat(fit.freedom - 3))
            // Une seule bosse de sinusoïde ressemble à une cloche : à fidélité
            // égale, la gaussienne l'emporte.
            let curve = fit.curve
            if curve.family == .sinusoid, abs(curve.end - curve.start) * curve.rate / (2 * .pi) < 1.25 { score *= 1.15 }
            return score
        }
        let best = fits.min { score($0) < score($1) }.map { (fit: $0, score: score($0)) }
        // L'arc, plus simple, est favorisé si la fonction a une courbure
        // presque constante ; pas si elle varie nettement (exponentielle…).
        var arcBonus: CGFloat = 1.15
        if let best, best.fit.curve.family != .sinusoid {
            let radii = best.fit.curve.radii
            if radii.max > radii.min * 2.5 { arcBonus = 1.05 }
        }
        if let arc, arc.mean <= (best?.score ?? .infinity) * arcBonus {
            let start = G.angle(of: G.sub(a, arc.circle.center))
            let points = G.arcPoints(center: arc.circle.center, radius: arc.circle.radius, start: start, sweep: arc.sweep)
            return (.arc, Outline.curve(points))
        }
        if let best, let outline = Outline.graph(best.fit.curve) {
            return (Shape(best.fit.curve), outline)
        }
        return nil
    }

    /// Ligne brisée à coins vifs (zigzag, chevron) : une sinusoïde la
    /// suivrait, mais ses sommets arrondis trahiraient le dessin.
    private static func isZigzag(_ p: [CGPoint], window k: Int, diagonal: CGFloat) -> Bool {
        guard let error = zigzagError(p, window: k, diagonal: diagonal) else { return false }
        _ = error
        let groups = zigzagGroups(p, window: k, diagonal: diagonal) ?? []
        // Des sommets arrondis qu'une courbe lisse suit avec aussi peu de
        // morceaux : c'est une courbe (comme dans `openShape`).
        return groups.count < 3
            || smoothCurve(p, corners: [], closed: false, diagonal: diagonal, maxPieces: groups.count + (groups.count >= 4 ? 1 : 0)) == nil
    }

    /// Les côtés droits du trait, s'il est une ligne brisée à coins vifs.
    private static func zigzagGroups(_ p: [CGPoint], window k: Int, diagonal: CGFloat) -> [[CGPoint]]? {
        let corners = G.corners(p, cyclic: false, window: k)
        guard !corners.isEmpty, corners.count <= 16 else { return nil }
        let pieces = split(p, at: corners)
        guard pieces.allSatisfy({ classify($0, window: k, diagonal: diagonal).isLine }) else { return nil }
        let groups = mergedCollinear(pieces)
        return groups.count >= 2 ? groups : nil
    }

    /// Écart moyen (points) du trait à la ligne brisée qu'il serait, ou nil
    /// s'il n'en est pas une.
    private static func zigzagError(_ p: [CGPoint], window k: Int, diagonal: CGFloat) -> CGFloat? {
        guard let groups = zigzagGroups(p, window: k, diagonal: diagonal),
              let (_, outline) = polyline(groups, points: p, diagonal: diagonal) else { return nil }
        let vertices = outline.corners.sorted().map { outline.points[$0] }
        return G.meanDistance(p, toPolyline: vertices, closed: false)
    }

    /// Le graphe suit-il le trait d'assez près pour le remplacer ?
    private static func isPlausible(_ fit: FunctionFitter.Fit, diagonal: CGFloat, cornered: Bool) -> Bool {
        let curve = fit.curve
        guard fit.mean < diagonal * 0.014, fit.worst < diagonal * 0.045 else { return false }
        // Un trait à angles vifs est une ligne brisée, sauf le sommet serré
        // d'une parabole.
        let parabola = curve.family == .power && curve.rate == 2 && curve.start * curve.end < 0
        if cornered && !parabola { return false }
        // Un virage très serré est un coin (un « L » n'est pas une hyperbole).
        if !parabola, !curve.isOscillating, curve.family != .gaussian, curve.radii.min < diagonal * 0.06 { return false }
        if curve.isOscillating {
            // Au moins trois quarts de période (une pour l'oscillation
            // amortie), et des ondulations nettes. Une longueur d'onde d'au
            // moins ~1 cm : en dessous, c'est de l'écriture.
            let periods = abs(curve.end - curve.start) * curve.rate / (2 * .pi)
            let wavelength = 2 * .pi / curve.rate * Double(curve.unit)
            // Hauteur crête à crête moyenne (l'enveloppe change le long du tracé).
            let envelope = curve.family == .damped
                ? (exp(-curve.damping * curve.start) + exp(-curve.damping * curve.end)) / 2 : 1
            let height = 2 * CGFloat(abs(curve.amplitude) * envelope) * curve.unit
            if curve.family == .damped, periods < 1 { return false }
            return periods >= 0.75 && wavelength >= 36 && height >= max(8, diagonal * 0.04)
                && fit.mean < height * 0.11 && fit.worst < height * 0.35
        }
        return true
    }

    /// Morceaux droits regroupés quand deux voisins sont presque alignés.
    private static func mergedCollinear(_ pieces: [[CGPoint]]) -> [[CGPoint]] {
        var groups = pieces
        while groups.count > 1 {
            let lines = groups.compactMap { G.fitLine($0) }
            guard lines.count == groups.count else { break }
            var weakest: (index: Int, angle: CGFloat)?
            for i in 1..<lines.count {
                let turn = acos(min(max(G.dot(lines[i - 1].direction, lines[i].direction), -1), 1))
                if turn < weakest?.angle ?? .infinity { weakest = (i, turn) }
            }
            guard let weakest, weakest.angle < .pi / 9 else { break }
            groups[weakest.index - 1] += groups[weakest.index].dropFirst()
            groups.remove(at: weakest.index)
        }
        return groups
    }

    /// Ligne brisée : côtés droits, sommets aux intersections, directions
    /// alignées sur 0°, 45°, 90°… si proches. Nil si un sommet n'est pas un
    /// vrai coin (virage arrondi).
    private static func polyline(_ groups: [[CGPoint]], points: [CGPoint], diagonal: CGFloat) -> (Shape, Outline)? {
        var lines = groups.compactMap { G.fitLine($0) }
        guard lines.count == groups.count, let start = groups.first?.first, let end = groups.last?.last else { return nil }
        var vertices = [lines[0].project(start)]
        for i in 1..<max(lines.count, 1) {
            guard let vertex = lines[i - 1].intersection(with: lines[i]) else { return nil }
            vertices.append(vertex)
        }
        vertices.append(lines[lines.count - 1].project(end))
        for i in vertices.indices.dropFirst().dropLast() {
            guard isSharp(vertices[i], between: vertices[i - 1], vertices[i + 1], points: points, diagonal: diagonal) else { return nil }
        }
        // Alignement sur les axes, puis sommets recalculés.
        for i in lines.indices {
            let angle = G.snappedAngle(G.angle(of: lines[i].direction), tolerance: .pi / 30, step: .pi / 4)
            lines[i].direction = G.direction(angle)
        }
        vertices = [lines[0].project(start)]
        for i in 1..<max(lines.count, 1) {
            guard let vertex = lines[i - 1].intersection(with: lines[i]) else { return nil }
            vertices.append(vertex)
        }
        vertices.append(lines[lines.count - 1].project(end))
        return (lines.count == 1 ? .line : .polyline, Outline.polygon(vertices, closed: false))
    }

    /// Coins francs : le virage se fait d'un coup (aussi net sur ±k/3 points
    /// que sur ±k), là où une courbe tourne progressivement.
    private static func sharpCorners(_ p: [CGPoint], corners: [Int], window k: Int, cyclic: Bool = false) -> [Int] {
        let fine = max(1, k / 3), n = p.count
        func at(_ i: Int) -> CGPoint { p[((i % n) + n) % n] }
        return corners.filter { c in
            let reach = cyclic ? k : min(k, c, n - 1 - c)
            guard reach > fine else { return false }
            let wide = G.turnAngle(at(c - reach), p[c], at(c + reach))
            let tight = G.turnAngle(at(c - fine), p[c], at(c + fine))
            return wide > .pi / 4 && tight > wide * 0.7
        }
    }

    /// Segments et arcs entre les coins d'un trait ouvert.
    private static func openComposite(_ pieces: [[CGPoint]], kinds: [PieceKind]) -> Outline {
        var vertices = pieces.map { $0[0] } + [pieces[pieces.count - 1].last ?? .zero]
        for i in 1..<pieces.count {
            if case .line(let a) = kinds[i - 1], case .line(let b) = kinds[i], let v = a.intersection(with: b) {
                vertices[i] = v
            }
        }
        if case .line(let first) = kinds[0] { vertices[0] = first.project(vertices[0]) }
        if case .line(let last) = kinds[kinds.count - 1] { vertices[vertices.count - 1] = last.project(vertices[vertices.count - 1]) }
        var outline = Outline(start: vertices[0])
        for i in pieces.indices {
            if kinds[i].isArc, let arc = arc(pieces[i], from: vertices[i], to: vertices[i + 1]) {
                outline.append(curve: arc)
                outline.markCorner()
            } else {
                outline.line(to: vertices[i + 1])
            }
        }
        return outline
    }

    /// Courbe lissée (cubiques de Bézier) qui garde les coins francs.
    private static func smoothCurve(_ p: [CGPoint], corners: [Int], closed: Bool, diagonal: CGFloat, maxPieces: Int) -> Outline? {
        let tolerance = min(max(diagonal * 0.022, 1.5), 9)
        var runs: [[CGPoint]] = []
        if closed && corners.isEmpty {
            let n = p.count, look = max(2, n / 40)
            let tangent = G.unit(G.sub(p[look], p[n - look]))
            let cubics = G.fitCubics(p + [p[0]], tolerance: tolerance, startTangent: tangent, endTangent: G.mul(tangent, -1))
            guard cubics.count <= maxPieces else { return nil }
            return Outline.curve(cubics.flatMap { Array($0.sampled.dropLast()) } + [p[0]])
        } else if closed {
            let rotated = Array(p[corners[0]...]) + Array(p[..<corners[0]]) + [p[corners[0]]]
            let shifted = corners.map { $0 - corners[0] } + [p.count]
            runs = zip(shifted, shifted.dropFirst()).map { Array(rotated[$0...$1]) }
        } else {
            runs = split(p, at: corners)
        }
        var cubicCount = 0
        guard let start = runs.first?.first else { return nil }
        var outline = Outline(start: start)
        for run in runs {
            let cubics = G.fitCubics(run, tolerance: tolerance)
            cubicCount += cubics.count
            for cubic in cubics { outline.append(curve: cubic.sampled) }
            outline.markCorner()
        }
        return cubicCount <= maxPieces ? outline : nil
    }

    // MARK: - Flèches

    /// Flèche d'un seul trait : la tige (droite ou courbe), puis une branche
    /// de la pointe, retour à la pointe, et l'autre branche. La pointe est
    /// cherchée sans se fier aux coins : un aller-retour (branche 1) qui
    /// revient près de son départ, suivi d'un trait droit (branche 2).
    private static func arrow(_ p: [CGPoint], _ scale: Scale) -> (Shape, Outline)? {
        let n = p.count
        guard n >= 12 else { return nil }
        var cumulative: [CGFloat] = [0]
        for i in 1..<n { cumulative.append(cumulative[i - 1] + G.distance(p[i - 1], p[i])) }
        var best: (tip: Int, back: Int, barb: Int, end: Int, score: CGFloat)?
        for j in stride(from: n - 3, through: n / 3, by: -1) {
            // Branche 2 : de j à son bout (le point le plus éloigné, un crochet
            // final ne compte pas), droite.
            var end = n - 1, l2: CGFloat = 0
            for m in j..<n where G.distance(p[m], p[j]) > l2 { end = m; l2 = G.distance(p[m], p[j]) }
            guard l2 > 3, cumulative[end] - cumulative[j] < l2 * 1.25 + 2,
                  cumulative[n - 1] - cumulative[end] < max(l2 * 0.3, 4) else { continue }
            for i in stride(from: j - 3, through: n / 4, by: -1) {
                let gap = G.distance(p[i], p[j])
                guard gap < l2 * 0.5 + 3 else { continue }
                // Branche 1 : aller-retour de i à j.
                var far = i, l1: CGFloat = 0
                for m in i...j where G.distance(p[m], p[i]) > l1 { far = m; l1 = G.distance(p[m], p[i]) }
                guard l1 > max(3, gap * 2), cumulative[j] - cumulative[i] < l1 * 2.5 + 3,
                      cumulative[i] > max(l1, l2) * 1.4, max(l1, l2) / min(l1, l2) < 3 else { continue }
                let score = gap / min(l1, l2)
                if score < best?.score ?? .infinity { best = (i, j, far, end, score) }
            }
        }
        guard let best else { return nil }
        let tip = p[best.tip], barbEnd1 = p[best.barb], tip2 = p[best.back], barbEnd2 = p[best.end]
        let shaftPoints = Array(p[...best.tip])
        let barb1 = G.sub(barbEnd1, tip), barb2 = G.sub(barbEnd2, tip2)

        // La tige, redessinée pour elle-même.
        let shaft: (Shape, Outline)?
        if let segment = straightSegment(shaftPoints) {
            shaft = (.line, Outline.polygon([segment.0, segment.1], closed: false))
        } else {
            shaft = openShape(shaftPoints, nearby: [], scale)
        }
        guard let (_, shaftOutline) = shaft, shaftOutline.points.count >= 2 else { return nil }
        let end = shaftOutline.points[shaftOutline.points.count - 1]
        let back = backwardDirection(of: shaftOutline.points)
        guard let head = arrowheadBarbs(tip: end, back: back, barbs: [barb1, barb2]) else { return nil }
        var outline = shaftOutline
        outline.line(to: head.0)
        outline.line(to: end)
        outline.line(to: head.1)
        return (.arrow, outline)
    }

    /// Flèche « aller-retour » : un trait (droit ou courbe), puis un petit
    /// retour en arrière sur lui-même. La pointe se place au demi-tour ; plus
    /// le retour est long, plus elle est grande.
    private static func retracedArrow(_ p: [CGPoint], _ scale: Scale) -> (Shape, Outline)? {
        let n = p.count
        guard n >= 12 else { return nil }
        var cumulative: [CGFloat] = [0]
        for i in 1..<n { cumulative.append(cumulative[i - 1] + G.distance(p[i - 1], p[i])) }
        let total = cumulative[n - 1]

        // Le demi-tour : dans la seconde moitié, le virage le plus franc,
        // mesuré à ~14 pt de part et d'autre. La main ne repasse pas
        // exactement sur l'aller : vu de près, c'est un U étroit.
        func index(from i: Int, distance: CGFloat, step: Int) -> Int {
            var j = i
            while j + step >= 0, j + step < n, abs(cumulative[j] - cumulative[i]) < distance { j += step }
            return j
        }
        var turn: (index: Int, angle: CGFloat)?
        for r in (n / 2)..<n where total - cumulative[r] >= 8 && cumulative[r] >= 30 {
            let before = index(from: r, distance: 14, step: -1)
            let after = index(from: r, distance: min(14, total - cumulative[r] - 2), step: 1)
            guard before < r, after > r else { continue }
            let angle = G.turnAngle(p[before], p[r], p[after])
            if angle > turn?.angle ?? 0 { turn = (r, angle) }
        }
        guard let turn, turn.angle > .pi * 0.75 else { return nil }
        let r = turn.index
        let shaftLength = cumulative[r], tailLength = total - cumulative[r]
        guard shaftLength >= 30, tailLength >= 8, tailLength <= shaftLength * 0.5 else { return nil }
        // Un vrai retour (pas un gribouillis), qui longe le trait de l'aller.
        guard G.distance(p[r], p[n - 1]) > tailLength * 0.6 else { return nil }
        var k = r
        while k > 0 && cumulative[r] - cumulative[k] < tailLength * 1.5 + 10 { k -= 1 }
        let section = Array(p[k...r])
        // La main ne repasse pas exactement : l'écart toléré grandit avec le
        // retour, et quelques points peuvent s'écarter davantage.
        let tolerance = max(6, min(18, tailLength * 0.45))
        var near = 0, checked = 0
        for i in r..<n where cumulative[i] - cumulative[r] <= tailLength - 4 {
            let d = zip(section, section.dropFirst()).map { G.distanceToSegment(p[i], $0, $1) }.min() ?? .infinity
            guard d < tolerance * 1.6 else { return nil }
            checked += 1
            if d < tolerance { near += 1 }
        }
        guard CGFloat(near) >= CGFloat(checked) * 0.8 else { return nil }

        // La tige, redessinée pour elle-même (droite, arc, courbe…).
        let shaftPoints = dehooked(Array(p[...r]), scale)
        let shaft: Outline?
        if let segment = straightSegment(shaftPoints) {
            shaft = Outline.polygon([segment.0, segment.1], closed: false)
        } else {
            shaft = openShape(shaftPoints, nearby: [], scale)?.1
        }
        guard var outline = shaft, outline.points.count >= 2 else { return nil }
        outline.function = nil
        let tip = outline.points[outline.points.count - 1]
        let base = G.angle(of: backwardDirection(of: outline.points))
        let length = min(max(tailLength, 10), 60, shaftLength * 0.4)
        let spread: CGFloat = .pi / 6
        outline.line(to: G.add(tip, G.mul(G.direction(base + spread), length)))
        outline.line(to: tip)
        outline.line(to: G.add(tip, G.mul(G.direction(base - spread), length)))
        return (.arrow, outline)
    }

    /// Pointe de flèche « > » tracée à part, au bout d'un trait existant.
    private static func arrowhead(_ p: [CGPoint], nearby: [[CGPoint]]) -> (Shape, Outline)? {
        // Le « > » : ses deux bouts, et le point le plus éloigné de la corde.
        guard !nearby.isEmpty, let barbEnd1 = p.first, let barbEnd2 = p.last,
              let apexIndex = p.indices.max(by: {
                  G.distanceToSegment(p[$0], barbEnd1, barbEnd2) < G.distanceToSegment(p[$1], barbEnd1, barbEnd2)
              }), apexIndex > 0, apexIndex < p.count - 1 else { return nil }
        let apex = p[apexIndex]
        // Deux branches droites.
        for (leg, a, b) in [(p[...apexIndex], barbEnd1, apex), (p[apexIndex...], apex, barbEnd2)] {
            let worst = leg.map { G.distanceToSegment($0, a, b) }.max() ?? 0
            guard worst < G.distance(a, b) * 0.15 + 1 else { return nil }
        }
        let barb1 = G.sub(barbEnd1, apex), barb2 = G.sub(barbEnd2, apex)
        let l1 = G.norm(barb1), l2 = G.norm(barb2)
        guard l1 > 3, l2 > 3, max(l1, l2) / min(l1, l2) < 2.5 else { return nil }
        let opening = acos(min(max(G.dot(G.unit(barb1), G.unit(barb2)), -1), 1))
        guard opening > .pi / 7, opening < .pi * 0.72 else { return nil }
        let bisector = G.unit(G.add(G.unit(barb1), G.unit(barb2)))

        var best: (tip: CGPoint, back: CGPoint, distance: CGFloat)?
        for other in nearby where other.count >= 2 {
            for points in [other, other.reversed()] {
                guard let end = points.last else { continue }
                let d = G.distance(end, apex)
                guard d < max(10, (l1 + l2) / 2 * 0.6), d < best?.distance ?? .infinity else { continue }
                let back = backwardDirection(of: points)
                guard G.dot(back, bisector) > cos(.pi / 4.5) else { continue }
                best = (end, back, d)
            }
        }
        guard let best, let head = arrowheadBarbs(tip: best.tip, back: best.back, barbs: [barb1, barb2]) else { return nil }
        var outline = Outline(start: head.0)
        outline.line(to: best.tip)
        outline.line(to: head.1)
        return (.arrowhead, outline)
    }

    /// Direction qui repart de l'extrémité d'un trait vers son intérieur.
    private static func backwardDirection(of points: [CGPoint]) -> CGPoint {
        guard let end = points.last else { return .zero }
        let reach = min(G.length(points) * 0.15, 30)
        var travelled: CGFloat = 0
        var previous = end
        for p in points.reversed().dropFirst() {
            travelled += G.distance(previous, p)
            previous = p
            if travelled >= reach { break }
        }
        return G.unit(G.sub(previous, end))
    }

    /// Branches symétriques de la pointe, de part et d'autre de la tige.
    private static func arrowheadBarbs(tip: CGPoint, back: CGPoint, barbs: [CGPoint]) -> (CGPoint, CGPoint)? {
        let angles = barbs.map { barb in
            G.wrapped(G.angle(of: barb) - G.angle(of: back))
        }
        // Une branche de chaque côté, inclinées de 8° à 75° sur la tige.
        guard angles[0] * angles[1] < 0,
              angles.allSatisfy({ abs($0) > .pi / 22 && abs($0) < .pi * 0.42 }) else { return nil }
        let spread = min(max((abs(angles[0]) + abs(angles[1])) / 2, .pi / 12), .pi / 3)
        let length = (G.norm(barbs[0]) + G.norm(barbs[1])) / 2
        let base = G.angle(of: back)
        let sign: CGFloat = angles[0] > 0 ? 1 : -1
        return (
            G.add(tip, G.mul(G.direction(base + sign * spread), length)),
            G.add(tip, G.mul(G.direction(base - sign * spread), length))
        )
    }

    // MARK: - Construction du trait

    private static func meanDistance(_ points: [CGPoint], _ distance: (CGPoint) -> CGFloat) -> CGFloat {
        points.isEmpty ? .infinity : points.reduce(0) { $0 + distance($1) } / CGFloat(points.count)
    }

    /// Trait PencilKit le long du contour, avec l'encre, l'épaisseur et
    /// l'opacité du trait d'origine. PencilKit lisse ses points en B-spline :
    /// chaque angle vif est répété trois fois pour rester net.
    private static func makeStroke(like stroke: PKStroke, along outline: Outline) -> PKStroke {
        let scale = max(hypot(stroke.transform.a, stroke.transform.b), 0.01)
        let points = strokePoints(like: stroke, along: outline, sizeScale: scale)
        let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
        return PKStroke(ink: stroke.ink, path: path)
    }

    private static func strokePoints(like stroke: PKStroke, along outline: Outline, sizeScale: CGFloat) -> [PKStrokePoint] {
        let originals = Array(stroke.path)
        func median(_ values: [CGFloat]) -> CGFloat {
            let sorted = values.sorted()
            return sorted.isEmpty ? 1 : sorted[sorted.count / 2]
        }
        let size = CGSize(
            width: median(originals.map(\.size.width)) * sizeScale,
            height: median(originals.map(\.size.height)) * sizeScale
        )
        let opacity = median(originals.map(\.opacity))
        let force = median(originals.map(\.force))
        let reference = originals.first
        var locations: [CGPoint] = []
        for (index, point) in outline.points.enumerated() {
            let copies = outline.corners.contains(index) ? 3 : 1
            locations.append(contentsOf: repeatElement(point, count: copies))
        }
        return locations.enumerated().map { index, location in
            PKStrokePoint(
                location: location, timeOffset: Double(index) * 0.004, size: size,
                opacity: opacity, force: force,
                azimuth: reference?.azimuth ?? 0, altitude: reference?.altitude ?? .pi / 2
            )
        }
    }
}
