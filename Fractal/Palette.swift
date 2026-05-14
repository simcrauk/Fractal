//
//  Palette.swift
//  A 256-entry RGB colour map, loaded from a Fractint `.map` file bundled in
//  Resources, or a procedural fallback if none are found.
//
//  `.map` format: one "R G B" triple (0–255) per line, optionally followed by a
//  comment; up to 256 lines. Shorter files are padded with their last colour.
//

import Foundation

struct Palette: Identifiable, Hashable {
    /// Bundle resource name (the `.map` filename without extension), e.g. "default".
    let name: String
    /// 256 RGB entries.
    let colors: [SIMD3<UInt8>]

    var id: String { name }

    /// A human-friendly label derived from the filename.
    var displayName: String {
        name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    // MARK: Loading

    /// Names of every bundled `.map` palette, sorted, with "default" first.
    static let availableNames: [String] = {
        let urls = Bundle.main.urls(forResourcesWithExtension: "map", subdirectory: nil) ?? []
        var names = urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
        if let i = names.firstIndex(of: "default") {
            names.remove(at: i)
            names.insert("default", at: 0)
        }
        return names.isEmpty ? [fallback.name] : names
    }()

    /// Load a bundled palette by name; falls back to the procedural palette.
    static func named(_ name: String) -> Palette {
        guard let url = Bundle.main.url(forResource: name, withExtension: "map"),
              let colors = parse(contentsOf: url) else {
            return fallback
        }
        return Palette(name: name, colors: colors)
    }

    private static func parse(contentsOf url: URL) -> [SIMD3<UInt8>]? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var colors: [SIMD3<UInt8>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 3,
                  let r = UInt8(fields[0]), let g = UInt8(fields[1]), let b = UInt8(fields[2])
            else { continue }
            colors.append(SIMD3(r, g, b))
            if colors.count == 256 { break }
        }
        guard !colors.isEmpty else { return nil }
        while colors.count < 256 { colors.append(colors.last!) }
        return colors
    }

    // MARK: Gradient (editable) palettes

    /// Sample a gradient given by control points into 256 cyclic entries
    /// (linear interpolation in sRGB; the segment from the last stop wraps
    /// back to the first).
    static func interpolated(stops: [ColorStop]) -> [SIMD3<UInt8>] {
        let pts = stops.sorted { $0.position < $1.position }
        guard let first = pts.first else { return fallback.colors }
        if pts.count == 1 { return [SIMD3<UInt8>](repeating: first.rgb8, count: 256) }

        func lerp(_ a: ColorStop, _ b: ColorStop, _ f: Double) -> SIMD3<UInt8> {
            let g = min(max(f, 0), 1)
            let r = a.red   + (b.red   - a.red)   * g
            let gr = a.green + (b.green - a.green) * g
            let bl = a.blue  + (b.blue  - a.blue)  * g
            return SIMD3(UInt8((r * 255).rounded()), UInt8((gr * 255).rounded()), UInt8((bl * 255).rounded()))
        }

        return (0..<256).map { i -> SIMD3<UInt8> in
            let t = Double(i) / 256.0
            // find the segment [lo, hi] containing t, treating the list as cyclic
            if t < first.position {
                // wrap segment: last -> first (spanning the 1.0/0.0 boundary)
                let last = pts.last!
                let span = (1.0 - last.position) + first.position
                let f = span > 0 ? (t + 1.0 - last.position) / span : 0
                return lerp(last, first, f)
            }
            for k in 0..<pts.count {
                let lo = pts[k]
                let hi = k + 1 < pts.count ? pts[k + 1] : nil
                if let hi, t < hi.position {
                    let span = hi.position - lo.position
                    return lerp(lo, hi, span > 0 ? (t - lo.position) / span : 0)
                }
                if hi == nil {  // t >= last stop: wrap to first
                    let span = (1.0 - lo.position) + first.position
                    return lerp(lo, first, span > 0 ? (t - lo.position) / span : 0)
                }
            }
            return first.rgb8
        }
    }

    /// Seed a small set of gradient stops by sampling a bundled `.map` palette.
    static func stops(samplingMap name: String, count: Int = 8) -> [ColorStop] {
        let colors = named(name).colors
        let n = max(2, count)
        return (0..<n).map { i in
            let pos = Double(i) / Double(n)
            let idx = min(255, Int((pos * 256).rounded(.down)))
            return ColorStop(position: pos, colors[idx])
        }
    }

    // MARK: Fallback

    /// A smooth procedural rainbow, used if no `.map` resources are bundled.
    static let fallback: Palette = {
        let tau = 2.0 * Double.pi
        let colors = (0..<256).map { i -> SIMD3<UInt8> in
            let t = Double(i) / 256.0
            func ch(_ phase: Double) -> UInt8 {
                UInt8((0.5 + 0.5 * cos(tau * (t + phase))) * 255.0)
            }
            return SIMD3(ch(0.0), ch(0.33), ch(0.67))
        }
        return Palette(name: "rainbow", colors: colors)
    }()
}
