//
//  FormulaLibrary.swift
//  Loads Fractint `.frm` formula files, parses the (classic) formula language,
//  and code-generates a Metal compute kernel — which the Renderer compiles at
//  runtime so user formulas run at native GPU speed.
//
//  Supported: `Name(SYM) { <init stmts> : <iter stmts>, <bailout> }` with
//  `+ - * / ^`, `|…|` (squared magnitude), comparisons, `&& ||`, unary `- !`,
//  functions sqr/sin/cos/tan/sinh/cosh/tanh/exp/log/conj/real/imag/flip/recip/
//  ident/abs/cabs/floor/ceil/trunc/round/fn1-4, complex literals `(a,b)`,
//  chained `a = b = expr`, variables z/pixel/c/p1/p2/p3 (+ any assigned name),
//  `lastsqr` ≈ |z|². NOT supported (yet): `if/endif`, symmetry (rendered in
//  full), p4/p5, rand. Unsupported constructs ⇒ a parse error.
//

import Foundation

// MARK: - AST

indirect enum FExpr {
    case num(Double)
    case complexLit(FExpr, FExpr)
    case variable(String)            // lowercased
    case unop(String, FExpr)         // "neg", "not"
    case binop(String, FExpr, FExpr) // + - * / ^ < <= > >= == != && ||
    case call(String, [FExpr])       // function call (lowercased name)
    case mag(FExpr)                  // |e| — squared magnitude
}

struct FStatement { var target: String?; var expr: FExpr }   // target == nil ⇒ a bare expr (e.g. the bailout)

struct FormulaDef {
    var name: String
    var initStmts: [FStatement]
    var loopStmts: [FStatement]      // everything after ':' except the last
    var bailout: FExpr               // the last statement after ':'
    var usedVars: Set<String>        // all assigned-to names
}

// MARK: - Library

enum FormulaLibrary {

    static var availableNames: [String] {
        var names = Array(Set(library.keys).union(userLibrary.keys)).sorted()
        if let i = names.firstIndex(of: "Mandelbrot") { names.remove(at: i); names.insert("Mandelbrot", at: 0) }
        return names.isEmpty ? ["Mandelbrot"] : names
    }

    static func formula(named name: String) -> FormulaDef? {
        userLibrary[name] ?? library[name] ?? library["Mandelbrot"]
    }

    /// Formulas loaded at runtime from external `.frm` files. Process-lifetime only.
    private static var userLibrary: [String: FormulaDef] = [:]

    /// Parse an external `.frm` file and add its formulas to the user pool. Skips
    /// entries that fail to parse (the formula language supports `if/endif` and a few
    /// other constructs we don't handle yet).
    @discardableResult
    static func loadExternal(_ url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var added: [String] = []
        for (name, body) in blocks(text) {
            guard !name.lowercased().hasPrefix("comment"), !name.isEmpty else { continue }
            guard let def = try? parseFormula(name: name, body: body) else { continue }
            userLibrary[name] = def
            added.append(name)
        }
        return added
    }

    private static let library: [String: FormulaDef] = {
        var result: [String: FormulaDef] = [:]
        for url in Bundle.main.urls(forResourcesWithExtension: "frm", subdirectory: nil) ?? [] {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (name, body) in blocks(text) {
                guard !name.lowercased().hasPrefix("comment"), !name.isEmpty,
                      let def = try? parseFormula(name: name, body: body) else { continue }
                if result[name] == nil { result[name] = def }
            }
        }
        if result["Mandelbrot"] == nil { result["Mandelbrot"] = fallback }
        return result
    }()

    static let fallback = FormulaDef(
        name: "Mandelbrot",
        initStmts: [FStatement(target: "z", expr: .variable("pixel"))],
        loopStmts: [FStatement(target: "z", expr: .binop("+", .call("sqr", [.variable("z")]), .variable("pixel")))],
        bailout: .binop("<=", .mag(.variable("z")), .num(4)),
        usedVars: ["z"])

