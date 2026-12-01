import Foundation

/// Expression d'une fonction d'une variable, tapée comme on l'écrit :
/// « 2sin(x) + x/3 », « 1,5 e^(−x²/2) », « √(x+1) », « |x| − 2 », « 3x(x−1) ».
///
/// Multiplication implicite (2x, 3sin x, x(x+1)), virgule décimale, x ou t
/// comme variable, π et e, fonctions usuelles. Le texte est relu en arbre,
/// évalué, et réécrit proprement (`description`).
nonisolated indirect enum MathExpression: Equatable, Sendable, CustomStringConvertible {
    case number(Double)
    case variable
    case negate(MathExpression)
    case binary(Operator, MathExpression, MathExpression)
    case function(Function, MathExpression)

    enum Operator: Character, Sendable {
        case add = "+", subtract = "−", multiply = "·", divide = "/", power = "^"

        var precedence: Int {
            switch self {
            case .add, .subtract: 1
            case .multiply, .divide: 2
            case .power: 3
            }
        }
    }

    enum Function: String, CaseIterable, Sendable {
        case sin, cos, tan, asin, acos, atan, sinh, cosh, tanh, exp, ln, log, sqrt, abs

        func callAsFunction(_ x: Double) -> Double {
            switch self {
            case .sin: Foundation.sin(x)
            case .cos: Foundation.cos(x)
            case .tan: Foundation.tan(x)
            case .asin: Foundation.asin(x)
            case .acos: Foundation.acos(x)
            case .atan: Foundation.atan(x)
            case .sinh: Foundation.sinh(x)
            case .cosh: Foundation.cosh(x)
            case .tanh: Foundation.tanh(x)
            case .exp: Foundation.exp(x)
            case .ln: Foundation.log(x)
            case .log: Foundation.log10(x)
            case .sqrt: Foundation.sqrt(x)
            case .abs: Swift.abs(x)
            }
        }
    }

    // MARK: - Évaluation

    func evaluate(_ x: Double) -> Double {
        switch self {
        case .number(let value): value
        case .variable: x
        case .negate(let e): -e.evaluate(x)
        case .function(let f, let e): f(e.evaluate(x))
        case .binary(let op, let l, let r):
            switch op {
            case .add: l.evaluate(x) + r.evaluate(x)
            case .subtract: l.evaluate(x) - r.evaluate(x)
            case .multiply: l.evaluate(x) * r.evaluate(x)
            case .divide: l.evaluate(x) / r.evaluate(x)
            case .power: Self.power(l.evaluate(x), r.evaluate(x))
            }
        }
    }

    /// Puissance réelle ; une base négative accepte un exposant entier ou
    /// l'inverse d'un entier impair (racine cubique de −8 = −2).
    private static func power(_ base: Double, _ exponent: Double) -> Double {
        guard base < 0 else { return pow(base, exponent) }
        if exponent == exponent.rounded() { return pow(base, exponent) }
        let inverse = 1 / exponent
        if abs(inverse - inverse.rounded()) < 1e-9, Int(inverse.rounded()) % 2 != 0 {
            return -pow(-base, exponent)
        }
        return .nan
    }

    /// L'expression où la variable est remplacée par `replacement`.
    func substituting(_ replacement: MathExpression) -> MathExpression {
        switch self {
        case .number: self
        case .variable: replacement
        case .negate(let e): .negate(e.substituting(replacement))
        case .function(let f, let e): .function(f, e.substituting(replacement))
        case .binary(let op, let l, let r): .binary(op, l.substituting(replacement), r.substituting(replacement))
        }
    }

    /// sv·f(u / su) : la même courbe étirée de su en abscisse et sv en ordonnée.
    func stretched(horizontally su: Double, vertically sv: Double) -> MathExpression {
        var e = self
        if abs(su - 1) > 1e-9 { e = e.substituting(.binary(.divide, .variable, .number(su))) }
        if abs(sv - 1) > 1e-9 { e = .binary(.multiply, .number(sv), e) }
        return e
    }

    // MARK: - Écriture

    var description: String { text(variable: "x") }

    /// Écriture lisible : « 2 sin(x) + x/3 », « 1,5 e^(−x²) ».
    func text(variable: String) -> String {
        render(variable, parentPrecedence: 0, rightOperand: false, precise: false)
    }

    /// Écriture sans arrondi, relue telle quelle par `parse` (enregistrement).
    var preciseText: String {
        render("x", parentPrecedence: 0, rightOperand: false, precise: true)
    }

    private func render(_ v: String, parentPrecedence: Int, rightOperand: Bool, precise: Bool) -> String {
        switch self {
        case .number(let value):
            if value == .pi { return "π" }
            if value == M_E { return "e" }
            let text = MathExpression.format(value, precise: precise)
            return value < 0 && (rightOperand || parentPrecedence >= 3) ? "(\(text))" : text
        case .variable:
            return v
        case .negate(let e):
            // « −x²/2 » se lit bien ; « a − (−x) » et « (−x)² » gardent leurs parenthèses.
            let inner = "−" + e.render(v, parentPrecedence: 2, rightOperand: false, precise: precise)
            return rightOperand || parentPrecedence >= 3 ? "(\(inner))" : inner
        case .function(let f, let e):
            let arg = e.render(v, parentPrecedence: 0, rightOperand: false, precise: precise)
            switch f {
            case .sqrt: return "√(\(arg))"
            case .abs: return "|\(arg)|"
            case .exp: return "e^(\(arg))"
            default: return "\(f.rawValue)(\(arg))"
            }
        case .binary(let op, let l, let r):
            let p = op.precedence
            let left = l.render(v, parentPrecedence: op == .power ? p + 1 : p, rightOperand: false, precise: precise)
            // À droite, une soustraction ou division demande des parenthèses au même niveau.
            let right = r.render(v, parentPrecedence: op == .power ? p : (op == .subtract || op == .divide ? p + 1 : p),
                                 rightOperand: op != .power, precise: precise)
            var text: String
            switch op {
            case .add: text = "\(left) + \(right)"
            case .subtract: text = "\(left) − \(right)"
            case .divide: text = "\(left)/\(right)"
            case .power: text = MathExpression.superscript(right).map { left + $0 } ?? "\(left)^\(right)"
            case .multiply:
                // « 2x », « 2πx », « x(x − 1) », « 3 sin(x) », mais « x·2 ».
                if r.startsWithNumber {
                    text = "\(left)·\(right)"
                } else if r.startsWithFunction {
                    text = "\(left) \(right)"
                } else {
                    text = left + right
                }
            }
            let needs = p < parentPrecedence
            if needs { text = "(\(text))" }
            return text
        }
    }

    /// Commence par une fonction ou par e^ (« 3 sin(x) », « 1,5 e^(−x) »).
    private var startsWithFunction: Bool {
        switch self {
        case .function: true
        case .binary(.power, .number(let base), _): base == M_E
        case .binary(_, let l, _): l.startsWithFunction
        default: false
        }
    }

    /// Commence par un nombre écrit en chiffres (π et e n'en sont pas).
    private var startsWithNumber: Bool {
        switch self {
        case .number(let value): value != .pi && value != M_E
        case .binary(_, let l, _): l.startsWithNumber
        default: false
        }
    }

    static func format(_ value: Double, precise: Bool = false) -> String {
        if value == value.rounded(), abs(value) < 1e9 { return String(Int(value)).replacingOccurrences(of: "-", with: "−") }
        var text = String(format: precise ? "%.17g" : "%.4g", value)
        if text.contains("e") { text = String(format: precise ? "%.17f" : "%.4f", value) }
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text.replacingOccurrences(of: ".", with: ",").replacingOccurrences(of: "-", with: "−")
    }

    private static func superscript(_ text: String) -> String? {
        let map: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "−": "⁻"]
        guard !text.isEmpty, text.count <= 3 else { return nil }
        let mapped = text.compactMap { map[$0] }
        return mapped.count == text.count ? String(mapped) : nil
    }

    // MARK: - Lecture

    struct ParseError: Error, Equatable, Sendable {
        var message: String
    }

    /// Lit « y = … », « f(x) = … » ou directement « … ».
    static func parse(_ input: String) throws(ParseError) -> MathExpression {
        var text = input
        if let equal = text.lastIndex(of: "=") { text = String(text[text.index(after: equal)...]) }
        var parser = Parser(tokens: try tokenize(text))
        let expression = try parser.expression()
        guard parser.isAtEnd else { throw ParseError(message: "Caractère inattendu : « \(parser.current?.text ?? "") »") }
        return expression
    }

    private enum Token: Equatable {
        case number(Double), variable, constant(Double), function(Function)
        case symbol(Character)

        var text: String {
            switch self {
            case .number(let v): MathExpression.format(v)
            case .variable: "x"
            case .constant(let v): v == .pi ? "π" : "e"
            case .function(let f): f.rawValue
            case .symbol(let c): String(c)
            }
        }
    }

    private static func tokenize(_ input: String) throws(ParseError) -> [Token] {
        let normalized = input
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "·", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "**", with: "^")
        let superscripts: [Character: Character] = ["⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9"]
        var tokens: [Token] = []
        let chars = Array(normalized.lowercased())
        var i = 0
        let names = (Function.allCases.map(\.rawValue) + ["racine", "pi", "π", "x", "t", "e"]).sorted { $0.count > $1.count }
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            // (Pas `isNumber` : « ² » en est un pour Swift.)
            func isDigit(_ c: Character) -> Bool { ("0"..."9").contains(c) || c == "." || c == "," }
            if isDigit(c) {
                var j = i
                var literal = ""
                while j < chars.count, isDigit(chars[j]) {
                    literal.append(chars[j] == "," ? "." : chars[j])
                    j += 1
                }
                guard let value = Double(literal) else { throw ParseError(message: "Nombre illisible : « \(literal) »") }
                tokens.append(.number(value))
                i = j
                continue
            }
            if let digit = superscripts[c] {
                // x² → x^2 (exposant en chiffres en exposant).
                var exponent = String(digit)
                var j = i + 1
                while j < chars.count, let d = superscripts[chars[j]] { exponent.append(d); j += 1 }
                tokens.append(.symbol("^"))
                tokens.append(.number(Double(exponent) ?? 1))
                i = j
                continue
            }
            if c == "√" { tokens.append(.function(.sqrt)); i += 1; continue }
            if "+-*/^()|".contains(c) { tokens.append(.symbol(c)); i += 1; continue }
            if c.isLetter {
                // Le plus long nom connu : « sinx » = sin x, « 2pix » = 2 π x.
                let rest = String(chars[i...])
                guard let name = names.first(where: { rest.hasPrefix($0) }) else {
                    throw ParseError(message: "Inconnu : « \(String(chars[i...].prefix { $0.isLetter }))»")
                }
                switch name {
                case "x", "t": tokens.append(.variable)
                case "pi", "π": tokens.append(.constant(.pi))
                case "e": tokens.append(.constant(M_E))
                case "racine": tokens.append(.function(.sqrt))
                default: tokens.append(.function(Function(rawValue: name)!))
                }
                i += name.count
                continue
            }
            throw ParseError(message: "Caractère inattendu : « \(c) »")
        }
        return tokens
    }

    private struct Parser {
        let tokens: [MathExpression.Token]
        var index = 0
        /// Profondeur des valeurs absolues ouvertes (« | » ferme alors).
        var absDepth = 0

        var isAtEnd: Bool { index >= tokens.count }
        var current: MathExpression.Token? { isAtEnd ? nil : tokens[index] }

        mutating func expression() throws(ParseError) -> MathExpression {
            var left = try term()
            while case .symbol(let c)? = current, c == "+" || c == "-" {
                index += 1
                let right = try term()
                left = .binary(c == "+" ? .add : .subtract, left, right)
            }
            return left
        }

        mutating func term() throws(ParseError) -> MathExpression {
            var left = try unary()
            while true {
                if case .symbol(let c)? = current, c == "*" || c == "/" {
                    index += 1
                    let right = try unary()
                    left = .binary(c == "*" ? .multiply : .divide, left, right)
                } else if startsFactor {
                    // Multiplication implicite : 2x, 3 sin x, x(x + 1).
                    let right = try power()
                    left = .binary(.multiply, left, right)
                } else {
                    return left
                }
            }
        }

        /// Le jeton suivant commence un facteur (multiplication implicite).
        var startsFactor: Bool {
            switch current {
            case .number?, .variable?, .constant?, .function?: true
            case .symbol("(")?: true
            // « | » ouvre une valeur absolue s'il n'y en a pas à fermer.
            case .symbol("|")?: absDepth == 0
            default: false
            }
        }

        mutating func unary() throws(ParseError) -> MathExpression {
            if case .symbol(let c)? = current, c == "-" || c == "+" {
                index += 1
                let operand = try unary()
                return c == "-" ? .negate(operand) : operand
            }
            return try power()
        }

        mutating func power() throws(ParseError) -> MathExpression {
            let base = try primary()
            if case .symbol("^")? = current {
                index += 1
                let exponent = try unary() // à droite : 2^-x, x^2^3 = x^(2^3)
                return .binary(.power, base, exponent)
            }
            return base
        }

        mutating func primary() throws(ParseError) -> MathExpression {
            guard let token = current else { throw ParseError(message: "L'expression est incomplète.") }
            index += 1
            switch token {
            case .number(let v): return .number(v)
            case .variable: return .variable
            case .constant(let v): return .number(v)
            case .function(let f):
                // sin(x) ; sans parenthèses, l'argument va jusqu'à la fonction
                // suivante : sin 2x = sin(2x), sin x cos x = sin(x)·cos(x).
                if case .symbol("(")? = current {
                    // sin(x)² = (sin x)² : l'exposant s'applique au résultat.
                    return .function(f, try primary())
                }
                var argument = try power()
                while startsFactor {
                    if case .function? = current { break }
                    argument = .binary(.multiply, argument, try power())
                }
                return .function(f, argument)
            case .symbol("("):
                let inner = try expression()
                guard case .symbol(")")? = current else { throw ParseError(message: "Parenthèse non fermée.") }
                index += 1
                return inner
            case .symbol("|"):
                absDepth += 1
                let inner = try expression()
                absDepth -= 1
                guard case .symbol("|")? = current else { throw ParseError(message: "Valeur absolue non fermée.") }
                index += 1
                return .function(.abs, inner)
            case .symbol(let c):
                throw ParseError(message: "Caractère inattendu : « \(c) »")
            }
        }
    }
}

