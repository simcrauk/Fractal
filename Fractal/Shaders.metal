//
//  Shaders.metal
//  Pass 1: iterate the chosen fractal map per pixel -> r32Float "iteration"
//          texture (renormalised escape count; -1 = interior; for Newton, a
//          basin index packed into thirds of the range).
//  Pass 2: map that texture through a colour palette to the drawable.
//
//  Metal has no `double`. Shallow views iterate in `float` (~10^5 zoom); deeper
//  views switch to emulated double precision (df64: each value is hi + lo, two
//  floats) for ~10^13 zoom. The df64 error-free transforms below rely on
//  fast-math being OFF (see project.yml: MTL_FAST_MATH = NO).
//

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

// MARK: - Emulated double precision (df64): a value is (hi + lo).

typedef float2 df64;    // (hi, lo)

static df64 df_quick_two_sum(float a, float b) {    // requires |a| >= |b|
    float s = a + b;
    return df64(s, b - (s - a));
}
static df64 df_two_sum(float a, float b) {
    float s = a + b;
    float v = s - a;
    return df64(s, (a - (s - v)) + (b - v));
}
static df64 df_two_prod(float a, float b) {         // exact product, fused mul-add
    float p = a * b;
    return df64(p, fma(a, b, -p));
}
static df64 df_from(float a)        { return df64(a, 0.0); }
static df64 df_neg(df64 a)          { return df64(-a.x, -a.y); }
static df64 df_dbl(df64 a)          { return df64(a.x * 2.0, a.y * 2.0); }   // exact

static df64 df_add(df64 a, df64 b) {
    df64 s = df_two_sum(a.x, b.x);
    return df_quick_two_sum(s.x, s.y + a.y + b.y);
}
static df64 df_sub(df64 a, df64 b) {
    df64 s = df_two_sum(a.x, -b.x);
    return df_quick_two_sum(s.x, s.y + a.y - b.y);
}
static df64 df_mul(df64 a, df64 b) {
    df64 p = df_two_prod(a.x, b.x);
    return df_quick_two_sum(p.x, p.y + (a.x * b.y + a.y * b.x));
}
static df64 df_mul_f(df64 a, float b) {
    df64 p = df_two_prod(a.x, b);
    return df_quick_two_sum(p.x, p.y + a.y * b);
}
static df64 df_sqr(df64 a) {
    df64 p = df_two_prod(a.x, a.x);
    return df_quick_two_sum(p.x, p.y + 2.0 * a.x * a.y);
}
static df64 df_abs(df64 a) {
    return (a.x < 0.0 || (a.x == 0.0 && a.y < 0.0)) ? df_neg(a) : a;
}
// Reciprocal 1/d via one Newton step from the float reciprocal (~24-bit → ~48-bit).
//   x₁ = x₀ · (2 − d·x₀)
static df64 df_recip(df64 d) {
    float x0 = 1.0 / d.x;
    df64 dx0 = df_mul_f(d, x0);                       // d · x₀
    return df_mul_f(df_sub(df_from(2.0), dx0), x0);
}
static df64 df_div(df64 a, df64 b) { return df_mul(a, df_recip(b)); }

// Complex divide:  (ar + ai·i) / (br + bi·i)  →  (outRe, outIm)
static void df_cdiv(df64 ar, df64 ai, df64 br, df64 bi,
                    thread df64 &outRe, thread df64 &outIm) {
    df64 invDen = df_recip(df_add(df_sqr(br), df_sqr(bi)));
    outRe = df_mul(df_add(df_mul(ar, br), df_mul(ai, bi)), invDen);
    outIm = df_mul(df_sub(df_mul(ai, br), df_mul(ar, bi)), invDen);
}

// Integer complex power z^k via binary repeated squaring (k ≥ 1, log₂(k) cmuls).
// For non-integer Multibrot exponents we'd need full df64 pow (exp/log/atan2/sincos) —
// out of scope; the caller falls back to float for those.
static void df_cpow_int(df64 zx, df64 zy, uint k, thread df64 &rx, thread df64 &ry) {
    df64 bx = zx, by = zy;
    if (k & 1u) { rx = bx; ry = by; } else { rx = df_from(1.0); ry = df_from(0.0); }
    k >>= 1u;
    while (k > 0u) {
        df64 nbx = df_sub(df_sqr(bx), df_sqr(by));    // base = base²
        df64 nby = df_dbl(df_mul(bx, by));
        bx = nbx; by = nby;
        if (k & 1u) {                                  // result *= base
            df64 nrx = df_sub(df_mul(rx, bx), df_mul(ry, by));
            df64 nry = df_add(df_mul(rx, by), df_mul(ry, bx));
            rx = nrx; ry = nry;
        }
        k >>= 1u;
    }
}

// MARK: - Pass 1: iteration

// FractalType raw values (keep in sync with FractalType.swift).
constant uint kMandelbrot  = 0;
constant uint kBurningShip = 1;
constant uint kTricorn     = 2;
constant uint kMultibrot   = 3;
constant uint kNewton      = 4;
constant uint kPhoenix     = 5;
constant uint kLambda      = 6;
constant uint kManowar     = 7;
constant uint kSpider      = 8;
constant uint kHalley      = 9;
constant uint kLambdaFn    = 10;
// 11 = formula (separate code-gen path, no constant here)
constant uint kBarnsley1   = 12;
constant uint kBarnsley2   = 13;
constant uint kBarnsley3   = 14;
constant uint kMagnet1     = 15;
constant uint kMagnet2     = 16;
constant uint kSierpinski  = 17;
constant uint kUnity       = 18;
constant uint kTetrate     = 19;
constant uint kMarksMandel = 20;
constant uint kMarksPwr    = 21;
constant uint kTimsError   = 22;
constant uint kManFnZsqrd  = 23;
constant uint kManFnExp    = 24;
constant uint kDivideBrot5 = 25;
constant uint kVolterraLotka = 26;
constant uint kEscherJulia = 27;
constant uint kCmplxMarks  = 28;
constant uint kComplexNewton = 29;
constant uint kFnPlusFnPix   = 30;
constant uint kFnTimesFn     = 31;
constant uint kFnTimesZPlusZ = 32;
constant uint kSqrFn         = 33;
constant uint kSqrOneOverFn  = 34;
constant uint kFnOfZSqr      = 35;
constant uint kFnPlusFn      = 36;
constant uint kFnOrFn        = 37;
constant uint kLambdaFnOrFn  = 38;
constant uint kPopcornJul    = 39;
constant uint kFrothyBasin   = 40;
constant uint kPlasma        = 41;
constant uint kLyapunov    = 50;

// TranscendentalFn raw values (keep in sync with FractalType.swift).
constant uint kFnSin = 0, kFnCos = 1, kFnSinh = 2, kFnCosh = 3,
              kFnExp = 4, kFnLog = 5, kFnSqr = 6, kFnTan = 7;

// MARK: complex-arithmetic helpers
static float2 cmul(float2 a, float2 b) { return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x); }
static float2 cdiv(float2 a, float2 b) {
    float d = b.x * b.x + b.y * b.y;
    return float2((a.x * b.x + a.y * b.y) / d, (a.y * b.x - a.x * b.y) / d);
}
// complex^p via polar form: z^p = |z|^p · (cos pθ, sin pθ).
static float2 cpow(float2 z, float p) {
    float r2 = z.x * z.x + z.y * z.y;
    if (r2 < 1e-30) { return float2(0.0, 0.0); }
    float th = atan2(z.y, z.x);
    float rp = pow(r2, 0.5 * p);
    return float2(rp * cos(p * th), rp * sin(p * th));
}
// complex a^b = exp(b · log a), principal branch (arg ∈ (-π, π]); exp arg clamped.
static float2 cpowc(float2 a, float2 b) {
    float r2 = a.x * a.x + a.y * a.y;
    if (r2 < 1e-30) { return float2(0.0, 0.0); }
    float2 la = float2(0.5 * log(r2), atan2(a.y, a.x));   // log a
    float2 w  = cmul(b, la);
    float e   = exp(clamp(w.x, -80.0, 80.0));
    return float2(e * cos(w.y), e * sin(w.y));
}
// fn(z) for the λ·fn(z) family. (cosh/sinh args clamped so they don't overflow float.)
static float2 complexFn(uint fn, float2 z) {
    float yc = clamp(z.y, -80.0, 80.0);
    switch (fn) {
    case kFnCos:  return float2(cos(z.x) * cosh(yc), -sin(z.x) * sinh(yc));
    case kFnSinh: return float2(sinh(clamp(z.x, -80.0, 80.0)) * cos(z.y), cosh(clamp(z.x, -80.0, 80.0)) * sin(z.y));
    case kFnCosh: return float2(cosh(clamp(z.x, -80.0, 80.0)) * cos(z.y), sinh(clamp(z.x, -80.0, 80.0)) * sin(z.y));
    case kFnExp:  { float e = exp(clamp(z.x, -80.0, 80.0)); return float2(e * cos(z.y), e * sin(z.y)); }
    case kFnLog:  return float2(0.5 * log(z.x * z.x + z.y * z.y), atan2(z.y, z.x));
    case kFnSqr:  return float2(z.x * z.x - z.y * z.y, 2.0 * z.x * z.y);
    case kFnTan:  { float2 s = float2(sin(z.x) * cosh(yc),  cos(z.x) * sinh(yc));
                    float2 c = float2(cos(z.x) * cosh(yc), -sin(z.x) * sinh(yc));
                    return cdiv(s, c); }
    case kFnSin: default: return float2(sin(z.x) * cosh(yc), cos(z.x) * sinh(yc));
    }
}

// Cheap 2-D hash → [0, 1). Tile-aliasing-free for the value-noise lattice.
static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}
// 2-D value noise: bilinear interpolation of lattice values with smoothstep weights.
static float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
// fBm "plasma cloud" — sum of N octaves of value noise. `roughness` controls per-octave
// amplitude rolloff (Fractint's "graininess"): higher = smoother (smaller high-freq detail).
static float plasmaValue(float px, float py, float roughness) {
    float2 p = float2(px, py);
    float result = 0.0, amplitude = 1.0, freq = 1.0, total = 0.0;
    float rolloff = 1.0 / max(roughness, 0.5);
    for (int i = 0; i < 7; i++) {
        result += amplitude * valueNoise(p * freq);
        total  += amplitude;
        amplitude *= rolloff;
        freq *= 2.0;
    }
    return (result / total) * 256.0;     // scale to [0, 256] so default colorScale fills the palette
}

