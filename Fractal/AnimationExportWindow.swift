//
//  AnimationExportWindow.swift
//  Settings + progress UI for AnimationExporter. Pick the animation kind, the
//  output format / resolution / duration, then "Export…" pops a save panel and
//  the same window shows a progress bar.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum AnimationExportWindowController {
    private static var window: NSWindow?

    static func show(state: FractalState) {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingView(rootView: AnimationExportView(state: state))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        w.title = "Export Animation"
        w.contentView = hosting
        w.center()
        w.isReleasedWhenClosed = false
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private enum AnimationKindChoice: String, CaseIterable, Identifiable {
    case zoomIn, paletteCycle, bookmarkSlideshow, juliaSweep
    var id: String { rawValue }
    var label: String {
        switch self {
        case .zoomIn:            return "Zoom In"
        case .paletteCycle:      return "Palette Cycle"
        case .bookmarkSlideshow: return "Bookmark Slideshow"
        case .juliaSweep:        return "Julia c Sweep"
        }
    }
    var caption: String {
        switch self {
        case .zoomIn:            return "Logarithmic zoom from the current view to a chosen depth."
        case .paletteCycle:      return "Sweep the palette while everything else stays fixed."
        case .bookmarkSlideshow: return "Play every saved bookmark in order."
        case .juliaSweep:        return "Orbit the Julia constant on a small circle — only for Julia-supporting families."
        }
    }
}

private struct AnimationExportView: View {
    let state: FractalState
    @State private var exporter = AnimationExporter.shared

    @State private var kind: AnimationKindChoice = .zoomIn
    @State private var format: AnimationFormat = .mp4
    @State private var preset: AnimationPreset = AnimationPreset.all[1]    // 720p30 — friendly default
    @State private var duration: Double = 8.0

    // Per-kind parameters.
    @State private var zoomFactor: Double = 32.0           // ×deeper at the end
    @State private var paletteCycles: Double = 2.0
    @State private var secondsPerSlide: Double = 3.0
    @State private var juliaRadius: Double = 0.05

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            kindPicker
            Divider()
            commonControls
            kindSpecificControls
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 460)
        .disabled(exporter.isExporting && !canShowProgress)
        .overlay(alignment: .bottom) {
            if exporter.isExporting { progressBar.padding(.bottom, 8) }
        }
    }

    private var canShowProgress: Bool { true }    // controls still respond to "Cancel" while exporting

    // MARK: Sections

    private var kindPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Animation", selection: $kind) {
                ForEach(AnimationKindChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(kind.caption).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var commonControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Format", selection: $format) {
                ForEach(AnimationFormat.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Resolution", selection: $preset) {
                ForEach(AnimationPreset.all) { Text($0.label).tag($0) }
            }
        }
    }

    @ViewBuilder
    private var kindSpecificControls: some View {
        switch kind {
        case .zoomIn:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Duration"); Spacer()
                    Text(String(format: "%.1f s", duration))
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $duration, in: 1 ... 30, step: 0.5)
                HStack {
                    Text("Final depth"); Spacer()
                    Text("×\(formatFactor(zoomFactor))")
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $zoomFactor, in: 2 ... 1000)
                Text("Animation lands at \(formatFactor(zoomFactor))× the current magnification, keeping the centre.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .paletteCycle:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Duration"); Spacer()
                    Text(String(format: "%.1f s", duration))
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $duration, in: 1 ... 30, step: 0.5)
                HStack {
                    Text("Palette sweeps"); Spacer()
                    Text(String(format: "%.1f", paletteCycles))
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $paletteCycles, in: 0.5 ... 10, step: 0.5)
            }
        case .bookmarkSlideshow:
            VStack(alignment: .leading, spacing: 8) {
                let count = Bookmarks.shared.items.count
                if count == 0 {
                    Text("No bookmarks yet — save some views with ⌘D first.")
                        .foregroundStyle(.orange).font(.callout)
                } else {
                    HStack {
                        Text("Seconds per bookmark"); Spacer()
                        Text(String(format: "%.1f s", secondsPerSlide))
                            .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Slider(value: $secondsPerSlide, in: 0.5 ... 15, step: 0.5)
                    let total = secondsPerSlide * Double(count)
                    Text("\(count) bookmark\(count == 1 ? "" : "s") × \(String(format: "%.1f", secondsPerSlide))s = \(String(format: "%.1f", total))s total.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .juliaSweep:
            VStack(alignment: .leading, spacing: 8) {
                if !state.type.supportsJulia {
                    Text("\(state.type.displayName) doesn't have a Julia variant. Switch to a Mandelbrot-style family first.")
                        .foregroundStyle(.orange).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !state.julia {
                    Text("Tip: flip to the Julia plane (⇧-click somewhere interesting) before exporting — the sweep orbits the current Julia constant.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Duration"); Spacer()
                    Text(String(format: "%.1f s", duration))
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $duration, in: 1 ... 30, step: 0.5)
                HStack {
                    Text("Sweep radius"); Spacer()
                    Text(String(format: "%.3f", juliaRadius))
                        .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                }
                Slider(value: $juliaRadius, in: 0.005 ... 0.5)
            }
        }
    }

    private var footer: some View {
        HStack {
            if exporter.isExporting {
                Button("Cancel") { exporter.cancel() }
            } else {
                Spacer()
                Button("Export…") { runExport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canExport)
            }
        }
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: exporter.progress)
            Text(exporter.statusText).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
    }

    // MARK: Logic

    private var canExport: Bool {
        switch kind {
        case .bookmarkSlideshow: return !Bookmarks.shared.items.isEmpty
        case .juliaSweep:        return state.type.supportsJulia
        default:                 return true
        }
    }

    private func runExport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.utType]
        panel.canCreateDirectories = true
        let typeSlug = state.type.displayName
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined()
        panel.nameFieldStringValue = "\(typeSlug.isEmpty ? "Fractal" : typeSlug)-\(kind.rawValue).\(format.pathExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let animKind: AnimationKind
        let effDuration: TimeInterval
        switch kind {
        case .zoomIn:
            animKind = .zoomIn(factor: zoomFactor); effDuration = duration
        case .paletteCycle:
            animKind = .paletteCycle(cycles: paletteCycles); effDuration = duration
        case .bookmarkSlideshow:
            let count = Bookmarks.shared.items.count
            animKind = .bookmarkSlideshow(secondsPerSlide: secondsPerSlide)
            effDuration = secondsPerSlide * Double(count)
        case .juliaSweep:
            animKind = .juliaSweep(radius: juliaRadius); effDuration = duration
        }

        exporter.export(kind: animKind, format: format, preset: preset,
                        duration: effDuration, url: url, state: state) { result in
            switch result {
            case .success(let u):
                let a = NSAlert()
                a.messageText = "Animation exported"
                a.informativeText = u.path
                a.addButton(withTitle: "Show in Finder")
                a.addButton(withTitle: "OK")
                if a.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                }
            case .failure(let err):
                let a = NSAlert()
                a.messageText = "Couldn’t export the animation"
                a.informativeText = err.localizedDescription
                a.runModal()
            }
        }
    }

    private func formatFactor(_ x: Double) -> String {
        if x >= 100 { return String(format: "%.0f", x) }
        if x >= 10  { return String(format: "%.0f", x) }
        return String(format: "%.1f", x)
    }
}
