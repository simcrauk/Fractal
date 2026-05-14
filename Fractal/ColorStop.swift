//
//  ColorStop.swift
//  One control point of an editable gradient palette: a position in [0,1] and
//  an sRGB colour. The gradient is sampled cyclically into 256 entries for the
//  palette texture (see Palette.interpolated).
//

import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

struct ColorStop: Identifiable, Equatable {
    let id: UUID
    var position: Double          // 0...1
    var red: Double               // 0...1, sRGB
    var green: Double
    var blue: Double

    init(id: UUID = UUID(), position: Double, red: Double, green: Double, blue: Double) {
        self.id = id
        self.position = min(max(position, 0), 1)
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    init(id: UUID = UUID(), position: Double, _ rgb: SIMD3<UInt8>) {
        self.init(id: id, position: position,
                  red: Double(rgb.x) / 255, green: Double(rgb.y) / 255, blue: Double(rgb.z) / 255)
    }

    var rgb8: SIMD3<UInt8> {
        SIMD3(UInt8((red * 255).rounded()), UInt8((green * 255).rounded()), UInt8((blue * 255).rounded()))
    }

    var color: Color {
        get { Color(.sRGB, red: red, green: green, blue: blue) }
        set {
            #if canImport(AppKit)
            if let ns = NSColor(newValue).usingColorSpace(.sRGB) {
                red = Double(ns.redComponent); green = Double(ns.greenComponent); blue = Double(ns.blueComponent)
                return
            }
            #endif
            let r = newValue.resolve(in: EnvironmentValues())
            red = Double(r.red); green = Double(r.green); blue = Double(r.blue)
        }
    }

    /// A pleasant default gradient (the classic "Pickover" deep-zoom palette stops).
    static let defaultStops: [ColorStop] = [
        ColorStop(position: 0.0,   red: 0.00, green: 0.027, blue: 0.392),
        ColorStop(position: 0.16,  red: 0.125, green: 0.420, blue: 0.796),
        ColorStop(position: 0.42,  red: 0.929, green: 1.0,   blue: 1.0),
        ColorStop(position: 0.6425, red: 1.0,  green: 0.667, blue: 0.0),
        ColorStop(position: 0.8575, red: 0.0,  green: 0.008, blue: 0.0),
    ]
}