// Renormalised (smooth) iteration count from the escape iteration `n`, the
// (escaped) squared magnitude, and the map's degree (2 for z²+c maps).
static float smoothValue(uint n, float mag2, float degree) {
    float logZ = 0.5 * log(mag2);                       // ln|z|
    float nu = log2(logZ / log(2.0)) / max(log2(degree), 1e-3);
    return max((float)n + 1.0 - nu, 0.0);
}

// Escape-time families in `float`. Returns -1.0 for the interior.
// `power` = exponent k (Multibrot) / degree n (Newton); `fn` = transcendental for kLambdaFn.
static float escapeFloat(uint family, uint juliaMode,
                         float px, float py, float2 juliaC, float2 p2,
                         uint maxIterations, float bailoutSq, float power,
                         uint4 fns, float fnShift)
{
    // Parameter plane: c = pixel, z0 = 0.   Julia plane: c = const, z0 = pixel.
    float cx, cy, zx, zy;
    if (juliaMode != 0u) { cx = juliaC.x; cy = juliaC.y; zx = px;  zy = py; }
    else                 { cx = px;       cy = py;       zx = 0.0; zy = 0.0; }

    float zpx = 0.0, zpy = 0.0;                          // previous z (Phoenix, Manowar)
    if (juliaMode == 0u) {
        if (family == kLambda)        { zx = 0.5; zy = 0.0; }  // critical point of λz(1−z)
        else if (family == kSpider)   { zx = px;  zy = py;  }  // Spider:  z0 = c0 = pixel
        else if (family == kLambdaFn) { zx = px;  zy = py;  }  // mandelfn: z0 = λ = pixel
        else if (family == kBarnsley1 || family == kBarnsley2 || family == kBarnsley3 ||
                 family == kSierpinski || family == kUnity || family == kTetrate) { zx = px; zy = py; }
        else if (family == kMarksMandel || family == kMarksPwr || family == kTimsError ||
                 family == kManFnZsqrd || family == kManFnExp ||
                 family == kCmplxMarks) { zx = px; zy = py; }                          // z0 = pixel
        else if (family == kVolterraLotka || family == kEscherJulia) {
            cx = juliaC.x; cy = juliaC.y;                   // VL: c=(H,P); Escher: inner Julia constant
            zx = px; zy = py;
        }
        else if (family == kFnTimesFn || family == kFnTimesZPlusZ ||
                 family == kSqrFn || family == kSqrOneOverFn || family == kFnOfZSqr ||
                 family == kFnPlusFn || family == kPopcornJul ||
                 family == kFrothyBasin) {
            // Julia-style families: z0 = pixel, c is unused (or carried in juliaC slot)
            zx = px; zy = py;
        }
        else if (family == kFnOrFn || family == kLambdaFnOrFn || family == kFnPlusFnPix) {
            // Mandel-style with perturbation p1 = juliaC. c = pixel + p1, z0 = c.
            cx = px + juliaC.x;  cy = py + juliaC.y;
            zx = cx;             zy = cy;
        }
        // Magnet 1/2 and DivideBrot5: c = pixel, z0 = 0 — already set above.
    }

    // Per-pixel precomputed constants for the Marks family.
    float2 marksCoef = float2(1.0, 0.0);
    if (family == kMarksMandel) {
        float exp1 = max(power - 1.0, 0.0);                 // e ≥ 1
        float2 c0  = (juliaMode != 0u) ? juliaC : float2(px, py);
        marksCoef  = cpow(c0, exp1);                        // c0^(e−1)
    } else if (family == kCmplxMarks) {                     // complex exponent  e = p2;  pwr = (e−1)
        float2 c0  = (juliaMode != 0u) ? juliaC : float2(px, py);
        float2 pwr = float2(p2.x - 1.0, p2.y);
        marksCoef  = cpowc(c0, pwr);                        // c0^(e−1) with complex exponent
    }
    float2 marksTmp = float2(1.0, 0.0);
    if (family == kMarksPwr || family == kTimsError) {
        marksTmp = cpowc(float2(px, py), float2(px - 1.0, py));   // z₀^(z₀−1)
    }
    // Richard8 per-pixel constant:  tmp = p2 · fn1(c)  where c = pixel + p1.
    float2 richard8Tmp = float2(0.0, 0.0);
    if (family == kFnPlusFnPix) {
        float2 c0  = float2(px + juliaC.x, py + juliaC.y);
        richard8Tmp = cmul(p2, complexFn(fns.y, c0));
    }

    float zx2 = zx * zx, zy2 = zy * zy;
    uint n = 0;
    while (n < maxIterations && (zx2 + zy2) < bailoutSq) {
        switch (family) {
        case kBurningShip:
            zy = 2.0 * fabs(zx * zy) + cy;              // (|x| + i|y|)^2 + c
            zx = zx2 - zy2 + cx;
            break;
        case kTricorn:
            zy = -2.0 * zx * zy + cy;                   // conj(z)^2 + c
            zx = zx2 - zy2 + cx;
            break;
        case kMultibrot: {                              // z^k + c (polar form)
            float mag2 = zx2 + zy2;
            float rk = pow(mag2, 0.5 * power);          // |z|^k
            float a = power * atan2(zy, zx);            // k·arg(z)
            zx = rk * cos(a) + cx;
            zy = rk * sin(a) + cy;
            break;
        }
        case kPhoenix: {                                // z' = z² + Re(c) + Im(c)·z_prev
            float nx = zx2 - zy2 + cx + cy * zpx;
            float ny = 2.0 * zx * zy + cy * zpy;
            zpx = zx; zpy = zy; zx = nx; zy = ny;
            break;
        }
        case kManowar: {                                // z' = z² + z_prev + c
            float nx = zx2 - zy2 + zpx + cx;
            float ny = 2.0 * zx * zy + zpy + cy;
            zpx = zx; zpy = zy; zx = nx; zy = ny;
            break;
        }
        case kLambda: {                                 // z' = λ·z·(1 − z)
            float wx = zx - zx2 + zy2;                  // z − z²
            float wy = zy - 2.0 * zx * zy;
            zx = cx * wx - cy * wy;                     // λ·w
            zy = cx * wy + cy * wx;
            break;
        }
        case kSpider: {                                 // z' = z² + c ;  c' = c/2 + z'
            float nx = zx2 - zy2 + cx;
            float ny = 2.0 * zx * zy + cy;
            cx = cx * 0.5 + nx; cy = cy * 0.5 + ny;
            zx = nx; zy = ny;
            break;
        }
        case kLambdaFn: {                               // z' = λ·fn(z)
            float2 nz = cmul(float2(cx, cy), complexFn(fns.x, float2(zx, zy)));
            zx = nz.x; zy = nz.y;
            break;
        }
        case kBarnsley1: {                              // z' = c·(z − sign(Re z))
            float xcx = zx * cx, ycy = zy * cy, xcy = zx * cy, ycx = zy * cx;
            if (zx >= 0.0) { zx = xcx - cx - ycy;  zy = ycx - cy + xcy; }
            else           { zx = xcx + cx - ycy;  zy = ycx + cy + xcy; }
            break;
        }
        case kBarnsley2: {                              // Barnsley 2: sign test on xcy + ycx
            float xcx = zx * cx, ycy = zy * cy, xcy = zx * cy, ycx = zy * cx;
            if (xcy + ycx >= 0.0) { zx = xcx - cx - ycy;  zy = ycx - cy + xcy; }
            else                  { zx = xcx + cx - ycy;  zy = ycx + cy + xcy; }
            break;
        }
        case kBarnsley3: {                              // z' = z² − 1 (+ c terms when Re z ≤ 0)
            float nx = zx2 - zy2 - 1.0;
            float ny = 2.0 * zx * zy;
            if (zx <= 0.0) { nx += cx * zx;  ny += cy * zx; }
            zx = nx; zy = ny;
            break;
        }
        case kMagnet1: {                                // z' = ((z²+c−1)/(2z+c−2))²
            float topx = zx2 - zy2 + cx - 1.0,  topy = 2.0 * zx * zy + cy;
            float botx = 2.0 * zx + cx - 2.0,   boty = 2.0 * zy + cy;
            if (botx * botx + boty * boty < 1e-20) { zx = 1e10; zy = 0.0; break; }
            float2 q = cdiv(float2(topx, topy), float2(botx, boty));
            zx = q.x * q.x - q.y * q.y;  zy = 2.0 * q.x * q.y;
            if ((zx - 1.0) * (zx - 1.0) + zy * zy < 1e-6) { return -1.0; }   // converges to 1 ⇒ inside
            break;
        }
        case kMagnet2: {                                // cubic magnet:  z' = (top/bot)²
            float2 Cm1 = float2(cx - 1.0, cy), Cm2 = float2(cx - 2.0, cy);
            float2 Cm1Cm2 = cmul(Cm1, Cm2);
            float t1x = 3.0 * Cm1.x, t1y = 3.0 * Cm1.y;
            float t2x = 3.0 * Cm2.x, t2y = 3.0 * Cm2.y;
            float xx = zx2, yy = zy2;
            float topx = zx * (xx - 3.0 * yy + t1x) - zy * t1y + Cm1Cm2.x;
            float topy = zy * (3.0 * xx - yy + t1x) + zx * t1y + Cm1Cm2.y;
            float botx = 3.0 * (xx - yy) + zx * t2x - zy * t2y + Cm1Cm2.x + 1.0;
            float boty = 6.0 * zx * zy + zx * t2y + zy * t2x + Cm1Cm2.y;
            if (botx * botx + boty * boty < 1e-20) { zx = 1e10; zy = 0.0; break; }
            float2 q = cdiv(float2(topx, topy), float2(botx, boty));
            zx = q.x * q.x - q.y * q.y;  zy = 2.0 * q.x * q.y;
            if ((zx - 1.0) * (zx - 1.0) + zy * zy < 1e-6) { return -1.0; }
            break;
        }
        case kSierpinski: {                             // z' = 2z, then fold once at ½
            zx = 2.0 * zx;  zy = 2.0 * zy;
            if (zy > 1.0)      { zy -= 1.0; }           // (orig Im z > ½ ⇔ 2·Im z > 1)
            else if (zx > 1.0) { zx -= 1.0; }
            break;
        }
        case kUnity: {                                  // z' = (2 − |z|²)²·Re z (componentwise)
            float m = zx2 + zy2;
            if (m > 2.0) { zx = 1e10; zy = 0.0; break; }       // diverged
            if (fabs(m - 1.0) < 1e-6) { return -1.0; }         // on |z| = 1 ⇒ inside
            float ny = (2.0 - m) * zx;
            float nx = (2.0 - m) * ny;                         // uses the *new* Im z
            zx = nx; zy = ny;
            break;
        }
        case kTetrate: {                                // z' = c ^ z
            float2 nz = cpowc(float2(cx, cy), float2(zx, zy));
            zx = nz.x; zy = nz.y;
            break;
        }
        case kMarksMandel:                              // z' = coef · z² + c   (coef = c₀^(e−1))
        case kCmplxMarks: {                             // same shape, complex exponent (coef = c₀^(e−1))
            float tx = zx2 - zy2;
            float ty = 2.0 * zx * zy;
            zx = marksCoef.x * tx - marksCoef.y * ty + cx;
            zy = marksCoef.x * ty + marksCoef.y * tx + cy;
            break;
        }
        case kMarksPwr: {                               // z' = tmp · fn(z) + pixel
            float2 fz = complexFn(fns.x, float2(zx, zy));
            float2 nw = cmul(marksTmp, fz);
            zx = nw.x + cx;  zy = nw.y + cy;            // (cx,cy) = pixel in Mandelbrot mode
            break;
        }
        case kTimsError: {                              // Marks Pwr with a deliberate temp-reuse bug
            float2 nw = complexFn(fns.x, float2(zx, zy));
            float nx = nw.x * marksTmp.x - nw.y * marksTmp.y;
            float ny = nx   * marksTmp.y - nw.y * marksTmp.x;   // ← reads the *new* nx (Fractint bug)
            zx = nx + cx;  zy = ny + cy;
            break;
        }
        case kManFnZsqrd: {                             // z' = fn(z) + z² + c   ("Biomorph")
            float2 fz = complexFn(fns.x, float2(zx, zy));
            float nx = fz.x + zx2 - zy2 + cx;
            float ny = fz.y + 2.0 * zx * zy + cy;
            zx = nx; zy = ny;
            break;
        }
        case kManFnExp: {                               // z' = fn(z) + eᶻ + c   ("Biomorph")
            float2 fz = complexFn(fns.x, float2(zx, zy));
            float e  = exp(clamp(zx, -80.0, 80.0));
            float nx = fz.x + e * cos(zy) + cx;
            float ny = fz.y + e * sin(zy) + cy;
            zx = nx; zy = ny;
            break;
        }
        case kDivideBrot5: {                            // z' = z² / (z^c_exp + b) + c   (Muth; b≈0)
            float2 sqr = float2(zx2 - zy2, 2.0 * zx * zy);
            float c_exp = -(power - 2.0);                // Fractint setup:  c_exp = −(a − 2)
            float2 t = cpow(float2(zx, zy), c_exp);
            t.x += 1e-6;                                 // b = 0 (Fractint default) + float32-safe epsilon
                                                         // (Fractint uses 1e-20 in double; in float32 b² underflows → NaN)
            float2 q = cdiv(sqr, t);
            zx = q.x + cx;  zy = q.y + cy;
            break;
        }
        case kVolterraLotka: {                          // forward-Euler step of V-L ODE
            float H = cx, P = cy;                        // (H, P) carried in cx,cy
            float xy = zx * zy;
            float u_  = zx - xy;
            float w_  = -zy + xy;
            float a_  = zx + P * u_;
            float b_  = zy + P * w_;
            float ab_ = a_ * b_;
            float half_ = 0.5 * H;
            float nx = zx + half_ * (u_ + (a_  - ab_));
            float ny = zy + half_ * (w_ + (-b_ + ab_));
            zx = nx; zy = ny;
            break;
        }
        case kFnPlusFnPix: {                            // Richard8:  z' = fn0(z) + p2·fn1(c)  (tmp precomputed)
            float2 fz = complexFn(fns.x, float2(zx, zy));
            zx = fz.x + richard8Tmp.x;  zy = fz.y + richard8Tmp.y;
            break;
        }
        case kFnTimesFn: {                              // z' = fn0(z) · fn1(z)
            float2 nz = cmul(complexFn(fns.x, float2(zx, zy)),
                             complexFn(fns.y, float2(zx, zy)));
            zx = nz.x; zy = nz.y;
            break;
        }
        case kFnTimesZPlusZ: {                          // z' = p1·z·fn0(z) + p2·z
            float2 z  = float2(zx, zy);
            float2 fz = complexFn(fns.x, z);
            float2 t1 = cmul(juliaC, cmul(z, fz));      // p1 · z · fn0(z)
            float2 t2 = cmul(p2, z);                    // p2 · z
            zx = t1.x + t2.x;  zy = t1.y + t2.y;
            break;
        }
        case kSqrFn: {                                  // z' = (fn0(z))²
            float2 w = complexFn(fns.x, float2(zx, zy));
            zx = w.x * w.x - w.y * w.y;  zy = 2.0 * w.x * w.y;
            break;
        }
        case kSqrOneOverFn: {                           // z' = (1/fn0(z))²
            float2 w = complexFn(fns.x, float2(zx, zy));
            float r2 = w.x * w.x + w.y * w.y;
            if (r2 < 1e-30) { zx = 1e10; zy = 0.0; break; }
            float2 wi = float2(w.x / r2, -w.y / r2);    // 1/w
            zx = wi.x * wi.x - wi.y * wi.y;  zy = 2.0 * wi.x * wi.y;
            break;
        }
        case kFnOfZSqr: {                               // z' = fn0(z²)
            float2 z2 = float2(zx * zx - zy * zy, 2.0 * zx * zy);
            float2 nz = complexFn(fns.x, z2);
            zx = nz.x; zy = nz.y;
            break;
        }
        case kFnPlusFn: {                               // z' = p1·fn0(z) + p2·fn1(z)
            float2 z  = float2(zx, zy);
            float2 t1 = cmul(juliaC, complexFn(fns.x, z));
            float2 t2 = cmul(p2,     complexFn(fns.y, z));
            zx = t1.x + t2.x;  zy = t1.y + t2.y;
            break;
        }
        case kFnOrFn: {                                 // (fn‖fn):  z' = c + (|z|² < shift ? fn0(z) : fn1(z))
            float2 z = float2(zx, zy);
            float r2 = zx2 + zy2;
            float2 fz = (r2 < fnShift) ? complexFn(fns.x, z) : complexFn(fns.y, z);
            zx = cx + fz.x;  zy = cy + fz.y;
            break;
        }
        case kLambdaFnOrFn: {                           // λ·(fn‖fn):  z' = λ · (|z|² < shift ? fn0(z) : fn1(z))
            float2 z = float2(zx, zy);
            float r2 = zx2 + zy2;
            float2 fz = (r2 < fnShift) ? complexFn(fns.x, z) : complexFn(fns.y, z);
            float2 nz = cmul(float2(cx, cy), fz);       // (cx,cy) = λ (from juliaC in Julia mode, pixel+p1 in Mandel)
            zx = nz.x;  zy = nz.y;
            break;
        }
        case kFrothyBasin: {                            // z' = z² − z − a·iz; a = juliaC.x
            float a = juliaC.x;
            float nx = zx2 - zy2 - zx - a * zy;
            float ny = 2.0 * zx * zy - a * zx + zy;
            zx = nx; zy = ny;
            break;
        }
        case kPopcornJul: {                             // popcornjul (TRIG4):  h = juliaC, C = p2
            float2 h = juliaC;
            // tmpx = h · fn0( y + fn1(C·y) ),  C·y = (C.x·y, C.y·y) as a complex
            float2 a1 = complexFn(fns.y, float2(p2.x * zy, p2.y * zy));
            float2 b1 = complexFn(fns.x, float2(zy + a1.x, a1.y));
            float2 tmpx = cmul(h, b1);
            float2 a2 = complexFn(fns.w, float2(p2.x * zx, p2.y * zx));
            float2 b2 = complexFn(fns.z, float2(zx + a2.x, a2.y));
            float2 tmpy = cmul(h, b2);
            float nx = zx - tmpx.x - tmpy.y;
            float ny = zy - tmpy.x - tmpx.y;
            zx = nx;  zy = ny;
            // Fractint's popcorn per-axis bailout (|x| > √rqlim || |y| > √rqlim) —
            // critical: the orbit drifts along axes, not radially.
            float lim = sqrt(bailoutSq);
            if (fabs(zx) > lim || fabs(zy) > lim) {
                zx2 = zx * zx; zy2 = zy * zy;
                n++;
                return smoothValue(n, zx2 + zy2, 2.0);
            }
            break;
        }
        case kEscherJulia: {                            // outer Julia (c=0), inner Julia (c=juliaC)
            float nx = zx2 - zy2;                        // new = z² (outer step)
            float ny = 2.0 * zx * zy;
            float ox = 15.0 * nx,  oy = 15.0 * ny;       // o = new · 15
            bool innerDiverged = false;
            uint innerMax = min(maxIterations, 32u);
            for (uint k = 0; k < innerMax; k++) {
                float ox2 = ox * ox,  oy2 = oy * oy;
                if (ox2 + oy2 > 4.0) { innerDiverged = true; break; }
                float nox = ox2 - oy2 + cx;              // inner c = juliaC
                float noy = 2.0 * ox * oy + cy;
                ox = nox;  oy = noy;
            }
            if (!innerDiverged) {                        // inside the target Julia set
                return float((3u * n) % 255u + 1u);       // distinct level-set colour value
            }
            zx = nx;  zy = ny;
            break;
        }
        default: // kMandelbrot
            zy = 2.0 * zx * zy + cy;                    // z^2 + c
            zx = zx2 - zy2 + cx;
            break;
        }
        zx2 = zx * zx;
        zy2 = zy * zy;
        n++;
    }
    if (n >= maxIterations) { return -1.0; }
    return smoothValue(n, zx2 + zy2, family == kMultibrot ? power : 2.0);
}

