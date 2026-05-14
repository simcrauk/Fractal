//
//  HelpOverlay.swift
//  Cheat-sheet for keyboard shortcuts and mouse / trackpad gestures.
//  Toggled by ⌘? (Help ▸ Keyboard Shortcuts) — covers the canvas with a
//  translucent card. Click outside the card or press Esc to dismiss.
//

import SwiftUI

struct HelpOverlay: View {
    let dismiss: () -> Void

    private struct Item { let key: String; let desc: String }
    private struct Section { let title: String; let items: [Item] }

    private static let sections: [Section] = [
        Section(title: "File", items: [
            Item(key: "⌘O",         desc: "Open Parameter File (.par)"),
            Item(key: "⌘S",         desc: "Save Parameter File"),
            Item(key: "⌘⇧O",        desc: "Open Fractint File (.frm / .ifs / .l / .lsys)"),
            Item(key: "⌘⇧E",        desc: "Export Image (current size)"),
            Item(key: "⌥⌘E",        desc: "Export Animation… (MP4 / GIF — zoom, palette cycle, bookmark slideshow, Julia sweep)"),
            Item(key: "—",          desc: "File ▸ Export at Size for fixed-resolution / square / app-icon exports"),
        ]),
        Section(title: "Navigation", items: [
            Item(key: "⌘[",         desc: "Undo viewport / type change"),
            Item(key: "⌘]",         desc: "Redo viewport / type change"),
            Item(key: "Reset view", desc: "Re-home centre and magnification for the current type"),
        ]),
        Section(title: "Bookmarks", items: [
            Item(key: "⌘D",         desc: "Bookmark this view (saves an auto-named .par)"),
            Item(key: "⌘B",         desc: "Show the Bookmarks panel"),
        ]),
        Section(title: "Slideshow", items: [
            Item(key: "⌘R",         desc: "Surprise Me — random fractal type, params, and palette"),
            Item(key: "⌘.",         desc: "Pause / resume the slideshow"),
            Item(key: "⌘→",         desc: "Skip to the next slide"),
            Item(key: "—",          desc: "Slideshow ▸ Play Bookmarks / Play Random Fractals to start."),
        ]),
        Section(title: "View", items: [
            Item(key: "⌥⌘P",        desc: "Hide / Show the controls panel"),
            Item(key: "⌘/",         desc: "Show / hide this help"),
            Item(key: "Esc",        desc: "Dismiss this help"),
        ]),
        Section(title: "Mouse", items: [
            Item(key: "Drag",       desc: "Pan the viewport"),
            Item(key: "Scroll",     desc: "Zoom (cursor-anchored)"),
            Item(key: "⇧-click",    desc: "Pick the Julia constant under the cursor"),
            Item(key: "⇧-drag",     desc: "Scrub the Julia constant live"),
            Item(key: "⌥-drag",     desc: "Zoom box — rectangle becomes the new viewport"),
        ]),
        Section(title: "Trackpad", items: [
            Item(key: "Pinch",      desc: "Zoom (cursor-anchored)"),
            Item(key: "Two-finger swipe", desc: "Pan (2-D) or orbit camera (3-D raymarched)"),
        ]),
        Section(title: "Tips", items: [
            Item(key: "—",          desc: "Cursor readout at bottom-left shows complex-plane coords; precision adapts to zoom."),
            Item(key: "—",          desc: "Many sliders (DLA particles, Ant steps) only re-render on release — drag to your value, let go."),
            Item(key: "—",          desc: "3-D types use the cursor-bottom centre/magnification readout as yaw/pitch/zoom of an orbit camera."),
        ]),
    ]

    var body: some View {
        ZStack {
            // Tap-outside-to-dismiss scrim.
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Keyboard & gesture reference").font(.title2.bold())
                    Spacer()
                    Button(action: dismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Self.sections, id: \.title) { section in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(section.title).font(.headline)
                                ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Text(item.key)
                                            .font(.system(.body, design: .monospaced))
                                            .frame(width: 92, alignment: .leading)
                                            .foregroundStyle(item.key == "—" ? .tertiary : .primary)
                                        Text(item.desc)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 600, maxHeight: 640)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 18, x: 0, y: 8)
        }
        .transition(.opacity)
    }
}