    // MARK: .frm block lexer (Name(SYM){ … }, `;` comments, `\` continuation)

    private static func blocks(_ text: String) -> [(name: String, body: String)] {
        var logical: [String] = []; var pending = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if let semi = line.firstIndex(of: ";") { line = String(line[..<semi]) }
            let rt = String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
            if rt.hasSuffix("\\") { pending += rt.dropLast() } else { pending += line + "\n"; logical.append(pending); pending = "" }
        }
        if !pending.isEmpty { logical.append(pending) }
        let joined = logical.joined()

        var out: [(String, String)] = []
        let chars = Array(joined); var i = 0
        while i < chars.count {
            // entry name: from here to the next '{' (the name + optional "(SYM)")
            guard let open = chars[i...].firstIndex(of: "{") else { break }
            var header = String(chars[i..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let paren = header.firstIndex(of: "(") { header = String(header[..<paren]).trimmingCharacters(in: .whitespaces) }
            // body: from '{' to the matching '}'
            guard let close = chars[(open + 1)...].firstIndex(of: "}") else { break }
            let body = String(chars[(open + 1)..<close])
            if !header.isEmpty { out.append((header, body)) }
            i = close + 1
        }
        return out
    }

    // MARK: Formula parser

    struct ParseError: Error { let message: String }

    private static func parseFormula(name: String, body: String) throws -> FormulaDef {
        // split on the (first) ':' — init part vs iteration part
        guard let colon = body.firstIndex(of: ":") else { throw ParseError(message: "no ':'") }
        let initPart = String(body[..<colon])
        let iterPart = String(body[body.index(after: colon)...])

        var p = FormulaParser()
        let initStmts = try p.parseStatementList(initPart)
        var iterStmts = try p.parseStatementList(iterPart)
        guard let bailoutStmt = iterStmts.popLast() else { throw ParseError(message: "empty iteration") }
        guard bailoutStmt.target == nil else { throw ParseError(message: "bailout must be a bare expression") }

        var used: Set<String> = ["z"]
        for s in initStmts + iterStmts { if let t = s.target { used.insert(t) } }
        return FormulaDef(name: name, initStmts: initStmts, loopStmts: iterStmts, bailout: bailoutStmt.expr, usedVars: used)
    }

    // MARK: Codegen → Metal source

    static func metalSource(for def: FormulaDef) -> String {
        // local vars: predefined (z, pixel, c, p1..p3, lastsqr) + any others the formula assigns
        let predefined: Set<String> = ["z", "pixel", "c", "p1", "p2", "p3", "p4", "p5", "lastsqr", "lastsqr"]
        var decls = ""
        for v in def.usedVars.sorted() where !predefined.contains(v) {
            decls += "    float2 \(v) = float2(0.0);\n"
        }
        func gen(_ e: FExpr) -> String { codegenExpr(e) }
        func gen(_ s: FStatement) -> String {
            if let t = s.target { return "\(t) = \(gen(s.expr));" }
            return "\(gen(s.expr));"   // bare expr (a no-op statement); evaluated for side effects only
        }
        let initCode = def.initStmts.map { "    " + gen($0) }.joined(separator: "\n")
        let loopCode = def.loopStmts.map { "        " + gen($0) }.joined(separator: "\n")
        let bailExpr = gen(def.bailout)

        return """
        #include <metal_stdlib>
        using namespace metal;

        static float2 cadd(float2 a, float2 b) { return a + b; }
        static float2 csub(float2 a, float2 b) { return a - b; }
        static float2 cmul(float2 a, float2 b) { return float2(a.x*b.x - a.y*b.y, a.x*b.y + a.y*b.x); }
        static float2 cdiv(float2 a, float2 b) { float d = b.x*b.x + b.y*b.y; return float2((a.x*b.x + a.y*b.y)/d, (a.y*b.x - a.x*b.y)/d); }
        static float2 csqr(float2 a) { return float2(a.x*a.x - a.y*a.y, 2.0*a.x*a.y); }
        static float2 cexp(float2 a) { float e = exp(clamp(a.x, -80.0, 80.0)); return float2(e*cos(a.y), e*sin(a.y)); }
        static float2 clog(float2 a) { return float2(0.5*log(max(a.x*a.x + a.y*a.y, 1e-30)), atan2(a.y, a.x)); }
        static float2 cpow(float2 a, float2 b) { float r2 = a.x*a.x + a.y*a.y; if (r2 < 1e-30) return float2(0.0); float lr = 0.5*log(r2), th = atan2(a.y, a.x); float2 l = float2(lr, th); float2 e = cmul(b, l); float ex = exp(clamp(e.x, -80.0, 80.0)); return float2(ex*cos(e.y), ex*sin(e.y)); }
        static float2 csin(float2 a)  { float yc = clamp(a.y, -80.0, 80.0); return float2(sin(a.x)*cosh(yc), cos(a.x)*sinh(yc)); }
        static float2 ccos(float2 a)  { float yc = clamp(a.y, -80.0, 80.0); return float2(cos(a.x)*cosh(yc), -sin(a.x)*sinh(yc)); }
        static float2 csinh(float2 a) { float xc = clamp(a.x, -80.0, 80.0); return float2(sinh(xc)*cos(a.y), cosh(xc)*sin(a.y)); }
        static float2 ccosh(float2 a) { float xc = clamp(a.x, -80.0, 80.0); return float2(cosh(xc)*cos(a.y), sinh(xc)*sin(a.y)); }
        static float2 ctan(float2 a)  { return cdiv(csin(a), ccos(a)); }
        static float2 ctanh(float2 a) { return cdiv(csinh(a), ccosh(a)); }
        static float2 cconj(float2 a) { return float2(a.x, -a.y); }
        static float2 cabsv(float2 a) { return float2(fabs(a.x), fabs(a.y)); }
        static float2 cmag(float2 a)  { return float2(a.x*a.x + a.y*a.y, 0.0); }     // |z|  (squared modulus, Fractint semantics)
        static float2 cflip(float2 a) { return float2(a.y, a.x); }
        static float2 crecip(float2 a){ return cdiv(float2(1.0, 0.0), a); }
        static float2 cfloor(float2 a){ return float2(floor(a.x), floor(a.y)); }
        static float2 cceil(float2 a) { return float2(ceil(a.x), ceil(a.y)); }
        static float2 ctrunc(float2 a){ return float2(trunc(a.x), trunc(a.y)); }
        static float2 cround(float2 a){ return float2(round(a.x), round(a.y)); }
        static float2 creal(float2 a) { return float2(a.x, 0.0); }
        static float2 cimag(float2 a) { return float2(a.y, 0.0); }
        static float2 cbool(bool b)   { return float2(b ? 1.0 : 0.0, 0.0); }

        struct FormulaUniforms { float2 center; float2 p1; float2 p2; float2 p3; uint2 size; float pixelSpan; uint maxIterations; };

        kernel void formulaKernel(texture2d<float, access::write> outTex [[texture(0)]],
                                  constant FormulaUniforms &u [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]])
        {
            if (gid.x >= u.size.x || gid.y >= u.size.y) { return; }
            float2 pixel = float2(u.center.x + ((float)gid.x - 0.5*(float)u.size.x + 0.5) * u.pixelSpan,
                                  u.center.y - ((float)gid.y - 0.5*(float)u.size.y + 0.5) * u.pixelSpan);
            float2 z = float2(0.0, 0.0), c = float2(0.0, 0.0);
            float2 p1 = u.p1, p2 = u.p2, p3 = u.p3, p4 = float2(0.0), p5 = float2(0.0);
            float2 lastsqr = float2(0.0);
        \(decls)\(initCode.isEmpty ? "" : "\n" + initCode)
            uint n = 0; bool cont = true;
            for (; n < u.maxIterations && cont; n++) {
        \(loopCode.isEmpty ? "" : loopCode + "\n")        lastsqr = float2(z.x*z.x + z.y*z.y, 0.0);
                cont = (\(bailExpr)).x != 0.0;
            }
            float value;
            if (n >= u.maxIterations) { value = -1.0; }
            else { float m2 = max(z.x*z.x + z.y*z.y, 1e-12); float lg = 0.5*log(m2); float nu = log2(lg/log(2.0)); value = max((float)n + 1.0 - nu, 0.0); }
            outTex.write(float4(value, 0.0, 0.0, 0.0), gid);
        }
        """
    }

    private static func codegenExpr(_ e: FExpr) -> String {
        func g(_ x: FExpr) -> String { codegenExpr(x) }
        switch e {
        case .num(let v): return "float2(\(fmt(v)), 0.0)"
        case .complexLit(let a, let b): return "float2((\(g(a))).x, (\(g(b))).x)"
        case .variable(let v):
            switch v {
            case "z", "pixel", "c", "p1", "p2", "p3", "p4", "p5", "lastsqr": return v
            case "e": return "float2(2.718281828459045, 0.0)"
            case "pi": return "float2(3.141592653589793, 0.0)"
            default: return v   // an assigned local; declared in metalSource
            }
        case .unop(let op, let a):
            switch op { case "neg": return "(-(\(g(a))))"; default /* "not" */: return "cbool((\(g(a))).x == 0.0)" }
        case .mag(let a): return "cmag(\(g(a)))"
        case .binop(let op, let a, let b):
            switch op {
            case "+": return "cadd(\(g(a)), \(g(b)))"
            case "-": return "csub(\(g(a)), \(g(b)))"
            case "*": return "cmul(\(g(a)), \(g(b)))"
            case "/": return "cdiv(\(g(a)), \(g(b)))"
            case "^": return "cpow(\(g(a)), \(g(b)))"
            case "<":  return "cbool((\(g(a))).x <  (\(g(b))).x)"
            case "<=": return "cbool((\(g(a))).x <= (\(g(b))).x)"
            case ">":  return "cbool((\(g(a))).x >  (\(g(b))).x)"
            case ">=": return "cbool((\(g(a))).x >= (\(g(b))).x)"
            case "==": return "cbool((\(g(a))).x == (\(g(b))).x && (\(g(a))).y == (\(g(b))).y)"
            case "!=": return "cbool((\(g(a))).x != (\(g(b))).x || (\(g(a))).y != (\(g(b))).y)"
            case "&&": return "cbool((\(g(a))).x != 0.0 && (\(g(b))).x != 0.0)"
            case "||": return "cbool((\(g(a))).x != 0.0 || (\(g(b))).x != 0.0)"
            default: return "float2(0.0)"
            }
        case .call(let name, let args):
            let a = args.first.map(g) ?? "float2(0.0)"
            switch name {
            case "sqr": return "csqr(\(a))"
            case "sin": return "csin(\(a))";  case "cos": return "ccos(\(a))";  case "tan": return "ctan(\(a))"
            case "sinh": return "csinh(\(a))"; case "cosh": return "ccosh(\(a))"; case "tanh": return "ctanh(\(a))"
            case "exp": return "cexp(\(a))";   case "log": return "clog(\(a))"
            case "conj": return "cconj(\(a))"; case "flip": return "cflip(\(a))"; case "recip": return "crecip(\(a))"
            case "abs": return "cabsv(\(a))";  case "cabs": return "float2(length(\(a)), 0.0)"
            case "real": return "creal(\(a))"; case "imag": return "cimag(\(a))"; case "ident": return "(\(a))"
            case "floor": return "cfloor(\(a))"; case "ceil": return "cceil(\(a))"; case "trunc": return "ctrunc(\(a))"; case "round": return "cround(\(a))"
            case "fn1": return "csin(\(a))";   case "fn2": return "ccos(\(a))";   case "fn3": return "csinh(\(a))"; case "fn4": return "ccosh(\(a))"
            default: return "(\(a))"           // unknown fn → identity (codegen never hard-fails here; parser may)
            }
        }
    }

    private static func fmt(_ v: Double) -> String {
        if v == v.rounded() && abs(v) < 1e15 { return String(format: "%.1f", v) }
        return String(format: "%.17g", v)
    }
}

// MARK: - Recursive-descent parser for the formula language

private struct FormulaParser {

