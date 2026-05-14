//
//  FractalType.swift
//  The fractal family currently being drawn. Raw values are shared with the
//  Metal kernels (see ShaderTypes.h / Shaders.metal), so don't renumber them.
//
//  Two render modes:
//   • escape-time — per-pixel z → f(z) iteration (Mandelbrot family, Newton);
//     uses the two-pass compute→colourise pipeline.
//   • orbit       — iterate orbits and splat points into a density buffer
//     (strange attractors); uses the accumulate→tonemap pipeline.
//

import Foundation

enum RenderMode {
    case escapeTime     // per-pixel z → f(z) loop; two-pass compute→colourise
    case orbit          // splat orbit points into a density buffer; accumulate→tonemap
    case histogram      // per-column 1-D-map plot into a density buffer; accumulate→tonemap
    case lsystem        // turtle-graphics line segments; line-primitive render
    case raymarch3D     // distance-estimator sphere tracer (3-D fractals)
}

/// Transcendental function for the `λ·fn(z)` family. Raw values are shared with
/// the Metal kernel (see Shaders.metal `kFn…`), so don't renumber.
enum TranscendentalFn: UInt32, CaseIterable, Identifiable {
    case sin = 0, cos = 1, sinh = 2, cosh = 3, exp = 4, log = 5, sqr = 6, tan = 7
    var id: UInt32 { rawValue }
    var displayName: String {
        switch self {
        case .sin: return "sin";  case .cos: return "cos";  case .sinh: return "sinh"
        case .cosh: return "cosh"; case .exp: return "exp"; case .log: return "log"
        case .sqr: return "z²";   case .tan: return "tan"
        }
    }
    /// Name used in Fractint `.par` `function=` fields.
    var parName: String { self == .sqr ? "sqr" : displayName }
    static func from(parName: String) -> TranscendentalFn? {
        let n = parName.lowercased()
        if n == "cosxx" { return .cos }                 // Fractint's old buggy cos
        return allCases.first { $0.displayName.lowercased() == n || $0.parName.lowercased() == n }
    }
}

