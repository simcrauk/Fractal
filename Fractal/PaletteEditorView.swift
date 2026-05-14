//
//  PaletteEditorView.swift
//  Interactive gradient editor (shown as an inspector). Edits FractalState's
//  `customStops`; any edit also flips `useCustomPalette` on so the change shows
//  up live on the fractal.
//

import SwiftUI

struct PaletteEditorView: View {
    @Environment(FractalState.self) private var state
    @State private var selectedStopID: ColorStop.ID?

    var body: some View {
        @Bindable var state = state

        VStack(alignment: .leading, spacing: 12) {
            Toggle("Use this gradient (instead of a .map palette)", isOn: $state.useCustomPalette)

            gradientBar
                .frame(height: 56)

            selectedStopEditor

            HStack {
                Button { addStop() } label: { Label("Add stop", systemImage: "plus") }
                Spacer()
                Menu {
                    ForEach(Palette.availableNames, id: \.self) { name in
                        Button(name.replacingOccurrences(of: "_", with: " ").capitalized) {
                            state.customStops = Palette.stops(samplingMap: name)
                            selectedStopID = nil
                            commit()
                        }
                    }
                } label: { Label("Copy from .map", systemImage: "doc.on.doc") }
                Button("Reset") {
                    state.customStops = ColorStop.defaultStops
                    selectedStopID = nil
                    commit()
                }
            }

            Spacer()
        }
        .padding()
        .frame(minWidth: 240)
        .navigationTitle("Palette")
    }

    /// Mark the gradient changed and ensure it's the active palette.
    private func commit() {
        state.useCustomPalette = true
        state.paletteEdited()
    }

    private func stopIndex(_ id: ColorStop.ID?) -> Int? {
        guard let id else { return nil }
        return state.customStops.firstIndex { $0.id == id }
    }

    // MARK: Gradient bar + draggable stop markers

    private var gradientBar: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let barHeight: CGFloat = 30
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(gradient: previewGradient,
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: barHeight)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.4)))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { loc in
                        addStop(at: Double(loc.x / w))
                    }

                ForEach(state.customStops) { stop in
                    stopMarker(selected: stop.id == selectedStopID, color: stop.color)
                        .position(x: CGFloat(stop.position) * w, y: barHeight + 13)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    selectedStopID = stop.id
                                    if let i = state.customStops.firstIndex(where: { $0.id == stop.id }) {
                                        state.customStops[i].position = clamp01(Double(g.location.x / w))
                                        commit()
                                    }
                                }
                        )
                }
            }
        }
    }

    private func stopMarker(selected: Bool, color: Color) -> some View {
        let d: CGFloat = selected ? 18 : 13
        return ZStack {
            Circle().fill(color)
            Circle().strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.8),
                                  lineWidth: selected ? 3 : 1.5)
        }
        .frame(width: d, height: d)
        .frame(width: 26, height: 26)          // larger transparent hit area
        .contentShape(Rectangle())
    }

    private var previewGradient: Gradient {
        let sorted = state.customStops.sorted { $0.position < $1.position }
        guard !sorted.isEmpty else { return Gradient(colors: [.black, .white]) }
        if sorted.count == 1 { return Gradient(colors: [sorted[0].color, sorted[0].color]) }
        return Gradient(stops: sorted.map { .init(color: $0.color, location: $0.position) })
    }

    // MARK: Selected-stop editor

    @ViewBuilder
    private var selectedStopEditor: some View {
        if let id = selectedStopID, let idx = stopIndex(id) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    ColorPicker("Stop colour", selection: Binding(
                        get: { state.customStops[idx].color },
                        set: { newColor in
                            if let i = stopIndex(id) {
                                var s = state.customStops[i]; s.color = newColor; state.customStops[i] = s
                                commit()
                            }
                        }))
                    HStack(spacing: 8) {
                        Text("Position").font(.caption)
                        Slider(value: Binding(
                            get: { state.customStops[idx].position },
                            set: { v in if let i = stopIndex(id) { state.customStops[i].position = clamp01(v); commit() } }),
                               in: 0...1)
                        Text(String(format: "%.3f", state.customStops[idx].position))
                            .font(.caption).monospacedDigit()
                    }
                    Button(role: .destructive) {
                        if let i = stopIndex(id) {
                            state.customStops.remove(at: i)
                            selectedStopID = nil
                            commit()
                        }
                    } label: { Label("Remove stop", systemImage: "trash") }
                    .disabled(state.customStops.count <= 2)
                }
            }
        } else {
            Text("Click a stop on the bar to edit it · double-click the bar to add one · drag to move.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Add stop

    private func addStop(at requested: Double? = nil) {
        let position: Double
        if let requested {
            position = clamp01(requested)
        } else {
            let sorted = state.customStops.sorted { $0.position < $1.position }
            if sorted.count < 2 {
                position = 0.5
            } else {
                var bestGap = -1.0, bestMid = 0.5
                for i in 0..<sorted.count {
                    let a = sorted[i].position
                    let b = (i + 1 < sorted.count) ? sorted[i + 1].position : sorted[0].position + 1.0
                    if b - a > bestGap { bestGap = b - a; bestMid = (a + b) / 2.0 }
                }
                position = bestMid.truncatingRemainder(dividingBy: 1.0)
            }
        }
        let colors = Palette.interpolated(stops: state.customStops)
        let idx = min(255, max(0, Int((position * 256).rounded(.down))))
        let new = ColorStop(position: position, colors[idx])
        state.customStops.append(new)
        selectedStopID = new.id
        commit()
    }
}

private func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
