//
//  AnimationExporter.swift
//  Renders an animation to MP4 (AVFoundation) or animated GIF (ImageIO). Four
//  animation kinds: zoom-in, palette cycle capture, bookmark slideshow, and
//  Julia-c sweep. The exporter drives the Renderer's off-screen
//  `renderToCGImage` path frame-by-frame, mutating `FractalState` as needed
//  for each keyframe and restoring the pre-export state at the end.
//
//  Runs as a chain of main-runloop async dispatches so the UI stays responsive
//  and the progress window updates between frames. While exporting, Renderer
//  skips on-screen redraws (`Renderer.isExporting = true`) so the canvas
//  doesn't blink through intermediate keyframes.
//

import AVFoundation
import AppKit
import CoreImage
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

// MARK: - Public configuration types

enum AnimationKind: Equatable, Hashable {
    /// Logarithmic zoom from the current view down to `factor`× deeper.
    case zoomIn(factor: Double)
    /// Sweep the palette `cycles` times over the duration; everything else fixed.
    case paletteCycle(cycles: Double)
    /// Play every bookmark for `secondsPerSlide` seconds, in saved order.
    case bookmarkSlideshow(secondsPerSlide: Double)
    /// Orbit the Julia constant in a circle of radius `radius` around its current value.
    case juliaSweep(radius: Double)
}

enum AnimationFormat: String, CaseIterable, Identifiable {
    case mp4, gif
    var id: String { rawValue }
    var displayName: String { self == .mp4 ? "MP4 (H.264)" : "Animated GIF" }
    var pathExtension: String { rawValue }
    var utType: UTType { self == .mp4 ? .mpeg4Movie : .gif }
}

struct AnimationPreset: Identifiable, Hashable {
    let label: String
    let width: Int
    let height: Int
    let fps: Int
    var id: String { label }

    static let all: [AnimationPreset] = [
        .init(label: "640 × 360, 30 fps",   width:  640, height:  360, fps: 30),
        .init(label: "1280 × 720, 30 fps",  width: 1280, height:  720, fps: 30),
        .init(label: "1280 × 720, 60 fps",  width: 1280, height:  720, fps: 60),
        .init(label: "1920 × 1080, 30 fps", width: 1920, height: 1080, fps: 30),
        .init(label: "1920 × 1080, 60 fps", width: 1920, height: 1080, fps: 60),
        .init(label: "3840 × 2160, 30 fps", width: 3840, height: 2160, fps: 30),
    ]
}

// MARK: - The exporter

@Observable
final class AnimationExporter {
    static let shared = AnimationExporter()

    private(set) var isExporting: Bool = false
    private(set) var progress: Double = 0     // 0…1
    private(set) var statusText: String = ""
    private(set) var lastError: String?
    private(set) var lastOutputURL: URL?

    private var cancelRequested: Bool = false

    private init() {}

    func cancel() { cancelRequested = true }

    /// Begin an animation export. Returns immediately — progress updates happen
    /// via the `@Observable` properties; `completion` fires on the main queue
    /// with the final URL (success) or an error (failure / cancellation).
    func export(kind: AnimationKind,
                format: AnimationFormat,
                preset: AnimationPreset,
                duration: TimeInterval,
                url: URL,
                state: FractalState,
                completion: @escaping (Result<URL, Error>) -> Void) {
        guard !isExporting else { return }
        guard let renderer = state.renderer else {
            completion(.failure(AnimationError.noRenderer)); return
        }
        cancelRequested = false
        lastError = nil
        lastOutputURL = nil

        // Plan the frame timeline up front. For most kinds it's just duration·fps;
        // bookmark slideshow rounds to whole-frame chunks per slide.
        let snapshot: StateSnapshot
        let plan: ExportPlan
        do {
            (snapshot, plan) = try planExport(kind: kind, preset: preset, duration: duration, state: state)
        } catch {
            completion(.failure(error)); return
        }

        let encoder: AnimationEncoder
        do {
            try? FileManager.default.removeItem(at: url)
            encoder = try makeEncoder(format: format, url: url, preset: preset, totalFrames: plan.totalFrames)
        } catch {
            completion(.failure(error)); return
        }

        isExporting = true
        progress = 0
        statusText = "Preparing…"
        renderer.isExporting = true

        var frameIndex = 0
        let totalFrames = plan.totalFrames

        func finish(_ result: Result<URL, Error>) {
            // Always restore the pre-export state and the on-screen renderer.
            snapshot.restore(to: state)
            renderer.isExporting = false
            self.isExporting = false
            switch result {
            case .success(let u): self.lastOutputURL = u
            case .failure(let e): self.lastError = e.localizedDescription
            }
            // Force one on-screen redraw at the restored state.
            state.paletteEdited()
            completion(result)
        }

        func renderNext() {
            if cancelRequested {
                encoder.cancel { finish(.failure(AnimationError.cancelled)) }
                return
            }
            if frameIndex >= totalFrames {
                statusText = "Finalising…"
                encoder.finish { result in
                    switch result {
                    case .success: finish(.success(url))
                    case .failure(let e): finish(.failure(e))
                    }
                }
                return
            }

            let frame = plan.frames[frameIndex]
            applyKeyframe(frame, snapshot: snapshot, state: state)

            if let img = renderer.renderToCGImage(width: preset.width,
                                                   height: preset.height,
                                                   colorOffsetOverride: frame.colorOffset) {
                encoder.append(image: img, frameIndex: frameIndex)
            }

            frameIndex += 1
            self.progress = Double(frameIndex) / Double(totalFrames)
            self.statusText = "Frame \(frameIndex) of \(totalFrames)"

            DispatchQueue.main.async { renderNext() }
        }

        DispatchQueue.main.async { renderNext() }
    }