enum FractalType: UInt32, CaseIterable, Identifiable {
    case mandelbrot  = 0
    case burningShip = 1
    case tricorn     = 2
    case multibrot   = 3
    case newton      = 4           // Newton's method on zⁿ − 1 (degree from `power`)
    case phoenix     = 5           // z' = z² + Re(c) + Im(c)·z_prev
    case lambda      = 6           // z' = λ·z·(1 − z)
    case manowar     = 7           // z' = z² + z_prev + c
    case spider      = 8           // z' = z² + c ;  c' = c/2 + z'
    case halley      = 9           // Halley's method on z³ − 1
    case lambdaFn    = 10          // z' = λ·fn(z), fn selected by `transcendental`
    case formula     = 11          // user formula from a .frm file (runtime-compiled kernel)
    case barnsley1   = 12          // Barnsley 1:  z' = c·(z − sign(Re z))
    case barnsley2   = 13          // Barnsley 2:  sign test on (Re z·Im c + Im z·Re c)
    case barnsley3   = 14          // Barnsley 3:  z' = z² − 1 (+ c·Re z terms when Re z ≤ 0)
    case magnet1     = 15          // Magnet 1:  z' = ((z²+c−1)/(2z+c−2))²
    case magnet2     = 16          // Magnet 2:  cubic magnet map
    case sierpinski  = 17          // Sierpinski gasket (iterated fold-and-double map)
    case unity       = 18          // z' = (2 − |z|²)²·Re z   (componentwise)
    case tetrate     = 19          // z' = c^z   (iterated exponentiation)
    case marksMandel = 20          // Marks: z' = c₀^(e−1)·z² + c   (e ≥ 1 real exponent)
    case marksPwr    = 21          // Marks pwr:  z' = z₀^(z₀−1) · fn(z) + pixel
    case timsError   = 22          // Tim's error: marksPwr with a deliberate temp-reuse bug
    case manFnZsqrd  = 23          // Biomorph:  z' = fn(z) + z² + c
    case manFnExp    = 24          // Biomorph:  z' = fn(z) + eᶻ + c
    case dividebrot5 = 25          // Muth:      z' = z² / (z^(−a) + b) + c
    case volterraLotka = 26        // Volterra-Lotka ODE (forward-Euler step), no c
    case escherJulia = 27          // Escher: nested Julia-of-Julia (outer c=0, inner = juliaC)
    case cmplxMarks  = 28          // Marks family with a complex exponent (cmplxmarksmand / cmplxmarksjul)
    case complexNewton = 29        // Newton on z^d − r with complex d and r (= complexnewton / complexbasin)
    // fn-combination family (TRIG1/TRIG2/TRIG4 — fn1/2/3 selectors live on FractalState)
    case fnPlusFnPix  = 30         // Richard8:    z' = fn0(z) + p2·fn1(c)            (Mandel-only)
    case fnTimesFn    = 31         // TrigXTrig:   z' = fn0(z) · fn1(z)
    case fnTimesZPlusZ = 32        // ZXTrigPlusZ: z' = p1·z·fn0(z) + p2·z              (TRIG1)
    case sqrFn        = 33         // z' = (fn0(z))²
    case sqrOneOverFn = 34         // z' = (1/fn0(z))²
    case fnOfZSqr     = 35         // z' = fn0(z²)
    case fnPlusFn     = 36         // TrigPlusTrig: z' = p1·fn0(z) + p2·fn1(z)
    case fnOrFn       = 37         // mandel/julia(fn||fn):  z' = c + (|z|² < shift ? fn0(z) : fn1(z))
    case lambdaFnOrFn = 38         // manlam/lambda(fn||fn): z' = λ · (|z|² < shift ? fn0(z) : fn1(z))
    case popcornJul   = 39         // popcornjul: 4-fn coupled-trig map (TRIG4)
    case frothyBasin  = 40         // Newton-like map z' = z² − z − a·iz; 3 attracting basins
    case plasma       = 41         // fBm value-noise "plasma cloud" (not really iterated)
    case cellular     = 42         // 1-D cellular automaton, rendered row-by-row (CPU)
    case langtonAnt   = 43         // Langton's ant ("turkmite") — CPU simulation, cycling cell colours
    case dla          = 44         // Diffusion-limited aggregation — random-walker particles sticking to a cluster
    case lyapunov    = 50          // per-pixel parameter-space (Lyapunov exponent)
    // orbit / strange-attractor family
    case henon       = 100
    case deJong      = 101
    case ifs         = 102         // iterated function system (chaos game)
    case hopalong    = 103         // Barry Martin's Hopalong:  tmp = y − sign(x)·√|b·x−c|
    case martin      = 104         // Martin:  tmp = y − sin(x);  y = a − x;  x = tmp
    case gingerbread = 105         // Gingerbread man:  x' = 1 − y + |x|
    case pickover    = 106         // Pickover "King's Dream" (z ≈ sin(x) approximation; true 3-D Z later)
    case latoocarfian = 107        // Pickover Latoocarfian (all four fns hard-coded to sin for now)
    case chip        = 108         // Michael Peters' Chip / HOP
    case quadruptwo  = 109         // HOP — Quadruptwo
    case threeply    = 110         // HOP — Threeply
    case kamtorus    = 111         // KAM-torus standard map (2-D: nested invariant curves)
    case icons       = 112         // Field–Golubitsky symmetric icons (degree=5 hardcoded for now)
    case clifford    = 113         // Pickover Clifford attractor (non-Fractint, well-known)
    case ikeda       = 114         // Ikeda map (non-Fractint, well-known)
    case tinkerbell  = 115         // Tinkerbell map (non-Fractint, well-known)
    case juliaInverse = 116        // Inverse-iteration Julia set (z ← ±√(z − c), random branch)
    case dynamic      = 117        // ODE phase-portrait toy: y' = y + dt·sin(x + a·sin(b·x)), …
    // 3-D ODE / map attractors — run on the 3-D orbit kernel (float3 state)
    case lorenz      = 120         // classic Lorenz attractor, plotted (x, z)
    case lorenz3d    = 121         // Lorenz, plotted (x, y) — viewed "from above"
    case lorenz3d1   = 122         // Lorenz 1-lobe variant
    case lorenz3d3   = 123         // Lorenz 3-lobe variant
    case lorenz3d4   = 124         // Lorenz 4-lobe variant
    case rossler3d   = 125         // Rössler attractor
    // histogram / diagram family
    case bifurcation = 150         // logistic-map bifurcation diagram
    // turtle / line family
    case lsystem     = 200         // L-system (turtle graphics)
    // 3-D raymarched family
    case mandelbulb      = 300     // z' = z^k + c in spherical 3-D coords
    case quaternionJulia = 301     // q' = q² + c over quaternions, sliced to 3-D
    case julibrot        = 302     // 3-D slice of the 4-D Mandelbrot/Julia family
    case hypercomplexJ   = 303     // Hypercomplex Julia: h² + c with commutative 4-D multiplication
    case mandelbox       = 304     // Mandelbox: box-fold + sphere-fold + scale (3-D folding fractal)