// MARK: - Depuis LaTeX

extension MathExpression {
    /// Lit une fonction écrite en LaTeX (sortie de la reconnaissance des
    /// formules) : \frac, \sqrt, ^{…}, \sin, \left( … \right), \cdot…
    static func parse(latex: String) throws(ParseError) -> MathExpression {
        var reader = LaTeXReader(Array(latex))
        let plain = try reader.convert(until: nil)
        return try parse(plain)
    }

    private struct LaTeXReader {
        let chars: [Character]
        var i = 0

        init(_ chars: [Character]) { self.chars = chars }

        private static let functions: [String: String] = [
            "sin": "sin", "cos": "cos", "tan": "tan", "arcsin": "asin", "arccos": "acos", "arctan": "atan",
            "sinh": "sinh", "cosh": "cosh", "tanh": "tanh", "exp": "exp", "ln": "ln", "log": "log",
        ]
        /// Commandes de mise en forme : on garde leur contenu.
        private static let styles: Set<String> = ["mathrm", "mathbf", "mathit", "boldsymbol", "operatorname", "text", "mathsf", "textrm", "mathbb", "bm"]
        /// Espaces, tailles et délimiteurs « décoratifs » : ignorés.
        private static let ignored: Set<String> = ["left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
                                                   "displaystyle", "textstyle", ",", ";", ":", "!", " ", "quad", "qquad"]

