//
//  ParFile.swift
//  Reading and writing Fractint `.par` parameter files (best-effort: Fractint
//  has ~90 fractal types, we render ~5, so unsupported entries load their
//  location/palette as a Mandelbrot). Our non-Fractint families (Burning Ship,
//  Tricorn) round-trip via a `; fractal-app: …` comment marker that Fractint
//  ignores.
//
//  The low-level `Name { … }` block lexer (comments, `\` continuation) is the
//  same one Fractint uses for `.frm`/`.l`/`.ifs` files — a future formula loader
//  would build on it.
//

import Foundation
import simd

/// A parsed `.par` entry.
struct ParEntry: Identifiable {
    let id = UUID()
    var name: String
    var values: [String: String]         // lowercased keyword -> raw value
    var appOverrides: [String: String]   // parsed from "; fractal-app: key=val …"

    var fractintType: String { (appOverrides["type"] ?? values["type"] ?? "mandel").lowercased() }
}

enum ParFile {

    // MARK: - Reading

    static func parse(contentsOf url: URL) -> [ParEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }

    static func parse(_ text: String) -> [ParEntry] {
        // Pass 1: physical lines -> logical lines (strip ';' comments, join '\' continuations).
        struct LogicalLine { var content: String; var comments: [String] }
        var logical: [LogicalLine] = []
        var pendingContent = ""
        var pendingComments: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            var content = line
            if let semi = line.firstIndex(of: ";") {
                content = String(line[..<semi])
                pendingComments.append(String(line[line.index(after: semi)...]))
            }
            content = content.replacingOccurrences(of: "\t", with: " ")
            let rtrimmed = String(content.reversed().drop(while: { $0 == " " }).reversed())
            if rtrimmed.hasSuffix("\\") {
                pendingContent += rtrimmed.dropLast()        // continuation: append, no terminator
            } else {
                pendingContent += content
                logical.append(LogicalLine(content: pendingContent, comments: pendingComments))
                pendingContent = ""; pendingComments = []
            }
        }
        if !pendingContent.isEmpty || !pendingComments.isEmpty {
            logical.append(LogicalLine(content: pendingContent, comments: pendingComments))
        }