    var id: UInt32 { rawValue }

    var renderMode: RenderMode {
        switch self {
        case .henon, .deJong, .ifs, .hopalong, .martin, .gingerbread, .pickover,
             .latoocarfian, .chip, .quadruptwo, .threeply, .kamtorus,
             .icons, .clifford, .ikeda, .tinkerbell, .juliaInverse, .dynamic,
             .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d: return .orbit
        case .bifurcation:                 return .histogram
        case .lsystem:                     return .lsystem
        case .mandelbulb, .quaternionJulia, .julibrot, .hypercomplexJ, .mandelbox: return .raymarch3D
        default:                           return .escapeTime
        }
    }

    var displayName: String {
        switch self {
        case .mandelbrot:  return "Mandelbrot"
        case .burningShip: return "Burning Ship"
        case .tricorn:     return "Tricorn"
        case .multibrot:   return "Multibrot (zᵏ + c)"
        case .newton:      return "Newton (zⁿ − 1)"
        case .phoenix:     return "Phoenix"
        case .lambda:      return "Lambda (λz(1−z))"
        case .manowar:     return "Manowar"
        case .spider:      return "Spider"
        case .halley:      return "Halley (z³ − 1)"
        case .lambdaFn:    return "λ·fn(z)"
        case .formula:     return "Formula (.frm)"
        case .barnsley1:   return "Barnsley 1"
        case .barnsley2:   return "Barnsley 2"
        case .barnsley3:   return "Barnsley 3"
        case .magnet1:     return "Magnet 1"
        case .magnet2:     return "Magnet 2"
        case .sierpinski:  return "Sierpinski gasket"
        case .unity:       return "Unity"
        case .tetrate:     return "Tetrate (c^z)"
        case .marksMandel: return "Marks Mandel"
        case .marksPwr:    return "Marks Pwr"
        case .timsError:   return "Tim’s error"
        case .manFnZsqrd:  return "fn(z) + z² + c"
        case .manFnExp:    return "fn(z) + eᶻ + c"
        case .dividebrot5: return "Dividebrot5"
        case .volterraLotka: return "Volterra–Lotka"
        case .escherJulia: return "Escher Julia"
        case .cmplxMarks:  return "Marks (complex e)"
        case .complexNewton: return "Complex Newton"
        case .fnPlusFnPix: return "fn(z) + fn(pix)"
        case .fnTimesFn:   return "fn · fn"
        case .fnTimesZPlusZ: return "fn·z + z"
        case .sqrFn:       return "sqr(fn)"
        case .sqrOneOverFn: return "sqr(1/fn)"
        case .fnOfZSqr:    return "fn(z·z)"
        case .fnPlusFn:    return "fn + fn"
        case .fnOrFn:      return "(fn ‖ fn)"
        case .lambdaFnOrFn: return "λ·(fn ‖ fn)"
        case .popcornJul:  return "Popcorn-Julia"
        case .frothyBasin: return "Frothy basin"
        case .plasma:      return "Plasma cloud"
        case .cellular:    return "Cellular (1-D CA)"
        case .langtonAnt:  return "Langton’s ant"
        case .dla:         return "Diffusion (DLA)"
        case .lyapunov:    return "Lyapunov"
        case .henon:       return "Hénon attractor"
        case .deJong:      return "de Jong attractor"
        case .ifs:         return "IFS (chaos game)"
        case .hopalong:    return "Hopalong"
        case .martin:      return "Martin"
        case .gingerbread: return "Gingerbread man"
        case .pickover:    return "Pickover (King’s Dream)"
        case .latoocarfian: return "Latoocarfian"
        case .chip:        return "Chip"
        case .quadruptwo:  return "Quadruptwo"
        case .threeply:    return "Threeply"
        case .kamtorus:    return "KAM torus"
        case .icons:       return "Symmetric icons"
        case .clifford:    return "Clifford"
        case .ikeda:       return "Ikeda"
        case .tinkerbell:  return "Tinkerbell"
        case .juliaInverse: return "Julia inverse (IIM)"
        case .dynamic:     return "Dynamic"
        case .lorenz:      return "Lorenz (2-D, x/z)"
        case .lorenz3d:    return "Lorenz 3-D"
        case .lorenz3d1:   return "Lorenz 1-lobe"
        case .lorenz3d3:   return "Lorenz 3-lobe"
        case .lorenz3d4:   return "Lorenz 4-lobe"
        case .rossler3d:   return "Rössler"
        case .bifurcation: return "Bifurcation diagram"
        case .lsystem:     return "L-system"
        case .mandelbulb:      return "Mandelbulb"
        case .quaternionJulia: return "Quaternion Julia"
        case .julibrot:    return "Julibrot"
        case .hypercomplexJ: return "Hypercomplex Julia"
        case .mandelbox:   return "Mandelbox"
        }
    }

