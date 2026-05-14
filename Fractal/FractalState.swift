//
//  FractalState.swift
//  Single source of truth for what's on screen. Mutated by the SwiftUI
//  controls and by the pan/zoom handlers in FractalMTKView; read by Renderer.
//

import Foundation
import Observation

/// A request to render the current view to a PNG file. `width`/`height` of nil
/// means "use the current on-screen drawable size". Picked up by Renderer.
struct ExportSpec {
    let url: URL
    let width: Int?
    let height: Int?
}

/// A `.par` file that was opened and had more than one entry — ContentView
/// presents a sheet to pick which one to load.
struct ParImport: Identifiable {
    let id = UUID()
    let url: URL
    let entries: [ParEntry]
}

@Observable
final class FractalState {
    /// Which fractal family to draw.
    var type: FractalType = .mandelbrot

    /// Show the Julia (dynamical) plane — `c` fixed at `juliaCX/juliaCY`,
    /// `z₀` = the pixel — rather than the parameter plane. Ignored for families
    /// where `type.supportsJulia` is false.
    var julia: Bool = false

    /// Complex-plane coordinate at the centre of the view.
    var centerX: Double = -0.5
    var centerY: Double = 0.0

    /// Magnification relative to the classic full-set view. The complex-plane
    /// *height* shown is `baseHeight / magnification`.
    var magnification: Double = 1.0

    /// Iteration cap.
    var maxIterations: Int = 256

    /// The Julia constant `c` (used when `julia` is on). Default is a classic.
    var juliaCX: Double = -0.8
    var juliaCY: Double = 0.156

    /// Exponent k for the Multibrot family (`zᵏ + c`); degree n for Newton.
    var power: Double = 3.0

    /// Transcendental function for the `λ·fn(z)` family — fn0 (TRIG1 selector).
    var transcendental: TranscendentalFn = .sin
    /// Additional fn selectors for the fn-combination family.
    var transcendental2: TranscendentalFn = .sin    // fn1 — TRIG2 (fn‖fn) family / fn+fn / fn*fn / Richard8 / popcornjul
    var transcendental3: TranscendentalFn = .sin    // fn2 — popcornjul only
    var transcendental4: TranscendentalFn = .tan    // fn3 — popcornjul only (Fractint default = tan)
    /// `(fn||fn)` family's switch threshold: use fn0 while |z|² < `fnShift`, fn1 once it grows.
    var fnShift: Double = 0.5

    // MARK: Cellular (1-D CA) family
    /// Initial top row: digits of this number, centred horizontally. 0 = random row.
    var cellularInit: Int = 1
    /// Rule table, stored as a decimal number: digit i (from right) = output state for sum i.
    /// Default 10 = `{0, 1, 0, 0}` on k=2/r=1: a totalistic CA whose evolution from a single
    /// seed cell produces a nested-triangle fractal — the closest to Sierpinski achievable
    /// with Fractint's outer-totalistic rule format. (Wolfram rule 90 = XOR isn't totalistic.)
    var cellularRule: UInt64 = 10
    /// Two-digit code `k·10 + r` where k = number of states, r = neighbourhood radius. Default 21 ⇒ k=2 r=1.
    var cellularType: Int = 21

    // MARK: Langton's ant
    /// Rule string as decimal digits — each digit becomes a turn (1 ⇒ left, anything else ⇒ right).
    /// Default 10 ⇒ rule `[+1, −1]` — Langton's original 2-state LR. Produces the iconic
    /// chaotic blob (~10 000 steps) followed by an endlessly-growing diagonal "highway".
    /// (Fractint's own default of 1100 = LLRR is slower-growing; try it for delicate symmetric patterns.)
    var antRule: UInt64 = 10
    /// Number of ant steps to simulate.
    var antSteps: Int = 50_000
    /// Wrap the grid (torus) vs. stop when the ant exits.
    var antWrap: Bool = true

    // MARK: Diffusion-limited aggregation
    /// Seed shape: 0 = single point at centre, 1 = bottom-edge line, 2 = full-screen frame.
    var dlaSeed: Int = 0
    /// Number of random-walker particles to attach to the cluster.
    var dlaParticles: Int = 3000