// Escape-time families in emulated double precision (deep zoom). Quadratic-ish
// only — families that need transcendentals (Multibrot, λ·fn(z), tetrate, biomorphs,
// marks-pwr, escher, volterra, dividebrot5) and the rational maps that need df64
// division (magnet 1/2) stay on the float path.
static float escapeDF64(uint family, uint juliaMode,
                        df64 px, df64 py, float2 juliaC,
                        uint maxIterations, float bailoutSq, float power)
{
    df64 cx, cy, zx, zy;
    if (juliaMode != 0u) {
        cx = df_from(juliaC.x); cy = df_from(juliaC.y);
        zx = px;                zy = py;
    } else {
        cx = px;                cy = py;
        zx = df_from(0.0);      zy = df_from(0.0);
    }
    // Family-specific z₀ overrides (mirror the float-path init special-case).
    if (juliaMode == 0u) {
        if (family == kLambda)        { zx = df_from(0.5); zy = df_from(0.0); }
        else if (family == kSpider)   { zx = px; zy = py; }
        else if (family == kBarnsley1 || family == kBarnsley2 || family == kBarnsley3 ||
                 family == kSierpinski || family == kUnity) { zx = px; zy = py; }
    }
    df64 zpx = df_from(0.0), zpy = df_from(0.0);   // previous z (Phoenix, Manowar)

    df64 zx2 = df_sqr(zx), zy2 = df_sqr(zy);
    uint n = 0;
    while (n < maxIterations && (zx2.x + zy2.x) < bailoutSq) {   // float compare ok for escape
        switch (family) {
        case kBurningShip:
            zy = df_add(df_dbl(df_abs(df_mul(zx, zy))), cy);
            zx = df_add(df_sub(zx2, zy2), cx);
            break;
        case kTricorn:
            zy = df_add(df_neg(df_dbl(df_mul(zx, zy))), cy);
            zx = df_add(df_sub(zx2, zy2), cx);
            break;
        case kPhoenix: {                                // z' = z² + Re(c) + Im(c)·z_prev
            df64 nx = df_add(df_add(df_sub(zx2, zy2), cx), df_mul(cy, zpx));
            df64 ny = df_add(df_dbl(df_mul(zx, zy)),  df_mul(cy, zpy));
            zpx = zx; zpy = zy;  zx = nx; zy = ny;
            break;
        }
        case kManowar: {                                // z' = z² + z_prev + c
            df64 nx = df_add(df_add(df_sub(zx2, zy2), zpx), cx);
            df64 ny = df_add(df_add(df_dbl(df_mul(zx, zy)), zpy), cy);
            zpx = zx; zpy = zy;  zx = nx; zy = ny;
            break;
        }
        case kLambda: {                                 // z' = λ·z·(1 − z)
            df64 wx = df_add(df_sub(zx, zx2), zy2);     // z − z²: x = zx − (zx²−zy²)
            df64 wy = df_sub(zy, df_dbl(df_mul(zx, zy)));
            df64 nx = df_sub(df_mul(cx, wx), df_mul(cy, wy));
            df64 ny = df_add(df_mul(cx, wy), df_mul(cy, wx));
            zx = nx; zy = ny;
            break;
        }
        case kSpider: {                                 // z² + c ;  c' = c/2 + z'
            df64 nx = df_add(df_sub(zx2, zy2), cx);
            df64 ny = df_add(df_dbl(df_mul(zx, zy)), cy);
            cx = df_add(df_mul_f(cx, 0.5), nx);
            cy = df_add(df_mul_f(cy, 0.5), ny);
            zx = nx; zy = ny;
            break;
        }
        case kBarnsley1: {                              // z' = c·(z − sign(Re z))
            df64 xcx = df_mul(zx, cx), ycy = df_mul(zy, cy);
            df64 xcy = df_mul(zx, cy), ycx = df_mul(zy, cx);
            if (zx.x >= 0.0) { zx = df_sub(df_sub(xcx, cx), ycy);  zy = df_add(df_sub(ycx, cy), xcy); }
            else             { zx = df_sub(df_add(xcx, cx), ycy);  zy = df_add(df_add(ycx, cy), xcy); }
            break;
        }
        case kBarnsley2: {                              // sign test on xcy + ycx
            df64 xcx = df_mul(zx, cx), ycy = df_mul(zy, cy);
            df64 xcy = df_mul(zx, cy), ycx = df_mul(zy, cx);
            if ((xcy.x + ycx.x) >= 0.0) { zx = df_sub(df_sub(xcx, cx), ycy);  zy = df_add(df_sub(ycx, cy), xcy); }
            else                        { zx = df_sub(df_add(xcx, cx), ycy);  zy = df_add(df_add(ycx, cy), xcy); }
            break;
        }
        case kBarnsley3: {                              // z² − 1 (+ c terms when Re z ≤ 0)
            df64 nx = df_sub(df_sub(zx2, zy2), df_from(1.0));
            df64 ny = df_dbl(df_mul(zx, zy));
            if (zx.x <= 0.0) { nx = df_add(nx, df_mul(cx, zx));  ny = df_add(ny, df_mul(cy, zx)); }
            zx = nx; zy = ny;
            break;
        }
        case kSierpinski: {                             // z' = 2z, then fold once at ½
            zx = df_dbl(zx);  zy = df_dbl(zy);
            if      (zy.x > 1.0) { zy = df_sub(zy, df_from(1.0)); }
            else if (zx.x > 1.0) { zx = df_sub(zx, df_from(1.0)); }
            break;
        }
        case kUnity: {                                  // (2 − |z|²)²·Re z (componentwise)
            df64 m = df_add(zx2, zy2);
            if (m.x > 2.0) { zx = df_from(1e10); zy = df_from(0.0); break; }   // diverged
            if (fabs(m.x - 1.0) < 1e-6) { return -1.0; }                       // |z|=1 → interior
            df64 t  = df_sub(df_from(2.0), m);
            df64 ny = df_mul(t, zx);
            df64 nx = df_mul(t, ny);
            zx = nx; zy = ny;
            break;
        }
        case kMultibrot: {                              // z^k + c  via integer repeated squaring
            uint k = uint(round(clamp(power, 2.0, 64.0)));
            df64 rx, ry;
            df_cpow_int(zx, zy, k, rx, ry);
            zx = df_add(rx, cx);
            zy = df_add(ry, cy);
            break;
        }
        case kMagnet1: {                                // ((z²+c−1)/(2z+c−2))²
            df64 topx = df_add(df_sub(df_sub(zx2, zy2), df_from(1.0)), cx);
            df64 topy = df_add(df_dbl(df_mul(zx, zy)), cy);
            df64 botx = df_sub(df_add(df_dbl(zx), cx), df_from(2.0));
            df64 boty = df_add(df_dbl(zy), cy);
            if (botx.x * botx.x + boty.x * boty.x < 1e-20) { zx = df_from(1e10); zy = df_from(0.0); break; }
            df64 qx, qy;
            df_cdiv(topx, topy, botx, boty, qx, qy);
            df64 nx = df_sub(df_sqr(qx), df_sqr(qy));
            df64 ny = df_dbl(df_mul(qx, qy));
            // Converges to 1 ⇒ inside.
            df64 dx = df_sub(nx, df_from(1.0));
            if (dx.x * dx.x + ny.x * ny.x < 1e-6) { return -1.0; }
            zx = nx; zy = ny;
            break;
        }
        case kMagnet2: {                                // cubic magnet (top/bot)²
            df64 Cm1x = df_sub(cx, df_from(1.0)),  Cm1y = cy;
            df64 Cm2x = df_sub(cx, df_from(2.0)),  Cm2y = cy;
            // Cm1·Cm2  (complex multiply)
            df64 Cm1Cm2x = df_sub(df_mul(Cm1x, Cm2x), df_mul(Cm1y, Cm2y));
            df64 Cm1Cm2y = df_add(df_mul(Cm1x, Cm2y), df_mul(Cm1y, Cm2x));
            df64 t1x = df_mul_f(Cm1x, 3.0),  t1y = df_mul_f(Cm1y, 3.0);
            df64 t2x = df_mul_f(Cm2x, 3.0),  t2y = df_mul_f(Cm2y, 3.0);
            df64 xx = zx2, yy = zy2;
            // topx = zx·(xx − 3yy + t1.x) − zy·t1.y + Cm1Cm2.x
            df64 a1 = df_add(df_sub(xx, df_mul_f(yy, 3.0)), t1x);
            df64 topx = df_add(df_sub(df_mul(zx, a1), df_mul(zy, t1y)), Cm1Cm2x);
            // topy = zy·(3xx − yy + t1.x) + zx·t1.y + Cm1Cm2.y
            df64 a2 = df_add(df_sub(df_mul_f(xx, 3.0), yy), t1x);
            df64 topy = df_add(df_add(df_mul(zy, a2), df_mul(zx, t1y)), Cm1Cm2y);
            // botx = 3(xx − yy) + zx·t2.x − zy·t2.y + Cm1Cm2.x + 1
            df64 botx = df_add(df_add(df_sub(df_mul_f(df_sub(xx, yy), 3.0), df_mul(zy, t2y)),
                                       df_add(df_mul(zx, t2x), Cm1Cm2x)),
                                df_from(1.0));
            // boty = 6·zx·zy + zx·t2.y + zy·t2.x + Cm1Cm2.y
            df64 boty = df_add(df_add(df_mul_f(df_mul(zx, zy), 6.0), df_mul(zx, t2y)),
                                df_add(df_mul(zy, t2x), Cm1Cm2y));
            if (botx.x * botx.x + boty.x * boty.x < 1e-20) { zx = df_from(1e10); zy = df_from(0.0); break; }
            df64 qx, qy;
            df_cdiv(topx, topy, botx, boty, qx, qy);
            df64 nx = df_sub(df_sqr(qx), df_sqr(qy));
            df64 ny = df_dbl(df_mul(qx, qy));
            df64 dx = df_sub(nx, df_from(1.0));
            if (dx.x * dx.x + ny.x * ny.x < 1e-6) { return -1.0; }
            zx = nx; zy = ny;
            break;
        }
        default: // kMandelbrot
            zy = df_add(df_dbl(df_mul(zx, zy)), cy);
            zx = df_add(df_sub(zx2, zy2), cx);
            break;
        }
        zx2 = df_sqr(zx);
        zy2 = df_sqr(zy);
        n++;
    }
    if (n >= maxIterations) { return -1.0; }
    return smoothValue(n, zx2.x + zy2.x, family == kMultibrot ? power : 2.0);
}

