//
//  FractalCommands.swift
//  Menu-bar commands: export the current view as a PNG (at the on-screen size
//  or a preset resolution), and resize the window to common wallpaper sizes.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FractalCommands: Commands {
    let state: FractalState

    /// PNG export resolutions offered in the menu (rendered off-screen).
    private static let exportSizes: [(label: String, w: Int, h: Int)] = [
        ("1024 × 1024  (square)",  1024, 1024),
        ("1920 × 1080  (Full HD)", 1920, 1080),
        ("2560 × 1440  (QHD)",     2560, 1440),
        ("2880 × 1800  (16∶10)",   2880, 1800),
        ("3840 × 2160  (4K UHD)",  3840, 2160),
        ("5120 × 2880  (5K)",      5120, 2880),
        ("7680 × 4320  (8K UHD)",  7680, 4320),
    ]

    /// Window sizes offered in the Window menu (scaled down to fit the screen).
    private static let windowSizes: [(label: String, w: CGFloat, h: CGFloat)] = [
        ("1280 × 800",   1280, 800),
        ("1440 × 900",   1440, 900),
        ("1920 × 1080",  1920, 1080),
        ("2560 × 1440",  2560, 1440),
        ("2880 × 1800",  2880, 1800),
        ("3840 × 2160",  3840, 2160),
    ]

    var body: some Commands {
        // Replace the default "About Fractal" with our custom window (version, attribution, blurb).
        CommandGroup(replacing: .appInfo) {
            Button("About Fractal") { AboutWindow.show() }
        }
        // File ▸ Open / Save a .par parameter file
        CommandGroup(after: .newItem) {
            Button("Open Parameter File…") { openParFile() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Save Parameter File…") { saveParFile() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Open Fractint File…") { openExternalFractintFile() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        // Edit ▸ Undo Navigation / Redo Navigation  (browser-style back/forward
        // through viewport+type history; ⌘[/⌘] like Safari, NOT ⌘Z so text-field
        // undo/redo keeps working as expected).
        CommandGroup(after: .undoRedo) {
            Button("Undo Navigation") { state.undoNav() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!state.canUndoNav)
            Button("Redo Navigation") { state.redoNav() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!state.canRedoNav)
        }
        // File ▸ Export …
        CommandGroup(after: .saveItem) {
            Button("Export Image…") { exportImage(width: nil, height: nil) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Menu("Export Image at Size") {
                ForEach(Self.exportSizes, id: \.label) { item in
                    Button("\(item.label)…") { exportImage(width: item.w, height: item.h) }
                }
            }
            Button("Export App Icon Set…") { exportAppIconSet() }
            Divider()
            Button("Export Animation…") { AnimationExportWindowController.show(state: state) }
                .keyboardShortcut("e", modifiers: [.command, .option])
        }
        // Window ▸ Window Size ▸ …
        CommandGroup(after: .windowSize) {
            Menu("Window Size") {
                ForEach(Self.windowSizes, id: \.label) { item in
                    Button(item.label) { resizeWindow(width: item.w, height: item.h) }
                }
            }
        }
        // View ▸ Hide/Show Controls — corner overlay toggle for a full-viewport view.
        // ⌥⌘P ("Panel") — ⌘\\ is the obvious macOS convention but is also 1Password's
        // global Quick Access shortcut, so it can't be reused inside the app.
        CommandGroup(after: .toolbar) {
            Button(state.panelHidden ? "Show Controls" : "Hide Controls") {
                state.panelHidden.toggle()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }
        // Help ▸ Keyboard Shortcuts — cheat-sheet overlay.
        // ⌘? is hard-wired by macOS to focus the Help menu's search field, so use ⌘/.
        CommandGroup(replacing: .help) {
            Button(state.helpOverlayShown ? "Hide Keyboard Shortcuts" : "Keyboard Shortcuts") {
                state.helpOverlayShown.toggle()
            }
            .keyboardShortcut("/", modifiers: .command)
        }
        // Bookmarks ▸ … — saved viewports, persisted as .par files in
        // ~/Library/Application Support/Fractal/Bookmarks/.
        CommandMenu("Bookmarks") {
            Button("Bookmark This View") { bookmarkThisView() }
                .keyboardShortcut("d", modifiers: .command)
            Button("Show Bookmarks…") { BookmarksWindow.show(state: state) }
                .keyboardShortcut("b", modifiers: .command)
        }
        // Slideshow ▸ … — one-shot "Surprise Me" plus a bookmarks/random
        // auto-advance with adjustable interval. ⌘. pauses, ⌘→ next.
        CommandMenu("Slideshow") {
            Button("Surprise Me") { Slideshow.randomize(state: state) }
                .keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Play Bookmarks") { Slideshow.shared.start(mode: .bookmarks, state: state) }
            Button("Play Random Fractals") { Slideshow.shared.start(mode: .random, state: state) }
            Button(Slideshow.shared.isPaused ? "Resume" : "Pause") { Slideshow.shared.pauseToggle() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!Slideshow.shared.isRunning)
            Button("Next Slide") { Slideshow.shared.advance(state: state) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!Slideshow.shared.isRunning)
            Button("Stop Slideshow") { Slideshow.shared.stop() }
                .disabled(!Slideshow.shared.isRunning)
            Divider()
            Menu("Interval") {
                ForEach(Slideshow.availableIntervals, id: \.self) { secs in
                    Button("\(Int(secs)) seconds") { Slideshow.shared.interval = secs }
                }
            }
        }
    }

    /// Quick-save the current viewport as a `.par` bookmark with an auto-generated
    /// name (type + centre + magnification). The Bookmarks panel can rename via
    /// Finder; collisions get " 2", " 3", … appended automatically.
    private func bookmarkThisView() {
        let mag = state.magnification
        let magStr: String
        if mag < 10              { magStr = String(format: "%.2f", mag) }
        else if mag < 1_000      { magStr = String(format: "%.0f", mag) }
        else                     { magStr = String(format: "%.2g", mag) }
        let cx = String(format: "%.4g", state.centerX)
        let cy = String(format: "%.4g", state.centerY)
        let name = "\(state.type.displayName) — \(cx), \(cy) (×\(magStr))"
        let par = ParFile.makeEntryText(name: name, state: state)
        _ = Bookmarks.shared.add(name: name, parText: par)
    }

    // MARK: Actions

    private func openParFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "par") ?? .plainText, .plainText]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entries = ParFile.parse(contentsOf: url)
        guard !entries.isEmpty else { alert("Couldn’t find any fractal entries in \(url.lastPathComponent).") ; return }
        if entries.count == 1 {
            if let note = ParFile.apply(entries[0], to: state) { alert(note, title: "Loaded with notes") }
            state.snapshotNav()
        } else {
            state.pendingParImport = ParImport(url: url, entries: entries)   // ContentView shows the picker
        }
    }

    /// Open an external Fractint formula (`.frm`), IFS (`.ifs`), or L-system
    /// (`.l`/`.lsys`) file, add its entries to the relevant library's user pool,
    /// and switch the active fractal to the first newly-loaded entry.
    /// Ask the user where to write an `AppIcon.appiconset` and trigger the Renderer to
    /// render the current fractal at the 7 sizes Apple's app-icon catalog needs.
    private func exportAppIconSet() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder. An AppIcon.appiconset will be created inside it."
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        state.pendingIconExport = folder
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            // Hand the user the result so they know where to look.
            let alert = NSAlert()
            alert.messageText = "App icon set written"
            alert.informativeText = """
                AppIcon.appiconset was created in:
                  \(folder.path)

                To use it as the app icon: move the AppIcon.appiconset folder into \
                Projects/Fractal/Fractal/Assets.xcassets/ (create the .xcassets folder \
                next to ContentView.swift if it doesn't exist), then re-run \
                `xcodegen generate` and rebuild. ASSETCATALOG_COMPILER_APPICON_NAME \
                is already set to "AppIcon" in project.yml.
                """
            alert.runModal()
        }
    }

    private func openExternalFractintFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "frm")  ?? .plainText,
            UTType(filenameExtension: "ifs")  ?? .plainText,
            UTType(filenameExtension: "l")    ?? .plainText,
            UTType(filenameExtension: "lsys") ?? .plainText,
            .plainText,
        ]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ext = url.pathExtension.lowercased()
        do {
            switch ext {
            case "frm":
                let names = try FormulaLibrary.loadExternal(url)
                guard let first = names.first else { alert("No formulas found in \(url.lastPathComponent)."); return }
                state.formulaName = first
                state.type = .formula
                state.resetViewport()
                state.snapshotNav()
                alert("Loaded \(names.count) formula\(names.count == 1 ? "" : "s") — switched to “\(first)”.",
                      title: "Loaded")
            case "ifs":
                let names = try IFSLibrary.loadExternal(url)
                guard let first = names.first else { alert("No 2-D IFS entries found in \(url.lastPathComponent)."); return }
                state.ifsName = first
                state.type = .ifs
                state.resetViewport()
                state.snapshotNav()
                alert("Loaded \(names.count) IFS entr\(names.count == 1 ? "y" : "ies") — switched to “\(first)”.",
                      title: "Loaded")
            case "l", "lsys":
                let names = try LSystemLibrary.loadExternal(url)
                guard let first = names.first else { alert("No L-system entries found in \(url.lastPathComponent)."); return }
                state.lsystemName = first
                state.type = .lsystem
                state.resetViewport()
                state.snapshotNav()
                alert("Loaded \(names.count) L-system\(names.count == 1 ? "" : "s") — switched to “\(first)”.",
                      title: "Loaded")
            default:
                alert("Don’t know how to load .\(ext) files. Supported: .frm, .ifs, .l, .lsys.")
            }
        } catch {
            alert("Couldn’t read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func saveParFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "par") ?? .plainText]
        panel.allowsOtherFileTypes = true
        panel.canCreateDirectories = true
        let base = state.type.displayName.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined()
        panel.nameFieldStringValue = "\(base.isEmpty ? "Fractal" : base).par"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.deletingPathExtension().lastPathComponent
        do {
            try ParFile.makeEntryText(name: name, state: state).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            alert("Couldn’t save: \(error.localizedDescription)")
        }
    }

    private func alert(_ message: String, title: String = "Parameter File") {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }

    private func exportImage(width: Int?, height: Int?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.png]
        panel.canCreateDirectories = true
        let suffix = (width != nil && height != nil) ? "-\(width!)x\(height!)" : ""
        panel.nameFieldStringValue = "fractal\(suffix).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.pendingExport = ExportSpec(url: url, width: width, height: height)
    }

    private func resizeWindow(width: CGFloat, height: CGFloat) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else { return }
        var w = width, h = height
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size {
            let titleBar: CGFloat = 28          // leave room for the title bar
            let scale = min(1, min(visible.width / w, (visible.height - titleBar) / h))
            w *= scale; h *= scale
        }
        window.setContentSize(NSSize(width: w.rounded(), height: h.rounded()))
        window.center()
    }
}
