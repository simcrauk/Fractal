//
//  Slideshow.swift
//  Two things:
//   • Surprise Me — one-shot random fractal type / params / palette.
//   • Slideshow — auto-advance every N seconds through either the user's
//     bookmarks (default) or a fresh random fractal each tick. Pause / resume
//     lets you linger on the current one without stopping the timer.
//
//  Designed so a future "fade" or "Ken Burns" transition can hook into
//  `advance(state:)` — the controller is the single place the next slide is
//  chosen and applied.
//

import AppKit
import Foundation

@Observable
final class Slideshow {
    static let shared = Slideshow()

    enum Mode { case bookmarks, random }

    private(set) var isRunning: Bool = false
    private(set) var isPaused: Bool = false
    private(set) var mode: Mode = .bookmarks
    var interval: TimeInterval = 8.0

    /// Picked from when the menu builds the Interval submenu.
    static let availableIntervals: [TimeInterval] = [3, 5, 8, 15, 30, 60]

    private var timer: Timer?
    private var bookmarkOrder: [URL] = []     // shuffled queue (bookmarks mode)
    private var bookmarkIndex: Int = 0

    private init() {}

    // MARK: - Slideshow control

    func start(mode: Mode, state: FractalState) {
        stop()
        self.mode = mode
        if mode == .bookmarks {
            let items = Bookmarks.shared.items
            guard !items.isEmpty else {
                NSSound.beep()
                let a = NSAlert()
                a.messageText = "No bookmarks to slideshow"
                a.informativeText = "Add a few views to Bookmarks (⌘D) first, then try again."
                a.runModal()
                return
            }
            bookmarkOrder = items.map { $0.url }.shuffled()
            bookmarkIndex = 0
        }
        isRunning = true
        isPaused = false
        advance(state: state)                     // show the first slide immediately
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.isRunning, !self.isPaused else { return }
            self.advance(state: state)
        }
        if let t = timer { RunLoop.main.add(t, forMode: .common) }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        isRunning = false
        isPaused = false
    }

    func pauseToggle() {
        guard isRunning else { return }
        isPaused.toggle()
    }

    /// Advance to the next slide. Public so the user can ⌘→ through manually.
    func advance(state: FractalState) {
        switch mode {
        case .bookmarks:
            // Refresh the queue if the user added/removed bookmarks mid-show.
            let live = Bookmarks.shared.items.map { $0.url }
            if bookmarkOrder.isEmpty || !bookmarkOrder.allSatisfy(live.contains) {
                bookmarkOrder = live.shuffled()
                bookmarkIndex = 0
                if bookmarkOrder.isEmpty { stop(); return }
            }
            let url = bookmarkOrder[bookmarkIndex % bookmarkOrder.count]
            bookmarkIndex += 1
            if bookmarkIndex >= bookmarkOrder.count {                    // reshuffle each lap
                bookmarkOrder.shuffle(); bookmarkIndex = 0
            }
            if let entry = ParFile.parse(contentsOf: url).first {
                ParFile.apply(entry, to: state)
                state.snapshotNav()
            }
        case .random:
            Slideshow.randomize(state: state)
        }
    }

    // MARK: - Surprise Me (one-shot random fractal)

    /// Curated list of types worth landing on in a random pick — drops Formula
    /// (needs a compile + specific frm pick), the slow standalone simulations
    /// (Plasma / Cellular / Ant / DLA — fine if you ask for them but jarring in
    /// a slideshow), and the 4-D quaternion/julibrot/hypercomplex variants
    /// (Mandelbulb and Quaternion Julia still ride along).
    private static let randomPool: [FractalType] = [
        .mandelbrot, .burningShip, .tricorn, .multibrot,
        .newton, .halley, .phoenix, .lambda, .manowar, .spider,
        .lambdaFn,
        .barnsley1, .barnsley2, .barnsley3,
        .magnet1, .magnet2,
        .sierpinski, .unity, .tetrate,
        .marksMandel, .marksPwr, .timsError,
        .manFnZsqrd, .manFnExp, .dividebrot5, .volterraLotka, .escherJulia,
        .fnPlusFnPix, .fnTimesFn, .fnTimesZPlusZ,
        .sqrFn, .sqrOneOverFn, .fnOfZSqr,
        .fnPlusFn, .fnOrFn, .lambdaFnOrFn, .popcornJul,
        .frothyBasin, .lyapunov,
        .henon, .deJong, .ifs, .hopalong, .martin, .gingerbread,
        .pickover, .latoocarfian, .chip, .clifford, .ikeda, .tinkerbell,
        .kamtorus, .icons,
        .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d,
        .juliaInverse, .dynamic,
        .bifurcation, .lsystem,
        .mandelbulb, .quaternionJulia,
    ]

    /// Pick a random fractal type / Julia flag / parameters / palette and apply
    /// to `state`. Uses each type's home viewport, so the result is always a
    /// reasonable starting point — explore from there with pan/zoom.
    static func randomize(state: FractalState) {
        guard let type = randomPool.randomElement() else { return }
        state.type = type

        // Julia plane — 50% when the family supports it. Pick a c near a known-good seed.
        if type.supportsJulia, Bool.random() {
            state.julia = true
            let (cx, cy) = type.defaultJuliaC
            // Small jitter so we don't always land on the literal default.
            let jitter = 0.18
            state.juliaCX = cx + Double.random(in: -jitter ... jitter)
            state.juliaCY = cy + Double.random(in: -jitter ... jitter)
        } else {
            state.julia = false
        }

        // Type-specific random parameter wiggles.
        switch type {
        case .multibrot:
            state.power = Double(Int.random(in: 3 ... 7))
        case .newton:
            state.power = Double(Int.random(in: 3 ... 7))
        case .marksMandel, .dividebrot5:
            state.power = Double.random(in: 1.5 ... 3.5)
        case .lambdaFn, .marksPwr, .timsError, .manFnZsqrd, .manFnExp:
            state.transcendental = TranscendentalFn.allCases.randomElement() ?? .sin
        case .fnPlusFnPix, .fnTimesFn, .fnPlusFn, .fnOrFn, .lambdaFnOrFn, .popcornJul:
            state.transcendental  = TranscendentalFn.allCases.randomElement() ?? .sin
            state.transcendental2 = TranscendentalFn.allCases.randomElement() ?? .sin
            if type == .popcornJul {
                state.transcendental3 = TranscendentalFn.allCases.randomElement() ?? .sin
                state.transcendental4 = TranscendentalFn.allCases.randomElement() ?? .tan
            }
            if type == .fnOrFn || type == .lambdaFnOrFn {
                state.fnShift = Double.random(in: 0.1 ... 1.5)
            }
        case .sqrFn, .sqrOneOverFn, .fnOfZSqr, .fnTimesZPlusZ:
            state.transcendental = TranscendentalFn.allCases.randomElement() ?? .sin
        case .ifs:
            if let n = IFSLibrary.availableNames.randomElement() { state.ifsName = n }
        case .lsystem:
            if let n = LSystemLibrary.availableNames.randomElement() { state.lsystemName = n }
            state.lsystemIterations = Int.random(in: 3 ... 5)
        case .lyapunov:
            // Pick a random short A/B sequence — different sequences give wildly different patterns.
            let seqs = ["AB", "BBABA", "AABAB", "AAAAAABBBBBB", "BBBBBBAAAAAA", "ABBA", "AABB"]
            state.lyapunovSequence = seqs.randomElement() ?? "AB"
        case .henon, .deJong, .hopalong, .martin, .gingerbread,
             .pickover, .latoocarfian, .chip, .quadruptwo, .threeply,
             .kamtorus, .icons, .clifford, .ikeda, .tinkerbell,
             .juliaInverse, .dynamic,
             .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d:
            // Start from each attractor's vetted defaults rather than throwing dice at chaotic
            // ODE/map params — random attractor coefficients diverge to a blank screen more
            // often than they produce something pretty. Pan/zoom shows the differences instead.
            state.applyAttractorDefaults()
        default:
            break
        }

        // Random palette — picks from .map files when not on the custom gradient.
        if let p = Palette.availableNames.randomElement() {
            state.paletteName = p
            state.useCustomPalette = false
        }

        // Reset to the type's home viewport (always photogenic) and snapshot for ⌘[.
        state.resetViewport()
        state.maxIterations = 256
        state.snapshotNav()
    }
}