    // MARK: UI presentation
    /// Hide the corner controls panel to see the full viewport. Toggled by the
    /// View ▸ Hide Controls menu item (⌥⌘P) or the floating "show" button when hidden.
    var panelHidden: Bool = false

    /// Toggled by the Help ▸ Keyboard Shortcuts menu (⌘?). When true the help
    /// overlay is shown over the canvas. Esc / a click outside the card dismisses.
    var helpOverlayShown: Bool = false

    /// Complex-plane coordinate currently under the mouse cursor (set by FractalMTKView
    /// on mouseMoved; nil when the mouse is outside the canvas). Drives the cursor
    /// readout overlay. Not part of navigation history.
    var cursorComplex: SIMD2<Double>? = nil

    /// Anchor + current point of an in-progress ⌥-drag zoom box, in AppKit view points
    /// (y-up). The overlay flips y to its own height — relying on the MTKView's
    /// bounds.height matching the SwiftUI overlay's height proved off by the title-bar
    /// inset on macOS.
    var zoomBoxStart: CGPoint? = nil
    var zoomBoxCurrent: CGPoint? = nil

    // MARK: Formula (.frm) family

    /// Selected `.frm` formula. `juliaCX/CY` is the formula's `p1`; `formulaP2*` is `p2`.
    var formulaName: String = "Mandelbrot"
    var formulaP2X: Double = 0
    var formulaP2Y: Double = 0

    /// Set by the Renderer when the selected formula fails to parse/compile (shown in the UI).
    var formulaError: String?

    // MARK: Orbit / strange-attractor family

    /// Attractor parameters (a, b, c, d) for orbit-family fractals.
    var attractorA: Double = 1.4
    var attractorB: Double = 0.3
    var attractorC: Double = 2.4
    var attractorD: Double = -2.1

    /// Controls how many orbit points are accumulated (orbit family) or
    /// iterations per column (bifurcation): 0…1 → more detail.
    var orbitDensity: Double = 0.5

    /// Selected IFS (bundled `.ifs` entry) for the `.ifs` family.
    var ifsName: String = "fern"

    // MARK: L-system family

    /// Selected L-system (bundled `.l` entry).
    var lsystemName: String = "koch1"

    /// L-system rewrite-iteration count (capped in the renderer).
    var lsystemIterations: Int = 4

    // MARK: 3-D raymarched family

    /// 3rd & 4th components of the Quaternion-Julia constant `c`
    /// (the 1st & 2nd are `juliaCX` / `juliaCY`). centerX/centerY/magnification
    /// double as the orbit camera's yaw / pitch / zoom for 3-D types.
    var quaternionCZ: Double = 0.2
    var quaternionCW: Double = 0.2

    /// Lyapunov-fractal sequence string (e.g. "AB", "AABAB") — the cyclic order
    /// the logistic-map growth rate alternates between the x-axis (A) and y-axis (B) parameters.
    var lyapunovSequence: String = "AB"

    /// `lyapunovSequence` cleaned to A/B chars, 1…32 long (always non-empty).
    var lyapunovSequenceClean: String {
        let s = lyapunovSequence.uppercased().filter { $0 == "A" || $0 == "B" }.prefix(32)
        return s.isEmpty ? "AB" : String(s)
    }

    /// Reset the attractor parameters to the current type's defaults.
    func applyAttractorDefaults() {
        let d = type.defaultAttractorParams
        attractorA = d.0; attractorB = d.1; attractorC = d.2; attractorD = d.3
    }

    // MARK: Colouring

    /// Bundled `.map` palette name (see Palette). Used when `useCustomPalette` is off.
    var paletteName: String = "default"

    /// When on, the palette comes from the editable gradient `customStops`
    /// rather than the bundled `.map`.
    var useCustomPalette: Bool = false

    /// Editable gradient control points (see ColorStop / Palette.interpolated).
    var customStops: [ColorStop] = ColorStop.defaultStops

    /// Bumped on any edit to `customStops` so the Renderer knows to rebuild
    /// the palette texture. (Cheaper than diffing the array each frame.)
    var paletteRevision: Int = 0

    /// Call after mutating `customStops`.
    func paletteEdited() { paletteRevision &+= 1 }

    /// Palette cycles per iteration: `t = fract(iterationCount * colorScale + offset)`.
    /// Default 1/256 — the first 256 iterations sweep the palette once (Fractint-style).
    var colorScale: Double = 1.0 / 256.0

