//
//  SlideshowOverlay.swift
//  A floating media-player-style pill that appears at the bottom of the canvas
//  while a slideshow is running. Shows the current mode, a pause/play toggle,
//  next-slide and stop buttons, and an interval picker.
//

import SwiftUI

struct SlideshowOverlay: View {
    let state: FractalState
    @State private var slideshow = Slideshow.shared

    var body: some View {
        if slideshow.isRunning {
            HStack(spacing: 10) {
                Image(systemName: slideshow.mode == .bookmarks ? "bookmark.fill" : "shuffle")
                    .foregroundStyle(.secondary)
                    .help(slideshow.mode == .bookmarks ? "Playing bookmarks" : "Playing random fractals")

                Button {
                    slideshow.pauseToggle()
                } label: {
                    Image(systemName: slideshow.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(slideshow.isPaused ? "Resume (⌘.)" : "Pause (⌘.)")

                Button {
                    slideshow.advance(state: state)
                } label: {
                    Image(systemName: "forward.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help("Next slide (⌘→)")

                Divider().frame(height: 16)

                Menu {
                    ForEach(Slideshow.availableIntervals, id: \.self) { secs in
                        Button("\(Int(secs)) seconds") { slideshow.interval = secs }
                    }
                } label: {
                    Text("\(Int(slideshow.interval))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Slide interval")

                Divider().frame(height: 16)

                Button {
                    slideshow.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .frame(width: 18, height: 18)
                        .foregroundStyle(.red.opacity(0.85))
                }
                .buttonStyle(.borderless)
                .help("Stop slideshow")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 2)
            .padding(.bottom, 18)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}