    /// Whether the `power` parameter applies (Multibrot k, Newton degree, Mandelbulb power,
    /// Marks exponent e, Dividebrot5 a, Plasma graininess, Mandelbox scale).
    var usesPower: Bool {
        switch self {
        case .multibrot, .newton, .mandelbulb, .marksMandel, .dividebrot5, .plasma, .mandelbox: return true
        default: return false
        }
    }

    /// Whether the `transcendental` (fn0) selector applies.
    var usesTranscendental: Bool {
        switch self {
        case .lambdaFn, .marksPwr, .timsError, .manFnZsqrd, .manFnExp,
             .fnPlusFnPix, .fnTimesFn, .fnTimesZPlusZ, .sqrFn, .sqrOneOverFn, .fnOfZSqr,
             .fnPlusFn, .fnOrFn, .lambdaFnOrFn, .popcornJul: return true
        default: return false
        }
    }

    /// Whether the fn1 selector applies (TRIG2+ types).
    var usesFn1: Bool {
        switch self {
        case .fnPlusFnPix, .fnTimesFn, .fnPlusFn, .fnOrFn, .lambdaFnOrFn, .popcornJul: return true
        default: return false
        }
    }
    /// Whether the fn2/fn3 selectors apply (popcorn only — TRIG4).
    var usesFn2: Bool { self == .popcornJul }
    var usesFn3: Bool { self == .popcornJul }

    /// Whether `juliaC` is used as the *coefficient/perturbation* p1 rather than a Julia constant.
    /// Families with `supportsJulia=true` use it as both (perturbation in Mand mode, c in Julia mode);
    /// here we mean "p1 has its own meaning and gets a slider in the UI".
    var usesP1Slider: Bool {
        switch self {
        case .fnPlusFn, .fnTimesZPlusZ, .fnPlusFnPix, .popcornJul: return true
        default: return false
        }
    }
    /// Whether `formulaP2X/Y` carries a coefficient/constant (gets a slider in the UI).
    var usesP2Slider: Bool {
        switch self {
        case .fnPlusFn, .fnTimesZPlusZ, .fnPlusFnPix, .popcornJul: return true
        default: return false
        }
    }
    /// Whether the (fn||fn) shift threshold applies.
    var usesFnShift: Bool { self == .fnOrFn || self == .lambdaFnOrFn }

    /// Whether the quaternion constant (`juliaCX/CY`, `quaternionCZ/CW`) applies.
    var usesQuaternionC: Bool {
        self == .quaternionJulia || self == .hypercomplexJ || self == .julibrot
    }