constant float kTau = 6.28318530717958648;

// Index of the nearest n-th root of unity to z (n integer, 2..8).
static uint nearestRootOfUnity(float2 z, uint n) {
    float best = 1e30; uint bestK = 0;
    for (uint k = 0; k < n; k++) {
        float a = float(k) * kTau / float(n);
        float dx = z.x - cos(a), dy = z.y - sin(a);
        float d = dx * dx + dy * dy;
        if (d < best) { best = d; bestK = k; }
    }
    return bestK;
}

// Newton's method on z^d − 1 = 0; result is the basin index (0..d−1) shaded by
// iteration count, packed into 1/d-ths of [0,256). -1.0 if it didn't converge.
static float newtonValue(float zx, float zy, uint maxIterations, float degree)
{
    float d = round(clamp(degree, 2.0, 8.0));
    uint deg = uint(d);
    float2 z = float2(zx, zy);
    uint n = 0; bool converged = false;
    for (; n < maxIterations; n++) {
        if (z.x * z.x + z.y * z.y < 1e-20) { break; }       // near 0: step blows up
        float2 zd = cpow(z, d);                             // z^d
        float2 f = float2(zd.x - 1.0, zd.y);                // f = z^d − 1
        if (f.x * f.x + f.y * f.y < 1e-6) { converged = true; break; }
        float2 zdm1 = cpow(z, d - 1.0);                     // z^(d-1)
        z -= cdiv(f, float2(d * zdm1.x, d * zdm1.y));       // z ← z − f / (d·z^(d-1))
    }
    if (!converged) { return -1.0; }
    return float(nearestRootOfUnity(z, deg)) * (256.0 / d) + float(n);
}

