//
//  LSystemLibrary.swift
//  Loads Fractint `.l` L-system files bundled in Resources, expands the rewrite
//  string, and walks a turtle to produce line segments.
//
//  `.l` format: `Name { Angle n  Axiom <str>  <c>=<rhs>  … }` — `Angle n` means
//  the turn angle is 360/n degrees. Symbols are treated case-insensitively.
//  Turtle commands supported: F D f (draw forward), G M g m (move, no draw),
//  + - (turn ± angle), | (turn 180°), ! (swap +/-), [ ] (push/pop),
//  \nn /nn (turn ± nn degrees), @[I][Q]nn (scale the step). Anything else is a no-op.
//

import Foundation
import CoreGraphics
import simd

struct LSystem {
    var angleDegrees: Double
    var axiom: String                       // lowercased
    var rules: [Character: String]          // lowercased keys & values
}

enum LSystemLibrary {

    /// Bundled + user-loaded entries, deduped and alphabetised (with `koch1` pinned first).
    static var availableNames: [String] {
        var names = Array(Set(library.keys).union(userLibrary.keys)).sorted()
        if let i = names.firstIndex(of: "koch1") { names.remove(at: i); names.insert("koch1", at: 0) }
        return names.isEmpty ? ["koch1"] : names
    }

    static func lsystem(named name: String) -> LSystem {
        let lc = name.lowercased()
        return userLibrary[lc] ?? library[lc] ?? library["koch1"] ?? fallback
    }

    /// L-systems loaded at runtime from an external `.l`/`.lsys` file. Persists for the
    /// app's lifetime only — drop the file again on next launch.
    private static var userLibrary: [String: LSystem] = [:]

    /// Parse an external Fractint `.l`/`.lsys` file and add its entries to the user pool.
    /// Returns the names that were loaded (lowercased, matching the picker keys).
    @discardableResult
    static func loadExternal(_ url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var added: [String] = []
        for (name, lines) in blocks(text) {
            guard let ls = parseEntry(lines) else { continue }
            let lc = name.lowercased()
            userLibrary[lc] = ls
            added.append(lc)
        }
        return added
    }

    // MARK: Render (expand + walk turtle)

    private static let maxStringLength = 4_000_000
    private static let maxSegments     = 4_000_000

    /// Returns the line-segment endpoints (`SIMD3<Float>` = `(x, y, branchDepth)`,
    /// 2 vertices per segment) and the bounding box.
    static func render(named name: String, iterations: Int) -> (vertices: [SIMD3<Float>], bounds: CGRect) {
        let ls = lsystem(named: name)
        let s = expand(ls, iterations: max(0, min(iterations, 16)))
        return walk(s, angleDegrees: ls.angleDegrees)
    }

    static func homeViewport(named name: String, iterations: Int) -> (centerX: Double, centerY: Double, magnification: Double) {
        let b = render(named: name, iterations: iterations).bounds
        let w = max(b.width, 1e-3), h = max(b.height, 1e-3)
        let extent = max(h, w * 0.65) * 1.15
        return (Double(b.midX), Double(b.midY), FractalState.baseHeight / extent)
    }

    private static func expand(_ ls: LSystem, iterations: Int) -> String {
        var s = ls.axiom
        for _ in 0..<iterations {
            var out = ""
            out.reserveCapacity(min(s.count * 4, maxStringLength))
            for c in s {
                if let r = ls.rules[c] { out += r } else { out.append(c) }
                if out.count >= maxStringLength { return out }
            }
            s = out
        }
        return s
    }