    /// Orbit families that need the 3-D accumulate kernel (float3 state, projected to 2-D
    /// at splat time). Promote a 2-D type by adding it here — Pickover is genuinely 3-D
    /// (z = sin(x)), so it lives here despite a 2-D-only approximation existing in the
    /// 2-D kernel.
    var uses3DOrbit: Bool {
        switch self {
        case .pickover, .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d:
            return true
        default:
            return false
        }
    }

    /// Whether this family has a meaningful Julia (dynamical-plane) variant.
    var supportsJulia: Bool {
        switch self {
        case .mandelbrot, .burningShip, .tricorn, .multibrot, .phoenix, .lambda, .manowar, .lambdaFn,
             .barnsley1, .barnsley2, .barnsley3, .magnet1, .magnet2,
             .marksMandel, .manFnZsqrd, .manFnExp, .escherJulia, .cmplxMarks,
             .fnOrFn, .lambdaFnOrFn: return true
        default: return false   // Newton, Halley, Spider, Sierpinski, Unity, Tetrate, Marks-pwr/Tim's, Dividebrot5, Volterra-Lotka, Lyapunov, orbit/histogram families
        }
    }

    /// A sensible non-degenerate Julia constant for this family — used the first time the
    /// user picks the "Julia" picker entry. Returning (0, 0) means "leave it alone" (the
    /// kernel will produce a degenerate set but the user can ⇧-click to set it).
    var defaultJuliaC: (Double, Double) {
        switch self {
        case .mandelbrot:   return (-0.4, 0.6)         // classic
        case .burningShip:  return (-1.5, 0.0)
        case .tricorn:      return (-0.5, 0.5)
        case .multibrot:    return (-0.4, 0.6)
        case .phoenix:      return (0.56667, -0.5)     // Fractint default phoenix
        case .lambda:       return (0.85, 0.6)
        case .manowar:      return (0.0, 0.0)
        case .lambdaFn:     return (1.0, 0.4)
        case .barnsley1, .barnsley2, .barnsley3: return (0.6, 1.1)
        case .marksMandel:  return (0.1, 0.9)          // Fractint marksjulia default
        case .manFnZsqrd:   return (-0.5, 0.5)         // Fractint julfn+zsqrd default
        case .fnOrFn:       return (0.0, 0.0)          // shift threshold matters more
        case .lambdaFnOrFn: return (1.0, 0.1)          // Fractint lambda(fn||fn) default
        default:            return (0.0, 0.0)
        }
    }

    /// Whether deep zoom (emulated double precision) is implemented for this family.
    /// Multibrot is *integer-k only* (df64 uses repeated squaring); the Renderer also
    /// checks `state.power` is integer-valued before enabling df64 for it. Transcendental
    /// families (multibrot at fractional k, λ·fn(z), tetrate, biomorphs, marks-pwr, etc.)
    /// stay on the float path — they'd need df64 pow / atan2 / sincos / exp / log.
    var supportsDeepZoom: Bool {
        switch self {
        case .mandelbrot, .burningShip, .tricorn, .multibrot,
             .phoenix, .lambda, .manowar, .spider,
             .barnsley1, .barnsley2, .barnsley3, .sierpinski, .unity,
             .magnet1, .magnet2: return true
        default: return false
        }
    }

    /// Whether dragging the view panes / zooms the fractal. False for CPU-fill types
    /// (Cellular, Ant, DLA) whose simulation fills the iter texture regardless of the
    /// viewport — letting drags happen there just produces meaningless viewport drift.
    var supportsPanZoom: Bool {
        switch self {
        case .cellular, .langtonAnt, .dla: return false
        default:                            return true
        }
    }

    /// Whether the iteration-count cap is meaningful (escape-time + Lyapunov;
    /// Plasma / Cellular / Ant / DLA are standalone CPU simulations with their own
    /// step counts, so the global iteration slider is ignored).
    var usesIterations: Bool {
        guard renderMode == .escapeTime else { return false }
        switch self {
        case .plasma, .cellular, .langtonAnt, .dla: return false
        default:                                    return true
        }
    }

