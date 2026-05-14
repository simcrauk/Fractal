//
//  AboutWindow.swift
//  Custom About panel — shown from the standard ⌘-? path / the app menu's
//  "About Fractal" item. Uses a SwiftUI hosting view inside a small AppKit
//  window so it can live independently of the main WindowGroup.
//

import AppKit
import SwiftUI

enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingView(rootView: AboutView())
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        w.title = "About Fractal"
        w.contentView = hosting
        w.center()
        w.isReleasedWhenClosed = false
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            // Stylised "fractal" icon (SF Symbol stand-in until we ship a proper .icns).
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.purple, .blue, .indigo],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 144, height: 144)
                Image(systemName: "circle.hexagongrid.circle.fill")
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 88, height: 88)
                    .foregroundStyle(.white.opacity(0.95))
            }
            .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 6)
            .padding(.top, 8)

            Text("Fractal").font(.system(size: 28, weight: .bold))
            Text("Version \(Self.versionString)")
                .font(.caption).foregroundStyle(.secondary)

            Text("""
                A macOS port of Fractint's catalogue — the full ~80-family classic
                set of escape-time, root-finder, strange-attractor, chaos-game,
                L-system, raymarched 3-D, and standalone-simulation fractals,
                rendered in Metal with deep-zoom precision.
                """)
                .font(.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)

            Spacer(minLength: 0)

            VStack(spacing: 4) {
                Text("Inspired by Fractint (Tim Wegner, Bert Tyler, et al., 1989–2020).")
                Text("Algorithms ported from the xfractint 20.04 source.")
            }
            .font(.caption2).foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.bottom, 14)
        }
        .frame(width: 440, height: 560)
    }

    private static var versionString: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