// Complex-Newton on f(z) = z^d − r, with complex degree d and complex root r.
// Returns a basin-coloured value (Fractint's `complexbasin`): the basin index is
// `round(d·log(z).y / 2π) + 2` packed into ~1/8ths of [0,256). −1.0 if it didn't
// converge by `maxIterations`.
static float complexNewtonValue(float zx, float zy, float2 d, float2 r, uint maxIterations)
{
    float2 z   = float2(zx, zy);
    float2 dm1 = float2(d.x - 1.0, d.y);                // d − 1
    uint n = 0; bool converged = false;
    for (; n < maxIterations; n++) {
        if (z.x * z.x + z.y * z.y < 1e-30) { break; }   // near 0: z^(d−1) blows up
        float2 zdm1 = cpowc(z, dm1);                    // z^(d−1)
        float2 zd   = cmul(zdm1, z);                    // z^d
        float2 f    = zd - r;                           // f = z^d − r
        if (f.x * f.x + f.y * f.y < 1e-3) { converged = true; break; }   // convergence test (Fractint = 0.001)
        // z ← z − (z^d − r) / (d · z^(d−1)) = ((d−1)·z^d + r) / (d · z^(d−1))
        float2 num = cmul(d, zd) - zd + r;              // (d−1)·z^d + r
        float2 den = cmul(d, zdm1);                     // d · z^(d−1)
        z = cdiv(num, den);
    }
    if (!converged) { return -1.0; }
    // Basin index = round( Im(d · log z) / 2π ) — which of the d-th roots of r we hit.
    float2 logz = float2(0.5 * log(z.x * z.x + z.y * z.y), atan2(z.y, z.x));
    float2 dlog = cmul(d, logz);
    float m = round(dlog.y / kTau);
    float basin = m + 2.0;
    if (basin < 0.0) { basin += 128.0; }                // mirror Fractint's negative-offset hack
    return basin * 16.0 + float(n);                     // 16 ≈ 256 / 16 distinct basins
}

// Halley's method on z^3 − 1 = 0 (3rd-order convergence). Same basin colouring.
static float halleyValue(float zx, float zy, uint maxIterations)
{
    float2 z = float2(zx, zy);
    uint n = 0; bool converged = false;
    for (; n < maxIterations; n++) {
        float2 z2 = cmul(z, z);
        float2 z3 = cmul(z2, z);
        float2 f   = float2(z3.x - 1.0, z3.y);              // f   = z³ − 1
        if (f.x * f.x + f.y * f.y < 1e-6) { converged = true; break; }
        float2 fp  = float2(3.0 * z2.x, 3.0 * z2.y);        // f'  = 3z²
        float2 fpp = float2(6.0 * z.x, 6.0 * z.y);          // f'' = 6z
        // z ← z − 2·f·f′ / (2·f′² − f·f″)
        float2 num = float2(2.0 * f.x, 2.0 * f.y);
        num = cmul(num, fp);
        float2 den = float2(2.0, 0.0);
        den = cmul(cmul(fp, fp), den);
        den -= cmul(f, fpp);
        if (den.x * den.x + den.y * den.y < 1e-30) { break; }
        z -= cdiv(num, den);
    }
    if (!converged) { return -1.0; }
    return float(nearestRootOfUnity(z, 3u)) * (256.0 / 3.0) + float(n);
}

// Lyapunov-exponent fractal: pixel (a, b) parametrise the logistic map whose
// growth rate cycles through `seq` (bit i picks b vs a). Returns the normalised
// "stability" in [0,1] for λ<0 (ordered regions), or -1.0 for λ>=0 (chaos).
static float lyapunovValue(float a, float b, uint seq, uint seqLen, uint maxIterations) {
    if (seqLen == 0u) { seqLen = 1u; }
    float x = 0.5;
    uint warm = max(maxIterations / 4u, 32u);
    // warm-up so x settles onto its attractor
    for (uint n = 0; n < warm; n++) {
        float r = ((seq >> (n % seqLen)) & 1u) ? b : a;
        x = r * x * (1.0 - x);
    }
    float lyap = 0.0;
    uint count = 0u;
    for (uint n = 0; n < maxIterations; n++) {
        float r = ((seq >> ((n + warm) % seqLen)) & 1u) ? b : a;
        x = r * x * (1.0 - x);
        float d = fabs(r * (1.0 - 2.0 * x));
        if (d > 1e-9 && isfinite(d)) { lyap += log(d); count++; }
    }
    lyap /= float(max(count, 1u));
    if (!(lyap < 0.0) || !isfinite(lyap)) { return -1.0; }     // chaotic / divergent → background
    return clamp(-lyap, 0.0, 2.0) * 0.4 + 0.05;                // ordered → [0.05, 0.85] (no palette wrap)
}

kernel void iterateKernel(texture2d<float, access::write> outTex [[texture(0)]],
                          constant FractalUniforms &u           [[buffer(0)]],
                          uint2 gid                             [[thread_position_in_grid]])
{
    if (gid.x >= u.size.x || gid.y >= u.size.y) {
        return;
    }

    // Pixel offset from the centre, in pixels. gid.y == 0 is the top row, so
    // imaginary increases as gid.y decreases. These are small integers/halves,
    // so exact in float.
    float ox = (float)gid.x - 0.5 * (float)u.size.x + 0.5;
    float oy = (float)gid.y - 0.5 * (float)u.size.y + 0.5;

    float value;

    if (u.fractalType == kPlasma) {                          // procedural fBm — not iterated
        float px = u.centerHi.x + ox * u.spanHiLo.x;
        float py = u.centerHi.y - oy * u.spanHiLo.x;
        value = plasmaValue(px, py, u.power);
    } else if (u.fractalType == kNewton) {
        float px = u.centerHi.x + ox * u.spanHiLo.x;        // Newton: float is plenty
        float py = u.centerHi.y - oy * u.spanHiLo.x;
        value = newtonValue(px, py, u.maxIterations, u.power);
    } else if (u.fractalType == kComplexNewton) {
        float px = u.centerHi.x + ox * u.spanHiLo.x;
        float py = u.centerHi.y - oy * u.spanHiLo.x;
        value = complexNewtonValue(px, py, u.juliaC, u.p2, u.maxIterations);
    } else if (u.fractalType == kHalley) {
        float px = u.centerHi.x + ox * u.spanHiLo.x;
        float py = u.centerHi.y - oy * u.spanHiLo.x;
        value = halleyValue(px, py, u.maxIterations);
    } else if (u.fractalType == kLyapunov) {
        float a = u.centerHi.x + ox * u.spanHiLo.x;         // x-axis = parameter a
        float b = u.centerHi.y - oy * u.spanHiLo.x;         // y-axis = parameter b
        value = lyapunovValue(a, b, u.lyapunovSeq, u.lyapunovSeqLen, u.maxIterations);
    } else if (u.useDoubleDouble != 0u) {
        df64 span = df64(u.spanHiLo.x, u.spanHiLo.y);
        df64 px = df_add(df64(u.centerHi.x, u.centerLo.x), df_mul_f(span, ox));
        df64 py = df_sub(df64(u.centerHi.y, u.centerLo.y), df_mul_f(span, oy));
        value = escapeDF64(u.fractalType, u.juliaMode, px, py, u.juliaC, u.maxIterations, u.bailoutSquared, u.power);
    } else {
        float px = u.centerHi.x + ox * u.spanHiLo.x;
        float py = u.centerHi.y - oy * u.spanHiLo.x;
        value = escapeFloat(u.fractalType, u.juliaMode, px, py, u.juliaC, u.p2,
                            u.maxIterations, u.bailoutSquared, u.power,
                            uint4(u.transcendental, u.fn1, u.fn2, u.fn3), u.fnShift);
    }

    outTex.write(float4(value, 0.0, 0.0, 0.0), gid);
}

// MARK: - Pass 2: colourise

struct VSOut {
    float4 position [[position]];
    float2 texcoord;
};

// Full-screen triangle generated from the vertex id; texcoord (0,0) = top-left.
vertex VSOut fullscreenVertex(uint vid [[vertex_id]])
{
    float2 uv = float2((float)((vid << 1) & 2), (float)(vid & 2));
    VSOut out;
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.texcoord = float2(uv.x, 1.0 - uv.y);
    return out;
}

// paletteTex is a 256x1 RGBA texture (the colour map laid out left to right).
fragment float4 colorizeFragment(VSOut in                    [[stage_in]],
                                 texture2d<float> iterTex    [[texture(0)]],
                                 texture2d<float> paletteTex [[texture(1)]],
                                 constant ColorUniforms &cu  [[buffer(0)]])
{
    constexpr sampler iterSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler palSampler(coord::normalized, address::repeat, filter::linear);

    float v = iterTex.sample(iterSampler, in.texcoord).r;
    if (v < 0.0) {
        return float4(0.0, 0.0, 0.0, 1.0);  // inside the set
    }
    float t = fract(v * cu.colorScale + cu.colorOffset);
    return float4(paletteTex.sample(palSampler, float2(t, 0.5)).rgb, 1.0);
}

// MARK: - Orbit (strange-attractor) pipeline

