//
//  Renderer.swift
//  Two render pipelines, picked by FractalType.renderMode:
//   • escape-time — compute kernel iterates the map -> r32Float texture, then a
//     fragment pass colourises it through a 1D palette texture.
//   • orbit       — compute kernel runs many orbits, atomically splatting points
//     into a hit-count buffer, then a fragment pass tone-maps that density.
//  The expensive (compute) stage only re-runs when its parameters change; palette
//  changes and colour cycling only re-run the cheap colourise/tone-map stage.
//

import MetalKit
import simd
import Observation
import QuartzCore
import AppKit

final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let computePipeline: MTLComputePipelineState
    private let renderPipeline: MTLRenderPipelineState
    private let orbitAccumulatePipeline: MTLComputePipelineState
    private let orbit3DAccumulatePipeline: MTLComputePipelineState
    private let bifurcationPipeline: MTLComputePipelineState
    private let orbitTonemapPipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let raymarch3DPipeline: MTLRenderPipelineState
    private let state: FractalState

    /// Set by MetalView; used to invalidate / (un)pause the view when state changes.
    weak var view: MTKView?

    private var iterTexture: MTLTexture?
    private var lastUniforms: FractalUniforms?

    private var formulaPipeline: MTLComputePipelineState?   // runtime-compiled from a .frm formula
    private var lastFormulaName: String?
    private var lastFormulaUniforms: FormulaUniforms?

    private var hitsBuffer: MTLBuffer?          // width*height atomic counters
    private var maxHitBuffer: MTLBuffer?        // one atomic counter (max hit)
    private var hitsBufferSize = (0, 0)
    private var lastOrbitUniforms: OrbitUniforms?

    private var ifsMapsBuffer: MTLBuffer?       // [a,b,c,d,e,f,cumprob] × N maps
    private var ifsMapCount = 0
    private var lastIfsName: String?

    private var lineVertexBuffer: MTLBuffer?    // SIMD3<Float> (x, y, branchDepth) × (2 per segment)
    private var lineVertexCount = 0
    private var lastLsystemKey: String?

    private var cellularBuffer: MTLBuffer?      // width*height floats, regen'd on key change
    private var lastCellularKey: String?
    private var antBuffer: MTLBuffer?
    private var lastAntKey: String?
    private var dlaBuffer: MTLBuffer?
    private var lastDLAKey: String?

    private var paletteTexture: MTLTexture?
    private var loadedPaletteKey: String?

    private var colorCycleOffset: Double = 0
    private var lastFrameTime: CFTimeInterval?

    /// Number of independent orbits run per accumulation pass.
    private static let orbitThreadCount = 1 << 17

    init(state: FractalState) {
        self.state = state

        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not supported on this device")
        }
        self.device = device
        guard let commandQueue = device.makeCommandQueue() else {
            fatalError("Could not create a Metal command queue")
        }
        self.commandQueue = commandQueue
        guard let library = device.makeDefaultLibrary() else {
            fatalError("Could not load the default Metal library")
        }

        func compute(_ name: String) -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else { fatalError("Missing kernel '\(name)'") }
            do { return try device.makeComputePipelineState(function: fn) }
            catch { fatalError("Could not create compute pipeline '\(name)': \(error)") }
        }
        func render(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.rasterSampleCount = 4          // matches MTKView.sampleCount = 4 (MSAA)
            do { return try device.makeRenderPipelineState(descriptor: desc) }
            catch { fatalError("Could not create render pipeline '\(fragment)': \(error)") }
        }

        computePipeline = compute("iterateKernel")
        renderPipeline = render("fullscreenVertex", "colorizeFragment")
        orbitAccumulatePipeline = compute("orbitAccumulateKernel")
        orbit3DAccumulatePipeline = compute("orbit3DAccumulateKernel")
        bifurcationPipeline = compute("bifurcationKernel")
        orbitTonemapPipeline = render("fullscreenVertex", "orbitTonemapFragment")
        linePipeline = render("lineVertex", "lineFragment")
        raymarch3DPipeline = render("fullscreenVertex", "raymarch3DFragment")

        super.init()
        beginObservingState()
    }

    /// Redraw (and (un)pause) whenever a rendering-relevant property of
    /// FractalState changes. SwiftUI doesn't reliably re-invoke updateNSView for
    /// a property change on an @Observable object held in the environment, so we
    /// observe it directly.
    private func beginObservingState() {
        withObservationTracking {
            _ = state.type
            _ = state.julia
            _ = state.centerX
            _ = state.centerY
            _ = state.magnification
            _ = state.maxIterations
            _ = state.juliaCX
            _ = state.juliaCY
            _ = state.power
            _ = state.transcendental
            _ = state.transcendental2
            _ = state.transcendental3
            _ = state.transcendental4
            _ = state.fnShift
            _ = state.cellularInit
            _ = state.cellularRule
            _ = state.cellularType
            _ = state.antRule
            _ = state.antSteps
            _ = state.antWrap
            _ = state.dlaSeed
            _ = state.dlaParticles
            _ = state.quaternionCZ
            _ = state.quaternionCW
            _ = state.formulaName
            _ = state.formulaP2X
            _ = state.formulaP2Y
            _ = state.attractorA
            _ = state.attractorB
            _ = state.attractorC
            _ = state.attractorD
            _ = state.orbitDensity
            _ = state.ifsName
            _ = state.lsystemName
            _ = state.lsystemIterations
            _ = state.lyapunovSequence
            _ = state.paletteName
            _ = state.useCustomPalette
            _ = state.paletteRevision
            _ = state.colorScale
            _ = state.cycleColors
            _ = state.cycleSpeed
            _ = state.pendingExport
            _ = state.pendingIconExport
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.view?.isPaused = !self.state.cycleColors
                self.view?.needsDisplay = true
                if let spec = self.state.pendingExport {
                    self.state.pendingExport = nil
                    self.export(spec)
                }
                if let folder = self.state.pendingIconExport {
                    self.state.pendingIconExport = nil
                    self.exportIconSet(into: folder)
                }
                self.beginObservingState()      // onChange fires once; re-arm
            }
        }
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        makeIterTexture(width: Int(size.width), height: Int(size.height))
        lastUniforms = nil          // force a recompute at the new size
        lastOrbitUniforms = nil
        lastFormulaUniforms = nil
    }

    /// Set by AnimationExporter while it's rendering frames off-screen — skips
    /// on-screen redraws so the canvas doesn't flicker through intermediate
    /// keyframes as state is mutated.
    var isExporting: Bool = false

    func draw(in view: MTKView) {
        let width = Int(view.drawableSize.width)
        let height = Int(view.drawableSize.height)
        guard width > 0, height > 0 else { return }
        if isExporting { return }

        ensurePaletteTexture()
        guard let paletteTexture, let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        advanceColorCycle()
        let offset = Float(colorCycleOffset.truncatingRemainder(dividingBy: 1))
        let colorScale = Float(state.colorScale * state.type.colorScaleHint)

        guard let passDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else { commandBuffer.commit(); return }

        switch state.type.renderMode {
        case .escapeTime:
            if iterTexture?.width != width || iterTexture?.height != height {
                makeIterTexture(width: width, height: height); lastUniforms = nil; lastFormulaUniforms = nil
            }
            guard let iterTexture else { commandBuffer.commit(); return }
            if state.type == .formula {
                ensureFormulaPipeline()
                if let fp = formulaPipeline {
                    var fu = makeFormulaUniforms(width: width, height: height)
                    if !formulaUniformsMatch(lastFormulaUniforms, fu) {
                        encodeFormula(into: iterTexture, uniforms: &fu, width: width, height: height, pipeline: fp, on: commandBuffer)
                        lastFormulaUniforms = fu
                    }
                }
            } else if state.type == .cellular {
                ensureCellularTexture(iterTexture: iterTexture, width: width, height: height, on: commandBuffer)
            } else if state.type == .langtonAnt {
                ensureAntTexture(iterTexture: iterTexture, width: width, height: height, on: commandBuffer)
            } else if state.type == .dla {
                ensureDLATexture(iterTexture: iterTexture, width: width, height: height, on: commandBuffer)
            } else {
                var uniforms = makeUniforms(width: width, height: height)
                if !uniformsMatch(lastUniforms, uniforms) {
                    encodeIterate(into: iterTexture, uniforms: &uniforms, width: width, height: height, on: commandBuffer)
                    lastUniforms = uniforms
                }
            }
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) {
                encodeColorize(iterTexture: iterTexture, palette: paletteTexture, colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }

        case .orbit, .histogram:
            ensureHitBuffers(width: width, height: height)
            ensureIfsBuffer()
            guard let hitsBuffer, let maxHitBuffer, let ifsMapsBuffer else { commandBuffer.commit(); return }
            let accumulatePipeline: MTLComputePipelineState = {
                if state.type.renderMode == .histogram { return bifurcationPipeline }
                return state.type.uses3DOrbit ? orbit3DAccumulatePipeline : orbitAccumulatePipeline
            }()
            var ou = makeOrbitUniforms(width: width, height: height)
            if !orbitUniformsMatch(lastOrbitUniforms, ou) {
                encodeAccumulate(hits: hitsBuffer, maxHit: maxHitBuffer, uniforms: &ou, ifsMaps: ifsMapsBuffer, pipeline: accumulatePipeline, on: commandBuffer)
                lastOrbitUniforms = ou
            }
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) {
                encodeTonemap(hits: hitsBuffer, maxHit: maxHitBuffer, palette: paletteTexture, width: width, colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }

        case .lsystem:
            ensureLineBuffer()
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) {
                encodeLines(palette: paletteTexture, width: width, height: height, offset: offset, on: enc)
                enc.endEncoding()
            }

        case .raymarch3D:
            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) {
                encodeRaymarch3D(palette: paletteTexture, width: width, height: height,
                                 colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: Pass encoders (shared by draw + export)

    private func encodeIterate(into iterTexture: MTLTexture, uniforms: inout FractalUniforms,
                               width: Int, height: Int, on commandBuffer: MTLCommandBuffer) {
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(computePipeline)
        enc.setTexture(iterTexture, index: 0)
        enc.setBytes(&uniforms, length: MemoryLayout<FractalUniforms>.stride, index: 0)
        let w = computePipeline.threadExecutionWidth
        let h = max(1, computePipeline.maxTotalThreadsPerThreadgroup / w)
        enc.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
    }

    /// (Re)compile the runtime kernel for the selected `.frm` formula when it changes.
    private func ensureFormulaPipeline() {
        guard state.formulaName != lastFormulaName || (formulaPipeline == nil && state.formulaError == nil) else { return }
        lastFormulaName = state.formulaName
        guard let def = FormulaLibrary.formula(named: state.formulaName) else {
            formulaPipeline = nil; state.formulaError = "Couldn't parse formula “\(state.formulaName)”."; return
        }
        do {
            let lib = try device.makeLibrary(source: FormulaLibrary.metalSource(for: def), options: nil)
            guard let fn = lib.makeFunction(name: "formulaKernel") else {
                formulaPipeline = nil; state.formulaError = "Generated kernel missing."; return
            }
            formulaPipeline = try device.makeComputePipelineState(function: fn)
            state.formulaError = nil
            lastFormulaUniforms = nil
        } catch {
            formulaPipeline = nil
            state.formulaError = "Formula “\(def.name)” isn't supported yet (compile failed)."
        }
    }

    private func encodeFormula(into iterTexture: MTLTexture, uniforms: inout FormulaUniforms, width: Int, height: Int,
                               pipeline: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) {
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pipeline)
        enc.setTexture(iterTexture, index: 0)
        enc.setBytes(&uniforms, length: MemoryLayout<FormulaUniforms>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        enc.dispatchThreadgroups(MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
    }

    private func makeFormulaUniforms(width: Int, height: Int) -> FormulaUniforms {
        let span = (FractalState.baseHeight / state.magnification) / Double(height)
        var u = FormulaUniforms()
        u.center = vector_float2(Float(state.centerX), Float(state.centerY))
        u.p1 = vector_float2(Float(state.juliaCX), Float(state.juliaCY))
        u.p2 = vector_float2(Float(state.formulaP2X), Float(state.formulaP2Y))
        u.p3 = vector_float2(0, 0)
        u.size = vector_uint2(UInt32(width), UInt32(height))
        u.pixelSpan = Float(span)
        u.maxIterations = UInt32(max(1, state.maxIterations))
        return u
    }

    private func formulaUniformsMatch(_ a: FormulaUniforms?, _ b: FormulaUniforms) -> Bool {
        guard let a else { return false }
        return a.center == b.center && a.p1 == b.p1 && a.p2 == b.p2 && a.p3 == b.p3
            && a.size == b.size && a.pixelSpan == b.pixelSpan && a.maxIterations == b.maxIterations
    }

    private func encodeColorize(iterTexture: MTLTexture, palette: MTLTexture, colorScale: Float, offset: Float,
                                on enc: MTLRenderCommandEncoder) {
        enc.setRenderPipelineState(renderPipeline)
        enc.setFragmentTexture(iterTexture, index: 0)
        enc.setFragmentTexture(palette, index: 1)
        var color = ColorUniforms(colorScale: colorScale, colorOffset: offset)
        enc.setFragmentBytes(&color, length: MemoryLayout<ColorUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func encodeAccumulate(hits: MTLBuffer, maxHit: MTLBuffer, uniforms: inout OrbitUniforms,
                                  ifsMaps: MTLBuffer, pipeline: MTLComputePipelineState, on commandBuffer: MTLCommandBuffer) {
        if let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.fill(buffer: hits, range: 0..<hits.length, value: 0)
            blit.fill(buffer: maxHit, range: 0..<maxHit.length, value: 0)
            blit.endEncoding()
        }
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pipeline)
        enc.setBuffer(hits, offset: 0, index: 0)
        enc.setBuffer(maxHit, offset: 0, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<OrbitUniforms>.stride, index: 2)
        enc.setBuffer(ifsMaps, offset: 0, index: 3)
        let w = pipeline.threadExecutionWidth
        let count = Int(uniforms.pointCount)
        enc.dispatchThreadgroups(MTLSize(width: (count + w - 1) / w, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1))
        enc.endEncoding()
    }

    private func encodeTonemap(hits: MTLBuffer, maxHit: MTLBuffer, palette: MTLTexture, width: Int,
                               colorScale: Float, offset: Float, on enc: MTLRenderCommandEncoder) {
        enc.setRenderPipelineState(orbitTonemapPipeline)
        var cu = OrbitColorUniforms(width: UInt32(width), colorScale: colorScale, colorOffset: offset)
        enc.setFragmentBytes(&cu, length: MemoryLayout<OrbitColorUniforms>.stride, index: 0)
        enc.setFragmentBuffer(hits, offset: 0, index: 1)
        enc.setFragmentBuffer(maxHit, offset: 0, index: 2)
        enc.setFragmentTexture(palette, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func encodeLines(palette: MTLTexture, width: Int, height: Int, offset: Float,
                             on enc: MTLRenderCommandEncoder) {
        guard let lineVertexBuffer, lineVertexCount > 0 else { return }
        let span = (FractalState.baseHeight / state.magnification) / Double(height)
        var u = LineUniforms(center: vector_float2(Float(state.centerX), Float(state.centerY)),
                             size: vector_float2(Float(width), Float(height)),
                             pixelSpan: Float(span), colorOffset: offset)
        enc.setRenderPipelineState(linePipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<LineUniforms>.stride, index: 0)
        enc.setVertexBuffer(lineVertexBuffer, offset: 0, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<LineUniforms>.stride, index: 0)
        enc.setFragmentTexture(palette, index: 0)
        enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineVertexCount)
    }

    private func encodeRaymarch3D(palette: MTLTexture, width: Int, height: Int,
                                  colorScale: Float, offset: Float, on enc: MTLRenderCommandEncoder) {
        // centerX/centerY/magnification double as the orbit camera's yaw/pitch/zoom.
        var u = Raymarch3DUniforms()
        u.quaternionC = vector_float4(Float(state.juliaCX), Float(state.juliaCY),
                                      Float(state.quaternionCZ), Float(state.quaternionCW))
        u.viewSize = vector_float2(Float(width), Float(height))
        u.yaw = Float(state.centerX)
        u.pitch = Float(state.centerY)
        u.zoom = Float(state.magnification)
        u.power = Float(state.power)
        u.fractalType = state.type.rawValue
        // During camera-orbit drags, halve the DE iter cap so frame time stays interactive.
        let interactingNow = (view as? FractalMTKView)?.isInteracting == true
        let capped = interactingNow ? min(state.maxIterations, 10) : min(state.maxIterations, 20)
        u.maxIterations = UInt32(max(4, capped))
        u.colorScale = colorScale
        u.colorOffset = offset
        enc.setRenderPipelineState(raymarch3DPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Raymarch3DUniforms>.stride, index: 0)
        enc.setFragmentTexture(palette, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func advanceColorCycle() {
        if state.cycleColors {
            let now = CACurrentMediaTime()
            if let last = lastFrameTime { colorCycleOffset += state.cycleSpeed * min(now - last, 0.1) }
            lastFrameTime = now
        } else {
            lastFrameTime = nil
        }
    }

    private func ensurePaletteTexture() {
        let key = state.useCustomPalette ? "custom-\(state.paletteRevision)" : "map-\(state.paletteName)"
        guard loadedPaletteKey != key || paletteTexture == nil else { return }
        let colors = state.useCustomPalette ? Palette.interpolated(stops: state.customStops)
                                            : Palette.named(state.paletteName).colors
        makePaletteTexture(colors, key: key)
    }

    private func ensureHitBuffers(width: Int, height: Int) {
        if hitsBuffer == nil || hitsBufferSize != (width, height) {
            hitsBuffer = device.makeBuffer(length: width * height * 4, options: .storageModePrivate)
            hitsBufferSize = (width, height)
            lastOrbitUniforms = nil
        }
        if maxHitBuffer == nil {
            maxHitBuffer = device.makeBuffer(length: 4, options: .storageModePrivate)
        }
    }

    /// Expand the selected L-system and walk the turtle into a line-vertex buffer.
    /// Rebuilt only when the L-system name or iteration count changes.
    private func ensureLineBuffer() {
        let key = "\(state.lsystemName)#\(state.lsystemIterations)"
        guard lineVertexBuffer == nil || lastLsystemKey != key else { return }
        let verts = LSystemLibrary.render(named: state.lsystemName, iterations: state.lsystemIterations).vertices
        lineVertexCount = verts.count
        if verts.isEmpty {
            lineVertexBuffer = device.makeBuffer(length: MemoryLayout<SIMD3<Float>>.stride, options: .storageModeShared)
        } else {
            lineVertexBuffer = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        }
        lastLsystemKey = key
    }

    /// Regenerate the 1-D cellular-automaton image (CPU-side, row-by-row) and blit it
    /// into the iter texture so the existing colourise pass can render it.
    private func ensureCellularTexture(iterTexture: MTLTexture, width: Int, height: Int,
                                       on commandBuffer: MTLCommandBuffer) {
        let key = "\(state.cellularInit)#\(state.cellularRule)#\(state.cellularType)#\(width)x\(height)"
        if cellularBuffer == nil || lastCellularKey != key {
            let data = Self.generateCellular(width: width, height: height,
                                             init_: state.cellularInit,
                                             rule: state.cellularRule,
                                             type: state.cellularType)
            cellularBuffer = data.withUnsafeBufferPointer { bp in
                device.makeBuffer(bytes: bp.baseAddress!,
                                  length: bp.count * MemoryLayout<Float>.stride,
                                  options: .storageModeShared)
            }
            lastCellularKey = key
        }
        guard let cellularBuffer else { return }
        let blit = commandBuffer.makeBlitCommandEncoder()
        blit?.copy(from: cellularBuffer, sourceOffset: 0,
                   sourceBytesPerRow: width * MemoryLayout<Float>.stride,
                   sourceBytesPerImage: width * height * MemoryLayout<Float>.stride,
                   sourceSize: MTLSize(width: width, height: height, depth: 1),
                   to: iterTexture, destinationSlice: 0, destinationLevel: 0,
                   destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit?.endEncoding()
    }

    /// Run Fractint's 1-D cellular automaton. `type = k·10 + r` (k states, radius r).
    /// `rule`'s decimal digits (LSB first) give the rule table: `rule_table[sum] = digit_i`.
    /// `init_ = 0`: random initial row. Otherwise: decimal digits of `init_`, centred.
    /// Returns a `width*height` array of Float in [0, 256] (k states ⇒ k buckets across that range).
    private static func generateCellular(width: Int, height: Int,
                                         init_: Int, rule: UInt64, type: Int) -> [Float] {
        let k = max(2, type / 10)
        let r = max(1, type % 10)
        // Neighbourhood is 2r+1 cells (center + r on each side), each in 0..k-1.
        // Sum ranges 0..(2r+1)(k-1) — so the rule table has (2r+1)(k-1)+1 entries.
        let tableSize = (2 * r + 1) * (k - 1) + 1
        let bucketScale = 256.0 / Float(k)
        let halfBucket  = bucketScale * 0.5

        // Pointer-based CA — avoids Swift's per-access bounds checks in the hot inner loop.
        let ruleTable = UnsafeMutablePointer<Int32>.allocate(capacity: tableSize)
        defer { ruleTable.deallocate() }
        var rem = rule
        for i in 0..<tableSize {
            ruleTable[i] = Int32(rem % 10) % Int32(k)
            rem /= 10
        }

        let rowA = UnsafeMutablePointer<Int32>.allocate(capacity: width)
        let rowB = UnsafeMutablePointer<Int32>.allocate(capacity: width)
        defer { rowA.deallocate(); rowB.deallocate() }

        // Seed initial row in rowA.
        for x in 0..<width { rowA[x] = 0 }
        if init_ == 0 {
            for x in 0..<width { rowA[x] = Int32.random(in: 0..<Int32(k)) }
        } else {
            let digits = String(abs(init_)).compactMap { Int(String($0)) }
            let start  = max(0, (width - digits.count) / 2)
            for (i, d) in digits.enumerated() {
                let idx = start + i
                if idx < width { rowA[idx] = Int32(d % k) }
            }
        }

        var result = [Float](repeating: 0, count: width * height)
        result.withUnsafeMutableBufferPointer { rp in
            // Row 0.
            for x in 0..<width { rp[x] = Float(rowA[x]) * bucketScale + halfBucket }
            var prev = UnsafeMutablePointer<Int32>(rowA)
            var next = UnsafeMutablePointer<Int32>(rowB)
            let ts = Int32(tableSize)
            for y in 1..<height {
                let rowBase = y * width
                for x in 0..<width {
                    var sum: Int32 = 0
                    let lo = max(0, x - r)
                    let hi = min(width - 1, x + r)
                    for nx in lo...hi { sum &+= prev[nx] }
                    let s = sum < ts ? ruleTable[Int(sum)] : 0
                    next[x] = s
                    rp[rowBase + x] = Float(s) * bucketScale + halfBucket
                }
                swap(&prev, &next)
            }
        }
        return result
    }

    /// Regenerate (or blit cached) Langton's ant grid into the iter texture.
    private func ensureAntTexture(iterTexture: MTLTexture, width: Int, height: Int,
                                  on commandBuffer: MTLCommandBuffer) {
        let key = "\(state.antRule)#\(state.antSteps)#\(state.antWrap ? 1 : 0)#\(width)x\(height)"
        if antBuffer == nil || lastAntKey != key {
            let data = Self.generateLangtonAnt(width: width, height: height,
                                               rule: state.antRule,
                                               steps: state.antSteps,
                                               wrap: state.antWrap)
            antBuffer = data.withUnsafeBufferPointer { bp in
                device.makeBuffer(bytes: bp.baseAddress!,
                                  length: bp.count * MemoryLayout<Float>.stride,
                                  options: .storageModeShared)
            }
            lastAntKey = key
        }
        guard let antBuffer else { return }
        let blit = commandBuffer.makeBlitCommandEncoder()
        blit?.copy(from: antBuffer, sourceOffset: 0,
                   sourceBytesPerRow: width * MemoryLayout<Float>.stride,
                   sourceBytesPerImage: width * height * MemoryLayout<Float>.stride,
                   sourceSize: MTLSize(width: width, height: height, depth: 1),
                   to: iterTexture, destinationSlice: 0, destinationLevel: 0,
                   destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit?.endEncoding()
    }

    /// Regenerate (or blit cached) DLA grid into the iter texture.
    private func ensureDLATexture(iterTexture: MTLTexture, width: Int, height: Int,
                                  on commandBuffer: MTLCommandBuffer) {
        let key = "\(state.dlaSeed)#\(state.dlaParticles)#\(width)x\(height)"
        if dlaBuffer == nil || lastDLAKey != key {
            let data = Self.generateDLA(width: width, height: height,
                                        seed: state.dlaSeed,
                                        particles: state.dlaParticles)
            dlaBuffer = data.withUnsafeBufferPointer { bp in
                device.makeBuffer(bytes: bp.baseAddress!,
                                  length: bp.count * MemoryLayout<Float>.stride,
                                  options: .storageModeShared)
            }
            lastDLAKey = key
        }
        guard let dlaBuffer else { return }
        let blit = commandBuffer.makeBlitCommandEncoder()
        blit?.copy(from: dlaBuffer, sourceOffset: 0,
                   sourceBytesPerRow: width * MemoryLayout<Float>.stride,
                   sourceBytesPerImage: width * height * MemoryLayout<Float>.stride,
                   sourceSize: MTLSize(width: width, height: height, depth: 1),
                   to: iterTexture, destinationSlice: 0, destinationLevel: 0,
                   destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit?.endEncoding()
    }

    /// Run Langton's ant — `rule`'s decimal digits give the turn sequence
    /// (digit 1 ⇒ +1 = turn left; anything else ⇒ −1 = turn right). The ant starts
    /// at the centre facing +x; each step reads the current cell colour, writes the
    /// next colour in a cycle of length `nRules`, turns by `rule[colour]`, and moves
    /// one cell. Wraps on a torus if `wrap` is set; otherwise stops on boundary.
    /// Simulation runs at a coarser grid (1 sim-cell ≈ `cellPx × cellPx` screen pixels)
    /// so the ant's trail reads as chunky cells rather than pixel hairs.
    private static func generateLangtonAnt(width: Int, height: Int,
                                           rule: UInt64, steps: Int, wrap: Bool) -> [Float] {
        let cellPx = 6                                          // sim-cell size in screen pixels
        let sw = max(8, width  / cellPx)
        let sh = max(8, height / cellPx)
        let digits: [Int] = {
            var v = rule; var d: [Int] = []
            if v == 0 { return [0] }
            while v > 0 { d.insert(Int(v % 10), at: 0); v /= 10 }
            return d
        }()
        let nRules = max(digits.count, 1)
        let turns: [Int] = digits.map { $0 == 1 ? 1 : -1 }
        let dx = [1, 0, -1, 0]
        let dy = [0, 1, 0, -1]
        let cells = UnsafeMutablePointer<Int32>.allocate(capacity: sw * sh)
        defer { cells.deallocate() }
        for i in 0..<(sw * sh) { cells[i] = 0 }
        var x = sw / 2, y = sh / 2, dir = 0
        let totalSteps = max(1, min(steps, 5_000_000))
        for _ in 0..<totalSteps {
            let idx = y * sw + x
            let c = Int(cells[idx])
            cells[idx] = Int32((c + 1) % nRules)
            let turn = c < turns.count ? turns[c] : -1
            dir = (dir + turn) & 3
            x += dx[dir]; y += dy[dir]
            if wrap {
                if x < 0 { x += sw }; if x >= sw { x -= sw }
                if y < 0 { y += sh }; if y >= sh { y -= sh }
            } else if x < 0 || x >= sw || y < 0 || y >= sh {
                break
            }
        }
        // Upscale the sim grid to the full screen texture — each sim-cell fills
        // a cellPx × cellPx block.
        let bucketScale = 256.0 / Float(max(nRules, 1))
        let halfBucket = bucketScale * 0.5
        var result = [Float](repeating: halfBucket, count: width * height)
        result.withUnsafeMutableBufferPointer { rp in
            for sy in 0..<sh {
                let py0 = sy * cellPx
                guard py0 < height else { break }
                let py1 = min(py0 + cellPx, height)
                for sx in 0..<sw {
                    let v = Float(cells[sy * sw + sx]) * bucketScale + halfBucket
                    let px0 = sx * cellPx
                    if px0 >= width { break }
                    let px1 = min(px0 + cellPx, width)
                    for py in py0..<py1 {
                        let rowBase = py * width
                        for px in px0..<px1 { rp[rowBase + px] = v }
                    }
                }
            }
        }
        return result
    }

    /// Generate a Diffusion-Limited Aggregation cluster. Seed shape:
    ///   0 = single dot at centre,  1 = bottom-edge line,  2 = full screen frame.
    /// Releases `particles` random walkers; each walks in 8-direction Brownian motion
    /// until it touches the existing cluster, where it sticks. Stuck cells store the
    /// particle index so the palette colours the growth ring-by-ring.
    /// Simulation runs at a coarser grid (1 sim-cell ≈ `cellPx × cellPx` screen pixels)
    /// so the dendrite branches read as substantial features rather than pixel hairs.
    private static func generateDLA(width: Int, height: Int, seed: Int, particles: Int) -> [Float] {
        let cellPx = 6                                    // sim-cell size in screen pixels
        let sw = max(8, width  / cellPx)                  // simulation width  (in cells)
        let sh = max(8, height / cellPx)                  // simulation height (in cells)
        let cells = UnsafeMutablePointer<Int32>.allocate(capacity: sw * sh)
        defer { cells.deallocate() }
        for i in 0..<(sw * sh) { cells[i] = 0 }
        let cx = sw / 2, cy = sh / 2

        // Seed (in sim-cell coords).
        switch seed {
        case 1:                                                     // bottom-edge line
            for x in 0..<sw { cells[(sh - 1) * sw + x] = 1 }
        case 2:                                                     // full-screen frame
            for x in 0..<sw { cells[x] = 1; cells[(sh - 1) * sw + x] = 1 }
            for y in 0..<sh { cells[y * sw] = 1; cells[y * sw + (sw - 1)] = 1 }
        default:
            cells[cy * sw + cx] = 1
        }

        // 8-direction step offsets.
        let dxs: [Int] = [-1, 0, 1, -1, 1, -1, 0, 1]
        let dys: [Int] = [-1, -1, -1, 0, 0, 1, 1, 1]

        var rng: UInt64 = 0xC0FFEE
        @inline(__always) func nextRand() -> UInt64 {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return rng
        }
        @inline(__always) func randDir() -> Int { Int(nextRand() >> 32) & 7 }

        var clusterRadius = (seed == 1 || seed == 2) ? max(sw, sh) / 2 : 6
        // Smaller walk budget than the typical mean-hit-time so an obstinate particle gives
        // up quickly rather than holding the main thread (macOS will kill an unresponsive
        // app, which read to the user as "crash above 3600 particles").
        let maxWalk = 25_000
        let totalParticles = max(1, min(particles, 100_000))

        for p in 1...totalParticles {
            // Spawn on a circle just outside the current cluster bbox.
            let r = clusterRadius + 8
            let angle = Double(nextRand() >> 11) * (.pi * 2 / Double(1 << 53))
            var x = cx + Int(Double(r) * cos(angle))
            var y = cy + Int(Double(r) * sin(angle))
            // For "bottom line" seed, spawn along a horizontal band above the cluster.
            if seed == 1 {
                x = Int(nextRand() % UInt64(max(sw - 2, 1))) + 1
                y = max(1, sh - clusterRadius - 8)
            }
            x = min(max(x, 1), sw - 2); y = min(max(y, 1), sh - 2)

            var stuck = false
            for _ in 0..<maxWalk {
                // Belt-and-braces clamp before any cells[] access — UnsafeMutablePointer
                // is unchecked, so an OOB read here is a hard crash.
                if x < 1 { x = 1 } else if x >= sw - 1 { x = sw - 2 }
                if y < 1 { y = 1 } else if y >= sh - 1 { y = sh - 2 }
                // Check 8-neighbour adjacency with the existing cluster.
                let base = y * sw + x
                if cells[base - sw - 1] != 0 || cells[base - sw] != 0 || cells[base - sw + 1] != 0
                || cells[base - 1] != 0 || cells[base + 1] != 0
                || cells[base + sw - 1] != 0 || cells[base + sw] != 0 || cells[base + sw + 1] != 0 {
                    cells[base] = Int32(p)
                    let dx2 = abs(x - cx), dy2 = abs(y - cy)
                    if dx2 + dy2 > clusterRadius { clusterRadius = dx2 + dy2 + 2 }
                    stuck = true
                    break
                }
                // Random step.
                let d = randDir()
                x += dxs[d]; y += dys[d]
                // Wandered too far ⇒ respawn near the cluster perimeter.
                let dx2 = abs(x - cx), dy2 = abs(y - cy)
                if dx2 > clusterRadius * 2 + 20 || dy2 > clusterRadius * 2 + 20
                   || x < 1 || x >= sw - 1 || y < 1 || y >= sh - 1 {
                    let r2 = clusterRadius + 8
                    let a2 = Double(nextRand() >> 11) * (.pi * 2 / Double(1 << 53))
                    x = cx + Int(Double(r2) * cos(a2))
                    y = cy + Int(Double(r2) * sin(a2))
                    x = min(max(x, 1), sw - 2); y = min(max(y, 1), sh - 2)
                }
            }
            if !stuck { /* gave up on this particle; carry on */ }
        }

        // Upscale the sim grid to the full screen texture: each sim-cell fills a
        // cellPx × cellPx block of identical Float values.
        let colorScale = 256.0 / Float(max(totalParticles, 1))
        var result = [Float](repeating: -1, count: width * height)        // background ⇒ −1 = "interior"
        result.withUnsafeMutableBufferPointer { rp in
            for sy in 0..<sh {
                let py0 = sy * cellPx
                guard py0 < height else { break }
                let py1 = min(py0 + cellPx, height)
                for sx in 0..<sw {
                    let v = cells[sy * sw + sx]
                    if v == 0 { continue }                                // leave −1 for background
                    let f = Float(v) * colorScale
                    let px0 = sx * cellPx
                    if px0 >= width { break }
                    let px1 = min(px0 + cellPx, width)
                    for py in py0..<py1 {
                        let rowBase = py * width
                        for px in px0..<px1 { rp[rowBase + px] = f }
                    }
                }
            }
        }
        return result
    }

    /// Build/refresh the IFS maps buffer ([a,b,c,d,e,f,cumprob] × N). Always
    /// non-nil afterwards (bound at buffer index 3 even for non-IFS orbit fractals,
    /// where `u.ifsMapCount == 0` means the kernel ignores it).
    private func ensureIfsBuffer() {
        let name = state.ifsName
        guard ifsMapsBuffer == nil || (state.type == .ifs && lastIfsName != name) else { return }
        let maps = IFSLibrary.maps(named: name)
        let cum = IFSLibrary.cumulativeProbs(maps)
        var data: [Float] = []
        data.reserveCapacity(maps.count * 7)
        for (m, c) in zip(maps, cum) { data.append(contentsOf: [m.a, m.b, m.c, m.d, m.e, m.f, c]) }
        if data.isEmpty { data = [0, 0, 0, 0, 0, 0, 1] }
        ifsMapsBuffer = device.makeBuffer(bytes: data, length: data.count * MemoryLayout<Float>.stride, options: .storageModeShared)
        ifsMapCount = maps.count
        lastIfsName = name
        if state.type == .ifs { lastOrbitUniforms = nil }       // force a re-accumulate
    }

    // MARK: Textures

    private func makeIterTexture(width: Int, height: Int) {
        guard width > 0, height > 0 else { iterTexture = nil; return }
        let d = MTLTextureDescriptor()
        d.pixelFormat = .r32Float
        d.width = width
        d.height = height
        d.usage = [.shaderWrite, .shaderRead]
        d.storageMode = .private
        iterTexture = device.makeTexture(descriptor: d)
    }

    private func makePaletteTexture(_ colors: [SIMD3<UInt8>], key: String) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                         width: 256, height: 1, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return }
        var rgba = [UInt8](repeating: 0, count: 256 * 4)
        for (i, c) in colors.prefix(256).enumerated() {
            rgba[i * 4 + 0] = c.x
            rgba[i * 4 + 1] = c.y
            rgba[i * 4 + 2] = c.z
            rgba[i * 4 + 3] = 255
        }
        rgba.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: 256 * 4)
        }
        paletteTexture = texture
        loadedPaletteKey = key
    }

    // MARK: Uniforms

    /// Split a Double into an unevaluated (hi + lo) pair of Floats (~14 digits).
    private static func splitDouble(_ d: Double) -> (hi: Float, lo: Float) {
        let hi = Float(d)
        return (hi, Float(d - Double(hi)))
    }

    /// Past this magnification the iteration switches to emulated double precision.
    private static let doublePrecisionThreshold: Double = 1000

    private func makeUniforms(width: Int, height: Int) -> FractalUniforms {
        let span = (FractalState.baseHeight / state.magnification) / Double(height)
        let cx = Self.splitDouble(state.centerX)
        let cy = Self.splitDouble(state.centerY)
        let sp = Self.splitDouble(span)

        var u = FractalUniforms()
        u.centerHi = vector_float2(cx.hi, cy.hi)
        u.centerLo = vector_float2(cx.lo, cy.lo)
        u.spanHiLo = vector_float2(sp.hi, sp.lo)
        u.juliaC = vector_float2(Float(state.juliaCX), Float(state.juliaCY))
        u.p2 = vector_float2(Float(state.formulaP2X), Float(state.formulaP2Y))
        u.size = vector_uint2(UInt32(width), UInt32(height))
        u.maxIterations = UInt32(max(1, state.maxIterations))
        u.fractalType = state.type.rawValue
        u.juliaMode = (state.julia && state.type.supportsJulia) ? 1 : 0
        // df64 deep zoom is implemented only for the plain z²+c families so far.
        // Multibrot's df64 path is integer-k repeated squaring; fractional k stays on float.
        let multibrotIntegerOK = state.type != .multibrot || abs(state.power - state.power.rounded()) < 1e-6
        u.useDoubleDouble = (state.type.supportsDeepZoom
                             && multibrotIntegerOK
                             && state.magnification > Self.doublePrecisionThreshold) ? 1 : 0
        switch state.type {
        case .lambdaFn, .tetrate, .marksPwr, .timsError, .manFnZsqrd, .manFnExp,
             .fnPlusFn, .fnTimesFn, .fnTimesZPlusZ, .sqrFn, .sqrOneOverFn, .fnOfZSqr,
             .fnPlusFnPix, .fnOrFn, .lambdaFnOrFn:
                                   u.bailoutSquared = 16          // transcendental — small radius (sinh blows up fast)
        case .popcornJul:          u.bailoutSquared = 4           // Fractint STDBAILOUT (kernel also adds per-axis |x|>2 || |y|>2)
        case .frothyBasin:         u.bailoutSquared = 7           // Fractint FROTHBAILOUT
        case .magnet1, .magnet2:   u.bailoutSquared = 100         // Fractint magnet bailout
        case .sierpinski:          u.bailoutSquared = 127         // Fractint gasket bailout
        case .dividebrot5:         u.bailoutSquared = 16          // Fractint dividebrot bailout
        case .volterraLotka:       u.bailoutSquared = 256         // Fractint volterra-lotka bailout
        default:                   u.bailoutSquared = 65536       // (Unity uses its own |z|²>2 test in-kernel)
        }
        u.power = Float(state.power)
        u.transcendental = state.transcendental.rawValue
        u.fn1 = state.transcendental2.rawValue
        u.fn2 = state.transcendental3.rawValue
        u.fn3 = state.transcendental4.rawValue
        u.fnShift = Float(state.fnShift)
        let (seq, len) = Self.encodeLyapunovSequence(state.lyapunovSequenceClean)
        u.lyapunovSeq = seq
        u.lyapunovSeqLen = len
        return u
    }

    /// Encode a string of A/B chars as (bits LSB-first: A=0 B=1, length).
    private static func encodeLyapunovSequence(_ s: String) -> (UInt32, UInt32) {
        var bits: UInt32 = 0
        var len: UInt32 = 0
        for (i, c) in s.prefix(32).enumerated() where c == "A" || c == "B" {
            if c == "B" { bits |= (1 << UInt32(i)) }
            len = UInt32(i + 1)
        }
        return len == 0 ? (0b10, 2) : (bits, len)   // default "AB"
    }

    private func uniformsMatch(_ a: FractalUniforms?, _ b: FractalUniforms) -> Bool {
        guard let a else { return false }
        return a.centerHi == b.centerHi
            && a.centerLo == b.centerLo
            && a.spanHiLo == b.spanHiLo
            && a.juliaC == b.juliaC
            && a.p2 == b.p2
            && a.size == b.size
            && a.maxIterations == b.maxIterations
            && a.fractalType == b.fractalType
            && a.juliaMode == b.juliaMode
            && a.useDoubleDouble == b.useDoubleDouble
            && a.bailoutSquared == b.bailoutSquared
            && a.power == b.power
            && a.transcendental == b.transcendental
            && a.fn1 == b.fn1
            && a.fn2 == b.fn2
            && a.fn3 == b.fn3
            && a.fnShift == b.fnShift
            && a.lyapunovSeq == b.lyapunovSeq
            && a.lyapunovSeqLen == b.lyapunovSeqLen
    }

    private func makeOrbitUniforms(width: Int, height: Int) -> OrbitUniforms {
        let span = (FractalState.baseHeight / state.magnification) / Double(height)
        var u = OrbitUniforms()
        u.params = vector_float4(Float(state.attractorA), Float(state.attractorB),
                                 Float(state.attractorC), Float(state.attractorD))
        u.center = vector_float2(Float(state.centerX), Float(state.centerY))
        u.size = vector_uint2(UInt32(width), UInt32(height))
        u.pixelSpan = Float(span)
        u.fractalType = state.type.rawValue
        // .histogram dispatches one thread per column; .orbit dispatches many orbits.
        // Live drag/scroll → drop orbit detail ~8× for snappier panning. The MTKView
        // re-fires a full-quality draw the moment interaction ends.
        let interacting = (view as? FractalMTKView)?.isInteracting == true
        let qualityScale: Double = interacting ? 0.125 : 1.0
        u.pointCount = state.type.renderMode == .histogram
            ? UInt32(width)
            : UInt32(max(1, Int(Double(Self.orbitThreadCount) * qualityScale)))
        let baseIter = max(50, Int((0.05 + state.orbitDensity) * 2000))
        u.iterationsPerPoint = UInt32(max(20, Int(Double(baseIter) * (interacting ? 0.25 : 1.0))))
        u.randomSeed = 1
        u.ifsMapCount = state.type == .ifs ? UInt32(max(0, ifsMapCount)) : 0
        return u
    }

    private func orbitUniformsMatch(_ a: OrbitUniforms?, _ b: OrbitUniforms) -> Bool {
        guard let a else { return false }
        return a.params == b.params
            && a.center == b.center
            && a.size == b.size
            && a.pixelSpan == b.pixelSpan
            && a.fractalType == b.fractalType
            && a.pointCount == b.pointCount
            && a.iterationsPerPoint == b.iterationsPerPoint
            && a.randomSeed == b.randomSeed
            && a.ifsMapCount == b.ifsMapCount
    }

    // MARK: Image export

    /// Render the current view off-screen at the requested size and write a PNG.
    /// Runs on the main thread (blocks briefly for the GPU + readback).
    /// Render the current fractal at the 7 unique pixel sizes Apple's macOS app-icon
    /// catalog uses (16, 32, 64, 128, 256, 512, 1024) and write them to 10 canonically-
    /// named slot files in `<folder>/AppIcon.appiconset/`. Three pixel sizes serve two
    /// slots each (e.g. 32×32 is both `16x16@2x.png` and `32x32.png`) — Apple's `actool`
    /// dedupes by *filename* not by content, so reusing one filename across slots makes
    /// it drop the duplicate slots entirely from the compiled `.icns`. The result is
    /// ready to drop into `Assets.xcassets/`.
    private func exportIconSet(into folder: URL) {
        let iconset = folder.appendingPathComponent("AppIcon.appiconset")
        do {
            try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        } catch {
            NSSound.beep()
            return
        }
        // Each entry: render at `pixels` × `pixels`, then write to every filename in `names`.
        struct Slot { let pixels: Int; let names: [String] }
        let slots: [Slot] = [
            Slot(pixels:   16, names: ["icon_16x16.png"]),
            Slot(pixels:   32, names: ["icon_16x16@2x.png", "icon_32x32.png"]),
            Slot(pixels:   64, names: ["icon_32x32@2x.png"]),
            Slot(pixels:  128, names: ["icon_128x128.png"]),
            Slot(pixels:  256, names: ["icon_128x128@2x.png", "icon_256x256.png"]),
            Slot(pixels:  512, names: ["icon_256x256@2x.png", "icon_512x512.png"]),
            Slot(pixels: 1024, names: ["icon_512x512@2x.png"]),
        ]
        for slot in slots {
            guard let first = slot.names.first else { continue }
            let firstURL = iconset.appendingPathComponent(first)
            export(ExportSpec(url: firstURL, width: slot.pixels, height: slot.pixels))   // synchronous
            for extra in slot.names.dropFirst() {
                let extraURL = iconset.appendingPathComponent(extra)
                _ = try? FileManager.default.removeItem(at: extraURL)
                _ = try? FileManager.default.copyItem(at: firstURL, to: extraURL)
            }
        }
        let json = """
            {
              "images" : [
                { "idiom" : "mac", "scale" : "1x", "size" : "16x16",   "filename" : "icon_16x16.png" },
                { "idiom" : "mac", "scale" : "2x", "size" : "16x16",   "filename" : "icon_16x16@2x.png" },
                { "idiom" : "mac", "scale" : "1x", "size" : "32x32",   "filename" : "icon_32x32.png" },
                { "idiom" : "mac", "scale" : "2x", "size" : "32x32",   "filename" : "icon_32x32@2x.png" },
                { "idiom" : "mac", "scale" : "1x", "size" : "128x128", "filename" : "icon_128x128.png" },
                { "idiom" : "mac", "scale" : "2x", "size" : "128x128", "filename" : "icon_128x128@2x.png" },
                { "idiom" : "mac", "scale" : "1x", "size" : "256x256", "filename" : "icon_256x256.png" },
                { "idiom" : "mac", "scale" : "2x", "size" : "256x256", "filename" : "icon_256x256@2x.png" },
                { "idiom" : "mac", "scale" : "1x", "size" : "512x512", "filename" : "icon_512x512.png" },
                { "idiom" : "mac", "scale" : "2x", "size" : "512x512", "filename" : "icon_512x512@2x.png" }
              ],
              "info" : { "version" : 1, "author" : "fractal-app" }
            }
            """
        try? json.write(to: iconset.appendingPathComponent("Contents.json"),
                        atomically: true, encoding: .utf8)
    }

    private func export(_ spec: ExportSpec) {
        let width  = spec.width  ?? Int(view?.drawableSize.width  ?? CGFloat(hitsBufferSize.0))
        let height = spec.height ?? Int(view?.drawableSize.height ?? CGFloat(hitsBufferSize.1))
        guard let cg = renderToCGImage(width: width, height: height) else { NSSound.beep(); return }
        guard let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            NSSound.beep(); return
        }
        do {
            try png.write(to: spec.url)
        } catch {
            NSSound.beep()
        }
    }

    /// Render one frame off-screen at WxH using the *current* `state` (and an
    /// optional colour-cycle offset override, used by the animation exporter to
    /// drive palette cycling without touching Renderer.colorCycleOffset). Returns
    /// a `CGImage` the caller can pump into a PNG / MP4 / GIF encoder.
    func renderToCGImage(width: Int, height: Int, colorOffsetOverride: Double? = nil) -> CGImage? {
        guard width > 0, height > 0 else { return nil }

        // Final (managed, single-sample) output that's read back to CPU + PNG-encoded.
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                          width: width, height: height, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]; cd.storageMode = .managed
        guard let colorTex = device.makeTexture(descriptor: cd) else { return nil }
        // Render pipelines are built with rasterSampleCount = 4, so we draw into an MSAA
        // intermediate and resolve into `colorTex` at storeAction time.
        let msDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                              width: width, height: height, mipmapped: false)
        msDesc.textureType = .type2DMultisample
        msDesc.sampleCount = 4
        msDesc.usage = [.renderTarget]
        msDesc.storageMode = .private
        guard let msTex = device.makeTexture(descriptor: msDesc) else { return nil }

        ensurePaletteTexture()
        guard let paletteTexture, let cmd = commandQueue.makeCommandBuffer() else { return nil }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = msTex
        rpd.colorAttachments[0].resolveTexture = colorTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .multisampleResolve
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let rawOffset = colorOffsetOverride ?? colorCycleOffset
        let offset = Float(rawOffset.truncatingRemainder(dividingBy: 1))
        let colorScale = Float(state.colorScale * state.type.colorScaleHint)

        switch state.type.renderMode {
        case .escapeTime:
            let id = MTLTextureDescriptor()
            id.pixelFormat = .r32Float; id.width = width; id.height = height
            id.usage = [.shaderWrite, .shaderRead]; id.storageMode = .private
            guard let iterTex = device.makeTexture(descriptor: id) else { return nil }
            if state.type == .formula {
                ensureFormulaPipeline()
                if let fp = formulaPipeline {
                    var fu = makeFormulaUniforms(width: width, height: height)
                    encodeFormula(into: iterTex, uniforms: &fu, width: width, height: height, pipeline: fp, on: cmd)
                }
            } else {
                var uniforms = makeUniforms(width: width, height: height)
                encodeIterate(into: iterTex, uniforms: &uniforms, width: width, height: height, on: cmd)
            }
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                encodeColorize(iterTexture: iterTex, palette: paletteTexture, colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }
        case .orbit, .histogram:
            ensureIfsBuffer()
            guard let hits = device.makeBuffer(length: width * height * 4, options: .storageModePrivate),
                  let maxHit = device.makeBuffer(length: 4, options: .storageModePrivate),
                  let ifsMapsBuffer else { return nil }
            let pipeline: MTLComputePipelineState = {
                if state.type.renderMode == .histogram { return bifurcationPipeline }
                return state.type.uses3DOrbit ? orbit3DAccumulatePipeline : orbitAccumulatePipeline
            }()
            var ou = makeOrbitUniforms(width: width, height: height)
            encodeAccumulate(hits: hits, maxHit: maxHit, uniforms: &ou, ifsMaps: ifsMapsBuffer, pipeline: pipeline, on: cmd)
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                encodeTonemap(hits: hits, maxHit: maxHit, palette: paletteTexture, width: width, colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }
        case .lsystem:
            ensureLineBuffer()
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                encodeLines(palette: paletteTexture, width: width, height: height, offset: offset, on: enc)
                enc.endEncoding()
            }
        case .raymarch3D:
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                encodeRaymarch3D(palette: paletteTexture, width: width, height: height, colorScale: colorScale, offset: offset, on: enc)
                enc.endEncoding()
            }
        }

        if let blit = cmd.makeBlitCommandEncoder() {
            blit.synchronize(resource: colorTex)
            blit.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()

        // Read back into a CGImage.
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { ptr in
            colorTex.getBytes(ptr.baseAddress!, bytesPerRow: bytesPerRow,
                              from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        // colorTex is bgra8Unorm: bytes are B,G,R,A → little-endian 0xAARRGGBB.
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
