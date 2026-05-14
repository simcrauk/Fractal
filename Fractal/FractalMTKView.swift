//
//  FractalMTKView.swift
//  MTKView subclass that turns mouse input into navigation, mutating FractalState:
//    drag            -> pan
//    scroll wheel    -> zoom, anchored on the cursor
//    Shift-click     -> set the Julia constant to the point under the cursor
//                       and switch to the Julia type
//

import MetalKit

final class FractalMTKView: MTKView {
    weak var state: FractalState?

    private var lastDragPoint: NSPoint?
    /// Renderer reads this — while true, expensive paths (orbit accumulation, 3-D raymarch)
    /// run at reduced quality so panning/rotating stays responsive. Cleared on mouseUp,
    /// and by a debounce timer for scroll-wheel input.
    private(set) var isInteracting = false
    private var interactionEndTimer: Timer?

    private var cursorTrackingArea: NSTrackingArea?
    private var zoomBoxStart: NSPoint?      // anchor for an in-progress ⌥-drag zoom box

    override var acceptsFirstResponder: Bool { true }

    // MARK: Mouse-moved tracking (drives the cursor coordinate readout)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = cursorTrackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard let state else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let c = complexCoordinate(atViewPoint: p) {
            state.cursorComplex = SIMD2(c.x, c.y)
        }
    }

    override func mouseExited(with event: NSEvent) {
        state?.cursorComplex = nil
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        // ⌥-drag = zoom-box. Only meaningful for spatial families with a real viewport.
        if event.modifierFlags.contains(.option),
           let state, state.type.supportsPanZoom, state.type.renderMode != .raymarch3D {
            let p = convert(event.locationInWindow, from: nil)
            zoomBoxStart = p
            state.zoomBoxStart = p
            state.zoomBoxCurrent = p
            lastDragPoint = nil
            return
        }
        if event.modifierFlags.contains(.shift) {
            pickJuliaConstant(at: event)
            lastDragPoint = nil
            return
        }
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state else { return }

        // In-progress zoom-box ⌥-drag: just update the overlay endpoints, no pan.
        if zoomBoxStart != nil {
            let now = convert(event.locationInWindow, from: nil)
            state.zoomBoxCurrent = now
            if let c = complexCoordinate(atViewPoint: now) {
                state.cursorComplex = SIMD2(c.x, c.y)
            }
            return
        }

        if event.modifierFlags.contains(.shift) {
            pickJuliaConstant(at: event)        // scrub the Julia constant live
            return
        }
        guard let last = lastDragPoint else { return }
        guard state.type.supportsPanZoom else { return }   // Cellular / Ant / DLA fill the texture

        let p = convert(event.locationInWindow, from: nil)
        let dx = Double(p.x - last.x), dy = Double(p.y - last.y)
        lastDragPoint = p
        if let c = complexCoordinate(atViewPoint: p) {
            state.cursorComplex = SIMD2(c.x, c.y)
        }

        isInteracting = true
        if state.type.renderMode == .raymarch3D {       // orbit the camera (centerX/Y = yaw/pitch)
            state.centerX += dx * 0.008
            state.centerY = min(1.55, max(-1.55, state.centerY + dy * 0.008))
        } else {
            let span = pixelSpan() * backingScale()      // complex units per view-point
            state.centerX -= dx * span                   // grab-and-drag pan
            state.centerY -= dy * span                   // AppKit y is up, like the imaginary axis
        }
        setNeedsDisplay(bounds)
    }

    override func mouseUp(with event: NSEvent) {
        if let start = zoomBoxStart {                   // commit the zoom-box: rect → centre+mag
            let end = convert(event.locationInWindow, from: nil)
            zoomBoxStart = nil
            state?.zoomBoxStart = nil
            state?.zoomBoxCurrent = nil
            commitZoomBox(start: start, end: end)
            return
        }
        lastDragPoint = nil
        state?.snapshotNav()                            // ⇧-click julia or drag-pan/rotate ⇒ history entry
        if isInteracting {                              // force a full-quality redraw on release
            isInteracting = false
            setNeedsDisplay(bounds)
        }
    }

    /// Translate a finished ⌥-drag rectangle into a new (centre, magnification).
    /// Tiny drags (<6 view-points either side) are treated as cancellation.
    private func commitZoomBox(start: NSPoint, end: NSPoint) {
        guard let state, state.type.supportsPanZoom else { return }
        let w = abs(end.x - start.x), h = abs(end.y - start.y)
        guard w > 6, h > 6 else { return }
        let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        guard let centre = complexCoordinate(atViewPoint: mid) else { return }
        // Convert the rect's height (in view points) to complex units to size the zoom.
        let span = pixelSpan()
        let scale = backingScale()
        let rectHeightWorld = max(Double(h) * scale * span, 1e-30)
        let newMag = FractalState.baseHeight / rectHeightWorld
        state.centerX = centre.x
        state.centerY = centre.y
        state.magnification = newMag
        state.snapshotNav()
        setNeedsDisplay(bounds)
    }


    /// Mark interaction active and arm a 150 ms timer to clear it (since scroll-wheel
    /// events don't have a natural "end").
    private func noteScrollInteraction() {
        isInteracting = true
        interactionEndTimer?.invalidate()
        interactionEndTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.isInteracting = false
            self.state?.snapshotNav()                   // scroll-zoom paused ⇒ history entry
            self.setNeedsDisplay(self.bounds)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let state else { return }
        guard state.type.supportsPanZoom else { return }      // CPU-fill types ignore zoom

        // Trackpad two-finger swipe (precise deltas) ⇒ pan / camera-rotate.
        // Mouse-wheel (coarse, no precision) ⇒ cursor-anchored zoom (existing).
        if event.hasPreciseScrollingDeltas {
            noteScrollInteraction()
            isInteracting = true
            if state.type.renderMode == .raymarch3D {
                state.centerX -= Double(event.scrollingDeltaX) * 0.008
                state.centerY = min(1.55, max(-1.55, state.centerY - Double(event.scrollingDeltaY) * 0.008))
            } else {
                let span = pixelSpan() * backingScale()
                state.centerX -= Double(event.scrollingDeltaX) * span
                state.centerY += Double(event.scrollingDeltaY) * span     // AppKit y-up
            }
            setNeedsDisplay(bounds)
            return
        }

        let dy = event.scrollingDeltaY * 10.0
        let factor = exp(Double(dy) * 0.01)         // scroll up = zoom in
        guard factor.isFinite, factor > 0 else { return }

        noteScrollInteraction()
        zoomCenteredOnCursor(factor: factor, eventInWindow: event.locationInWindow)
    }

    /// Trackpad pinch-to-zoom — magnify event.
    override func magnify(with event: NSEvent) {
        guard let state, state.type.supportsPanZoom else { return }
        let factor = exp(Double(event.magnification))   // small per-event ⇒ smooth multiplicative
        guard factor.isFinite, factor > 0 else { return }
        noteScrollInteraction()
        zoomCenteredOnCursor(factor: factor, eventInWindow: event.locationInWindow)
    }

    /// Apply a cursor-anchored multiplicative zoom so the complex coordinate under
    /// the cursor stays fixed across the change. Shared by scroll-wheel + pinch.
    private func zoomCenteredOnCursor(factor: Double, eventInWindow loc: NSPoint) {
        guard let state else { return }
        let w = Double(drawableSize.width)
        let h = Double(drawableSize.height)
        guard w > 0, h > 0 else { return }

        let scale = backingScale()
        let p = convert(loc, from: nil)
        let px = Double(p.x) * scale - w / 2        // pixels from centre, +x right
        let py = h / 2 - Double(p.y) * scale        // pixels from centre, +y down
        let span = pixelSpan()

        // Keep the complex coordinate under the cursor fixed across the zoom.
        let cursorX = state.centerX + px * span
        let cursorY = state.centerY - py * span
        state.magnification *= factor
        let newSpan = span / factor
        state.centerX = cursorX - px * newSpan
        state.centerY = cursorY + py * newSpan
        setNeedsDisplay(bounds)
    }

    // MARK: Helpers

    private func pickJuliaConstant(at event: NSEvent) {
        guard let state, state.type.supportsJulia, let c = complexCoordinate(at: event) else { return }
        state.juliaCX = c.x
        state.juliaCY = c.y
        state.julia = true          // keep the current viewport — handy for ⇧-drag scrubbing
        setNeedsDisplay(bounds)
    }

    /// Complex-plane coordinate at a given AppKit view point.
    private func complexCoordinate(atViewPoint p: NSPoint) -> (x: Double, y: Double)? {
        guard let state else { return nil }
        let w = Double(drawableSize.width)
        let h = Double(drawableSize.height)
        guard w > 0, h > 0 else { return nil }
        let scale = backingScale()
        let px = Double(p.x) * scale - w / 2
        let py = h / 2 - Double(p.y) * scale
        let span = pixelSpan()
        return (state.centerX + px * span, state.centerY - py * span)
    }

    /// Complex-plane coordinate at the position of a mouse event.
    private func complexCoordinate(at event: NSEvent) -> (x: Double, y: Double)? {
        complexCoordinate(atViewPoint: convert(event.locationInWindow, from: nil))
    }

    /// Complex-plane units per drawable pixel for the current state and size.
    private func pixelSpan() -> Double {
        let h = Double(drawableSize.height)
        guard h > 0, let state else { return 1 }
        return (FractalState.baseHeight / state.magnification) / h
    }

    private func backingScale() -> Double {
        Double(window?.backingScaleFactor ?? layer?.contentsScale ?? 1)
    }
}
