//
//  ContentView.swift
//

import SwiftUI

struct ContentView: View {
    @Environment(FractalState.self) private var state
    @State private var showPaletteEditor = false
    @AppStorage("pickerByFamily") private var pickerByFamily: Bool = true

    /// Draft values for "expensive" sliders — populated while the user is dragging the
    /// slider, only committed to `state` (which triggers a regen) when they release.
    /// Avoids re-running DLA / Ant simulations for every intermediate slider position.
    @State private var draftAntSteps: Double? = nil
    @State private var draftDLAParticles: Double? = nil

    /// One entry in the type picker — either the Mandelbrot-side of a family or its Julia
    /// variant. Families without a Julia plane get a single entry with `julia = false`.
    private struct PickerKey: Hashable, Identifiable {
        let type: FractalType
        let julia: Bool
        var id: Int { Int(type.rawValue) * 2 + (julia ? 1 : 0) }
    }

    /// Expand a list of families into picker entries, splitting each `supportsJulia`
    /// family into two entries (Mandel side and Julia side) — mirroring Fractint's
    /// flat type catalogue where `mandel`/`julia`, `mandphoenix`/`phoenix`, etc.
    /// are independent items.
    private static func juliaSplit(_ types: [FractalType]) -> [PickerKey] {
        types.flatMap { type -> [PickerKey] in
            if type == .escherJulia {
                return [PickerKey(type: type, julia: true)]   // outer "c" hard-coded — Julia-only
            }
            if type.supportsJulia {
                return [PickerKey(type: type, julia: false), PickerKey(type: type, julia: true)]
            }
            return [PickerKey(type: type, julia: false)]
        }
    }

    private static func pickerLabel(for key: PickerKey) -> String {
        if !key.julia { return key.type.displayName }
        if key.type == .mandelbrot { return "Julia" }            // classic name
        return key.type.displayName + " (Julia)"
    }

    var body: some View {
        @Bindable var state = state

        MetalView()
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                if state.panelHidden {
                    Button { state.panelHidden = false } label: {
                        Image(systemName: "sidebar.left")
                            .padding(8)
                    }
                    .buttonStyle(.borderless)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
                    .help("Show controls (⌥⌘P)")
                } else {
                    controls(state: state)
                }
            }
            .overlay(alignment: .bottomLeading) { cursorReadout(state: state) }
            .overlay(alignment: .bottom) { SlideshowOverlay(state: state) }
            .overlay { zoomBoxOverlay(state: state) }
            .overlay {
                if state.helpOverlayShown {
                    HelpOverlay { state.helpOverlayShown = false }
                }
            }
            .onChange(of: state.paletteName) { _, _ in
                state.useCustomPalette = false      // picking a .map switches off the custom gradient
            }
            .inspector(isPresented: $showPaletteEditor) {
                PaletteEditorView()
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
            .sheet(item: $state.pendingParImport) { ParPickerView(parImport: $0) }
            .frame(minWidth: 640, minHeight: 480)
    }