    // MARK: - Plan + keyframes

    /// One frame's worth of "what should the state look like, and what colour
    /// offset should the palette use." The exporter loops these in order.
    fileprivate struct Frame {
        // For all kinds. nil = leave the field as the snapshot's value.
        var centerX: Double? = nil
        var centerY: Double? = nil
        var magnification: Double? = nil
        var juliaCX: Double? = nil
        var juliaCY: Double? = nil
        var parText: String? = nil      // bookmark slideshow loads a .par per slide
        var colorOffset: Double = 0
    }

    fileprivate struct ExportPlan {
        let totalFrames: Int
        let frames: [Frame]
    }

    /// Save the pre-export state as a `.par` blob (uses the existing serialisation
    /// — handles every family we render). Restored verbatim after the export.
    fileprivate struct StateSnapshot {
        let parText: String

        init(state: FractalState) {
            self.parText = ParFile.makeEntryText(name: "AnimationExportSnapshot", state: state)
        }

        func restore(to state: FractalState) {
            guard let entry = ParFile.parse(parText).first else { return }
            ParFile.apply(entry, to: state)
        }
    }

    private func planExport(kind: AnimationKind, preset: AnimationPreset,
                            duration: TimeInterval, state: FractalState) throws -> (StateSnapshot, ExportPlan) {
        let snapshot = StateSnapshot(state: state)
        let fps = preset.fps

        switch kind {

        case .zoomIn(let factor):
            let n = max(2, Int(round(duration * Double(fps))))
            let startMag = state.magnification
            let endMag = startMag * max(1.0, factor)
            let cx = state.centerX, cy = state.centerY
            var frames: [Frame] = []
            frames.reserveCapacity(n)
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)        // 0…1
                let mag = startMag * pow(endMag / startMag, t)        // log-linear
                frames.append(Frame(centerX: cx, centerY: cy, magnification: mag, colorOffset: 0))
            }
            return (snapshot, ExportPlan(totalFrames: n, frames: frames))

        case .paletteCycle(let cycles):
            let n = max(2, Int(round(duration * Double(fps))))
            var frames: [Frame] = []
            frames.reserveCapacity(n)
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)
                frames.append(Frame(colorOffset: t * cycles))
            }
            return (snapshot, ExportPlan(totalFrames: n, frames: frames))

        case .bookmarkSlideshow(let secondsPerSlide):
            let bookmarks = Bookmarks.shared.items
            guard !bookmarks.isEmpty else { throw AnimationError.noBookmarks }
            let framesPerSlide = max(1, Int(round(secondsPerSlide * Double(fps))))
            var frames: [Frame] = []
            frames.reserveCapacity(bookmarks.count * framesPerSlide)
            for bm in bookmarks {
                guard let text = try? String(contentsOf: bm.url, encoding: .utf8) else { continue }
                for _ in 0..<framesPerSlide {
                    frames.append(Frame(parText: text, colorOffset: 0))
                }
            }
            guard !frames.isEmpty else { throw AnimationError.noBookmarks }
            return (snapshot, ExportPlan(totalFrames: frames.count, frames: frames))

        case .juliaSweep(let radius):
            guard state.type.supportsJulia else { throw AnimationError.juliaUnsupported }
            let n = max(2, Int(round(duration * Double(fps))))
            let cx0 = state.juliaCX, cy0 = state.juliaCY
            var frames: [Frame] = []
            frames.reserveCapacity(n)
            for i in 0..<n {
                let t = Double(i) / Double(n)             // do not include 1.0 — full loop
                let theta = 2 * .pi * t
                frames.append(Frame(juliaCX: cx0 + radius * cos(theta),
                                    juliaCY: cy0 + radius * sin(theta),
                                    colorOffset: 0))
            }
            return (snapshot, ExportPlan(totalFrames: n, frames: frames))
        }
    }

    private func applyKeyframe(_ frame: Frame, snapshot: StateSnapshot, state: FractalState) {
        if let text = frame.parText {
            // Bookmark slideshow: full state replacement per slide.
            if let entry = ParFile.parse(text).first {
                ParFile.apply(entry, to: state)
            }
            return
        }
        if let v = frame.centerX        { state.centerX = v }
        if let v = frame.centerY        { state.centerY = v }
        if let v = frame.magnification  { state.magnification = v }
        if let v = frame.juliaCX        { state.juliaCX = v }
        if let v = frame.juliaCY        { state.juliaCY = v }
    }

    // MARK: - Encoder factory

    private func makeEncoder(format: AnimationFormat, url: URL,
                             preset: AnimationPreset, totalFrames: Int) throws -> AnimationEncoder {
        switch format {
        case .mp4: return try MP4AnimationEncoder(url: url, width: preset.width, height: preset.height, fps: preset.fps)
        case .gif: return try GIFAnimationEncoder(url: url, fps: preset.fps, totalFrames: totalFrames)
        }
    }
}