    /// Multiplier for the colour-density slider. Iteration-count families want 1
    /// (the slider means "palette cycles per ~256 iterations"); families whose
    /// value is already roughly [0,1] (density, Lyapunov exponent) want ~256.
    var colorScaleHint: Double {
        switch renderMode {
        case .orbit, .histogram: return 256
        case .escapeTime:
            if self == .lyapunov { return 256 }
            // The new fn-combination family escapes very fast (c + sin(z) etc.) — typical
            // smoothed n is in [0, 10], so without a boost the palette only covers a few
            // entries near 0 and the image looks all-black. (lambdaFn/tetrate/etc. already
            // span a wider iteration range — leave them at 1 so the existing look stands.)
            switch self {
            case .fnPlusFn, .fnTimesFn, .fnTimesZPlusZ, .sqrFn, .sqrOneOverFn, .fnOfZSqr,
                 .fnPlusFnPix, .fnOrFn, .lambdaFnOrFn:
                return 32
            default:
                return 1     // popcornjul covers a wider iteration range; no boost needed.
            }
        case .lsystem:           return 1     // unused (line colour comes from a fixed palette position)
        case .raymarch3D:        return 256   // colours the surface by an orbit-trap value in [0,1]-ish
        }
    }

    /// "Home" viewport for this family: (centerX, centerY, magnification).
    /// `julia` selects the dynamical plane (c fixed) vs the parameter plane.
    func homeViewport(julia: Bool) -> (centerX: Double, centerY: Double, magnification: Double) {
        if julia && renderMode == .escapeTime {
            switch self {
            case .magnet1, .magnet2: return (0.0, 0.0, 0.21)   // Fractint magnet-J view ≈ (-8,8,-6,6)
            case .manFnExp:          return (0.0, 0.0, 0.42)   // julfn+exp view (-4,4,-3,3)
            case .escherJulia:       return (0.0, 0.0, 1.04)   // (-1.6,1.6,-1.2,1.2)
            case .fnOrFn, .lambdaFnOrFn: return (0.0, 0.0, 0.42)  // both M & J views are (-4,4,-3,3)
            default:                 return (0.0, 0.0, 0.7)
            }
        }
        switch self {
        case .mandelbrot:  return (-0.5,  0.0,  1.0)
        case .burningShip: return (-0.5, -0.5,  0.7)
        case .tricorn:     return (-0.25, 0.0,  0.85)
        case .multibrot:   return ( 0.0,  0.0,  1.0)
        case .newton:      return ( 0.0,  0.0,  0.8)
        case .formula:     return (-0.5,  0.0,  1.0)    // formulas vary; the user pans
        case .barnsley1, .barnsley2, .barnsley3:
                           return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .magnet1:     return ( 0.0,  0.0,  0.42)   // view (-4, 4, -3, 3)
        case .magnet2:     return ( 1.1,  0.0,  0.64)   // view (-1.5, 3.7, -1.95, 1.95)
        case .sierpinski:  return ( 0.4,  0.4,  0.96)   // view (-1.33, 2.13, -0.9, 1.7)
        case .unity:       return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .tetrate:     return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .marksMandel: return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .marksPwr:    return (-0.5,  0.0,  0.83)   // view (-2.5, 1.5, -1.5, 1.5)
        case .timsError:   return ( 0.7,  0.0,  0.46)   // view (-2.9, 4.3, -2.7, 2.7)
        case .manFnZsqrd:  return (-0.5,  0.0,  0.83)   // view (-2.5, 1.5, -1.5, 1.5)
        case .manFnExp:    return ( 0.0,  0.0,  0.21)   // view (-8, 8, -6, 6)
        case .dividebrot5: return (-0.5,  0.0,  0.83)   // view (-2.5, 1.5, -1.5, 1.5)
        case .volterraLotka: return ( 3.0,  2.25, 0.56) // view (0, 6, 0, 4.5)
        case .escherJulia: return ( 0.0,  0.0,  1.04)   // view (-1.6, 1.6, -1.2, 1.2)
        case .cmplxMarks:  return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .complexNewton: return ( 0.0,  0.0,  0.83) // view (-2, 2, -1.5, 1.5)
        case .fnPlusFnPix: return ( 0.0,  0.0,  0.46)   // view (-3.6, 3.6, -2.7, 2.7)
        case .fnTimesFn, .fnTimesZPlusZ, .sqrFn, .sqrOneOverFn, .fnOfZSqr, .fnPlusFn,
             .fnOrFn, .lambdaFnOrFn:
                           return ( 0.0,  0.0,  0.42)   // view (-4, 4, -3, 3)
        case .popcornJul:  return ( 0.0,  0.0,  0.56)   // view (-3, 3, -2.25, 2.25)
        case .frothyBasin: return ( 0.0, -0.255, 0.595) // view (-2.8, 2.8, -2.355, 1.845)
        case .plasma:      return ( 0.0,  0.0,  1.0)    // procedural — pan/zoom moves through noise field
        case .cellular:    return ( 0.0,  0.0,  1.0)    // CA fills the whole texture; viewport irrelevant
        case .langtonAnt:  return ( 0.0,  0.0,  1.0)    // grid-based; viewport ignored
        case .dla:         return ( 0.0,  0.0,  1.0)    // grid-based; viewport ignored
        case .phoenix:     return ( 0.0,  0.0,  0.7)
        case .lambda:      return ( 0.5,  0.0,  0.83)   // λ ∈ ~[-1.5, 2.5]
        case .manowar:     return (-0.5,  0.0,  0.8)
        case .spider:      return ( 0.0,  0.0,  0.9)
        case .halley:      return ( 0.0,  0.0,  0.8)
        case .lambdaFn:    return ( 0.0,  0.0,  0.4)    // fn-types sprawl — zoom out
        case .lyapunov:    return ( 3.0,  3.0,  1.25)   // a, b ∈ ~[2,4]
        case .henon:       return ( 0.0,  0.0,  1.1)
        case .deJong:      return ( 0.0,  0.0,  0.6)
        case .ifs:         return ( 0.0,  0.0,  0.2)    // overridden per-IFS by FractalState.resetViewport()
        case .hopalong:    return ( 0.5,  0.5,  0.59)   // view (-2, 3, -1.625, 2.625)
        case .martin:      return ( 0.0,  0.0,  0.052)  // view (-32, 32, -24, 24)
        case .gingerbread: return ( 2.0,  2.0,  0.19)   // view (-4.5, 8.5, -4.5, 8.5)
        case .pickover:    return ( 0.0,  0.0,  0.625)  // view (-2.667, 2.667, -2, 2)
        case .latoocarfian: return ( 0.0,  0.0,  0.83)  // view (-2, 2, -1.5, 1.5)
        case .chip:        return ( 0.0,  0.0,  0.0022) // view (-760, 760, -570, 570)
        case .quadruptwo:  return (14.7, 17.4, 0.017)   // view (-82.9, 112.3, -55.8, 90.6)
        case .threeply:    return ( 0.0,  0.0,  0.00021) // view (-8000, 8000, -6000, 6000)
        case .kamtorus:    return ( 0.0,  0.0,  1.67)    // view (-1, 1, -0.75, 0.75)
        case .icons:       return ( 0.0,  0.0,  0.83)    // view (-2, 2, -1.5, 1.5)
        case .clifford:    return ( 0.0,  0.0,  0.56)    // view (-3, 3, -2.25, 2.25)
        case .ikeda:       return ( 0.5, -0.5, 0.83)     // view (-1, 2, -2, 1)
        case .tinkerbell:  return (-0.4, -0.55, 1.19)    // view (-1.3, 0.5, -1.6, 0.5)
        case .juliaInverse: return ( 0.0,  0.0,  0.83)   // view (-2, 2, -1.5, 1.5)
        case .dynamic:     return ( 0.0,  0.0,  0.0625)  // view (-20, 20, -20, 20)
        case .lorenz:      return ( 0.0,  15.0, 0.083)   // view (-15, 15, 0, 30) — projection (x, z)
        case .lorenz3d:    return ( 0.0,  0.0,  0.042)   // view (-30, 30, -30, 30)
        case .lorenz3d1:   return ( 0.0,  0.0,  0.042)
        case .lorenz3d3:   return ( 0.0,  0.0,  0.042)
        case .lorenz3d4:   return ( 0.0,  0.0,  0.042)
        case .rossler3d:   return ( 0.0,  10.0, 0.042)   // view (-30, 30, -20, 40)
        case .bifurcation: return ( 3.0,  0.5,  1.8)    // r ∈ ~[2,4], population ∈ ~[0,1]
        case .lsystem:     return ( 0.0,  0.0,  1.0)    // overridden per-L-system by FractalState.resetViewport()
        case .mandelbulb, .quaternionJulia, .julibrot, .hypercomplexJ, .mandelbox:
                           return ( 0.6,  0.3,  1.0)    // (yaw, pitch, zoom) for the orbit camera
        }
    }