    @ViewBuilder
    private func controls(state: FractalState) -> some View {
        @Bindable var state = state

        VStack(alignment: .leading, spacing: 8) {
            Picker("View", selection: $pickerByFamily) {
                Text("Families").tag(true)
                Text("A–Z").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // Custom binding so a user-driven type change re-homes the viewport
            // (and seeds attractor defaults), while a programmatic change
            // (loading a .par) leaves the viewport alone. Julia variants live as
            // separate picker entries (à la Fractint's `mandel`/`julia` split)
            // rather than a toggle.
            Picker("Type", selection: Binding<PickerKey>(
                get: { PickerKey(type: state.type, julia: state.julia && state.type.supportsJulia) },
                set: { key in
                    let typeChanged  = key.type != state.type
                    let juliaChanged = key.julia != state.julia
                    state.type = key.type
                    state.julia = key.julia && key.type.supportsJulia

                    if typeChanged {
                        if key.type.renderMode == .orbit { state.applyAttractorDefaults() }
                        // Seed parameter slots that carry per-family meaning, only when empty.
                        if key.type == .volterraLotka,
                           abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                            state.juliaCX = 0.739; state.juliaCY = 0.739
                        }
                        if key.type == .escherJulia {
                            state.julia = true
                            if abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                                state.juliaCX = 0.32; state.juliaCY = 0.043
                            }
                        }
                        if key.type == .cmplxMarks,
                           abs(state.formulaP2X) < 1e-9, abs(state.formulaP2Y) < 1e-9 {
                            state.formulaP2X = 1.0; state.formulaP2Y = 0.0       // e=1 → coef=1 → plain Mandel
                        }
                        if key.type == .complexNewton {
                            if abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                                state.juliaCX = 3.0; state.juliaCY = 0.0          // d = 3 + 0i
                            }
                            if abs(state.formulaP2X) < 1e-9, abs(state.formulaP2Y) < 1e-9 {
                                state.formulaP2X = 1.0; state.formulaP2Y = 0.0    // r = 1 + 0i
                            }
                        }
                        switch key.type {
                        case .fnTimesZPlusZ, .fnPlusFn:
                            if abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                                state.juliaCX = 1.0; state.juliaCY = 0.0
                            }
                            if abs(state.formulaP2X) < 1e-9, abs(state.formulaP2Y) < 1e-9 {
                                state.formulaP2X = 1.0; state.formulaP2Y = 0.0
                            }
                        case .fnPlusFnPix:
                            if abs(state.formulaP2X) < 1e-9, abs(state.formulaP2Y) < 1e-9 {
                                state.formulaP2X = 1.0; state.formulaP2Y = 0.0
                            }
                        case .popcornJul:
                            if abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                                state.juliaCX = 0.05; state.juliaCY = 0.0
                            }
                            if abs(state.formulaP2X) < 1e-9, abs(state.formulaP2Y) < 1e-9 {
                                state.formulaP2X = 3.0; state.formulaP2Y = 0.0
                            }
                            state.transcendental2 = .tan
                            state.transcendental4 = .tan
                        case .fnOrFn:        state.fnShift = 0.5
                        case .lambdaFnOrFn:  state.fnShift = 10.0
                        case .frothyBasin:
                            if abs(state.juliaCX) < 1e-9 { state.juliaCX = 1.028713768218725 }
                        case .mandelbox:
                            // Default Mandelbox scale ≈ 2 (chunky outward form). Negative scales
                            // (−1.5, −2) give the iconic intricate "fractal foam" — the slider
                            // range goes down to −3 to accommodate them.
                            if state.power < -3.0 || state.power > 4.0 { state.power = 2.0 }
                        default: break
                        }
                    }
                    // First time the user picks a Julia entry: seed a non-degenerate c so the
                    // dynamical-plane variant doesn't render as an empty unit disc.
                    if state.julia,
                       abs(state.juliaCX) < 1e-9, abs(state.juliaCY) < 1e-9 {
                        let (cx, cy) = key.type.defaultJuliaC
                        state.juliaCX = cx; state.juliaCY = cy
                    }
                    if typeChanged || juliaChanged {
                        state.resetViewport()
                        state.snapshotNav()
                    }
                })) {
                if pickerByFamily {
                Section("Escape-time") {
                    ForEach(Self.juliaSplit([.mandelbrot, .burningShip, .tricorn, .multibrot,
                                             .phoenix, .lambda, .manowar, .spider, .lambdaFn])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("More escape-time") {
                    ForEach(Self.juliaSplit([.barnsley1, .barnsley2, .barnsley3,
                                             .magnet1, .magnet2, .sierpinski, .unity, .tetrate])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Marks family") {
                    ForEach(Self.juliaSplit([.marksMandel, .marksPwr, .timsError, .cmplxMarks])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Biomorphs & friends") {
                    ForEach(Self.juliaSplit([.manFnZsqrd, .manFnExp,
                                             .dividebrot5, .volterraLotka, .escherJulia])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("fn combinations") {
                    ForEach(Self.juliaSplit([.fnPlusFn, .fnTimesFn, .fnTimesZPlusZ, .fnPlusFnPix,
                                             .sqrFn, .sqrOneOverFn, .fnOfZSqr,
                                             .fnOrFn, .lambdaFnOrFn, .popcornJul])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Root finding") {
                    ForEach(Self.juliaSplit([.newton, .halley, .complexNewton])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Formulas") {
                    ForEach(Self.juliaSplit([.formula])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Parameter space") {
                    ForEach(Self.juliaSplit([.lyapunov, .bifurcation])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Strange attractors") {
                    ForEach(Self.juliaSplit([.henon, .deJong, .hopalong, .martin, .gingerbread,
                                             .pickover, .latoocarfian, .chip, .quadruptwo, .threeply, .kamtorus,
                                             .icons, .clifford, .ikeda, .tinkerbell])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("ODE attractors (3-D)") {
                    ForEach(Self.juliaSplit([.lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4,
                                             .rossler3d])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Chaos games & L-systems") {
                    ForEach(Self.juliaSplit([.ifs, .lsystem])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("3-D") {
                    ForEach(Self.juliaSplit([.mandelbulb, .quaternionJulia, .julibrot, .hypercomplexJ, .mandelbox])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                Section("Other / non-fractal") {
                    ForEach(Self.juliaSplit([.frothyBasin, .juliaInverse, .plasma, .cellular, .dynamic,
                                             .langtonAnt, .dla])) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
                } else {
                    let all = Self.juliaSplit(FractalType.allCases).sorted {
                        Self.pickerLabel(for: $0).localizedCompare(Self.pickerLabel(for: $1)) == .orderedAscending
                    }
                    ForEach(all) { key in
                        Text(Self.pickerLabel(for: key)).tag(key)
                    }
                }
            }
            .labelsHidden()

            switch state.type.renderMode {
            case .escapeTime:        escapeTimeControls(state: state)
            case .orbit, .histogram: orbitControls(state: state)
            case .lsystem:           lsystemControls(state: state)
            case .raymarch3D:        raymarch3DControls(state: state)
            }
            Button("Reset view") { state.reset(); state.snapshotNav() }

            Divider()

            HStack {
                Picker("Palette", selection: $state.paletteName) {
                    ForEach(Palette.availableNames, id: \.self) { name in
                        Text(name.replacingOccurrences(of: "_", with: " ").capitalized).tag(name)
                    }
                }
                .disabled(state.useCustomPalette)
                Button("Edit…") { showPaletteEditor = true }
            }
            if state.useCustomPalette {
                Text("editing custom gradient").font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Text("Density").font(.caption2)
                Slider(value: $state.colorScale, in: 0.002...0.1)
            }
            Toggle("Cycle colours", isOn: $state.cycleColors)
            if state.cycleColors {
                HStack {
                    Text("Speed").font(.caption2)
                    Slider(value: $state.cycleSpeed, in: 0.05...0.6)
                }
            }

            Divider()

            Text(String(format: "center:  %.14g\n         %+.14gi", state.centerX, state.centerY))
                .font(.caption2).monospaced()
            HStack(spacing: 6) {
                Text(String(format: "magnification:  %.4g×", state.magnification))
                if state.magnification > 1000, state.type.supportsDeepZoom {
                    Text("· df64").foregroundStyle(.secondary)
                }
            }
            .font(.caption2).monospaced()
        }
        .padding(10)
        .frame(width: 280, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(12)
    }

    // MARK: Mode-specific control groups

    @ViewBuilder
    private func escapeTimeControls(state: FractalState) -> some View {
        @Bindable var state = state

        if state.type == .formula {
            Picker("Formula", selection: $state.formulaName) {
                ForEach(FormulaLibrary.availableNames, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            if let err = state.formulaError {
                Text(err).font(.caption2).foregroundStyle(.red)
            }
            ForEach([("p1.x", $state.juliaCX), ("p1.y", $state.juliaCY),
                     ("p2.x", $state.formulaP2X), ("p2.y", $state.formulaP2Y)], id: \.0) { item in
                HStack {
                    Text(item.0).font(.caption2).frame(width: 28, alignment: .leading)
                    Slider(value: item.1, in: -2.0...2.0)
                    Text(item.1.wrappedValue, format: .number.precision(.fractionLength(3)))
                        .font(.caption2).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
            }
        } else if state.type == .lyapunov {
            HStack {
                Text("Seq").font(.caption2)
                TextField("AB", text: $state.lyapunovSequence)
                    .font(.caption2).monospaced().textFieldStyle(.roundedBorder)
            }
        }
        // (No Julia toggle — M/J pairs are separate entries in the type picker, matching Fractint.)

        if state.type.usesPower {
            HStack {
                let (label, range): (String, ClosedRange<Double>) = {
                    switch state.type {
                    case .newton:    return ("Degree n",  1.5...8.0)
                    case .plasma:    return ("Roughness", 1.5...8.0)
                    case .mandelbox: return ("Scale",    -3.0...4.0)
                    default:         return ("Power k",   1.5...8.0)
                    }
                }()
                Text(label).font(.caption2)
                Slider(value: $state.power, in: range)
                Text(state.power, format: .number.precision(.fractionLength(state.type == .newton ? 0 : 2)))
                    .font(.caption2).monospacedDigit()
            }
        }
        if state.type == .frothyBasin {
            HStack {
                Text("a").font(.caption2).frame(width: 14, alignment: .leading)
                Slider(value: $state.juliaCX, in: 0.0...2.0)
                Text(state.juliaCX, format: .number.precision(.fractionLength(4)))
                    .font(.caption2).monospacedDigit()
            }
        }
        if state.type == .cellular {
            HStack {
                Text("Rule").font(.caption2).frame(width: 40, alignment: .leading)
                TextField("Rule", text: Binding(
                    get: { String(state.cellularRule) },
                    set: { if let v = UInt64($0) { state.cellularRule = v } }))
                    .font(.caption2).monospaced().textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("Init").font(.caption2).frame(width: 40, alignment: .leading)
                TextField("Init (digits)", text: Binding(
                    get: { String(state.cellularInit) },
                    set: { if let v = Int($0) { state.cellularInit = v } }))
                    .font(.caption2).monospaced().textFieldStyle(.roundedBorder)
                Text("kr").font(.caption2).frame(width: 18, alignment: .trailing)
                TextField("kr", text: Binding(
                    get: { String(state.cellularType) },
                    set: { if let v = Int($0), (21...77).contains(v) { state.cellularType = v } }))
                    .font(.caption2).monospaced().textFieldStyle(.roundedBorder).frame(width: 50)
                Stepper("", value: $state.cellularType, in: 21...77, step: 1).labelsHidden()
            }
            Text("kr = k·10+r: k=#states, r=neighbourhood radius. Valid: 21,31,41,51,61, 22,32,42, 23,33, 24,25,26,27")
                .font(.caption2).foregroundStyle(.secondary)
        }
        if state.type == .langtonAnt {
            HStack {
                Text("Rule").font(.caption2).frame(width: 40, alignment: .leading)
                TextField("Rule", text: Binding(
                    get: { String(state.antRule) },
                    set: { if let v = UInt64($0) { state.antRule = v } }))
                    .font(.caption2).monospaced().textFieldStyle(.roundedBorder).frame(width: 80)
                Toggle("Wrap", isOn: $state.antWrap).font(.caption2)
            }
            HStack {
                Text("Steps").font(.caption2).frame(width: 40, alignment: .leading)
                Slider(value: Binding(
                    get: { draftAntSteps ?? Double(state.antSteps) },
                    set: { draftAntSteps = $0 }
                ), in: 1000...500_000, onEditingChanged: { editing in
                    if !editing, let v = draftAntSteps {
                        state.antSteps = Int(v.rounded()); draftAntSteps = nil
                    }
                })
                Text("\(Int((draftAntSteps ?? Double(state.antSteps)).rounded()))")
                    .font(.caption2).monospacedDigit().frame(width: 60, alignment: .trailing)
            }
            Text("Rule digits → turns: 1 = left, others = right. 10 = Langton's classic (highway). 1100 / 121 / 1011 = slower symmetric motifs.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        if state.type == .dla {
            HStack {
                Text("Seed").font(.caption2).frame(width: 40, alignment: .leading)
                Picker("", selection: $state.dlaSeed) {
                    Text("Centre point").tag(0)
                    Text("Bottom line").tag(1)
                    Text("Frame").tag(2)
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            HStack {
                Text("Particles").font(.caption2).frame(width: 60, alignment: .leading)
                Slider(value: Binding(
                    get: { draftDLAParticles ?? Double(state.dlaParticles) },
                    set: { draftDLAParticles = $0 }
                ), in: 200...5_000, onEditingChanged: { editing in
                    if !editing, let v = draftDLAParticles {
                        state.dlaParticles = Int(v.rounded()); draftDLAParticles = nil
                    }
                })
                Text("\(Int((draftDLAParticles ?? Double(state.dlaParticles)).rounded()))")
                    .font(.caption2).monospacedDigit().frame(width: 60, alignment: .trailing)
            }
            Text("Each particle does a random 8-direction walk until it sticks to the cluster. Sim runs at ¼ resolution so each particle reads as a chunky branch tip.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        if state.type.usesTranscendental {
            Picker("fn0", selection: $state.transcendental) {
                ForEach(TranscendentalFn.allCases) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
        }
        if state.type.usesFn1 {
            Picker("fn1", selection: $state.transcendental2) {
                ForEach(TranscendentalFn.allCases) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
        }
        if state.type.usesFn2 {
            Picker("fn2", selection: $state.transcendental3) {
                ForEach(TranscendentalFn.allCases) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
        }
        if state.type.usesFn3 {
            Picker("fn3", selection: $state.transcendental4) {
                ForEach(TranscendentalFn.allCases) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
        }
        if state.type.usesP1Slider {
            complexParamSliders(rows: [("p1.re", $state.juliaCX, -3.0...3.0),
                                       ("p1.im", $state.juliaCY, -3.0...3.0)])
        }
        if state.type.usesP2Slider {
            complexParamSliders(rows: [("p2.re", $state.formulaP2X, -3.0...3.0),
                                       ("p2.im", $state.formulaP2Y, -3.0...3.0)])
        }
        if state.type.usesFnShift {
            HStack {
                Text("Shift").font(.caption2)
                Slider(value: $state.fnShift, in: 0.0...16.0)
                Text(state.fnShift, format: .number.precision(.fractionLength(2)))
                    .font(.caption2).monospacedDigit()
            }
        }
        if state.type == .cmplxMarks {
            complexParamSliders(rows: [("e.re", $state.formulaP2X, -3.0...3.0),
                                       ("e.im", $state.formulaP2Y, -3.0...3.0)])
        }
        if state.type == .complexNewton {
            complexParamSliders(rows: [("d.re", $state.juliaCX,    1.5...8.0),
                                       ("d.im", $state.juliaCY,   -3.0...3.0),
                                       ("r.re", $state.formulaP2X, -3.0...3.0),
                                       ("r.im", $state.formulaP2Y, -3.0...3.0)])
        }
        HStack {
            Stepper(value: $state.maxIterations, in: 16...(1 << 18), step: 64) {
                Text("Iterations: \(state.maxIterations)").monospacedDigit()
            }
            Button("×2") { state.maxIterations = min(state.maxIterations * 2, 1 << 18) }
        }
        if state.julia && state.type.supportsJulia {
            Text(String(format: "c = %.6g  %+.6gi", state.juliaCX, state.juliaCY))
                .font(.caption2).monospaced()
        }
        if state.type.supportsJulia {
            Text("⇧-click / ⇧-drag the view to set the Julia constant")
                .font(.caption2).foregroundStyle(.secondary)
        } else if state.type == .lyapunov {
            Text("x = parameter a · y = parameter b · raise iterations to sharpen")
                .font(.caption2).foregroundStyle(.secondary)
        } else if state.type == .formula {
            Text("runtime-compiled .frm formula · p1 = (p1.x, p1.y) etc. · changing formula recompiles (brief pause)")
                .font(.caption2).foregroundStyle(.secondary)
        } else if state.type == .complexNewton {
            Text("Newton on z^d − r with complex d and r · raise iterations for slow basins")
                .font(.caption2).foregroundStyle(.secondary)
        } else if state.type == .cmplxMarks {
            Text("Marks `coef·z²+c` with coef = c₀^(e−1); complex exponent e = (e.re + i·e.im)")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func complexParamSliders(rows: [(String, Binding<Double>, ClosedRange<Double>)]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            HStack {
                Text(row.0).font(.caption2).frame(width: 28, alignment: .leading)
                Slider(value: row.1, in: row.2)
                Text(row.1.wrappedValue, format: .number.precision(.fractionLength(3)))
                    .font(.caption2).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private func orbitControls(state: FractalState) -> some View {
        @Bindable var state = state
        let range = state.type.attractorParamRange
        let labels = state.type.attractorParamLabels
        let bindings: [Binding<Double>] = [$state.attractorA, $state.attractorB, $state.attractorC, $state.attractorD]

        if state.type == .ifs {
            Picker("IFS", selection: Binding(
                get: { state.ifsName },
                set: { state.ifsName = $0; state.resetViewport() })) {  // different IFS ⇒ very different bounds
                ForEach(IFSLibrary.availableNames, id: \.self) {
                    Text($0.replacingOccurrences(of: "_", with: " ").capitalized).tag($0)
                }
            }
            .labelsHidden()
        }
        ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
            HStack {
                Text(label).font(.caption2).frame(width: 14, alignment: .leading)
                Slider(value: bindings[i], in: range)
                Text(bindings[i].wrappedValue, format: .number.precision(.fractionLength(3)))
                    .font(.caption2).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
        }
        HStack {
            Text("Detail").font(.caption2)
            Slider(value: $state.orbitDensity, in: 0.0...1.0)
        }
        Text(state.type == .bifurcation
             ? "x = growth rate r · y = population · drag/scroll to navigate"
             : state.type == .ifs
               ? "chaos game · drag/scroll to navigate the attractor"
               : "drag to pan · scroll to zoom into the attractor")
            .font(.caption2).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func lsystemControls(state: FractalState) -> some View {
        @Bindable var state = state
        Picker("L-system", selection: Binding(
            get: { state.lsystemName },
            set: { state.lsystemName = $0; state.resetViewport() })) {
            ForEach(LSystemLibrary.availableNames, id: \.self) { Text($0.capitalized).tag($0) }
        }
        .labelsHidden()
        Stepper(value: $state.lsystemIterations, in: 0...14) {
            Text("Iterations: \(state.lsystemIterations)").monospacedDigit()
        }
        Text("turtle graphics · drag to pan · scroll to zoom · the palette colour cycles")
            .font(.caption2).foregroundStyle(.secondary)
    }

    /// White outlined rectangle drawn over the canvas while the user ⌥-drags to set a
    /// new viewport. State holds AppKit (y-up) endpoints; the overlay flips y using
    /// its own GeometryReader-provided height to stay aligned with the cursor.
    @ViewBuilder
    private func zoomBoxOverlay(state: FractalState) -> some View {
        if let s = state.zoomBoxStart, let e = state.zoomBoxCurrent {
            GeometryReader { geo in
                let h = geo.size.height
                let sy = h - s.y, ey = h - e.y          // AppKit y-up → SwiftUI y-down
                let r = CGRect(x: min(s.x, e.x), y: min(sy, ey),
                               width: abs(e.x - s.x), height: abs(sy - ey))
                if r.width >= 1, r.height >= 1 {
                    Path { $0.addRect(r) }.fill(Color.white.opacity(0.12))
                    Path { $0.addRect(r) }.stroke(Color.white.opacity(0.95), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// Small translucent readout at the bottom-left showing the complex-plane
    /// coordinate currently under the mouse. Hidden for fractal families where
    /// the screen→world mapping isn't a complex-plane (3-D raymarch, CPU-fill).
    @ViewBuilder
    private func cursorReadout(state: FractalState) -> some View {
        if state.type.supportsPanZoom,
           state.type.renderMode != .raymarch3D,
           let c = state.cursorComplex {
            // Adapt decimal precision to current zoom: deeper zoom ⇒ more digits.
            let span = FractalState.baseHeight / state.magnification
            let digits = max(3, min(15, Int((-log10(max(span, 1e-30))).rounded(.up)) + 4))
            let fmt = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(digits))
            HStack(spacing: 4) {
                Text(c.x, format: fmt)
                Text(c.y >= 0 ? "+" : "−")
                Text(abs(c.y), format: fmt)
                Text("i")
            }
            .font(.caption2).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .padding(10)
        }
    }

    @ViewBuilder
    private func raymarch3DControls(state: FractalState) -> some View {
        @Bindable var state = state
        if state.type == .mandelbulb {
            HStack {
                Text("Power").font(.caption2)
                Slider(value: $state.power, in: 2.0...12.0)
                Text(state.power, format: .number.precision(.fractionLength(1)))
                    .font(.caption2).monospacedDigit()
            }
        }
        if state.type.usesQuaternionC {
            let cs: [(String, Binding<Double>)] = [("c.x", $state.juliaCX), ("c.y", $state.juliaCY),
                                                   ("c.z", $state.quaternionCZ), ("c.w", $state.quaternionCW)]
            ForEach(Array(cs.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item.0).font(.caption2).frame(width: 26, alignment: .leading)
                    Slider(value: item.1, in: -1.0...1.0)
                    Text(item.1.wrappedValue, format: .number.precision(.fractionLength(3)))
                        .font(.caption2).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
            }
        }
        let detail = min(max(state.maxIterations, 4), 20)
        Stepper(value: Binding(get: { detail }, set: { state.maxIterations = $0 }), in: 4...20) {
            Text("Detail: \(detail)").monospacedDigit()
        }
        Text("drag to orbit the camera · scroll to zoom in/out")
            .font(.caption2).foregroundStyle(.secondary)
    }
}