        // Pass 2: pick out `Name { … }` blocks.
        var entries: [ParEntry] = []
        var i = 0
        while i < logical.count {
            guard let brace = logical[i].content.firstIndex(of: "{") else { i += 1; continue }
            let name = String(logical[i].content[..<brace]).trimmingCharacters(in: .whitespaces)
            var comments = logical[i].comments
            var body = String(logical[i].content[logical[i].content.index(after: brace)...])
            var closed = false
            if let close = body.firstIndex(of: "}") { body = String(body[..<close]); closed = true }
            i += 1
            while !closed, i < logical.count {
                comments.append(contentsOf: logical[i].comments)
                let c = logical[i].content
                if let close = c.firstIndex(of: "}") { body += " " + String(c[..<close]); closed = true }
                else { body += " " + c }
                i += 1
            }

            var values: [String: String] = [:]
            for tok in body.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                guard let eq = tok.firstIndex(of: "=") else { continue }   // bare tokens (e.g. "reset") ignored
                values[tok[..<eq].lowercased()] = String(tok[tok.index(after: eq)...])
            }
            var overrides: [String: String] = [:]
            for com in comments {
                guard let r = com.range(of: "fractal-app:") else { continue }
                for tok in com[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    guard let eq = tok.firstIndex(of: "=") else { continue }
                    overrides[tok[..<eq].lowercased()] = String(tok[tok.index(after: eq)...])
                }
            }
            if !name.isEmpty || !values.isEmpty {
                entries.append(ParEntry(name: name.isEmpty ? "Untitled" : name, values: values, appOverrides: overrides))
            }
        }
        return entries
    }

    // MARK: - Applying to state

    /// Apply a parsed entry to `state`. Returns a user-facing note if something
    /// couldn't be honoured, otherwise nil.
    @discardableResult
    static func apply(_ entry: ParEntry, to state: FractalState) -> String? {
        var notes: [String] = []
        let typeStr = entry.fractintType
        let params: [Double] = (entry.values["params"]?.split(separator: "/").compactMap { Double($0) }) ?? []
        func p(_ i: Int) -> Double? { i < params.count ? params[i] : nil }
        func bool(_ s: String?) -> Bool { s == "1" || s == "y" || s == "yes" || s == "true" }

        switch typeStr {
        case "mandel", "mandelfp":
            state.type = .mandelbrot; state.julia = false
        case "julia", "juliafp":
            state.type = .mandelbrot; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "manzpower", "mandelzpower", "mandel4", "mandelfp4":
            state.type = .multibrot; state.julia = false
            state.power = typeStr.contains("4") ? 4 : (p(2) ?? 2)
        case "julzpower", "juliazpower", "julia4", "juliafp4":
            state.type = .multibrot; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
            state.power = typeStr.contains("4") ? 4 : (p(2) ?? 2)
        case "newton", "newtbasin", "mpnewton", "mpnewtbasin", "newtonfp":
            state.type = .newton; state.julia = false
            if let d = p(0) { state.power = min(8, max(2, d.rounded())) }
        case "halley", "mphalley", "halleyfp":
            state.type = .halley; state.julia = false
        case "complexnewton", "complexbasin":
            state.type = .complexNewton
            if let dx = p(0) { state.juliaCX = dx }
            if let dy = p(1) { state.juliaCY = dy }
            if let rx = p(2) { state.formulaP2X = rx }
            if let ry = p(3) { state.formulaP2Y = ry }
        case "cmplxmarksmand", "cmplxmarksmandfp":
            state.type = .cmplxMarks; state.julia = false
            if let ex = p(2) { state.formulaP2X = ex }
            if let ey = p(3) { state.formulaP2Y = ey }
        case "cmplxmarksjul", "cmplxmarksjulfp":
            state.type = .cmplxMarks; state.julia = true
            if let cx = p(0) { state.juliaCX = cx }
            if let cy = p(1) { state.juliaCY = cy }
            if let ex = p(2) { state.formulaP2X = ex }
            if let ey = p(3) { state.formulaP2Y = ey }
        // ---- fn-combination family ----
        case "fn(z)+fn(pix)", "richard8":
            state.type = .fnPlusFnPix
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.formulaP2X = c };  if let d = p(3) { state.formulaP2Y = d }
        case "fn*fn", "trigxtrig":
            state.type = .fnTimesFn
        case "fn*z+z", "zxtrigplusz":
            state.type = .fnTimesZPlusZ
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.formulaP2X = c };  if let d = p(3) { state.formulaP2Y = d }
        case "sqr(fn)", "sqrtrig":
            state.type = .sqrFn
        case "sqr(1/fn)", "sqr1overtrig":
            state.type = .sqrOneOverFn
        case "fn(z*z)", "trigsqr":
            state.type = .fnOfZSqr
        case "fn+fn", "trigplustrig":
            state.type = .fnPlusFn
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.formulaP2X = c };  if let d = p(3) { state.formulaP2Y = d }
        case "mandel(fn||fn)", "manfnfn":
            state.type = .fnOrFn; state.julia = false
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let s = p(2) { state.fnShift = s }
        case "julia(fn||fn)", "julfnfn":
            state.type = .fnOrFn; state.julia = true
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let s = p(2) { state.fnShift = s }
        case "manlam(fn||fn)", "manlamfnfn":
            state.type = .lambdaFnOrFn; state.julia = false
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let s = p(2) { state.fnShift = s }
        case "lambda(fn||fn)", "lamfnfn":
            state.type = .lambdaFnOrFn; state.julia = true
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let s = p(2) { state.fnShift = s }
        case "popcornjul", "popcornjulfp":
            state.type = .popcornJul
            if let a = p(0) { state.juliaCX = a };  if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.formulaP2X = c };  if let d = p(3) { state.formulaP2Y = d }
        case "frothybasin", "frothy_basin", "frothybasinfp":
            state.type = .frothyBasin
            if let a = p(2) { state.juliaCX = a }    // Fractint param[2] = "A (imag part of C)"
        case "julia_inverse", "juliainverse":
            state.type = .juliaInverse; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
        case "plasma":
            state.type = .plasma
            if let g = p(0) { state.power = max(1.0, min(g, 8.0)) }
        case "cellular":
            state.type = .cellular
            if let v = p(0) { state.cellularInit = Int(v) }
            if let v = p(1) { state.cellularRule = UInt64(max(0.0, v)) }
            if let v = p(2) { state.cellularType = Int(v) }
        case "ant":
            state.type = .langtonAnt
            if let r = p(0) { state.antRule = UInt64(max(0.0, r)) }
            if let n = p(1) { state.antSteps = max(1000, min(Int(n), 500_000)) }
            if let w = p(4) { state.antWrap = (Int(w) != 0) }
        case "diffusion":
            state.type = .dla
            if let n = p(0) { state.dlaParticles = max(100, min(Int(n), 100_000)) }
            if let s = p(1) { state.dlaSeed = max(0, min(Int(s), 2)) }
        case "dynamic":
            state.type = .dynamic; state.applyAttractorDefaults()
            if let a = p(2) { state.attractorA = a }
            if let b = p(3) { state.attractorB = b }
            if let dt = p(1) { state.attractorC = dt }
        case "phoenix", "phoenixfp", "phoenixcplx":
            state.type = .phoenix; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "mandphoenix", "mandphoenixclx", "mandphoenixfp":
            state.type = .phoenix; state.julia = false
        case "lambda", "lambdafp":
            state.type = .lambda; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "mandellambda", "mandellambdafp":
            state.type = .lambda; state.julia = false
        case "manowarj", "manowarjfp":
            state.type = .manowar; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "manowar", "manowarfp":
            state.type = .manowar; state.julia = false
        case "spider", "spiderfp":
            state.type = .spider; state.julia = false
        case "barnsleym1", "barnsleym1fp":
            state.type = .barnsley1; state.julia = false
        case "barnsleyj1", "barnsleyj1fp":
            state.type = .barnsley1; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "barnsleym2", "barnsleym2fp":
            state.type = .barnsley2; state.julia = false
        case "barnsleyj2", "barnsleyj2fp":
            state.type = .barnsley2; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "barnsleym3", "barnsleym3fp":
            state.type = .barnsley3; state.julia = false
        case "barnsleyj3", "barnsleyj3fp":
            state.type = .barnsley3; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "magnet1m", "magnet1mfp":
            state.type = .magnet1; state.julia = false
        case "magnet1j", "magnet1jfp":
            state.type = .magnet1; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "magnet2m", "magnet2mfp":
            state.type = .magnet2; state.julia = false
        case "magnet2j", "magnet2jfp":
            state.type = .magnet2; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "sierpinski", "sierpinskifp":
            state.type = .sierpinski
        case "unity", "unityfp":
            state.type = .unity
        case "tetrate", "tetratefp":
            state.type = .tetrate
        case "marksmandel", "marksmandelfp":
            state.type = .marksMandel; state.julia = false
            if let e = p(2) { state.power = e }
        case "marksjulia", "marksjuliafp":
            state.type = .marksMandel; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
            if let e = p(2) { state.power = e }
        case "marksmandelpwr", "marksmandelpwrfp":
            state.type = .marksPwr; state.julia = false
        case "tims_error", "tim's_error", "timserror", "tims_errorfp":
            state.type = .timsError; state.julia = false
        case "manfn+zsqrd", "manfn+zsqrdfp":
            state.type = .manFnZsqrd; state.julia = false
        case "julfn+zsqrd", "julfn+zsqrdfp":
            state.type = .manFnZsqrd; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "manfn+exp", "manfn+expfp":
            state.type = .manFnExp; state.julia = false
        case "julfn+exp", "julfn+expfp":
            state.type = .manFnExp; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "dividebrot5":
            state.type = .dividebrot5
            if let a = p(0) { state.power = a }
        case "volterra-lotka", "volterralotka":
            state.type = .volterraLotka
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "escher_julia", "escherjulia":
            state.type = .escherJulia; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "lambdafn", "lambdatrigfp", "lambdatrig":
            state.type = .lambdaFn; state.julia = true
            if let a = p(0), let b = p(1) { state.juliaCX = a; state.juliaCY = b }
        case "mandelfn", "mandeltrigfp", "mandeltrig":
            state.type = .lambdaFn; state.julia = false
        case "formula":
            state.type = .formula
            if let n = entry.appOverrides["formula"] ?? entry.values["formulaname"] { state.formulaName = n }
            if let a = p(0) { state.juliaCX = a }; if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.formulaP2X = c }; if let d = p(3) { state.formulaP2Y = d }
        case "burningship", "burning_ship":
            state.type = .burningShip; state.julia = bool(entry.appOverrides["julia"])
        case "tricorn", "mandelbar":
            state.type = .tricorn; state.julia = bool(entry.appOverrides["julia"])
        case "lyapunov":
            state.type = .lyapunov
        case "henon":
            state.type = .henon
            if let a = p(0), let b = p(1) { state.attractorA = a; state.attractorB = b }
            else { state.applyAttractorDefaults() }
        case "dejong", "de_jong", "dejongattractor":
            state.type = .deJong; state.applyAttractorDefaults()
        case "hopalong":
            state.type = .hopalong; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
        case "martin":
            state.type = .martin; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
        case "gingerbreadman", "gingerbread":
            state.type = .gingerbread; state.applyAttractorDefaults()
        case "pickover":
            state.type = .pickover; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
            if let d = p(3) { state.attractorD = d }
        case "latoocarfian", "latoo", "latoocf":
            state.type = .latoocarfian; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
            if let d = p(3) { state.attractorD = d }
        case "chip":
            state.type = .chip; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
        case "quadruptwo":
            state.type = .quadruptwo; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
        case "threeply":
            state.type = .threeply; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
        case "kamtorus", "kamtorus3d":
            state.type = .kamtorus; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
        case "icons", "icons3d":
            state.type = .icons; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }   // λ
            if let b = p(1) { state.attractorB = b }   // α
            if let c = p(2) { state.attractorC = c }   // β
            if let d = p(3) { state.attractorD = d }   // γ
        case "clifford":
            state.type = .clifford; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
            if let d = p(3) { state.attractorD = d }
        case "ikeda":
            state.type = .ikeda; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
        case "tinkerbell":
            state.type = .tinkerbell; state.applyAttractorDefaults()
            if let a = p(0) { state.attractorA = a }
            if let b = p(1) { state.attractorB = b }
            if let c = p(2) { state.attractorC = c }
            if let d = p(3) { state.attractorD = d }
        case "lorenz":
            state.type = .lorenz; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }       // Fractint: params=[dt, a, b, c]
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "lorenz3d":
            state.type = .lorenz3d; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "lorenz3d1":
            state.type = .lorenz3d1; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "lorenz3d3":
            state.type = .lorenz3d3; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "lorenz3d4":
            state.type = .lorenz3d4; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "rossler3d", "rossler":
            state.type = .rossler3d; state.applyAttractorDefaults()
            if let a = p(1) { state.attractorA = a }
            if let b = p(2) { state.attractorB = b }
            if let c = p(3) { state.attractorC = c }
        case "ifs", "ifs3d":
            state.type = .ifs
            if let n = entry.appOverrides["ifs"] ?? entry.values["ifs"] { state.ifsName = n }
        case "lsystem", "lsys":
            state.type = .lsystem
            if let n = entry.appOverrides["lname"] ?? entry.values["lname"] { state.lsystemName = n }
            let itersStr = entry.appOverrides["iters"] ?? entry.values["params"]?.split(separator: "/").first.map(String.init)
            if let it = itersStr.flatMap({ Int($0) }) { state.lsystemIterations = max(0, min(it, 14)) }
        case "mandelbulb":
            state.type = .mandelbulb
        case "quaternionjulia", "quat", "quatjul", "quatfp", "quatjulfp":
            state.type = .quaternionJulia
            if let a = p(0) { state.juliaCX = a }; if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.quaternionCZ = c }; if let d = p(3) { state.quaternionCW = d }
            if let v = entry.appOverrides["cz"].flatMap({ Double($0) }) { state.quaternionCZ = v }
            if let v = entry.appOverrides["cw"].flatMap({ Double($0) }) { state.quaternionCW = v }
        case "hypercomplex", "hypercomplexj", "hypercomplexfp", "hypercomplexjfp":
            state.type = .hypercomplexJ
            if let a = p(0) { state.juliaCX = a }; if let b = p(1) { state.juliaCY = b }
            if let c = p(2) { state.quaternionCZ = c }; if let d = p(3) { state.quaternionCW = d }
        case "julibrot", "julibrotfp":
            state.type = .julibrot
            if let d = p(3) { state.quaternionCW = d }    // fixed c.y in our 3-D slice
        case "mandelbox":
            state.type = .mandelbox
            if let s = p(0) { state.power = max(-3.0, min(s, 4.0)) }    // scale
        case "bifurcation", "bif":
            state.type = .bifurcation
        default:
            state.type = .mandelbrot; state.julia = false
            notes.append("Fractal type “\(typeStr)” isn’t supported yet — loaded the location and palette as a Mandelbrot.")
        }
        if let v = entry.appOverrides["power"].flatMap({ Double($0) }) { state.power = v }
        if let v = entry.appOverrides["cx"].flatMap({ Double($0) }) { state.juliaCX = v }
        if let v = entry.appOverrides["cy"].flatMap({ Double($0) }) { state.juliaCY = v }
        if let v = entry.appOverrides["a"].flatMap({ Double($0) }) { state.attractorA = v }
        if let v = entry.appOverrides["b"].flatMap({ Double($0) }) { state.attractorB = v }
        if let v = entry.appOverrides["c"].flatMap({ Double($0) }) { state.attractorC = v }
        if let v = entry.appOverrides["d"].flatMap({ Double($0) }) { state.attractorD = v }
        if let v = entry.appOverrides["detail"].flatMap({ Double($0) }) { state.orbitDensity = min(max(v, 0), 1) }
        if let v = entry.appOverrides["seq"] { state.lyapunovSequence = v }
        // Fractint stores up to 4 fn names slash-separated in `function=`: sin/cos/sin/tan
        // (covers TRIG1/TRIG2/TRIG4 families). Fall back to per-slot keys for compatibility.
        let fnList = (entry.appOverrides["fn"] ?? entry.values["function"])?.split(separator: "/").map(String.init)
        if let list = fnList {
            if let f0 = list.first.flatMap({ TranscendentalFn.from(parName: $0) }) { state.transcendental = f0 }
            if list.count > 1, let f1 = TranscendentalFn.from(parName: list[1]) { state.transcendental2 = f1 }
            if list.count > 2, let f2 = TranscendentalFn.from(parName: list[2]) { state.transcendental3 = f2 }
            if list.count > 3, let f3 = TranscendentalFn.from(parName: list[3]) { state.transcendental4 = f3 }
        } else if let name = entry.values["function1"],
                  let fn = TranscendentalFn.from(parName: name) { state.transcendental = fn }
        if let n = entry.values["function2"].flatMap({ TranscendentalFn.from(parName: $0) }) { state.transcendental2 = n }
        if let n = entry.values["function3"].flatMap({ TranscendentalFn.from(parName: $0) }) { state.transcendental3 = n }
        if let n = entry.values["function4"].flatMap({ TranscendentalFn.from(parName: $0) }) { state.transcendental4 = n }

        // Location: prefer center-mag, then corners, else the type's home view.
        if let cm = entry.values["center-mag"]?.split(separator: "/").compactMap({ Double($0) }), cm.count >= 3 {
            state.centerX = cm[0]; state.centerY = cm[1]
            let mag = abs(cm[2])
            state.magnification = mag > 0 ? 1.25 * mag : 1.0          // our_mag = (baseHeight/2)·Mag_fractint
        } else if let cr = entry.values["corners"]?.split(separator: "/").compactMap({ Double($0) }), cr.count >= 4 {
            state.centerX = (cr[0] + cr[1]) / 2
            state.centerY = (cr[2] + cr[3]) / 2
            let h = abs(cr[3] - cr[2])
            state.magnification = h > 0 ? FractalState.baseHeight / h : 1.0
        } else {
            state.resetViewport()
        }

        if let mi = entry.values["maxiter"].flatMap({ Int($0) }) {
            state.maxIterations = max(16, min(mi, 1 << 20))
        }

        if let colors = entry.values["colors"] {
            if colors.hasPrefix("@") {
                let raw = String(colors.dropFirst())
                let base = ((raw as NSString).lastPathComponent as NSString).deletingPathExtension
                if let match = Palette.availableNames.first(where: { $0.caseInsensitiveCompare(base) == .orderedSame }) {
                    state.paletteName = match; state.useCustomPalette = false
                } else {
                    notes.append("Palette file “\(raw)” isn’t bundled — kept the current palette.")
                }
            } else if let decoded = decodeColors(colors) {
                state.customStops = (0..<256).map { ColorStop(position: Double($0) / 256.0, decoded[$0]) }
                state.useCustomPalette = true
                state.paletteEdited()
            }
        }

        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    // MARK: - Writing

    /// Build a `.par` file body holding a single entry for the current state.
    static func makeEntryText(name: String, state: FractalState) -> String {
        var fields: [String] = ["reset"]
        var appMarker: [String] = []

        switch state.type {
        case .mandelbrot:
            if state.julia {
                fields.append("type=julia")
                fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))")
            } else {
                fields.append("type=mandel")
            }
        case .multibrot:
            if state.julia {
                fields.append("type=julzpower")
                fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.power))/0")
            } else {
                fields.append("type=manzpower")
                fields.append("params=0/0/\(num(state.power))/0")
            }
        case .newton:
            fields.append("type=newton")
            fields.append("params=\(Int(min(8, max(2, state.power.rounded()))))")
        case .halley:
            fields.append("type=halley")
        case .complexNewton:
            fields.append("type=complexnewton")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
        case .cmplxMarks:
            fields.append(state.julia ? "type=cmplxmarksjul" : "type=cmplxmarksmand")
            if state.julia {
                fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            } else {
                fields.append("params=0/0/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            }
        // ---- fn-combination family ----
        case .fnPlusFnPix:
            fields.append("type=fn(z)+fn(pix)")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)")
        case .fnTimesFn:
            fields.append("type=fn*fn")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)")
        case .fnTimesZPlusZ:
            fields.append("type=fn*z+z")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            fields.append("function=\(state.transcendental.parName)")
        case .sqrFn:
            fields.append("type=sqr(fn)")
            fields.append("function=\(state.transcendental.parName)")
        case .sqrOneOverFn:
            fields.append("type=sqr(1/fn)")
            fields.append("function=\(state.transcendental.parName)")
        case .fnOfZSqr:
            fields.append("type=fn(z*z)")
            fields.append("function=\(state.transcendental.parName)")
        case .fnPlusFn:
            fields.append("type=fn+fn")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)")
        case .fnOrFn:
            fields.append(state.julia ? "type=julia(fn||fn)" : "type=mandel(fn||fn)")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.fnShift))/0")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)")
        case .lambdaFnOrFn:
            fields.append(state.julia ? "type=lambda(fn||fn)" : "type=manlam(fn||fn)")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.fnShift))/0")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)")
        case .popcornJul:
            fields.append("type=popcornjul")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            fields.append("function=\(state.transcendental.parName)/\(state.transcendental2.parName)/\(state.transcendental3.parName)/\(state.transcendental4.parName)")
        case .frothyBasin:
            fields.append("type=frothybasin")
            fields.append("params=1/0/\(num(state.juliaCX))/0")    // params[2] = A (= juliaCX in our model)
        case .juliaInverse:
            fields.append("type=julia_inverse")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/4/1024")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .plasma:
            fields.append("type=plasma")
            fields.append("params=\(num(state.power))/0/0/0")
        case .cellular:
            fields.append("type=cellular")
            fields.append("params=\(state.cellularInit)/\(state.cellularRule)/\(state.cellularType)/0")
        case .langtonAnt:
            fields.append("type=ant")
            fields.append("params=\(state.antRule)/\(state.antSteps)/1/1/\(state.antWrap ? 1 : 0)")
        case .dla:
            fields.append("type=diffusion")
            fields.append("params=\(state.dlaParticles)/\(state.dlaSeed)/0/0")
        case .dynamic:
            fields.append("type=dynamic")
            fields.append("params=50/\(num(state.attractorC))/\(num(state.attractorA))/\(num(state.attractorB))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .phoenix:
            fields.append(state.julia ? "type=phoenix" : "type=mandphoenix")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .lambda:
            fields.append(state.julia ? "type=lambda" : "type=mandellambda")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .manowar:
            fields.append(state.julia ? "type=manowarj" : "type=manowar")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .spider:
            fields.append("type=spider")
        case .barnsley1:
            fields.append(state.julia ? "type=barnsleyj1" : "type=barnsleym1")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .barnsley2:
            fields.append(state.julia ? "type=barnsleyj2" : "type=barnsleym2")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .barnsley3:
            fields.append(state.julia ? "type=barnsleyj3" : "type=barnsleym3")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .magnet1:
            fields.append(state.julia ? "type=magnet1j" : "type=magnet1m")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .magnet2:
            fields.append(state.julia ? "type=magnet2j" : "type=magnet2m")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
        case .sierpinski:
            fields.append("type=sierpinski")
        case .unity:
            fields.append("type=unity")
        case .tetrate:
            fields.append("type=tetrate")
        case .marksMandel:
            fields.append(state.julia ? "type=marksjulia" : "type=marksmandel")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.power))/0") }
            else           { fields.append("params=0/0/\(num(state.power))/0") }
        case .marksPwr:
            fields.append("type=marksmandelpwr")
            fields.append("function=\(state.transcendental.parName)")
            appMarker.append("fn=\(state.transcendental.parName)")
        case .timsError:
            fields.append("type=tim's_error")
            fields.append("function=\(state.transcendental.parName)")
            appMarker.append("fn=\(state.transcendental.parName)")
        case .manFnZsqrd:
            fields.append(state.julia ? "type=julfn+zsqrd" : "type=manfn+zsqrd")
            fields.append("function=\(state.transcendental.parName)")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
            appMarker.append("fn=\(state.transcendental.parName)")
        case .manFnExp:
            fields.append(state.julia ? "type=julfn+exp" : "type=manfn+exp")
            fields.append("function=\(state.transcendental.parName)")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
            appMarker.append("fn=\(state.transcendental.parName)")
        case .dividebrot5:
            fields.append("type=dividebrot5")
            fields.append("params=\(num(state.power))/0")
        case .volterraLotka:
            fields.append("type=volterra-lotka")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))")
        case .escherJulia:
            fields.append("type=escher_julia")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))")
        case .lambdaFn:
            fields.append(state.julia ? "type=lambdafn" : "type=mandelfn")
            fields.append("function=\(state.transcendental.parName)")
            if state.julia { fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))") }
            appMarker.append("fn=\(state.transcendental.parName)")
        case .formula:
            fields.append("type=formula"); fields.append("formulaname=\(state.formulaName)")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.formulaP2X))/\(num(state.formulaP2Y))")
            appMarker.append("formula=\(state.formulaName)")
        case .burningShip, .tricorn:
            fields.append("type=mandel")            // closest type Fractint can render
            appMarker.append("type=\(state.type == .burningShip ? "burningship" : "tricorn")")
            if state.julia {
                appMarker.append("julia=1")
                appMarker.append("cx=\(num(state.juliaCX))")
                appMarker.append("cy=\(num(state.juliaCY))")
            }
        case .lyapunov:
            fields.append("type=mandel")            // Fractint's lyapunov param encoding differs; our marker carries it
            appMarker.append("type=lyapunov"); appMarker.append("seq=\(state.lyapunovSequenceClean)")
        case .henon:
            fields.append("type=henon")             // Fractint has this one
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))")
            appMarker.append("type=henon")
            appMarker.append("a=\(num(state.attractorA))"); appMarker.append("b=\(num(state.attractorB))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .ifs:
            fields.append("type=ifs"); fields.append("ifs=\(state.ifsName)")
            appMarker.append("type=ifs"); appMarker.append("ifs=\(state.ifsName)")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lsystem:
            fields.append("type=lsystem"); fields.append("lname=\(state.lsystemName)"); fields.append("params=\(state.lsystemIterations)")
            appMarker.append("type=lsystem"); appMarker.append("lname=\(state.lsystemName)"); appMarker.append("iters=\(state.lsystemIterations)")
        case .mandelbulb:
            fields.append("type=mandel")            // no Fractint built-in for the Mandelbulb
            appMarker.append("type=mandelbulb"); appMarker.append("power=\(num(state.power))")
        case .quaternionJulia:
            fields.append("type=quatjul")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.quaternionCZ))/\(num(state.quaternionCW))")
            appMarker.append("type=quaternionjulia")
            appMarker.append("cx=\(num(state.juliaCX))"); appMarker.append("cy=\(num(state.juliaCY))")
            appMarker.append("cz=\(num(state.quaternionCZ))"); appMarker.append("cw=\(num(state.quaternionCW))")
        case .hypercomplexJ:
            fields.append("type=hypercomplexj")
            fields.append("params=\(num(state.juliaCX))/\(num(state.juliaCY))/\(num(state.quaternionCZ))/\(num(state.quaternionCW))")
        case .julibrot:
            fields.append("type=julibrot")
            fields.append("params=0/0/0/\(num(state.quaternionCW))")    // fixed c.y for our 3-D slice
        case .mandelbox:
            fields.append("type=mandel")            // no Fractint built-in for Mandelbox
            appMarker.append("type=mandelbox"); appMarker.append("scale=\(num(state.power))")
        case .hopalong:
            fields.append("type=hopalong")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .martin:
            fields.append("type=martin")
            fields.append("params=\(num(state.attractorA))/0/0/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .gingerbread:
            fields.append("type=gingerbreadman")
            fields.append("params=0/0/0/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .pickover:
            fields.append("type=pickover")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .latoocarfian:
            fields.append("type=latoocarfian")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .chip:
            fields.append("type=chip")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .quadruptwo:
            fields.append("type=quadruptwo")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .threeply:
            fields.append("type=threeply")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/0")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .kamtorus:
            fields.append("type=kamtorus")
            fields.append("params=\(num(state.attractorA))/0.05/1.5/150")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .icons:
            fields.append("type=icons")
            fields.append("params=\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))/\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .clifford:
            fields.append("type=mandel")            // non-Fractint — marker carries it
            appMarker.append("type=clifford")
            appMarker.append("a=\(num(state.attractorA))"); appMarker.append("b=\(num(state.attractorB))")
            appMarker.append("c=\(num(state.attractorC))"); appMarker.append("d=\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .ikeda:
            fields.append("type=mandel")
            appMarker.append("type=ikeda")
            appMarker.append("a=\(num(state.attractorA))"); appMarker.append("b=\(num(state.attractorB))")
            appMarker.append("c=\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .tinkerbell:
            fields.append("type=mandel")
            appMarker.append("type=tinkerbell")
            appMarker.append("a=\(num(state.attractorA))"); appMarker.append("b=\(num(state.attractorB))")
            appMarker.append("c=\(num(state.attractorC))"); appMarker.append("d=\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lorenz:
            fields.append("type=lorenz")
            fields.append("params=0.02/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lorenz3d:
            fields.append("type=lorenz3d")
            fields.append("params=0.02/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lorenz3d1:
            fields.append("type=lorenz3d1")
            fields.append("params=0.02/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lorenz3d3:
            fields.append("type=lorenz3d3")
            fields.append("params=0.02/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .lorenz3d4:
            fields.append("type=lorenz3d4")
            fields.append("params=0.02/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .rossler3d:
            fields.append("type=rossler3d")
            fields.append("params=0.04/\(num(state.attractorA))/\(num(state.attractorB))/\(num(state.attractorC))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .deJong:
            fields.append("type=mandel")            // de Jong has no Fractint built-in
            appMarker.append("type=dejong")
            appMarker.append("a=\(num(state.attractorA))"); appMarker.append("b=\(num(state.attractorB))")
            appMarker.append("c=\(num(state.attractorC))"); appMarker.append("d=\(num(state.attractorD))")
            appMarker.append("detail=\(num(state.orbitDensity))")
        case .bifurcation:
            fields.append("type=bifurcation")       // Fractint has this one
            appMarker.append("type=bifurcation"); appMarker.append("detail=\(num(state.orbitDensity))")
        }

        fields.append("center-mag=\(num(state.centerX))/\(num(state.centerY))/\(num(0.8 * state.magnification))")
        if state.type.usesIterations { fields.append("maxiter=\(state.maxIterations)") }
        fields.append("float=y")

        let colorsField: String
        if !state.useCustomPalette,
           Palette.availableNames.contains(where: { $0.caseInsensitiveCompare(state.paletteName) == .orderedSame }) {
            colorsField = "colors=@\(state.paletteName).map"
        } else {
            let palette = state.useCustomPalette ? Palette.interpolated(stops: state.customStops)
                                                 : Palette.named(state.paletteName).colors
            colorsField = "colors=" + encodeColors(palette)
        }

        var out = sanitizeName(name) + " {"
        if !appMarker.isEmpty { out += " ; fractal-app: " + appMarker.joined(separator: " ") }
        out += "\n  " + fields.joined(separator: " ")
        out += "\n  " + wrap(colorsField)
        out += "\n  }\n"
        return out
    }

    // MARK: - colors codec (Fractint 6-bit DAC encoding)

    private static let alpha64 = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_`abcdefghijklmnopqrstuvwxyz")
    private static let alpha64Index: [Character: Int] = {
        var m: [Character: Int] = [:]; for (i, c) in alpha64.enumerated() { m[c] = i }; return m
    }()

    /// Decode a Fractint `colors=` string into 256 RGB entries. `<n>` runs are
    /// linearly interpolated; short strings are padded with the last colour.
    static func decodeColors(_ s: String) -> [SIMD3<UInt8>]? {
        let chars = Array(s)
        var out: [SIMD3<UInt8>] = []
        var i = 0
        func read6() -> Int? { guard i < chars.count, let v = alpha64Index[chars[i]] else { return nil }; i += 1; return v }
        func readColor() -> SIMD3<UInt8>? {
            guard let r = read6(), let g = read6(), let b = read6() else { return nil }
            return SIMD3(UInt8(min(255, r << 2)), UInt8(min(255, g << 2)), UInt8(min(255, b << 2)))
        }
        while out.count < 256, i < chars.count {
            if chars[i] == "<" {
                i += 1
                var n = 0
                while i < chars.count, chars[i].isNumber, let d = chars[i].wholeNumberValue { n = n * 10 + d; i += 1 }
                guard i < chars.count, chars[i] == ">" else { break }
                i += 1
                guard let next = readColor(), let prev = out.last else { break }
                if n > 0 {
                    for k in 1...n where out.count < 256 {
                        out.append(lerpRGB(prev, next, Double(k) / Double(n + 1)))
                    }
                }
                if out.count < 256 { out.append(next) }
            } else if let c = readColor() {
                out.append(c)
            } else {
                i += 1
            }
        }
        guard !out.isEmpty else { return nil }
        while out.count < 256 { out.append(out.last!) }
        return Array(out.prefix(256))
    }

    /// Encode 256 RGB entries as a Fractint `colors=` value (uncompressed).
    static func encodeColors(_ entries: [SIMD3<UInt8>]) -> String {
        var s = ""
        s.reserveCapacity(768)
        for c in entries.prefix(256) {
            s.append(alpha64[Int(c.x) >> 2]); s.append(alpha64[Int(c.y) >> 2]); s.append(alpha64[Int(c.z) >> 2])
        }
        if entries.count < 256 {
            let last = entries.last ?? SIMD3(0, 0, 0)
            for _ in entries.count..<256 { s.append(alpha64[Int(last.x) >> 2]); s.append(alpha64[Int(last.y) >> 2]); s.append(alpha64[Int(last.z) >> 2]) }
        }
        return s
    }

    private static func lerpRGB(_ a: SIMD3<UInt8>, _ b: SIMD3<UInt8>, _ f: Double) -> SIMD3<UInt8> {
        func ch(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8((Double(x) + (Double(y) - Double(x)) * f).rounded()) }
        return SIMD3(ch(a.x, b.x), ch(a.y, b.y), ch(a.z, b.z))
    }

    // MARK: - Helpers

    /// Shortest %g representation that round-trips the value.
    private static func num(_ x: Double) -> String {
        for d in 6...17 {
            let s = String(format: "%.\(d)g", x)
            if Double(s) == x { return s }
        }
        return String(format: "%.17g", x)
    }

    private static func sanitizeName(_ n: String) -> String {
        let cleaned = n.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Fractal" : cleaned
    }

    /// Wrap a long `keyword=…` field across `\`-continued lines (~70 chars/line;
    /// continuation lines are indented — Fractint strips their leading whitespace).
    private static func wrap(_ field: String) -> String {
        guard field.count > 72 else { return field }
        var lines: [String] = []
        var idx = field.startIndex
        var first = true
        while idx < field.endIndex {
            let len = first ? 70 : 68
            let end = field.index(idx, offsetBy: len, limitedBy: field.endIndex) ?? field.endIndex
            lines.append((first ? "" : "  ") + String(field[idx..<end]))
            idx = end; first = false
        }
        return lines.joined(separator: "\\\n")
    }
}