// FractalType raw values for the orbit family (keep in sync with FractalType.swift).
constant uint kHenon       = 100;
constant uint kDeJong      = 101;
// kIfs = 102 (handled via ifsStep path, not orbitStep)
constant uint kHopalong    = 103;
constant uint kMartin      = 104;
constant uint kGingerbread = 105;
constant uint kPickover    = 106;
constant uint kLatoocarfian = 107;
constant uint kChip        = 108;
constant uint kQuadruptwo  = 109;
constant uint kThreeply    = 110;
constant uint kKamTorus    = 111;
constant uint kIcons       = 112;
constant uint kClifford    = 113;
constant uint kIkeda       = 114;
constant uint kTinkerbell  = 115;
constant uint kJuliaInverse = 116;
constant uint kDynamic     = 117;
// 3-D orbit / ODE families (run on orbit3DAccumulateKernel)
constant uint kLorenz      = 120;
constant uint kLorenz3D    = 121;
constant uint kLorenz3D1   = 122;
constant uint kLorenz3D3   = 123;
constant uint kLorenz3D4   = 124;
constant uint kRossler3D   = 125;

// Cheap per-thread PRNG (xorshift32 over a hashed seed).
static uint hashU32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x;
}
static uint xorshift32(thread uint &s) { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return s; }
static float frand(thread uint &s) { return float(xorshift32(s)) * (1.0 / 4294967296.0); }

// Fractint convention:  sign(0) = +1.
static float fsign(float x) { return x >= 0.0 ? 1.0 : -1.0; }

static float2 orbitStep(uint family, float2 p, float4 a) {
    switch (family) {
    case kHenon:                                        // x' = 1 − a·x² + y,  y' = b·x
        return float2(1.0 - a.x * p.x * p.x + p.y, a.y * p.x);
    case kHopalong: {                                   // tmp = y − sign(x)·√|b·x − c|
        float tmp = p.y - fsign(p.x) * sqrt(fabs(a.y * p.x - a.z));
        return float2(tmp, a.x - p.x);
    }
    case kMartin: {                                     // tmp = y − sin(x);  y = a − x;  x = tmp
        float tmp = p.y - sin(p.x);
        return float2(tmp, a.x - p.x);
    }
    case kGingerbread:                                  // x' = 1 − y + |x|;  y' = x
        return float2(1.0 - p.y + fabs(p.x), p.x);
    case kPickover: {                                   // 3-D map flattened with z ≈ sin(x)
        float z = sin(p.x);
        return float2(sin(a.x * p.y) - z * cos(a.y * p.x),
                      z * sin(a.z * p.x) - cos(a.w * p.y));
    }
    case kLatoocarfian:                                 // all four fns hard-coded to sin
        return float2(sin(a.y * p.y) + a.z * sin(a.y * p.x),
                      sin(a.x * p.x) + a.w * sin(a.x * p.y));
    case kChip: {                                       // sign(x)·cos((ln|b·x−c|)²)·atan((ln|c·x−b|)²)
        float l1 = log(max(fabs(a.y * p.x - a.z), 1e-30));
        float l2 = log(max(fabs(a.z * p.x - a.y), 1e-30));
        float tmp = p.y - fsign(p.x) * cos(l1 * l1) * atan(l2 * l2);
        return float2(tmp, a.x - p.x);
    }
    case kQuadruptwo: {                                 // sign(x)·sin(ln|b·x−c|)·atan((ln|c·x−b|)²)
        float l1 = log(max(fabs(a.y * p.x - a.z), 1e-30));
        float l2 = log(max(fabs(a.z * p.x - a.y), 1e-30));
        float tmp = p.y - fsign(p.x) * sin(l1) * atan(l2 * l2);
        return float2(tmp, a.x - p.x);
    }
    case kThreeply: {                                   // sign(x)·| sin(x)·cos(b) + c − x·sin(a+b+c) |
        float cosb   = cos(a.y);
        float sinabc = sin(a.x + a.y + a.z);
        float tmp = p.y - fsign(p.x) * fabs(sin(p.x) * cosb + a.z - p.x * sinabc);
        return float2(tmp, a.x - p.x);
    }
    case kKamTorus: {                                   // standard map:  s' = r·sin α + (s−r²)·cos α
        float sinx = sin(a.x), cosx = cos(a.x);
        float srr  = p.y - p.x * p.x;
        return float2(p.x * cosx - srr * sinx, p.x * sinx + srr * cosx);
    }
    case kIcons: {                                      // Field–Golubitsky symmetric icon (degree=5, ω=0)
        const uint degree = 5u;
        float lam = a.x, alpha = a.y, beta = a.z, gamma = a.w;
        float zzbar = p.x * p.x + p.y * p.y;
        float zr = p.x, zi = p.y;                       // (zr, zi) = z, build z^(degree−1)
        for (uint i = 0; i < degree - 2u; i++) {
            float nzr = zr * p.x - zi * p.y;
            float nzi = zi * p.x + zr * p.y;
            zr = nzr; zi = nzi;
        }
        float zn = p.x * zr - p.y * zi;                 // Re(z^degree)
        float pp = lam + alpha * zzbar + beta * zn;
        return float2(pp * p.x + gamma * zr,
                      pp * p.y - gamma * zi);
    }
    case kClifford:                                     // x' = sin(a·y) + c·cos(a·x);  y' = sin(b·x) + d·cos(b·y)
        return float2(sin(a.x * p.y) + a.z * cos(a.x * p.x),
                      sin(a.y * p.x) + a.w * cos(a.y * p.y));
    case kIkeda: {                                      // standard Ikeda map
        float t  = a.x - a.y / (1.0 + p.x * p.x + p.y * p.y);
        float ct = cos(t), st = sin(t);
        return float2(1.0 + a.z * (p.x * ct - p.y * st),
                            a.z * (p.x * st + p.y * ct));
    }
    case kTinkerbell:                                   // x' = x²−y²+a·x+b·y;  y' = 2xy + c·x + d·y
        return float2(p.x * p.x - p.y * p.y + a.x * p.x + a.y * p.y,
                      2.0 * p.x * p.y + a.z * p.x + a.w * p.y);
    case kDynamic: {                                    // Fractint dynamic phase-portrait toy (fn0 = sin)
        float aP = a.x, bP = a.y, dt = a.z;
        float ny = p.y + dt * sin(p.x + aP * sin(bP * p.x));
        float nx = p.x - dt * sin(p.y + aP * sin(bP * p.y));
        return float2(nx, ny);
    }
    case kDeJong: default:                              // de Jong attractor
        return float2(sin(a.x * p.y) - cos(a.y * p.x),
                      sin(a.z * p.x) - cos(a.w * p.y));
    }
}

// Modified Inverse Iteration Method for Julia sets:  z ← ±√(z − c), random branch.
// (Both branches are points in the set; random branch choice traces it out uniformly.)
static float2 inverseJuliaStep(float2 c, float2 p, thread uint &rng) {
    float2 d = p - c;
    float r = sqrt(sqrt(d.x * d.x + d.y * d.y));   // |d|^(1/2)
    float theta = 0.5 * atan2(d.y, d.x);            // half of arg(d)
    float sgn = (frand(rng) < 0.5) ? 1.0 : -1.0;
    return float2(sgn * r * cos(theta), sgn * r * sin(theta));
}

// One chaos-game step: pick an affine map by cumulative probability, apply it.
// `maps` layout: [a, b, c, d, e, f, cumProb] per map, `count` maps.
static float2 ifsStep(device const float *maps, uint count, float2 p, thread uint &rng) {
    float r = frand(rng);
    uint i = 0;
    while (i + 1u < count && r >= maps[i * 7u + 6u]) { i++; }
    uint b = i * 7u;
    return float2(maps[b] * p.x + maps[b + 1u] * p.y + maps[b + 4u],
                  maps[b + 2u] * p.x + maps[b + 3u] * p.y + maps[b + 5u]);
}

// Each thread runs one orbit (a nonlinear attractor, or — if u.ifsMapCount > 0 —
// the IFS chaos game), splatting points into `hits` and tracking the max in `maxHit[0]`.
kernel void orbitAccumulateKernel(device atomic_uint   *hits   [[buffer(0)]],
                                  device atomic_uint   *maxHit [[buffer(1)]],
                                  constant OrbitUniforms &u    [[buffer(2)]],
                                  device const float   *ifsMaps [[buffer(3)]],
                                  uint gid                     [[thread_position_in_grid]])
{
    if (gid >= u.pointCount) { return; }

    uint rng = hashU32(gid * 2654435761u + u.randomSeed + 1u);
    if (rng == 0u) { rng = 1u; }
    bool isIFS = u.ifsMapCount > 0u;
    bool isIIM = u.fractalType == kJuliaInverse;
    float2 p;
    if (isIFS)      { p = float2(frand(rng) * 0.01, frand(rng) * 0.01); }
    else if (isIIM) {
        // Start at one of the Julia fixed points: z* = (1 ± √(1 − 4c)) / 2.
        float2 c = u.params.xy;
        float2 w = float2(1.0 - 4.0 * c.x, -4.0 * c.y);
        float wr = sqrt(sqrt(w.x * w.x + w.y * w.y));
        float wt = 0.5 * atan2(w.y, w.x);
        float sgn = (frand(rng) < 0.5) ? 1.0 : -1.0;
        p = float2(0.5 + 0.5 * sgn * wr * cos(wt),  0.5 * sgn * wr * sin(wt));
    }
    else { p = float2(frand(rng) - 0.5, frand(rng) - 0.5) * 0.2; }

    float2 halfSize = float2(u.size) * 0.5;
    float invSpan = 1.0 / u.pixelSpan;
    const uint burnIn = 20u;

    for (uint i = 0; i < u.iterationsPerPoint; i++) {
        if (isIFS)      { p = ifsStep(ifsMaps, u.ifsMapCount, p, rng); }
        else if (isIIM) { p = inverseJuliaStep(u.params.xy, p, rng); }
        else            { p = orbitStep(u.fractalType, p, u.params); }
        if (i < burnIn) { continue; }                  // let the orbit settle
        float px = (p.x - u.center.x) * invSpan + halfSize.x;
        float py = halfSize.y - (p.y - u.center.y) * invSpan;
        if (px >= 0.0 && px < float(u.size.x) && py >= 0.0 && py < float(u.size.y)) {
            uint idx = uint(py) * u.size.x + uint(px);
            uint prev = atomic_fetch_add_explicit(&hits[idx], 1u, memory_order_relaxed);
            atomic_fetch_max_explicit(&maxHit[0], prev + 1u, memory_order_relaxed);
        }
    }
}