        mutating func convert(until closing: Character?) throws(ParseError) -> String {
            var out = ""
            while i < chars.count {
                let c = chars[i]
                if let closing, c == closing { i += 1; return out }
                switch c {
                case "{": i += 1; out += "(" + (try convert(until: "}")) + ")"
                case "}": throw ParseError(message: "Accolade fermante en trop.")
                case "\\": out += try command()
                case "^": i += 1; out += "^" + (try group())
                case "_": throw ParseError(message: "Les indices (x₀…) ne se tracent pas.")
                case "&": throw ParseError(message: "Un tableau ou une matrice ne se trace pas.")
                default: i += 1; out.append(c.isWhitespace ? " " : c)
                }
            }
            if closing != nil { throw ParseError(message: "Accolade non fermée.") }
            return out
        }

        /// Un argument : {…} ou un seul caractère (ou une commande).
        mutating func group() throws(ParseError) -> String {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            guard i < chars.count else { throw ParseError(message: "Argument manquant.") }
            if chars[i] == "{" { i += 1; return "(" + (try convert(until: "}")) + ")" }
            if chars[i] == "\\" { return "(" + (try command()) + ")" }
            defer { i += 1 }
            return String(chars[i])
        }

        mutating func command() throws(ParseError) -> String {
            i += 1 // « \ »
            guard i < chars.count else { return "" }
            var name = ""
            if chars[i].isLetter {
                while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
            } else {
                name = String(chars[i])
                i += 1
            }
            if Self.ignored.contains(name) {
                // \left. : délimiteur invisible.
                if (name == "left" || name == "right"), i < chars.count, chars[i] == "." { i += 1 }
                return ""
            }
            if let function = Self.functions[name] { return " \(function) " }
            if Self.styles.contains(name) {
                let content = try group()
                return content.hasPrefix("(") && content.hasSuffix(")") ? String(content.dropFirst().dropLast()) : content
            }
            switch name {
            case "frac", "dfrac", "tfrac":
                let numerator = try group(), denominator = try group()
                return "(\(numerator)/\(denominator))"
            case "sqrt":
                while i < chars.count, chars[i].isWhitespace { i += 1 }
                if i < chars.count, chars[i] == "[" {
                    i += 1
                    let index = try convert(until: "]")
                    return "((\(try group()))^(1/(\(index))))"
                }
                return "√(\(try group()))"
            case "cdot", "times", "ast": return "*"
            case "div": return "/"
            case "pi": return "π"
            case "{", "lbrace": return "("
            case "}", "rbrace": return ")"
            case "vert", "lvert", "rvert", "|": return "|"
            case "lparen": return "("
            case "rparen": return ")"
            default: throw ParseError(message: "« \\\(name) » ne se trace pas.")
            }
        }
    }
}