    // very small tokenizer
    enum Tok: Equatable { case num(Double), ident(String), op(String), lpar, rpar, comma, bar, eq }
    private var toks: [Tok] = []
    private var i = 0

    mutating func parseStatementList(_ src: String) throws -> [FStatement] {
        // statements separated by ',' OR newline. We tokenize the whole thing (newlines → a synthetic 'comma').
        toks = []; i = 0
        try tokenize(src)
        var stmts: [FStatement] = []
        while !atEnd {
            if cur == .comma { i += 1; continue }                 // skip empties / separators
            try parseOneStatement(into: &stmts)
            if !atEnd, cur == .comma { i += 1 }
            else if !atEnd { throw FormulaLibrary.ParseError(message: "expected ',' or newline") }
        }
        return stmts
    }

    // a statement: `ident = ident = … = expr`  OR  a bare `expr`
    private mutating func parseOneStatement(into stmts: inout [FStatement]) throws {
        // collect a chain of `ident =` prefixes
        var chain: [String] = []
        while case .ident(let name) = cur, peek(1) == .eq {
            chain.append(name.lowercased()); i += 2
        }
        let e = try parseExpr()
        if chain.isEmpty { stmts.append(FStatement(target: nil, expr: e)); return }
        // a = b = … = expr   ⇒   last = expr ; … ; a = b
        stmts.append(FStatement(target: chain.last!, expr: e))
        for k in stride(from: chain.count - 2, through: 0, by: -1) {
            stmts.append(FStatement(target: chain[k], expr: .variable(chain[k + 1])))
        }
    }