// 3-D orbit step (float3 state). `a.xyz` are the three free params (a, b, c);
// `dt` (the Euler timestep) is hard-coded per type because its tiny value (0.02 or
// 0.04) plays badly with a generic ±30 parameter slider.
static float3 orbit3DStep(uint family, float3 p, float4 a) {
    switch (family) {
    case kLorenz: case kLorenz3D: {
        float dt = 0.02;
        float adt = a.x * dt, bdt = a.y * dt, cdt = a.z * dt;
        float xdt = p.x * dt, ydt = p.y * dt;
        float dx = -adt * p.x + adt * p.y;
        float dy =  bdt * p.x - ydt - p.z * xdt;
        float dz = -cdt * p.z + p.x * ydt;
        return p + float3(dx, dy, dz);
    }
    case kLorenz3D1: {
        float dt = 0.02;
        float adt = a.x * dt, bdt = a.y * dt, cdt = a.z * dt;
        float xdt = p.x * dt, ydt = p.y * dt, zdt = p.z * dt;
        float norm = sqrt(p.x * p.x + p.y * p.y);
        float dx = (-adt - dt) * p.x + (adt - bdt) * p.y + (dt - adt) * norm + ydt * p.z;
        float dy = ( bdt - adt) * p.x - (adt + dt) * p.y + (bdt + adt) * norm - xdt * p.z - norm * zdt;
        float dz = 0.5 * ydt - cdt * p.z;
        return p + float3(dx, dy, dz);
    }
    case kLorenz3D3: {
        float dt = 0.02;
        float adt = a.x * dt, bdt = a.y * dt, cdt = a.z * dt;
        float xdt = p.x * dt, ydt = p.y * dt, zdt = p.z * dt;
        float norm = max(sqrt(p.x * p.x + p.y * p.y), 1e-12);
        float dx = (-(adt + dt) * p.x + (adt - bdt + zdt) * p.y) / 3.0
                 + ((dt - adt) * (p.x * p.x - p.y * p.y)
                    + 2.0 * (bdt + adt - zdt) * p.x * p.y) / (3.0 * norm);
        float dy = ((bdt - adt - zdt) * p.x - (adt + dt) * p.y) / 3.0
                 + (2.0 * (adt - dt) * p.x * p.y
                    + (bdt + adt - zdt) * (p.x * p.x - p.y * p.y)) / (3.0 * norm);
        float dz = 0.5 * (3.0 * xdt * p.x * p.y - ydt * p.y * p.y) - cdt * p.z;
        return p + float3(dx, dy, dz);
    }
    case kLorenz3D4: {
        float dt = 0.02;
        float adt = a.x * dt, bdt = a.y * dt, cdt = a.z * dt;
        float xdt = p.x * dt, ydt = p.y * dt, zdt = p.z * dt;
        float s = max(p.x * p.x + p.y * p.y, 1e-12);
        float x3 = p.x * p.x * p.x,  y3 = p.y * p.y * p.y;
        float x2y = p.x * p.x * p.y, xy2 = p.x * p.y * p.y;
        float dx = (-adt * x3 + (2.0 * adt + bdt - zdt) * x2y
                    + (adt - 2.0 * dt) * xy2 + (zdt - bdt) * y3) / (2.0 * s);
        float dy = ((bdt - zdt) * x3 + (adt - 2.0 * dt) * x2y
                    + (-2.0 * adt - bdt + zdt) * xy2 - adt * y3) / (2.0 * s);
        float dz = 2.0 * xdt * x2y - 2.0 * xdt * y3 - cdt * p.z;
        return p + float3(dx, dy, dz);
    }
    case kRossler3D: {
        float dt = 0.04;
        float adt = a.x * dt, bdt = a.y * dt, cdt = a.z * dt;
        float xdt = p.x * dt, ydt = p.y * dt;
        float dx = -ydt - p.z * dt;
        float dy =  xdt + p.y * adt;
        float dz =  bdt + p.z * xdt - p.z * cdt;
        return p + float3(dx, dy, dz);
    }
    case kPickover: default: {                          // true 3-D Pickover "King's Dream"
        float nx = sin(a.x * p.y) - p.z * cos(a.y * p.x);
        float ny = p.z * sin(a.z * p.x) - cos(a.w * p.y);
        float nz = sin(p.x);
        return float3(nx, ny, nz);
    }
    }
}

// 3-D accumulator. Plots (x, plotY) where plotY = z for the 2-D Lorenz view, y otherwise.
// Longer burn-in than 2-D since ODE transients take a while to settle on the attractor.
kernel void orbit3DAccumulateKernel(device atomic_uint   *hits   [[buffer(0)]],
                                    device atomic_uint   *maxHit [[buffer(1)]],
                                    constant OrbitUniforms &u    [[buffer(2)]],
                                    uint gid                     [[thread_position_in_grid]])
{
    if (gid >= u.pointCount) { return; }

    uint rng = hashU32(gid * 2654435761u + u.randomSeed + 1u);
    if (rng == 0u) { rng = 1u; }
    // Most of these have a fixed point at the origin; start near (1, 1, 1) plus jitter.
    float3 p = float3(1.0 + (frand(rng) - 0.5) * 0.2,
                      1.0 + (frand(rng) - 0.5) * 0.2,
                      1.0 + (frand(rng) - 0.5) * 0.2);

    float2 halfSize = float2(u.size) * 0.5;
    float invSpan = 1.0 / u.pixelSpan;
    const uint burnIn = 100u;

    for (uint i = 0; i < u.iterationsPerPoint; i++) {
        p = orbit3DStep(u.fractalType, p, u.params);
        if (i < burnIn) { continue; }
        float plotY = (u.fractalType == kLorenz) ? p.z : p.y;
        float px = (p.x - u.center.x) * invSpan + halfSize.x;
        float py = halfSize.y - (plotY - u.center.y) * invSpan;
        if (px >= 0.0 && px < float(u.size.x) && py >= 0.0 && py < float(u.size.y)) {
            uint idx = uint(py) * u.size.x + uint(px);
            uint prev = atomic_fetch_add_explicit(&hits[idx], 1u, memory_order_relaxed);
            atomic_fetch_max_explicit(&maxHit[0], prev + 1u, memory_order_relaxed);
        }
    }
}

fragment float4 orbitTonemapFragment(VSOut in                       [[stage_in]],
                                     device const uint   *hits      [[buffer(1)]],
                                     device const uint   *maxHit    [[buffer(2)]],
                                     constant OrbitColorUniforms &cu [[buffer(0)]],
                                     texture2d<float>     paletteTex [[texture(1)]])
{
    uint px = uint(in.position.x);
    uint py = uint(in.position.y);
    uint c = hits[py * cu.width + px];
    if (c == 0u) { return float4(0.0, 0.0, 0.0, 1.0); }     // background

    float m = float(max(maxHit[0], 1u));
    float v = log(1.0 + float(c)) / log(1.0 + m);           // log-normalised density, in [0,1]
    // "Flame"-style: the palette supplies hue (cycling with v / the offset), density supplies brightness.
    constexpr sampler palSampler(coord::normalized, address::repeat, filter::linear);
    float3 hue = paletteTex.sample(palSampler, float2(fract(v * cu.colorScale + cu.colorOffset), 0.5)).rgb;
    return float4(hue * pow(v, 0.6), 1.0);
}

// MARK: - Histogram (bifurcation diagram) pipeline — reuses the orbit hit buffer + tonemap.

constant uint kBifurcation = 150;

// One thread per image column. The column's x maps to the logistic-map growth
// rate r; we iterate, discard a burn-in, then plot every visited population x.
kernel void bifurcationKernel(device atomic_uint   *hits   [[buffer(0)]],
                              device atomic_uint   *maxHit [[buffer(1)]],
                              constant OrbitUniforms &u    [[buffer(2)]],
                              uint gid                     [[thread_position_in_grid]])
{
    if (gid >= u.pointCount) { return; }                    // gid = column, pointCount = width

    float r = u.center.x + (float(gid) - float(u.size.x) * 0.5 + 0.5) * u.pixelSpan;
    float invSpan = 1.0 / u.pixelSpan;
    float halfH = float(u.size.y) * 0.5;
    float x = 0.5;
    uint total = u.iterationsPerPoint;
    uint burnIn = total / 3u;

    for (uint n = 0; n < total; n++) {
        x = r * x * (1.0 - x);                              // logistic map
        if (n < burnIn || !isfinite(x)) { continue; }
        float py = halfH - (x - u.center.y) * invSpan;
        if (py >= 0.0 && py < float(u.size.y)) {
            uint idx = uint(py) * u.size.x + gid;
            uint prev = atomic_fetch_add_explicit(&hits[idx], 1u, memory_order_relaxed);
            atomic_fetch_max_explicit(&maxHit[0], prev + 1u, memory_order_relaxed);
        }
    }
}

// MARK: - L-system (line) pipeline

struct LineVSOut {
    float4 position [[position]];
    float depth;     // bracket-stack depth at this vertex (per-branch colouring)
};

// `verts` packs (worldX, worldY, branchDepth) per vertex (Swift sends SIMD3<Float>,
// stride 16). Drawn with primitive type .line. The viewport maps world → NDC.
vertex LineVSOut lineVertex(uint vid                    [[vertex_id]],
                            constant LineUniforms &u    [[buffer(0)]],
                            device const float3  *verts [[buffer(1)]])
{
    float3 v = verts[vid];
    LineVSOut out;
    out.position = float4(2.0 * (v.x - u.center.x) / (u.pixelSpan * u.size.x),
                          2.0 * (v.y - u.center.y) / (u.pixelSpan * u.size.y), 0.0, 1.0);
    out.depth = v.z;
    return out;
}

// Per-branch colouring: each level of `[ … ]` nesting shifts the palette position by 15%.
fragment float4 lineFragment(LineVSOut in                 [[stage_in]],
                             constant LineUniforms &u     [[buffer(0)]],
                             texture2d<float> paletteTex  [[texture(0)]])
{
    constexpr sampler s(coord::normalized, address::repeat, filter::linear);
    float pos = fract(0.55 + 0.15 * in.depth + u.colorOffset);
    return float4(paletteTex.sample(s, float2(pos, 0.5)).rgb, 1.0);
}

// MARK: - 3-D raymarch (distance-estimator sphere tracer) pipeline

constant uint kMandelbulb      = 300;
constant uint kQuaternionJulia = 301;
constant uint kJulibrot        = 302;
constant uint kHypercomplexJ   = 303;
constant uint kMandelbox       = 304;

static float4 quatMul(float4 a, float4 b) {
    return float4(a.x * b.x - a.y * b.y - a.z * b.z - a.w * b.w,
                  a.x * b.y + a.y * b.x + a.z * b.w - a.w * b.z,
                  a.x * b.z - a.y * b.w + a.z * b.x + a.w * b.y,
                  a.x * b.w + a.y * b.z - a.z * b.y + a.w * b.x);
}