    // MARK: Orbit-family parameters (a, b, c, d)

    /// Labels for the attractor parameters this family uses (drives the UI;
    /// empty for escape-time families).
    var attractorParamLabels: [String] {
        switch self {
        case .henon:        return ["a", "b"]
        case .deJong, .pickover, .latoocarfian, .clifford, .ikeda, .tinkerbell:
                            return ["a", "b", "c", "d"]
        case .juliaInverse: return ["c.re", "c.im"]
        case .dynamic:      return ["a", "b", "dt"]
        case .icons:        return ["λ", "α", "β", "γ"]
        case .hopalong, .chip, .quadruptwo, .threeply,
             .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d:
                            return ["a", "b", "c"]            // (dt is hard-coded per type)
        case .martin:       return ["a"]
        case .kamtorus:     return ["angle"]
        case .gingerbread:  return []
        default:            return []
        }
    }

    /// Slider range for each attractor parameter.
    var attractorParamRange: ClosedRange<Double> {
        switch self {
        case .henon:        return 0.0...1.45       // a ~[0.9,1.42], b ~[0,0.45]
        case .deJong, .latoocarfian, .pickover, .hopalong, .clifford, .tinkerbell, .icons:
                            return -3.0...3.0
        case .juliaInverse: return -2.0...2.0
        case .dynamic:      return -5.0...5.0
        case .ikeda:        return -10.0...10.0       // b ≈ 6 default
        case .martin:       return -6.3...6.3       // a ≈ π default
        case .lorenz, .lorenz3d, .lorenz3d1, .lorenz3d3, .lorenz3d4, .rossler3d:
                            return -30.0...30.0
        case .kamtorus:     return -3.15...3.15      // angle in radians
        case .chip, .quadruptwo: return -50.0...50.0
        case .threeply:     return -100.0...100.0
        default:            return -1.0...1.0
        }
    }