    // expression grammar (low → high precedence)
    private mutating func parseExpr() throws -> FExpr { try parseOr() }
    private mutating func parseOr()  throws -> FExpr { var l = try parseAnd();  while cur == .op("||") { i += 1; l = .binop("||", l, try parseAnd()) }; return l }
    private mutating func parseAnd() throws -> FExpr { var l = try parseCmp();  while cur == .op("&&") { i += 1; l = .binop("&&", l, try parseCmp()) }; return l }
    private mutating func parseCmp() throws -> FExpr {
        var l = try parseAdd()
        while case .op(let o) = cur, ["<","<=",">",">=","==","!="].contains(o) { i += 1; l = .binop(o, l, try parseAdd()) }
        return l
    }
    private mutating func parseAdd() throws -> FExpr {
        var l = try parseMul()
        while case .op(let o) = cur, o == "+" || o == "-" { i += 1; l = .binop(o, l, try parseMul()) }
        return l
    }
    private mutating func parseMul() throws -> FExpr {
        var l = try parseUnary()
        while case .op(let o) = cur, o == "*" || o == "/" { i += 1; l = .binop(o, l, try parseUnary()) }
        return l
    }
    private mutating func parseUnary() throws -> FExpr {
        if cur == .op("-") { i += 1; return .unop("neg", try parseUnary()) }
        if cur == .op("!") { i += 1; return .unop("not", try parseUnary()) }
        return try parsePow()
    }
    private mutating func parsePow() throws -> FExpr {
        let l = try parseAtom()
        if cur == .op("^") { i += 1; return .binop("^", l, try parseUnary()) }   // right-assoc-ish
        return l
    }
    private mutating func parseAtom() throws -> FExpr {
        switch cur {
        case .num(let v): i += 1; return .num(v)
        case .bar:
            i += 1
            let e = try parseExpr()
            guard cur == .bar else { throw FormulaLibrary.ParseError(message: "unmatched '|'") }
            i += 1; return .mag(e)
        case .lpar:
            i += 1
            let e1 = try parseExpr()
            if cur == .comma {
                i += 1
                let e2 = try parseExpr()
                guard cur == .rpar else { throw FormulaLibrary.ParseError(message: "expected ')' in complex literal") }
                i += 1; return .complexLit(e1, e2)
            }
            guard cur == .rpar else { throw FormulaLibrary.ParseError(message: "expected ')'") }
            i += 1; return e1
        case .ident(let name):
            i += 1
            if cur == .lpar {                                       // function call
                i += 1
                var args: [FExpr] = []
                if cur != .rpar {
                    args.append(try parseExpr())
                    while cur == .comma { i += 1; args.append(try parseExpr()) }
                }
                guard cur == .rpar else { throw FormulaLibrary.ParseError(message: "expected ')' after args") }
                i += 1; return .call(name.lowercased(), args)
            }
            return .variable(name.lowercased())
        default:
            throw FormulaLibrary.ParseError(message: "unexpected token")
        }
    }