// Hypercomplex multiplication (Fractint's `HComplexMult`) — COMMUTATIVE, ≠ quaternion.
static float4 hcmplxMul(float4 a, float4 b) {
    return float4(a.x * b.x - a.y * b.y - a.z * b.z + a.w * b.w,
                  a.y * b.x + a.x * b.y - a.w * b.z - a.z * b.w,
                  a.z * b.x - a.w * b.y + a.x * b.z - a.y * b.w,
                  a.w * b.x + a.z * b.y + a.y * b.z + a.x * b.w);
}

struct DEResult { float dist; float trap; };   // distance estimate, orbit-trap value (for colouring)

static DEResult mandelbulbDE(float3 pos, float power, uint maxIter) {
    float3 z = pos;
    float dr = 1.0, r = 0.0, trap = 1e9;
    for (uint i = 0; i < maxIter; i++) {
        r = length(z);
        if (r > 2.0) break;
        trap = min(trap, r);
        float theta = acos(clamp(z.z / max(r, 1e-9), -1.0, 1.0));
        float phi = atan2(z.y, z.x);
        dr = pow(r, power - 1.0) * power * dr + 1.0;
        float zr = pow(r, power);
        theta *= power; phi *= power;
        z = zr * float3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta)) + pos;
    }
    return DEResult{ 0.5 * log(max(r, 1e-9)) * r / max(dr, 1e-9), trap };
}

static DEResult quaternionJuliaDE(float3 pos, float4 c, uint maxIter) {
    float4 q = float4(pos, 0.0);
    float4 dq = float4(1.0, 0.0, 0.0, 0.0);
    float md2 = dot(q, q), trap = 1e9;
    for (uint i = 0; i < maxIter; i++) {
        dq = 2.0 * quatMul(q, dq);
        q = quatMul(q, q) + c;
        md2 = dot(q, q);
        trap = min(trap, md2);
        if (md2 > 16.0) break;
    }
    float r = sqrt(max(md2, 1e-12));
    return DEResult{ 0.5 * r * log(r) / max(length(dq), 1e-9), sqrt(max(trap, 0.0)) };
}

// Hypercomplex Julia (commutative 4-D algebra) — same shape as quaternionJuliaDE
// but with the hypercomplex multiplication rule.
static DEResult hypercomplexJDE(float3 pos, float4 c, uint maxIter) {
    float4 h = float4(pos, 0.0);
    float4 dh = float4(1.0, 0.0, 0.0, 0.0);
    float md2 = dot(h, h), trap = 1e9;
    for (uint i = 0; i < maxIter; i++) {
        dh = 2.0 * hcmplxMul(h, dh);
        h = hcmplxMul(h, h) + c;
        md2 = dot(h, h);
        trap = min(trap, md2);
        if (md2 > 16.0) break;
    }
    float r = sqrt(max(md2, 1e-12));
    return DEResult{ 0.5 * r * log(r) / max(length(dh), 1e-9), sqrt(max(trap, 0.0)) };
}

// Julibrot: 3-D slice of the Mandelbrot/Julia 4-D family.
//   z₀ = (pos.x, pos.y)         (the "Julia plane")
//   c  = (pos.z, fixed_c.y)     (the "Mandelbrot plane", swept along the z-axis;
//                                fixed_c.y comes from u.quaternionC.w)
// At z = 0 the slice IS a Mandelbrot at c = (0, fixed_c.y); pushing through z
// scans the parameter space, so each z-slice is a different Julia-family member.
static DEResult julibrotDE(float3 pos, float fixedCy, uint maxIter) {
    float2 z  = float2(pos.x, pos.y);
    float2 c  = float2(pos.z, fixedCy);
    float2 dz = float2(1.0, 0.0);
    float md2 = dot(z, z), trap = 1e9;
    for (uint i = 0; i < maxIter; i++) {
        float2 ndz = float2(2.0 * (z.x*dz.x - z.y*dz.y),
                            2.0 * (z.x*dz.y + z.y*dz.x));     // dz' = 2z·dz
        z = float2(z.x*z.x - z.y*z.y + c.x, 2.0*z.x*z.y + c.y);
        dz = ndz;
        md2 = dot(z, z);
        trap = min(trap, md2);
        if (md2 > 16.0) break;
    }
    float r = sqrt(max(md2, 1e-12));
    return DEResult{ 0.5 * r * log(r) / max(length(dz), 1e-9), sqrt(max(trap, 0.0)) };
}

// Mandelbox: box-fold + sphere-fold + scale. `scale` is the linear amplifier (typically
// 2 or 3 for "outward" forms, negative values give the classic intricate fractal foam).
//   1. box fold:    if |z_i| > 1, mirror through ±1  (i.e. clamp·2 − z)
//   2. sphere fold: scale up when inside r=½, scale by 1/r² between r=½ and r=1
//   3. affine step: z ← scale·z + c
// Distance estimate from the running |dz/dc|.
static DEResult mandelboxDE(float3 pos, float scale, uint maxIter) {
    float3 z = pos;
    float dr = 1.0, trap = 1e9;
    for (uint i = 0; i < maxIter; i++) {
        z = clamp(z, -1.0, 1.0) * 2.0 - z;          // box fold
        float r2 = dot(z, z);
        if (r2 < 0.25)      { z *= 4.0;         dr *= 4.0; }
        else if (r2 < 1.0)  { z *= 1.0 / r2;    dr *= 1.0 / r2; }
        z = scale * z + pos;                         // affine step (c = original pos)
        dr = dr * fabs(scale) + 1.0;
        float r = length(z);
        trap = min(trap, r);
        if (r > 8.0) break;                          // wide bailout — mandelbox can scale orbits up
    }
    return DEResult{ length(z) / fabs(dr), trap };
}

static DEResult sceneDE(uint family, float3 p, float power, float4 quatC, uint maxIter) {
    if (family == kQuaternionJulia) { return quaternionJuliaDE(p, quatC, maxIter); }
    if (family == kHypercomplexJ)   { return hypercomplexJDE(p, quatC, maxIter); }
    if (family == kJulibrot)        { return julibrotDE(p, quatC.w, maxIter); }
    if (family == kMandelbox)       { return mandelboxDE(p, power, maxIter); }
    return mandelbulbDE(p, power, maxIter);
}

static float3 sceneNormal(uint family, float3 p, float power, float4 quatC, uint maxIter, float h) {
    float2 e = float2(1.0, -1.0) * h;
    return normalize(e.xyy * sceneDE(family, p + e.xyy, power, quatC, maxIter).dist +
                     e.yyx * sceneDE(family, p + e.yyx, power, quatC, maxIter).dist +
                     e.yxy * sceneDE(family, p + e.yxy, power, quatC, maxIter).dist +
                     e.xxx * sceneDE(family, p + e.xxx, power, quatC, maxIter).dist);
}

fragment float4 raymarch3DFragment(VSOut in                        [[stage_in]],
                                   constant Raymarch3DUniforms &u  [[buffer(0)]],
                                   texture2d<float> paletteTex     [[texture(0)]])
{
    // pixel → camera-plane coords (uv.y up-positive), aspect-corrected
    float aspect = u.viewSize.x / max(u.viewSize.y, 1.0);
    float2 uv = float2(in.texcoord.x * 2.0 - 1.0, 1.0 - in.texcoord.y * 2.0);
    uv.x *= aspect;

    // orbit camera looking at the origin
    float pitch = clamp(u.pitch, -1.55, 1.55);
    float dist  = clamp(3.4 / max(u.zoom, 0.02), 1.5, 200.0);
    float3 camPos = dist * float3(cos(pitch) * cos(u.yaw), sin(pitch), cos(pitch) * sin(u.yaw));
    float3 fwd   = normalize(-camPos);
    float3 right = normalize(cross(fwd, float3(0.0, 1.0, 0.0)));
    float3 up    = cross(right, fwd);
    float fovTan = 0.46;                                 // ≈ 50° fov
    float3 rd = normalize(fwd + uv.x * fovTan * right + uv.y * fovTan * up);

    constexpr sampler s(coord::normalized, address::repeat, filter::linear);
    float3 sky = mix(float3(0.015, 0.018, 0.04), float3(0.10, 0.12, 0.20), uv.y * 0.5 + 0.5);

    // sphere-trace
    uint deIter = clamp(u.maxIterations, 4u, 20u);
    float t = 0.0, maxT = dist + 4.0, minRatio = 1.0;
    bool hit = false;
    DEResult res = DEResult{ 1e9, 0.0 };
    for (int i = 0; i < 140; i++) {
        float3 p = camPos + t * rd;
        res = sceneDE(u.fractalType, p, u.power, u.quaternionC, deIter);
        float eps = 0.0006 * t + 1e-5;
        minRatio = min(minRatio, res.dist / eps);
        if (res.dist < eps) { hit = true; break; }
        t += res.dist;
        if (t > maxT) break;
    }

    if (!hit) {
        float glow = pow(clamp(1.0 - minRatio, 0.0, 1.0), 2.0);
        float3 glowCol = paletteTex.sample(s, float2(fract(0.6 + u.colorOffset), 0.5)).rgb;
        return float4(sky + glow * 0.18 * glowCol, 1.0);
    }

    float3 p = camPos + t * rd;
    float3 n = sceneNormal(u.fractalType, p, u.power, u.quaternionC, deIter, 0.0008 * t + 1e-5);

    // cheap ambient occlusion
    float ao = 0.0, sca = 1.0;
    for (int k = 1; k <= 5; k++) {
        float hr = 0.012 + 0.04 * float(k);
        float dd = sceneDE(u.fractalType, p + n * hr, u.power, u.quaternionC, deIter).dist;
        ao += (hr - dd) * sca; sca *= 0.62;
    }
    ao = clamp(1.0 - 2.2 * ao, 0.0, 1.0);

    float3 l1 = normalize(float3(0.6, 0.85, 0.45)), l2 = normalize(float3(-0.55, 0.25, -0.6));
    float diff = max(dot(n, l1), 0.0) + 0.35 * max(dot(n, l2), 0.0);
    float fres = pow(1.0 - max(dot(n, -rd), 0.0), 4.0);

    float3 base = paletteTex.sample(s, float2(fract(res.trap * u.colorScale * 2.5 + u.colorOffset), 0.5)).rgb;
    float3 col = base * (0.12 + 0.95 * diff) * ao + fres * 0.30;
    col = mix(col, sky, clamp((t - dist) / max(maxT - dist, 1e-3) * 0.55, 0.0, 0.55));   // fog
    return float4(pow(max(col, 0.0), float3(0.85)), 1.0);
}
