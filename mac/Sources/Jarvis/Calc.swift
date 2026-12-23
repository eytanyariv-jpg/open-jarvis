import Foundation
import SwiftUI

/// A small, exact calculator for Study mode: + - × ÷ ^ ! %, parentheses, implicit
/// multiplication (2pi, 3(4+1)), and sqrt, cbrt, abs, sin, cos, tan, asin, acos, atan, ln, log,
/// exp, round, floor, ceil, min, max, nCr, nPr. Parses by hand; never evaluates code.
struct Calc {
    struct Failure: Error, LocalizedError { let message: String; var errorDescription: String? { message } }

    var degrees = false
    private var tokens: [Character] = []
    private var at = 0

    static func evaluate(_ text: String, degrees: Bool = false) throws -> Double {
        var calc = Calc(degrees: degrees)
        // 1,000,000 is a number, but max(5,100) has two inputs. Where a function takes several,
        // a comma inside a number only counts as one if the inputs are split by ", ".
        let several = text.range(of: #"\b(log|round|min|max|ncr|npr)\s*\("#, options: [.regularExpression, .caseInsensitive]) != nil
        let thousands = several && !text.contains(", ") ? "(?!)" : #"(?<=\d),(?=\d{3}(?!\d))"#
        calc.tokens = Array(text.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "**", with: "^")
            // 15% of 80
            .replacingOccurrences(of: #"(?<=[\d%)])\s*\bof\b\s*"#, with: "*", options: .regularExpression)
            .replacingOccurrences(of: thousands, with: "", options: .regularExpression)
            .replacingOccurrences(of: ",", with: ";").filter { !$0.isWhitespace })
        guard !calc.tokens.isEmpty else { throw Failure(message: "Nothing to calculate") }
        let value = try calc.expression()
        guard calc.at == calc.tokens.count else { throw Failure(message: "Didn't understand \"\(String(calc.tokens[calc.at...]))\"") }
        guard value.isFinite else { throw Failure(message: "The result isn't a finite number") }
        return value
    }

    /// Up to 10 significant digits, no trailing zeros, thousands separated.
    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 {
            return Int64(value).formatted(.number.grouping(.automatic))
        }
        if abs(value) >= 1e15 || abs(value) < 1e-6 { return String(format: "%.6g", value) }
        return value.formatted(.number.precision(.significantDigits(1...10)).grouping(.automatic))
    }

    private var peek: Character? { at < tokens.count ? tokens[at] : nil }

    private mutating func eat(_ c: Character) -> Bool {
        guard peek == c else { return false }
        at += 1
        return true
    }

    private mutating func expression() throws -> Double {
        var value = try term()
        while let c = peek, c == "+" || c == "-" {
            at += 1
            value = c == "+" ? value + (try term()) : value - (try term())
        }
        return value
    }

    private mutating func term() throws -> Double {
        var value = try unary()
        while let c = peek {
            if c == "*" || c == "/" {
                at += 1
                let right = try unary()
                if c == "/" && right == 0 { throw Failure(message: "Can't divide by zero") }
                value = c == "*" ? value * right : value / right
            } else if c == "(" || c.isLetter || c == "π" || c.isNumber || c == "." {
                value *= try power() // implicit: 2pi, 3(4+1), 2sqrt(9)
            } else { break }
        }
        return value
    }

    /// Minus binds looser than ^, so -2^2 is -4.
    private mutating func unary() throws -> Double {
        if eat("-") { return -(try unary()) }
        if eat("+") { return try unary() }
        return try power()
    }

    private mutating func power() throws -> Double {
        let base = try postfix()
        guard eat("^") else { return base }
        return pow(base, try unary())
    }

    private mutating func postfix() throws -> Double {
        var value = try primary()
        while true {
            if eat("!") { value = try Self.factorial(value) }
            else if eat("%") { value /= 100 }
            else { return value }
        }
    }

    private mutating func primary() throws -> Double {
        if eat("(") {
            let value = try expression()
            guard eat(")") else { throw Failure(message: "Missing )") }
            return value
        }
        if eat("π") { return .pi }
        if let c = peek, c.isNumber || c == "." {
            let start = at
            while let d = peek, d.isNumber || d == "." { at += 1 }
            if peek == "e", at + 1 < tokens.count, tokens[at + 1].isNumber || tokens[at + 1] == "-" {
                at += 1
                if peek == "-" { at += 1 }
                while let d = peek, d.isNumber { at += 1 }
            }
            guard let value = Double(String(tokens[start..<at])) else { throw Failure(message: "Bad number") }
            return value
        }
        if let c = peek, c.isLetter {
            let start = at
            while let d = peek, d.isLetter { at += 1 }
            let name = String(tokens[start..<at])
            switch name {
            case "pi": return .pi
            case "e": return M_E
            default: break
            }
            guard eat("(") else { throw Failure(message: "\(name) needs parentheses, like \(name)(2)") }
            var args = [try expression()]
            while eat(";") { args.append(try expression()) }
            guard eat(")") else { throw Failure(message: "Missing )") }
            return try apply(name, args)
        }
        throw Failure(message: peek.map { "Didn't expect \"\($0)\"" } ?? "The expression ends too early")
    }

