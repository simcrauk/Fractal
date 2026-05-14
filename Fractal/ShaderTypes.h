//
//  ShaderTypes.h
//  Types shared between Swift and the Metal shaders.
//
//  Included by Fractal-Bridging-Header.h (for Swift) and by Shaders.metal.
//

#ifndef ShaderTypes_h
#define ShaderTypes_h

#ifndef __METAL_VERSION__
#import <Foundation/Foundation.h>
#endif

#include <simd/simd.h>

/// Parameters for the iteration (compute) pass.
///
/// The viewport centre and the per-pixel span are passed as emulated double
/// precision: each value is the unevaluated sum (hi + lo) of two floats. The
/// kernel uses them at full precision when `useDoubleDouble` is set; otherwise
/// it just uses the `*Hi` parts as ordinary floats.
typedef struct {
    /// Centre of the view: (centerX.hi, centerY.hi).
    vector_float2 centerHi;
    /// Centre of the view, low parts: (centerX.lo, centerY.lo).
    vector_float2 centerLo;
    /// Complex-plane units per output pixel (same for x and y): (span.hi, span.lo).
    /// gid.y == 0 is the top row, so the kernel subtracts in the y direction.
    vector_float2 spanHiLo;
    /// The Julia constant `c` (single precision; used only in dynamical/Julia mode).
    /// For Complex-Newton, repurposed as the *complex degree* d.
    vector_float2 juliaC;
    /// A second complex parameter (re-used by several families):
    ///  • cmplxMarks: the (real, imag) exponent e — the kernel uses (e.x − 1, e.y) as `pwr`.
    ///  • complexNewton: the complex root r in `f(z) = z^d − r`.
    /// Unused (zero) for other families. Same Swift backing as formulaP2X/Y.
    vector_float2 p2;
    /// Output image size in pixels.
    vector_uint2 size;
    /// Iteration cap; a pixel that never escapes by this count is "inside".
    uint32_t maxIterations;
    /// Which fractal family to draw (matches Swift's FractalType raw value).
    uint32_t fractalType;
    /// 0 = parameter plane (c = pixel, z0 = 0); 1 = dynamical/Julia plane
    /// (c = juliaC, z0 = pixel). Ignored by families without a Julia variant.
    uint32_t juliaMode;
    /// 1 = run the escape-time loop in emulated double precision (deep zoom).
    uint32_t useDoubleDouble;
    /// Escape test: the orbit has escaped once |z|^2 >= this value.
    float bailoutSquared;
    /// Exponent k for the Multibrot family (`zᵏ + c`) / degree n for Newton.
    float power;
    /// Transcendental function for the `λ·fn(z)` family — fn0 selector (TranscendentalFn raw value).
    uint32_t transcendental;
    /// Additional fn selectors for the fn-combination family. fn1 covers TRIG2 types
    /// (`mandel/julia/manlam/lambda(fn||fn)`, `fn+fn`, `fn*fn`, Richard8, popcornjul);
    /// fn2/fn3 are popcornjul only.
    uint32_t fn1;
    uint32_t fn2;
    uint32_t fn3;
    /// `(fn||fn)` family's threshold: use fn0 while |z|² < `fnShift`, fn1 once it grows.
    float fnShift;
    /// Lyapunov sequence: bit i (LSB-first) selects the y-param (1) or x-param (0)
    /// for the i-th iteration, repeating every `lyapunovSeqLen` iterations.
    uint32_t lyapunovSeq;
    uint32_t lyapunovSeqLen;
} FractalUniforms;

/// Parameters for the colourise (render) pass.
typedef struct {
    /// Multiplier applied to the (smooth) iteration count before the palette.
    float colorScale;
    /// Cyclic offset into the palette.
    float colorOffset;
} ColorUniforms;

/// Parameters for the orbit-accumulation (compute) pass.
typedef struct {
    /// Attractor parameters (a, b, c, d).
    vector_float4 params;
    /// Complex-plane coordinate at the centre of the image.
    vector_float2 center;
    /// Output image size in pixels.
    vector_uint2 size;
    /// Complex-plane units per output pixel.
    float pixelSpan;
    /// Which orbit fractal (matches Swift's FractalType raw value).
    uint32_t fractalType;
    /// Number of independent orbits (threads) to run.
    uint32_t pointCount;
    /// Iterations per orbit (the first few are burn-in, not plotted).
    uint32_t iterationsPerPoint;
    /// Seed for the per-thread RNG.
    uint32_t randomSeed;
    /// If > 0, run the chaos game with this many affine maps (from the ifsMaps
    /// buffer, layout [a,b,c,d,e,f,cumprob] per map) instead of the nonlinear step.
    uint32_t ifsMapCount;
} OrbitUniforms;

/// Parameters for the orbit tone-map (render) pass.
typedef struct {
    /// Image width in pixels (to index the hit buffer).
    uint32_t width;
    /// Density (in [0,1] after log-normalisation) → palette position multiplier.
    float colorScale;
    /// Cyclic offset into the palette.
    float colorOffset;
} OrbitColorUniforms;

/// Parameters for the L-system line render pass.
typedef struct {
    /// Complex-plane coordinate at the centre of the image.
    vector_float2 center;
    /// Image size in pixels.
    vector_float2 size;
    /// Complex-plane units per output pixel.
    float pixelSpan;
    /// Cyclic offset (shifts which palette colour the lines are drawn in).
    float colorOffset;
} LineUniforms;

/// Parameters for the runtime-compiled `.frm` formula kernel. (The generated
/// Metal source declares a struct with this exact layout — keep them in sync.)
typedef struct {
    vector_float2 center;
    vector_float2 p1;        // = (juliaCX, juliaCY)
    vector_float2 p2;
    vector_float2 p3;
    vector_uint2 size;
    float pixelSpan;
    uint32_t maxIterations;
} FormulaUniforms;

/// Parameters for the 3-D raymarch (sphere-tracer) render pass.
typedef struct {
    /// Quaternion-Julia constant c (x,y,z,w); ignored for the Mandelbulb.
    vector_float4 quaternionC;
    /// Output image size in pixels.
    vector_float2 viewSize;
    /// Orbit-camera angles (radians) and dolly (camera distance ∝ 1/zoom).
    float yaw;
    float pitch;
    float zoom;
    /// Mandelbulb exponent (ignored for the Quaternion Julia).
    float power;
    /// Which 3-D fractal (matches Swift's FractalType raw value).
    uint32_t fractalType;
    /// Distance-estimator iteration cap.
    uint32_t maxIterations;
    /// Surface-colour controls (multiplier & cyclic offset into the palette).
    float colorScale;
    float colorOffset;
} Raymarch3DUniforms;

#endif /* ShaderTypes_h */