    private static func walk(_ s: String, angleDegrees: Double) -> (vertices: [SIMD3<Float>], bounds: CGRect) {
        let chars = Array(s)
        // SIMD3 per vertex: (x, y, depthIndex). depthIndex = current bracket-stack depth,
        // so each "branch level" gets a distinct colour band in the line fragment shader.
        var verts: [SIMD3<Float>] = []
        struct TState { var x, y, heading, dir, step: Double }
        var t = TState(x: 0, y: 0, heading: 0, dir: 1, step: 1)
        var stack: [TState] = []
        var minX = 0.0, minY = 0.0, maxX = 0.0, maxY = 0.0
        var maxDepth = 0
        let d2r = Double.pi / 180.0

        func track(_ x: Double, _ y: Double) { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
        func forward(draw: Bool) {
            let nx = t.x + t.step * cos(t.heading * d2r), ny = t.y + t.step * sin(t.heading * d2r)
            if draw {
                let d = Float(stack.count)
                verts.append(SIMD3(Float(t.x),  Float(t.y),  d))
                verts.append(SIMD3(Float(nx),   Float(ny),   d))
            }
            t.x = nx; t.y = ny; track(nx, ny)
        }
        // read a run of [0-9.] starting at i; returns (value, charsConsumed)
        func readNumber(_ i: Int) -> (Double, Int) {
            var j = i, str = ""
            while j < chars.count, chars[j].isNumber || chars[j] == "." { str.append(chars[j]); j += 1 }
            return (Double(str) ?? 0, j - i)
        }

        var i = 0
        while i < chars.count, verts.count < maxSegments * 2 {
            let c = chars[i]; i += 1
            switch c {
            case "f", "d": forward(draw: true)
            case "g", "m": forward(draw: false)
            case "+": t.heading += t.dir * angleDegrees
            case "-": t.heading -= t.dir * angleDegrees
            case "|": t.heading += 180
            case "!": t.dir = -t.dir
            case "[": stack.append(t); maxDepth = max(maxDepth, stack.count)
            case "]": if let p = stack.popLast() { t = p }
            case "\\": let (v, n) = readNumber(i); t.heading += v; i += n
            case "/":  let (v, n) = readNumber(i); t.heading -= v; i += n
            case "@":
                var inv = false, sqrtIt = false, j = i
                while j < chars.count, chars[j] == "i" || chars[j] == "q" {
                    if chars[j] == "i" { inv = true } else { sqrtIt = true }; j += 1
                }
                let (v, n) = readNumber(j); var f = v
                if sqrtIt { f = (f > 0 ? f.squareRoot() : 1) }
                if inv && f != 0 { f = 1 / f }
                if f > 0, f.isFinite { t.step *= f }
                i = j + n
            case "c", ">", "<": let (_, n) = readNumber(i); i += n      // colour commands — consume any arg, ignore
            default: break                                              // letters used as variables, etc.
            }
        }
        let rect = (maxX > minX || maxY > minY)
            ? CGRect(x: minX, y: minY, width: max(maxX - minX, 1e-3), height: max(maxY - minY, 1e-3))
            : CGRect(x: -1, y: -1, width: 2, height: 2)
        return (verts, rect)
    }

    // MARK: Parsing the bundled .l files

    private static let library: [String: LSystem] = {
        var result: [String: LSystem] = [:]
        // Bundled as ".lsys" — ".l" is treated as a lex/flex source by Xcode's build system.
        for url in Bundle.main.urls(forResourcesWithExtension: "lsys", subdirectory: nil) ?? [] {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (name, lines) in blocks(text) {
                guard let ls = parseEntry(lines) else { continue }
                result[name.lowercased()] = ls
            }
        }
        return result
    }()

    private static func parseEntry(_ lines: [String]) -> LSystem? {
        var angleDiv = 4.0, axiom = ""
        var rules: [Character: String] = [:]
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("angle") {
                let digits = line.drop(while: { !($0.isNumber || $0 == ".") }).prefix(while: { $0.isNumber || $0 == "." })
                if let v = Double(String(digits)), v != 0 { angleDiv = v }
            } else if lower.hasPrefix("axiom") {
                axiom = String(line.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: " =;\t")).lowercased()
            } else if let eq = line.firstIndex(of: "=") {
                let lhs = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                guard let key = lhs.first, lhs.count == 1 else { continue }
                let rhs = String(line[line.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \";\t")).lowercased()
                rules[key] = rhs
            }
        }
        guard !axiom.isEmpty else { return nil }
        return LSystem(angleDegrees: 360.0 / angleDiv, axiom: axiom, rules: rules)
    }

    /// Split `Name { … }` blocks (`;` comments, `\` continuation); returns the body's lines.
    private static func blocks(_ text: String) -> [(name: String, lines: [String])] {
        var logical: [String] = []
        var pending = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if let semi = line.firstIndex(of: ";") { line = String(line[..<semi]) }
            let rt = String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
            if rt.hasSuffix("\\") { pending += rt.dropLast() }
            else { pending += line; logical.append(pending); pending = "" }
        }
        if !pending.isEmpty { logical.append(pending) }

        var out: [(name: String, lines: [String])] = []
        var i = 0
        while i < logical.count {
            guard let brace = logical[i].firstIndex(of: "{") else { i += 1; continue }
            let name = String(logical[i][..<brace]).trimmingCharacters(in: .whitespaces)
            var lines: [String] = []
            let after = String(logical[i][logical[i].index(after: brace)...])
            var closed = false
            if let close = after.firstIndex(of: "}") { lines.append(String(after[..<close])); closed = true }
            else { lines.append(after) }
            i += 1
            while !closed, i < logical.count {
                if let close = logical[i].firstIndex(of: "}") { lines.append(String(logical[i][..<close])); closed = true }
                else { lines.append(logical[i]) }
                i += 1
            }
            if !name.isEmpty { out.append((name: name, lines: lines)) }
        }
        return out
    }

    /// Used if no `.l` resources are bundled (the classic Koch snowflake side).
    static let fallback = LSystem(angleDegrees: 60, axiom: "f--f--f", rules: ["f": "f+f--f+f"])
}