    /// Animate the palette offset over time.
    var cycleColors: Bool = false

    /// Palette cycles per second when `cycleColors` is on.
    var cycleSpeed: Double = 0.15

    /// Set to request a PNG export; Renderer performs it and clears this.
    var pendingExport: ExportSpec?

    /// Set by the "Export App Icon Set…" menu command — Renderer picks this up, renders
    /// the current fractal at the 7 unique pixel sizes Apple's AppIcon.appiconset needs,
    /// and writes both PNGs and a Contents.json into `<folder>/AppIcon.appiconset/`.
    var pendingIconExport: URL?

    /// Set when a multi-entry `.par` is opened; ContentView shows a picker sheet.
    var pendingParImport: ParImport?

    /// Back-channel to the currently-active `Renderer`. Set by `MetalView` when
    /// it creates its coordinator; read by the animation exporter to render
    /// frames off-screen at preset sizes. Not part of view state — purely a
    /// service handle.
    weak var renderer: Renderer?

    /// Height (in complex-plane units) shown at magnification 1.
    static let baseHeight: Double = 2.5

    /// Move the viewport to the "home" position for the current type/plane.
    func resetViewport() {
        let home: (centerX: Double, centerY: Double, magnification: Double)
        switch type {
        case .ifs:     home = IFSLibrary.homeViewport(named: ifsName)
        case .lsystem: home = LSystemLibrary.homeViewport(named: lsystemName, iterations: lsystemIterations)
        default:       home = type.homeViewport(julia: julia)
        }
        centerX = home.centerX
        centerY = home.centerY
        magnification = home.magnification
    }

    /// Reset the viewport and the iteration cap.
    func reset() {
        resetViewport()
        maxIterations = 256
    }

    // MARK: Navigation history (browser-style ⌘[ / ⌘] viewport undo/redo)

    /// One entry in the navigation stack. Captures the "what fractal am I looking at, and
    /// from where?" subset of state — type/julia, centre + magnification, and the Julia
    /// constant. Other slider-driven params (power, attractor a/b/c/d, fnShift, etc.)
    /// follow the user's *current* settings rather than being part of the history, so
    /// undoing doesn't yank a slider you just nudged.
    struct NavSnapshot: Equatable {
        var type: FractalType
        var julia: Bool
        var centerX: Double, centerY: Double, magnification: Double
        var juliaCX: Double, juliaCY: Double
    }

    private var navStack: [NavSnapshot] = []
    private var navIndex: Int = -1
    private static let navStackMax = 200

    init() {
        snapshotNav()       // seed the history with the launch-time view
    }

    var canUndoNav: Bool { navIndex > 0 }
    var canRedoNav: Bool { navIndex >= 0 && navIndex < navStack.count - 1 }

    /// Snapshot the current viewport-ish state into the history. Dedups against the
    /// current head, truncates any pending redo branch, and caps the stack length.
    /// Call after a user-driven navigation event ends (mouseUp, scroll-stop, type
    /// change, ⇧-click julia, Reset, .par load).
    func snapshotNav() {
        let snap = NavSnapshot(type: type, julia: julia,
                               centerX: centerX, centerY: centerY,
                               magnification: magnification,
                               juliaCX: juliaCX, juliaCY: juliaCY)
        if navIndex >= 0, navStack[navIndex] == snap { return }
        if navIndex + 1 < navStack.count { navStack.removeSubrange((navIndex + 1)...) }
        navStack.append(snap)
        navIndex = navStack.count - 1
        if navStack.count > Self.navStackMax {
            let drop = navStack.count - Self.navStackMax
            navStack.removeFirst(drop)
            navIndex -= drop
        }
    }

    func undoNav() {
        guard canUndoNav else { return }
        navIndex -= 1
        applyNavSnapshot(navStack[navIndex])
    }
    func redoNav() {
        guard canRedoNav else { return }
        navIndex += 1
        applyNavSnapshot(navStack[navIndex])
    }
    private func applyNavSnapshot(_ s: NavSnapshot) {
        type = s.type
        julia = s.julia
        centerX = s.centerX
        centerY = s.centerY
        magnification = s.magnification
        juliaCX = s.juliaCX
        juliaCY = s.juliaCY
    }
}