    private func apply(_ name: String, _ args: [Double]) throws -> Double {
        let x = args[0]
        let angle = degrees ? x * .pi / 180 : x
        let inverse = { (v: Double) in degrees ? v * 180 / .pi : v }
        switch (name, args.count) {
        case ("sqrt", 1): guard x >= 0 else { throw Failure(message: "No real square root of a negative number") }; return sqrt(x)
        case ("cbrt", 1): return cbrt(x)
        case ("abs", 1): return abs(x)
        case ("sin", 1): return Self.snapped(sin(angle), at: angle)
        case ("cos", 1): return Self.snapped(cos(angle), at: angle)
        case ("tan", 1):
            guard Self.snapped(cos(angle), at: angle) != 0 else { throw Failure(message: "tan isn't defined there") }
            return Self.snapped(tan(angle), at: angle)
        case ("asin", 1): return inverse(asin(x))
        case ("acos", 1): return inverse(acos(x))
        case ("atan", 1): return inverse(atan(x))
        case ("ln", 1): guard x > 0 else { throw Failure(message: "ln needs a positive number") }; return log(x)
        case ("log", 1): guard x > 0 else { throw Failure(message: "log needs a positive number") }; return log10(x)
        case ("log", 2): return log(x) / log(args[1])
        case ("exp", 1): return exp(x)
        case ("round", 1): return x.rounded()
        case ("round", 2): let f = pow(10, args[1]); return (x * f).rounded() / f
        case ("floor", 1): return floor(x)
        case ("ceil", 1): return ceil(x)
        case ("min", _): return args.min()!
        case ("max", _): return args.max()!
        case ("ncr", 2): return try Self.choose(x, args[1], ordered: false)
        case ("npr", 2): return try Self.choose(x, args[1], ordered: true)
        default: throw Failure(message: "Unknown function \(name) with \(args.count) inputs")
        }
    }

    /// π isn't exact in binary, so sin(180°) comes out as 1.2e-16. A tiny result from an angle
    /// that isn't tiny itself is a zero.
    private static func snapped(_ value: Double, at angle: Double) -> Double {
        abs(value) < 1e-15 && abs(angle) > 1e-6 ? 0 : value
    }

    /// nCr and nPr one factor at a time, so 200 choose 2 needs no 200!.
    private static func choose(_ n: Double, _ r: Double, ordered: Bool) throws -> Double {
        guard r >= 0, n >= r, n < 9e15, n == n.rounded(), r == r.rounded() else {
            throw Failure(message: "Choosing needs whole numbers, and no more picks than there are items")
        }
        let picks = ordered ? r : min(r, n - r)
        var value = 1.0, i = 0.0
        // Past a few hundred factors the value overflows, which also ends the loop.
        while i < picks, value.isFinite {
            i += 1
            value *= ordered ? n - i + 1 : n - picks + i
            if !ordered { value /= i }
        }
        return value
    }

    private static func factorial(_ x: Double) throws -> Double {
        guard x >= 0, x == x.rounded(), x <= 170 else { throw Failure(message: "Factorial needs a whole number from 0 to 170") }
        return x < 2 ? 1 : (2...Int(x)).reduce(1.0) { $0 * Double($1) }
    }
}

/// Every calculation, his and Jarvis's, newest first, for the board's Calculator tab.
@MainActor
final class CalcHistory: ObservableObject {
    struct Entry: Identifiable, Equatable { let id = UUID(); let input: String; let result: String; let byJarvis: Bool }
    static let shared = CalcHistory()
    @Published private(set) var entries: [Entry] = []

    func add(_ input: String, _ result: String, byJarvis: Bool) {
        entries.insert(Entry(input: input, result: result, byJarvis: byJarvis), at: 0)
        if entries.count > 100 { entries.removeLast() }
    }
}

struct CalcView: View {
    @ObservedObject var history: CalcHistory
    @State private var input = ""
    @State private var degrees = true
    @FocusState private var focused: Bool

    private var live: String? {
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return (try? Calc.evaluate(input, degrees: degrees)).map(Calc.format)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .trailing, spacing: 8) {
                TextField("2^10 / 4, sqrt(2), sin(30)", text: $input)
                    .textFieldStyle(.plain).font(.system(size: 17, design: .monospaced))
                    .multilineTextAlignment(.trailing).focused($focused)
                    .onSubmit(commit)
                Text(live.map { "= " + $0 } ?? " ").font(.system(size: 26, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.primary).textSelection(.enabled)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            HStack {
                Picker("", selection: $degrees) { Text("Radians").tag(false); Text("Degrees").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text("Return saves to history").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(history.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(entry.byJarvis ? "Jarvis" : "You").font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                                .frame(width: 48, alignment: .leading)
                            Text(entry.input).font(.system(size: 14, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                            Spacer()
                            Text(entry.result).font(.system(size: 15, weight: .medium)).monospacedDigit().textSelection(.enabled)
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                        .onTapGesture { input = entry.input; focused = true }
                        Divider().opacity(0.5)
                    }
                }
            }
        }
        .onAppear { focused = true }
    }

    private func commit() {
        guard let live else { return }
        history.add(input, live, byJarvis: false)
        input = ""
    }
}