    // helpers
    private var atEnd: Bool { i >= toks.count }
    private var cur: Tok { i < toks.count ? toks[i] : .comma }      // past-end behaves as a separator
    private func peek(_ k: Int) -> Tok { i + k < toks.count ? toks[i + k] : .comma }

    private mutating func tokenize(_ s: String) throws {
        let a = Array(s); var j = 0
        func match2(_ p0: Character, _ p1: Character) -> Bool { j + 1 < a.count && a[j] == p0 && a[j + 1] == p1 }
        while j < a.count {
            let ch = a[j]
            if ch == "\n" || ch == "\r" || ch == "," { toks.append(.comma); j += 1; continue }
            if ch == " " || ch == "\t" { j += 1; continue }
            if ch == "(" { toks.append(.lpar); j += 1; continue }
            if ch == ")" { toks.append(.rpar); j += 1; continue }
            if ch == "|" { toks.append(.bar); j += 1; continue }
            if ch == "=" {
                if match2("=", "=") { toks.append(.op("==")); j += 2 } else { toks.append(.eq); j += 1 }; continue
            }
            if "<>!".contains(ch) {
                if j + 1 < a.count && a[j + 1] == "=" { toks.append(.op(String([ch, "="]))); j += 2 }
                else if ch == "!" { toks.append(.op("!")); j += 1 }
                else { toks.append(.op(String(ch))); j += 1 }; continue
            }
            if ch == "&" { if match2("&", "&") { toks.append(.op("&&")); j += 2; continue } else { throw FormulaLibrary.ParseError(message: "bad '&'") } }
            if "+-*/^".contains(ch) { toks.append(.op(String(ch))); j += 1; continue }
            if ch.isNumber || ch == "." {
                var str = ""
                while j < a.count, a[j].isNumber || a[j] == "." || a[j] == "e" || a[j] == "E"
                    || ((a[j] == "+" || a[j] == "-") && !str.isEmpty && (str.last == "e" || str.last == "E")) {
                    str.append(a[j]); j += 1
                }
                guard let v = Double(str) else { throw FormulaLibrary.ParseError(message: "bad number '\(str)'") }
                toks.append(.num(v)); continue
            }
            if ch.isLetter || ch == "_" {
                var str = ""
                while j < a.count, a[j].isLetter || a[j].isNumber || a[j] == "_" { str.append(a[j]); j += 1 }
                let lower = str.lowercased()
                if lower == "if" || lower == "endif" || lower == "elseif" || lower == "else" {
                    throw FormulaLibrary.ParseError(message: "if/endif not supported")
                }
                toks.append(.ident(str)); continue
            }
            throw FormulaLibrary.ParseError(message: "bad character '\(ch)'")
        }
    }
}

// fallback `availableNames` ordering helper expects "Mandelbrot" present — see above.
