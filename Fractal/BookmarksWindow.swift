//
//  BookmarksWindow.swift
//  Bookmarks panel — separate AppKit window hosting a SwiftUI list of saved
//  `.par` viewports. Add the current view, load any saved one, delete, or
//  reveal the folder in Finder.
//

import AppKit
import SwiftUI

enum BookmarksWindow {
    private static var window: NSWindow?

    static func show(state: FractalState) {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingView(rootView: BookmarksView(state: state))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        w.title = "Bookmarks"
        w.contentView = hosting
        w.contentMinSize = NSSize(width: 360, height: 360)
        w.center()
        w.isReleasedWhenClosed = false
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct BookmarksView: View {
    let state: FractalState
    @State private var newName: String = ""
    @State private var selection: Bookmarks.Item.ID?
    @State private var bookmarks = Bookmarks.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TextField("Name for this view", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addCurrent)
                Button("Add Current View", action: addCurrent)
                    .keyboardShortcut(.defaultAction)
            }

            List(selection: $selection) {
                ForEach(bookmarks.items) { item in
                    HStack {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Load") { load(item) }
                            .buttonStyle(.borderless)
                        Button {
                            delete(item)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                    .tag(item.id)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { load(item) }
                }
            }
            .listStyle(.bordered)
            .overlay {
                if bookmarks.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "bookmark")
                            .font(.largeTitle).foregroundStyle(.secondary)
                        Text("No bookmarks yet")
                            .foregroundStyle(.secondary)
                        Text("Type a name and click **Add Current View** to save what's on screen.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
            }

            HStack {
                Button("Reveal in Finder") { bookmarks.revealInFinder() }
                Spacer()
                Text("\(bookmarks.items.count) bookmark\(bookmarks.items.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
    }

    private func addCurrent() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = name.isEmpty ? defaultName() : name
        let par = ParFile.makeEntryText(name: chosen, state: state)
        if bookmarks.add(name: chosen, parText: par) != nil {
            newName = ""
        }
    }

    private func defaultName() -> String {
        // e.g. "Mandelbrot — −0.745, 0.113 (×128)"
        let mag = state.magnification
        let magStr: String
        if mag < 10              { magStr = String(format: "%.2f", mag) }
        else if mag < 1_000      { magStr = String(format: "%.0f", mag) }
        else                     { magStr = String(format: "%.2g", mag) }
        let cx = String(format: "%.4g", state.centerX)
        let cy = String(format: "%.4g", state.centerY)
        return "\(state.type.displayName) — \(cx), \(cy) (×\(magStr))"
    }

    private func load(_ item: Bookmarks.Item) {
        let entries = ParFile.parse(contentsOf: item.url)
        guard let entry = entries.first else { NSSound.beep(); return }
        ParFile.apply(entry, to: state)
        state.snapshotNav()
    }

    private func delete(_ item: Bookmarks.Item) {
        bookmarks.delete(item.url)
    }
}
