//
//  MetalView.swift
//  Bridges the AppKit MTKView (+ Renderer) into SwiftUI.
//

import SwiftUI
import MetalKit

struct MetalView: NSViewRepresentable {
    @Environment(FractalState.self) private var state

    func makeCoordinator() -> Renderer {
        let r = Renderer(state: state)
        state.renderer = r        // back-channel for the animation exporter
        return r
    }

    func makeNSView(context: Context) -> FractalMTKView {
        let view = FractalMTKView(frame: .zero, device: context.coordinator.device)
        view.state = state
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.sampleCount = 4                    // 4× MSAA — smooths L-system line edges
        view.framebufferOnly = true
        view.isPaused = !state.cycleColors      // continuous only while cycling
        view.enableSetNeedsDisplay = true
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ nsView: FractalMTKView, context: Context) {
        // Called whenever SwiftUI re-renders us (e.g. a control changed state).
        nsView.setNeedsDisplay(nsView.bounds)
    }
}
