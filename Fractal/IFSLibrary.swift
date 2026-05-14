//
//  IFSLibrary.swift
//  Loads Fractint `.ifs` files (iterated function systems) bundled in Resources.
//  Each entry is `Name { rows of "a b c d e f p" }` (2-D affine maps + probability);
//  3-D entries (13 numbers/row, name tagged "(3D)") are skipped.
//
//  An IFS is rendered with the orbit-accumulation pipeline (the "chaos game"):
//  pick a map by probability, apply it, splat the point.
//

import Foundation
import CoreGraphics

/// One affine map of an IFS: (x,y) → (a·x + b·y + e, c·x + d·y + f), chosen with probability `prob`.
struct IFSMap { var a, b, c, d, e, f, prob: Float }

enum IFSLibrary {

    /// Names of bundled + user-loaded 2-D IFS entries, sorted ("fern" pinned first).
    static var availableNames: [String] {
        var names = Array(Set(library.keys).union(userLibrary.keys)).sorted()
        if let i = names.firstIndex(of: "fern") { names.remove(at: i); names.insert("fern", at: 0) }
        return names.isEmpty ? ["fern"] : names
    }

    /// The maps for a named IFS (user pool takes precedence; falls back to the Barnsley fern).
    static func maps(named name: String) -> [IFSMap] {
        userLibrary[name] ?? library[name] ?? library["fern"] ?? fallbackFern
    }

    /// IFS entries loaded at runtime from external `.ifs` files. Process-lifetime only.
    private static var userLibrary: [String: [IFSMap]] = [:]

    /// Parse an external `.ifs` file and add its 2-D entries to the user pool.
    @discardableResult
    static func loadExternal(_ url: URL) throws -> [String] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var added: [String] = []
        for (name, rows) in parse(text) where !name.lowercased().contains("3d") {
            let maps = rows.compactMap { row -> IFSMap? in
                guard row.count >= 7 else { return nil }
                return IFSMap(a: row[0], b: row[1], c: row[2], d: row[3], e: row[4], f: row[5], prob: row[6])
            }
            if maps.count >= 2 {
                userLibrary[name] = maps
                boundsCache[name] = nil           // force recompute on next homeViewport
                added.append(name)
            }
        }
        return added
    }

    /// A sensible (centerX, centerY, magnification) to frame the named IFS.
    static func homeViewport(named name: String) -> (centerX: Double, centerY: Double, magnification: Double) {
        let b = bounds(named: name)
        let w = max(b.width, 1e-3), h = max(b.height, 1e-3)
        let extent = max(h, w * 0.65) * 1.15                 // give the width room too, + margin
        return (Double(b.midX), Double(b.midY), FractalState.baseHeight / extent)
    }

    // MARK: Implementation

    private static var boundsCache: [String: CGRect] = [:]

    /// Bounding box of the attractor, estimated by a short CPU chaos game.
    private static func bounds(named name: String) -> CGRect {
        if let cached = boundsCache[name] { return cached }
        let m = maps(named: name)
        var minX = Float.greatestFiniteMagnitude, minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude, maxY = -Float.greatestFiniteMagnitude
        var x: Float = 0, y: Float = 0
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rand01() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        let cum = cumulativeProbs(m)
        for i in 0..<20_000 {
            let r = rand01()
            var k = 0; while k < m.count - 1 && r >= cum[k] { k += 1 }
            let map = m[k]
            (x, y) = (map.a * x + map.b * y + map.e, map.c * x + map.d * y + map.f)
            if i > 50 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        let rect = (maxX > minX && maxY > minY)
            ? CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
            : CGRect(x: -1, y: -1, width: 2, height: 2)
        boundsCache[name] = rect
        return rect
    }

    /// Normalised cumulative probabilities (last entry == 1.0).
    static func cumulativeProbs(_ maps: [IFSMap]) -> [Float] {
        let total = max(maps.reduce(Float(0)) { $0 + max($1.prob, 0) }, 1e-6)
        var acc: Float = 0
        var out = maps.map { acc += max($0.prob, 0) / total; return acc }
        if !out.isEmpty { out[out.count - 1] = 1.0 }
        return out
    }

    private static let library: [String: [IFSMap]] = {
        var result: [String: [IFSMap]] = [:]
        for url in Bundle.main.urls(forResourcesWithExtension: "ifs", subdirectory: nil) ?? [] {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (name, rows) in parse(text) where !name.lowercased().contains("3d") {
                let maps = rows.compactMap { row -> IFSMap? in
                    guard row.count >= 7 else { return nil }
                    return IFSMap(a: row[0], b: row[1], c: row[2], d: row[3], e: row[4], f: row[5], prob: row[6])
                }
                if maps.count >= 2 { result[name] = maps }
            }
        }
        return result
    }()

    /// Parse `Name { rows of numbers }` blocks (`;` comments, `\` continuation).
    private static func parse(_ text: String) -> [(name: String, rows: [[Float]])] {
        // join continuations / strip comments → logical lines
        var logical: [String] = []
        var pending = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if let semi = line.firstIndex(of: ";") { line = String(line[..<semi]) }
            line = line.replacingOccurrences(of: "\t", with: " ")
            let rt = String(line.reversed().drop(while: { $0 == " " }).reversed())
            if rt.hasSuffix("\\") { pending += rt.dropLast() }
            else { pending += line; logical.append(pending); pending = "" }
        }
        if !pending.isEmpty { logical.append(pending) }

        var entries: [(name: String, rows: [[Float]])] = []
        var i = 0
        while i < logical.count {
            guard let brace = logical[i].firstIndex(of: "{") else { i += 1; continue }
            let name = String(logical[i][..<brace]).trimmingCharacters(in: .whitespaces)
            var body = String(logical[i][logical[i].index(after: brace)...])
            var closed = false
            if let close = body.firstIndex(of: "}") { body = String(body[..<close]); closed = true }
            i += 1
            while !closed, i < logical.count {
                if let close = logical[i].firstIndex(of: "}") { body += " " + String(logical[i][..<close]); closed = true }
                else { body += " " + logical[i] }
                i += 1
            }
            // body is one numeric blob; only accept it if it chunks evenly into 7-number (2-D) rows
            let nums = body.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Float($0) }
            var rows: [[Float]] = []
            if nums.count >= 7, nums.count % 7 == 0 {
                var j = 0
                while j + 7 <= nums.count { rows.append(Array(nums[j..<(j + 7)])); j += 7 }
            }
            if !name.isEmpty, !rows.isEmpty { entries.append((name: name, rows: rows)) }
        }
        return entries
    }

    /// Used if no `.ifs` resources are bundled.
    static let fallbackFern: [IFSMap] = [
        IFSMap(a: 0,    b: 0,    c: 0,    d: 0.16, e: 0, f: 0,   prob: 0.01),
        IFSMap(a: 0.85, b: 0.04, c: -0.04, d: 0.85, e: 0, f: 1.6, prob: 0.85),
        IFSMap(a: 0.20, b: -0.26, c: 0.23, d: 0.22, e: 0, f: 1.6, prob: 0.07),
        IFSMap(a: -0.15, b: 0.28, c: 0.26, d: 0.24, e: 0, f: 0.44, prob: 0.07),
    ]
}