// MARK: - Errors

enum AnimationError: LocalizedError {
    case noRenderer
    case noBookmarks
    case juliaUnsupported
    case cancelled
    case encoder(String)

    var errorDescription: String? {
        switch self {
        case .noRenderer:        return "The renderer isn't ready yet — try again in a moment."
        case .noBookmarks:       return "Add at least one bookmark (⌘D) before running a bookmark slideshow."
        case .juliaUnsupported:  return "The current fractal family doesn't have a Julia variant — switch to one that does (Mandelbrot, Multibrot, …) before running a Julia sweep."
        case .cancelled:         return "Export cancelled."
        case .encoder(let m):    return m
        }
    }
}

// MARK: - Encoders

/// Small interface so the exporter doesn't care whether the bytes end up in an
/// MP4 or a GIF. `finish` and `cancel` are async because the MP4 writer needs a
/// completion callback to flush the file.
protocol AnimationEncoder {
    func append(image: CGImage, frameIndex: Int)
    func finish(_ done: @escaping (Result<Void, Error>) -> Void)
    func cancel(_ done: @escaping () -> Void)
}

private final class MP4AnimationEncoder: AnimationEncoder {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let fps: Int
    let width: Int
    let height: Int

    init(url: URL, width: Int, height: Int, fps: Int) throws {
        // H.264 prefers even dimensions; nudge if needed.
        let w = width  & ~1
        let h = height & ~1
        self.width = w; self.height = h; self.fps = fps

        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Pick a generous-but-sane bitrate — ~0.2 bits per pixel·frame is a typical sweet spot
        // for H.264 (e.g. ~12 Mb/s for 1080p30).
        let bitrate = max(1_000_000, Int(Double(w * h) * Double(fps) * 0.2))
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)

        guard writer.canAdd(input) else { throw AnimationError.encoder("AVAssetWriter rejected the video input.") }
        writer.add(input)
        guard writer.startWriting() else {
            throw AnimationError.encoder("Couldn’t start MP4 writing: \(writer.error?.localizedDescription ?? "unknown")")
        }
        writer.startSession(atSourceTime: .zero)
    }

    func append(image: CGImage, frameIndex: Int) {
        // Spin briefly if the writer isn't ready — the queue is small and we're synchronous per frame.
        while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }

        guard let pool = adaptor.pixelBufferPool else { return }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else { return }

        CVPixelBufferLockBaseAddress(pb, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb),
                            width: width, height: height,
                            bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(pb, [])

        let time = CMTime(value: Int64(frameIndex), timescale: Int32(fps))
        adaptor.append(pb, withPresentationTime: time)
    }

    func finish(_ done: @escaping (Result<Void, Error>) -> Void) {
        input.markAsFinished()
        writer.finishWriting { [writer] in
            DispatchQueue.main.async {
                if writer.status == .completed { done(.success(())) }
                else { done(.failure(writer.error ?? AnimationError.encoder("MP4 writer failed."))) }
            }
        }
    }

    func cancel(_ done: @escaping () -> Void) {
        writer.cancelWriting()
        DispatchQueue.main.async { done() }
    }
}

private final class GIFAnimationEncoder: AnimationEncoder {
    let url: URL
    let fps: Int
    let totalFrames: Int
    let dest: CGImageDestination

    init(url: URL, fps: Int, totalFrames: Int) throws {
        self.url = url; self.fps = fps; self.totalFrames = totalFrames
        guard let d = CGImageDestinationCreateWithURL(url as CFURL,
                                                      UTType.gif.identifier as CFString,
                                                      totalFrames, nil) else {
            throw AnimationError.encoder("Couldn’t create the GIF file.")
        }
        dest = d
        let fileProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0,        // 0 = loop forever
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
    }

    func append(image: CGImage, frameIndex: Int) {
        let frameProps: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: 1.0 / Double(fps),
                kCGImagePropertyGIFUnclampedDelayTime as String: 1.0 / Double(fps),
            ]
        ]
        CGImageDestinationAddImage(dest, image, frameProps as CFDictionary)
    }

    func finish(_ done: @escaping (Result<Void, Error>) -> Void) {
        if CGImageDestinationFinalize(dest) { done(.success(())) }
        else { done(.failure(AnimationError.encoder("GIF finalisation failed."))) }
    }

    func cancel(_ done: @escaping () -> Void) {
        // No incremental cleanup needed — just drop the partial file.
        try? FileManager.default.removeItem(at: url)
        done()
    }
}