    /// Default attractor parameters (a, b, c, d).
    var defaultAttractorParams: (Double, Double, Double, Double) {
        switch self {
        case .henon:        return (1.4, 0.3, 0, 0)
        case .deJong:       return (1.4, -2.3, 2.4, -2.1)
        case .hopalong:     return (0.4, 1, 0, 0)
        case .martin:       return (3.14, 0, 0, 0)
        case .gingerbread:  return (0, 0, 0, 0)
        case .pickover:     return (2.24, 0.43, -0.65, -2.43)
        case .latoocarfian: return (-0.966918, 2.879879, 0.765145, 0.744728)
        case .chip:         return (-15, -19, 1, 0)
        case .quadruptwo:   return (34, 1, 5, 0)
        case .threeply:     return (-55, -1, -42, 0)
        case .kamtorus:     return (1.3, 0, 0, 0)
        case .icons:        return (-2.34, 2.0, 0.2, 0.1)   // λ, α, β, γ (degree=5, ω=0 hard-coded)
        case .clifford:     return (-1.4, 1.6, 1.0, 0.7)
        case .ikeda:        return (0.4, 6.0, 0.9, 0)        // a, b, c, d (d unused)
        case .tinkerbell:   return (0.9, -0.6013, 2.0, 0.5)
        case .juliaInverse: return (-0.11, 0.6557, 0, 0)   // Fractint default Julia c
        case .dynamic:     return (1.0, 3.0, 0.1, 0)        // (a, b, dt) — Fractint defaults
        case .lorenz, .lorenz3d, .lorenz3d1: return (5, 15, 1, 0)
        case .lorenz3d3, .lorenz3d4:         return (10, 28, 2.66, 0)
        case .rossler3d:                     return (0.2, 0.2, 5.7, 0)
        default:            return (0, 0, 0, 0)
        }
    }
}
